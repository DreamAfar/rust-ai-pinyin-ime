import UIKit

/// 顶部条之外，还占满整个键盘的「工具面板」：剪贴板、常用语、个人词条管理。
/// 同一时刻只会有一个，所以用单个可选值而不是两个布尔量。
enum KeyboardToolPanel: Equatable {
    case clipboard
    case phrase
    /// 手动添加的个人词条列表（快捷设置「词条管理」进入）
    case userWords
}

/// 键盘的根视图。用普通 UIView 而不是 UIInputView：iOS 18.4–27 上 UIInputView 有引用环，
/// 每次显示 / 收起都会泄漏整棵视图树。
///
/// 从上到下：顶部条（组合态是拼音行 + 候选行，空闲态是工具栏），下面是按键区；
/// 展开候选时网格盖住按键区。
///
/// **每个子视图的 frame 都在父视图 bounds 之内，没有任何一个靠负坐标伸出去。**
/// 以前「展开候选」按钮长在候选栏里、用负 y 的 frame 盖到拼音行上方，为了让它能被点中，
/// 候选栏只好重写 `point(inside:)` 和 `hitTest` —— 那一串命中问题就是从这里长出来的。
/// 现在它只是顶部条最右侧的一个普通列，跟谁都不重叠，也就不需要任何命中重写。
final class KeyboardRootView: UIView, UIInputViewAudioFeedback {
    let toolbar = IdleToolbarView()
    let keyboard = KeyboardView()
    let preview = KeyPreviewView()
    /// 扇形菜单顶部状态胶囊：浮在根视图最上层。组合态的音节栏 / 候选栏在键盘之上，
    /// 胶囊放这里才能像扇形菜单一样悬浮在键盘顶部中央、不被候选文字盖住
    private let arcFanStatus = SpaceArcFanStatusView()
    private var arcFanStatusContent: SpaceArcFanStatusView.Content?

    /// 组合态最右侧的「展开 / 收起候选」按钮，占顶部条整条高度（拼音行 + 候选行），
    /// 所以热区和工具栏的按钮一样大，不需要额外的命中区技巧。
    private let expandButton = UIButton(type: .system)
    /// 展开按钮左侧那条细分隔线（纯装饰）
    private let expandSeparator = UIView()

    /// 音节栏、候选栏、展开候选网格、符号面板、快捷设置面板均按需懒加载：
    /// 冷启动唤起键盘时固定处于空闲态（只显示工具栏 + 字母按键区），首帧不创建任何
    /// UIScrollView / UICollectionView / SwiftUI 视图树。
    private(set) var stripIfLoaded: CompositionStripView?
    private(set) var barIfLoaded: CandidateBarView?
    /// 星语整句候选：词块行与备选浮层。两者都按需懒加载，且只在候选样式切到「整句星语」时出现
    private(set) var novaBarIfLoaded: NovaCandidatePanelView?
    private(set) var novaOverlayIfLoaded: NovaChoiceOverlayView?
    private(set) var gridIfLoaded: CandidateGridView?
    private var novaStyleActive = false
    private(set) var symbolPanelIfLoaded: SymbolPanelView?
    private(set) var settingsPanelIfLoaded: QuickSettingsPanelView?
    private(set) var voicePanelIfLoaded: VoiceInputPanelView?
    private(set) var clipboardPanelIfLoaded: ClipboardPanelView?
    private(set) var phrasePanelIfLoaded: PhrasePanelView?
    private(set) var userWordPanelIfLoaded: UserWordPanelView?
    /// 常用语编辑器：编辑时长在工具栏**上方**（键盘整体长高一截，按键区不缩）
    private(set) var phraseEditorIfLoaded: PhraseEditorBar?
    /// 添加词条录入栏：同样长在工具栏上方，键盘整体长高一截，按键区不缩
    private(set) var userWordEditorIfLoaded: UserWordEditorBar?

    var onCreateStrip: ((CompositionStripView) -> Void)?
    var onCreateBar: ((CandidateBarView) -> Void)?
    var onCreateGrid: ((CandidateGridView) -> Void)?
    var onCreateSymbolPanel: ((SymbolPanelView) -> Void)?
    var onCreateSettingsPanel: ((QuickSettingsPanelView) -> Void)?
    var onCreateVoicePanel: ((VoiceInputPanelView) -> Void)?
    var onCreateClipboardPanel: ((ClipboardPanelView) -> Void)?
    var onCreatePhrasePanel: ((PhrasePanelView) -> Void)?
    var onCreatePhraseEditor: ((PhraseEditorBar) -> Void)?
    var onCreateUserWordPanel: ((UserWordPanelView) -> Void)?
    var onCreateUserWordEditor: ((UserWordEditorBar) -> Void)?

