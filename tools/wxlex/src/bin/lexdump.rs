//! 查询词库镜像里的词条（按文本或音节键），对比两份词库的 cost / raw_weight。
//! 用法: lexdump <lexicon.bin> <query> [<query>...]

use ime_lexicon::CompiledLexicon;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.len() < 2 {
        eprintln!("usage: lexdump <lexicon.bin> <query>...");
        std::process::exit(2);
    }
    let lex = CompiledLexicon::load_mmap(&args[0])?;
    for q in &args[1..] {
        let mut hits: Vec<_> = lex
            .entries()
            .filter(|e| e.text() == q.as_str() || e.syllable_key() == q.as_str())
            .collect();
        hits.sort_by(|a, b| a.cost().total_cmp(&b.cost()));
        if hits.is_empty() {
            println!("{q}\t<not found>");
            continue;
        }
        for e in hits.iter().take(6) {
            println!(
                "{}\t{}\t{}\tcost={:.3}\traw={:.1}",
                q,
                e.text(),
                e.syllable_key(),
                e.cost(),
                e.raw_weight()
            );
        }
    }
    Ok(())
}
