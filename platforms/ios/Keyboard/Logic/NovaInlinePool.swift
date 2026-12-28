import Foundation

/// 内联备选里「来自候选表」的一项：`index` 是 pager 下标，交给 `InputController.selectCandidate(at:)`。
struct NovaInlineCandidateChoice: Equatable {
    let text: String
    let index: Int
}

/// 星语整句模式的「候选表备选池」。
///
/// 整段输入同时就是一个英文词时（小鹤 `ios` → `iOS`、`api` → `API`、`rust` → `Rust`），
/// 星语词块只画首选这一个词，而首选那个英文块的自带备选是空的
/// （引擎实测：`ios` 的 `candidate_blocks[0][0].alternatives == []`），
/// 中文读法（`戳死`/`戳伤`/`啜菽`）只存在于候选表第 1–3 位 —— 屏幕上就只剩一个英文词。
/// 这类输入改用候选表当内联 / 竖条备选池：首选仍是候选 0（中文词频高时中文就是首选、
/// 英文自然落进备选），点选走 `selectCandidate`，整段输入一起替换。
enum NovaInlinePool {
    /// 当前页是否存在「文本就是整段输入、且全 ASCII」的候选（不管它排第几）。
    /// 判定要求原始输入本身也是纯 ASCII，避免中文编码被误判。
    static func hasWholeInputAsciiCandidate(rawInput: String?, candidates: [IMECandidate]) -> Bool {
        guard let raw = rawInput, !raw.isEmpty,
              raw.unicodeScalars.allSatisfy({ $0.isASCII }) else { return false }
        let lower = raw.lowercased()
        return candidates.contains { candidate in
            let text = candidate.text
            return !text.isEmpty
                && text.unicodeScalars.allSatisfy({ $0.isASCII })
                && text.lowercased() == lower
        }
    }

    /// 候选表备选池：跳过首选（下标 0）、与首选同文的、重复的；顺序保持引擎候选顺序。
    static func candidates(_ candidates: [IMECandidate]) -> [NovaInlineCandidateChoice] {
        guard let top = candidates.first?.text else { return [] }
        var seen: Set<String> = [top]
        var result: [NovaInlineCandidateChoice] = []
        for index in candidates.indices.dropFirst() {
            let text = candidates[index].text
            guard !text.isEmpty, seen.insert(text).inserted else { continue }
            result.append(NovaInlineCandidateChoice(text: text, index: index))
        }
        return result
    }
}