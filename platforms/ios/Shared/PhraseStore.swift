import Foundation

/// 一条常用语。
///
/// `alias` 是**隐私别名**：设置之后键盘里只显示别名，正文一个字节都不上屏，
/// 也不进无障碍标签（VoiceOver 会把正文读出来，那就白设了）。
struct Phrase: Codable, Identifiable, Equatable {
    var id: UUID
    var text: String
    /// 别名；为空或只有空白时按没设处理
    var alias: String?

    init(id: UUID = UUID(), text: String, alias: String? = nil) {
        self.id = id
        self.text = text
        self.alias = alias
    }

    /// 去掉首尾空白后的别名（空串视为没设）
    var trimmedAlias: String? {
        guard let alias else { return nil }
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var hasAlias: Bool { trimmedAlias != nil }

    /// 键盘里显示什么：有别名只显示别名，没有才显示正文。
    ///
    /// 除它之外，键盘里任何地方（包括无障碍标签、插入预览）都不许读 `text` ——
    /// 别名存在的意义就是「别人看到屏幕也读不出正文」。
    var displayTitle: String { trimmedAlias ?? text }

    /// 去掉首尾空白后的正文（存盘前清洗，避免存进一堆空格）
    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isValid: Bool { !trimmedText.isEmpty }
}

/// 常用语的读写。
///
/// 存 App Group 的 `phrases.json`：**App 写、键盘读**。键盘在未开启「允许完全访问」时
/// 对 App Group 只读（见 `AppGroup`），所以编辑只能放在 App 里，键盘端不提供任何写入口。
enum PhraseStore {
    /// 最多存这么多条：键盘面板一屏放不下更多，也没有人真的会翻两百条常用语
    static let maxCount = 200

    static var url: URL? { AppGroup.sharedDirectory?.appendingPathComponent("phrases.json") }

    /// 键盘与 App 用同一份解析逻辑：坏文件当空表处理，不让一条坏 JSON 把整个功能弄崩
    static func load(from url: URL? = PhraseStore.url) -> [Phrase] {
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        guard let phrases = try? JSONDecoder().decode([Phrase].self, from: data) else { return [] }
        // 正文为空的记录（手工改坏了文件）直接滤掉，键盘里点了也没东西可上屏
        return phrases.filter(\.isValid)
    }

    static func save(_ phrases: [Phrase], to url: URL? = PhraseStore.url) throws {
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        let cleaned = phrases
            .filter(\.isValid)
            .prefix(maxCount)
            .map { Phrase(id: $0.id, text: $0.trimmedText, alias: $0.trimmedAlias) }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Array(cleaned)).write(to: url, options: .atomic)
    }
}
