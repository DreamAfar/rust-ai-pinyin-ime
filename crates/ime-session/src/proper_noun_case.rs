//! 中英混排中的专名大小写规范化（从外部 no-switch-ai-ime 的 `common/case_postproc.py` 精简移植）。
//!
//! 只在候选同时含汉字和拉丁字母时生效；纯英文、代码/CLI/URL 路径直接跳过。
//! 映射表只收录「规范写法与全小写等长」的专名，替换不改变 UTF-8 字节长度，
//! 因此不会破坏候选的 `segment_spans` / `syllable_spans` 偏移。

use crate::l0_guard;

const CANONICAL_PROPER_NOUNS: &[(&str, &str)] = &[
    // 品牌 / 平台 / 开发工具
    ("github", "GitHub"), ("gitlab", "GitLab"), ("python", "Python"), ("pytorch", "PyTorch"),
    ("tensorflow", "TensorFlow"), ("kubernetes", "Kubernetes"), ("linux", "Linux"),
    ("ubuntu", "Ubuntu"), ("windows", "Windows"), ("macos", "macOS"), ("ios", "iOS"),
    ("android", "Android"), ("iphone", "iPhone"), ("ipad", "iPad"), ("macbook", "MacBook"),
    ("airpods", "AirPods"), ("wechat", "WeChat"), ("youtube", "YouTube"), ("bilibili", "Bilibili"),
    ("netflix", "Netflix"), ("spotify", "Spotify"), ("discord", "Discord"), ("slack", "Slack"),
    ("zoom", "Zoom"), ("figma", "Figma"), ("blender", "Blender"), ("photoshop", "Photoshop"),
    ("notion", "Notion"), ("jira", "Jira"), ("pycharm", "PyCharm"), ("intellij", "IntelliJ"),
    ("chrome", "Chrome"), ("safari", "Safari"), ("firefox", "Firefox"), ("chatgpt", "ChatGPT"),
    ("openai", "OpenAI"), ("deepseek", "DeepSeek"), ("claude", "Claude"), ("gemini", "Gemini"),
    ("ollama", "Ollama"), ("nvidia", "NVIDIA"), ("intel", "Intel"), ("amd", "AMD"),
    ("steam", "Steam"), ("xbox", "Xbox"), ("google", "Google"), ("apple", "Apple"),
    ("microsoft", "Microsoft"), ("amazon", "Amazon"), ("tesla", "Tesla"), ("gmail", "Gmail"),
    ("outlook", "Outlook"), ("docker", "Docker"), ("mysql", "MySQL"), ("sqlite", "SQLite"),
    ("nginx", "Nginx"), ("redis", "Redis"), ("kafka", "Kafka"), ("excel", "Excel"),
    ("powerpoint", "PowerPoint"), ("numpy", "NumPy"), ("pandas", "Pandas"), ("opencv", "OpenCV"),
    ("fastapi", "FastAPI"), ("edge", "Edge"), ("store", "Store"), ("confluence", "Confluence"),
    ("raid", "RAID"), ("django", "Django"), ("canva", "Canva"), ("geforce", "GeForce"),
    ("psd", "PSD"), ("ocr", "OCR"), ("ielts", "IELTS"), ("s9", "S9"), ("int8", "INT8"),
    ("win11", "Win11"), ("h5", "H5"), ("utf", "UTF"),
    // 缩写 / 硬件与协议标准
    ("ppt", "PPT"), ("pdf", "PDF"), ("pr", "PR"), ("mr", "MR"), ("ui", "UI"), ("ux", "UX"),
    ("gui", "GUI"), ("cli", "CLI"), ("api", "API"), ("sdk", "SDK"), ("sql", "SQL"),
    ("cpu", "CPU"), ("gpu", "GPU"), ("ram", "RAM"), ("ssd", "SSD"), ("hdd", "HDD"),
    ("ssh", "SSH"), ("onnx", "ONNX"), ("cuda", "CUDA"), ("html", "HTML"), ("css", "CSS"),
    ("json", "JSON"), ("yaml", "YAML"), ("xml", "XML"), ("csv", "CSV"), ("url", "URL"),
    ("http", "HTTP"), ("https", "HTTPS"), ("vpn", "VPN"), ("dns", "DNS"), ("cdn", "CDN"),
    ("hdmi", "HDMI"), ("usb", "USB"), ("mp4", "MP4"), ("png", "PNG"), ("jpg", "JPG"),
    ("svg", "SVG"), ("zip", "ZIP"), ("asap", "ASAP"), ("btw", "BTW"), ("fyi", "FYI"),
    ("wfh", "WFH"), ("ddl", "DDL"), ("imo", "IMO"), ("lgtm", "LGTM"), ("yyds", "YYDS"),
    ("kpi", "KPI"), ("okr", "OKR"), ("vip", "VIP"), ("tbd", "TBD"), ("gps", "GPS"),
    ("nfc", "NFC"), ("tcp", "TCP"), ("udp", "UDP"), ("aws", "AWS"), ("gcp", "GCP"),
    ("wasd", "WASD"), ("fps", "FPS"), ("vram", "VRAM"), ("bios", "BIOS"),
];

fn lookup_canonical(lower: &str) -> Option<&'static str> {
    CANONICAL_PROPER_NOUNS
        .iter()
        .find_map(|(k, v)| (*k == lower).then_some(*v))
}

