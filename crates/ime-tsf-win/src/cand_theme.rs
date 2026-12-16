//! 候选栏主题 token（配色表）。
//!
//! 服务浮窗和宿主进程内候选窗共用同一份主题：服务解析一次，随
//! `OverlayAppearance.theme` 推给 DLL，两边用同一套 token 绘制。
//! 用户可以在配置目录（`%LOCALAPPDATA%\RustAiPinyinIME\ime_theme.json`）
//! 放一份同结构 JSON 覆盖任意字段（颜色写成 `"#RRGGBB"`）。

use serde::{Deserialize, Serialize};

/// `#RRGGBB` ↔ Windows COLORREF（0x00BBGGRR）
mod hex_color {
    use serde::de::Error as _;
    use serde::{Deserialize, Deserializer, Serializer};

    pub fn serialize<S: Serializer>(color: &u32, s: S) -> Result<S::Ok, S::Error> {
        let c = *color;
        s.serialize_str(&format!(
            "#{:02X}{:02X}{:02X}",
            c & 0xFF,
            (c >> 8) & 0xFF,
            (c >> 16) & 0xFF
        ))
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<u32, D::Error> {
        let s = String::deserialize(d)?;
        let t = s.trim().trim_start_matches('#');
        if t.len() != 6 {
            return Err(D::Error::custom(format!(
                "无效颜色 {s:?}，应为 #RRGGBB"
            )));
        }
        let r = u8::from_str_radix(&t[0..2], 16).map_err(D::Error::custom)?;
        let g = u8::from_str_radix(&t[2..4], 16).map_err(D::Error::custom)?;
        let b = u8::from_str_radix(&t[4..6], 16).map_err(D::Error::custom)?;
        Ok((r as u32) | ((g as u32) << 8) | ((b as u32) << 16))
    }
}

const fn rgb(r: u8, g: u8, b: u8) -> u32 {
    (r as u32) | ((g as u32) << 8) | ((b as u32) << 16)
}

/// 候选窗视觉 token。字段名与界面语义一一对应：
/// bg 面板底、text 主文字、text_dim 次要文字（整句未选中/序号/按钮）、
/// muted 提示文字、disabled 禁用翻页箭头、accent 蓝色强调、
/// accent_bg 活跃音节浅蓝底、hover 悬停底、selected 横排选中底、
/// divider 分隔线、border 面板描边、pinned/pinned_bg 锁定词绿字/绿底、
/// vert_sel_bg 竖排选中绿底、ai_dot AI 标记圆点。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct CandTheme {
    #[serde(with = "hex_color")]
    pub bg: u32,
    #[serde(with = "hex_color")]
    pub text: u32,
    #[serde(with = "hex_color")]
    pub text_dim: u32,
    #[serde(with = "hex_color")]
    pub muted: u32,
    #[serde(with = "hex_color")]
    pub disabled: u32,
    #[serde(with = "hex_color")]
    pub accent: u32,
    #[serde(with = "hex_color")]
    pub accent_bg: u32,
    #[serde(with = "hex_color")]
    pub hover: u32,
    #[serde(with = "hex_color")]
    pub selected: u32,
    #[serde(with = "hex_color")]
    pub divider: u32,
    #[serde(with = "hex_color")]
    pub border: u32,
    #[serde(with = "hex_color")]
    pub pinned: u32,
    #[serde(with = "hex_color")]
    pub pinned_bg: u32,
    #[serde(with = "hex_color")]
    pub vert_sel_bg: u32,
    #[serde(with = "hex_color")]
    pub ai_dot: u32,
    /// 星语原色：蓝（普通）、紫（词频被模型推翻）、橙（模型拿不准）、绿（用户选过）、黄（焦点）。
    #[serde(with = "hex_color")]
    pub nova_blue: u32,
    #[serde(with = "hex_color")]
    pub nova_purple: u32,
    #[serde(with = "hex_color")]
    pub nova_orange: u32,
    #[serde(with = "hex_color")]
    pub nova_green: u32,
    #[serde(with = "hex_color")]
    pub nova_focus: u32,
    /// 星语整句面板：词块上的字（白）。
    #[serde(with = "hex_color")]
    pub nova_chip_text: u32,
    /// 星语整句面板：焦点词块上的字（黑）。
    #[serde(with = "hex_color")]
    pub nova_focus_text: u32,
    /// 星语整句面板：字母行底色 + 备选格底色（浅灰）。
    #[serde(with = "hex_color")]
    pub nova_alt_fill: u32,
    /// 星语整句面板：词频份额 / 次要文字（灰）。
    #[serde(with = "hex_color")]
    pub nova_share: u32,
    /// 星语整句面板：备选分支连线（灰）。
    #[serde(with = "hex_color")]
    pub nova_branch: u32,
    /// 星语整句面板：字母行底色（深色，白字压在上面）。
    #[serde(with = "hex_color")]
    pub nova_letter_bg: u32,
    /// 星语整句面板：字母行文字（白 / 暗灰区分是否覆盖）。
    #[serde(with = "hex_color")]
    pub nova_letter_text: u32,
    /// 星语整句面板：未被词块覆盖的字母（暗灰）。
    #[serde(with = "hex_color")]
    pub nova_letter_dim: u32,
}

