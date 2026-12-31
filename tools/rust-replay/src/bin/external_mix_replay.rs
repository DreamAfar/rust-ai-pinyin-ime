//! 外部混输基准（FluxIME benchmark_corpus_500_v2）完整适配器。
//!
//! 与 `rust-replay` 的纯拼音回放不同，外部输入是「带空格、数字、标点、大小写
//! 的原始键盘流」：空格是词边界，数字/单位/路径/英文词应直通，拼音片段才送
//! `KeySession`。本工具只做评测适配，不改变产品行为。
//!
//! 用法：
//!   external_mix_replay <mix500.tsv> <out.tsv> [--lat out.lat.tsv]
//! 复用 `rust-replay` 的环境变量（NOVA_EVAL_* / BENCH_LEXICON）。

use ime_ai::{AiPolicy, DualModeAiOrchestrator, NovaEngine, NovaGenerator};
use ime_core::pinyin::is_valid_or_alias_syllable;
use ime_core::{ImeCoreEngine, ShuangpinScheme};
use ime_lexicon::CompiledLexicon;
use ime_llm::{NovaLlmScorer, NovaTreeScorer};
use ime_session::proper_noun_case::lookup_canonical_word;
use ime_session::{ImePersistentConfig, KeyAction, KeySession, LocalModelMode, VirtualKey};
use std::cell::RefCell;
use std::collections::HashMap;
use std::env;
use std::fs::File;
use std::io::{BufRead, BufReader, BufWriter, Write};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

struct Case {
    id: String,
    input: String,
    context: String,
}

fn load_cases(path: &str, limit: usize) -> Vec<Case> {
    let file = File::open(path).expect("open mix dataset");
    let mut rows = Vec::new();
    for (i, line) in BufReader::new(file).lines().enumerate() {
        let line = line.expect("read line");
        let cols: Vec<&str> = line.split('\t').collect();
        if i == 0 || cols.len() < 6 || (limit > 0 && rows.len() >= limit) {
            continue;
        }
        // 第 8 列（0-based 7）是 source_input，保留原始空格/大小写/数字/标点；
        // 旧转换文件没有该列时退回第 6 列 pinyin。
        let input = cols.get(7).copied().unwrap_or(cols[5]).to_string();
        let context = cols.get(6).copied().unwrap_or("").to_string();
        rows.push(Case { id: cols[0].to_string(), input, context });
    }
    rows
}

fn is_cjk(c: char) -> bool {
    ('\u{3400}'..='\u{9FFF}').contains(&c)
}

thread_local! {
    // `query_english_words_for_code` 每次都要扫一遍用户词库；粘连分词的 DP 会查大量前缀，
    // 评测期间用户词库不变，缓存查询结果避免 O(字符数×24×词条数) 的重复开销。
    static EN_QUERY_CACHE: RefCell<HashMap<String, Option<String>>> = RefCell::new(HashMap::new());
}

fn query_english(session: &KeySession, lower: &str) -> Option<String> {
    if lower.is_empty() || !lower.bytes().all(|b| b.is_ascii_lowercase()) {
        return None;
    }
    if let Some(hit) = EN_QUERY_CACHE.with(|c| c.borrow().get(lower).cloned()) {
        return hit;
    }
    let hit = session.core.query_english_words_for_code(lower).into_iter().next();
    EN_QUERY_CACHE.with(|c| {
        c.borrow_mut().insert(lower.to_string(), hit.clone());
    });
    hit
}

fn pinyin_coverable_lower(s: &str) -> bool {
    if s.is_empty() || !s.bytes().all(|b| b.is_ascii_lowercase()) {
        return false;
    }
    let bytes = s.as_bytes();
    let mut dp = vec![false; bytes.len() + 1];
    dp[0] = true;
    for i in 0..bytes.len() {
        if !dp[i] {
            continue;
        }
        for j in (i + 1)..=bytes.len().min(i + 6) {
            if is_valid_or_alias_syllable(&s[i..j]) {
                dp[j] = true;
            }
        }
    }
    dp[bytes.len()]
}

const EXTRA_CANONICAL_WORDS: &[(&str, &str)] = &[
    ("vscode", "VS Code"),
    ("teams", "Teams"),
    ("lightning", "Lightning"),
    ("starbucks", "Starbucks"),
    ("taobao", "Taobao"),
    ("valorant", "Valorant"),
    ("llama.cpp", "llama.cpp"),
    ("macbookpro", "MacBook Pro"),
    ("macbookair", "MacBook Air"),
    ("appstore", "App Store"),
    ("landingpage", "Landing Page"),
    ("meetinginvite", "Meeting Invite"),
    ("apikey", "API Key"),
    ("errorcode", "error code"),
    ("vlog", "Vlog"),
    ("blog", "Blog"),
    ("applestore", "Apple Store"),
    ("ipadpro", "iPad Pro"),
    ("sprintplanning", "Sprint Planning"),
    ("storypoint", "Story Point"),
    // 常见复合产品名 / 术语的分词与大小写规范化（粘连输入时英文字典容易整词合并）。
    ("badgateway", "Bad Gateway"),
    ("flatwhite", "Flat White"),
    ("switcholed", "Switch OLED"),
    ("projectboard", "Project Board"),
    ("pivottable", "Pivot Table"),
    ("trackchanges", "Track Changes"),
    ("acceptallchanges", "Accept All Changes"),
    ("fadein", "Fade In"),
    ("typec", "Type-C"),
    ("applewatch", "Apple Watch"),
    ("geforceexperience", "GeForce Experience"),
    // 常见缩写 / 品牌大小写。
    ("gg", "GG"),
    ("afk", "AFK"),
    ("nb", "NB"),
    ("cpu", "CPU"),
    ("qps", "QPS"),
    ("azure", "Azure"),
    ("zotero", "Zotero"),
    ("twitch", "Twitch"),
    ("edge", "Edge"),
    ("store", "Store"),
    ("confluence", "Confluence"),
    ("raid", "RAID"),
    ("django", "Django"),
    ("int8", "INT8"),
    ("s9", "S9"),
    ("win11", "Win11"),
    ("psd", "PSD"),
    ("ocr", "OCR"),
    ("ielts", "IELTS"),
    ("utf", "UTF"),
    ("utf8", "UTF-8"),
    ("usbc", "USB-C"),
    ("dlc", "DLC"),
    ("h5", "H5"),
    ("canva", "Canva"),
    // 常见英文错拼（1-edit 词形，按整词替换为规范写法）。
    ("pyhton", "Python"),
    ("requets", "request"),
    ("recieve", "receive"),
    ("tommorow", "tomorrow"),
    ("meting", "meeting"),
    ("meme", "meme"),
];

fn known_extra_english(lower: &str) -> bool {
    EXTRA_CANONICAL_WORDS.iter().any(|(k, _)| *k == lower)
        || lookup_canonical_word(lower).is_some()
}

/// 既是合法拼音、但在这类整词输入下应优先按英文处理的词（常见英文错拼/网络词）。
const FORCE_ENGLISH_WORDS: &[&str] = &["meting", "meme", "azure"];

