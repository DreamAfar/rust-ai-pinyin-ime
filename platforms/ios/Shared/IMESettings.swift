import Foundation

/// 用户设置。App 负责写入 App Group 里的 settings.json，键盘每次出现时读取（只读）。
/// 不用 UserDefaults(suiteName:)：键盘没有完全访问时走 cfprefsd 不可靠，直接读文件已实测可行。
struct IMESettings: Codable, Equatable {
    /// AI 选词用哪条路线
    enum AIMode: String, Codable, CaseIterable {
        /// 只用规则，不调模型
        case off
        /// Apple 端侧模型（FoundationModels）：不占键盘内存、无需下载，但只在支持 Apple Intelligence 的设备上可用
        case apple
        /// 本地开源模型（llama.cpp 在键盘进程内打分）：需要先在 App 里下载模型
        case local
        /// 星语 Nova Lite（GPT-2 逐字 beam，进程内整句生成）：模型与 charmap 内置进键盘 bundle，
        /// 自签 / 无 App Group 完全访问也能用；与 .local 互斥（Rust 层保证同一时刻只加载一个本地 backend）。
        case nova
    }

    /// 候选样式。经典：横向候选栏；星语整句：词块 + 置信度 + 按需备选浮层。
    /// tree_lm 前缀树节点上限挡位。只在 Nova 模式生效；切换挡位会卸载模型并按新 cap 重载。
    /// 1024 是实测安全档；更高挡位更抗长句，但 KV 内存按节点线性增长，低端机型可能被 Jetsam 杀掉。
    enum NovaTreeCap: Int, Codable, CaseIterable {
        case cap1024 = 1024
        case cap1280 = 1280
        case cap1536 = 1536
        case cap2048 = 2048

        /// 快捷设置磁贴只有一行，标题必须短。
        var quickTitle: String { "树\(rawValue)" }
    }

    enum CandidateStyle: String, Codable, CaseIterable {
        case classic
        case nova

        var title: String {
            switch self {
            case .classic: return "经典候选"
            case .nova: return "整句星语"
            }
        }

        var icon: String {
            switch self {
            case .classic: return "textformat.abc"
            case .nova: return "sparkles.rectangle.stack"
            }
        }
    }

    /// 双拼方案。`none` 是全拼，其余七个方案的键位表与 Windows 版同源
    /// （`crates/ime-core/src/shuangpin.rs`），`rawValue` 就是 Rust 侧 `ShuangpinScheme::parse`
    /// 认识的 id，改这里要同步改那边。
    enum ShuangpinScheme: String, Codable, CaseIterable {
        case none
        case xiaohe
        case ziranma
        case mspy
        case sogou
        case ziguang
        case abc
        case pyjj

        /// 设置界面里的顺序：全拼在最前，其余按常用度排
        static var pickerOrder: [Self] {
            [.none, .xiaohe, .ziranma, .mspy, .sogou, .ziguang, .abc, .pyjj]
        }

        var title: String {
            switch self {
            case .none: return "全拼"
            case .xiaohe: return "小鹤双拼"
            case .ziranma: return "自然码"
            case .mspy: return "微软双拼"
            case .sogou: return "搜狗双拼"
            case .ziguang: return "紫光双拼"
            case .abc: return "智能ABC双拼"
            case .pyjj: return "拼音加加"
            }
        }

        /// 空格键右上角角标用的短名：键帽宽度有限，放不下 `title` 里的「双拼」后缀
        var badgeTitle: String {
            switch self {
            case .none: return "全拼"
            case .xiaohe: return "小鹤"
            case .ziranma: return "自然码"
            case .mspy: return "微软"
            case .sogou: return "搜狗"
            case .ziguang: return "紫光"
            case .abc: return "ABC"
            case .pyjj: return "加加"
            }
        }

        var detail: String? {
            switch self {
            case .none: return nil
            case .xiaohe:
                return "zh=v、ch=i、sh=u；双字母韵母照全拼打，如 hd 打 hai、yz 打 you"
            case .ziranma:
                return "zh=v、ch=i、sh=u；老牌方案，重码少，小鹤就是在它基础上调的"
            case .mspy:
                return "zh=v、ch=i、sh=u；ing 在分号键、ü 在 Y 键，零声母用 O 开头"
            case .sogou:
                return "与微软双拼基本一致：ing 在分号键、ü 在 Y 键，零声母用 O 开头"
            case .ziguang:
                return "zh=u、ch=a、sh=i；ing 在分号键，零声母用 O 开头"
            case .abc:
                return "zh=a、ch=e、sh=v；零声母用 O 开头，老用户多"
            case .pyjj:
                return "zh=v、ch=u、sh=i；零声母用韵母首字母开头"
            }
        }

