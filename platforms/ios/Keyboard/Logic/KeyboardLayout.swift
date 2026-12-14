import CoreGraphics

/// 键盘的三个页面
enum KeyboardPage: Equatable {
    case letters
    case numbers
    case symbols
}

/// 一个键按下或上划后做什么
enum KeyAction: Equatable {
    /// 字母（小写；大小写由上档键决定）
    case letter(Character)
    /// 数字或标点，按 ASCII 定义，中文模式下经 PunctuationMap 换成中文标点
    case symbol(String)
    /// 原样上屏的字符（中英文模式都不做全角转换，如 x 上划输入半角 `.`）
    case literal(String)
    case shift
    case backspace
    case space
    case returnKey
    /// 软换行：只写一个 `\n`，不走「回车」那套语义。
    /// 和 `returnKey` 分开是因为有些宿主把回车当「发送」，软换行才是真能换行的那条
    case newline
    /// 上屏第一个候选
    case commitFirstCandidate
    /// 清空正在打的拼音编码（等于 Esc），不动输入框里已有的字
    case clearComposition
    /// 全选输入框里的文字。iOS 没有公开的设置选区接口，按宿主能力分档降级
    case selectAll
    /// 复制 / 剪切**输入框里已选中的内容**（键盘扩展只能读选中，不能自己选中）
    case copy
    case cut
    case paste
    /// 切换输入法（地球键）
    case globe
    case toggleLanguage
    case page(KeyboardPage)
    /// 打开语音输入
    case voiceInput
    /// 打开常用语面板
    case phrases
    /// 打开剪贴板面板
    case clipboard
    /// 打开快捷设置面板
    case quickSettings
}

extension KeyAction {
    /// 功能键的短名：键帽小字、放大气泡、读屏都用它。
    /// 字符类动作（字母 / 数字 / 原样字符）返回 nil —— 它们的名字就是那个字符本身。
    var shortLabel: String? {
        switch self {
        case .letter, .symbol, .literal: return nil
        case .shift: return "上档"
        case .backspace: return "退格"
        case .space: return "空格"
        case .returnKey: return "回车"
        case .newline: return "换行"
        case .commitFirstCandidate: return "首选"
        case .clearComposition: return "清空"
        case .selectAll: return "全选"
        case .copy: return "复制"
        case .cut: return "剪切"
        case .paste: return "粘贴"
        case .globe: return "切换输入法"
        case .toggleLanguage: return "中英"
        case .page(let page):
            switch page {
            case .letters: return "ABC"
            case .numbers: return "123"
            case .symbols: return "符号"
            }
        case .voiceInput: return "语音"
        case .phrases: return "常用语"
        case .clipboard: return "剪贴板"
        case .quickSettings: return "设置"
        }
    }
}

/// 键宽：unit 是「一个字母键宽」的倍数；flexible 平分这一行剩下的宽度
enum KeyWidth: Equatable {
    case unit(CGFloat)
    case flexible
}

struct KeySpec: Equatable {
    let action: KeyAction
    let swipeUpAction: KeyAction?
    let swipeDownAction: KeyAction?
    let width: KeyWidth

    init(
        _ action: KeyAction,
        swipeUp: KeyAction? = nil,
        swipeDown: KeyAction? = nil,
        _ width: KeyWidth = .unit(1)
    ) {
        self.action = action
        self.swipeUpAction = swipeUp
        self.swipeDownAction = swipeDown
        self.width = width
    }

    /// 有没有划动手势（上划或下划）。有的话键帽上会显示小字提示
    var hasSwipeAction: Bool { swipeUpAction != nil || swipeDownAction != nil }

    /// 能不能挂「全局划动动作」（设置里选了退格 / 换行 / 剪贴板 这类）。
    ///
    /// 两个键要排除：
    /// - **退格键**自己有整套竖向手势（上滑清空、下滑撤销、横向滑动删除），
    ///   再绑一套全局动作会直接打架；
    /// - **地球键**的滑动手势归系统管，我们抢过来切不了输入法。
    var acceptsGlobalSwipe: Bool {
        switch action {
        case .backspace, .globe: return false
        default: return true
        }
    }

