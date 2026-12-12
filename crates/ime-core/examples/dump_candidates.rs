//! 候选转储工具：给差分测试用。
//!
//! 读语料（每行 `input` 或 `input<TAB>context`），输出
//! `input<TAB>context<TAB>top1<TAB>top5用|分隔<TAB>候选数`。
//!
//! 用法：
//!   cargo run -q --release -p ime-core --example dump_candidates -- <语料.tsv> [选项]
//!
//! 选项：
//!   --shuangpin <方案>   小鹤/Xiaohe、自然码/Ziranma、微软/MsPy、搜狗/Sogou、
//!                        紫光/Ziguang、智能ABC/Abc、拼音加加/Pyjj；默认全拼
//!   --limit <N>          只处理前 N 行
//!   --user-dict <路径>   载入个人词库（默认空，保证两端起点一致）
//!   --lexicon <路径>     直接指定词库文件（默认用 workspace 的 data/compiled）
//!   --top <N>            输出前 N 个候选（默认 5）

use ime_core::pinyin::ShuangpinScheme;
use ime_core::{AppScene, ImeCoreEngine, UserDict};
use ime_lexicon::CompiledLexicon;
use std::io::{BufRead, BufReader, Write};
use std::path::PathBuf;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 2 {
        eprintln!("用法: dump_candidates <语料.tsv> [--shuangpin <方案>] [--limit N] [--user-dict <路径>] [--top N]");
        std::process::exit(2);
    }
    let corpus = &args[1];
    let mut scheme = ShuangpinScheme::None;
    let mut limit = usize::MAX;
    let mut user_dict_path: Option<String> = None;
    let mut lexicon_path: Option<String> = None;
    let mut top = 5usize;

    let mut i = 2;
    while i < args.len() {
        match args[i].as_str() {
            "--shuangpin" => {
                i += 1;
                // 两端 parse 的大小写归一不一致，这里统一转小写再传
                scheme = ShuangpinScheme::parse(&args[i].to_ascii_lowercase());
            }
            "--limit" => {
                i += 1;
                limit = args[i].parse().expect("--limit 需要数字");
            }
            "--top" => {
                i += 1;
                top = args[i].parse().expect("--top 需要数字");
            }
            "--user-dict" => {
                i += 1;
                user_dict_path = Some(args[i].clone());
            }
            "--lexicon" => {
                i += 1;
                lexicon_path = Some(args[i].clone());
            }
            other => panic!("未知参数: {other}"),
        }
        i += 1;
    }

    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .parent()
        .unwrap()
        .to_path_buf();
    let lexicon = match lexicon_path {
        Some(p) => CompiledLexicon::load_mmap(&p).expect("加载指定词库失败"),
        None => CompiledLexicon::load_or_build_default(&root).expect("加载词库失败"),
    };
    let mut engine = ImeCoreEngine::new(lexicon);
    engine.set_shuangpin(scheme);
    if let Some(p) = user_dict_path {
        engine.user_dict = UserDict::load_from_file(&p).expect("加载个人词库失败");
    }

    let file = std::fs::File::open(corpus).expect("打不开语料文件");
    let out = std::io::stdout();
    let mut out = std::io::BufWriter::new(out.lock());

    let mut count = 0usize;
    for line in BufReader::new(file).lines() {
        let line = line.expect("读行失败");
        if line.starts_with('#') || line.trim().is_empty() {
            continue;
        }
        if count >= limit {
            break;
        }
        let mut parts = line.split('\t');
        let input = parts.next().unwrap_or("").trim();
        let context = parts.next().unwrap_or("").trim();
        if input.is_empty() {
            continue;
        }
        let res = engine.decode(input, AppScene::General, context);
        let texts: Vec<String> = res
            .candidates
            .iter()
            .take(top)
            .map(|c| c.text.clone())
            .collect();
        let top1 = texts.first().cloned().unwrap_or_default();
        writeln!(
            out,
            "{}\t{}\t{}\t{}\t{}",
            input,
            context,
            top1,
            texts.join("|"),
            res.candidates.len()
        )
        .expect("写输出失败");
        count += 1;
    }
    out.flush().ok();
    eprintln!("已处理 {count} 条");
}
