//! eval1 准确率评测（走 ime-ffi 真实路径 + tree_lm 完整模型）。
//!
//!   cargo run -p ime-ffi --example nova_eval_tree --features llama-dlopen,nova-tree --release -- \
//!       <词库.bin> <gpt2.gguf> <charmap.tsv> <nova-eval.tsv> [limit]
//!
//! 标准口径（A/B 必须固定这套参数，否则结果不可比）：
//!   IME_NOVA_BACKEND=tree  IME_NOVA_TREE_CAP=4096  完整 156 张量 gpt2.gguf
//!   NOVA_EVAL_SCHEME=zrm   NOVA_EVAL_CTX=1         eval1 全部 1435 句（快速 A/B 用 limit=200）
//!   逐键连续输入，无人为击键间隔；末键后轮询到模型回包再判首选。
//!   这一套与星语「eval1 / zrm / 带上文」的归一化口径对齐。
//!
//! 环境变量：
//!   IME_NOVA_BACKEND=tree|llama       默认 tree
//!   IME_NOVA_TREE_SHIM                垫片路径
//!   IME_NOVA_TREE_CAP                 前缀树节点上限（默认 4096）
//!   NOVA_EVAL_SCHEME=zrm|xiaohe|pinyin 默认 zrm（用 eval 数据的 zrm 按键列）
//!   NOVA_EVAL_CTX=1                   是否带 context 列（默认 0）
//!   NOVA_EVAL_WAIT_MS                 末键后等待模型的最长时间（默认 8000）
//!   NOVA_EVAL_RESET_TREE=1            每句前安全重置前缀树（默认关闭，贴合产品路径）
//!
//! 逐句只取最终首选（Nova 结果异步回来后 refresh），统计与参考句完全一致的比例。

use std::fs::File;
use std::io::{BufRead, BufReader, BufWriter, Write};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use ime_ffi::{ImeEngine, IME_KEY_CHAR};

struct Case {
    id: String,
    sentence: String,
    code: String,
    context: String,
}

fn strip_ws(s: &str) -> String {
    s.chars().filter(|c| !c.is_whitespace()).collect()
}

fn load_cases(path: &str, limit: usize) -> Vec<Case> {
    let file = File::open(path).expect("open dataset");
    let mut rows = Vec::new();
    let scheme = std::env::var("NOVA_EVAL_SCHEME").unwrap_or_else(|_| "zrm".to_string());
    for (i, line) in BufReader::new(file).lines().enumerate() {
        let line = line.expect("read line");
        let cols: Vec<&str> = line.split('\t').collect();
        if i == 0 || cols.len() < 7 {
            continue;
        }
        if cols[1] != "eval1" {
            continue;
        }
        if limit > 0 && rows.len() >= limit {
            break;
        }
        let code = if scheme == "pinyin" {
            cols[5]
        } else {
            cols[4]
        };
        rows.push(Case {
            id: cols[0].to_string(),
            sentence: strip_ws(cols[3]),
            code: strip_ws(code),
            context: cols[6].to_string(),
        });
    }
    rows
}

