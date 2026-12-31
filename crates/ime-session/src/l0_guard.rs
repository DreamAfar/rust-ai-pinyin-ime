//! L0 原样直通护栏（从外部 no-switch-ai-ime 的 `common/l0_guard.py` 精简移植）。
//!
//! 目标：在进入中文解码/大模型之前，用纯规则识别明显的 URL、Windows/Unix 路径、邮箱、
//! 快捷键、常量/驼峰/下划线标识符、纯英文单词、CLI/代码语法与噪声，把原始输入作为
//! 原样候选放在首位并跳过模型请求。只在高置信形态下触发，避免拦截正常拼音句子。

use ime_core::pinyin::is_valid_or_alias_syllable;

const STRONG_EN_WORDS: &[&str] = &[
    "the", "is", "are", "was", "were", "be", "been", "being", "have", "has", "had", "does",
    "did", "will", "would", "could", "should", "may", "might", "must", "shall", "not", "this",
    "that", "these", "those", "with", "from", "for", "about", "into", "through", "during",
    "before", "after", "above", "below", "between", "under", "again", "then", "once", "here",
    "there", "when", "where", "why", "how", "all", "any", "both", "each", "few", "more", "most",
    "other", "some", "such", "only", "own", "same", "than", "too", "very", "just", "but", "and",
    "or", "if", "because", "as", "until", "while", "of", "at", "by", "up", "down", "out", "off",
    "over", "now", "please", "thank", "thanks", "sorry", "hello", "hi", "let", "you", "your",
    "they", "them", "their", "him", "his", "her", "its", "our", "my", "what", "which", "who",
    "whom", "whose", "world", "chinese", "wait", "past", "pull", "request", "said",
];

const CODE_KEYWORDS: &[&str] = &[
    "git", "docker", "kubectl", "ssh", "scp", "curl", "wget", "pip", "npm", "npx", "yarn",
    "pnpm", "uv", "python", "python3", "node", "cargo", "rustc", "gcc", "cmake", "make",
    "sudo", "chmod", "chown", "grep", "awk", "sed", "cat", "ls", "cd", "mkdir", "rm", "cp",
    "mv", "tar", "unzip", "select", "from", "where", "insert", "update", "delete", "create",
    "drop", "alter", "join", "const", "let", "var", "function", "return", "import", "export",
    "async", "await", "class", "def", "elif", "except", "finally", "lambda", "yield", "struct",
    "impl", "pub", "fn",
];

/// 小写 ASCII 字母串是否能完整切分为合法拼音音节（含别名 `v`/`ue` 等）。
pub fn can_segment_pinyin(word: &str) -> bool {
    if word.is_empty() || !word.is_ascii() || !word.bytes().all(|b| b.is_ascii_alphabetic()) {
        return false;
    }
    let lower = word.to_ascii_lowercase();
    let bytes = lower.as_bytes();
    let mut dp = vec![false; bytes.len() + 1];
    dp[0] = true;
    for i in 0..bytes.len() {
        if !dp[i] {
            continue;
        }
        let max_end = (i + 6).min(bytes.len());
        for j in (i + 1)..=max_end {
            if is_valid_or_alias_syllable(&lower[i..j]) {
                dp[j] = true;
            }
        }
    }
    dp[bytes.len()]
}

fn trim_ascii_token(tok: &str) -> &str {
    tok.trim_matches(|c: char| ".,!?;:\"'()[]{}".contains(c))
}

fn looks_like_url(s: &str) -> bool {
    if let Some(pos) = s.find("://") {
        let scheme = &s[..pos];
        !scheme.is_empty()
            && scheme.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'+' || b == b'-' || b == b'.')
            && !s[pos + 3..].is_empty()
            && !s.chars().any(char::is_whitespace)
    } else {
        false
    }
}