    /// 点了展开 / 收起候选
    var onToggleExpand: (() -> Void)?

    // MARK: - 尺寸

    /// 顶部条左右两端的内缩。按钮不贴屏幕边缘：屏幕边缘是系统手势区，
    /// 落在那一带的触摸会被系统压住判定，轻点容易被吞掉。与工具栏的 `edgeInset` 对齐。
    static let edgeInset: CGFloat = 8
    /// 展开 / 折叠候选按钮的边长：和工具栏按钮一样统一 48×48 正方形热区
    static let expandColumnWidth: CGFloat = 48

    /// 顶部（空闲时的工具栏，打字时的拼音条 + 候选栏）高度固定，按键区拿剩下的全部高度。
    /// 候选行 = 顶部 − 拼音行 − 1：竖屏 56−18−1 = 37（字号 20 的行高约 24，高亮气泡上下各留约 2.5pt），
    /// 横屏 46−15−1 = 30。加高只落在候选行上，按键区高度（四行键）不变。
    static func topHeight(landscape: Bool) -> CGFloat { landscape ? 46 : 56 }
    static func stripHeight(landscape: Bool) -> CGFloat { landscape ? 15 : 18 }

    /// 一行键的高度（含上下行距），和系统键盘一样：竖屏 54，宽 414 以上的大屏手机（Plus、Max）56，横屏 40；
    /// iPhone Duo 展开内屏（951×669 / 669×951）取 52（键高 42pt，总高 258pt，兼顾双手敲击高度与内屏视野）。
    static func rowPitch(landscape: Bool, unfolded: Bool = false, width: CGFloat) -> CGFloat {
        if landscape { return 40 }
        if unfolded { return 52 }
        return width >= 414 ? 56 : 54
    }

    /// 键盘总高度：顶部加四行键。竖屏 272（大屏 280，展开内屏 264），比系统键盘高 14pt 左右，
    /// 多出来的是拼音条和候选行。
    ///
    /// `editorHeight` 是常用语编辑栏的高度：它长在工具栏**上面**，键盘整体往上长一截，
    /// 按键区不缩 —— 打字时键盘自己变矮，手会找不到键。
    static func preferredHeight(
        landscape: Bool, unfolded: Bool = false, width: CGFloat, editorHeight: CGFloat = 0
    ) -> CGFloat {
        editorHeight + topHeight(landscape: landscape)
            + 4 * rowPitch(landscape: landscape, unfolded: unfolded, width: width)
    }

    // MARK: - 懒加载

    var strip: CompositionStripView {
        if let existing = stripIfLoaded { return existing }
        let created = CompositionStripView()
        stripIfLoaded = created
        insertSubview(created, belowSubview: preview)
        onCreateStrip?(created)
        setNeedsLayout()
        return created
    }

    var bar: CandidateBarView {
        if let existing = barIfLoaded { return existing }
        let created = CandidateBarView()
        barIfLoaded = created
        created.setExpanded(isGridExpanded)
        insertSubview(created, belowSubview: preview)
        onCreateBar?(created)
        setNeedsLayout()
        return created
    }

    var novaBar: NovaCandidatePanelView {
        if let existing = novaBarIfLoaded { return existing }
        let created = NovaCandidatePanelView()
        novaBarIfLoaded = created
        insertSubview(created, belowSubview: preview)
        setNeedsLayout()
        return created
    }

    var novaOverlay: NovaChoiceOverlayView {
        if let existing = novaOverlayIfLoaded { return existing }
        let created = NovaChoiceOverlayView()
        novaOverlayIfLoaded = created
        insertSubview(created, belowSubview: preview)
        setNeedsLayout()
        return created
    }

    /// 候选样式切换：经典候选栏与星语词块行互斥。
    /// 这里只记样式，显隐统一交给 `updateVisibility()`：以前这里直接改 `isHidden`，
    /// 空闲态 `isComposing` 值没变时其 didSet 不跑，经典候选栏就残留在工具栏上叠加。
    func setCandidateStyle(_ style: IMESettings.CandidateStyle) {
        let changed = novaStyleActive != (style == .nova)
        novaStyleActive = style == .nova
        if changed {
            updateVisibility()
            // 展开按钮列只在整句模式下让出，切样式要重排候选区宽度
            setNeedsLayout()
        }
    }

