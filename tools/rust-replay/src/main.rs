use ime_ai::{AiPolicy, DualModeAiOrchestrator, NovaEngine, NovaGenerator};
use ime_core::{ImeCoreEngine, ShuangpinScheme};
use ime_lexicon::CompiledLexicon;
use ime_session::{ImePersistentConfig, KeySession, LocalModelMode, VirtualKey};
use ime_llm::{NovaLlmScorer, NovaTreeScorer};
use std::env;
use std::fs::File;
use std::io::{BufRead, BufReader, BufWriter, Write};
use std::path::PathBuf;
use std::sync::{mpsc, Arc, Mutex};
use std::time::{Duration, Instant};

struct Case {
    id: String,
    sentence: String,
    code: String,
    context: String,
}

fn strip_ws(s: &str) -> String {
    s.chars().filter(|c| !c.is_whitespace()).collect()
}

fn load_cases(path: &str, mode: &str, limit: usize) -> Vec<Case> {
    let file = File::open(path).expect("open dataset");
    let mut rows = Vec::new();
    for (i, line) in BufReader::new(file).lines().enumerate() {
        let line = line.expect("read line");
        let cols: Vec<&str> = line.split('\t').collect();
        if i == 0 {
            continue;
        }
        if cols.len() < 7 || limit > 0 && rows.len() >= limit {
            continue;
        }
        // zrm / xiaohe 都从按键列(cols[4])取；全拼从 cols[5] 取。
        let code = if mode == "pinyin" { cols[5] } else { cols[4] };
        rows.push(Case {
            id: cols[0].to_string(),
            sentence: cols[3].to_string(),
            code: strip_ws(code),
            context: cols[6].to_string(),
        });
    }
    rows
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.len() < 3 {
        eprintln!("usage: nova_eval_pc <tsv> <out.tsv> [zrm|xiaohe|pinyin] [on|off] [ctx|noctx] [limit]");
        std::process::exit(2);
    }
    let dataset = &args[0];
    let output = &args[1];
    let mode = args.get(2).map(|s| s.as_str()).unwrap_or("zrm");
    let ai_on = args.get(3).map(|s| s.as_str()).unwrap_or("on") != "off";
    let ctx_on = args.get(4).map(|s| s.as_str()).unwrap_or("ctx") != "noctx";
    let limit: usize = args.get(5).and_then(|s| s.parse().ok()).unwrap_or(0);
    let rerank_top_k: usize = env::var("NOVA_EVAL_RERANK_TOPK")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(0);
    let rerank_len_bonus: f64 = env::var("NOVA_EVAL_RERANK_LEN_BONUS")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(0.0);
    let rerank_dump = env::var_os("NOVA_EVAL_RERANK_DUMP").is_some();

    let cases = load_cases(dataset, mode, limit);
    let mut cfg = ImePersistentConfig::load_or_default();
    cfg.shuangpin = match mode {
        "pinyin" => ShuangpinScheme::None,
        "xiaohe" => ShuangpinScheme::Xiaohe,
        _ => ShuangpinScheme::Ziranma,
    };
    cfg.ai_config.enabled = ai_on;
    if let Ok(api_base) = env::var("NOVA_EVAL_API_BASE") {
        cfg.ai_config.api_base = api_base;
    }
    if let Ok(model) = env::var("NOVA_EVAL_MODEL") {
        cfg.ai_config.model = model;
    }
    if let Ok(ms) = env::var("NOVA_EVAL_AI_TIMEOUT_MS")
        .and_then(|s| s.parse::<u64>().map_err(|_| env::VarError::NotPresent))
    {
        cfg.ai_config.timeout_ms = ms;
    }
    if ai_on {
        eprintln!(
            "AI: {} / {} / enabled={}",
            cfg.ai_config.api_base, cfg.ai_config.model, cfg.ai_config.enabled
        );
    } else {
        eprintln!("AI: disabled (规则重排基线)");
    }
    eprintln!(
        "scheme={} ctx={} cases={}",
        mode,
        ctx_on,
        cases.len()
    );

    let lexicon_path = std::env::var("BENCH_LEXICON")
        .map(PathBuf::from)
        .unwrap_or_else(|_| {
            let repo_root = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                .parent().unwrap().parent().unwrap().to_path_buf();
            repo_root.join("data/compiled/merged_lexicon.bin")
        });
    let lexicon = CompiledLexicon::load_mmap(&lexicon_path).expect("load lexicon");
    let core = ImeCoreEngine::new(lexicon.clone());
    let ai = DualModeAiOrchestrator::new(cfg.ai_config.clone(), AiPolicy::desktop());
    let mut session = KeySession::new(core, ai);
    session.apply_persistent_config(&cfg);
    session.context_memory_enabled = false;
    session.emoji_candidates_enabled = false;
    session.ghost_text_enabled = false;
    // 评测 A/B：NOVA_EVAL_PROTECTED_WORDS 用逗号分隔覆盖专名保护表（空串表示关闭专名表，
    // 但仍保留用户词库手动词条保护；不设置则使用产品默认 assets/proper_nouns.txt）。
    if let Ok(raw) = env::var("NOVA_EVAL_PROTECTED_WORDS") {
        let words: Vec<String> = raw
            .split(',')
            .map(|w| w.trim().to_string())
            .filter(|w| !w.is_empty())
            .collect();
        eprintln!("protected_words override: {:?}", words);
        session.set_protected_words(words);
    }

    let mut nova_enabled = env::var_os("NOVA_EVAL_NOVA").is_some();
    let mut rerank_generator: Option<NovaGenerator> = None;
    if rerank_top_k > 0 {
        session.set_page_size(rerank_top_k.clamp(1, 20));
    }
    if nova_enabled || rerank_top_k > 0 {
        cfg.nova_config.enabled = true;
        if let Ok(base) = env::var("NOVA_EVAL_NOVA_API_BASE") {
            cfg.nova_config.api_base = base;
        }
        if let Ok(model) = env::var("NOVA_EVAL_NOVA_MODEL") {
            cfg.nova_config.model = model;
        }
        if let Ok(beam) = env::var("NOVA_EVAL_NOVA_BEAM").and_then(|s| s.parse::<usize>().map_err(|_| std::env::VarError::NotPresent)) {
            cfg.nova_config.beam_width = beam;
        }
        if env::var("NOVA_EVAL_NOVA_ENGINE").map(|v| v == "gpt2").unwrap_or(false) {
            cfg.nova_config.engine = NovaEngine::Gpt2Charmap;
            cfg.local_model_mode = LocalModelMode::NovaGpt2;
            cfg.nova_config.model = env::var("NOVA_EVAL_NOVA_MODEL")
                .unwrap_or_else(|_| "nova-1-lite".to_string());
            cfg.nova_config.model_path = env::var("NOVA_EVAL_NOVA_MODEL_PATH").unwrap_or_default();
            cfg.nova_config.charmap_path = env::var("NOVA_EVAL_NOVA_CHARMAP").unwrap_or_default();
            cfg.normalize_model_mode();
            session.apply_persistent_config(&cfg);
            session.local_model_mode = LocalModelMode::NovaGpt2;
        }
        if let Ok(prefix) = env::var("NOVA_EVAL_NOVA_PROMPT_PREFIX") {
            cfg.nova_config.prompt_prefix = prefix;
        }
        if let Ok(timeout) = env::var("NOVA_EVAL_NOVA_TIMEOUT_MS")
            .and_then(|s| s.parse::<u64>().map_err(|_| env::VarError::NotPresent))
        {
            cfg.nova_config.timeout_ms = timeout;
        }
        if let Ok(top_k) = env::var("NOVA_EVAL_NOVA_TOPK")
            .and_then(|s| s.parse::<usize>().map_err(|_| env::VarError::NotPresent))
        {
            cfg.nova_config.logprob_top_k = top_k;
        }
        let mut generator = NovaGenerator::new(cfg.nova_config.clone(), &lexicon).expect("create nova generator");
        if env::var("NOVA_EVAL_NOVA_INPROC").map(|v| v == "1").unwrap_or(false) {
            let model_path = PathBuf::from(
                env::var("NOVA_EVAL_NOVA_MODEL_PATH").expect("in-process needs NOVA_EVAL_NOVA_MODEL_PATH")
            );
            // 评测必须走产品实际后端：PC/iOS 都用 tree_lm（NovaTreeScorer），
            // 它不受 llama.cpp 的 n_seq_max(32) 限制，词库整句路径不会 seq 耗尽。
            // 旧的 NovaLlmScorer(llama.cpp) 仅作显式回退（NOVA_EVAL_NOVA_BACKEND=llama）。
            let backend = env::var("NOVA_EVAL_NOVA_BACKEND").unwrap_or_default().to_ascii_lowercase();
            let tree_scorer = if backend != "llama" {
                let threads: i32 = env::var("NOVA_EVAL_NOVA_THREADS")
                    .ok()
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(0);
                match NovaTreeScorer::load(&model_path, threads, 4096) {
                    Ok(s) => Some(s),
                    Err(e) => {
                        eprintln!("[nova] tree_lm 加载失败: {e}");
                        None
                    }
                }
            } else {
                None
            };
            if backend == "tree" && tree_scorer.is_none() {
                panic!("tree_lm 后端加载失败（NOVA_EVAL_NOVA_BACKEND=tree）");
            }
            if let Some(scorer) = tree_scorer {
                eprintln!("INPROC Nova tree_lm scorer installed from {:?}", model_path);
                generator.set_scorer(Some(Arc::new(scorer) as Arc<dyn ime_ai::NovaScorer>));
            } else {
                let scorer = NovaLlmScorer::load_for_nova(&model_path, cfg.nova_config.beam_width)
                    .expect("load in-process Nova scorer");
                eprintln!("INPROC Nova llama.cpp scorer installed from {:?}", model_path);
                generator.set_scorer(Some(Arc::new(scorer) as Arc<dyn ime_ai::NovaScorer>));
            }
        }
        if rerank_top_k > 0 {
            eprintln!("RERANK: rule top-{} -> Nova prefix-tree scoring (no beam generation)", rerank_top_k);
            rerank_generator = Some(generator);
            nova_enabled = false;
        } else {
            session.set_nova_generator(Some(generator));
            eprintln!(
                "Nova: {} / {} / beam={} / timeout={}ms / prefix={:?} / model_path={:?} / charmap={:?}",
                cfg.nova_config.api_base, cfg.nova_config.model, cfg.nova_config.beam_width,
                cfg.nova_config.timeout_ms, cfg.nova_config.prompt_prefix,
                cfg.nova_config.model_path, cfg.nova_config.charmap_path
            );
        }
    }

    // 会话层混合路由试验：短输入走 Nova 快速重排（异步 worker + notify），长输入仍走整句 beam。
    // 用 `NOVA_EVAL_RERANK_HYBRID=1` 开启；独立探针 `NOVA_EVAL_RERANK_TOPK` 仍走上面的同步打分路径。
    if rerank_top_k == 0 && env::var_os("NOVA_EVAL_RERANK_HYBRID").is_some() {
        session.nova_rerank_short_inputs = true;
    }

    // PC/TSF 的真实路径：HTTP 结果写入缓存后会触发异步通知，候选窗收到通知再 refresh。
    // 评测 harness 之前只等 inprocess_result_pending()，而 HTTP 路径不参与该统计，
    // 所以虽然服务端算完了，harness 也从未重新 recompute_candidates，输出自然等于规则基线。
    let (notify_tx, notify_rx) = mpsc::channel::<()>();
    let notify_tx = Mutex::new(notify_tx);
    session.ai.set_async_notify_callback(Arc::new(move || {
        let _ = notify_tx.lock().map(|tx| tx.send(()));
    }));
    let (nova_notify_tx, nova_notify_rx) = mpsc::channel::<()>();
    if let Some(nova) = session.nova.as_ref() {
        nova.set_notify_callback(Arc::new(move || {
            let _ = nova_notify_tx.send(());
        }));
    }
    // 只在最后一键安装 Nova；中间键保持 None，避免每敲一键都发一轮束搜索。
    let mut nova_scheduler = session.nova.take();

    let nova_wait_secs = env::var("NOVA_EVAL_WAIT_SEC")
        .ok()
        .and_then(|s| s.parse::<u64>().ok())
        .unwrap_or(10);
    // 逐键体感模式：模拟真实打字——每键都投递 Nova 请求，中间键按击键间隔等待，
    // 但结果按 generation 丢弃（只有末键采纳）。tree_lm 会让在途 beam 跑完以写前缀缓存，
    // 所以末键能命中缓存、只算增量。这是用户真实体感，区别于"最后一键冷启动"口径。
    // NOVA_EVAL_KEY_INTERVAL_MS 模拟击键间隔（默认 80ms）。
    let per_key = env::var("NOVA_EVAL_PER_KEY").map(|v| v == "1").unwrap_or(false);
    let key_interval_ms = env::var("NOVA_EVAL_KEY_INTERVAL_MS")
        .ok()
        .and_then(|s| s.parse::<u64>().ok())
        .unwrap_or(80);
    // 首位抖动口径（NOVA_EVAL_JITTER=1）：记录末键按下后、模型结果回来之前用户先看到的
    // 规则首位（pre），与模型结果写入并刷新后的最终首位（post），两者不同即记一次跳变；
    // 再额外重复刷新两次看首位会不会继续动（同一会话反复刷新的稳定性）。
    let report_jitter = env::var("NOVA_EVAL_JITTER").map(|v| v == "1").unwrap_or(false);
    let mut jitter_n = 0usize;
    let mut case_latency_ms: Option<f64> = None;
    let mut jitter_jumps = 0usize;
    let mut jitter_fix = 0usize; // 跳变把错的改对
    let mut jitter_break = 0usize; // 跳变把对的改错
    let mut jitter_neither = 0usize; // 跳变前后都不对
    let mut repeat_flap_cases = 0usize;
    let mut repeat_flaps = 0usize;
    let mut out = BufWriter::new(File::create(output).expect("create output"));
    let emit_latency = env::var("NOVA_EVAL_LATENCY_COL").map(|v| v == "1").unwrap_or(false);
    let mut timeouts = 0usize;
    let mut notified = 0usize;
    // 逐键体感核心指标：末键按下 → 候选就绪的增量延迟（用户真正感知的等待）。
    let mut last_key_latencies: Vec<f64> = Vec::new();
    let started = Instant::now();
    for (idx, case) in cases.iter().enumerate() {
        session.cancel_composition();
        session.ai.cancel_pending_llm_work();
        while notify_rx.try_recv().is_ok() {}
        while nova_notify_rx.try_recv().is_ok() {}
        session.set_context_before_cursor(if ctx_on { &case.context } else { "" });
        // 逐键合成仍然走完整会话路径，但只在最后一键启用异步大模型：
        // 真实输入时每敲一键都会投递候选请求（随后被下一键取消），评测只需要最后一键稳定后的首选。
        // 把中间键的 AI 请求关掉可避免对 5736 句产生约 6 万次无效 HTTP 推理。
        let chars: Vec<char> = case.code.chars().collect();
        // 逐键体感模式：每键都挂 scorer，让 nova.request 投递后台任务写前缀缓存。
        // 中间键只 sleep 击键间隔，不等待/不采纳结果（generation 会让旧结果失效）。
        let mut last_key_pressed: Option<Instant> = None;
        let mut last_key_done_latency: Option<f64> = None;
        let mut ai_last_key_pressed: Option<Instant> = None;
        let mut pre_last_key: Option<String> = None;
        for (i, ch) in chars.iter().enumerate() {
            let last = i + 1 == chars.len();
            session.ai.cloud_client.config.enabled = ai_on && last;
            if ai_on && last {
                ai_last_key_pressed = Some(Instant::now());
            }
            if per_key {
                // 全程持有 scheduler；每键 process_key 都会投递一个新的 Nova job。
                if nova_scheduler.is_some() && session.nova.is_none() {
                    session.nova = nova_scheduler.take();
                }
                if last {
                    // 末键投递前记录最后写入的 key；末键结果写入后它会变化。
                    pre_last_key = session.nova.as_ref().and_then(|n| n.last_written_key());
                    last_key_pressed = Some(Instant::now()); // 末键按下打点
                }
                session.process_key(VirtualKey::Char(*ch));
                if last {
                    // 末键命中缓存时 request 同步返回、不置 pending，因此没有 worker 写缓存
                    // 事件；此时直接从按键时刻计时，不能掉进后面 quiet 等待的回退里。
                    let pending = session
                        .nova
                        .as_ref()
                        .map(|n| n.result_pending())
                        .unwrap_or(false);
                    if !pending {
                        if let Some(t0) = last_key_pressed {
                            last_key_done_latency = Some(t0.elapsed().as_secs_f64() * 1000.0);
                        }
                    }
                }
                if !last {
                    // 模拟击键间隔：让 worker 有时间把这个前缀写进缓存。
                    // 不等待结果、不 refresh——旧 job 的结果会被 generation 丢弃。
                    std::thread::sleep(Duration::from_millis(key_interval_ms));
                }
            } else {
                // 冷启动口径：只在最后一键挂 scorer。
                session.nova = if nova_enabled && last {
                    nova_scheduler.take()
                } else {
                    None
                };
                if last {
                    last_key_pressed = Some(Instant::now());
                }
                session.process_key(VirtualKey::Char(*ch));
            }
        }
        // 快速重排探针：规则解码 top-K 候选 + Nova 前缀树逐字打分（不做 beam 生成）。
        let mut rerank_picked: Option<String> = None;
        if let Some(gen) = rerank_generator.as_ref() {
            let rule_vm = session.build_view_model();
            let texts: Vec<String> = rule_vm
                .visible_candidates
                .iter()
                .map(|c| c.text.clone())
                .filter(|t| !t.trim().is_empty())
                .take(rerank_top_k)
                .collect();
            let t0 = Instant::now();
            let scores = gen
                .rerank_candidates(if ctx_on { &case.context } else { "" }, &texts, rerank_len_bonus, 0)
                .unwrap_or_else(|e| {
                    eprintln!("[rerank] {}: {e}", case.id);
                    Vec::new()
                });
            let elapsed_ms = t0.elapsed().as_secs_f64() * 1000.0;
            if rerank_dump {
                eprintln!("RERANK_CANDS\t{}\t{}", case.id, texts.join("\u{1f}"));
            }
            let mut best_idx: Option<usize> = None;
            let mut best_score = f64::NEG_INFINITY;
            for (i, s) in scores.iter().enumerate() {
                if s.is_finite() && *s > best_score {
                    best_score = *s;
                    best_idx = Some(i);
                }
            }
            let picked = best_idx
                .and_then(|i| texts.get(i))
                .cloned()
                .or_else(|| texts.first().cloned())
                .unwrap_or_default();
            rerank_picked = Some(strip_ws(&picked));
            let _ = elapsed_ms;
        }
        // 末键按下后的第一帧：模型结果还没回来，用户先看到的是规则首位。
        let pre_top: Option<String> = if report_jitter {
            session
                .build_view_model()
                .visible_candidates
                .first()
                .map(|c| strip_ws(&c.text))
        } else {
            None
        };
        // 逐键模式：末键投递后必须等「末键自己的结果」。中间帧的 notify 会累积、pending
        // 会在帧间隙短暂变 false，两者都会误判成末键就绪（取到过期缓存 →「七千五大」）。
        // 用 last_written_key 做确定性判断：末键投递瞬间记录当前 key，等它变成不同的值，
        // 即说明末键结果已写入缓存。冷启动模式无此问题，沿用 notify / !pending。
        if per_key {
            while nova_notify_rx.try_recv().is_ok() {}
        }
        let mut waited = false;
        // 结果写入缓存 → UI 唤醒的延迟（产品真实体感）。安静期只是评测为保证结果完整
        // 额外等的，不计入体感；notify 到达即相当于产品收到 WM_APP_AI_READY。
        let mut notify_ready_latency: Option<f64> = None;
        if nova_enabled {
            let deadline = Instant::now() + Duration::from_secs(nova_wait_secs);
            let mut done = false;
            let quiet_ms = 400u64;
            let mut last_activity = Instant::now();
            loop {
                if per_key {
                    if last_key_done_latency.is_some() {
                        done = true;
                        break;
                    }
                    // 逐键模式：用 last_written_key 变化判定「末键自己的结果已写入缓存」。
                    // 中间帧的 notify 可能晚到/堆积，不能拿第一条 notify 当末键就绪时间。
                    let cur = session.nova.as_ref().and_then(|n| n.last_written_key());
                    if cur.as_ref() != pre_last_key.as_ref() {
                        if last_key_done_latency.is_none() {
                            if let Some(t0) = last_key_pressed {
                                last_key_done_latency =
                                    Some(t0.elapsed().as_secs_f64() * 1000.0);
                            }
                        }
                        last_activity = Instant::now();
                        pre_last_key = cur;
                        done = true;
                        break;
                    }
                    if nova_notify_rx.try_recv().is_ok() {
                        last_activity = Instant::now();
                    }
                    if last_activity.elapsed().as_millis() >= quiet_ms as u128 {
                        done = true;
                        break;
                    }
                } else {
                    if nova_notify_rx.try_recv().is_ok() {
                        done = true;
                        break;
                    }
                    let pending = session.nova.as_ref().map(|n| n.result_pending()).unwrap_or(false);
                    if !pending {
                        done = true;
                        break;
                    }
                }
                if Instant::now() >= deadline {
                    break;
                }
                std::thread::sleep(Duration::from_millis(2));
            }
            if done {
                waited = true;
            } else {
                timeouts += 1;
            }
        }
        if ai_on {
            let ai_wait_ms: u64 = env::var("NOVA_EVAL_AI_WAIT_MS")
                .ok()
                .and_then(|s| s.parse().ok())
                .unwrap_or(3000);
            match notify_rx.recv_timeout(Duration::from_millis(ai_wait_ms)) {
                Ok(()) => {
                    waited = true;
                    notified += 1;
                    if let Some(t0) = ai_last_key_pressed {
                        let ms = t0.elapsed().as_secs_f64() * 1000.0;
                        last_key_latencies.push(ms);
                        case_latency_ms = Some(ms);
                    }
                }
                Err(_) => timeouts += 1,
            }
        }
        let vm = if waited {
            session.refresh_candidates_after_ai()
        } else {
            session.build_view_model()
        };
        // 末键延迟：逐键模式取「末键按下 → 末键自己的结果写入缓存」；冷启动模式优先用
        // notify 唤醒时间，没有 notify 时回退到候选就绪时间。必须在下面的重复刷新之前量，
        // 否则会把抖动统计的额外重排算进延迟。
        if let Some(ms) = last_key_done_latency {
            last_key_latencies.push(ms);
            case_latency_ms = Some(ms);
        } else if let Some(ms) = notify_ready_latency {
            last_key_latencies.push(ms);
            case_latency_ms = Some(ms);
        } else if let Some(t0) = last_key_pressed {
            let ms = t0.elapsed().as_secs_f64() * 1000.0;
            last_key_latencies.push(ms);
            case_latency_ms = Some(ms);
        }
        let top = rerank_picked.unwrap_or_else(|| {
            vm.visible_candidates
                .first()
                .map(|c| strip_ws(&c.text))
                .unwrap_or_default()
        });
        if report_jitter {
            if let Some(pre) = pre_top.as_deref() {
                jitter_n += 1;
                if pre != top {
                    jitter_jumps += 1;
                    let gold = strip_ws(&case.sentence);
                    match (pre == gold, top == gold) {
                        (false, true) => jitter_fix += 1,
                        (true, false) => jitter_break += 1,
                        _ => jitter_neither += 1,
                    }
                }
            }
            // 同一会话再刷新两次：候选已经定型，首位若还在动说明缓存/重排不稳定。
            let mut flaps = 0usize;
            let mut cur = top.clone();
            for _ in 0..2 {
                let vm2 = if waited {
                    session.refresh_candidates_after_ai()
                } else {
                    session.build_view_model()
                };
                let t2 = vm2
                    .visible_candidates
                    .first()
                    .map(|c| strip_ws(&c.text))
                    .unwrap_or_default();
                if t2 != cur {
                    flaps += 1;
                    cur = t2;
                }
            }
            if flaps > 0 {
                repeat_flap_cases += 1;
            }
            repeat_flaps += flaps;
            writeln!(
                out,
                "{}\t{}\t{}\t{}\t{}",
                case.id,
                top,
                pre_top.as_deref().unwrap_or(""),
                (pre_top.as_deref().map(|p| p != top).unwrap_or(false)) as usize,
                flaps
            )
            .expect("write result");
        } else {
            writeln!(out, "{}\t{}", case.id, top).expect("write result");
        }
        if emit_latency {
            writeln!(out, "#lat\t{}\t{}", case.id, case_latency_ms.unwrap_or(-1.0).round() as i64)
                .expect("write latency");
        }
        case_latency_ms = None;
        nova_scheduler = session.nova.take();
        // 与产品端 finish() 的 reset_tree_async 对齐：tree_lm 前缀节点跨句累积会让
        // flush 越来越慢、长句打分超时。评测换句时同步清树（注释明确支持"评测换句"），
        // 保证每句都从空树开始，速度口径与真实逐键输入一致。
        if let Some(nova) = nova_scheduler.as_ref() {
            nova.reset_tree();
        }
        if (idx + 1) % 500 == 0 {
            eprintln!("{} / {}  {:.1?}", idx + 1, cases.len(), started.elapsed());
        }
    }
    out.flush().expect("flush");
    if report_jitter && jitter_n > 0 {
        eprintln!(
            "jitter: n={} jumps={} ({:.1}%) fix={} break={} neither={} | repeat-refresh flaps={} ({} cases)",
            jitter_n,
            jitter_jumps,
            100.0 * jitter_jumps as f64 / jitter_n as f64,
            jitter_fix,
            jitter_break,
            jitter_neither,
            repeat_flaps,
            repeat_flap_cases
        );
    }
    eprintln!(
        "done: {} cases in {:.1?}, ai notified {}, ai timeouts {}",
        cases.len(),
        started.elapsed(),
        notified,
        timeouts
    );
    if !last_key_latencies.is_empty() {
        let mut xs = last_key_latencies.clone();
        xs.sort_by(|a, b| a.partial_cmp(b).unwrap());
        let p50: f64 = xs[xs.len() / 2];
        let p95: f64 = xs[(xs.len() * 95 / 100).min(xs.len() - 1)];
        let avg: f64 = xs.iter().sum::<f64>() / xs.len() as f64;
        let vmin: f64 = xs[0];
        let vmax: f64 = xs[xs.len() - 1];
        let n = xs.len();
        eprintln!(
            "last-key latency: min={:.0} p50={:.0} p95={:.0} avg={:.0} max={:.0} ms (n={})",
            vmin, p50, p95, avg, vmax, n
        );
    }
}