impl Default for CandTheme {
    fn default() -> Self {
        Self {
            // 与 ime_global_service.rs 原有 UI_* 常量严格一致（Win11 微软拼音风格）
            bg: rgb(255, 255, 255),
            text: rgb(26, 26, 26),
            text_dim: rgb(96, 96, 96),
            muted: rgb(150, 150, 150),
            disabled: rgb(205, 205, 205),
            accent: rgb(0, 103, 192),
            accent_bg: rgb(230, 240, 251),
            hover: rgb(243, 243, 243),
            selected: rgb(237, 241, 247),
            divider: rgb(236, 236, 236),
            border: rgb(214, 214, 214),
            pinned: rgb(16, 124, 65),
            pinned_bg: rgb(231, 245, 236),
            vert_sel_bg: rgb(35, 133, 84),
            ai_dot: rgb(124, 58, 237),
            // 与星语 nova-ui/src/model.cc 的默认色一致（#RRGGBB）。
            nova_blue: rgb(0x2f, 0x6f, 0xde),
            nova_purple: rgb(0x7b, 0x48, 0xd8),
            nova_orange: rgb(0xd2, 0x66, 0x24),
            nova_green: rgb(0x1f, 0x9d, 0x6b),
            nova_focus: rgb(0xf5, 0xc5, 0x18),
            // 与星语 nova-ui 默认深色主题（model.cc nova_ui_default_color / dark.yaml）一致。
            nova_chip_text: rgb(0xff, 0xff, 0xff), // chip_text 白
            // 视觉上是黑，但不用纯黑 #000000：整句面板用「黑色=透明」的逐像素
            // alpha 通道呈现，纯黑文字会在透明底上被抠出洞。
            nova_focus_text: rgb(0x01, 0x01, 0x01), // focus_text 黑（避开透明键色）
            nova_alt_fill: rgb(0x29, 0x29, 0x29),   // alt_fill #292929 深灰（备选格 + 字母行底）
            nova_share: rgb(0x80, 0x80, 0x80),      // share #808080
            nova_branch: rgb(0x8c, 0x8c, 0x8c),     // branch #8c8c8c
            nova_letter_bg: rgb(0x29, 0x29, 0x29),  // 字母行底同 alt_fill
            nova_letter_text: rgb(0xff, 0xff, 0xff),// primary 白
            nova_letter_dim: rgb(0x9e, 0x9e, 0x9e), // dim #9e9e9e 未覆盖字母
        }
    }
}

impl CandTheme {
    /// 从 JSON 文本解析主题；缺失字段回落到默认值。
    pub fn from_json(text: &str) -> Result<Self, String> {
        serde_json::from_str::<Self>(text).map_err(|e| e.to_string())
    }

    pub fn to_json(&self) -> String {
        serde_json::to_string_pretty(self).unwrap_or_default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hex_roundtrip_and_partial_override() {
        let t = CandTheme::default();
        let json = t.to_json();
        assert!(json.contains("#0067C0") || json.contains("#0067c0"), "{json}");
        let back = CandTheme::from_json(&json).unwrap();
        assert_eq!(back, t);
        // 只覆盖一个字段，其余保持默认
        let partial = CandTheme::from_json(r##"{"accent":"#FF0000"}"##).unwrap();
        assert_eq!(partial.accent, 0x0000FF);
        assert_eq!(partial.bg, t.bg);
        assert_eq!(partial.text, t.text);
    }

    #[test]
    fn bad_hex_is_rejected() {
        assert!(CandTheme::from_json(r#"{"bg":"red"}"#).is_err());
    }
}
