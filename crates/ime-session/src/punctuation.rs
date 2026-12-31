//! 上下文感知智能中英文标点映射（移植自 iOS `PunctuationMap.swift`，供 Windows 与跨平台共用）。
//!
//! 中文模式默认输出全角中文标点，但在明确的技术/数值/英文上下文中自动切为半角：
//! - 时间/比例/主机端口/协议与命名空间（`12:00`、`localhost:8080`、`https://`、`std::`、`C:\`）自动输出半角 `:`；
//! - 小数/IP/版本号/域名/邮箱/路径（`3.14`、`192.168.1.1`、`www.baidu.com`、`user@gmail.com`、`src/main.rs`、`C:\app\main.rs`）自动输出半角 `.`；
//! - Windows 盘符与 UNC 路径（`C:\`、`D:\Users\`、`\\server\share`）自动输出半角 `\`，普通中文列举保持顿号 `、`；
//! - 活跃 URL/路径查询串（`https://...`、`localhost:8080/api?...`）内自动保持 `?`、`;`、`,`、`.`、`:`、`_`、`~` 半角；
//! - 英文缩写与标识符（`don't`、`user_id`、`print(1, 2)`）自动保持 `'`、`_`、`(`、`,` 半角；
//! - 闭括号 `)` / `]` / `}` / `>` 与引号按最近未闭合开括号/开引号自动配对全/半角。

const MAX_CONTEXT_CHARS: usize = 128;

/// 维护当前输入位置前的轻量化滚动上下文（供 Windows TSF / 钩子模式追踪直通数字、符号与已上屏文本）
#[derive(Debug, Clone, Default)]
pub struct SmartPunctuationContext {
    recent: String,
}

impl SmartPunctuationContext {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn as_str(&self) -> &str {
        &self.recent
    }

    pub fn clear(&mut self) {
        self.recent.clear();
    }

    pub fn pop_char(&mut self) {
        self.recent.pop();
    }

    /// 追加已上屏文本或直通字符；遇到换行仅保留最后一行（避免前一行残留影响引号/括号配对）
    pub fn push_text(&mut self, text: &str) {
        if text.is_empty() {
            return;
        }
        if let Some(pos) = text.rfind(['\n', '\r']) {
            self.recent.clear();
            self.recent.push_str(&text[pos + 1..]);
        } else {
            self.recent.push_str(text);
        }
        self.trim_tail();
    }

    pub fn push_char(&mut self, ch: char) {
        if ch == '\n' || ch == '\r' {
            self.recent.clear();
            return;
        }
        self.recent.push(ch);
        self.trim_tail();
    }

    /// 记录 Windows 未被输入法拦截（直通给宿主应用）的物理按键，使 `12:00`、`3.14`、`localhost:8080`、
    /// `src/main.rs`、`print(1, 2)` 等场景在输入后续标点时拥有完整的前文上下文。
    pub fn record_win32_passthrough(
        &mut self,
        vk: u32,
        shift: bool,
        ctrl: bool,
        alt: bool,
        caps_on: bool,
    ) {
        // 单独按下修饰键不改变输入上下文（例如按住 Shift 准备敲 `:`）
        if matches!(
            vk,
            0x10 | 0x11 | 0x12 | 0x14 | 0x5B | 0x5C | 0x5D | 0xA0..=0xA5
        ) {
            return;
        }
        // 任意带 Ctrl/Alt 的快捷键或光标跳转/换行/删除键均清空滚动上下文，防止错配其他位置的文本
        if ctrl
            || alt
            || matches!(
                vk,
                0x09 | 0x0D | 0x1B | 0x21..=0x28 | 0x2D | 0x2E
            )
        {
            self.clear();
            return;
        }
        if vk == 0x08 {
            self.pop_char();
            return;
        }
        if let Some(ch) = win32_vk_to_ascii(vk, shift, caps_on) {
            self.push_char(ch);
        }
    }