    /// 字母键和字符键按下时显示放大气泡
    var showsPreview: Bool {
        switch action {
        case .letter, .symbol, .literal: return true
        default: return false
        }
    }

    /// 功能键用深一点的底色
    var isFunctionKey: Bool {
        switch action {
        case .letter, .symbol, .literal, .space, .toggleLanguage: return false
        default: return true
        }
    }
}

/// 设置里的划动动作 → 键位表里的动作。
///
/// 放在键盘 target 里而不是 `IMESettings` 里：`KeyAction` 只有键盘用得到，
/// App 那边只看 `SwipeAction.title`，不该被拖进来。
extension IMESettings.SwipeAction {
    /// 全局动作对应的按键动作；`nil` 表示这个选项不产生动作（`none` 与按键盘位）
    var keyAction: KeyAction? {
        switch self {
        case .none, .numbersAndSymbols: return nil
        case .commitFirstCandidate: return .commitFirstCandidate
        case .backspace: return .backspace
        case .newline: return .newline
        case .returnKey: return .returnKey
        case .symbolPage: return .page(.symbols)
        case .numberPage: return .page(.numbers)
        case .toggleLanguage: return .toggleLanguage
        case .voiceInput: return .voiceInput
        case .phrases: return .phrases
        case .clipboard: return .clipboard
        case .clearComposition: return .clearComposition
        case .selectAll: return .selectAll
        case .copy: return .copy
        case .paste: return .paste
        case .cut: return .cut
        case .quickSettings: return .quickSettings
        }
    }
}

/// 分离键盘的一行：左半区靠左拇指、右半区靠右拇指，中间留空避开折痕
struct SplitRowSpec: Equatable {
    let left: [KeySpec]
    let right: [KeySpec]
}

/// 各页面的键位。只有数据，没有界面，方便测试
enum KeyboardLayout {
    /// 上划 / 下划分别绑哪套动作。默认值和 `IMESettings` 一致：上划「数字与符号」、下划「无」。
    ///
    /// 下面各页的键位表里只写**一套**映射（`swipeUp:` 那些字面量就是「数字与符号」的定义），
    /// 由 `applying(_:to:)` 按这里的配置决定把它绑到上划、下划、还是两边都不绑。
    /// 这样「换方向」不会变成第二套需要用户去记的映射。
    struct Swipes: Equatable {
        var up: IMESettings.SwipeAction = .numbersAndSymbols
        var down: IMESettings.SwipeAction = .none

        static let `default` = Swipes()
    }

    static func rows(
        for page: KeyboardPage,
        chineseMode: Bool,
        showsGlobe: Bool,
        swipes: Swipes = .default
    ) -> [[KeySpec]] {
        let built: [[KeySpec]]
        switch page {
        case .letters: built = letterRows(showsGlobe: showsGlobe)
        case .numbers: built = numberRows(chineseMode: chineseMode, showsGlobe: showsGlobe)
        case .symbols: built = symbolRows(chineseMode: chineseMode, showsGlobe: showsGlobe)
        }
        return built.map { applying(swipes, to: $0) }
    }

    /// 折叠屏展开态（如 iPhone Duo）的两侧分离式键位：按 T|Y、G|H、V|B 拆开，底排左右各配一个空格键
    static func splitRows(
        for page: KeyboardPage,
        chineseMode: Bool,
        showsGlobe: Bool,
        swipes: Swipes = .default
    ) -> [SplitRowSpec] {
        let built: [SplitRowSpec]
        switch page {
        case .letters: built = splitLetterRows(showsGlobe: showsGlobe)
        case .numbers: built = splitNumberRows(chineseMode: chineseMode, showsGlobe: showsGlobe)
        case .symbols: built = splitSymbolRows(chineseMode: chineseMode, showsGlobe: showsGlobe)
        }
        return built.map {
            SplitRowSpec(left: applying(swipes, to: $0.left), right: applying(swipes, to: $0.right))
        }
    }