    var grid: CandidateGridView {
        if let existing = gridIfLoaded { return existing }
        let created = CandidateGridView()
        gridIfLoaded = created
        insertSubview(created, belowSubview: preview)
        onCreateGrid?(created)
        setNeedsLayout()
        return created
    }

    var symbolPanel: SymbolPanelView {
        if let existing = symbolPanelIfLoaded { return existing }
        let created = SymbolPanelView()
        symbolPanelIfLoaded = created
        insertSubview(created, belowSubview: preview)
        onCreateSymbolPanel?(created)
        setNeedsLayout()
        return created
    }

    var settingsPanel: QuickSettingsPanelView {
        if let existing = settingsPanelIfLoaded { return existing }
        let created = QuickSettingsPanelView()
        settingsPanelIfLoaded = created
        insertSubview(created, belowSubview: preview)
        onCreateSettingsPanel?(created)
        setNeedsLayout()
        return created
    }

    var voicePanel: VoiceInputPanelView {
        if let existing = voicePanelIfLoaded { return existing }
        let created = VoiceInputPanelView()
        voicePanelIfLoaded = created
        insertSubview(created, belowSubview: preview)
        onCreateVoicePanel?(created)
        setNeedsLayout()
        return created
    }

    var clipboardPanel: ClipboardPanelView {
        if let existing = clipboardPanelIfLoaded { return existing }
        let created = ClipboardPanelView()
        clipboardPanelIfLoaded = created
        insertSubview(created, belowSubview: preview)
        onCreateClipboardPanel?(created)
        setNeedsLayout()
        return created
    }

    var phrasePanel: PhrasePanelView {
        if let existing = phrasePanelIfLoaded { return existing }
        let created = PhrasePanelView()
        phrasePanelIfLoaded = created
        insertSubview(created, belowSubview: preview)
        onCreatePhrasePanel?(created)
        setNeedsLayout()
        return created
    }

    var phraseEditor: PhraseEditorBar {
        if let existing = phraseEditorIfLoaded { return existing }
        let created = PhraseEditorBar()
        phraseEditorIfLoaded = created
        insertSubview(created, belowSubview: preview)
        onCreatePhraseEditor?(created)
        setNeedsLayout()
        return created
    }

    var userWordPanel: UserWordPanelView {
        if let existing = userWordPanelIfLoaded { return existing }
        let created = UserWordPanelView()
        userWordPanelIfLoaded = created
        insertSubview(created, belowSubview: preview)
        onCreateUserWordPanel?(created)
        setNeedsLayout()
        return created
    }

    var userWordEditor: UserWordEditorBar {
        if let existing = userWordEditorIfLoaded { return existing }
        let created = UserWordEditorBar()
        userWordEditorIfLoaded = created
        insertSubview(created, belowSubview: preview)
        onCreateUserWordEditor?(created)
        setNeedsLayout()
        return created
    }

    // MARK: - 状态

    /// 撑出键盘高度的隐形视图
    private let heightSpacer = UIView()
    private let heightConstraint: NSLayoutConstraint

    var isComposing = false {
        didSet {
            guard isComposing != oldValue else { return }
            updateVisibility()
            setNeedsLayout()
        }
    }

    var isGridExpanded = false {
        didSet {
            guard isGridExpanded != oldValue else { return }
            barIfLoaded?.setExpanded(isGridExpanded)
            // 展开网格时收起整句备选浮层：它盖在音节行 + 候选行上，和网格里的「全部候选」
            // 同时在屏会留下两层文字，折叠回来那一瞬就表现成候选栏重叠。
            if isGridExpanded { novaOverlayIfLoaded?.close() }
            updateExpandButton()
            updateVisibility()
        }
    }

    var isSettingsExpanded = false {
        didSet {
            guard isSettingsExpanded != oldValue else { return }
            updateVisibility()
            setNeedsLayout()
        }
    }

    var isSymbolPanelVisible = false {
        didSet {
            guard isSymbolPanelVisible != oldValue else { return }
            updateVisibility()
            setNeedsLayout()
        }
    }