    fn trim_tail(&mut self) {
        let count = self.recent.chars().count();
        if count > MAX_CONTEXT_CHARS {
            let skip = count - MAX_CONTEXT_CHARS;
            if let Some((byte_idx, _)) = self.recent.char_indices().nth(skip) {
                self.recent.drain(..byte_idx);
            }
        }
    }
}

/// 将 Windows 物理虚拟键码映射为中文标点拦截表对应的 ASCII 标点字符。
///
/// 注意：
/// - 处于拼写状态（`composing == true`）时，未按 Shift 的单引号 `0xDE`（`'`）留作拼音手动隔音符（如 `xi'an`），不在此拦截；
/// - 保持反引号 `` ` `` 与花括号 `{` `}` 直通，避免打扰 Markdown 与代码片段输入。
pub fn win32_vk_to_punct_ascii(vk: u32, shift: bool, composing: bool) -> Option<char> {
    match (vk, shift) {
        (0xBC, false) => Some(','),
        (0xBE, false) => Some('.'),
        (0xBC, true) => Some('<'),
        (0xBE, true) => Some('>'),
        (0xBF, true) => Some('?'),
        (0x31, true) => Some('!'),
        (0x34, true) => Some('$'),
        (0x36, true) => Some('^'),
        (0xBD, true) => Some('_'),
        (0xBA, false) => Some(';'),
        (0xBA, true) => Some(':'),
        (0x39, true) => Some('('),
        (0x30, true) => Some(')'),
        (0xDB, false) => Some('['),
        (0xDD, false) => Some(']'),
        (0xDC, false) => Some('\\'),
        (0xC0, true) => Some('~'),
        (0xDE, true) => Some('"'),
        (0xDE, false) if !composing => Some('\''),
        _ => None,
    }
}

/// 将标准 US-QWERTY 虚拟键码按物理键位转为原始 ASCII 字符（不经过中文标点转换）。
/// 用于组合态下 URL / 路径 / 邮箱等 L0 原样输入继续接收标点；普通标点仍走 `win32_vk_to_punct_ascii`。
pub fn win32_vk_to_literal_ascii(vk: u32, shift: bool) -> Option<char> {
    match (vk, shift) {
        (0x30..=0x39, false) => Some((b'0' + (vk - 0x30) as u8) as char),
        (0x60..=0x69, false) => Some((b'0' + (vk - 0x60) as u8) as char),
        (0x30, true) => Some(')'),
        (0x31, true) => Some('!'),
        (0x32, true) => Some('@'),
        (0x33, true) => Some('#'),
        (0x34, true) => Some('$'),
        (0x35, true) => Some('%'),
        (0x36, true) => Some('^'),
        (0x37, true) => Some('&'),
        (0x38, true) => Some('*'),
        (0x39, true) => Some('('),
        (0xBA, false) => Some(';'),
        (0xBA, true) => Some(':'),
        (0xBF, false) => Some('/'),
        (0xBF, true) => Some('?'),
        (0xBC, false) => Some(','),
        (0xBC, true) => Some('<'),
        (0xBE, false) => Some('.'),
        (0xBE, true) => Some('>'),
        (0xBD, false) => Some('-'),
        (0xBD, true) => Some('_'),
        (0xBB, false) => Some('='),
        (0xBB, true) => Some('+'),
        (0xDE, false) => Some('\''),
        (0xDE, true) => Some('"'),
        (0xDB, false) => Some('['),
        (0xDB, true) => Some('{'),
        (0xDD, false) => Some(']'),
        (0xDD, true) => Some('}'),
        (0xDC, false) => Some('\\'),
        (0xDC, true) => Some('|'),
        (0xC0, false) => Some('`'),
        (0xC0, true) => Some('~'),
        _ => None,
    }
}