    /// 把表里写死的「数字与符号」映射按配置绑到上划 / 下划。
    ///
    /// 两种动作分开处理：
    /// - `numbersAndSymbols` 是「跟着键走」的，取表里那一份字面量（没有映射的键就什么都不绑）；
    /// - 其余动作是**全局**的：选了「退格」，这一页每个能划的键上划都是退格。
    static func applying(_ swipes: Swipes, to row: [KeySpec]) -> [KeySpec] {
        row.map { spec in
            guard spec.acceptsGlobalSwipe else { return spec }
            return KeySpec(
                spec.action,
                swipeUp: binding(swipes.up, for: spec),
                swipeDown: binding(swipes.down, for: spec),
                spec.width)
        }
    }

    /// 一个方向上要绑什么动作；`nil` 表示这个键这个方向没有动作
    private static func binding(_ swipe: IMESettings.SwipeAction, for spec: KeySpec) -> KeyAction? {
        switch swipe {
        case .none: return nil
        // 表里那一份字面量就是「数字与符号」的定义，只有它有按键盘位
        case .numbersAndSymbols: return spec.swipeUpAction
        default: return swipe.keyAction
        }
    }

    private static func symbols(_ list: [String], width: KeyWidth = .unit(1)) -> [KeySpec] {
        list.map { KeySpec(.symbol($0), width) }
    }

    private static func letterRows(showsGlobe: Bool) -> [[KeySpec]] {
        let row1: [KeySpec] = [
            KeySpec(.letter("q"), swipeUp: .symbol("1")),
            KeySpec(.letter("w"), swipeUp: .symbol("2")),
            KeySpec(.letter("e"), swipeUp: .symbol("3")),
            KeySpec(.letter("r"), swipeUp: .symbol("4")),
            KeySpec(.letter("t"), swipeUp: .symbol("5")),
            KeySpec(.letter("y"), swipeUp: .symbol("6")),
            KeySpec(.letter("u"), swipeUp: .symbol("7")),
            KeySpec(.letter("i"), swipeUp: .symbol("8")),
            KeySpec(.letter("o"), swipeUp: .symbol("9")),
            KeySpec(.letter("p"), swipeUp: .symbol("0")),
        ]
        let row2: [KeySpec] = [
            KeySpec(.letter("a"), swipeUp: .symbol("`")),
            KeySpec(.letter("s"), swipeUp: .symbol("/")),
            KeySpec(.letter("d"), swipeUp: .symbol(":")),
            KeySpec(.letter("f"), swipeUp: .symbol(";")),
            KeySpec(.letter("g"), swipeUp: .symbol("(")),
            KeySpec(.letter("h"), swipeUp: .symbol(")")),
            KeySpec(.letter("j"), swipeUp: .symbol("~")),
            KeySpec(.letter("k"), swipeUp: .symbol("“")),
            KeySpec(.letter("l"), swipeUp: .symbol("”")),
        ]
        let row3Letters: [KeySpec] = [
            KeySpec(.letter("z"), swipeUp: .symbol("@")),
            KeySpec(.letter("x"), swipeUp: .literal(".")),
            KeySpec(.letter("c"), swipeUp: .symbol("#")),
            KeySpec(.letter("v"), swipeUp: .symbol("\\")),
            KeySpec(.letter("b"), swipeUp: .symbol("?")),
            KeySpec(.letter("n"), swipeUp: .symbol("!")),
            KeySpec(.letter("m"), swipeUp: .symbol("...")),
        ]
        let row3 = [KeySpec(.shift, .flexible)] + row3Letters + [KeySpec(.backspace, .flexible)]

        var bottom: [KeySpec]
        if showsGlobe {
            bottom = [
                KeySpec(.page(.numbers), .unit(1.35)),
                KeySpec(.globe, .unit(1.15)),
            ]
        } else {
            bottom = [
                KeySpec(.page(.numbers), .unit(1.85)),
            ]
        }
        bottom += [
            KeySpec(.symbol(","), swipeUp: .symbol("."), .unit(1)),
            KeySpec(.space, .flexible),
            KeySpec(.toggleLanguage, .unit(1)),
            KeySpec(.returnKey, .unit(1.85)),
        ]
        return [row1, row2, row3, bottom]
    }