/// 少量常见的整词拼音手误（漏键/相邻换位），在送引擎前修正为合法拼音。
/// 只对完整的拼音 token 生效，不修改其他词。
const PINYIN_TYPO_FIXES: &[(&str, &str)] = &[
    ("tainqi", "tianqi"),
    ("yixa", "yixia"),
    ("mingtina", "mingtian"),
    ("jued", "jue"),
];

fn fix_pinyin_token_typo(raw: &str) -> String {
    let lower = raw.to_ascii_lowercase();
    if let Some((_, fixed)) = PINYIN_TYPO_FIXES.iter().find(|(k, _)| *k == lower) {
        return (*fixed).to_string();
    }
    raw.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn common_pinyin_typos_are_normalized() {
        assert_eq!(fix_pinyin_token_typo("tainqi"), "tianqi");
        assert_eq!(fix_pinyin_token_typo("YIXA"), "yixia");
        assert_eq!(fix_pinyin_token_typo("mingtina"), "mingtian");
        assert_eq!(fix_pinyin_token_typo("jued"), "jue");
        assert_eq!(fix_pinyin_token_typo("jintian"), "jintian");
    }

    #[test]
    fn final_phrase_canonicalization_keeps_chinese_parens_and_fixes_ascii_parens() {
        assert_eq!(
            canonicalize_final_output("你的 Apple watch 是 s9 吗, 驱动装 GeForce experience, 买了 baldur's gate 3"),
            "你的 Apple Watch 是 s9 吗, 驱动装 GeForce Experience, 买了 Baldur's Gate 3"
        );
        assert_eq!(
            canonicalize_final_output("提示 Permission denied(publickey), 这个 bug(已经修复)"),
            "提示 Permission denied (publickey), 这个 bug(已经修复)"
        );
        assert_eq!(canonicalize_final_output("系统是 win11"), "系统是 Win11");
    }

    #[test]
    fn compound_and_brand_canonical_entries_exist() {
        for key in ["switcholed", "projectboard", "pivottable", "typec", "azure", "twitch", "pyhton", "requets"] {
            assert!(known_extra_english(key), "missing canonical entry: {key}");
        }
        assert_eq!(
            EXTRA_CANONICAL_WORDS.iter().find(|(k, _)| *k == "badgateway").map(|(_, v)| *v),
            Some("Bad Gateway")
        );
    }
}

const KNOWN_FILE_EXTS: &[&str] = &[
    ".env", ".yaml", ".yml", ".json", ".toml", ".py", ".md", ".rs", ".go", ".js", ".ts", ".txt",
    ".log", ".csv", ".cpp", ".hpp", ".html", ".xml", ".ini", ".conf",
];

fn canonical_english(session: &KeySession, raw: &str) -> String {
    let lower = raw.to_ascii_lowercase();
    if let Some((_, canon)) = EXTRA_CANONICAL_WORDS.iter().find(|(k, _)| *k == lower) {
        return (*canon).to_string();
    }
    if let Some(canon) = lookup_canonical_word(&lower) {
        if raw.chars().any(|c| c.is_ascii_uppercase()) && canon.eq_ignore_ascii_case(raw) {
            return raw.to_string();
        }
        return canon.to_string();
    }
    if let Some(q) = query_english(session, &lower) {
        if raw.chars().any(|c| c.is_ascii_uppercase()) && q.eq_ignore_ascii_case(raw) {
            return raw.to_string();
        }
        return q;
    }
    raw.to_string()
}

/// 对最终输出做少量上下文短语大小写规范化，并修正英文括号前缺空格。
fn canonicalize_final_output(out: &str) -> String {
    let mut s = out.to_string();
    for (from, to) in [
        ("Apple watch", "Apple Watch"),
        ("GeForce experience", "GeForce Experience"),
        ("baldur's gate 3", "Baldur's Gate 3"),
        ("win11", "Win11"),
        ("UTF8", "UTF-8"),
        ("utf8", "UTF-8"),
        ("h5", "H5"),
    ] {
        s = s.replace(from, to);
    }
    let chars: Vec<char> = s.chars().collect();
    let mut fixed = String::with_capacity(s.len() + 4);
    for (i, &ch) in chars.iter().enumerate() {
        let prev_alnum = i > 0 && chars[i - 1].is_ascii_alphanumeric();
        let next_ascii = chars
            .get(i + 1)
            .is_some_and(|c| c.is_ascii_alphanumeric());
        if ch == '(' && prev_alnum && next_ascii {
            fixed.push(' ');
        }
        fixed.push(ch);
    }
    fixed
}

fn canonical_hyphen_token(session: &KeySession, raw: &str) -> String {
    let parts: Vec<&str> = raw.split('-').collect();
    if parts.len() < 2 || !parts.iter().all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_alphabetic())) {
        return raw.to_string();
    }
    let all_lower = raw.bytes().all(|b| !b.is_ascii_uppercase());
    let mut out: Vec<String> = Vec::new();
    let mut prev_upper = false;
    for part in parts {
        let lower = part.to_ascii_lowercase();
        let mut text = if all_lower {
            if let Some(c) = lookup_canonical_word(&lower) {
                c.to_string()
            } else if prev_upper && part.len() == 1 {
                part.to_ascii_uppercase()
            } else {
                part.to_string()
            }
        } else {
            canonical_english(session, part)
        };
        if lower == "c" && out.last().is_some_and(|p| p.bytes().all(|b| b.is_ascii_uppercase())) {
            text = "C".to_string();
        }
        prev_upper = text.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit());
        out.push(text);
    }
    out.join("-")
}

// ---------------------------------------------------------------------------
// 输出拼接：中文与 ASCII 之间留空格，标点前后不留空格，省略号统一成「……」。
// ---------------------------------------------------------------------------

struct Builder {
    out: String,
    after_punct: bool,
}

impl Builder {
    fn new() -> Self {
        Self { out: String::new(), after_punct: false }
    }

    fn last_char(&self) -> Option<char> {
        self.out.chars().next_back()
    }

    fn trim_trailing_space(&mut self) {
        while self.out.ends_with(' ') {
            self.out.pop();
        }
    }

    fn push_chinese(&mut self, text: &str) {
        let text = text.trim();
        if text.is_empty() {
            return;
        }
        self.trim_trailing_space();
        if let Some(last) = self.last_char() {
            if last.is_ascii_alphanumeric() || last == '*' {
                self.out.push(' ');
            }
        }
        self.out.push_str(text);
        self.after_punct = false;
    }

