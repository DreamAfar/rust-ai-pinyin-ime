//! 候选里的时间 / 日期：像主流输入法那样，打 `shijian` 时在「时间」后面跟当前时间，
//! 打 `riqi` 跟今天的日期，打 `xingqi` 跟星期几，打 `jintian` / `mingtian` / `zuotian` 等跟对应日期。
//!
//! 跟 `emoji.rs` 一样：只在 AI 重排之后插入，不进打分池，也不进个人词库：选中只上屏这句文字。
//! 首选永远是原来的词（空格照常上屏「时间」），时间日期只作为它后面的第 2、3 个候选。
//!
//! 触发条件：整串输入正好是这个词的编码——全拼直接拼 (`shijian`)，双拼按当前方案逐音节
//! 映射成两键（小鹤 `uijm`）。半截输入、句中逐段选词、九宫格都不插。

use ime_core::{Candidate, ShuangpinScheme};

/// 时间类候选的标签
pub const TIME_TAG: &str = "[时间]";
/// 日期类候选的标签
pub const DATE_TAG: &str = "[日期]";
/// 星期类候选的标签
pub const WEEKDAY_TAG: &str = "[星期]";

/// 只看前几个词候选（第一页靠前的位置）
const SCAN_WORDS: usize = 6;
/// 每个词后面最多跟几个动态候选
const PER_WORD: usize = 2;
/// 一次最多插几个
const TOTAL: usize = 4;

/// 本地钟表时间（秒级）。`weekday`：0 = 周日，1 = 周一，…，6 = 周六（与 C `tm_wday` / Win32 `SYSTEMTIME` 一致）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LocalCivilTime {
    pub year: i32,
    /// 1..=12
    pub month: u32,
    /// 1..=31
    pub day: u32,
    pub hour: u32,
    pub minute: u32,
    pub second: u32,
    /// 0 = 周日 … 6 = 周六
    pub weekday: u32,
}

impl LocalCivilTime {
    /// 当前本地时间。
    #[cfg(windows)]
    pub fn now() -> Self {
        #[repr(C)]
        struct SystemTime {
            year: u16,
            month: u16,
            day_of_week: u16,
            day: u16,
            hour: u16,
            minute: u16,
            second: u16,
            milliseconds: u16,
        }
        #[link(name = "kernel32")]
        extern "system" {
            fn GetLocalTime(lp_system_time: *mut SystemTime);
        }
        let mut st = SystemTime {
            year: 0,
            month: 0,
            day_of_week: 0,
            day: 0,
            hour: 0,
            minute: 0,
            second: 0,
            milliseconds: 0,
        };
        // SAFETY: `st` 是合法可写的 SYSTEMTIME 布局，GetLocalTime 只写它指向的 16 字节
        unsafe { GetLocalTime(&mut st) };
        Self {
            year: st.year as i32,
            month: st.month as u32,
            day: st.day as u32,
            hour: st.hour as u32,
            minute: st.minute as u32,
            second: st.second as u32,
            weekday: st.day_of_week as u32,
        }
    }

    /// 当前本地时间（Unix / iOS / macOS / Android）。
    #[cfg(unix)]
    pub fn now() -> Self {
        use std::time::{SystemTime, UNIX_EPOCH};
        let secs = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        let mut tm: libc::tm = unsafe { std::mem::zeroed() };
        // SAFETY: `t` 与 `tm` 都是合法指针，localtime_r 只会写 `tm`
        let ok = unsafe { !libc::localtime_r(&(secs as libc::time_t), &mut tm).is_null() };
        if ok {
            Self {
                year: tm.tm_year as i32 + 1900,
                month: (tm.tm_mon + 1) as u32,
                day: tm.tm_mday as u32,
                hour: tm.tm_hour as u32,
                minute: tm.tm_min as u32,
                second: tm.tm_sec as u32,
                weekday: tm.tm_wday as u32,
            }
        } else {
            Self::from_unix_utc(secs)
        }
    }

    /// 其它平台没有本地时区接口：按 UTC 取时间（只用于兜底）。
    #[cfg(not(any(windows, unix)))]
    pub fn now() -> Self {
        use std::time::{SystemTime, UNIX_EPOCH};
        let secs = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        Self::from_unix_utc(secs)
    }

    /// 由 UTC Unix 秒构造（`localtime_r` 失败时的兜底，也用于测试）。
    pub fn from_unix_utc(secs: i64) -> Self {
        let days = secs.div_euclid(86_400);
        let rem = secs.rem_euclid(86_400);
        let (year, month, day) = civil_from_days(days);
        Self {
            year,
            month,
            day,
            hour: (rem / 3600) as u32,
            minute: ((rem % 3600) / 60) as u32,
            second: (rem % 60) as u32,
            weekday: weekday_from_days(days),
        }
    }