fn looks_like_win_path(s: &str) -> bool {
    let b = s.as_bytes();
    if b.len() >= 4 && b[0].is_ascii_alphabetic() && b[1] == b':' && b[2] == b'\\' {
        return true;
    }
    s.contains('\\') && s.bytes().any(|c| c.is_ascii_alphabetic())
}

fn looks_like_unix_path(s: &str) -> bool {
    (s.starts_with('/') || s.starts_with("~/") || s.starts_with("./") || s.starts_with("../"))
        && s.len() > 1
        && s.bytes().all(|b| b.is_ascii_alphanumeric() || b"_.-/~".contains(&b))
}

fn looks_like_email(s: &str) -> bool {
    let Some(at) = s.find('@') else { return false };
    if at == 0 || at + 1 >= s.len() || s[at + 1..].contains('@') {
        return false;
    }
    let local = &s[..at];
    let domain = &s[at + 1..];
    !local.is_empty()
        && !domain.is_empty()
        && domain.contains('.')
        && local.bytes().all(|b| b.is_ascii_alphanumeric() || b"_.+-".contains(&b))
        && domain.bytes().all(|b| b.is_ascii_alphanumeric() || b"-.".contains(&b))
}

fn looks_like_hotkey(s: &str) -> bool {
    if !s.contains('+') {
        return false;
    }
    let mut parts = s.split('+');
    let Some(first) = parts.next() else { return false };
    let first_low = first.to_ascii_lowercase();
    matches!(first_low.as_str(), "ctrl" | "alt" | "shift" | "win" | "cmd" | "meta")
        && parts.all(|p| {
            !p.is_empty()
                && p.len() <= 10
                && p.bytes().all(|b| b.is_ascii_alphanumeric())
        })
}

fn is_const_ident(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() >= 3
        && b[0].is_ascii_uppercase()
        && b.iter().all(|c| c.is_ascii_uppercase() || c.is_ascii_digit() || *c == b'_')
}

fn is_camel_ident(s: &str) -> bool {
    let b = s.as_bytes();
    if b.is_empty() || !b[0].is_ascii_lowercase() {
        return false;
    }
    let mut upper_runs = 0usize;
    let mut in_upper = false;
    let mut has_lower_after_upper = false;
    for (i, c) in b.iter().enumerate() {
        if c.is_ascii_uppercase() {
            if !in_upper {
                upper_runs += 1;
                in_upper = true;
            }
        } else if c.is_ascii_lowercase() {
            if in_upper {
                has_lower_after_upper = true;
            }
            in_upper = false;
        } else if c.is_ascii_digit() {
            // 数字不打断 token，但也不单独构成驼峰
        } else {
            return false;
        }
        let _ = i;
    }
    upper_runs >= 2 && has_lower_after_upper
}

fn is_snake_ident(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() >= 3
        && b[0].is_ascii_lowercase()
        && b.contains(&b'_')
        && b.iter().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || *c == b'_')
        && !s.ends_with('_')
}

fn is_pure_noise(s: &str) -> bool {
    if s.is_empty() {
        return false;
    }
    if s.chars().all(|c| !c.is_ascii_alphanumeric()) {
        return true;
    }
    let bytes = s.as_bytes();
    bytes.len() >= 6 && bytes.iter().all(|b| *b == bytes[0])
}

fn has_code_symbol(s: &str) -> bool {
    s.bytes().any(|b| b"/\\@_=><$~".contains(&b))
}

fn has_cli_flag(s: &str) -> bool {
    let bytes = s.as_bytes();
    let mut i = 0usize;
    while i + 1 < bytes.len() {
        if bytes[i] == b'-' && bytes[i + 1].is_ascii_alphabetic() {
            let boundary_ok = i == 0
                || !bytes[i - 1].is_ascii_alphanumeric()
                || bytes[i - 1] == b' ';
            if boundary_ok {
                return true;
            }
        }
        if bytes[i] == b'-'
            && i + 2 < bytes.len()
            && bytes[i + 1] == b'-'
            && bytes[i + 2].is_ascii_alphabetic()
        {
            return true;
        }
        i += 1;
    }
    false
}