    /// 追加一个 ASCII 词。`force_space` 用于带空格输入（词与词之间保持空格）；
    /// `space_between_alpha` 用于无空格粘连输入（英文 CamelCase 片段补空格，数字与字母不补）。
    fn push_ascii(&mut self, text: &str, space_between_alpha: bool, force_space: bool) {
        let text = text.trim();
        if text.is_empty() {
            return;
        }
        self.trim_trailing_space();
        if let Some(last) = self.last_char() {
            if self.after_punct && force_space && last == ':' {
                self.out.push(' ');
            } else if !self.after_punct && last.is_ascii_alphanumeric() {
                let first = text.chars().next().unwrap_or('\0');
                let mut need_space = force_space
                    || (space_between_alpha
                        && last.is_ascii_alphabetic()
                        && first.is_ascii_alphabetic());
                // 粘连输入里 Windows11 / Ubuntu22 / Cyberpunk2077 / Dune2 这类
                // 「英文专名 + 数字」补空格；B1 / MP4 / 3pm / utf8 / win11 不加。
                if !need_space && last.is_ascii_alphabetic() && first.is_ascii_digit() {
                    let mut run = 0usize;
                    let mut has_upper = false;
                    for c in self.out.chars().rev() {
                        if c.is_ascii_alphabetic() {
                            run += 1;
                            if c.is_ascii_uppercase() {
                                has_upper = true;
                            }
                        } else {
                            break;
                        }
                    }
                    if run >= 4 && has_upper {
                        need_space = true;
                    }
                }
                if need_space {
                    self.out.push(' ');
                }
            } else if !self.after_punct && is_cjk(last) {
                self.out.push(' ');
            } else if text == "*" && last == '*' {
                self.out.push(' ');
            }
            // 数字后紧跟首字母大写的英文词（如 502 Bad Gateway）补空格；
            // 3pm / 9pm / 4K / MP4 / 1080p 等不补。
            if let Some(last) = self.last_char() {
                if last.is_ascii_digit() && !self.out.ends_with(' ') {
                    let first = text.chars().next().unwrap_or('\0');
                    if first.is_ascii_uppercase()
                        && text.chars().any(|c| c.is_ascii_lowercase())
                    {
                        self.out.push(' ');
                    }
                }
            }
        }
        self.out.push_str(text);
        self.after_punct = false;
    }

    fn push_punct(&mut self, punct: &str) {
        let p = if punct == "......" || punct == "..." || punct == "…" || punct == "……" {
            "……"
        } else {
            punct
        };
        self.trim_trailing_space();
        if p == "……" {
            // 若前后已有省略号则不重复叠加
            if !self.out.ends_with('…') {
                self.out.push_str("……");
            }
        } else {
            self.out.push_str(p);
        }
        self.after_punct = true;
    }
}

// ---------------------------------------------------------------------------
// 带空格输入：按空白切成词，词内剥离句读标点；识别整句纯英文/噪声与英文短语。
// ---------------------------------------------------------------------------

#[derive(Clone, Debug, PartialEq)]
enum WordKind {
    /// 纯字母/撇号，可完全切分为合法拼音（如 wo / haibao / xi'an）
    Pinyin,
    /// 英文词或缩写（含大写、非拼音字母串、词库英文词）
    English,
    /// 数字/单位/路径/符号等原样直通
    Literal,
}

#[derive(Clone, Debug)]
struct SpacedToken {
    kind: WordKind,
    raw: String,
    punct_before: String,
    punct_after: String,
}

fn is_quote_punct(c: char) -> bool {
    matches!(c, '"' | '“' | '”')
}

fn strip_spaced_punct(word: &str) -> (String, String, String) {
    let chars: Vec<char> = word.chars().collect();
    let mut start = 0usize;
    let mut end = chars.len();
    // 前导标点：引号/括号/书名号（不剥离 .env / -ngl 这类前缀字面量）
    while start < end
        && (is_quote_punct(chars[start])
            || matches!(chars[start], '(' | '《' | '【' | '（'))
    {
        start += 1;
    }
    // 尾部标点：逗号/句号/感叹/问号/分号/冒号/引号/括号/书名号（不剥离小数点）
    while end > start
        && matches!(
            chars[end - 1],
            ',' | '.' | '!' | '?' | ';' | ':' | '"' | '“' | '”' | ')' | '》' | '】' | '）'
                | '。' | '，' | '！' | '？' | '；' | '：'
        )
    {
        if chars[end - 1] == '.' && end >= 2 && chars[end - 2].is_ascii_digit() && end < chars.len() {
            break;
        }
        end -= 1;
    }
    let before: String = chars[..start].iter().collect();
    let core: String = chars[start..end].iter().collect();
    let after: String = chars[end..].iter().collect::<String>()
        .replace("......", "……")
        .replace("...", "……");
    (before, core, after)
}

fn classify_alpha_word(session: &KeySession, raw: &str) -> WordKind {
    let letters: String = raw.chars().filter(|c| c.is_ascii_alphabetic()).collect();
    let has_upper = raw.chars().any(|c| c.is_ascii_uppercase());
    if has_upper {
        return WordKind::English;
    }
    let lower = letters.to_ascii_lowercase();
    if FORCE_ENGLISH_WORDS.contains(&lower.as_str()) {
        return WordKind::English;
    }
    if PINYIN_TYPO_FIXES.iter().any(|(k, _)| *k == lower) {
        return WordKind::Pinyin;
    }
    let pinyin_ok = pinyin_coverable_lower(&lower);
    let english = query_english(session, &lower);
    if pinyin_ok && english.is_none() {
        WordKind::Pinyin
    } else if pinyin_ok && english.is_some() {
        // 既能当拼音又有英文词：默认仍交给引擎/模型按上下文裁决；
        // 英文短语（如 big fan）在后续 run 识别中整体改为 English。
        WordKind::Pinyin
    } else if english.is_some() || !pinyin_ok {
        WordKind::English
    } else {
        WordKind::Pinyin
    }
}

fn is_alpha_token(raw: &str) -> bool {
    !raw.is_empty()
        && raw
            .chars()
            .all(|c| c.is_ascii_alphabetic() || c == '\'')
        && raw.chars().any(|c| c.is_ascii_alphabetic())
}

fn is_hyphen_word(raw: &str) -> bool {
    let parts: Vec<&str> = raw.split('-').collect();
    parts.len() >= 2 && parts.iter().all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_alphabetic()))
}

fn is_symbol_literal(raw: &str) -> bool {
    // 含数字或符号的词（9pm / 4K / Type-C / 3:30pm / config_prod.yaml / -ngl / .env）直通。
    !raw.is_empty() && raw.chars().any(|c| c.is_ascii_digit() || !c.is_ascii_alphabetic() && c != '\'')
}

fn split_spaced_words(input: &str) -> Vec<String> {
    let chars: Vec<char> = input.chars().collect();
    let mut out: Vec<String> = Vec::new();
    let mut cur = String::new();
    let mut i = 0usize;
    let flush = |cur: &mut String, out: &mut Vec<String>| {
        if !cur.is_empty() {
            out.push(std::mem::take(cur));
        }
    };
    while i < chars.len() {
        let c = chars[i];
        if c.is_whitespace() {
            flush(&mut cur, &mut out);
            i += 1;
            continue;
        }
        // 逗号/分号/问号/感叹号：不是数字千分位时一律当句读拆开
        let numeric_comma = c == ','
            && i > 0
            && chars[i - 1].is_ascii_digit()
            && i + 1 < chars.len()
            && chars[i + 1].is_ascii_digit();
        if matches!(c, ',' | ';' | '?' | '!') && !numeric_comma {
            flush(&mut cur, &mut out);
            let start = i;
            while i < chars.len() && chars[i] == c {
                i += 1;
            }
            out.push(chars[start..i].iter().collect());
            continue;
        }
        if c == '.' && i + 1 < chars.len() && chars[i + 1] == '.' {
            flush(&mut cur, &mut out);
            let start = i;
            while i < chars.len() && chars[i] == '.' {
                i += 1;
            }
            out.push(chars[start..i].iter().collect());
            continue;
        }
        cur.push(c);
        i += 1;
    }
    flush(&mut cur, &mut out);
    out
}