    private static func splitLetterRows(showsGlobe: Bool) -> [SplitRowSpec] {
        let row1Left: [KeySpec] = [
            KeySpec(.letter("q"), swipeUp: .symbol("1")),
            KeySpec(.letter("w"), swipeUp: .symbol("2")),
            KeySpec(.letter("e"), swipeUp: .symbol("3")),
            KeySpec(.letter("r"), swipeUp: .symbol("4")),
            KeySpec(.letter("t"), swipeUp: .symbol("5")),
        ]
        let row1Right: [KeySpec] = [
            KeySpec(.letter("y"), swipeUp: .symbol("6")),
            KeySpec(.letter("u"), swipeUp: .symbol("7")),
            KeySpec(.letter("i"), swipeUp: .symbol("8")),
            KeySpec(.letter("o"), swipeUp: .symbol("9")),
            KeySpec(.letter("p"), swipeUp: .symbol("0")),
        ]

        // 第二行左侧 5 键略缩至 0.95u 居中，保留标准 QWERTY 相对首行的错位感；右侧 4 键 1.0u 自然居中
        let row2Left: [KeySpec] = [
            KeySpec(.letter("a"), swipeUp: .symbol("`"), .unit(0.95)),
            KeySpec(.letter("s"), swipeUp: .symbol("/"), .unit(0.95)),
            KeySpec(.letter("d"), swipeUp: .symbol(":"), .unit(0.95)),
            KeySpec(.letter("f"), swipeUp: .symbol(";"), .unit(0.95)),
            KeySpec(.letter("g"), swipeUp: .symbol("("), .unit(0.95)),
        ]
        let row2Right: [KeySpec] = [
            KeySpec(.letter("h"), swipeUp: .symbol(")")),
            KeySpec(.letter("j"), swipeUp: .symbol("~")),
            KeySpec(.letter("k"), swipeUp: .symbol("“")),
            KeySpec(.letter("l"), swipeUp: .symbol("”")),
        ]

        let row3Left: [KeySpec] = [
            KeySpec(.shift, .flexible),
            KeySpec(.letter("z"), swipeUp: .symbol("@")),
            KeySpec(.letter("x"), swipeUp: .literal(".")),
            KeySpec(.letter("c"), swipeUp: .symbol("#")),
            KeySpec(.letter("v"), swipeUp: .symbol("\\")),
        ]
        let row3Right: [KeySpec] = [
            KeySpec(.letter("b"), swipeUp: .symbol("?")),
            KeySpec(.letter("n"), swipeUp: .symbol("!")),
            KeySpec(.letter("m"), swipeUp: .symbol("...")),
            KeySpec(.backspace, .flexible),
        ]

        let bottomLeft: [KeySpec]
        if showsGlobe {
            bottomLeft = [
                KeySpec(.page(.numbers), .unit(1.12)),
                KeySpec(.globe, .unit(0.98)),
                KeySpec(.symbol(","), swipeUp: .symbol("."), .unit(0.95)),
                KeySpec(.space, .flexible),
            ]
        } else {
            bottomLeft = [
                KeySpec(.page(.numbers), .unit(1.35)),
                KeySpec(.symbol(","), swipeUp: .symbol("."), .unit(1)),
                KeySpec(.space, .flexible),
            ]
        }
        let bottomRight: [KeySpec] = [
            KeySpec(.space, .flexible),
            KeySpec(.toggleLanguage, .unit(1.08)),
            KeySpec(.returnKey, .unit(1.62)),
        ]

        return [
            SplitRowSpec(left: row1Left, right: row1Right),
            SplitRowSpec(left: row2Left, right: row2Right),
            SplitRowSpec(left: row3Left, right: row3Right),
            SplitRowSpec(left: bottomLeft, right: bottomRight),
        ]
    }

