//! 真实逐键打字节奏基准（无评测 harness 的 400ms quiet 等待）。
//!
//! 每键都投递 Nova 请求，模拟产品路径的 `process_key` + 异步 notify；
//! 统计末键按下 -> 候选就绪的真实延迟，以及跨句前缀树累积/回收的影响。
//!
//! env:
//!   BENCH_LEXICON        词库路径（默认 data/compiled/merged_lexicon.bin）
//!   BENCH_MODEL_PATH     GPT-2 gguf 路径
//!   BENCH_CHARMAP        charmap 路径
//!   BENCH_LIMIT          句数（默认 20）
//!   BENCH_KEY_GAP_MS     击键间隔（默认 80）
//!   BENCH_RESET_TREE     0=不回收(默认) / 1=每句同步 reset / async=每句 reset_tree_async
//!   BENCH_NOVA_THREADS   tree_lm 线程数（默认 0=自动）
//!   BENCH_BEAM           beam 宽（默认 12）
//!   NOVA_DEBOUNCE_MS     透传调度器 debounce
//!   IME_NOVA_TREE_SHIM   tree_lm shim 路径

use ime_ai::{AiPolicy, DualModeAiOrchestrator, NovaEngine, NovaGenerator};
use ime_core::{ImeCoreEngine, ShuangpinScheme};
use ime_lexicon::CompiledLexicon;
use ime_llm::NovaTreeScorer;
use ime_session::{ImePersistentConfig, KeySession, LocalModelMode, VirtualKey};
use std::env;
use std::fs::File;
use std::io::{BufRead, BufReader};
use std::path::PathBuf;
use std::sync::{mpsc, Arc};
use std::thread;
use std::time::{Duration, Instant};

fn strip_ws(s: &str) -> String {
    s.chars().filter(|c| !c.is_whitespace()).collect()
}

