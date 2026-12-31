//! L0 原样直通护栏（从外部 no-switch-ai-ime 的 `common/l0_guard.py` 精简移植）。
//!
//! 目标：在进入中文解码/大模型之前，用纯规则识别明显的 URL、Windows/Unix 路径、邮箱、
//! 快捷键、常量/驼峰/下划线标识符、纯英文单词、CLI/代码语法与噪声，把原始输入作为
//! 原样候选放在首位并跳过模型请求。只在高置信形态下触发，避免拦截正常拼音句子。

use ime_core::pinyin::{is_strict_syllable_prefix, is_valid_or_alias_syllable};
use ime_core::ShuangpinScheme;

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

/// 小写 ASCII 字母串是否像「全拼进行中的输入」：可以完整切分为合法音节，
/// 或末尾是某个合法音节的未完成前缀（如 `zhangs`）。用于区分正常拼音组合与邮箱前缀。
fn can_segment_pinyin_prefix(word: &str) -> bool {
    let clean: String = word.chars().filter(|c| *c != '\'').collect();
    if clean.is_empty() || !clean.is_ascii() || !clean.bytes().all(|b| b.is_ascii_alphabetic()) {
        return false;
    }
    let lower = clean.to_ascii_lowercase();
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
    if dp[bytes.len()] {
        return true;
    }
    (0..bytes.len()).any(|i| dp[i] && is_strict_syllable_prefix(&lower[i..]))
}