/// 将标准 US-QWERTY 虚拟键码转为直通 ASCII 字符（用于上下文滚动追踪）
pub fn win32_vk_to_ascii(vk: u32, shift: bool, caps_on: bool) -> Option<char> {
    match vk {
        0x20 => Some(' '),
        0x30..=0x39 => {
            if !shift {
                Some((b'0' + (vk - 0x30) as u8) as char)
            } else {
                const SHIFT_DIGITS: [char; 10] = [')', '!', '@', '#', '$', '%', '^', '&', '*', '('];
                Some(SHIFT_DIGITS[(vk - 0x30) as usize])
            }
        }
        0x60..=0x69 => Some((b'0' + (vk - 0x60) as u8) as char),
        0x6A => Some('*'),
        0x6B => Some('+'),
        0x6D => Some('-'),
        0x6E => Some('.'),
        0x6F => Some('/'),
        0x41..=0x5A => {
            let upper = shift ^ caps_on;
            let base = if upper { b'A' } else { b'a' };
            Some((base + (vk - 0x41) as u8) as char)
        }
        0xBA => Some(if shift { ':' } else { ';' }),
        0xBB => Some(if shift { '+' } else { '=' }),
        0xBC => Some(if shift { '<' } else { ',' }),
        0xBD => Some(if shift { '_' } else { '-' }),
        0xBE => Some(if shift { '>' } else { '.' }),
        0xBF => Some(if shift { '?' } else { '/' }),
        0xC0 => Some(if shift { '~' } else { '`' }),
        0xDB => Some(if shift { '{' } else { '[' }),
        0xDC => Some(if shift { '|' } else { '\\' }),
        0xDD => Some(if shift { '}' } else { ']' }),
        0xDE => Some(if shift { '"' } else { '\'' }),
        _ => None,
    }
}

/// 根据是否处于中文标点模式及光标前上文，输出最终应上屏的标点字符串。
pub fn smart_chinese_punctuation(
    ascii: char,
    chinese_punct_mode: bool,
    context_before: &str,
) -> &'static str {
    if !chinese_punct_mode {
        return ascii_punct_str(ascii);
    }

    match ascii {
        '"' => smart_double_quote(context_before),
        '\'' => smart_single_quote(context_before),
        ':' => {
            if should_use_half_width_colon(context_before) {
                ":"
            } else {
                "："
            }
        }
        '.' => {
            if should_use_half_width_dot(context_before) {
                "."
            } else {
                "。"
            }
        }
        ',' => {
            if should_use_half_width_comma(context_before) {
                ","
            } else {
                "，"
            }
        }
        '?' => {
            if is_inside_active_url(context_before) {
                "?"
            } else {
                "？"
            }
        }
        ';' => {
            if is_inside_active_url(context_before) {
                ";"
            } else {
                "；"
            }
        }
        '_' => {
            if should_use_half_width_underscore(context_before) {
                "_"
            } else {
                "——"
            }
        }
        '~' => {
            if is_inside_active_url(context_before) || is_inside_file_path(context_before) {
                "~"
            } else {
                "～"
            }
        }
        '\\' => {
            if should_use_half_width_backslash(context_before) {
                "\\"
            } else {
                "、"
            }
        }
        '(' => {
            if should_use_half_width_open_paren(context_before) {
                "("
            } else {
                "（"
            }
        }
        ')' => paired_closer(")", "）", '(', '（', context_before),
        ']' => paired_closer("]", "】", '[', '【', context_before),
        '}' => paired_closer("}", "｝", '{', '｛', context_before),
        '>' => paired_closer(">", "》", '<', '《', context_before),
        '!' => "！",
        '$' => "￥",
        '^' => "……",
        '[' => "【",
        '{' => "｛",
        '<' => "《",
        '`' => "·",
        _ => ascii_punct_str(ascii),
    }
}

fn ascii_punct_str(ascii: char) -> &'static str {
    match ascii {
        ',' => ",",
        '.' => ".",
        '?' => "?",
        '!' => "!",
        ':' => ":",
        ';' => ";",
        '(' => "(",
        ')' => ")",
        '[' => "[",
        ']' => "]",
        '{' => "{",
        '}' => "}",
        '<' => "<",
        '>' => ">",
        '\\' => "\\",
        '^' => "^",
        '_' => "_",
        '~' => "~",
        '$' => "$",
        '`' => "`",
        '"' => "\"",
        '\'' => "'",
        _ => "",
    }
}

