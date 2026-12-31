//! 评测辅助：用 `LlmScorer`（llama.cpp 动态/静态后端）给每个用例的候选逐条打分并写出分数。
//! 仅作离线评测用，不进入产品路径。
//!
//! 用法:
//!   lmrank --model M.gguf --input cases.tsv --output scores.tsv [--threads N] [--ctx N]
//! cases.tsv 每行: id \t context \t cand1 \t cand2 ...

use ime_llm::{LlmOptions, LlmScorer};
use std::io::{BufRead, BufReader, BufWriter, Write};

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let mut model = String::new();
    let mut input = String::new();
    let mut output = String::new();
    let mut options = LlmOptions::default();
    let mut it = args.iter().skip(1);
    while let Some(arg) = it.next() {
        let mut next = || {
            it.next().cloned().unwrap_or_else(|| {
                eprintln!("参数 {arg} 缺少取值");
                std::process::exit(2);
            })
        };
        match arg.as_str() {
            "--model" => model = next(),
            "--input" => input = next(),
            "--output" => output = next(),
            "--threads" => options.threads = next().parse().unwrap_or(0),
            "--ctx" => options.context_size = next().parse().unwrap_or(256),
            other => {
                eprintln!("未知参数 {other}");
                std::process::exit(2);
            }
        }
    }
    if model.is_empty() || input.is_empty() || output.is_empty() {
        eprintln!("用法: lmrank --model M.gguf --input cases.tsv --output scores.tsv [--threads N] [--ctx N]");
        std::process::exit(2);
    }
    let scorer = match LlmScorer::load(&model, options) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("加载失败: {e}");
            std::process::exit(1);
        }
    };
    let reader = BufReader::new(std::fs::File::open(&input).expect("open input"));
    let mut writer = BufWriter::new(std::fs::File::create(&output).expect("create output"));
    let mut n = 0usize;
    let mut times = Vec::new();
    for line in reader.lines() {
        let line = line.expect("read line");
        if line.trim().is_empty() {
            continue;
        }
        let fields: Vec<&str> = line.split('\t').collect();
        if fields.len() < 3 {
            continue;
        }
        let (id, context, candidates) = (fields[0], fields[1], &fields[2..]);
        let t0 = std::time::Instant::now();
        match scorer.score(context, candidates) {
            Ok(scores) => {
                let ms = t0.elapsed().as_secs_f64() * 1000.0;
                times.push(ms);
                write!(writer, "{id}\t").unwrap();
                for (i, s) in scores.iter().enumerate() {
                    if i > 0 {
                        write!(writer, ",").unwrap();
                    }
                    write!(writer, "{s:.6}").unwrap();
                }
                writeln!(writer, "\t{ms:.2}").unwrap();
            }
            Err(e) => eprintln!("[score] {id}: {e}"),
        }
        n += 1;
        if n % 50 == 0 {
            eprintln!("done {n}");
            writer.flush().unwrap();
        }
    }
    writer.flush().unwrap();
    if !times.is_empty() {
        times.sort_by(|a, b| a.total_cmp(b));
        let p = |q: f64| times[((times.len() - 1) as f64 * q).round() as usize];
        let avg = times.iter().sum::<f64>() / times.len() as f64;
        eprintln!(
            "latency n={} p50={:.1}ms p95={:.1}ms avg={:.1}ms max={:.1}ms",
            times.len(),
            p(0.5),
            p(0.95),
            avg,
            *times.last().unwrap()
        );
    }
    eprintln!("finished {n} cases");
}