fn top_text(view: &str) -> Option<String> {
    let value = serde_json::from_str::<serde_json::Value>(view).ok()?;
    value
        .get("visible_candidates")
        .or_else(|| value.get("view").and_then(|v| v.get("visible_candidates")))
        .and_then(|v| v.as_array())
        .and_then(|arr| arr.first())
        .and_then(|c| c.get("text").and_then(|t| t.as_str()).map(str::to_string))
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.len() < 4 {
        eprintln!(
            "用法: nova_eval_tree <词库.bin> <gpt2.gguf> <charmap.tsv> <nova-eval.tsv> [limit]"
        );
        std::process::exit(2);
    }
    let lexicon = Path::new(&args[0]);
    let model = Path::new(&args[1]);
    let charmap = Path::new(&args[2]);
    let dataset = &args[3];
    let limit: usize = args.get(4).and_then(|s| s.parse().ok()).unwrap_or(0);

    let scheme = std::env::var("NOVA_EVAL_SCHEME").unwrap_or_else(|_| "zrm".to_string());
    let use_ctx = std::env::var("NOVA_EVAL_CTX").map(|v| v == "1").unwrap_or(false);
    let wait_ms: u64 = std::env::var("NOVA_EVAL_WAIT_MS")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(8000);

    let cases = load_cases(dataset, limit);
    eprintln!("dataset={dataset} scheme={scheme} ctx={use_ctx} cases={}", cases.len());

    let engine = ImeEngine::open(lexicon, None).unwrap_or_else(|e| {
        eprintln!("打开引擎失败: {e}");
        std::process::exit(1);
    });
    let cfg = format!(
        r#"{{"shuangpin":"{}","emoji":false}}"#,
        match scheme.as_str() {
            "pinyin" => "none",
            "xiaohe" => "xiaohe",
            _ => "ziranma",
        }
    );
    engine.configure(&cfg).unwrap_or_else(|e| {
        eprintln!("配置双拼失败: {e}");
        std::process::exit(1);
    });
    let t = Instant::now();
    engine.load_nova(model, charmap, 20).unwrap_or_else(|e| {
        eprintln!("加载 Nova 失败: {e}");
        std::process::exit(1);
    });
    eprintln!("load Nova {:.0} ms", t.elapsed().as_secs_f64() * 1e3);
    assert!(engine.is_nova_loaded());

    let ready = Arc::new(AtomicBool::new(false));
    let flag = Arc::clone(&ready);
    engine.set_notify(Some(Arc::new(move || flag.store(true, Ordering::Release))));

    let out_path = std::env::var("NOVA_EVAL_OUT").unwrap_or_else(|_| "nova_eval_tree_out.tsv".to_string());
    let out = BufWriter::new(File::create(&out_path).expect("create output"));
    let mut out = out;
    writeln!(out, "id\tgold\tgot\thit").unwrap();

    let mut hits = 0usize;
    let mut timeouts = 0usize;
    let started = Instant::now();
    for case in &cases {
        ready.store(false, Ordering::Release);
        engine.reset();
        // 默认保留产品的跨句前缀树复用；显式打开时才清树做对照实验。
        if std::env::var("NOVA_EVAL_RESET_TREE").map(|v| v == "1").unwrap_or(false) {
            engine.reset_nova_tree();
        }
        engine.set_context(if use_ctx { Some(&case.context) } else { None });
        let chars: Vec<char> = case.code.chars().collect();
        for ch in &chars {
            engine.key(IME_KEY_CHAR, *ch as u32);
        }
        let deadline = Instant::now() + Duration::from_millis(wait_ms);
        let mut refreshed = false;
        loop {
            if ready.swap(false, Ordering::AcqRel) {
                engine.refresh_after_ai();
                refreshed = true;
            }
            let view = engine.view();
            if let Some(text) = top_text(&view) {
                if text == case.sentence {
                    hits += 1;
                    writeln!(out, "{}\t{}\t{}\t1", case.id, case.sentence, text).unwrap();
                    break;
                }
                // 首个非空候选已经出来且不是目标：模型结果到了（或超时），记一次未命中。
                if refreshed || Instant::now() >= deadline {
                    writeln!(out, "{}\t{}\t{}\t0", case.id, case.sentence, text).unwrap();
                    break;
                }
            }
            if Instant::now() >= deadline {
                timeouts += 1;
                writeln!(out, "{}\t{}\t{}\t0", case.id, case.sentence, "-").unwrap();
                break;
            }
            std::thread::sleep(Duration::from_micros(200));
        }
    }
    let elapsed = started.elapsed().as_secs_f64();
    let n = cases.len().max(1);
    println!(
        "RESULT cases={} hits={} acc={:.2}% timeouts={} elapsed={:.1}s",
        cases.len(),
        hits,
        hits as f64 / n as f64 * 100.0,
        timeouts,
        elapsed
    );
}