/// 提取光标前紧邻的连续非空白 ASCII 词段
fn trailing_ascii_token(context: &str) -> &str {
    if context.is_empty() {
        return "";
    }
    let bytes = context.as_bytes();
    let mut start = bytes.len();
    while start > 0 {
        let b = bytes[start - 1];
        if b.is_ascii() && !b.is_ascii_whitespace() {
            start -= 1;
        } else {
            break;
        }
    }
    &context[start..]
}

fn has_non_ascii(context: &str) -> bool {
    !context.is_ascii()
}

/// `12:00`、`23:59:59`、`localhost:8080`、`https://`、`std::`、`C:\`、`foo:bar`
fn should_use_half_width_colon(context: &str) -> bool {
    let Some(last) = context.chars().last() else {
        return false;
    };
    if last.is_ascii_alphanumeric() {
        return true;
    }
    if last == ':' {
        let token = trailing_ascii_token(context);
        return token.len() >= 2 || !has_non_ascii(context);
    }
    false
}

/// `3.14`、`192.168.1.1`、`v1.0.2`、`www.baidu.com`、`https://github.com`、`user@gmail.com`、
/// `src/main.rs`、`C:\app\main.rs`、`github.com`（纯 ASCII 上文）
fn should_use_half_width_dot(context: &str) -> bool {
    let Some(last) = context.chars().last() else {
        return false;
    };
    let token = trailing_ascii_token(context);
    if last.is_ascii_digit() {
        // 时钟时间（如「现在12:00」+ 句号）默认输出中文句号，避免破坏「现在12:00。」
        if is_clock_time_token(token) {
            return false;
        }
        return true;
    }
    if !last.is_ascii_alphabetic() {
        return false;
    }
    if is_url_scheme_or_host_prefix(token)
        || is_inside_active_url(context)
        || is_inside_file_path(context)
    {
        return true;
    }
    // 已包含 `.`、`@`、`_`（如 `foo.bar`、`a@gmail`、`my_file`）的连续 ASCII 词段
    if token.contains('.') || token.contains('@') || token.contains('_') {
        return true;
    }
    // 整段上文不含中文（纯英文/域名/文件名输入场景，如直接输入 `github.com`、`main.rs`）
    !has_non_ascii(context)
}

/// 逗号在未闭合的半角 `(` / `[` / `{`（如 `foo(1, 2)`、`[1, 2, 3]`）或活跃 URL 查询串内输出半角 `,`，
/// 普通中文夹数字/日期/路径场景（如「买了3，花了5块」「今天11/29，周末」「编辑src/main.rs，改一下」）保持中文 `，`
fn should_use_half_width_comma(context: &str) -> bool {
    if context.is_empty() {
        return false;
    }
    if is_inside_active_url(context) {
        return true;
    }
    if is_inside_unmatched_half_width_bracket(context) {
        if let Some(ch) = context.chars().rev().find(|c| !c.is_whitespace()) {
            if ch.is_ascii() {
                return true;
            }
        }
    }
    false
}

/// `user_id`、`snake_case`、`v1_0` 自动半角 `_`；中文或空白后保持破折号 `——`
fn should_use_half_width_underscore(context: &str) -> bool {
    let Some(last) = context.chars().last() else {
        return false;
    };
    last.is_ascii_alphanumeric()
        || last == '_'
        || is_inside_active_url(context)
        || is_inside_file_path(context)
}

/// Windows 盘符与 UNC 路径（如 `C:\`、`C:\Users\`、`\\server\share`）自动半角 `\`；中文语境输出 `、`
fn should_use_half_width_backslash(context: &str) -> bool {
    let token = trailing_ascii_token(context);
    if token.is_empty() {
        return false;
    }
    let bytes = token.as_bytes();
    // `C:` 后紧跟反斜杠 -> `C:\`
    if bytes.len() == 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' {
        return true;
    }
    // 已处于 Windows 盘符路径 `C:\...` 或 UNC 路径 `\...` 中
    if (bytes.len() >= 3 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' && bytes[2] == b'\\')
        || token.starts_with('\\')
    {
        return true;
    }
    false
}