    /// 相对今天偏移 `offset` 天后的公历日期 `(年, 月, 日)`。
    pub fn shifted_date(&self, offset: i32) -> (i32, u32, u32) {
        civil_from_days(days_from_civil(self.year, self.month, self.day) + offset as i64)
    }

    /// `2026-12-28`
    pub fn iso_date(&self) -> String {
        let (y, m, d) = self.shifted_date(0);
        format!("{y:04}-{m:02}-{d:02}")
    }

    /// `2026年12月28日`
    pub fn chinese_date(&self) -> String {
        let (y, m, d) = self.shifted_date(0);
        format!("{y}年{m}月{d}日")
    }

    /// `09:05`
    pub fn clock(&self) -> String {
        format!("{:02}:{:02}", self.hour, self.minute)
    }

    /// `09:05:03`
    pub fn clock_with_seconds(&self) -> String {
        format!("{:02}:{:02}:{:02}", self.hour, self.minute, self.second)
    }

    /// `星期一`
    pub fn weekday_chinese(&self) -> String {
        const NAMES: [&str; 7] = ["日", "一", "二", "三", "四", "五", "六"];
        format!("星期{}", NAMES[(self.weekday % 7) as usize])
    }

    /// `周一`
    pub fn weekday_short(&self) -> String {
        const NAMES: [&str; 7] = ["日", "一", "二", "三", "四", "五", "六"];
        format!("周{}", NAMES[(self.weekday % 7) as usize])
    }
}