fn main() {
    let dataset = env::var("BENCH_DATASET")
        .unwrap_or_else(|_| "D:/WorkSpace/nova-eval/data/nova-eval.tsv".to_string());
    let limit: usize = env::var("BENCH_LIMIT")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(20);
    let key_gap_ms = env::var("BENCH_KEY_GAP_MS")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(80u64);
    let reset_mode = env::var("BENCH_RESET_TREE").unwrap_or_else(|_| "0".to_string());
    let threads: i32 = env::var("BENCH_NOVA_THREADS")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(0);
    let beam: usize = env::var("BENCH_BEAM")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(12);

    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .parent()
        .unwrap()
        .to_path_buf();
    let lex_path = env::var("BENCH_LEXICON")
        .map(PathBuf::from)
        .unwrap_or_else(|_| root.join("data/compiled/merged_lexicon.bin"));
    let model_path = PathBuf::from(env::var("BENCH_MODEL_PATH").unwrap_or_else(|_| {
        "C:/Users/ABC/AppData/Local/RustAiPinyinIME/local_llm/models/nova-1-gpt2.gguf".to_string()
    }));
    let charmap_path = env::var("BENCH_CHARMAP").unwrap_or_else(|_| {
        "C:/Users/ABC/AppData/Local/RustAiPinyinIME/local_llm/models/nova-gpt2-v1-charmap.tsv"
            .to_string()
    });

    let mut cases = Vec::new();
    {
        let f = File::open(&dataset).expect("open dataset");
        let mut lines = BufReader::new(f).lines();
        let _ = lines.next();
        for line in lines.map_while(Result::ok) {
            let c: Vec<&str> = line.split('\t').collect();
            if c.len() < 7 {
                continue;
            }
            cases.push((
                c[0].to_string(),
                strip_ws(c[3]),
                strip_ws(c[4]),
                c[6].to_string(),
            ));
            if cases.len() >= limit {
                break;
            }
        }
    }

    let lexicon = CompiledLexicon::load_mmap(&lex_path).expect("load lexicon");
    let core = ImeCoreEngine::new(lexicon.clone());
    let mut cfg = ImePersistentConfig::load_or_default();
    cfg.shuangpin = ShuangpinScheme::Ziranma;
    cfg.ai_config.enabled = false;
    cfg.nova_config.enabled = true;
    cfg.nova_config.engine = NovaEngine::Gpt2Charmap;
    cfg.nova_config.beam_width = beam;
    cfg.nova_config.model_path = model_path.to_string_lossy().to_string();
    cfg.nova_config.charmap_path = charmap_path.clone();
    cfg.local_model_mode = LocalModelMode::NovaGpt2;
    cfg.normalize_model_mode();

    let ai = DualModeAiOrchestrator::new(cfg.ai_config.clone(), AiPolicy::desktop());
    let mut session = KeySession::new(core, ai);
    session.apply_persistent_config(&cfg);
    session.context_memory_enabled = false;
    session.emoji_candidates_enabled = false;
    session.ghost_text_enabled = false;
    session.local_model_mode = LocalModelMode::NovaGpt2;

    let mut generator = NovaGenerator::new(cfg.nova_config.clone(), &lexicon).expect("nova generator");
    let scorer = NovaTreeScorer::load(&model_path, threads, 4096).expect("tree_lm scorer");
    generator.set_scorer(Some(Arc::new(scorer) as Arc<dyn ime_ai::NovaScorer>));
    session.set_nova_generator(Some(generator));

    let (notify_tx, notify_rx) = mpsc::channel::<Instant>();
    if let Some(nova) = session.nova.as_ref() {
        nova.set_notify_callback(Arc::new(move || {
            let _ = notify_tx.send(Instant::now());
        }));
    }

    eprintln!(
        "cases={} key_gap={}ms reset={} beam={} threads={} debounce={:?} lexicon={}",
        cases.len(),
        key_gap_ms,
        reset_mode,
        beam,
        threads,
        env::var("NOVA_DEBOUNCE_MS").ok(),
        lex_path.display()
    );

    let mut last_notify_ms = Vec::new();
    let mut key_process_ms = Vec::new();
    let mut hits = 0usize;
    let started = Instant::now();

    for (idx, (id, gold, code, context)) in cases.iter().enumerate() {
        session.cancel_composition();
        session.ai.cancel_pending_llm_work();
        while notify_rx.try_recv().is_ok() {}
        session.set_context_before_cursor(context);

        let chars: Vec<char> = code.chars().collect();
        let mut last_key_at = Instant::now();
        for (i, ch) in chars.iter().enumerate() {
            let t0 = Instant::now();
            if i + 1 == chars.len() {
                last_key_at = t0;
            }
            session.process_key(VirtualKey::Char(*ch));
            key_process_ms.push(t0.elapsed().as_secs_f64() * 1000.0);
            if i + 1 < chars.len() {
                thread::sleep(Duration::from_millis(key_gap_ms));
            }
        }
        // 末键 -> notify（产品里 notify 触发候选窗刷新，是真实体感延迟）
        let mut latency = None;
        let deadline = Instant::now() + Duration::from_secs(6);
        loop {
            match notify_rx.recv_timeout(Duration::from_millis(20)) {
                Ok(t) => {
                    latency = Some(t.saturating_duration_since(last_key_at).as_secs_f64() * 1000.0);
                    break;
                }
                Err(mpsc::RecvTimeoutError::Timeout) => {
                    if Instant::now() >= deadline {
                        break;
                    }
                    let pending = session.nova.as_ref().map(|n| n.result_pending()).unwrap_or(false);
                    if !pending {
                        latency = Some(last_key_at.elapsed().as_secs_f64() * 1000.0);
                        break;
                    }
                }
                Err(mpsc::RecvTimeoutError::Disconnected) => break,
            }
        }
        // 稳定候选（模拟收到 notify 后 UI 刷新）
        thread::sleep(Duration::from_millis(5));
        let vm = session.refresh_candidates_after_ai();
        let top = vm
            .visible_candidates
            .first()
            .map(|c| strip_ws(&c.text))
            .unwrap_or_default();
        let hit = top == *gold;
        if hit {
            hits += 1;
        }
        let ms = latency.unwrap_or(6000.0);
        last_notify_ms.push(ms);
        if (idx + 1) % 5 == 0 || !hit {
            eprintln!(
                "  [{:2}/{}] id={} {} {:.0}ms hit={}",
                idx + 1,
                cases.len(),
                id,
                if hit { "OK " } else { "MISS" },
                ms,
                hit
            );
        }
        match reset_mode.as_str() {
            "1" => {
                if let Some(nova) = session.nova.as_ref() {
                    nova.reset_tree();
                }
            }
            "async" => {
                if let Some(nova) = session.nova.as_ref() {
                    nova.reset_tree_async();
                }
            }
            _ => {}
        }
    }

    fn stats(xs: &[f64]) -> (f64, f64, f64, f64) {
        let mut s = xs.to_vec();
        s.sort_by(|a, b| a.partial_cmp(b).unwrap());
        let n = s.len();
        (
            s[0],
            s[n / 2],
            s[(n * 95 / 100).min(n - 1)],
            s.iter().sum::<f64>() / n as f64,
        )
    }
    let (mn, p50, p95, avg) = stats(&last_notify_ms);
    let (_, kp50, kp95, kavg) = stats(&key_process_ms);
    let half = last_notify_ms.len() / 2;
    let (_, h1, _, a1) = stats(&last_notify_ms[..half.max(1)]);
    let (_, h2, _, a2) = stats(&last_notify_ms[half.max(1)..]);
    println!(
        "hit={hits}/{} ({:.2}%) | last->notify min={mn:.0} p50={p50:.0} p95={p95:.0} avg={avg:.0}ms | first_half p50={h1:.0}/avg={a1:.0} second_half p50={h2:.0}/avg={a2:.0} | key process p50={kp50:.1} p95={kp95:.1} avg={kavg:.1}ms | total={:.1?}",
        cases.len(),
        hits as f64 / cases.len().max(1) as f64 * 100.0,
        started.elapsed()
    );
}
