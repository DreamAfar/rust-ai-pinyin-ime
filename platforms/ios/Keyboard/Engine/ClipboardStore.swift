import Foundation
import UIKit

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

    /// 系统剪贴板的读取入口。抽出来是为了能测「同一个 changeCount 不重复读」这条规则。
    struct Pasteboard {
        var changeCount: () -> Int
        var readText: () -> String?

        static let system = Pasteboard(
            changeCount: { UIPasteboard.general.changeCount },
            readText: { UIPasteboard.general.string })
    }

    /// 读一次剪贴板的结果
    enum IngestResult: Equatable {
        /// 剪贴板自上次读取之后没变过 —— 压根没读（省掉一次「允许粘贴」弹窗）
        case unchanged
        /// 读到了新内容（可能因为和第一条重复而没进历史）
        case read
        /// 读了，但是空的（或者用户点了「不允许粘贴」）
        case empty
    }

    private let url: URL?
    private let pasteboard: Pasteboard
    private let defaults: UserDefaults
    private(set) var entries: [ClipboardEntry] = []

    /// 上一次读剪贴板时的 `changeCount` 存在这里。
    /// 它同时解决两件事：清空 / 删掉之后那条不会又被读回来；每次开面板不再弹一次「允许粘贴」
    private static let changeCountKey = "clipboard.ingestedChangeCount"

    init(
        url: URL? = EngineFactory.clipboardURL,
        pasteboard: Pasteboard = .system,
        defaults: UserDefaults = .standard
    ) {
        self.url = url
        self.pasteboard = pasteboard
        self.defaults = defaults
        entries = Self.load(from: url)
    }

    /// 把系统剪贴板并进历史。
    ///
    /// 只在 `changeCount` 变过时才真的去读：剪贴板没变的情况下，重复读既没意义
    /// （内容早就在历史里了），又会再弹一次「允许粘贴」。用户「清空」或删掉某一条之后，
    /// 剪贴板里的内容其实还在 —— 以前每次开面板都重新读，于是最后那一条又回来了。
    @discardableResult
    func ingestPasteboard() -> IngestResult {
        let count = pasteboard.changeCount()
        // 用 `object(forKey:)` 而不是 `integer(forKey:)`：从没读过时是 nil，而
        // `integer` 会把「没存过」和「存过 0」混成同一个值，剪贴板 changeCount 恰好为 0 时就不读了
        let stored = defaults.object(forKey: Self.changeCountKey) as? Int
        guard stored != count else { return .unchanged }
        defaults.set(count, forKey: Self.changeCountKey)
        guard let text = pasteboard.readText(), !text.isEmpty else { return .empty }
        add(text)
        return .read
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