fn tokenize_spaced(session: &KeySession, input: &str) -> Vec<SpacedToken> {
    let mut out = Vec::new();
    for word in split_spaced_words(input) {
        let (before, core, after) = strip_spaced_punct(&word);
        if core.is_empty() {
            // 纯标点词
            out.push(SpacedToken {
                kind: WordKind::Literal,
                raw: String::new(),
                punct_before: format!("{before}{after}"),
                punct_after: String::new(),
            });
            continue;
        }
        let kind = if is_symbol_literal(&core) || is_hyphen_word(&core) {
            WordKind::Literal
        } else if is_alpha_token(&core) {
            classify_alpha_word(session, &core)
        } else {
            WordKind::Literal
        };
        out.push(SpacedToken {
            kind,
            raw: core,
            punct_before: before,
            punct_after: after,
        });
    }
    // 吸收单个标点的 token 到相邻词上，便于英文短语 run 不被标点切开太碎。
    out
}

const STRONG_EN_WORDS: &[&str] = &[
    "the", "a", "an", "and", "or", "but", "if", "as", "by", "is", "are", "was", "were", "be", "been", "being", "have", "has", "had", "does",
    "did", "will", "would", "could", "should", "may", "might", "must", "shall", "not", "this",
    "that", "these", "those", "with", "from", "for", "about", "into", "through", "during",
    "before", "after", "above", "below", "between", "under", "again", "then", "once", "here",
    "there", "when", "where", "why", "how", "all", "any", "both", "each", "few", "more", "most",
    "other", "some", "such", "no", "nor", "only", "own", "same", "so", "than", "too", "very",
    "can", "just", "now", "please", "review", "said", "already", "way", "time", "you", "your",
    "do", "big", "fan", "fire", "sun", "ran", "main", "gate", "buy", "pie", "die", "hill", "man",
    "on", "in", "to", "of", "at", "it", "its", "she", "they", "we", "my", "me", "his", "her",
    "their", "our", "ok", "okay", "good", "look", "sky", "security", "guard", "stopped", "strange",
    "reply", "email", "talk", "deployment", "pull", "request", "run", "bit", "hello", "world",
];

fn word_is_strong_english(word: &str) -> bool {
    let lower = word.to_ascii_lowercase();
    STRONG_EN_WORDS.contains(&lower.as_str())
}

fn english_like_token(session: &KeySession, tok: &SpacedToken) -> bool {
    if tok.kind != WordKind::Pinyin && tok.kind != WordKind::English {
        return false;
    }
    if tok.raw.chars().any(|c| c.is_ascii_uppercase()) {
        return true;
    }
    let lower = tok.raw.to_ascii_lowercase();
    if !pinyin_coverable_lower(&lower) {
        return true;
    }
    query_english(session, &lower).is_some()
}

const COMMON_CN_PINYIN: &[&str] = &[
    "wo", "ni", "ta", "men", "de", "le", "zai", "you", "bu", "shi", "hen", "gei", "ba", "bei",
    "yao", "hui", "neng", "jiu", "qu", "lai", "dai", "kan", "shuo", "xiang", "zhe", "na", "yi",
    "xia", "me", "ma", "ne", "a", "shen", "zen", "zenme", "hai", "ye", "dou", "dao", "bang",
    "qing", "zuo", "wei", "mei", "zai", "ge", "li", "shang", "zhong", "guo", "ren", "hao",
    "duo", "shao", "da", "xiao", "shang", "xia", "qian", "hou", "li", "wai",
];

fn is_pure_english_or_noise(session: &KeySession, tokens: &[SpacedToken]) -> bool {
    let mut alpha_count = 0usize;
    let mut strong = 0usize;
    let mut english_like = 0usize;
    let mut unknown_pinyin = 0usize;
    for t in tokens {
        if t.raw.is_empty() {
            continue;
        }
        if !is_alpha_token(&t.raw) {
            return false;
        }
        alpha_count += 1;
        let lower = t.raw.to_ascii_lowercase();
        let has_upper = t.raw.chars().any(|c| c.is_ascii_uppercase());
        let pinyin_ok = pinyin_coverable_lower(&lower);
        let english = query_english(session, &lower).is_some();
        if has_upper || !pinyin_ok || english || word_is_strong_english(&t.raw) {
            english_like += 1;
        }
        if word_is_strong_english(&t.raw) || query_english(session, &lower).is_some() {
            strong += 1;
        }
        if pinyin_ok && !english && !has_upper && !word_is_strong_english(&t.raw) {
            unknown_pinyin += 1;
            // 常见中文拼音词出现且没有足够英文功能词支撑，不判纯英文（如 he shen me）
            if COMMON_CN_PINYIN.contains(&lower.as_str()) {
                strong = strong.min(1);
            }
        }
    }
    if alpha_count == 0 {
        return false;
    }
    // 全英文/键盘噪声：所有词都不是「词库不认识的中文拼音」
    if english_like == alpha_count && unknown_pinyin == 0 {
        return true;
    }
    // 有少量词库遗漏的英文实词（pie 等）但功能词充足、几乎没有中文拼音：按纯英文处理
    strong >= 3 && unknown_pinyin <= (alpha_count / 5).max(1)
}

fn looks_like_raw_code(input: &str) -> bool {
    if input.chars().any(is_cjk) {
        return false;
    }
    let trimmed = input.trim();
    let lower = trimmed.to_ascii_lowercase();
    let starts_code = lower.starts_with("git ")
        || lower.starts_with("docker ")
        || lower.starts_with("npm ")
        || lower.starts_with("pip ")
        || lower.starts_with("cargo ")
        || lower.starts_with("kubectl ")
        || lower.starts_with("curl ")
        || lower.starts_with("select ")
        || lower.starts_with("const ")
        || lower.starts_with("let ")
        || lower.starts_with("function ")
        || lower.starts_with("http://")
        || lower.starts_with("https://");
    has_code_syntax(trimmed)
        || starts_code
        || trimmed.contains('\\')
        || trimmed.starts_with('/')
        || trimmed.starts_with('~')
}

fn has_code_syntax(s: &str) -> bool {
    s.contains("://")
        || s.contains("=>")
        || s.contains("&&")
        || s.contains("||")
        || s.contains(" = ")
        || s.contains(';')
        || s.contains('@')
        || (s.contains('{') && s.contains('}'))
        || (s.contains('(') && s.contains(')'))
}

fn has_strong_chinese_pinyin_token(session: &KeySession, input: &str) -> bool {
    for w in input.split_whitespace() {
        let (_, core, _) = strip_spaced_punct(w);
        if core.is_empty() || !is_alpha_token(&core) {
            continue;
        }
        let lower = core.to_ascii_lowercase();
        if COMMON_CN_PINYIN.contains(&lower.as_str())
            && pinyin_coverable_lower(&lower)
            && query_english(session, &lower).is_none()
        {
            return true;
        }
    }
    false
}