    var isVoiceActive = false {
        didSet {
            guard isVoiceActive != oldValue else { return }
            updateVisibility()
            setNeedsLayout()
        }
    }

    /// 当前打开的工具面板（剪贴板 / 常用语）。和符号面板一样占满按键区，所以只能有一个
    var toolPanel: KeyboardToolPanel? {
        didSet {
            guard toolPanel != oldValue else { return }
            updateVisibility()
            setNeedsLayout()
        }
    }

    /// 常用语正在编辑：工具栏上方多一条编辑栏，键盘整体长高，按键区保持原样
    var isEditingPhrase = false {
        didSet {
            guard isEditingPhrase != oldValue else { return }
            updateVisibility()
            setNeedsLayout()
        }
    }

    /// 正在「添加词条」录入栏里编辑：工具栏上方多一条录入栏，键盘整体长高，按键区保持原样
    var isEditingUserWord = false {
        didSet {
            guard isEditingUserWord != oldValue else { return }
            updateVisibility()
            setNeedsLayout()
        }
    }

    /// 当前有没有候选可以展开。没有候选时那颗按钮没有意义，藏起来。
    var isExpandAvailable = false {
        didSet {
            guard isExpandAvailable != oldValue else { return }
            updateVisibility()
        }
    }

    var landscape = false {
        didSet { if landscape != oldValue { setNeedsLayout() } }
    }

    var unfolded = false {
        didSet { if unfolded != oldValue { setNeedsLayout() } }
    }

    // MARK: - 初始化