fn starts_with_code_command(s: &str) -> bool {
    let low = s.to_ascii_lowercase();
    for kw in CODE_KEYWORDS {
        if low.starts_with(kw) && low.len() > kw.len() {
            let next = low.as_bytes()[kw.len()];
            // 避免 `makeup`/`cat...` 这类普通英文被当命令：只有后面跟空白、连字符或符号才算
            if next == b' ' || next == b'-' || next == b'/' || next == b'.' || next == b':' {
                return true;
            }
        }
    }
    false
}

/// 命令关键字紧跟任意字母后带连字符参数（评测回放会先去掉空格，如 `git commit -m fix`）。
fn has_command_with_flag(s: &str) -> bool {
    let low = s.to_ascii_lowercase();
    for kw in CODE_KEYWORDS {
        if low.starts_with(kw) && low.len() > kw.len() && low[kw.len()..].contains('-') {
            return true;
        }
    }
    false
}

/// 粗粒度判断一段候选文本是否像 CLI/代码/URL，用于大小写后处理时跳过。
pub fn looks_like_code_or_cli(text: &str) -> bool {
    if text.is_empty() {
        return false;
    }
    let low = text.to_ascii_lowercase();
    for marker in [
        "http://", "https://", "www.", "pip ", "npm ", "npx ", "git ", "conda ", "docker ",
        "python ", "cargo ", "rustc ", "curl ", "wget ", "chmod ", "chown ", "sudo ", "ssh ",
        "scp ", "import ", "from ", "def ", "class ", "return ", "select ", "insert ", "update ",
        "delete ", "create ", "```", "->", "=>", "::", "&&", "||", "$(", "~/", ".\\", "src/",
    ] {
        if low.contains(marker) {
            return true;
        }
    }
    if has_cli_flag(text) || has_command_with_flag(text) {
        return true;
    }
    if text.contains("()") {
        return true;
    }
    // 域名/带扩展名的文件（如 github.com、main.rs）
    let b = text.as_bytes();
    for i in 0..b.len() {
        if b[i] == b'.' {
            let mut j = i + 1;
            while j < b.len() && b[j].is_ascii_alphabetic() && j - i <= 5 {
                j += 1;
            }
            let ext_len = j - (i + 1);
            if (1..=4).contains(&ext_len) && (j == b.len() || !b[j].is_ascii_alphanumeric()) {
                return true;
            }
        }
    }
    false
}

fn strip_token_punct(tok: &str) -> &str {
    trim_ascii_token(tok)
}

fn is_english_token(tok: &str, known_english: &dyn Fn(&str) -> bool) -> (bool, bool) {
    let clean = strip_token_punct(tok);
    if clean.is_empty() {
        return (true, false);
    }
    if clean.chars().any(|c| "/\\@_=><$~".contains(c)) {
        return (true, true);
    }
    if clean.bytes().all(|b| b.is_ascii_digit()) {
        return (true, false);
    }
    if clean.len() >= 2 && clean.len() <= 6 && clean.bytes().all(|b| b.is_ascii_uppercase()) {
        return (true, true);
    }
    let low = clean.to_ascii_lowercase();
    if low.contains('\'') {
        if STRONG_EN_WORDS.contains(&low.as_str()) {
            return (true, true);
        }
        let parts: Vec<&str> = low.split('\'').filter(|p| !p.is_empty()).collect();
        if !parts.is_empty() && parts.iter().all(|p| can_segment_pinyin(p)) {
            return (false, false);
        }
        return (true, true);
    }
    if low.starts_with('-') && low.len() >= 2 {
        return (true, true);
    }
    if !low.bytes().all(|b| b.is_ascii_alphabetic()) {
        return (true, true);
    }
    let py_ok = can_segment_pinyin(&low);
    if STRONG_EN_WORDS.contains(&low.as_str()) || CODE_KEYWORDS.contains(&low.as_str()) {
        return (true, !py_ok);
    }
    if !py_ok {
        return (known_english(&low), true);
    }
    if known_english(&low) && low.len() >= 3 {
        return (true, false);
    }
    (false, false)
}