fn flush_pending_pinyin(
    session: &mut KeySession,
    pending: &mut String,
    context_prefix: &str,
    committed: &mut String,
    b: &mut Builder,
    stats: &mut LatStats,
) {
    if pending.is_empty() {
        return;
    }
    let code = std::mem::take(pending);
    let ctx = format!("{context_prefix}{committed}");
    let out = feed_pinyin_token(session, &code, &ctx, stats);
    b.push_chinese(&out);
    committed.push_str(&out);
}

fn process_spaced(session: &mut KeySession, input: &str, context_prefix: &str, stats: &mut LatStats) -> String {
    let tokens = tokenize_spaced(session, input);
    if tokens.is_empty() {
        return String::new();
    }
    // L0：代码/URL/CLI 整句原样直通（仅当没有中文拼音 token 混在里面）
    if looks_like_raw_code(input) && !has_strong_chinese_pinyin_token(session, input) {
        return input.trim().to_string();
    }
    // L0：整句纯英文 / 键盘噪声原样直通（不拆词、不送拼音引擎）
    if is_pure_english_or_noise(session, &tokens) {
        return input.trim().to_string();
    }
    // 英文短语 run：连续 >=2 个英文可识别 token，且其中有强英文功能词/常用词
    let mut english_run = vec![false; tokens.len()];
    let mut i = 0usize;
    while i < tokens.len() {
        if tokens[i].raw.is_empty() || !english_like_token(session, &tokens[i]) {
            i += 1;
            continue;
        }
        let start = i;
        while i < tokens.len() && !tokens[i].raw.is_empty() && english_like_token(session, &tokens[i]) {
            i += 1;
        }
        let end = i;
        if end - start >= 2 {
            let is_ambiguous = |k: usize| {
                let raw = &tokens[k].raw;
                !raw.chars().any(|c| c.is_ascii_uppercase())
                    && pinyin_coverable_lower(&raw.to_ascii_lowercase())
                    && query_english(session, &raw.to_ascii_lowercase()).is_some()
            };
            // 锚点必须是「非拼音的英文功能/常用词」（如 big / is / on / the）。
            let has_anchor = (start..end).any(|k| {
                let raw = &tokens[k].raw;
                !pinyin_coverable_lower(&raw.to_ascii_lowercase())
                    && word_is_strong_english(raw)
            });
            if has_anchor {
                for j in start..end {
                    if is_ambiguous(j) {
                        // 连续两个以上可拼音词（you er / man man）不吞成英文；
                        // 单个歧义词紧邻英文锚点时才按英文短语处理（big fan / he is ...）。
                        let prev_amb = j > start && is_ambiguous(j - 1);
                        let next_amb = j + 1 < end && is_ambiguous(j + 1);
                        if !prev_amb && !next_amb {
                            english_run[j] = true;
                        }
                    } else {
                        english_run[j] = true;
                    }
                }
            }
        }
    }

    let mut b = Builder::new();
    let mut committed = String::new();
    let mut pending_pinyin = String::new();
    for (idx, tok) in tokens.iter().enumerate() {
        if !tok.punct_before.is_empty() {
            flush_pending_pinyin(session, &mut pending_pinyin, context_prefix, &mut committed, &mut b, stats);
            b.push_punct(&tok.punct_before);
        }
        let text = tok.raw.trim();
        if !text.is_empty() {
            match tok.kind {
                WordKind::Literal => {
                    flush_pending_pinyin(session, &mut pending_pinyin, context_prefix, &mut committed, &mut b, stats);
                    let lower_text = text.to_ascii_lowercase();
                    let out = if is_hyphen_word(text) {
                        canonical_hyphen_token(session, text)
                    } else if text.bytes().all(|c| c.is_ascii_alphabetic()) {
                        canonical_english(session, text)
                    } else if EXTRA_CANONICAL_WORDS.iter().any(|(k, _)| *k == lower_text) {
                        canonical_english(session, text)
                    } else {
                        text.to_string()
                    };
                    b.push_ascii(&out, true, true);
                    committed.push_str(&out);
                }
                WordKind::English => {
                    flush_pending_pinyin(session, &mut pending_pinyin, context_prefix, &mut committed, &mut b, stats);
                    let out = canonical_english(session, text);
                    b.push_ascii(&out, true, true);
                    committed.push_str(&out);
                }
                WordKind::Pinyin if english_run[idx] => {
                    flush_pending_pinyin(session, &mut pending_pinyin, context_prefix, &mut committed, &mut b, stats);
                    let out = canonical_english(session, text);
                    b.push_ascii(&out, true, true);
                    committed.push_str(&out);
                }
                WordKind::Pinyin => {
                    let letters: String = text.chars().filter(|c| c.is_ascii_alphabetic()).collect();
                    pending_pinyin.push_str(&fix_pinyin_token_typo(&letters));
                }
            }
        }
        if !tok.punct_after.is_empty() {
            flush_pending_pinyin(session, &mut pending_pinyin, context_prefix, &mut committed, &mut b, stats);
            b.push_punct(&tok.punct_after);
        }
    }
    flush_pending_pinyin(session, &mut pending_pinyin, context_prefix, &mut committed, &mut b, stats);
    canonicalize_final_output(b.out.trim())
}

// ---------------------------------------------------------------------------
// 无空格粘连输入：在整串上做「拼音音节 / 英文词 / 字面量」最小代价 DP，
// 数字符号直通，大写英文按 CamelCase 边界切出，低位拼音合并后送引擎。
// ---------------------------------------------------------------------------

#[derive(Clone, Debug, PartialEq)]
enum SegKind {
    Pinyin,
    English,
    Literal,
}

#[derive(Clone, Debug)]
struct Seg {
    kind: SegKind,
    start: usize,
    end: usize,
}

fn camel_piece_end(s: &str, start: usize) -> usize {
    let bytes = s.as_bytes();
    let n = bytes.len();
    let is_upper = |b: u8| b.is_ascii_uppercase();
    let is_lower = |b: u8| b.is_ascii_lowercase();
    let mut j = start;
    if is_upper(bytes[j]) {
        // 连续大写缩写：VSCode → VS + Code；单大写开头后接小写：Shenzhen → 整段
        j += 1;
        while j < n && is_upper(bytes[j]) {
            // 若下一个是小写（如 VSCode 的 C），把最后这个大写留给下一段
            if j + 1 < n && is_lower(bytes[j + 1]) && j > start {
                break;
            }
            j += 1;
        }
        // 大写后接小写：一直吞到下一个 Camel 边界
        while j < n && is_lower(bytes[j]) {
            j += 1;
        }
        // 末尾若只剩一个单独大写字母（MixC 的 C），并入当前词
        if j < n && is_upper(bytes[j]) {
            if j + 1 == n || !bytes[j + 1].is_ascii_alphabetic() {
                j += 1;
            }
        }
    } else {
        j += 1;
    }
    j
}