/// 代码/函数调用场景（纯 ASCII 上文的 `print(`、`f(`，或含 `.`/`_`/`::` 的标识符如 `console.log(`、`std::max(`）自动半角 `(`；
/// 中文夹英文名词（如「我买了iPhone（国行）」）保持中文 `（`
fn should_use_half_width_open_paren(context: &str) -> bool {
    let Some(last) = context.chars().last() else {
        return false;
    };
    if is_inside_active_url(context) {
        return true;
    }
    if !(last.is_ascii_alphanumeric() || last == '_') {
        return false;
    }
    let token = trailing_ascii_token(context);
    if token.contains('.') || token.contains('_') || token.contains("::") {
        return true;
    }
    !has_non_ascii(context)
}

/// 活跃 URL 串（含 `://` 如 `https://...`，或 `<host>:<port>/...` 如 `localhost:8080/api`）
fn is_inside_active_url(context: &str) -> bool {
    let token = trailing_ascii_token(context);
    if token.len() < 4 {
        return false;
    }
    if token.contains("://") {
        return true;
    }
    if let Some(colon_idx) = token.find(':') {
        if let Some(rel_slash) = token[colon_idx..].find('/') {
            let host = &token[..colon_idx];
            let port = &token[colon_idx + 1..colon_idx + rel_slash];
            return !host.is_empty()
                && !port.is_empty()
                && port.bytes().all(|b| b.is_ascii_digit());
        }
    }
    false
}

/// 活跃文件路径串（Unix `/usr/bin`、`~/dir`、`./app`、`src/main` 或 Windows `C:\Users\app`、`\\server\share`），
/// 排除纯数字日期/分数（`11/29`、`3/4`）
fn is_inside_file_path(context: &str) -> bool {
    let token = trailing_ascii_token(context);
    if token.len() < 2 {
        return false;
    }
    if token.contains('/') {
        if token.starts_with('/')
            || token.starts_with("~/")
            || token.starts_with("./")
            || token.starts_with("../")
        {
            return true;
        }
        if token.bytes().any(|b| b.is_ascii_alphabetic()) {
            return true;
        }
    }
    if token.contains('\\') {
        let bytes = token.as_bytes();
        if (bytes.len() >= 3
            && bytes[0].is_ascii_alphabetic()
            && bytes[1] == b':'
            && bytes[2] == b'\\')
            || token.starts_with("\\\\")
        {
            return true;
        }
    }
    false
}

fn is_url_scheme_or_host_prefix(token: &str) -> bool {
    token.eq_ignore_ascii_case("www")
        || token.eq_ignore_ascii_case("http")
        || token.eq_ignore_ascii_case("https")
        || token.eq_ignore_ascii_case("ftp")
        || token.eq_ignore_ascii_case("localhost")
}

/// 判断是否为纯时钟时间串（如 `12:00`、`9:30`、`23:59:59`）
fn is_clock_time_token(token: &str) -> bool {
    if !token.contains(':') || token.contains('.') || token.contains('/') || token.contains('\\') {
        return false;
    }
    let parts: Vec<&str> = token.split(':').collect();
    if parts.len() != 2 && parts.len() != 3 {
        return false;
    }
    parts
        .iter()
        .all(|p| !p.is_empty() && p.len() <= 2 && p.bytes().all(|b| b.is_ascii_digit()))
}

/// 单引号：英文词中缩写/所有格（`don't`、`it's`、`Rust's`）输出半角 `'`；其余按中文单引号 `‘’` 配对
fn smart_single_quote(context: &str) -> &'static str {
    if let Some(last) = context.chars().last() {
        if last.is_ascii_alphabetic() {
            return "'";
        }
    }
    paired_quote('‘', '’', "‘", "’", context)
}

