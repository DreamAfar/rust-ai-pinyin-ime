import QuartzCore
import UIKit

enum QuickSettingsToggle: CaseIterable {
    case splitKeyboard
    case emoji
    case typoCorrection
    case keyClickSound
    case haptics
    /// 内存读数（调试用）：打开后空格键右下角显示键盘的内存占用 / 额度
    case memoryReadout
}

protocol QuickSettingsPanelDelegate: AnyObject {
    func quickSettingsPanel(_ panel: QuickSettingsPanelView, didSelectAIMode mode: IMESettings.AIMode)
    func quickSettingsPanel(_ panel: QuickSettingsPanelView, didToggle item: QuickSettingsToggle)
    func quickSettingsPanelDidTapScheme(_ panel: QuickSettingsPanelView)
    func quickSettingsPanelDidTapOpenApp(_ panel: QuickSettingsPanelView)
    /// 用户点了两次「清空记忆」确认：清空全部个人记忆（系统词库不受影响）
    func quickSettingsPanelDidTapClearMemory(_ panel: QuickSettingsPanelView)
    func quickSettingsPanelDidTouchDownLink(_ panel: QuickSettingsPanelView)
}

/// 点击工具栏齿轮后，在按键区原位展开的快捷配置面板（不改变键盘高度、不跳出宿主应用）。
///
/// 版式是**一行 4 格的平铺网格**：所有项（AI 模式、各种开关、清空记忆、打开 App）都是同一尺寸的
/// 磁贴，不再分「3 张大卡片 + 一排小磁贴 + 一条底栏」三套尺寸。放不下就横向翻页，
/// 页数由按键区高度决定 —— 竖屏一屏放得下 12 格，横屏 8 格（于是横屏会分成两页）。
///
/// 为什么要平铺：原来三种尺寸的块混在一起，用户得先认出「这块是模式、那块是开关」；
/// 而且横屏时底栏会被压到 30pt 以下，文字直接糊成一团。统一成一种格子后，只剩「按哪一格」一个问题。
final class QuickSettingsPanelView: UIView, UIScrollViewDelegate {
    struct State: Equatable {
        var settings = IMESettings()
        var hasFullAccess = false
        var appleAvailable = false
        var localModelSubtitle = "未下载"
        var hasDownloadedLocalModel = false
        var landscape = false
        var isUnfolded = false
        /// 内存读数开着没（`showsMemoryUsage` 不在 IMESettings 里，单独带进来）
        var showsMemoryUsage = false
    }

    /// 面板上的一格
    private enum Item {
        case mode(IMESettings.AIMode)
        case scheme
        case toggle(QuickSettingsToggle)
        case clearMemory
        case openApp
    }

    weak var delegate: QuickSettingsPanelDelegate?

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    private let scrollView = UIScrollView()
    private var pageViews: [UIView] = []
    private let pageControl = UIPageControl()
    private var tiles: [String: ToggleTileButton] = [:]

    /// 第一次点「清空记忆」的时刻；3 秒内再点一次才真的清空
    private var clearMemoryArmedAt: CFTimeInterval = 0
    /// 刚清空的时刻：面板每次 render 都会重新 configure，靠它把「已清空」多显示几秒
    private var clearMemoryClearedAt: CFTimeInterval = 0

    private static let settingsURL = URL(string: "aipinyin://settings")!

    private var openAppLinkHost: AuxLinkHostControlling?
    private var linksInteractive = false

    private var state = State()

    /// 每行 4 格
    private static let columns = 4
    private static let pageControlHeight: CGFloat = 14

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTheme.background

        scrollView.isPagingEnabled = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.alwaysBounceVertical = false
        scrollView.delaysContentTouches = false
        scrollView.hideEdgeEffects()
        scrollView.delegate = self
        addSubview(scrollView)