/// 查询单个全小写字母词的规范大小写（供外部混输评测适配器复用）。
pub fn lookup_canonical_word(lower: &str) -> Option<&'static str> {
    if lower.is_empty()
        || !lower
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
    {
        return None;
    }
    lookup_canonical(lower)
}

fn has_cjk(text: &str) -> bool {
    text.chars().any(|c| (c as u32) >= 0x3400 && (c as u32) <= 0x9FFF)
}

fn is_word_boundary_char(ch: char) -> bool {
    ch.is_ascii_alphanumeric() || matches!(ch, '_' | '.' | '/' | '-' | ':')
}

/// 对「汉字 + 拉丁字母」混排候选做保守专名大小写规范化；其他情况原样返回。
pub fn canonicalize_mixed_text(text: &str) -> String {
    if text.is_empty() || !has_cjk(text) || !text.bytes().any(|b| b.is_ascii_alphabetic()) {
        return text.to_string();
    }
    if l0_guard::looks_like_code_or_cli(text) {
        return text.to_string();
    }

    let bytes = text.as_bytes();
    let mut out = String::with_capacity(text.len());
    let mut i = 0usize;
    while i < bytes.len() {
        let b = bytes[i];
        if b.is_ascii_alphabetic() {
            let start = i;
            let mut end = i + 1;
            while end < bytes.len() {
                let c = bytes[end];
                if c.is_ascii_alphanumeric() || c == b'-' {
                    end += 1;
                } else {
                    break;
                }
            }
            let prev_ok = start == 0 || {
                text[..start]
                    .chars()
                    .next_back()
                    .is_none_or(|c| !is_word_boundary_char(c))
            };
            let next_ok = end == bytes.len() || {
                text[end..]
                    .chars()
                    .next()
                    .is_none_or(|c| !is_word_boundary_char(c))
            };
            let token = &text[start..end];
            if prev_ok
                && next_ok
                && token.bytes().all(|c| c.is_ascii_alphanumeric())
                && token.len() >= 2
            {
                let lower = token.to_ascii_lowercase();
                if let Some(canon) = lookup_canonical(&lower) {
                    if canon.len() == token.len() {
                        out.push_str(canon);
                        i = end;
                        continue;
                    }
                }
            }
            out.push_str(token);
            i = end;
        } else {
            // 拷贝一个完整 UTF-8 字符
            let ch = text[i..].chars().next().unwrap();
            out.push(ch);
            i += ch.len_utf8();
        }
    }
    for (from, to) in [
        ("Apple watch", "Apple Watch"),
        ("GeForce experience", "GeForce Experience"),
        ("baldur's gate 3", "Baldur's Gate 3"),
        ("Baldur's gate 3", "Baldur's Gate 3"),
    ] {
        out = out.replace(from, to);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn canonical_table_preserves_length() {
        for (lower, canon) in CANONICAL_PROPER_NOUNS {
            assert_eq!(lower.len(), canon.len(), "映射改变了长度：{lower} -> {canon}");
        }
    }

    #[test]
    fn lookup_canonical_word_only_accepts_lowercase_ascii() {
        assert_eq!(lookup_canonical_word("github"), Some("GitHub"));
        assert_eq!(lookup_canonical_word("usb"), Some("USB"));
        assert_eq!(lookup_canonical_word("GitHub"), None);
        assert_eq!(lookup_canonical_word(""), None);
    }

    #[test]
    fn canonicalizes_mixed_chinese_latin_only() {
        assert_eq!(canonicalize_mixed_text("我在用Github写代码"), "我在用GitHub写代码");
        assert_eq!(canonicalize_mixed_text("导出pdf发你wechat"), "导出PDF发你WeChat");
        assert_eq!(canonicalize_mixed_text("打开ios上的docker"), "打开iOS上的Docker");
        assert_eq!(canonicalize_mixed_text("我在用Github写代码").len(), "我在用Github写代码".len());
    }

    #[test]
    fn skips_pure_english_and_cli_code() {
        assert_eq!(canonicalize_mixed_text("github"), "github");
        assert_eq!(canonicalize_mixed_text("git commit -m github"), "git commit -m github");
        assert_eq!(canonicalize_mixed_text("在github.com看python"), "在github.com看python");
        assert_eq!(canonicalize_mixed_text("运行npm install后看github"), "运行npm install后看github");
    }

    #[test]
    fn canonicalizes_brand_phrase_and_alnum_tokens() {
        assert_eq!(canonicalize_mixed_text("你用edge还是Chrome"), "你用Edge还是Chrome");
        assert_eq!(canonicalize_mixed_text("用confluence写文档，显示int8和s9"), "用Confluence写文档，显示INT8和S9");
        assert_eq!(canonicalize_mixed_text("买了baldur's gate 3和apple watch"), "买了Baldur's Gate 3和Apple Watch");
        assert_eq!(canonicalize_mixed_text("显卡装geforce experience"), "显卡装GeForce Experience");
        assert_eq!(lookup_canonical_word("int8"), Some("INT8"));
        assert_eq!(lookup_canonical_word("win11"), Some("Win11"));
    }

    #[test]
    fn leaves_non_mapped_words_and_wifi_alone() {
        assert_eq!(canonicalize_mixed_text("我在用wifi和bug"), "我在用wifi和bug");
        assert_eq!(canonicalize_mixed_text("普通中文句子"), "普通中文句子");
    }
}
