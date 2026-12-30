//! 逐键「组合式」回放：用于 OmniBench 的 Track C/D（compose-test / fluxime 混输边界）。
//!
//! 与 `rust-replay` 的差别：整句赛道（A/B）只关心最后一键的首选候选；而 C/D 的输入是一整段
//! 按键流（含标点、数字、大写英文），中途会不断上屏，所以这里按 `KeyAction` 累积已上屏文本，
//! 末尾再补上尚未上屏的组合首选，得到「用户最终看到的一整行字」。
//!
//! 用法：
//!   compose_replay <tsv> <out.tsv> [ctx|noctx] [limit]
//!
//! TSV 列：id / track / category / gold / zrm / input / context
//! 输入里的空白只当分隔符（原语料用它分隔音节/词），不会真的敲空格。

use ime_ai::{AiPolicy, DualModeAiOrchestrator};
use ime_core::{ImeCoreEngine, ShuangpinScheme};
use ime_lexicon::CompiledLexicon;
use ime_session::{ImePersistentConfig, KeyAction, KeySession, VirtualKey};
use std::env;
use std::fs::File;
use std::io::{BufRead, BufReader, BufWriter, Write};
use std::path::PathBuf;

struct Case {
    id: String,
    input: String,
    context: String,
}

fn load_cases(path: &str, limit: usize) -> Vec<Case> {
    let file = File::open(path).expect("open dataset");
    let mut rows = Vec::new();
    for (i, line) in BufReader::new(file).lines().enumerate() {
        let line = line.expect("read line");
        if i == 0 {
            continue;
        }
        if limit > 0 && rows.len() >= limit {
            break;
        }
        let cols: Vec<&str> = line.split('\t').collect();
        if cols.len() < 7 {
            continue;
        }
        rows.push(Case {
            id: cols[0].to_string(),
            input: cols[5].to_string(),
            context: cols[6].to_string(),
        });
    }
    rows
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.len() < 2 {
        eprintln!("usage: compose_replay <tsv> <out.tsv> [ctx|noctx] [limit]");
        std::process::exit(2);
    }
    let dataset = &args[0];
    let output = &args[1];
    let ctx_on = args.get(2).map(|s| s.as_str()).unwrap_or("ctx") != "noctx";
    let limit: usize = args.get(3).and_then(|s| s.parse().ok()).unwrap_or(0);

    let cases = load_cases(dataset, limit);
    let mut cfg = ImePersistentConfig::load_or_default();
    cfg.shuangpin = ShuangpinScheme::None;
    cfg.ai_config.enabled = false;

    let lexicon_path = env::var("BENCH_LEXICON")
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

    eprintln!("compose replay: ctx={} cases={}", ctx_on, cases.len());
    let mut out = BufWriter::new(File::create(output).expect("create output"));
    let started = std::time::Instant::now();

    for (idx, case) in cases.iter().enumerate() {
        session.cancel_composition();
        session.set_context_before_cursor(if ctx_on { &case.context } else { "" });
        let mut typed = String::new();
        for ch in case.input.chars() {
            if ch.is_whitespace() {
                continue; // 语料里的空白只是音节分隔符
            }
            match session.process_key(VirtualKey::Char(ch)) {
                KeyAction::EatAndCommit { committed_text, .. } => typed.push_str(&committed_text),
                KeyAction::PassThrough => typed.push(ch),
                KeyAction::EatAndUpdateUi(_) => {}
            }
        }
        // 末尾还留在组合里的部分，按当前首选补完
        let vm = session.build_view_model();
        if !vm.preedit_text.is_empty() {
            if let Some(top) = vm.visible_candidates.first() {
                typed.push_str(&top.text);
            }
        }
        writeln!(out, "{}\t{}", case.id, typed).expect("write result");
        if (idx + 1) % 200 == 0 {
            eprintln!("{} / {}  {:.1?}", idx + 1, cases.len(), started.elapsed());
        }
    }
    out.flush().expect("flush");
    eprintln!("done: {} cases in {:.1?}", cases.len(), started.elapsed());
}