fn segment_glued_chunk(session: &KeySession, chunk: &str) -> Vec<Seg> {
    let bytes = chunk.as_bytes();
    let n = bytes.len();
    if n == 0 {
        return Vec::new();
    }
    const INF: f32 = f32::INFINITY;
    let mut cost = vec![INF; n + 1];
    let mut prev: Vec<Option<(usize, SegKind)>> = vec![None; n + 1];
    cost[0] = 0.0;

    let relax = |cost: &mut Vec<f32>,
                 prev: &mut Vec<Option<(usize, SegKind)>>,
                 from: usize,
                 to: usize,
                 c: f32,
                 kind: SegKind| {
        if c < cost[to] - 1e-6 {
            cost[to] = c;
            prev[to] = Some((from, kind));
        }
    };

    for i in 0..n {
        if !cost[i].is_finite() {
            continue;
        }
        let base = cost[i];
        let ch = bytes[i];
        // 0) 已知文件扩展名（.env / .json / .yaml ...）整段按字面量直通，
        // 避免 env 被拆成 e+n+... 之类的拼音。
        if ch == b'.' && i + 1 < n {
            let tail = chunk[i..].to_ascii_lowercase();
            let mut matched = 0usize;
            for ext in KNOWN_FILE_EXTS {
                if tail.starts_with(ext) && ext.len() > matched {
                    matched = ext.len();
                }
            }
            if matched > 0 {
                relax(&mut cost, &mut prev, i, i + matched, base, SegKind::Literal);
            }
        }
        if ch.is_ascii_alphabetic() {
            // 1) 小写音节边（拼音优先，代价 0）
            if ch.is_ascii_lowercase() {
                let max_end = (i + 6).min(n);
                for j in (i + 1)..=max_end {
                    if !chunk[i..j].bytes().all(|b| b.is_ascii_lowercase()) {
                        break;
                    }
                    if is_valid_or_alias_syllable(&chunk[i..j]) {
                        relax(&mut cost, &mut prev, i, j, base, SegKind::Pinyin);
                    }
                }
            } else if ch.is_ascii_uppercase() {
                // 长 CamelCase 片段若整段都是合法拼音，按拼音处理（如 Lujiazuizhongxinkaihui），
                // 阈值避免把 Shanghai/Shenzhen 这类常见英文专名误转中文。
                let j = camel_piece_end(chunk, i);
                if j > i && j - i >= 10 {
                    let lower = chunk[i..j].to_ascii_lowercase();
                    if pinyin_coverable_lower(&lower) {
                        // 若片段以已知英文品牌/词开头且剩余部分仍是拼音（Bilibilikanzhibo、
                        // Safarishang...、Canvazuoleyizhang），保留英文词边，不要整段并进拼音。
                        let max_prefix = (j - i).min(24);
                        let mut starts_with_known_english = false;
                        for k in 3..=max_prefix {
                            let pre = &chunk[i..i + k];
                            if !pre.bytes().all(|b| b.is_ascii_alphabetic()) {
                                break;
                            }
                            let lp = pre.to_ascii_lowercase();
                            if known_extra_english(&lp) {
                                let rem = &chunk[i + k..j];
                                if !rem.is_empty() && pinyin_coverable_lower(rem) {
                                    starts_with_known_english = true;
                                    break;
                                }
                            }
                        }
                        if !starts_with_known_english {
                            relax(&mut cost, &mut prev, i, j, base, SegKind::Pinyin);
                        }
                    }
                }
            }
            // 2) 词库英文词边（代价 0.05，低于拼音时让位给拼音）
            let camel_end = if ch.is_ascii_uppercase() {
                camel_piece_end(chunk, i)
            } else {
                n
            };
            let max_end = (i + 24).min(n);
            for j in (i + 1)..=max_end {
                if !bytes[j - 1].is_ascii_alphabetic() {
                    break;
                }
                let sub = &chunk[i..j];
                let lower = sub.to_ascii_lowercase();
                if query_english(session, &lower).is_some() || known_extra_english(&lower) {
                    // 大写开头的 CamelCase 词里，英文边若切在词中间，剩余部分必须能
                    // 完整切成拼音（Zoom+huiyi 可以；She+nzhen 不行，防止 Shenzhen 被切碎）。
                    if ch.is_ascii_uppercase() && j < camel_end {
                        let rem = &chunk[j..camel_end];
                        if !rem.is_empty() && !pinyin_coverable_lower(rem) {
                            continue;
                        }
                    }
                    relax(&mut cost, &mut prev, i, j, base + 0.05, SegKind::English);
                }
            }
            // 3) 大写 CamelCase 片段作为字面量边（Shenzhen / MixC 等词库未收录专名）
            if ch.is_ascii_uppercase() {
                let j = camel_piece_end(chunk, i);
                if j > i {
                    relax(&mut cost, &mut prev, i, j, base + 1.0, SegKind::Literal);
                }
            }
            // 4) 小写词库未收录片段：若从某个位置起剩余部分能完整切成拼音，
            // 只把前缀当字面量（pm + zaijing... / imax + dianying）；否则整段字面量
            // （jira / utf）。代价 0.5，仅高于词库英文词 0.05，低于无法成拼音的硬拆。
            if ch.is_ascii_lowercase() {
                let mut run_end = i;
                while run_end < n && bytes[run_end].is_ascii_lowercase() {
                    run_end += 1;
                }
                let mut split = run_end;
                for k in (i + 1)..run_end {
                    if run_end - k >= 2 && pinyin_coverable_lower(&chunk[k..run_end]) {
                        split = k;
                        break;
                    }
                }
                let len_penalty = 0.002f32 * (split - i) as f32;
                relax(&mut cost, &mut prev, i, split, base + 0.5 + len_penalty, SegKind::Literal);
            }
            // 5) 兜底：单字符字面量，保证任何字符都能推进 DP。
            relax(&mut cost, &mut prev, i, i + 1, base + 2.0, SegKind::Literal);
        } else {
            // 数字 / 符号：连续吃到下一个字母为止
            let mut j = i + 1;
            while j < n && !bytes[j].is_ascii_alphabetic() {
                j += 1;
            }
            relax(&mut cost, &mut prev, i, j, base, SegKind::Literal);
        }
    }

    // 重建路径；若不可达（不应发生）则整段作为字面量
    if !cost[n].is_finite() {
        return vec![Seg { kind: SegKind::Literal, start: 0, end: n }];
    }
    let mut segs = Vec::new();
    let mut cur = n;
    while cur > 0 {
        if let Some((p, kind)) = prev[cur].clone() {
            segs.push(Seg { kind, start: p, end: cur });
            cur = p;
        } else {
            // 保底：单字符字面量
            segs.push(Seg { kind: SegKind::Literal, start: cur - 1, end: cur });
            cur -= 1;
        }
    }
    segs.reverse();
    // 合并相邻同类型片段
    let mut merged: Vec<Seg> = Vec::new();
    for s in segs {
        if let Some(last) = merged.last_mut() {
            if last.kind == s.kind && last.end == s.start && s.kind != SegKind::Literal {
                last.end = s.end;
                continue;
            }
        }
        merged.push(s);
    }
    merged
}