        pageControl.hidesForSinglePage = true
        pageControl.pageIndicatorTintColor = KeyboardTheme.separator
        pageControl.currentPageIndicatorTintColor = KeyboardTheme.secondaryText
        pageControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.scrollToPage(self.pageControl.currentPage)
        }, for: .valueChanged)
        addSubview(pageControl)

        apply(state)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 链接宿主（跳到主 App）

    /// 按需从 `AIPinyinAux.framework` 挂载原生 SwiftUI `Link` 子控制器：
    /// 仅在用户主动点开设置面板时才触发加载 `SwiftUI.framework`，正常呼出键盘全程零 SwiftUI 初始化开销。
    func installLinkHosts(in parent: UIViewController) {
        guard openAppLinkHost == nil, let bridge = AuxBridgeLoader.shared() else { return }
        let params = makeOpenAppLinkParams(for: state)
        let host = bridge.makeLinkHost(
            destination: Self.settingsURL,
            isInteractive: linksInteractive,
            accessibilityLabel: params.label,
            accessibilityValue: params.value,
            onPressChanged: params.onPressChanged
        )
        let vc = host.viewController
        parent.addChild(vc)
        addSubview(vc.view)
        vc.didMove(toParent: parent)
        openAppLinkHost = host
        syncLinkHost()
        setNeedsLayout()
    }

    /// 内存警告释放隐藏面板时，完整解除 SwiftUI 子控制器绑定
    func removeLinkHosts() {
        guard let host = openAppLinkHost else { return }
        let vc = host.viewController
        vc.willMove(toParent: nil)
        vc.view.removeFromSuperview()
        vc.removeFromParent()
        openAppLinkHost = nil
    }

    func setLinksInteractive(_ interactive: Bool) {
        guard linksInteractive != interactive else { return }
        linksInteractive = interactive
        if !interactive { tiles[itemKey(.openApp)]?.isLinkHighlighted = false }
        syncLinkHost()
    }

    private func syncLinkHost() {
        let canOpenSettings = state.hasFullAccess
        tiles[itemKey(.openApp)]?.isAccessibilityElement = !canOpenSettings
        if !canOpenSettings { tiles[itemKey(.openApp)]?.isLinkHighlighted = false }
        guard let host = openAppLinkHost else { return }
        host.viewController.view.isHidden = !canOpenSettings
        let params = makeOpenAppLinkParams(for: state)
        host.update(
            destination: Self.settingsURL,
            isInteractive: linksInteractive,
            accessibilityLabel: params.label,
            accessibilityValue: params.value,
            onPressChanged: params.onPressChanged
        )
    }

    private func makeOpenAppLinkParams(for state: State) -> (label: String, value: String, onPressChanged: (Bool) -> Void) {
        let subtitle = state.hasFullAccess ? "模糊音 · 词库与模型下载" : "模糊音 · 模型下载（需完全访问跳转）"
        return (
            label: "打开 AI 拼音设置",
            value: subtitle,
            onPressChanged: { [weak self] pressed in
                guard let self else { return }
                self.tiles[self.itemKey(.openApp)]?.isLinkHighlighted = pressed
                if pressed { self.delegate?.quickSettingsPanelDidTouchDownLink(self) }
            }
        )
    }

    // MARK: - 内容

    func apply(_ newState: State) {
        let layoutChanged = newState.landscape != state.landscape || newState.isUnfolded != state.isUnfolded
        state = newState
        let s = newState.settings
        let compact = newState.landscape

        configure(.mode(.apple), icon: "sparkles", title: "Apple 智能",
                  subtitle: newState.appleAvailable ? "系统端侧" : "设备不支持",
                  isOn: s.aiMode == .apple, dimmed: !newState.appleAvailable, compact: compact,
                  emphasized: s.aiMode == .apple)
        configure(.mode(.local), icon: "cpu", title: "本地模型",
                  subtitle: newState.localModelSubtitle,
                  isOn: s.aiMode == .local && newState.hasDownloadedLocalModel,
                  dimmed: !newState.hasDownloadedLocalModel, compact: compact,
                  emphasized: s.aiMode == .local && newState.hasDownloadedLocalModel)
        configure(.mode(.off), icon: "bolt.slash", title: "关闭 AI", subtitle: "仅词频规则",
                  isOn: s.aiMode == .off, dimmed: false, compact: compact, emphasized: s.aiMode == .off)

        // 方案切换排在最前面：没有 App Group 权限时这是键盘内唯一能改输入方案的地方
        configure(.scheme, icon: "keyboard", title: "输入方案", subtitle: s.shuangpin.title,
                  isOn: s.shuangpin != .none, dimmed: false, compact: compact)

        if newState.isUnfolded {
            configure(.toggle(.splitKeyboard),
                      icon: s.splitUnfoldedKeyboard ? "rectangle.split.2x1.fill" : "rectangle.split.2x1",
                      title: "分离键盘",
                      subtitle: s.splitUnfoldedKeyboard ? "已开启" : "已关闭",
                      isOn: s.splitUnfoldedKeyboard, dimmed: false, compact: compact)
        }
        configure(.toggle(.emoji), icon: "face.smiling", title: "候选表情",
                  subtitle: s.emojiCandidates ? "已开启" : "已关闭",
                  isOn: s.emojiCandidates, dimmed: false, compact: compact)
        configure(.toggle(.typoCorrection), icon: "character.textbox", title: "拼写纠错",
                  subtitle: s.fuzzy.typoCorrection ? "已开启" : "已关闭",
                  isOn: s.fuzzy.typoCorrection, dimmed: false, compact: compact)

        let soundSubtitle: String
        if !s.keyClickSound {
            soundSubtitle = "已关闭"
        } else if !newState.hasFullAccess {
            soundSubtitle = "需完全访问"
        } else {
            soundSubtitle = "已开启"
        }
        configure(.toggle(.keyClickSound),
                  icon: s.keyClickSound ? "speaker.wave.2" : "speaker.slash",
                  title: "按键音", subtitle: soundSubtitle,
                  isOn: s.keyClickSound, dimmed: s.keyClickSound && !newState.hasFullAccess,
                  compact: compact)

        let hapticsSubtitle: String
        if !s.haptics {
            hapticsSubtitle = "已关闭"
        } else if !newState.hasFullAccess {
            hapticsSubtitle = "需完全访问"
        } else {
            hapticsSubtitle = "已开启"
        }
        configure(.toggle(.haptics), icon: "hand.tap", title: "触感反馈", subtitle: hapticsSubtitle,
                  isOn: s.haptics, dimmed: s.haptics && !newState.hasFullAccess, compact: compact)

        configure(.toggle(.memoryReadout), icon: "memorychip", title: "内存",
                  subtitle: newState.showsMemoryUsage ? "空格键上显示" : "已关闭",
                  isOn: newState.showsMemoryUsage, dimmed: false, compact: compact)

        configure(.clearMemory, icon: "trash", title: "清空记忆", subtitle: clearMemorySubtitle(),
                  isOn: false, dimmed: false, compact: compact)

        configure(.openApp, icon: "arrow.up.forward.app", title: "打开 App",
                  subtitle: newState.hasFullAccess ? "词库与模型" : "需完全访问",
                  isOn: false, dimmed: false, compact: compact)

        syncLinkHost()
        if layoutChanged { setNeedsLayout() }
        // 项的显隐（分离键盘只在展开内屏出现）会改页数
        setNeedsLayout()
    }

    private func clearMemorySubtitle() -> String {
        let now = CACurrentMediaTime()
        let armed = clearMemoryArmedAt > 0 && now - clearMemoryArmedAt < 3
        let cleared = clearMemoryClearedAt > 0 && now - clearMemoryClearedAt < 3
        if cleared { return "已清空" }
        return armed ? "再点一次确认" : "个人词频"
    }

    // MARK: - 磁贴

    /// 一格的稳定 key（用来在多次 `apply` 之间复用同一个磁贴视图）
    private func itemKey(_ item: Item) -> String {
        switch item {
        case .mode(let mode): return "mode.\(mode.rawValue)"
        case .scheme: return "scheme"
        case .toggle(let item): return "toggle.\(item)"
        case .clearMemory: return "clearMemory"
        case .openApp: return "openApp"
        }
    }

    private func tile(for item: Item) -> ToggleTileButton {
        let key = itemKey(item)
        if let existing = tiles[key] { return existing }
        let created = ToggleTileButton()
        created.addAction(UIAction { [weak self] _ in self?.handleTap(item) }, for: .touchUpInside)
        tiles[key] = created
        return created
    }

    private func configure(
        _ item: Item,
        icon: String,
        title: String,
        subtitle: String,
        isOn: Bool,
        dimmed: Bool,
        compact: Bool,
        emphasized: Bool = false
    ) {
        tile(for: item).configure(
            icon: icon,
            title: title,
            subtitle: subtitle,
            isOn: isOn,
            dimmed: dimmed,
            compact: compact,
            emphasized: emphasized
        )
    }

    private func handleTap(_ item: Item) {
        switch item {
        case .mode(let mode):
            delegate?.quickSettingsPanel(self, didSelectAIMode: mode)
        case .scheme:
            delegate?.quickSettingsPanelDidTapScheme(self)
        case .toggle(let toggle):
            delegate?.quickSettingsPanel(self, didToggle: toggle)
        case .openApp:
            delegate?.quickSettingsPanelDidTapOpenApp(self)
        case .clearMemory:
            handleClearMemoryTap()
        }
    }

    /// 键盘扩展里弹不出 UIAlertController，用「连点两次」做确认：3 秒内第二次点击才真清空
    private func handleClearMemoryTap() {
        let now = CACurrentMediaTime()
        let armed = clearMemoryArmedAt > 0 && now - clearMemoryArmedAt < 3
        if armed {
            clearMemoryArmedAt = 0
            clearMemoryClearedAt = now
            delegate?.quickSettingsPanelDidTapClearMemory(self)
        } else {
            clearMemoryArmedAt = now
        }
        // 只重画这一格：面板每次 render 都会整盘 configure，这里直接把副标题换掉就行
        tile(for: .clearMemory).configure(
            icon: "trash",
            title: "清空记忆",
            subtitle: clearMemorySubtitle(),
            isOn: false,
            dimmed: false,
            compact: state.landscape
        )
    }

    /// 当前要显示的项（顺序就是平铺顺序）。分离键盘只在展开内屏出现
    private func currentItems() -> [Item] {
        var items: [Item] = [.mode(.apple), .mode(.local), .mode(.off), .scheme]
        if state.isUnfolded { items.append(.toggle(.splitKeyboard)) }
        items.append(contentsOf: [
            .toggle(.emoji), .toggle(.typoCorrection), .toggle(.keyClickSound),
            .toggle(.haptics), .toggle(.memoryReadout), .clearMemory, .openApp,
        ])
        return items
    }

    // MARK: - 布局

    override func layoutSubviews() {
        super.layoutSubviews()
        let compact = state.landscape
        let items = currentItems()
        let padX = horizontalInset + 10
        let contentWidth = max(0, bounds.width - padX * 2)
        let topPad: CGFloat = compact ? 6 : 8
        let bottomPad: CGFloat = compact ? 6 : 8
        let gap: CGFloat = 8
        let desiredTileHeight: CGFloat = compact ? 48 : 62

        var usableHeight = max(0, bounds.height - topPad - bottomPad)
        var rows = max(1, Int((usableHeight + gap) / (desiredTileHeight + gap)))
        var pages = max(1, Int(ceil(Double(items.count) / Double(rows * Self.columns))))
        // 多页时底部留一条放页码点
        if pages > 1 { usableHeight = max(0, usableHeight - Self.pageControlHeight) }
        rows = max(1, Int((usableHeight + gap) / (desiredTileHeight + gap)))
        let perPage = rows * Self.columns
        pages = max(1, Int(ceil(Double(items.count) / Double(perPage))))

        let pageHeight = topPad + usableHeight + bottomPad
        scrollView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: pageHeight)
        scrollView.contentSize = CGSize(width: bounds.width * CGFloat(pages), height: pageHeight)
        // 只有一页时别让用户拖动：拖了弹回去，看着像坏了
        scrollView.isScrollEnabled = pages > 1
        scrollView.alwaysBounceHorizontal = pages > 1

        while pageViews.count < pages {
            let page = UIView()
            scrollView.addSubview(page)
            pageViews.append(page)
        }
        for (index, page) in pageViews.enumerated() {
            if index < pages {
                page.isHidden = false
                page.frame = CGRect(
                    x: bounds.width * CGFloat(index), y: 0, width: bounds.width, height: pageHeight)
            } else {
                page.isHidden = true
                page.frame = .zero
            }
        }

        let tileWidth = max(0, (contentWidth - CGFloat(Self.columns - 1) * gap) / CGFloat(Self.columns))
        let tileHeight = max(0, (usableHeight - CGFloat(rows - 1) * gap) / CGFloat(rows))

        for (index, item) in items.enumerated() {
            let pageIndex = min(pages - 1, index / perPage)
            let slot = index % perPage
            let row = slot / Self.columns
            let column = slot % Self.columns
            let tile = tile(for: item)
            let page = pageViews[pageIndex]
            if tile.superview !== page { page.addSubview(tile) }
            tile.isHidden = false
            tile.frame = CGRect(
                x: padX + CGFloat(column) * (tileWidth + gap),
                y: topPad + CGFloat(row) * (tileHeight + gap),
                width: tileWidth,
                height: tileHeight)
        }
        // 不再显示的项（比如折叠态下的分离键盘）收起来
        let visibleKeys = Set(items.map { itemKey($0) })
        for (key, tile) in tiles where !visibleKeys.contains(key) {
            tile.isHidden = true
        }

        pageControl.numberOfPages = pages
        pageControl.frame = CGRect(
            x: 0, y: bounds.height - Self.pageControlHeight,
            width: bounds.width, height: Self.pageControlHeight)
        let pageWidth = max(1, scrollView.bounds.width)
        pageControl.currentPage = min(pages - 1, Int((scrollView.contentOffset.x / pageWidth).rounded()))

        layoutLinkHost()
    }

    /// 打开 App 那颗磁贴上的 SwiftUI Link 浮层：跟着磁贴走，翻到别的页就藏起来
    private func layoutLinkHost() {
        guard let host = openAppLinkHost else { return }
        let tile = tiles[itemKey(.openApp)]
        guard let tile, !tile.isHidden, let page = tile.superview else {
            host.viewController.view.isHidden = true
            return
        }
        host.viewController.view.isHidden = !state.hasFullAccess
        host.viewController.view.frame = page.convert(tile.frame, to: self)
    }

    private func scrollToPage(_ page: Int) {
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        scrollView.setContentOffset(CGPoint(x: width * CGFloat(page), y: 0), animated: true)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let pageWidth = max(1, scrollView.bounds.width)
        let page = Int((scrollView.contentOffset.x / pageWidth).rounded())
        if pageControl.currentPage != page {
            pageControl.currentPage = min(pageControl.numberOfPages - 1, max(0, page))
        }
        layoutLinkHost()
    }
}