/// 小写 ASCII 字母串是否像「双拼进行中的输入」：可由当前方案的合法两键音节组成，
/// 末尾允许只剩一个尚未敲完的键（如 `k` 之于 `kj`）。双拼原始按键串不是全拼串，
/// 不能拿 `can_segment_pinyin` 判断，否则 `kjkj`（看看）会被误当成邮箱用户名，
/// 数字键就会被并进组合而不是选候选。
fn can_segment_shuangpin_prefix(word: &str, scheme: ShuangpinScheme) -> bool {
    let Some(table) = scheme.scheme() else {
        return false;
    };
    let clean: String = word.chars().filter(|c| *c != '\'').collect();
    if clean.is_empty() || !clean.is_ascii() {
        return false;
    }
    let bytes = clean.as_bytes();
    let mut i = 0;
    while i + 1 < bytes.len() {
        if !table.is_valid_pair(bytes[i], bytes[i + 1]) {
            return false;
        }
        i += 2;
    }
    if i < bytes.len() {
        let k1 = bytes[i];
        let valid_first = (b'a'..=b'z')
            .chain(std::iter::once(b';'))
            .any(|k2| table.is_valid_pair(k1, k2));
        if !valid_first {
            return false;
        }
    }
    true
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

const URL_SCHEMES: &[&str] = &[
    "http", "https", "ftp", "ftps", "file", "ssh", "git", "ws", "wss", "mailto", "tel",
    "magnet", "chrome", "about", "localhost",
];

/// 打字过程中遇到标点键时，是否应把该字符继续留在组合缓冲区里，而不是先上屏当前候选。
///
/// Windows 等服务端原本在组合态遇到任意标点就 `commit_full_sentence()` + 输出标点，
/// 因此 `https://...` 在敲下 `:` 时就被截断成「https」上屏，路径 `C:\...` 同理。
/// 这里只对已经明确进入 URL / 路径 / 邮箱 / 快捷键 / 标识符形态的 ASCII 前缀放行；
/// 普通拼音 `nihao` 后跟标点仍然走上屏 + 中文标点转换。
pub fn should_keep_l0_literal(prefix: &str, ch: char) -> bool {
    should_keep_l0_literal_with_scheme(prefix, ch, ShuangpinScheme::None)
}

/// 与 [`should_keep_l0_literal`] 相同，但按当前双拼方案识别进行中的拼音组合。
/// 全拼下 `kjkj` 不是完整音节，但双拼下它可能就是「看看」，数字仍应选候选。
pub fn should_keep_l0_literal_with_scheme(
    prefix: &str,
    ch: char,
    scheme: ShuangpinScheme,
) -> bool {
    if prefix.is_empty()
        || !prefix.is_ascii()
        || !ch.is_ascii()
        || ch.is_ascii_alphabetic()
    {
        return false;
    }
    let p = prefix;
    let lower = p.to_ascii_lowercase();
    let bytes = p.as_bytes();

    let colon_idx = p.find(':');
    let prefix_is_scheme = URL_SCHEMES.contains(&lower.as_str());
    let scheme_name = colon_idx.map(|i| p[..i].to_ascii_lowercase());
    let known_scheme = scheme_name
        .as_deref()
        .is_some_and(|s| URL_SCHEMES.contains(&s));
    let scheme_rest = colon_idx.map(|i| &p[i + 1..]);
    let url_prefix = known_scheme
        || (colon_idx.is_some()
            && p[..colon_idx.unwrap()].bytes().any(|b| b.is_ascii_alphabetic())
            && p.contains("://"));
    let drive_colon =
        bytes.len() == 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':';
    let drive_path =
        bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':';
    let win_path = drive_path
        || p.starts_with('\\')
        || (p.contains('\\') && bytes.iter().any(|b| b.is_ascii_alphanumeric()));
    let unix_path = p.starts_with('/') || p.starts_with("~/") || p.starts_with("./") || p.starts_with("../");
    let path_like = win_path || unix_path;
    let email_like = p.contains('@') && !p.contains("://");
    let email_local_ok = !p.contains('@')
        && bytes
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || b"._+-".contains(b));
    let hotkey = matches!(
        lower.as_str(),
        "ctrl" | "alt" | "shift" | "win" | "cmd" | "meta"
    ) || (p.contains('+')
        && p.split('+')
            .all(|part| !part.is_empty() && part.len() <= 12 && part.bytes().all(|b| b.is_ascii_alphanumeric())));
    let ident = bytes
        .iter()
        .all(|b| b.is_ascii_alphanumeric() || *b == b'_');
    // 下划线不是中文标点；前缀已是 ASCII 标识符形态时直接留在缓冲区，
    // 供 `MAX_RETRY_COUNT` / `foo_bar` 这类常量与蛇形标识符使用。
    let ident_ok = ident && bytes.len() >= 2;

    if ch.is_ascii_digit() {
        // 数字继续按原样进入 URL 端口、路径/文件名、邮箱用户名和带数字的标识符；
        // 普通拼音后跟数字仍返回 false，保留数字选候选的行为。
        // 邮箱用户名常见 `abcde889` 这类非拼音字母 + 数字：前缀不是可切分的拼音时
        // 首个数字就留在缓冲区，之后含数字的前缀继续放行；`zhangsan889` 这类纯拼音前缀
        // 仍保留数字选候选（用户可先上屏/切英文再输邮箱）。
        let has_digit = bytes.iter().any(|b| b.is_ascii_digit());
        let digit_ident = ident_ok
            && (bytes.iter().any(|b| b.is_ascii_uppercase()) || bytes.contains(&b'_'));
        let pinyin_composing = if scheme == ShuangpinScheme::None {
            can_segment_pinyin_prefix(&lower)
        } else {
            can_segment_shuangpin_prefix(p, scheme)
        };
        // 典型的邮箱用户名（abcde889）是一个非拼音英文词，通常至少 5 个字母且带元音；
        // 这个门槛避免把 `abc1`/`wsm1` 这类简拼误判成邮箱前缀、抢走选候选的数字键。
        let looks_like_email_name = bytes.len() >= 5
            && lower
                .bytes()
                .any(|b| matches!(b, b'a' | b'e' | b'i' | b'o' | b'u'));
        let email_digit_prefix =
            email_local_ok && (has_digit || (!pinyin_composing && looks_like_email_name));
        return url_prefix
            || path_like
            || email_like
            || p.contains('+')
            || digit_ident
            || email_digit_prefix;
    }

    match ch {
        ':' => {
            url_prefix
                || prefix_is_scheme
                || (bytes.len() == 1 && bytes[0].is_ascii_alphabetic())
                || email_like
        }
        '/' => {
            url_prefix
                || drive_path
                || unix_path
                || p.starts_with('/')
                || (p.ends_with(':') && known_scheme && scheme_rest.is_some())
        }
        '\\' => drive_path || win_path || p.starts_with('\\'),
        '@' => url_prefix || email_local_ok,
        '.' => url_prefix || path_like || email_like || drive_colon,
        '_' => url_prefix || path_like || email_like || hotkey || ident_ok,
        '+' => hotkey || url_prefix || email_like,
        '-' => url_prefix || path_like || email_like || hotkey,
        '~' => url_prefix || path_like,
        '?' | '=' | '&' | '#' | '%' | ';' | '!' | '$' | '(' | ')' | '[' | ']' | '{' | '}'
        | '*' | ',' | '\'' | '"' | '|' | '^' | '`' => url_prefix || path_like,
        _ => false,
    }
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
    fn l0_keeps_punctuation_in_buffer_for_raw_tokens_but_not_pinyin_sentences() {
        for (input, reason) in [
            ("https://github.com/abc/xyz", "url"),
            ("http://localhost:8080/api/v1", "url"),
            ("abcde889@gmail.com", "email"),
            ("C:\\Users\\test\\file.txt", "win_path_or_reg"),
            ("C:\\dir1\\file2.txt", "win_path_or_reg"),
            ("user@example.com", "email"),
            ("Ctrl+Shift+P", "hotkey"),
            ("Ctrl+Shift+1", "hotkey"),
            ("MAX_RETRY_COUNT", "const_ident"),
            ("foo_bar", "snake_ident"),
        ] {
            let mut buf = String::new();
            for ch in input.chars() {
                if ch.is_ascii_alphanumeric() {
                    buf.push(ch);
                } else {
                    assert!(
                        should_keep_l0_literal(&buf, ch),
                        "应该继续留在缓冲区: prefix={buf:?} ch={ch:?} ({input})"
                    );
                    buf.push(ch);
                }
            }
            assert_eq!(check_l0_passthrough(&buf, known), Some(reason), "输入 {input}");
        }
        // 普通拼音后跟标点仍然应当上屏 + 转换标点，不能被当成原样代码串。
        assert!(!should_keep_l0_literal("nihao", ','));
        assert!(!should_keep_l0_literal("nihao", '.'));
        assert!(!should_keep_l0_literal("nihao", '?'));
        assert!(!should_keep_l0_literal("wo", ':'));
        assert!(!should_keep_l0_literal("nihao", '2'));
        assert!(!should_keep_l0_literal("nihao", '8'));
        assert!(!should_keep_l0_literal("zhangsan", '8'));
        assert!(!should_keep_l0_literal("wozaiyong", '1'));
        assert!(!should_keep_l0_literal("zhangs", '8'));
    }

    #[test]
    fn l0_digits_do_not_steal_candidate_selection_in_full_or_shuangpin_composition() {
        // 全拼进行中的拼音（含末音节未敲完）后按数字仍然选候选
        assert!(!should_keep_l0_literal("zhangs", '1'));
        assert!(!should_keep_l0_literal("niha", '2'));
        assert!(!should_keep_l0_literal("abc", '1'));
        // 双拼原始按键串（小鹤 kj kj = 看看）必须识别为拼音组合，数字不能并进缓冲区
        assert!(!should_keep_l0_literal_with_scheme(
            "kjkj",
            '1',
            ShuangpinScheme::Xiaohe
        ));
        assert!(!should_keep_l0_literal_with_scheme(
            "kj",
            '1',
            ShuangpinScheme::Xiaohe
        ));
        assert!(!should_keep_l0_literal_with_scheme(
            "k",
            '1',
            ShuangpinScheme::Xiaohe
        ));
        // 邮箱用户名 `abcde` 仍然允许数字原样进入组合缓冲区
        assert!(should_keep_l0_literal_with_scheme(
            "abcde",
            '8',
            ShuangpinScheme::Xiaohe
        ));
        assert!(should_keep_l0_literal("abcde", '8'));
        assert!(should_keep_l0_literal_with_scheme(
            "abcde8",
            '8',
            ShuangpinScheme::Xiaohe
        ));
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