/// 双引号：代码赋值/键值（`id="1"`、`key:"v"`）或闭合同一行纯 ASCII 串内的半角 `"` 时输出半角 `"`；
/// 若上文早先出现过孤立英寸符号（如 `27" 显示器，他说`）且其后已有中文或换行，则恢复正常中文双引号 `“”` 配对
fn smart_double_quote(context: &str) -> &'static str {
    if !context.is_empty() {
        if let Some(last) = context.chars().last() {
            if (last == '=' || last == ':') && trailing_ascii_token(context).len() >= 2 {
                return "\"";
            }
        }
        let ascii_quotes = context.bytes().filter(|&b| b == b'"').count();
        if ascii_quotes % 2 == 1 {
            if let Some(last_idx) = context.rfind('"') {
                let tail = &context[last_idx + 1..];
                let stays_in_code_span =
                    tail.is_ascii() && !tail.bytes().any(|b| b == b'\n' || b == b'\r');
                if stays_in_code_span {
                    let last_chinese = context.chars().rev().find(|&c| c == '“' || c == '”');
                    if last_chinese != Some('“') {
                        return "\"";
                    }
                }
            }
        }
    }
    paired_quote('“', '”', "“", "”", context)
}

/// 闭括号智能配对：向前查找最近一个未闭合的同类开括号，按其全/半角决定闭括号形态
fn paired_closer(
    ascii_close_str: &'static str,
    full_close_str: &'static str,
    ascii_open: char,
    full_open: char,
    context: &str,
) -> &'static str {
    let ascii_close = ascii_close_str.chars().next().unwrap_or(')');
    let full_close = full_close_str.chars().next().unwrap_or('）');
    let mut depth = 0usize;
    for ch in context.chars().rev() {
        if ch == ascii_close || ch == full_close {
            depth += 1;
        } else if ch == ascii_open {
            if depth == 0 {
                return ascii_close_str;
            }
            depth -= 1;
        } else if ch == full_open {
            if depth == 0 {
                return full_close_str;
            }
            depth -= 1;
        }
    }
    if is_inside_active_url(context) {
        return ascii_close_str;
    }
    full_close_str
}

/// 检查是否位于纯 ASCII 代码/列表的未闭合半角开括号内（如 `print(1`、`[1, 2`）；
/// 若括号内已包含中文注释（如 `(注：买了3`），返回 false 以保持中文逗号 `，`
fn is_inside_unmatched_half_width_bracket(context: &str) -> bool {
    let mut paren = 0usize;
    let mut square = 0usize;
    let mut curly = 0usize;
    for (byte_idx, ch) in context.char_indices().rev() {
        let after = &context[byte_idx + ch.len_utf8()..];
        match ch {
            ')' => paren += 1,
            '(' => {
                if paren == 0 {
                    return after.is_ascii();
                }
                paren -= 1;
            }
            '）' => paren += 1,
            '（' => {
                if paren == 0 {
                    return false;
                }
                paren -= 1;
            }
            ']' => square += 1,
            '[' => {
                if square == 0 {
                    return after.is_ascii();
                }
                square -= 1;
            }
            '】' => square += 1,
            '【' => {
                if square == 0 {
                    return false;
                }
                square -= 1;
            }
            '}' => curly += 1,
            '{' => {
                if curly == 0 {
                    return after.is_ascii();
                }
                curly -= 1;
            }
            '｝' => curly += 1,
            '｛' => {
                if curly == 0 {
                    return false;
                }
                curly -= 1;
            }
            _ => {}
        }
    }
    false
}