    private static func pageBottomRow(showsGlobe: Bool) -> [KeySpec] {
        var row = [KeySpec(.page(.letters), .unit(1.6))]
        if showsGlobe { row.append(KeySpec(.globe, .unit(1.25))) }
        row += [KeySpec(.space, .flexible), KeySpec(.returnKey, .unit(2))]
        return row
    }

    private static func splitPageBottomRow(showsGlobe: Bool) -> SplitRowSpec {
        var left: [KeySpec] = [KeySpec(.page(.letters), .unit(showsGlobe ? 1.3 : 1.5))]
        if showsGlobe { left.append(KeySpec(.globe, .unit(1.05))) }
        left.append(KeySpec(.space, .flexible))
        let right: [KeySpec] = [
            KeySpec(.space, .flexible),
            KeySpec(.returnKey, .unit(1.85)),
        ]
        return SplitRowSpec(left: left, right: right)
    }

    private static func numberRows(chineseMode: Bool, showsGlobe: Bool) -> [[KeySpec]] {
        // 中文模式第三行换成 。，、？！，英文模式是 . , ? ! '
        let third = chineseMode ? [".", ",", "\\", "?", "!"] : [".", ",", "?", "!", "'"]
        return [
            symbols(["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]),
            symbols(["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""]),
            [KeySpec(.page(.symbols), .flexible)] + symbols(third, width: .unit(1.4)) + [KeySpec(.backspace, .flexible)],
            pageBottomRow(showsGlobe: showsGlobe),
        ]
    }

    private static func splitNumberRows(chineseMode: Bool, showsGlobe: Bool) -> [SplitRowSpec] {
        let third = chineseMode ? [".", ",", "\\", "?", "!"] : [".", ",", "?", "!", "'"]
        return [
            SplitRowSpec(left: symbols(["1", "2", "3", "4", "5"]), right: symbols(["6", "7", "8", "9", "0"])),
            SplitRowSpec(left: symbols(["-", "/", ":", ";", "("]), right: symbols([")", "$", "&", "@", "\""])),
            SplitRowSpec(
                left: [KeySpec(.page(.symbols), .flexible)] + symbols(Array(third.prefix(3)), width: .unit(1.12)),
                right: symbols(Array(third.suffix(2)), width: .unit(1.22)) + [KeySpec(.backspace, .flexible)]
            ),
            splitPageBottomRow(showsGlobe: showsGlobe),
        ]
    }

    private static func symbolRows(chineseMode: Bool, showsGlobe: Bool) -> [[KeySpec]] {
        [
            symbols(["[", "]", "{", "}", "#", "%", "^", "*", "+", "="]),
            symbols(["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"]),
            [KeySpec(.page(.numbers), .flexible)] + symbols([".", ",", "?", "!", "'"], width: .unit(1.4))
                + [KeySpec(.backspace, .flexible)],
            pageBottomRow(showsGlobe: showsGlobe),
        ]
    }

    private static func splitSymbolRows(chineseMode: Bool, showsGlobe: Bool) -> [SplitRowSpec] {
        [
            SplitRowSpec(left: symbols(["[", "]", "{", "}", "#"]), right: symbols(["%", "^", "*", "+", "="])),
            SplitRowSpec(left: symbols(["_", "\\", "|", "~", "<"]), right: symbols([">", "€", "£", "¥", "•"])),
            SplitRowSpec(
                left: [KeySpec(.page(.numbers), .flexible)] + symbols([".", ",", "?"], width: .unit(1.12)),
                right: symbols(["!", "'"], width: .unit(1.22)) + [KeySpec(.backspace, .flexible)]
            ),
            splitPageBottomRow(showsGlobe: showsGlobe),
        ]
    }
}
