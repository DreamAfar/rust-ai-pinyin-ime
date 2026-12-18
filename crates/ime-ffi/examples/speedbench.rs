//! 与星语 librime 回放同口径的逐键速度基准。
//!
//!   cargo run -p ime-ffi --example speedbench --features llama-dlopen --release -- \
//!       <词库.bin> <gpt2.gguf> <charmap.tsv> <keys> <目标候选> [轮数]
//!
//! 后端选择：`IME_NOVA_BACKEND=tree`（默认，需 nova_tree_shim.dll + 完整 156 张量模型）
//! 或 `IME_NOVA_BACKEND=llama`（需 ime_llm_shim.dll + 精简 148 张量模型）。
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Instant;

use ime_ffi::{ImeEngine, IME_KEY_CHAR};

fn top_texts(view: &str, n: usize) -> Vec<String> {
    let Ok(value) = serde_json::from_str::<serde_json::Value>(view) else {
        return Vec::new();
    };
    value
        .get("visible_candidates")
        .or_else(|| value.get("view").and_then(|v| v.get("visible_candidates")))
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .take(n)
                .filter_map(|c| c.get("text").and_then(|t| t.as_str()).map(str::to_string))
                .collect()
        })
        .unwrap_or_default()
}

fn now_elapsed(t: &Instant) -> f64 {
    t.elapsed().as_secs_f64() * 1e3
}

fn stat(label: &str, values: &mut [f64]) {
    if values.is_empty() {
        println!("[time] {label:<20} n=0");
        return;
    }
    values.sort_by(|a, b| a.total_cmp(b));
    let n = values.len();
    let mean = values.iter().sum::<f64>() / n.max(1) as f64;
    let p50 = values[n / 2];
    println!(
        "[time] {label:<20} n={n:<3} mean {mean:8.1} ms | p50 {p50:8.1} | min {:8.1} | max {:8.1}",
        values[0],
        values[n - 1]
    );
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.len() < 5 {
        eprintln!(
            "用法: speedbench <词库.bin> <gpt2.gguf> <charmap.tsv> <keys> <目标候选> [轮数]"
        );
        std::process::exit(2);
    }
    let lexicon = Path::new(&args[0]);
    let model = Path::new(&args[1]);
    let charmap = Path::new(&args[2]);
    let keys = &args[3];
    let target = &args[4];
    let trials: usize = args.get(5).and_then(|s| s.parse().ok()).unwrap_or(6);

    println!("[load] 词库 {}", lexicon.display());
    let engine = ImeEngine::open(lexicon, None).unwrap_or_else(|e| {
        eprintln!("打开引擎失败: {e}");
        std::process::exit(1);
    });
    engine
        .configure(r#"{"shuangpin":"xiaohe","emoji":false}"#)
        .unwrap_or_else(|e| {
            eprintln!("配置小鹤双拼失败: {e}");
            std::process::exit(1);
        });
    let t = Instant::now();
    engine
        .load_nova(model, charmap, 20)
        .unwrap_or_else(|e| {
            eprintln!("加载 Nova 失败: {e}");
            std::process::exit(1);
        });
    println!("[load] Nova {:.0} ms, model {}", t.elapsed().as_secs_f64() * 1e3, model.display());
    assert!(engine.is_nova_loaded());

    let ready = Arc::new(AtomicBool::new(false));
    let flag = Arc::clone(&ready);
    engine.set_notify(Some(Arc::new(move || flag.store(true, Ordering::Release))));

    let mut per_key = Vec::new();
    let mut to_first = Vec::new();
    let mut to_target = Vec::new();
    let mut whole = Vec::new();
    let mut hits = 0;
    let mut last_texts = Vec::new();

    let gap_ms: u64 = std::env::var("BENCH_GAP_MS")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(0);
    let fresh = std::env::var("BENCH_FRESH").is_ok();
    // 让每轮走不同的上文，避免命中 NovaScheduler 的结果缓存；打分器本身不重装，
    // 这样 tree_lm 的跨击键 beam 缓存仍能在同一轮内生效。
    let vary_context = std::env::var("BENCH_VARY_CONTEXT").is_ok();
    let key_gap_ms: u64 = std::env::var("BENCH_KEY_GAP_MS")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(0);
    for trial in 0..trials {
        if gap_ms > 0 && trial > 0 {
            std::thread::sleep(std::time::Duration::from_millis(gap_ms));
        }
        if vary_context {
            engine.set_context(Some(&format!("第{trial}轮")));
        }
        if fresh && trial > 0 {
            engine.unload_nova();
            engine.load_nova(model, charmap, 20).unwrap_or_else(|e| {
                eprintln!("重载 Nova 失败: {e}");
                std::process::exit(1);
            });
            engine.set_notify(Some(Arc::new({
                let flag = Arc::clone(&ready);
                move || flag.store(true, Ordering::Release)
            })));
        }
        ready.store(false, Ordering::Release);
        engine.reset();
        let t_start = Instant::now();
        let mut t_last = t_start;
        for ch in keys.chars() {
            engine.key(IME_KEY_CHAR, ch as u32);
            if key_gap_ms > 0 {
                std::thread::sleep(std::time::Duration::from_millis(key_gap_ms));
            }
            t_last = Instant::now();
        }
        per_key.push(t_last.duration_since(t_start).as_secs_f64() * 1e3);

        let timeout_ms: u64 = std::env::var("BENCH_TIMEOUT_MS")
            .ok()
            .and_then(|s| s.parse().ok())
            .unwrap_or(5000);
        let deadline = t_last + std::time::Duration::from_millis(timeout_ms);
        let mut first_seen = None;
        let mut hit = None;
        loop {
            if ready.swap(false, Ordering::AcqRel) {
                engine.refresh_after_ai();
            }
            let view = engine.view();
            let texts = top_texts(&view, 8);
            let now = Instant::now();
            if !texts.is_empty() {
                if first_seen.is_none() {
                    first_seen = Some(now.duration_since(t_last).as_secs_f64() * 1e3);
                }
                if texts.iter().any(|t| t == target) {
                    hit = Some(now.duration_since(t_last).as_secs_f64() * 1e3);
                    last_texts = texts;
                    hits += 1;
                    break;
                }
                last_texts = texts;
            }
            if now >= deadline {
                break;
            }
            std::thread::sleep(std::time::Duration::from_micros(200));
        }
        if let Some(ms) = first_seen {
            to_first.push(ms);
        }
        if let Some(ms) = hit {
            to_target.push(ms);
        }
        whole.push(Instant::now().duration_since(t_start).as_secs_f64() * 1e3);
        println!(
            "[trial {trial}] hit={} last->target={:.1} ms",
            hit.is_some(),
            hit.unwrap_or_else(|| now_elapsed(&t_last))
        );
    }

    println!("keys         : {keys}");
    println!("target       : {target}");
    println!("trials       : {trials}, hit={hits}");
    println!("final top8   : {last_texts:?}");
    stat("per-key total", &mut per_key);
    stat("last->first", &mut to_first);
    stat("last->target", &mut to_target);
    stat("whole trial", &mut whole);
}