/// 上文里最近的一个同类引号是左引号，就补右引号；否则开一个新的左引号
fn paired_quote(
    open_ch: char,
    close_ch: char,
    open_str: &'static str,
    close_str: &'static str,
    context: &str,
) -> &'static str {
    match context.chars().rev().find(|&c| c == open_ch || c == close_ch) {
        Some(c) if c == open_ch => close_str,
        _ => open_str,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_smart_colon_and_dot_for_time_decimal_ip_url_and_paths() {
        // 时间、比例、主机端口、协议、命名空间、盘符 -> 半角 `:`
        assert_eq!(smart_chinese_punctuation(':', true, "现在12"), ":");
        assert_eq!(smart_chinese_punctuation(':', true, "localhost"), ":");
        assert_eq!(smart_chinese_punctuation(':', true, "https"), ":");
        assert_eq!(smart_chinese_punctuation(':', true, "std:"), ":");
        assert_eq!(smart_chinese_punctuation(':', true, "C"), ":");
        // 中文后 -> 全角 `：`
        assert_eq!(smart_chinese_punctuation(':', true, "注意"), "：");
        assert_eq!(smart_chinese_punctuation(':', true, ""), "：");

        // 小数、IP、版本号、URL、邮箱、文件路径、纯 ASCII 域名 -> 半角 `.`
        assert_eq!(smart_chinese_punctuation('.', true, "圆周率3"), ".");
        assert_eq!(smart_chinese_punctuation('.', true, "地址192.168.1"), ".");
        assert_eq!(smart_chinese_punctuation('.', true, "版本v1"), ".");
        assert_eq!(smart_chinese_punctuation('.', true, "访问www"), ".");
        assert_eq!(smart_chinese_punctuation('.', true, "打开https://github"), ".");
        assert_eq!(smart_chinese_punctuation('.', true, "发给user@gmail"), ".");
        assert_eq!(smart_chinese_punctuation('.', true, "编辑src/main"), ".");
        assert_eq!(smart_chinese_punctuation('.', true, "打开C:\\app\\main"), ".");
        assert_eq!(smart_chinese_punctuation('.', true, "github"), ".");

        // 时钟时间后 & 中文句夹英文名词后 -> 全角 `。`
        assert_eq!(smart_chinese_punctuation('.', true, "现在12:00"), "。");
        assert_eq!(smart_chinese_punctuation('.', true, "我买了iPhone"), "。");
        assert_eq!(smart_chinese_punctuation('.', true, "今天天气不错"), "。");

        // Windows 盘符路径 `\` -> 半角 `\`，普通中文列举 -> `、`
        assert_eq!(smart_chinese_punctuation('\\', true, "C:"), "\\");
        assert_eq!(smart_chinese_punctuation('\\', true, "路径C:\\Users"), "\\");
        assert_eq!(smart_chinese_punctuation('\\', true, "苹果"), "、");
    }

    #[test]
    fn test_smart_url_comma_underscore_parens_and_quotes() {
        // 活跃 URL 内保持 `?` `;` `,` `~` 半角；空格或中文后恢复全角
        assert_eq!(
            smart_chinese_punctuation('?', true, "打开https://example.com/api"),
            "?"
        );
        assert_eq!(
            smart_chinese_punctuation('?', true, "打开localhost:8080/api"),
            "?"
        );
        assert_eq!(
            smart_chinese_punctuation('?', true, "打开https://example.com/api 吗"),
            "？"
        );
        assert_eq!(smart_chinese_punctuation('~', true, "进入~/"), "~");
        assert_eq!(smart_chinese_punctuation('~', true, "你好"), "～");

        // 逗号：半角括号内纯 ASCII 列表半角，普通中文数字/日期/路径全角
        assert_eq!(smart_chinese_punctuation(',', true, "print(1"), ",");
        assert_eq!(smart_chinese_punctuation(',', true, "[1, 2"), ",");
        assert_eq!(smart_chinese_punctuation(',', true, "买了3"), "，");
        assert_eq!(smart_chinese_punctuation(',', true, "今天11/29"), "，");
        assert_eq!(smart_chinese_punctuation(',', true, "编辑src/main.rs"), "，");
        assert_eq!(smart_chinese_punctuation(',', true, "(注：买了3"), "，");

        // 下划线 vs 破折号
        assert_eq!(smart_chinese_punctuation('_', true, "变量user"), "_");
        assert_eq!(smart_chinese_punctuation('_', true, "他说"), "——");

        // 开闭括号智能配对
        assert_eq!(smart_chinese_punctuation('(', true, "print"), "(");
        assert_eq!(smart_chinese_punctuation('(', true, "调用console.log"), "(");
        assert_eq!(smart_chinese_punctuation('(', true, "我买了iPhone"), "（");
        assert_eq!(smart_chinese_punctuation(')', true, "(中文"), ")");
        assert_eq!(smart_chinese_punctuation(')', true, "（abc"), "）");
        assert_eq!(smart_chinese_punctuation(']', true, "[1, 2"), "]");
        assert_eq!(smart_chinese_punctuation(']', true, "【备注"), "】");
        assert_eq!(smart_chinese_punctuation('>', true, "<div"), ">");
        assert_eq!(smart_chinese_punctuation('>', true, "《三体"), "》");

        // 单双引号智能配对与英文缩写/代码赋值
        assert_eq!(smart_chinese_punctuation('\'', true, "don"), "'");
        assert_eq!(smart_chinese_punctuation('\'', true, "他说"), "‘");
        assert_eq!(smart_chinese_punctuation('\'', true, "他说‘好"), "’");
        assert_eq!(smart_chinese_punctuation('"', true, "id="), "\"");
        assert_eq!(smart_chinese_punctuation('"', true, "id=\"123"), "\"");
        assert_eq!(smart_chinese_punctuation('"', true, "他说"), "“");
        assert_eq!(smart_chinese_punctuation('"', true, "他说“你好"), "”");
        assert_eq!(smart_chinese_punctuation('"', true, "27\" 显示器，他说"), "“");
    }

    #[test]
    fn test_half_width_mode_and_composing_apostrophe_guard() {
        // 半角标点模式下全部原样输出半角
        assert_eq!(smart_chinese_punctuation(',', false, "你好"), ",");
        assert_eq!(smart_chinese_punctuation('.', false, "你好"), ".");
        assert_eq!(smart_chinese_punctuation('(', false, "你好"), "(");
        assert_eq!(smart_chinese_punctuation('"', false, "你好"), "\"");
        assert_eq!(smart_chinese_punctuation('_', false, "你好"), "_");

        // 拼写态下未按 Shift 的单引号 `0xDE` 不被标点拦截（留给拼音手动隔音符 `xi'an`）
        assert_eq!(win32_vk_to_punct_ascii(0xDE, false, true), None);
        assert_eq!(win32_vk_to_punct_ascii(0xDE, false, false), Some('\''));
        assert_eq!(win32_vk_to_punct_ascii(0xDE, true, true), Some('"'));
    }

    #[test]
    fn test_context_tracker_passthrough_and_reset() {
        let mut ctx = SmartPunctuationContext::new();
        ctx.push_text("现在");
        ctx.record_win32_passthrough(0x31, false, false, false, false); // '1'
        ctx.record_win32_passthrough(0x32, false, false, false, false); // '2'
        // 按住 Shift 准备打冒号不应清空上下文
        ctx.record_win32_passthrough(0x10, true, false, false, false);
        assert_eq!(smart_chinese_punctuation(':', true, ctx.as_str()), ":");
        ctx.push_text(":");
        ctx.record_win32_passthrough(0x30, false, false, false, false); // '0'
        ctx.record_win32_passthrough(0x30, false, false, false, false); // '0'
        assert_eq!(ctx.as_str(), "现在12:00");
        assert_eq!(smart_chinese_punctuation('.', true, ctx.as_str()), "。");

        // 退格删除后恢复前序状态，回车/方向键清空上下文
        ctx.record_win32_passthrough(0x08, false, false, false, false);
        assert_eq!(ctx.as_str(), "现在12:0");
        ctx.record_win32_passthrough(0x0D, false, false, false, false);
        assert_eq!(ctx.as_str(), "");
    }
}