        /// 该方案是否把某个韵母放在分号键上（微软 / 搜狗 / 紫光的 `ing`）。
        /// 这类方案要把 `;` 当编码字母送进输入缓冲，不能当标点处理。
        var usesSemicolon: Bool {
            switch self {
            case .mspy, .sogou, .ziguang: return true
            default: return false
            }
        }
    }

    /// 字母键上划 / 下划分别做什么。
    ///
    /// 只有 `numbersAndSymbols` 是「跟着键走」的（q 划出 1、a 划出 `、z 划出 @ …），
    /// 其余都是**全局动作**：选了「退格」，任意键上划都是退格。
    ///
    /// 键位表里写死的那一套映射就是 `numbersAndSymbols` 的定义，
    /// 由 `KeyboardLayout.applying(_:to:)` 按这里的配置决定绑到哪个方向。
    enum SwipeAction: String, Codable, CaseIterable {
        case none
        case numbersAndSymbols
        /// 上屏第一个候选（候选栏为空时什么也不做）
        case commitFirstCandidate
        case backspace
        /// 软换行：只往输入框写一个 `\n`，不走「回车」那套语义。
        /// 有些聊天软件把回车当「发送」，软换行才是能真的换行的那条路
        case newline
        /// 回车：和点回车键完全一样，宿主想当发送就当发送
        case returnKey
        case symbolPage
        case numberPage
        case toggleLanguage
        case voiceInput
        case phrases
        case clipboard
        /// 清空正在打的拼音编码（等于 Esc），不动输入框里已有的字
        case clearComposition
        /// 全选输入框里的文字。iOS 没有设置选区的公开接口，按宿主能力分档降级，
        /// 最差也要把全文记下来，让紧接的复制 / 剪切仍能上 clipboard
        case selectAll
        /// 复制 / 剪切只作用于**输入框里已选中的内容**。
        /// 键盘扩展拿不到「选中」这个动作本身，只能读 `selectedText`
        case copy
        case paste
        case cut
        /// 打开快捷设置面板（和工具栏那颗齿轮同一个）
        case quickSettings

        /// 设置页里的顺序：先「无」，再「数字与符号」，之后按使用频率排
        static var pickerOrder: [Self] {
            [
                .none, .numbersAndSymbols, .commitFirstCandidate, .backspace, .newline,
                .returnKey, .symbolPage, .numberPage, .toggleLanguage, .voiceInput,
                .phrases, .clipboard, .clearComposition, .selectAll, .copy, .paste, .cut,
                .quickSettings,
            ]
        }

        /// 扇形菜单可选的十格动作：去掉「无」和「数字与符号」——扇形一格只有一个动作，
        /// 这两样在扇形里没有落点，选了等于白占一格。
        static var fanOptions: [Self] {
            pickerOrder.filter { $0 != .none && $0 != .numbersAndSymbols }
        }

        /// 出厂十格（内圈五格在前）：剪切/复制/粘贴/全选/快捷设置，
        /// 外圈 上屏首选/常用语/剪贴板/符号页/中英切换。
        static let defaultFanActions: [Self] = [
            .cut, .copy, .paste, .selectAll, .quickSettings,
            .commitFirstCandidate, .phrases, .clipboard, .symbolPage, .toggleLanguage,
        ]

        /// 校验一整份扇形动作表：长度必须十格，且每格都是扇形可选动作。
        /// 传入 rawValue 数组（settings.json 里存的是字符串），坏表返回 nil 让调用方回退出厂值。
        static func normalizedFanActions(_ raw: [String]) -> [Self]? {
            guard raw.count == defaultFanActions.count else { return nil }
            var result: [Self] = []
            for id in raw {
                guard let action = Self(rawValue: id), fanOptions.contains(action) else { return nil }
                result.append(action)
            }
            return result
        }

        var title: String {
            switch self {
            case .none: return "无"
            case .numbersAndSymbols: return "数字与符号"
            case .commitFirstCandidate: return "上屏首选"
            case .backspace: return "退格"
            case .newline: return "换行"
            case .returnKey: return "回车"
            case .symbolPage: return "切换到符号页"
            case .numberPage: return "切换到数字页"
            case .toggleLanguage: return "中英切换"
            case .voiceInput: return "语音输入"
            case .phrases: return "常用语"
            case .clipboard: return "剪贴板"
            case .clearComposition: return "清空编码"
            case .selectAll: return "全选"
            case .copy: return "复制选中内容"
            case .paste: return "粘贴"
            case .cut: return "剪切选中内容"
            case .quickSettings: return "打开快捷设置"
            }
        }