/// 公历日期 → 自 1970-01-01 起的天数（Howard Hinnant 的 days_from_civil）。
fn days_from_civil(year: i32, month: u32, day: u32) -> i64 {
    let y = year as i64 - if month <= 2 { 1 } else { 0 };
    let m = month as i64;
    let d = day as i64;
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let doy = (153 * (m + if m > 2 { -3 } else { 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// 自 1970-01-01 起的天数 → 公历日期 `(年, 月, 日)`（Howard Hinnant 的 civil_from_days）。
fn civil_from_days(days: i64) -> (i32, u32, u32) {
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = mp + if mp < 10 { 3 } else { -9 };
    let y = y + if m <= 2 { 1 } else { 0 };
    (y as i32, m as u32, d as u32)
}

/// 自 1970-01-01（周四）起的天数 → 0 = 周日 … 6 = 周六。
fn weekday_from_days(days: i64) -> u32 {
    (days + 4).rem_euclid(7) as u32
}

/// 触发词后面跟什么。
#[derive(Debug, Clone, Copy)]
enum Kind {
    /// 当前时间
    Time,
    /// 今天的日期
    Today,
    /// 相对今天偏移的天数（昨天 -1、明天 +1…）
    Offset(i32),
    /// 今天是星期几
    Weekday,
}

struct Trigger {
    /// 候选里的词文本：只有这个候选在候选表前列时才在它后面插
    word: &'static str,
    /// 这个词的标准拼音音节：全拼直接拼接，双拼按当前方案逐音节映射成两键
    syllables: &'static [&'static str],
    kind: Kind,
}

/// 触发词表。按音节查编码，跟词库/解码结果无关；新增触发词只改这里。
const TRIGGERS: &[Trigger] = &[
    Trigger { word: "时间", syllables: &["shi", "jian"], kind: Kind::Time },
    Trigger { word: "日期", syllables: &["ri", "qi"], kind: Kind::Today },
    Trigger { word: "星期", syllables: &["xing", "qi"], kind: Kind::Weekday },
    Trigger { word: "今天", syllables: &["jin", "tian"], kind: Kind::Today },
    Trigger { word: "昨天", syllables: &["zuo", "tian"], kind: Kind::Offset(-1) },
    Trigger { word: "明天", syllables: &["ming", "tian"], kind: Kind::Offset(1) },
    Trigger { word: "前天", syllables: &["qian", "tian"], kind: Kind::Offset(-2) },
    Trigger { word: "后天", syllables: &["hou", "tian"], kind: Kind::Offset(2) },
    Trigger { word: "现在", syllables: &["xian", "zai"], kind: Kind::Time },
    Trigger { word: "几点", syllables: &["ji", "dian"], kind: Kind::Time },
];

impl Trigger {
    /// 该触发词在这套输入方案下的按键编码（小写）。某个音节在当前双拼方案里拼不出来时返回 `None`。
    fn code(&self, scheme: ShuangpinScheme) -> Option<String> {
        match scheme.scheme() {
            None => Some(self.syllables.concat()),
            Some(table) => {
                let mut code = String::with_capacity(self.syllables.len() * 2);
                for syllable in self.syllables {
                    let keys = table.encode(syllable)?;
                    code.push((keys[0] as char).to_ascii_lowercase());
                    code.push((keys[1] as char).to_ascii_lowercase());
                }
                Some(code)
            }
        }
    }

    /// 后面要跟的动态候选：(标签, 文本)。
    fn render(&self, now: &LocalCivilTime) -> Vec<(&'static str, String)> {
        match self.kind {
            Kind::Time => vec![
                (TIME_TAG, now.clock()),
                (TIME_TAG, now.clock_with_seconds()),
            ],
            Kind::Weekday => vec![
                (WEEKDAY_TAG, now.weekday_chinese()),
                (WEEKDAY_TAG, now.weekday_short()),
            ],
            Kind::Today => date_items(now, 0),
            Kind::Offset(days) => date_items(now, days),
        }
    }
}

fn date_items(now: &LocalCivilTime, offset: i32) -> Vec<(&'static str, String)> {
    let (y, m, d) = now.shifted_date(offset);
    vec![
        (DATE_TAG, format!("{y:04}-{m:02}-{d:02}")),
        (DATE_TAG, format!("{y}年{m}月{d}日")),
    ]
}

/// 时间 / 日期 / 星期候选的标签判断（上屏不学习、不可从个人词库里删）。
pub fn is_datetime_tag(tag: &str) -> bool {
    tag == TIME_TAG || tag == DATE_TAG || tag == WEEKDAY_TAG
}

/// 在候选里插入时间 / 日期候选（用当前本地时间）。
pub fn insert_datetime_candidates(candidates: &mut Vec<Candidate>, input: &str, scheme: ShuangpinScheme) {
    insert_datetime_candidates_at(candidates, input, scheme, LocalCivilTime::now());
}

/// 同 [`insert_datetime_candidates`]，时间由调用方给（测试注入用）。
///
/// 只有整串输入正好等于某个触发词的编码，而且这个触发词本身在候选表前 [`SCAN_WORDS`] 个词里
/// （标签不是纠错/错音）时，才在它后面紧跟插入（最多 [`PER_WORD`] 个，总共最多 [`TOTAL`] 个）。
/// 首选永远是词，所以空格上屏不受影响。
pub fn insert_datetime_candidates_at(
    candidates: &mut Vec<Candidate>,
    input: &str,
    scheme: ShuangpinScheme,
    now: LocalCivilTime,
) {
    if input.is_empty() {
        return;
    }
    let lower = input.to_ascii_lowercase();
    let Some(trigger) = TRIGGERS.iter().find(|t| t.code(scheme).as_deref() == Some(lower.as_str())) else {
        return;
    };
    let items = trigger.render(&now);
    if items.is_empty() {
        return;
    }
    let mut words_seen = 0usize;
    let mut i = 0usize;
    while i < candidates.len() && words_seen < SCAN_WORDS {
        let candidate = &candidates[i];
        if is_datetime_tag(&candidate.tag) {
            i += 1;
            continue;
        }
        words_seen += 1;
        let is_fuzzy_or_misread = candidate.tag.starts_with("[纠错") || candidate.tag.starts_with("[错音");
        if candidate.consumed_len != input.len()
            || is_fuzzy_or_misread
            || candidate.text != trigger.word
        {
            i += 1;
            continue;
        }
        // 已经插过（同一张候选表重复调用）：跳过，不重复插
        if candidates.get(i + 1).is_some_and(|c| is_datetime_tag(&c.tag)) {
            break;
        }
        let preedit = candidate.preedit.clone();
        let mut at = i + 1;
        for (tag, text) in items.iter().take(PER_WORD.min(TOTAL)) {
            candidates.insert(
                at,
                Candidate {
                    text: text.clone(),
                    preedit: preedit.clone(),
                    consumed_len: input.len(),
                    l1_cost: 0.0,
                    final_score: 0.0,
                    ai_boosted: false,
                    tag: tag.to_string(),
                    pronunciation_hint: None,
                    segments: vec![text.clone()],
                    segment_spans: Vec::new(),
                    syllable_spans: Vec::new(),
                    l1_colloc_bonus: 0.0,
                    l1_inferred_colloc_bonus: 0.0,
                    l1_reading_penalty: 0.0,
                },
            );
            at += 1;
        }
        break;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ime_core::shuangpin::SCHEMES;

    fn word(text: &str, consumed_len: usize) -> Candidate {
        Candidate {
            text: text.to_string(),
            preedit: "shijian".to_string(),
            consumed_len,
            l1_cost: 0.0,
            final_score: 0.0,
            ai_boosted: false,
            tag: String::new(),
            pronunciation_hint: None,
            segments: vec![text.to_string()],
            segment_spans: Vec::new(),
            syllable_spans: Vec::new(),
            l1_colloc_bonus: 0.0,
            l1_inferred_colloc_bonus: 0.0,
            l1_reading_penalty: 0.0,
        }
    }

    /// 2026-12-28 星期一 09:05:03
    fn sample_now() -> LocalCivilTime {
        LocalCivilTime {
            year: 2026,
            month: 12,
            day: 28,
            hour: 9,
            minute: 5,
            second: 3,
            weekday: 1,
        }
    }

    #[test]
    fn civil_time_round_trips_and_shifts_across_month_and_year() {
        let now = sample_now();
        assert_eq!(now.iso_date(), "2026-12-28");
        assert_eq!(now.chinese_date(), "2026年12月28日");
        assert_eq!(now.clock(), "09:05");
        assert_eq!(now.clock_with_seconds(), "09:05:03");
        assert_eq!(now.weekday_chinese(), "星期一");
        assert_eq!(now.weekday_short(), "周一");
        assert_eq!(now.shifted_date(0), (2026, 12, 28));
        assert_eq!(now.shifted_date(3), (2026, 12, 31));
        assert_eq!(now.shifted_date(4), (2027, 1, 1));
        assert_eq!(now.shifted_date(-28), (2026, 11, 30));
        // 闰年 2 月
        let leap = LocalCivilTime { year: 2028, month: 2, day: 28, ..now };
        assert_eq!(leap.shifted_date(2), (2028, 3, 1));
        // Unix 秒 → 本地时间（1970-01-01 是周四）
        assert_eq!(LocalCivilTime::from_unix_utc(0).weekday, 4);
        let t = LocalCivilTime::from_unix_utc(1_767_000_000);
        assert_eq!(t.shifted_date(0), (2025, 12, 29));
        assert_eq!(t.weekday, 1, "2025-12-29 是周一");
    }

    #[test]
    fn triggers_match_full_pinyin_and_every_shuangpin_scheme() {
        for (i, trigger) in TRIGGERS.iter().enumerate() {
            assert_eq!(trigger.code(ShuangpinScheme::None).as_deref(), Some(trigger.syllables.concat().as_str()), "{}", trigger.word);
            for (j, scheme) in SCHEMES.iter().enumerate() {
                let sp = ShuangpinScheme::ALL[j];
                let code = trigger.code(sp).unwrap_or_else(|| panic!("{} 在 {} 里应有编码", trigger.word, scheme.id));
                assert_eq!(code.len(), trigger.syllables.len() * 2, "{} @ {}", trigger.word, scheme.id);
                assert!(code.chars().all(|c| c.is_ascii()), "{} @ {}", trigger.word, scheme.id);
            }
            assert!(!trigger.word.is_empty(), "trigger {i}");
        }
        // 小鹤：sh=u、i=i、j=j、ian=m
        assert_eq!(TRIGGERS[0].code(ShuangpinScheme::Xiaohe).as_deref(), Some("uijm"));
        // 两套方案的编码表不能有重复（否则同一次输入会命中两个触发词）
        for scheme in ShuangpinScheme::ALL {
            let mut seen = std::collections::HashSet::new();
            for trigger in TRIGGERS {
                assert!(seen.insert(trigger.code(scheme).unwrap()), "{} 下编码重复：{}", scheme.id(), trigger.word);
            }
        }
    }

    #[test]
    fn time_follows_the_word_and_never_takes_the_top() {
        let now = sample_now();
        let mut list = vec![word("时间", 7), word("实践", 7), word("事件", 7)];
        insert_datetime_candidates_at(&mut list, "shijian", ShuangpinScheme::None, now);
        let texts: Vec<&str> = list.iter().map(|c| c.text.as_str()).collect();
        assert_eq!(texts[0], "时间", "首选永远是词");
        assert_eq!(&texts[1..3], &["09:05", "09:05:03"]);
        assert!(list[1].tag == TIME_TAG && list[1].consumed_len == 7);
        assert_eq!(texts[3], "实践");

        // 双拼：打 uijm（小鹤）也插在「时间」后面
        let mut sp = vec![word("时间", 4), word("实践", 4)];
        insert_datetime_candidates_at(&mut sp, "uijm", ShuangpinScheme::Xiaohe, now);
        assert_eq!(sp[1].text, "09:05", "{:?}", sp.iter().map(|c| &c.text).collect::<Vec<_>>());
        // 双拼方案下发全拼编码不算命中
        let mut wrong = vec![word("时间", 7)];
        insert_datetime_candidates_at(&mut wrong, "shijian", ShuangpinScheme::Xiaohe, now);
        assert!(wrong.iter().all(|c| !is_datetime_tag(&c.tag)));

        // 半截输入、不是整串覆盖的候选、别的词都不插
        let mut prefix = vec![word("时间", 7), word("实践", 4)];
        insert_datetime_candidates_at(&mut prefix, "shijian", ShuangpinScheme::None, now);
        assert_eq!(prefix.len(), 4, "只插在覆盖整串的「时间」后面");
        let after_practice = prefix.iter().position(|c| c.text == "实践").unwrap();
        if let Some(next) = prefix.get(after_practice + 1) {
            assert!(!is_datetime_tag(&next.tag), "没覆盖整串的「实践」后面不插");
        }
        let mut half = vec![word("时间", 4)];
        insert_datetime_candidates_at(&mut half, "shijia", ShuangpinScheme::None, now);
        assert!(half.iter().all(|c| !is_datetime_tag(&c.tag)));
        let mut other = vec![word("事件", 7), word("实践", 7)];
        insert_datetime_candidates_at(&mut other, "shijian", ShuangpinScheme::None, now);
        assert!(other.iter().all(|c| !is_datetime_tag(&c.tag)));
    }

    #[test]
    fn date_weekday_and_relative_days() {
        let now = sample_now();
        let inserted = |input: &str| -> Vec<(String, String)> {
            let mut list = vec![word("?", input.len())];
            let w = TRIGGERS.iter().find(|t| t.code(ShuangpinScheme::None).as_deref() == Some(input)).unwrap();
            list[0].text = w.word.to_string();
            insert_datetime_candidates_at(&mut list, input, ShuangpinScheme::None, now);
            list.into_iter().skip(1).map(|c| (c.tag, c.text)).collect()
        };
        assert_eq!(inserted("riqi"), vec![(DATE_TAG.to_string(), "2026-12-28".to_string()), (DATE_TAG.to_string(), "2026年12月28日".to_string())]);
        assert_eq!(inserted("jintian"), vec![(DATE_TAG.to_string(), "2026-12-28".to_string()), (DATE_TAG.to_string(), "2026年12月28日".to_string())]);
        assert_eq!(inserted("zuotian")[0].1, "2026-12-27");
        assert_eq!(inserted("mingtian")[0].1, "2026-12-29");
        assert_eq!(inserted("qiantian")[0].1, "2026-12-26");
        assert_eq!(inserted("houtian")[0].1, "2026-12-30");
        assert_eq!(inserted("xingqi"), vec![(WEEKDAY_TAG.to_string(), "星期一".to_string()), (WEEKDAY_TAG.to_string(), "周一".to_string())]);
        assert_eq!(inserted("xianzai"), vec![(TIME_TAG.to_string(), "09:05".to_string()), (TIME_TAG.to_string(), "09:05:03".to_string())]);
        assert_eq!(inserted("jidian")[0].1, "09:05");
        // 跨年的「明天」
        let new_year = LocalCivilTime { year: 2026, month: 12, day: 31, hour: 23, minute: 59, second: 0, weekday: 4 };
        let mut list = vec![word("明天", 8)];
        insert_datetime_candidates_at(&mut list, "mingtian", ShuangpinScheme::None, new_year);
        assert_eq!(list[1].text, "2027-01-01");
        assert_eq!(list[2].text, "2027年1月1日");
    }

    #[test]
    fn inserted_candidates_are_skipped_when_scanning_again() {
        let now = sample_now();
        let mut list = vec![word("时间", 7)];
        insert_datetime_candidates_at(&mut list, "shijian", ShuangpinScheme::None, now);
        let after_first: Vec<String> = list.iter().map(|c| c.text.clone()).collect();
        insert_datetime_candidates_at(&mut list, "shijian", ShuangpinScheme::None, now);
        let after_second: Vec<String> = list.iter().map(|c| c.text.clone()).collect();
        assert_eq!(after_first, after_second, "重复调用不重复插");
    }
}