/// 返回 `Some(reason)` 表示应把原始输入作为一个原样候选置顶，并跳过模型。
/// `known_english` 由调用方提供（通常查词库英文 Trie），避免把拼音错拼误判成英文。
pub fn check_l0_passthrough(
    raw_input: &str,
    known_english: impl Fn(&str) -> bool,
) -> Option<&'static str> {
    let s = raw_input.trim();
    if s.is_empty() {
        return None;
    }
    if s.chars().any(|c| (c as u32) >= 0x2E80) {
        return None;
    }

    if !s.chars().any(char::is_whitespace) {
        if looks_like_url(s) {
            return Some("url");
        }
        if looks_like_win_path(s) {
            return Some("win_path_or_reg");
        }
        if looks_like_unix_path(s) {
            return Some("unix_path");
        }
        if looks_like_email(s) {
            return Some("email");
        }
        if looks_like_hotkey(s) {
            return Some("hotkey");
        }
        if is_const_ident(s) {
            return Some("const_ident");
        }
        if is_camel_ident(s) {
            // 防止 `huilaizaiWeChatshanglianxini` 这类粘连拼音+品牌被误判成驼峰
            let bytes = s.as_bytes();
            let mut lead_end = 0usize;
            while lead_end < bytes.len() && bytes[lead_end].is_ascii_lowercase() {
                lead_end += 1;
            }
            let lead = &s[..lead_end];
            let glued_pinyin_brand = s.len() >= 14
                && lead_end >= 6
                && can_segment_pinyin(lead)
                && !known_english(lead);
            if !glued_pinyin_brand {
                return Some("camel_ident");
            }
        }
        if is_snake_ident(s) {
            return Some("snake_ident");
        }
        if is_pure_noise(s) {
            return Some("noise_or_digits");
        }
        if looks_like_code_or_cli(s) {
            if has_code_symbol(s) || has_cli_flag(s) || starts_with_code_command(s) || has_command_with_flag(s) {
                return Some("code_or_cli");
            }
        }
        // 注意：单个纯小写英文单词（如 `ios`/`jpg`/`webdav`/`docker`）不在这里锁定。
        // 本产品是拼音优先输入法，整串英文词要交给 `reorder_whole_input_builtin_english`
        // 与词库/个人词条裁决（`jpg` 可能要让位给常用中文「结构」），L0 只在 URL/路径/
        // 标识符/CLI 等明显非拼音形态上兜底。
        return None;
    }

    // 多 token 路径（主要供直接文本入口/单元测试使用；键盘输入通常没有空格）
    let tokens: Vec<&str> = s.split_whitespace().collect();
    let first_clean = strip_token_punct(tokens[0]).to_ascii_lowercase();
    if CODE_KEYWORDS.contains(&first_clean.as_str()) && tokens.len() >= 2 {
        let py_only = tokens
            .iter()
            .filter(|t| {
                let c = strip_token_punct(t);
                let low = c.to_ascii_lowercase();
                c.bytes().all(|b| b.is_ascii_alphabetic())
                    && can_segment_pinyin(&low)
                    && !known_english(&low)
                    && !CODE_KEYWORDS.contains(&low.as_str())
            })
            .count();
        if py_only == 0 && (has_cli_flag(s) || tokens.iter().any(|t| has_code_symbol(t))) {
            return Some("cli_or_sql_cmd");
        }
    }
    if has_code_symbol(s) && (has_cli_flag(s) || looks_like_url(s)) {
        return Some("code_syntax");
    }

    if tokens.len() >= 2 {
        let r0 = strip_token_punct(tokens[0]).to_ascii_lowercase();
        let r1 = strip_token_punct(tokens[1]).to_ascii_lowercase();
        if r0 == r1 && matches!(r0.as_str(), "he" | "ha" | "xi" | "en" | "ai" | "yi" | "ba") {
            return None;
        }
    }

    let mut en_count = 0usize;
    let mut impossible_py_count = 0usize;
    let mut strong_en_count = 0usize;
    let mut pinyin_only_count = 0usize;
    let mut checked = 0usize;
    for t in &tokens {
        let c = strip_token_punct(t);
        if c.is_empty() {
            continue;
        }
        checked += 1;
        let (is_en, imp_py) = is_english_token(t, &known_english);
        if is_en {
            en_count += 1;
            if imp_py {
                impossible_py_count += 1;
            }
            if STRONG_EN_WORDS.contains(&c.to_ascii_lowercase().as_str()) {
                strong_en_count += 1;
            }
        } else if can_segment_pinyin(&c.to_ascii_lowercase()) {
            pinyin_only_count += 1;
        }
    }
    if checked > 0 && pinyin_only_count == 0 && en_count == checked {
        if tokens.len() >= 3 && (impossible_py_count >= 1 || strong_en_count >= 2) {
            return Some("pure_en_sentence");
        }
        if tokens.len() == 2 && impossible_py_count >= 1 && strong_en_count >= 1 {
            return Some("pure_en_short");
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    fn known(w: &str) -> bool {
        matches!(w, "hello" | "world" | "github" | "docker" | "recive" | "starbucks")
    }

    #[test]
    fn pinyin_segmentation_works_and_rejects_typos() {
        assert!(can_segment_pinyin("wozaiyong"));
        assert!(can_segment_pinyin("shang"));
        assert!(!can_segment_pinyin("zhogguo"));
        assert!(!can_segment_pinyin("abc"));
    }

    #[test]
    fn l0_locks_url_path_email_hotkey_ident_and_cli() {
        assert_eq!(check_l0_passthrough("https://github.com/abc/xyz", known), Some("url"));
        assert_eq!(check_l0_passthrough("C:\\Users\\test\\file.txt", known), Some("win_path_or_reg"));
        assert_eq!(check_l0_passthrough("/usr/local/bin", known), Some("unix_path"));
        assert_eq!(check_l0_passthrough("user@example.com", known), Some("email"));
        assert_eq!(check_l0_passthrough("Ctrl+Shift+F", known), Some("hotkey"));
        assert_eq!(check_l0_passthrough("MAX_RETRY_COUNT", known), Some("const_ident"));
        assert_eq!(check_l0_passthrough("fooBarBaz", known), Some("camel_ident"));
        assert_eq!(check_l0_passthrough("retry_count", known), Some("snake_ident"));
        assert_eq!(check_l0_passthrough("gitcommit-mfix", known), Some("code_or_cli"));
    }

    #[test]
    fn l0_does_not_lock_chinese_pinyin_or_mixed_sentences() {
        assert_eq!(check_l0_passthrough("wozaiyonggithubxiedaima", known), None);
        assert_eq!(check_l0_passthrough("jintainzhogguo", known), None);
        assert_eq!(check_l0_passthrough("hehe", known), None);
        assert_eq!(check_l0_passthrough("huilaizaiWeChatshanglianxini", known), None);
        assert_eq!(check_l0_passthrough("wanshang9pmshangDiscordkaihei", known), None);
    }

    #[test]
    fn l0_pure_english_sentence_and_single_words() {
        assert_eq!(check_l0_passthrough("hello world", known), Some("pure_en_short"));
        // 单个纯小写英文词保留给整串英文词/词库裁决，L0 不抢：`jpg` 应能按常用中文「结构」处理。
        assert_eq!(check_l0_passthrough("docker", known), None);
        assert_eq!(check_l0_passthrough("recive", known), None);
        assert_eq!(check_l0_passthrough("ios", known), None);
        assert_eq!(check_l0_passthrough("a", known), None);
    }
}