        /// 键帽上那个小字提示用的短名。键帽只有十来个点宽，放不下 `title` 里的长名字。
        /// `numbersAndSymbols` 返回 nil：它的提示是**这个键自己的角标符号**，由键面另给。
        var shortTitle: String? {
            switch self {
            case .numbersAndSymbols: return nil
            case .none: return "无"
            case .commitFirstCandidate: return "首选"
            case .backspace: return "退格"
            case .newline: return "换行"
            case .returnKey: return "回车"
            case .symbolPage: return "符号"
            case .numberPage: return "123"
            case .toggleLanguage: return "中英"
            case .voiceInput: return "语音"
            case .phrases: return "短语"
            case .clipboard: return "剪贴板"
            case .clearComposition: return "清空"
            case .selectAll: return "全选"
            case .copy: return "复制"
            case .paste: return "粘贴"
            case .cut: return "剪切"
            case .quickSettings: return "设置"
            }
        }

        /// 这个动作要用到剪贴板：键盘没开「允许完全访问」时读不到，得提示
        var needsPasteboard: Bool {
            switch self {
            case .copy, .cut, .paste: return true
            default: return false
            }
        }
    }

    /// 候选词字号。基准是「标准」（竖屏 20pt、横屏 17pt），其余按倍率缩放。
    /// 上限只到 1.15：候选行高是固定的（竖屏 44pt 上下），再大就要把拼音行挤掉。
    enum CandidateFontScale: String, Codable, CaseIterable {
        case small
        case medium
        case large

        static var pickerOrder: [Self] { [.small, .medium, .large] }

        var title: String {
            switch self {
            case .small: return "小"
            case .medium: return "标准"
            case .large: return "大"
            }
        }

        /// 相对「标准」的倍率
        var multiplier: Double {
            switch self {
            case .small: return 0.9
            case .medium: return 1
            case .large: return 1.15
            }
        }
    }

    /// 候选栏上方那一条音节栏显示什么。
    ///
    /// 双拼下这两个是两回事：敲的是 `li ua xb qu`（按键），读的是 `li sha xin qu`（拼音）。
    /// 默认显示按键 —— 手指刚按下去，屏幕上还是自己敲的东西最不容易错位；
    /// 但双拼键位还没记熟时，看拼音更容易对上心里的读音。
    enum SyllableDisplay: String, Codable, CaseIterable {
        case keys
        case pinyin

        static var pickerOrder: [Self] { [.keys, .pinyin] }

        var title: String {
            switch self {
            case .keys: return "按键"
            case .pinyin: return "拼音"
            }
        }
    }

    /// 模糊音开关，字段和默认值都与 Rust 侧 FuzzyPinyinConfig 一一对应
    /// （平翘舌、前后鼻音默认开，n/l、f/h 默认关——和 Windows 版一致，词库回归也是在这组默认值下做的）
    struct Fuzzy: Codable, Equatable {
        var zZh = true
        var cCh = true
        var sSh = true
        var nL = false
        var fH = false
        var inIng = true
        var enEng = true
        var anAng = true
        var typoCorrection = true

        init() {}

