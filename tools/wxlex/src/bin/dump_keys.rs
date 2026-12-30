//! 导出词库镜像的全部 (text, syllable_key) 键，用于计算与另一份词库的差集。
//! 用法: dump_keys <lexicon.bin> <out.tsv>

use ime_lexicon::CompiledLexicon;
use std::io::{BufWriter, Write};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.len() < 2 {
        eprintln!("usage: dump_keys <lexicon.bin> <out.tsv>");
        std::process::exit(2);
    }
    let lex = CompiledLexicon::load_mmap(&args[0])?;
    let mut out = BufWriter::new(std::fs::File::create(&args[1])?);
    let mut n = 0usize;
    let mut weight_sum = 0.0f64;
    for e in lex.entries() {
        if e.is_english() {
            continue;
        }
        writeln!(out, "{}\t{}", e.text(), e.syllable_key())?;
        weight_sum += e.raw_weight();
        n += 1;
    }
    out.flush()?;
    println!("dumped {n} chinese keys, weight_sum={weight_sum:.0} -> {}", args[1]);
    Ok(())
}