    override init(frame: CGRect) {
        heightConstraint = heightSpacer.heightAnchor.constraint(
            equalToConstant: Self.preferredHeight(landscape: false, width: frame.width))
        super.init(frame: frame)
        // 背景交给系统，自己不再画一层纯色。
        //
        // iOS 26/27 会在第三方键盘下方补一条约 7pt 的半透明区域（系统用它做键盘与内容的分隔），
        // 我们这块再铺 `KeyboardTheme.background` 就会和那一条拼出两种颜色，接缝一眼可见。
        // 改成透明后按键直接浮在系统键盘背景（模糊）上，和系统原生键盘的观感一致；
        // 候选网格、符号面板、快捷设置面板、语音面板各自仍画自己的底色，不受影响。
        backgroundColor = .clear
        isOpaque = false
        // 多指互不影响：一根手指还压在按键/候选上时，另一根手指点展开按钮也要立刻收到触摸
        isMultipleTouchEnabled = true
        for view in [toolbar, keyboard, expandButton, expandSeparator, preview] as [UIView] {
            addSubview(view)
        }
        keyboard.preview = preview
        // 状态胶囊加在 preview 之后，保证压在所有按键 / 候选层之上；自身不吃触摸
        arcFanStatus.isHidden = true
        addSubview(arcFanStatus)
        keyboard.onArcFanStatusChange = { [weak self] content in
            self?.setArcFanStatus(content)
        }
        addHeightSpacer()

        expandButton.tintColor = KeyboardTheme.keyText
        // 按下即响应：候选栏很矮，等抬手这段时间里手指稍微一动就被判成滑走
        expandButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            KeyboardTrace.noteExpandTap(hidden: self.expandButton.isHidden)
            KeyboardTrace.event("expand.tap",
                                "hidden=\(self.expandButton.isHidden) composing=\(self.isComposing) expanded=\(self.isGridExpanded)")
            self.onToggleExpand?()
        }, for: .touchDown)
        expandSeparator.backgroundColor = KeyboardTheme.separator
        // 纯装饰细线不该吃触摸：落到它上面时交给根视图兜底，按展开按钮处理
        expandSeparator.isUserInteractionEnabled = false
        updateExpandButton()
        updateVisibility()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 键盘高度。iOS 27 不理会挂在根视图自己身上的高度约束（2026-11-12 试过 9 种：优先级 750 / 999 / required，
    /// 不同时机加或改，系统的 UIInputView 做根视图，allowsSelfSizing，高度都停在系统默认的 216 / 224，
    /// 比系统键盘矮约 45pt），却会按子视图的约束算出键盘该多高。仓输入法（和元书同一个开发者）就是让内容的约束
    /// 撑出高度。所以这里挂一个隐形子视图，上下贴住根视图，高度约束挂在它身上。
    /// 优先级 999：系统真要别的高度（比如转屏的过程中）时让系统说了算，不报约束冲突
    private func addHeightSpacer() {
        heightSpacer.isHidden = true
        heightSpacer.isUserInteractionEnabled = false
        heightSpacer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(heightSpacer)
        heightConstraint.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            heightSpacer.topAnchor.constraint(equalTo: topAnchor),
            heightSpacer.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightSpacer.leadingAnchor.constraint(equalTo: leadingAnchor),
            heightSpacer.widthAnchor.constraint(equalToConstant: 0),
            heightConstraint,
        ])
    }

    /// 打开按键音（UIDevice.playInputClick 需要）
    var enableInputClicksWhenVisible: Bool { true }

    // MARK: - 布局

    /// 按横竖屏、折叠展开态和键盘宽度更新想要的高度（控制器在 viewWillLayoutSubviews 里调用）。
    /// 常用语编辑中多算一条编辑栏 —— 编辑栏在工具栏上方，键盘整体长高，按键区保持原高。
    func updateHeight(landscape: Bool, unfolded: Bool = false, width: CGFloat) {
        let height = Self.preferredHeight(
            landscape: landscape,
            unfolded: unfolded,
            width: width,
            editorHeight: activeEditorHeight
        )
        if heightConstraint.constant != height { heightConstraint.constant = height }
    }

    /// 当前长在工具栏上方的编辑栏高度（常用语编辑栏 / 添加词条录入栏，同一时刻最多一条）
    private var activeEditorHeight: CGFloat {
        if showsPhraseEditor { return PhraseEditorBar.height(landscape: landscape) }
        if showsUserWordEditor { return UserWordEditorBar.height(landscape: landscape) }
        return 0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let barInset = (landscape || unfolded) ? max(safeAreaInsets.left, safeAreaInsets.right) : 0
        // 编辑栏（常用语 / 添加词条）长在最上面，顶部条整体下移让位；按键区高度不变（键盘高度已经跟着长了）
        let editorHeight = activeEditorHeight
        let top = editorHeight + Self.topHeight(landscape: landscape)
        let stripHeight = Self.stripHeight(landscape: landscape)
        let width = bounds.width
        // 展开按钮那一列（含右侧内缩和安全区）从候选区里整个让出来：
        // 两者不重叠，就不存在「谁在上谁在下、谁的触摸被谁吃掉」的歧义。
        // 整句星语模式没有展开按钮，候选区占满整宽，能多显示一两个词块。
        let expandColumn = novaStyleActive
            ? Self.edgeInset + barInset
            : Self.expandColumnWidth + Self.edgeInset + barInset
        let contentWidth = max(0, width - expandColumn)

        if editorHeight > 0 {
            let editorFrame = CGRect(x: 0, y: 0, width: width, height: editorHeight)
            phraseEditorIfLoaded?.frame = showsPhraseEditor ? editorFrame : .zero
            userWordEditorIfLoaded?.frame = showsUserWordEditor ? editorFrame : .zero
        } else {
            phraseEditorIfLoaded?.frame = .zero
            userWordEditorIfLoaded?.frame = .zero
        }

        toolbar.frame = CGRect(x: 0, y: editorHeight, width: width, height: Self.topHeight(landscape: landscape))
        toolbar.horizontalInset = barInset

        stripIfLoaded?.frame = CGRect(x: 0, y: editorHeight + 1, width: contentWidth, height: stripHeight)
        stripIfLoaded?.horizontalInset = barInset

        barIfLoaded?.frame = CGRect(
            x: 0,
            y: editorHeight + stripHeight + 1,
            width: contentWidth,
            height: max(0, top - editorHeight - stripHeight - 1)
        )
        barIfLoaded?.horizontalInset = barInset

        // 星语词块行与经典候选栏同框同高；备选浮层盖住音节行 + 候选行，但不改变键盘高度
        let candidateFrame = CGRect(
            x: 0,
            y: editorHeight + stripHeight + 1,
            width: contentWidth,
            height: max(0, top - editorHeight - stripHeight - 1)
        )
        novaBarIfLoaded?.frame = candidateFrame
        novaBarIfLoaded?.horizontalInset = barInset
        novaOverlayIfLoaded?.frame = CGRect(
            x: 0, y: editorHeight, width: contentWidth, height: max(0, top - editorHeight))
        novaOverlayIfLoaded?.horizontalInset = barInset
        // 备选按钮只落在候选行那一条，字号/高度跟 NovaChip 一致，别再铺满整个浮层。
        novaOverlayIfLoaded?.rowHeight = candidateFrame.height

        let expandX = width - barInset - Self.edgeInset - Self.expandColumnWidth
        // 展开 / 折叠按钮也是 48×48 正方形，在顶部条里垂直居中
        let expandSize = Self.expandColumnWidth
        let expandY = editorHeight + (top - editorHeight - expandSize) / 2
        expandButton.frame = CGRect(
            x: expandX, y: expandY, width: expandSize, height: expandSize)
        let hairline = 1 / max(1, traitCollection.displayScale)
        expandSeparator.frame = CGRect(
            x: expandX, y: editorHeight + (top - editorHeight) * 0.25,
            width: hairline, height: (top - editorHeight) * 0.5)

        let keysFrame = CGRect(x: 0, y: top, width: width, height: max(0, bounds.height - top))
        // 扇形菜单的外半径 = 按键区 + 顶部工具栏总高度（不含常用语编辑栏）
        keyboard.overlayTopInset = Self.topHeight(landscape: landscape)
        keyboard.frame = keysFrame
        gridIfLoaded?.frame = keysFrame
        symbolPanelIfLoaded?.frame = isComposing ? keysFrame : bounds
        settingsPanelIfLoaded?.frame = keysFrame
        voicePanelIfLoaded?.frame = keysFrame
        // 剪贴板 / 常用语 / 词条管理只占按键区：工具栏照旧留在上面，两颗键原地点一次就能收起
        clipboardPanelIfLoaded?.frame = keysFrame
        phrasePanelIfLoaded?.frame = keysFrame
        userWordPanelIfLoaded?.frame = keysFrame
        gridIfLoaded?.horizontalInset = barInset
        symbolPanelIfLoaded?.horizontalInset = barInset
        settingsPanelIfLoaded?.horizontalInset = barInset
        voicePanelIfLoaded?.horizontalInset = barInset
        clipboardPanelIfLoaded?.horizontalInset = barInset
        phrasePanelIfLoaded?.horizontalInset = barInset
        userWordPanelIfLoaded?.horizontalInset = barInset
        phraseEditorIfLoaded?.horizontalInset = barInset
        userWordEditorIfLoaded?.horizontalInset = barInset
        if unfolded && !landscape {
            keyboard.horizontalInset = 0
            keyboard.leftSafeInset = safeAreaInsets.left
            keyboard.rightSafeInset = safeAreaInsets.right
        } else {
            keyboard.horizontalInset = barInset
            keyboard.leftSafeInset = safeAreaInsets.left
            keyboard.rightSafeInset = safeAreaInsets.right
        }
        layoutArcFanStatus(editorHeight: editorHeight, width: width, barInset: barInset)
    }

    // MARK: - 扇形菜单状态胶囊

    /// 同步胶囊内容：nil 隐藏。空闲态顺便藏 / 恢复工具栏原本的状态文字，避免两层字叠在一起。
    private func setArcFanStatus(_ content: SpaceArcFanStatusView.Content?) {
        guard content != arcFanStatusContent else { return }
        arcFanStatusContent = content
        arcFanStatus.setContent(content)
        toolbar.setStatusSuppressed(content != nil)
        setNeedsLayout()
    }

    /// 胶囊悬浮位置：
    /// - 空闲态、组合态都固定在键盘顶部条正中（x = 宽度一半，y 在顶部条内垂直居中），
    ///   不随工具栏两侧按钮数量 / 齿轮显隐左右偏移，也不让右侧展开按钮那一列
    /// - 组合态下胶囊仍浮在音节栏 / 候选行之上，不被候选文字盖住
    private func layoutArcFanStatus(editorHeight: CGFloat, width: CGFloat, barInset: CGFloat) {
        guard let content = arcFanStatusContent else { return }
        let band = Self.topHeight(landscape: landscape)
        // 无论工具栏上有没有按钮、是否正在打字，一律钉在键盘顶部条正中
        let centerX = width / 2
        let centerY = editorHeight + band / 2
        let rightReserve = isComposing
            ? Self.expandColumnWidth + Self.edgeInset + barInset
            : Self.edgeInset + barInset
        let maxWidth = max(0, 2 * min(
            centerX - Self.edgeInset - barInset,
            width - rightReserve - centerX))
        let size = SpaceArcFanStatusView.size(for: content, maxWidth: maxWidth)
        arcFanStatus.bounds = CGRect(origin: .zero, size: size)
        arcFanStatus.center = CGPoint(x: centerX, y: centerY)
    }

    private func updateExpandButton() {
        expandButton.setImage(
            KeyboardSymbolCache.image(
                named: isGridExpanded ? "chevron.up" : "chevron.down",
                pointSize: 16,
                weight: .semibold
            ),
            for: .normal
        )
        expandButton.accessibilityLabel = isGridExpanded ? "收起候选" : "展开候选"
    }

    /// 兜底：万一展开按钮没接住自己的触摸（触摸落到了根视图而不是按钮上），按落点再路由一次。
    ///
    /// 落点确实在按钮上时 UIKit 会把触摸直接交给按钮，本方法不会被调用；
    /// `touch.view === self` 再兜一层，避免某些版本里 `UIControl` 把 `touchesBegan` 往上传，
    /// 导致「按下 + 兜底」各触发一次 —— 那样就是展开又立刻收起，看起来还是「点了没反应」。
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard !expandButton.isHidden, let touch = touches.first, touch.view === self else { return }
        guard expandButton.frame.contains(touch.location(in: self)) else { return }
        KeyboardTrace.noteExpandTap(hidden: expandButton.isHidden)
        KeyboardTrace.event("expand.fallback",
                            "hidden=\(expandButton.isHidden) composing=\(isComposing) expanded=\(isGridExpanded)")
        onToggleExpand?()
    }

    // MARK: - 显隐

    /// 常用语编辑栏是不是真的该显示。显隐和布局共用这一个判断 —— 两处各写一遍迟早走偏，
    /// 那样就会出现「编辑栏藏了但按键区还缩着一条」这种空档。
    ///
    /// 不排除「组合态 + 展开候选」：编辑栏在顶部条**上方**，候选网格只占按键区，两者不重叠。
    /// 排除它的话，打字途中点一下展开候选，键盘会先矮一截再长回来，看着像闪了一下。
    private var showsPhraseEditor: Bool {
        isEditingPhrase && toolPanel == .phrase && !isSettingsExpanded && !isSymbolPanelVisible
            && !isVoiceActive
    }

    /// 添加词条录入栏该不该显示：和常用语编辑栏一样长在顶部条上方，不占按键区
    private var showsUserWordEditor: Bool {
        isEditingUserWord && !isSettingsExpanded && !isSymbolPanelVisible && !isVoiceActive
    }

    private func updateVisibility() {
        let showGrid = isComposing && isGridExpanded
        let showVoice = isVoiceActive && !isComposing
        let showSettings = !isComposing && isSettingsExpanded && !showVoice
        let showSymbols = isSymbolPanelVisible && !showSettings && !showGrid && !showVoice
        // 常用语编辑中：面板让位给编辑栏，按键区照常显示字母键。
        // **组合态也照常显示**：打拼音时上面是拼音行 + 候选行，编辑栏在下面继续显示已上屏的部分，
        // 若这里跟着组合态一起藏，每敲一个字母编辑栏就会闪一下，按键区还会上下跳。
        let showEditor = showsPhraseEditor
        let showWordEditor = showsUserWordEditor
        // 工具面板和符号面板互斥：两者都占按键区，同时开只会互相盖住
        let showClipboard = toolPanel == .clipboard && !isComposing && !showVoice && !showSettings
            && !showGrid && !showSymbols
        let showPhrase = toolPanel == .phrase && !isComposing && !isEditingPhrase && !showVoice
            && !showSettings && !showGrid && !showSymbols && !showWordEditor
        let showUserWords = toolPanel == .userWords && !isComposing && !showWordEditor && !showVoice
            && !showSettings && !showGrid && !showSymbols
        // 剪贴板 / 常用语不再让工具栏消失：它们只占按键区，上面那一排原样留着
        toolbar.isHidden = isComposing || showSymbols
        if isComposing {
            _ = strip
            // 组字态按当前候选样式只加载用到的那条候选视图，另一条根本不建
            _ = novaStyleActive ? novaBar : bar
        }
        stripIfLoaded?.isHidden = !isComposing
        // 经典候选栏与星语词块行同框互斥；显隐只在这里定，setCandidateStyle 不再插手
        barIfLoaded?.isHidden = !isComposing || novaStyleActive
        novaBarIfLoaded?.isHidden = !isComposing || !novaStyleActive
        if !isComposing || !novaStyleActive { novaOverlayIfLoaded?.close() }
        // 展开按钮只在组合态、经典候选样式、且真有候选时出现。
        // 整句模式下额外再挡一层：即使 isExpandAvailable 因异步时序残留为 true，也不能冒出来。
        let showExpand = isComposing && isExpandAvailable && !novaStyleActive
        expandButton.isHidden = !showExpand
        expandSeparator.isHidden = !showExpand
        if showGrid { _ = grid }
        if showSymbols { _ = symbolPanel }
        if showSettings { _ = settingsPanel }
        if showVoice { _ = voicePanel }
        if showClipboard { _ = clipboardPanel }
        if showPhrase { _ = phrasePanel }
        if showEditor { _ = phraseEditor }
        if showWordEditor { _ = userWordEditor }
        if showUserWords { _ = userWordPanel }
        gridIfLoaded?.isHidden = !showGrid
        symbolPanelIfLoaded?.isHidden = !showSymbols
        settingsPanelIfLoaded?.isHidden = !showSettings
        voicePanelIfLoaded?.isHidden = !showVoice
        clipboardPanelIfLoaded?.isHidden = !showClipboard
        phrasePanelIfLoaded?.isHidden = !showPhrase
        phraseEditorIfLoaded?.isHidden = !showEditor
        userWordEditorIfLoaded?.isHidden = !showWordEditor
        userWordPanelIfLoaded?.isHidden = !showUserWords
        keyboard.isHidden = showGrid || showSettings || showSymbols || showVoice
            || showClipboard || showPhrase || showUserWords
        if keyboard.isHidden {
            preview.hide()
            // 键盘被面板盖住时别让扇形状态胶囊悬在面板上面
            setArcFanStatus(nil)
        }
    }

    /// 预热重型面板（候选网格的 UICollectionView、快捷设置面板及其 SwiftUI 链接宿主）。
    ///
    /// 它们都是懒创建的。若等到用户点「展开候选 / 快捷设置」时才首次创建，几百毫秒的初始化
    /// 会占住主线程，把紧随其后的第二次点击（收起候选 / 返回）一起延迟、甚至被系统合并掉，
    /// 表现就是「快速点两下，第二下没反应，要点好几次」。这里在键盘出现后的空闲帧先建好并隐藏，
    /// 点击时只剩一次显隐切换，两个方向都能立即响应。
    func prewarmHeavyPanels() {
        if gridIfLoaded == nil {
            _ = grid
        }
        if settingsPanelIfLoaded == nil {
            _ = settingsPanel
        }
        // 刚建出来的视图默认可见，交给统一状态机按当前输入态设回 isHidden。
        updateVisibility()
    }

    /// 内存紧张时释放当前不可见的重型面板（UICollectionView 与 SwiftUI 宿主），降低扩展常驻内存
    func releaseHiddenPanels() {
        if let existing = gridIfLoaded, existing.isHidden {
            existing.removeFromSuperview()
            gridIfLoaded = nil
        }
        if let existing = symbolPanelIfLoaded, existing.isHidden {
            existing.removeFromSuperview()
            symbolPanelIfLoaded = nil
        }
        if let existing = settingsPanelIfLoaded, existing.isHidden {
            existing.removeLinkHosts()
            existing.removeFromSuperview()
            settingsPanelIfLoaded = nil
        }
        if let existing = voicePanelIfLoaded, existing.isHidden {
            existing.removeLinkHost()
            existing.removeFromSuperview()
            voicePanelIfLoaded = nil
        }
        if let existing = clipboardPanelIfLoaded, existing.isHidden {
            existing.removeFromSuperview()
            clipboardPanelIfLoaded = nil
        }
        if let existing = phrasePanelIfLoaded, existing.isHidden {
            existing.removeFromSuperview()
            phrasePanelIfLoaded = nil
        }
        if let existing = phraseEditorIfLoaded, existing.isHidden {
            existing.removeFromSuperview()
            phraseEditorIfLoaded = nil
        }
        if let existing = userWordPanelIfLoaded, existing.isHidden {
            existing.removeFromSuperview()
            userWordPanelIfLoaded = nil
        }
        if let existing = userWordEditorIfLoaded, existing.isHidden {
            existing.removeFromSuperview()
            userWordEditorIfLoaded = nil
        }
    }
}
