import Foundation

/// 删除撤销日志：记录「刚才删掉 / 清掉了什么」，供删除键右滑逐步还原、下滑整批撤销。
///
/// 只记能还原的动作：
/// - `.text`：从宿主输入框里删掉的一个字符。`deleteBackward()` 不告诉调用方删了什么，
///   只能在删之前从本地上文（或代理）里取最后一个字符记下来；
/// - `.key`：从拼音串里删掉的一个按键，还原时重新键入即可回到原来的组合；
/// - `.composition`：被一键清空的拼音组合快照（引擎 `compositionSnapshot()`），撤销时交回引擎恢复。
///
/// 从按下列删键到抬手算一个批次：右滑按字符逐个还原（`undoCharacters`），
/// 下滑撤销整批（`undoLastBurst`）。纯值类型，不依赖 UIKit，方便直接单测。
struct DeletionJournal {
    enum Entry: Equatable {
        /// 从宿主输入框删掉的一个字符
        case text(Character)
        /// 从拼音串里删掉的一个按键
        case key(Character)
        /// 被清空的拼音组合快照
        case composition(String)
    }

    /// 一次还原要做的事：三类目标各自独立，正常情况下只会有一类非空
    struct Restore: Equatable {
        /// 写回宿主输入框的文字（正序）
        var text: String
        /// 重新键入引擎的按键（正序）
        var keys: String
        /// 交回引擎恢复的拼音组合快照
        var composition: String?

        init(text: String = "", keys: String = "", composition: String? = nil) {
            self.text = text
            self.keys = keys
            self.composition = composition
        }

        var isEmpty: Bool { text.isEmpty && keys.isEmpty && composition == nil }
    }

    /// 最多记这么多条，超了从最旧的丢：长时间按住删除不会把内存吃满，也撤销不到很久以前去
    static let maxEntries = 400

    private struct Item: Equatable {
        let entry: Entry
        let burst: Int
    }

    private var items: [Item] = []
    /// 当前批次编号，`sealBurst()` 递增；同一编号的记录属于同一次删除手势
    private var burst = 0

    var isEmpty: Bool { items.isEmpty }
    var count: Int { items.count }

    mutating func record(_ entry: Entry) {
        items.append(Item(entry: entry, burst: burst))
        if items.count > Self.maxEntries {
            items.removeFirst(items.count - Self.maxEntries)
        }
    }

    /// 手势结束（抬手）：下一次记录归入新批次，下滑撤销只回退新批次
    mutating func sealBurst() {
        burst += 1
    }

    /// 还原最后 `count` 个字符：最后删的最先回来（记录顺序 = 删除顺序，所以按弹出顺序拼接即可）。
    /// 碰到 `.composition` 就停住——整批清空的快照没法拆开还原，留给下滑撤销。
    mutating func undoCharacters(_ count: Int) -> Restore {
        guard count > 0 else { return Restore() }
        var text = ""
        var keys = ""
        var popped = 0
        while popped < count, let item = items.last {
            if case .composition = item.entry { break }
            items.removeLast()
            switch item.entry {
            case .text(let ch): text.append(ch)
            case .key(let ch): keys.append(ch)
            case .composition: break
            }
            popped += 1
        }
        return Restore(text: text, keys: keys)
    }

    /// 撤销最后一个批次（下滑）：本次手势里删掉 / 清空的全部还原
    mutating func undoLastBurst() -> Restore {
        guard let lastBurst = items.last?.burst else { return Restore() }
        var text = ""
        var keys = ""
        var composition: String?
        while let item = items.last, item.burst == lastBurst {
            items.removeLast()
            switch item.entry {
            case .text(let ch): text.append(ch)
            case .key(let ch): keys.append(ch)
            case .composition(let snapshot): composition = snapshot
            }
        }
        return Restore(text: text, keys: keys, composition: composition)
    }

    mutating func removeAll() {
        items.removeAll()
        burst = 0
    }
}