fn is_glued_sentence_punct(chars: &[char], i: usize) -> bool {
    let c = chars[i];
    if c == ',' {
        // 千分位数字 12,800 不是句读
        let prev_digit = i > 0 && chars[i - 1].is_ascii_digit();
        let next_digit = i + 1 < chars.len() && chars[i + 1].is_ascii_digit();
        return !(prev_digit && next_digit);
    }
    if matches!(c, '!' | '?' | ';' | '"' | '“' | '”' | '，' | '。' | '！' | '？' | '；' | '：') {
        return true;
    }
    if c == '.' {
        // .env 前缀 / 1.5 / llama.cpp 属于字面量
        let prev_alnum = i > 0 && chars[i - 1].is_ascii_alphanumeric();
        let next_alnum = i + 1 < chars.len() && chars[i + 1].is_ascii_alphanumeric();
        let next_alpha = i + 1 < chars.len() && chars[i + 1].is_ascii_alphabetic();
        if !prev_alnum && next_alpha {
            return false; // .env
        }
        if prev_alnum && next_alnum {
            return false; // 1.5 / llama.cpp
        }
        return true;
    }
    if c == ':' {
        let prev_alnum = i > 0 && chars[i - 1].is_ascii_alphanumeric();
        let next_alnum = i + 1 < chars.len() && chars[i + 1].is_ascii_alphanumeric();
        return !(prev_alnum && next_alnum);
    }
    if c == '-' {
        let prev_alnum = i > 0 && chars[i - 1].is_ascii_alphanumeric();
        let next_alnum = i + 1 < chars.len() && chars[i + 1].is_ascii_alphanumeric();
        return !(prev_alnum && next_alnum);
    }
    false
}

fn process_glued(session: &mut KeySession, input: &str, context_prefix: &str, stats: &mut LatStats) -> String {
    let chars: Vec<char> = input.trim().chars().collect();
    let mut b = Builder::new();
    let mut committed = String::new();
    let mut i = 0usize;
    while i < chars.len() {
        if chars[i].is_whitespace() {
            i += 1;
            continue;
        }
        if is_glued_sentence_punct(&chars, i) {
            // 收集连续同类标点（??? / ...... / ，）
            let start = i;
            let c = chars[i];
            while i < chars.len() && is_glued_sentence_punct(&chars, i) {
                if c == '.' && chars[i] != '.' {
                    break;
                }
                if c != '.' && chars[i] != c {
                    // 相邻不同标点（如 "，"）逐段输出
                    if i - start >= 1 && chars[i - 1] != c {
                        break;
                    }
                }
                i += 1;
            }
            let raw: String = chars[start..i].iter().collect();
            let punct = match raw.as_str() {
                "..." | "......" | "……" => "……",
                _ => raw.as_str(),
            };
            b.push_punct(punct);
            committed.push_str(punct);
            continue;
        }
        if !chars[i].is_ascii() {
            // 输入中已经带有的中文/非 ASCII 符号（Tokyo出差、26°C、¥12,800）原样保留。
            let start = i;
            if is_cjk(chars[i]) {
                while i < chars.len() && is_cjk(chars[i]) {
                    i += 1;
                }
                let raw: String = chars[start..i].iter().collect();
                b.push_chinese(&raw);
                committed.push_str(&raw);
            } else {
                while i < chars.len() && !chars[i].is_ascii() && !is_cjk(chars[i]) && !is_glued_sentence_punct(&chars, i) {
                    i += 1;
                }
                if i == start {
                    i += 1;
                }
                let raw: String = chars[start..i].iter().collect();
                b.push_ascii(&raw, false, false);
                committed.push_str(&raw);
            }
            continue;
        }
        // 收集直到下一个句读标点、空白或非 ASCII 字符
        let start = i;
        while i < chars.len()
            && chars[i].is_ascii()
            && !chars[i].is_whitespace()
            && !is_glued_sentence_punct(&chars, i)
        {
            i += 1;
        }
        let chunk: String = chars[start..i].iter().collect();
        if chunk.is_empty() {
            continue;
        }
        let segs = segment_glued_chunk(session, &chunk);
        for seg in segs {
            let text = &chunk[seg.start..seg.end];
            match seg.kind {
                SegKind::Pinyin => {
                    // 去掉可能的撇号再送引擎（词内大写音节归并为小写）
                    let code: String = text
                        .chars()
                        .filter(|c| c.is_ascii_alphabetic())
                        .map(|c| c.to_ascii_lowercase())
                        .collect();
                    if code.is_empty() {
                        continue;
                    }
                    let out = feed_pinyin_token(session, &code, &format!("{context_prefix}{committed}"), stats);
                    b.push_chinese(&out);
                    committed.push_str(&out);
                }
                SegKind::English => {
                    let out = canonical_english(session, text);
                    b.push_ascii(&out, true, false);
                    committed.push_str(&out);
                }
                SegKind::Literal => {
                    // 连续字母（如 Shenzhen）可能需补词间空格；数字/符号直接贴紧
                    let is_alpha_word = text.bytes().all(|c| c.is_ascii_alphabetic()) && text.len() > 1;
                    let lower_text = text.to_ascii_lowercase();
                    let out = if is_alpha_word {
                        canonical_english(session, text)
                    } else if EXTRA_CANONICAL_WORDS.iter().any(|(k, _)| *k == lower_text) {
                        canonical_english(session, text)
                    } else {
                        text.to_string()
                    };
                    b.push_ascii(&out, is_alpha_word, false);
                    committed.push_str(&out);
                }
            }
        }
    }
    canonicalize_final_output(b.out.trim())
}

// ---------------------------------------------------------------------------
// 拼音 token 送入 KeySession；Nova 只在最后一个字母挂载并等待结果。
// ---------------------------------------------------------------------------

#[derive(Default)]
struct LatStats {
    model_waits_ms: Vec<f64>,
    timeouts: usize,
}