// MARK: - 磁贴

private final class ToggleTileButton: UIControl {
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let stateLabel = UILabel()
    private var isOn = false
    private var dimmed = false
    private var compact = false
    private var emphasized = false

    override var isHighlighted: Bool {
        didSet { updateColors() }
    }

    var isLinkHighlighted = false {
        didSet {
            if isLinkHighlighted != oldValue { updateColors() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        isAccessibilityElement = true

        iconView.contentMode = .scaleAspectFit
        addSubview(iconView)

        titleLabel.textAlignment = .center
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.8
        addSubview(titleLabel)

        stateLabel.textAlignment = .center
        stateLabel.adjustsFontSizeToFitWidth = true
        stateLabel.minimumScaleFactor = 0.7
        addSubview(stateLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        icon: String,
        title: String,
        subtitle: String,
        isOn: Bool,
        dimmed: Bool,
        compact: Bool,
        emphasized: Bool = false
    ) {
        self.isOn = isOn
        self.dimmed = dimmed
        self.compact = compact
        self.emphasized = emphasized

        let iconPt: CGFloat = compact ? 14 : 17
        iconView.image = UIImage(
            systemName: icon,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: iconPt, weight: .medium))
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: compact ? 11 : 12, weight: .medium)
        stateLabel.text = subtitle
        stateLabel.font = .systemFont(ofSize: compact ? 9 : 10, weight: .regular)

        accessibilityLabel = title
        accessibilityValue = subtitle
        accessibilityTraits = (isOn || emphasized) ? [.button, .selected] : [.button]
        updateColors()
        setNeedsLayout()
    }

    private func updateColors() {
        if isHighlighted || isLinkHighlighted {
            backgroundColor = KeyboardTheme.panelCardPressed
        } else if emphasized {
            backgroundColor = KeyboardTheme.panelAccentFill
        } else {
            backgroundColor = isOn ? KeyboardTheme.panelCardActive : KeyboardTheme.panelCard
        }
        layer.borderWidth = emphasized ? 1.2 : 0
        layer.borderColor = emphasized
            ? KeyboardTheme.panelAccentBorder.resolvedColor(with: traitCollection).cgColor
            : nil

        titleLabel.textColor = emphasized ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
        if (isOn || emphasized) && !dimmed {
            iconView.tintColor = KeyboardTheme.pinnedText
            stateLabel.textColor = KeyboardTheme.pinnedText
        } else {
            iconView.tintColor = KeyboardTheme.secondaryText
            stateLabel.textColor = KeyboardTheme.secondaryText
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let iconSize: CGFloat = compact ? 16 : 20
        let titleH: CGFloat = compact ? 14 : 16
        let stateH: CGFloat = compact ? 11 : 13
        let gap1: CGFloat = compact ? 2 : 4
        let gap2: CGFloat = compact ? 1 : 2
        let total = iconSize + gap1 + titleH + gap2 + stateH
        let top = max(0, floor((bounds.height - total) / 2))

        iconView.frame = CGRect(
            x: floor((bounds.width - iconSize) / 2), y: top, width: iconSize, height: iconSize)
        titleLabel.frame = CGRect(
            x: 4, y: iconView.frame.maxY + gap1, width: max(0, bounds.width - 8), height: titleH)
        stateLabel.frame = CGRect(
            x: 4, y: titleLabel.frame.maxY + gap2, width: max(0, bounds.width - 8), height: stateH)
    }
}