        /// 逐个字段解码：缺了的键或读不懂的值只让那一个字段回到默认值（以后加字段，旧文件照样读得进来）
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Fuzzy()
            zZh = c.value(.zZh) ?? d.zZh
            cCh = c.value(.cCh) ?? d.cCh
            sSh = c.value(.sSh) ?? d.sSh
            nL = c.value(.nL) ?? d.nL
            fH = c.value(.fH) ?? d.fH
            inIng = c.value(.inIng) ?? d.inIng
            enEng = c.value(.enEng) ?? d.enEng
            anAng = c.value(.anAng) ?? d.anAng
            typoCorrection = c.value(.typoCorrection) ?? d.typoCorrection
        }
    }

    var aiMode: AIMode = .apple
    /// 选用的本地模型（ModelCatalog 里的 id）；nil 表示还没选
    var localModelID: String?
    /// 选用的星语 Nova 模型（NovaModel.all 里的 id）；nil 表示默认 Lite
    var novaModelID: String?
    /// tree_lm 前缀树节点挡位；默认 1024 是当前真机已验证的安全值
    var novaTreeCap: NovaTreeCap = .cap1024
    var fuzzy = Fuzzy()
    /// 输入方案：全拼或双拼
    var shuangpin: ShuangpinScheme = .none
    var keyClickSound = true
    /// 触感反馈需要「允许完全访问」，未开启时自动失效
    var haptics = true
    /// 按住按键时在键上方弹出放大气泡（按键气泡提示）。关掉后按键只保留键帽高亮，不再弹气泡
    var keyPreview = true
    /// 常用词候选后面跟上对应的表情（打 mao，「猫」后面是 🐈 🐱），和系统键盘一样
    var emojiCandidates = true
    /// 折叠屏展开内屏（如 iPhone Duo）时自动采用左右两侧分离式键盘，方便双手拇指输入
    var splitUnfoldedKeyboard = true
    /// 直板机（及折叠屏合盖外屏）横屏时采用左右两侧分离式键盘；默认关闭，横屏工具栏的分离按钮可一键切换
    var splitLandscapeKeyboard = false
    /// 在键盘顶部工具栏显示离线语音输入麦克风按钮
    var voiceInput = true
    /// 在键盘顶部工具栏显示快捷设置（齿轮）按钮。关掉之后键盘里就没有入口了，只能回 App 设置页改回来
    var toolbarQuickSettings = true
    /// 使用 Apple 端侧模型最小改动整理语音结果（默认关闭：多等约 1 秒且仅支持 Apple 智能的设备生效）
    var voicePolish = false
    /// 在键盘顶部工具栏显示剪贴板按钮。关掉之后键盘里就没有入口了，只能回这里改回来
    var toolbarClipboard = true
    /// 在键盘顶部工具栏显示常用语按钮（同上，关掉后键盘里没有入口）
    var toolbarPhrase = true
    /// 候选词字号（小 / 标准 / 大）
    var candidateFontScale: CandidateFontScale = .medium
    /// 候选样式：经典候选栏 / 星语整句词块。默认维持原有的经典样式
    var candidateStyle: CandidateStyle = .classic
    /// 字母键上划动作。默认「数字与符号」—— 这是键盘一直以来的行为，别改默认值
    var swipeUpAction: SwipeAction = .numbersAndSymbols
    /// 字母键下划动作。默认无：向下划本来是用来「滑到下一行换键」的，绑了动作就换不了键
    var swipeDownAction: SwipeAction = .none
    /// 音节栏显示按键还是拼音（双拼下才有区别）
    var syllableDisplay: SyllableDisplay = .keys
    /// 空格弧形上滑是否弹出扇形菜单（关掉后空格上滑交还给原有手势）
    var spaceArcFanEnabled = true
    /// 扇形菜单两圈十格绑定的动作（内圈五格在前）。动作 id 用 `SwipeAction.rawValue`，
    /// 与上下滑动共用同一套可选清单，读的时候整份校验，坏表回退出厂值。
    var spaceArcFanActions: [SwipeAction] = SwipeAction.defaultFanActions
    /// 扇形格子底色不透明度，30–100 的百分比
    var spaceArcFanBackgroundPercent = 80

    init() {}

    /// 当前姿态是否使用两侧分离键盘：展开内屏跟随 `splitUnfoldedKeyboard`；
    /// 直板机 / 合盖外屏横屏跟随 `splitLandscapeKeyboard`。竖屏始终用整排键盘。
    func splitKeyboardActive(unfolded: Bool, landscape: Bool) -> Bool {
        if unfolded { return splitUnfoldedKeyboard }
        return landscape && splitLandscapeKeyboard
    }

    /// 逐个字段解码：缺了的键、读不懂的值（比如新版本才有的 aiMode）只让那一个字段回到默认值，
    /// 不会把整份设置连同用户选过的模型、模糊音一起丢掉（App 随后保存时就再也找不回来了）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = IMESettings()
        aiMode = c.value(.aiMode) ?? d.aiMode
        localModelID = c.value(.localModelID)
        novaModelID = c.value(.novaModelID)
        novaTreeCap = c.value(.novaTreeCap) ?? d.novaTreeCap
        fuzzy = c.value(.fuzzy) ?? d.fuzzy
        shuangpin = c.value(.shuangpin) ?? d.shuangpin
        keyClickSound = c.value(.keyClickSound) ?? d.keyClickSound
        haptics = c.value(.haptics) ?? d.haptics
        keyPreview = c.value(.keyPreview) ?? d.keyPreview
        emojiCandidates = c.value(.emojiCandidates) ?? d.emojiCandidates
        splitUnfoldedKeyboard = c.value(.splitUnfoldedKeyboard) ?? d.splitUnfoldedKeyboard
        splitLandscapeKeyboard = c.value(.splitLandscapeKeyboard) ?? d.splitLandscapeKeyboard
        voiceInput = c.value(.voiceInput) ?? d.voiceInput
        toolbarQuickSettings = c.value(.toolbarQuickSettings) ?? d.toolbarQuickSettings
        voicePolish = c.value(.voicePolish) ?? d.voicePolish
        toolbarClipboard = c.value(.toolbarClipboard) ?? d.toolbarClipboard
        toolbarPhrase = c.value(.toolbarPhrase) ?? d.toolbarPhrase
        candidateFontScale = c.value(.candidateFontScale) ?? d.candidateFontScale
        candidateStyle = c.value(.candidateStyle) ?? d.candidateStyle
        swipeUpAction = c.value(.swipeUpAction) ?? d.swipeUpAction
        swipeDownAction = c.value(.swipeDownAction) ?? d.swipeDownAction
        syllableDisplay = c.value(.syllableDisplay) ?? d.syllableDisplay
        spaceArcFanEnabled = c.value(.spaceArcFanEnabled) ?? d.spaceArcFanEnabled
        spaceArcFanBackgroundPercent = c.value(.spaceArcFanBackgroundPercent) ?? d.spaceArcFanBackgroundPercent
        // 动作表整份校验：长度不对或有不能出现在扇形里的动作就整份回退，
        // 不接受半张表（半张会把动作错配到别的格子）
        if let raw: [String] = c.value(.spaceArcFanActions), let fan = SwipeAction.normalizedFanActions(raw) {
            spaceArcFanActions = fan
        } else {
            spaceArcFanActions = d.spaceArcFanActions
        }
    }

    static func load() -> IMESettings {
        guard let url = AppGroup.settingsURL else { return IMESettings() }
        return load(from: url)
    }

    /// 键盘读取设置：已开完全访问时与 App 共用 App Group 里的 settings.json；
    /// 未开完全访问且用户在键盘快捷面板里改过开关时，比较 App Group 与键盘容器内覆盖文件的修改时间，取更新的一份。
    static func loadForKeyboard(sharedURL: URL? = AppGroup.settingsURL, overrideURL: URL?) -> IMESettings {
        let fm = FileManager.default
        let hasShared = sharedURL.map { fm.fileExists(atPath: $0.path) } ?? false
        let hasOverride = overrideURL.map { fm.fileExists(atPath: $0.path) } ?? false

        if hasShared, hasOverride, let sURL = sharedURL, let oURL = overrideURL {
            // 直接走 FileManager.attributesOfItem（stat），避免 URL.resourceValues 在复用同一 URL 实例时读到旧缓存
            let sharedDate = ((try? fm.attributesOfItem(atPath: sURL.path))?[.modificationDate] as? Date) ?? .distantPast
            let overrideDate = ((try? fm.attributesOfItem(atPath: oURL.path))?[.modificationDate] as? Date) ?? .distantPast
            if overrideDate > sharedDate {
                return load(from: oURL)
            }
            // App 端后来又改过设置：清掉键盘本地的旧覆盖文件，回到同一份配置
            try? fm.removeItem(at: oURL)
            return load(from: sURL)
        }
        if hasOverride, let oURL = overrideURL {
            return load(from: oURL)
        }
        if let sURL = sharedURL {
            return load(from: sURL)
        }
        return IMESettings()
    }

    /// 从指定文件读取；文件不存在或根本不是 JSON 对象时回到默认设置，个别字段缺失或读不懂只影响那个字段。
    static func load(from url: URL) -> IMESettings {
        guard let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(IMESettings.self, from: data) else {
            return IMESettings()
        }
        return settings
    }

    /// 只应由 App 调用；未开完全访问时键盘对 App Group 没有写权限。
    func save() throws {
        guard let url = AppGroup.settingsURL else { throw CocoaError(.fileNoSuchFile) }
        try save(to: url)
    }

    /// 键盘快捷面板保存设置：优先直接写进 App Group（开启完全访问时成功，App 打开后也能读到）；
    /// 未开启完全访问写不了 App Group 时，退回写进键盘自己的容器。
    func saveFromKeyboard(sharedURL: URL? = AppGroup.settingsURL, overrideURL: URL?) {
        if let sURL = sharedURL, (try? save(to: sURL)) != nil {
            if let oURL = overrideURL {
                try? FileManager.default.removeItem(at: oURL)
            }
            return
        }
        if let oURL = overrideURL {
            try? save(to: oURL)
        }
    }

    /// 写到指定文件（目录不存在会先建），原子替换，键盘不会读到写了一半的文件。
    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

private extension KeyedDecodingContainer {
    /// 有这个键而且值读得懂就返回它，否则 nil（不抛错）
    func value<T: Decodable>(_ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }
}