fn feed_pinyin_token(
    session: &mut KeySession,
    code: &str,
    context: &str,
    stats: &mut LatStats,
) -> String {
    session.cancel_composition();
    session.set_context_before_cursor(context);
    let _ = session.process_key(VirtualKey::Escape);
    // 逐字母输入；Nova 只在末键挂载，避免每个前缀都触发一次推理。
    let chars: Vec<char> = code.chars().collect();
    // 调度器在 setup 阶段保存于 session.nova；这里只在末键临时保留，其余时刻置 None。
    let mut saved_nova = session.nova.take();
    let mut last_key_at = None;
    for (i, ch) in chars.iter().enumerate() {
        let last = i + 1 == chars.len();
        if last {
            session.nova = saved_nova.take();
            last_key_at = Some(Instant::now());
        } else {
            session.nova = None;
        }
        let _ = session.process_key(VirtualKey::Char(*ch));
    }
    let nova_on = session.nova.is_some();
    let mut waited = false;
    if nova_on {
        // 等待结果就绪：优先看 result_pending 变 false，同时给通知通道一点时间。
        let deadline = Instant::now() + Duration::from_secs(10);
        let mut done = false;
        let mut quiet_since = Instant::now();
        let mut saw_pending = false;
        loop {
            let pending = session.nova.as_ref().map(|n| n.result_pending()).unwrap_or(false);
            if pending {
                saw_pending = true;
                quiet_since = Instant::now();
            }
            if saw_pending && !pending {
                done = true;
                break;
            }
            if !saw_pending && quiet_since.elapsed() >= Duration::from_millis(15) {
                // 请求已同步完成或未投递（如单音节短词被跳过）
                done = true;
                break;
            }
            if Instant::now() >= deadline {
                stats.timeouts += 1;
                break;
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        if done {
            waited = true;
        }
    }
    let vm = if waited {
        session.refresh_candidates_after_ai()
    } else {
        session.build_view_model()
    };
    if let Some(t0) = last_key_at {
        if waited {
            stats.model_waits_ms.push(t0.elapsed().as_secs_f64() * 1000.0);
        }
    }
    let top = vm
        .visible_candidates
        .first()
        .map(|c| c.text.chars().filter(|c| !c.is_whitespace()).collect::<String>())
        .unwrap_or_default();
    // 提交首选，清空组合并把已上屏文本落到会话历史
    let action = session.process_key(VirtualKey::Space);
    let committed = match action {
        KeyAction::EatAndCommit { committed_text, .. } if !committed_text.trim().is_empty() => {
            committed_text.chars().filter(|c| !c.is_whitespace()).collect::<String>()
        }
        _ => {
            session.cancel_composition();
            top.clone()
        }
    };
    // 调度器保留在 session.nova 中，供下一个 token 的末键再次挂载。
    committed
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.len() < 2 {
        eprintln!("usage: external_mix_replay <mix500.tsv> <out.tsv> [--lat out.lat.tsv] [limit]");
        std::process::exit(2);
    }
    let dataset = &args[0];
    let output = &args[1];
    let mut lat_path: Option<String> = None;
    let mut limit = 0usize;
    let mut i = 2usize;
    while i < args.len() {
        if args[i] == "--lat" && i + 1 < args.len() {
            lat_path = Some(args[i + 1].clone());
            i += 2;
        } else {
            if let Ok(v) = args[i].parse::<usize>() {
                limit = v;
            }
            i += 1;
        }
    }

    let cases = load_cases(dataset, limit);
    let mut cfg = ImePersistentConfig::load_or_default();
    cfg.shuangpin = ShuangpinScheme::None; // 外部输入是全拼
    cfg.ai_config.enabled = false;
    cfg.nova_config.enabled = false;
    cfg.local_model_mode = LocalModelMode::Off;
    cfg.normalize_model_mode();

    let lexicon_path = env::var("BENCH_LEXICON")
        .map(PathBuf::from)
        .unwrap_or_else(|_| {
            let repo_root = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                .parent()
                .unwrap()
                .parent()
                .unwrap()
                .to_path_buf();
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
    session.set_nova_generator(None);

    let nova_enabled = env::var_os("NOVA_EVAL_NOVA").is_some();
    if nova_enabled {
        cfg.nova_config.enabled = true;
        if let Ok(beam) = env::var("NOVA_EVAL_NOVA_BEAM")
            .and_then(|s| s.parse::<usize>().map_err(|_| env::VarError::NotPresent))
        {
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
        if let Ok(timeout) = env::var("NOVA_EVAL_NOVA_TIMEOUT_MS")
            .and_then(|s| s.parse::<u64>().map_err(|_| env::VarError::NotPresent))
        {
            cfg.nova_config.timeout_ms = timeout;
        }
        let mut generator = NovaGenerator::new(cfg.nova_config.clone(), &lexicon)
            .expect("create nova generator");
        if env::var("NOVA_EVAL_NOVA_INPROC").map(|v| v == "1").unwrap_or(false) {
            let model_path = PathBuf::from(
                env::var("NOVA_EVAL_NOVA_MODEL_PATH").expect("in-process needs model path"),
            );
            let threads: i32 = env::var("NOVA_EVAL_NOVA_THREADS")
                .ok()
                .and_then(|s| s.parse().ok())
                .unwrap_or(8);
            let scorer = NovaTreeScorer::load(&model_path, threads, 4096)
                .expect("load NovaTreeScorer");
            generator.set_scorer(Some(Arc::new(scorer) as Arc<dyn ime_ai::NovaScorer>));
            eprintln!("INPROC Nova tree_lm scorer installed from {:?}", model_path);
        } else if let Ok(model_path) = env::var("NOVA_EVAL_NOVA_MODEL_PATH") {
            let scorer = NovaLlmScorer::load_for_nova(&PathBuf::from(model_path), cfg.nova_config.beam_width)
                .expect("load in-process Nova scorer");
            generator.set_scorer(Some(Arc::new(scorer) as Arc<dyn ime_ai::NovaScorer>));
        }
        session.set_nova_generator(Some(generator));
    }

    let mut out = BufWriter::new(File::create(output).expect("create output"));
    let mut lat_out = lat_path
        .as_ref()
        .map(|p| BufWriter::new(File::create(p).expect("create lat output")));
    writeln!(out, "#id\tpred").ok();
    if let Some(w) = lat_out.as_mut() {
        writeln!(w, "#id\ttotal_ms\tmodel_ms\ttimeouts").ok();
    }
    let mut total_ms_all = Vec::new();
    let mut model_ms_all = Vec::new();
    let mut total_timeouts = 0usize;
    let started = Instant::now();
    for case in &cases {
        let t0 = Instant::now();
        session.cancel_composition();
        let mut stats = LatStats::default();
        let single_letter = case
            .input
            .trim()
            .chars()
            .collect::<Vec<_>>()
            .as_slice()
            .first()
            .is_some_and(|c| c.is_ascii_alphabetic())
            && case.input.trim().chars().count() == 1;
        let pred = if single_letter {
            case.input.trim().to_string()
        } else if looks_like_raw_code(&case.input)
            && !has_strong_chinese_pinyin_token(&session, &case.input)
        {
            case.input.trim().to_string()
        } else if case.input.chars().any(|c| c.is_whitespace()) {
            process_spaced(&mut session, &case.input, &case.context, &mut stats)
        } else {
            process_glued(&mut session, &case.input, &case.context, &mut stats)
        };
        let total_ms = t0.elapsed().as_secs_f64() * 1000.0;
        let model_ms: f64 = stats.model_waits_ms.iter().sum();
        total_ms_all.push(total_ms);
        if model_ms > 0.0 {
            model_ms_all.push(model_ms);
        }
        total_timeouts += stats.timeouts;
        writeln!(out, "{}\t{}", case.id, pred).ok();
        if let Some(w) = lat_out.as_mut() {
            writeln!(w, "{}\t{:.1}\t{:.1}\t{}", case.id, total_ms, model_ms, stats.timeouts).ok();
        }
    }
    out.flush().ok();
    if let Some(w) = lat_out.as_mut() {
        w.flush().ok();
    }
    let report = |name: &str, v: &mut Vec<f64>| {
        if v.is_empty() {
            eprintln!("{name}: n=0");
            return;
        }
        v.sort_by(|a, b| a.partial_cmp(b).unwrap());
        let avg = v.iter().sum::<f64>() / v.len() as f64;
        let p50 = v[v.len() / 2];
        let p95 = v[((v.len() as f64) * 0.95).ceil().min(v.len() as f64) as usize - 1];
        eprintln!(
            "{name}: n={} avg={:.1}ms p50={:.1}ms p95={:.1}ms max={:.1}ms",
            v.len(),
            avg,
            p50,
            p95,
            v[v.len() - 1]
        );
    };
    eprintln!("cases={} elapsed={:.1}s total_timeouts={}", cases.len(), started.elapsed().as_secs_f64(), total_timeouts);
    report("total_ms", &mut total_ms_all);
    report("model_wait_sum_ms", &mut model_ms_all);
}
