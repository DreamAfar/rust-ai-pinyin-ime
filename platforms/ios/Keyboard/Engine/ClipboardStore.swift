import Foundation

/// 一条剪贴板记录
struct ClipboardEntry: Codable, Equatable, Identifiable {
    let id: UUID
    var text: String
    var date: Date

    init(id: UUID = UUID(), text: String, date: Date = Date()) {
        self.id = id
        self.text = text
        self.date = date
    }
}

/// 剪贴板历史。
///
/// 存在**键盘自己的容器**里（`EngineFactory.clipboardURL`），不是 App Group：
/// 写 App Group 需要「允许完全访问」，而剪贴板恰恰是没开完全访问时也该能用的功能。
/// 代价是 App 看不到这份历史，也就没法在 App 里管理 —— 需求本来也只要求键盘里能看能删。
///
/// 系统剪贴板只能由用户动作触发读取（打开面板时读一次），iOS 会弹「允许粘贴」，
/// 这是系统强制的，绕不过去。读到的内容跟历史第一条相同就不重复记。
final class ClipboardStore {
    /// 最多留这么多条：再多键盘面板也翻不动，还会把 JSON 撑大
    static let maxEntries = 60
    /// 单条最长：一条几万字的文本既没法在键盘里看，也会让写盘变慢，直接截断
    static let maxTextLength = 4000

    private let url: URL?
    private(set) var entries: [ClipboardEntry] = []

    init(url: URL? = EngineFactory.clipboardURL) {
        self.url = url
        entries = Self.load(from: url)
    }

    private static func load(from url: URL?) -> [ClipboardEntry] {
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        guard let entries = try? JSONDecoder().decode([ClipboardEntry].self, from: data) else { return [] }
        return entries.filter { !$0.text.isEmpty }
    }

    private func persist() {
        guard let url else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: url, options: .atomic)
        } catch {
            // 写盘失败不影响这一次使用：内存里的列表仍然可用，下次再写
        }
    }

    /// 把一段文字记进历史。返回是否有变化（没有变化时调用方可以跳过重画）。
    ///
    /// 相同内容只留一条：已经在历史里就提到最前面并更新时间，不再多存一份。
    @discardableResult
    func add(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let capped = trimmed.count > Self.maxTextLength
            ? String(trimmed.prefix(Self.maxTextLength))
            : trimmed
        if entries.first?.text == capped { return false }
        entries.removeAll { $0.text == capped }
        entries.insert(ClipboardEntry(text: capped), at: 0)
        if entries.count > Self.maxEntries {
            entries.removeLast(entries.count - Self.maxEntries)
        }
        persist()
        return true
    }

    @discardableResult
    func remove(id: UUID) -> Bool {
        let before = entries.count
        entries.removeAll { $0.id == id }
        guard entries.count != before else { return false }
        persist()
        return true
    }

    @discardableResult
    func removeAll() -> Bool {
        guard !entries.isEmpty else { return false }
        entries.removeAll()
        persist()
        return true
    }

    var isEmpty: Bool { entries.isEmpty }
}
