//! 构建用于 A/B 评测的 `AIMELX03` 词库镜像。
//!
//! 三种模式：
//! 1. 默认（整库替换）：万象 7 表（zi/jichu/cuoyin/duoyin/diming/mingren/yiren）+ 基线同款英文/bigram。
//! 2. `--hybrid-chars <chars.dict.yaml>`：万象 6 张词表 + 基线单字表/校准/caps。
//! 3. `--absorb <scale>`（吸收万象增量）：**完全复刻 `lexicon-builder` 默认基线流水线**，再把万象词表
//!    作为补充词表加载（`load_rime_dict_file_supplement`，只新增基线里没有的词条文本，已有词条权重不动）。
//!
//! 用法：
//!   wxlex <out.bin> <wanxiang_rime_dir> [--absorb <scale>] [--absorb-tables jichu,cuoyin,...]
//!         [--with-caps] [--with-char-calib] [--hybrid-chars <chars.dict.yaml>]

use ime_lexicon::{CompiledLexicon, DomainTag, MultiSourceBuilder};
use std::path::PathBuf;
use std::time::Instant;

const WANXIANG_TABLES: [&str; 7] = [
    "zi", "jichu", "cuoyin", "duoyin", "diming", "mingren", "yiren",
];
const WANXIANG_WORD_TABLES: [&str; 6] = [
    "jichu", "cuoyin", "duoyin", "diming", "mingren", "yiren",
];

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.len() < 2 {
        eprintln!(
            "usage: wxlex <out.bin> <wanxiang_rime_dir> [--absorb <scale>] [--absorb-tables a,b,c] [--with-caps] [--with-char-calib] [--hybrid-chars <chars.dict.yaml>]"
        );
        std::process::exit(2);
    }
    let out = PathBuf::from(&args[0]);
    let wx_dir = PathBuf::from(&args[1]);
    let with_caps = args.iter().any(|a| a == "--with-caps");
    let with_char_calib = args.iter().any(|a| a == "--with-char-calib");
    let hybrid_chars = args
        .iter()
        .position(|a| a == "--hybrid-chars")
        .and_then(|i| args.get(i + 1))
        .map(PathBuf::from);
    let absorb_scale: Option<f64> = args
        .iter()
        .position(|a| a == "--absorb")
        .and_then(|i| args.get(i + 1))
        .and_then(|s| s.parse::<f64>().ok());
    let absorb_tables: Vec<String> = args
        .iter()
        .position(|a| a == "--absorb-tables")
        .and_then(|i| args.get(i + 1))
        .map(|s| s.split(',').map(|t| t.trim().to_string()).collect())
        .unwrap_or_else(|| WANXIANG_WORD_TABLES.iter().map(|s| s.to_string()).collect());

    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .parent()
        .unwrap()
        .to_path_buf();
    let seed_dir = root.join("data/seed");
    let raw_dir = root.join("data/raw");

    let start = Instant::now();
    let mut builder = MultiSourceBuilder::new();

    if let Some(scale) = absorb_scale {
        // 复刻 lexicon-builder 默认基线流水线
        builder.load_rime_dict_file(seed_dir.join("rime_ice.base.dict.yaml"), 10.0, DomainTag::General)?;
        builder.load_english_dict_file(seed_dir.join("melt_eng.dict.yaml"), 10.0)?;
        let mut raw_dicts: Vec<(String, PathBuf)> = Vec::new();
        let mut raw_supplements: Vec<(String, PathBuf)> = Vec::new();
        let mut raw_bigrams: Vec<(String, PathBuf)> = Vec::new();
        let mut raw_char_calibs: Vec<(String, PathBuf)> = Vec::new();
        for entry in std::fs::read_dir(&raw_dir)? {
            let path = entry?.path();
            let name = path.file_name().and_then(|s| s.to_str()).unwrap_or("");
            if name.starts_with('.') {
                continue;
            }
            if name.ends_with(".supplement.dict.yaml") {
                raw_supplements.push((name.to_string(), path));
            } else if name.ends_with(".dict.yaml") {
                raw_dicts.push((name.to_string(), path));
            } else if name.ends_with(".bigram.tsv") {
                raw_bigrams.push((name.to_string(), path));
            } else if name.ends_with(".char_calib.tsv") {
                raw_char_calibs.push((name.to_string(), path));
            }
        }
        raw_dicts.sort();
        raw_supplements.sort();
        raw_bigrams.sort();
        raw_char_calibs.sort();
        for (name, path) in &raw_dicts {
            if name.contains("eng") {
                builder.load_english_dict_file(path, 1.0)?;
            } else {
                builder.load_rime_dict_file(path, 1.0, DomainTag::General)?;
            }
        }
        builder.freeze_normalization();
        for (_, path) in &raw_char_calibs {
            builder.apply_char_calib_file(path)?;
        }
        for (_, path) in &raw_supplements {
            builder.load_rime_dict_file_supplement(path, 0.5, DomainTag::General)?;
        }
        for (_, path) in &raw_bigrams {
            builder.load_bigram_file(path)?;
        }
        builder.load_bigram_file(seed_dir.join("wanxiang.bigram.tsv"))?;
        builder.load_cost_caps_file(seed_dir.join("word_cost_caps.tsv"))?;

        // 吸收：万象词表作为补充词表（只新增基线没有的词条文本，已有词条权重不动）
        for table in &absorb_tables {
            let path = wx_dir.join(format!("wanxiang_{table}.dict.yaml"));
            println!("   [+] 吸收万象词表 (scale={scale}): {}", path.display());
            builder.load_rime_dict_file_supplement(&path, scale, DomainTag::General)?;
        }
    } else {
        // 1. 中文词表；--hybrid-chars 时跳过万象 zi 表，改用基线单字表
        let tables: Vec<&str> = if hybrid_chars.is_some() {
            WANXIANG_TABLES.iter().copied().filter(|t| *t != "zi").collect()
        } else {
            WANXIANG_TABLES.to_vec()
        };
        if let Some(chars) = &hybrid_chars {
            println!("   [+] 基线单字表: {}", chars.display());
            builder.load_rime_dict_file(chars, 1.0, DomainTag::General)?;
        }
        for table in tables {
            let path = wx_dir.join(format!("wanxiang_{table}.dict.yaml"));
            println!("   [+] 万象词表: {}", path.display());
            builder.load_rime_dict_file(&path, 1.0, DomainTag::General)?;
        }
        // 混合方案默认沿用基线的单字校准与词频代价上界
        let with_char_calib = with_char_calib || hybrid_chars.is_some();
        let with_caps = with_caps || hybrid_chars.is_some();

        // 2. 英文混输词表（与基线完全一致）
        builder.load_english_dict_file(seed_dir.join("melt_eng.dict.yaml"), 10.0)?;
        builder.load_english_dict_file(raw_dir.join("melt_eng_full.dict.yaml"), 1.0)?;

        // 3. Bigram（与基线完全一致）
        let mut raw_bigrams: Vec<(String, PathBuf)> = Vec::new();
        for entry in std::fs::read_dir(&raw_dir)? {
            let path = entry?.path();
            let name = path.file_name().and_then(|s| s.to_str()).unwrap_or("");
            if !name.starts_with('.') && name.ends_with(".bigram.tsv") {
                raw_bigrams.push((name.to_string(), path));
            }
        }
        raw_bigrams.sort();
        for (_, path) in &raw_bigrams {
            println!("   [+] Bigram: {}", path.display());
            builder.load_bigram_file(path)?;
        }
        builder.load_bigram_file(seed_dir.join("wanxiang.bigram.tsv"))?;

        if with_char_calib {
            println!("   [+] 单字校准: libime_sc.char_calib.tsv");
            builder.apply_char_calib_file(raw_dir.join("libime_sc.char_calib.tsv"))?;
        }
        if with_caps {
            println!("   [+] 代价上界: word_cost_caps.tsv");
            builder.load_cost_caps_file(seed_dir.join("word_cost_caps.tsv"))?;
        }
    }

    let lexicon = builder.build();
    lexicon.save_to_file(&out)?;
    let loaded = CompiledLexicon::load_mmap(&out)?;
    loaded.verify()?;
    let cn = loaded.entries().filter(|e| !e.is_english()).count();
    let en = loaded.entries().filter(|e| e.is_english()).count();
    println!(
        "done: cn={} en={} bigrams={} -> {} ({:.1?})",
        cn,
        en,
        loaded.bigram_count(),
        out.display(),
        start.elapsed()
    );
    Ok(())
}
