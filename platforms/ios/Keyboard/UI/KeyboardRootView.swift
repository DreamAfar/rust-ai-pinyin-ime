import UIKit

/// 键盘的根视图。用普通 UIView 而不是 UIInputView：iOS 18.4–27 上 UIInputView 有引用环，
/// 每次显示 / 收起都会泄漏整棵视图树。
///
/// 从上到下：音节栏 + 候选栏（输入中）或工具条（空闲），下面是按键区；展开候选时网格盖住按键区。
/// 子视图全部手动排布，首帧快；只有决定键盘高度的那个隐形视图用 Auto Layout（见 updateHeight）。
final class KeyboardRootView: UIView, UIInputViewAudioFeedback {
    let toolbar = IdleToolbarView()
    let keyboard = KeyboardView()
    let preview = KeyPreviewView()

    /// 音节栏、候选栏、展开候选网格、符号面板、快捷设置面板均按需懒加载：
    /// 冷启动唤起键盘时固定处于空闲态（只显示工具栏 + 字母按键区），首帧不创建任何 UIScrollView / UICollectionView / SwiftUI 视图树。
    private(set) var stripIfLoaded: CompositionStripView?
    private(set) var barIfLoaded: CandidateBarView?
    private(set) var gridIfLoaded: CandidateGridView?
    private(set) var symbolPanelIfLoaded: SymbolPanelView?
    private(set) var settingsPanelIfLoaded: QuickSettingsPanelView?
    private(set) var voicePanelIfLoaded: VoiceInputPanelView?

    var onCreateStrip: ((CompositionStripView) -> Void)?
    var onCreateBar: ((CandidateBarView) -> Void)?
    var onCreateGrid: ((CandidateGridView) -> Void)?
    var onCreateSymbolPanel: ((SymbolPanelView) -> Void)?
    var onCreateSettingsPanel: ((QuickSettingsPanelView) -> Void)?
    var onCreateVoicePanel: ((VoiceInputPanelView) -> Void)?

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

    /// 撑出键盘高度的隐形视图
    private let heightSpacer = UIView()
    private let heightConstraint: NSLayoutConstraint

    /// 顶部条点击计数器（只观察，不影响任何触摸）
    private let stripTouchCounter = KeyboardStripTouchCounter(target: nil, action: nil)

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
            updateVisibility()
        }
    }

    var isSettingsExpanded = false {
        didSet {
            guard isSettingsExpanded != oldValue else { return }
            updateVisibility()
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

    var landscape = false {
        didSet { if landscape != oldValue { setNeedsLayout() } }
    }

    var unfolded = false {
        didSet { if unfolded != oldValue { setNeedsLayout() } }
    }

    // MARK: - 尺寸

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

    /// 键盘总高度：顶部加四行键。竖屏 272（大屏 280，展开内屏 264），比系统键盘高 14pt 左右，多出来的是拼音条和候选行
    static func preferredHeight(landscape: Bool, unfolded: Bool = false, width: CGFloat) -> CGFloat {
        topHeight(landscape: landscape) + 4 * rowPitch(landscape: landscape, unfolded: unfolded, width: width)
    }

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
        for view in [toolbar, keyboard, preview] as [UIView] {
            addSubview(view)
        }
        keyboard.preview = preview
        addHeightSpacer()
        // 顶部条的点击计数：调试开关打开时才在状态行出读数（见 KeyboardTapDiagnostics）。
        // 计数器只旁观：不取消触摸、不延迟触摸，跟候选格长按、候选栏滚动同时进行
        stripTouchCounter.cancelsTouchesInView = false
        stripTouchCounter.delaysTouchesBegan = false
        stripTouchCounter.delaysTouchesEnded = false
        stripTouchCounter.delegate = self
        stripTouchCounter.onTouchDown = { [weak self] point, touchTime in
            self?.noteStripTouch(at: point, touchTime: touchTime)
        }
        stripTouchCounter.onTouchCancel = {
            KeyboardTapDiagnostics.shared.noteCancel()
        }
        addGestureRecognizer(stripTouchCounter)
        updateVisibility()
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

    /// 按横竖屏、折叠展开态和键盘宽度更新想要的高度（控制器在 viewWillLayoutSubviews 里调用）
    func updateHeight(landscape: Bool, unfolded: Bool = false, width: CGFloat) {
        let height = Self.preferredHeight(landscape: landscape, unfolded: unfolded, width: width)
        if heightConstraint.constant != height { heightConstraint.constant = height }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 打开按键音（UIDevice.playInputClick 需要）
    var enableInputClicksWhenVisible: Bool { true }

    /// 每一次「手指落下」都会先走这里 —— 这是诊断里最外一层的证据。
    ///
    /// 和 `stripTouchCounter`（手势）分工不同：手势只在**触摸派发到本视图**之后才回调，
    /// 而 `hitTest` 是 UIKit 把触摸交给键盘视图树的入口。于是两组读数一比就能分清两种完全
    /// 不同的故障：
    /// - `命6齿轮` + `点2`：触摸六次都打到了齿轮上，是控件没接住（`UIControl` / action 派发）；
    /// - `命2`：触摸压根没进键盘视图，问题在系统 / 宿主那一层，改控件永远改不好。
    ///
    /// 这一项**不跟 `isEnabled` 走**：它就是用来验证「计数本身是不是漏了」的，
    /// 再让一个开关决定它记不记，等于把证据也关掉了。开销只是一次自增。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        // `event == nil` 是布局 / 无障碍探测，不是真手指。
        //
        // **不能按 `touch.phase == .began` 过滤**：`hitTest` 发生在 UIKit 把这根新手指
        // 登记进 `UIEvent` **之前**，那一刻 `allTouches` 里根本没有它，`phase` 过滤永远不成立。
        // d3 就是这么废掉的 —— 三组读数里一个 `命` 都没有，等于埋点自己把自己关了。
        if event != nil {
            // 同一次落指可能被命中两次（键盘扩展是远程视图，系统侧一次、本地一次），
            // 不去重的话 `命` 会是真实点按次数的两倍，读数就没法和「点了几下」对账。
            // 判据用「同一个点 + 40ms 内」：人手不可能在 40ms 内在同一点按两下。
            let now = CACurrentMediaTime()
            let repeated = abs(point.x - lastHitPoint.x) < 0.5
                && abs(point.y - lastHitPoint.y) < 0.5
                && now - lastHitAt < 0.04
            if !repeated {
                lastHitPoint = point
                lastHitAt = now
                KeyboardTapDiagnostics.shared.noteHit(hitTarget(for: hit, at: point))
            }
        }
        return hit
    }

    private var lastHitPoint = CGPoint(x: -1, y: -1)
    private var lastHitAt: CFTimeInterval = 0

    /// 落指命中的是**哪一颗按钮**（不只是「某个按钮」）。
    ///
    /// 用户实测：齿轮（最左）和展开候选（最右）点不动，中间的内存 / 语音正常。
    /// 光记「B = 按钮」分不清「打到了齿轮但没响应」和「打到了别处」，
    /// 这里直接记名字，一次就能对上号。没命中按钮时退回层级码：
    /// `栏` 工具栏本体、`候选栏` 候选栏本体、`键` 按键区、`?` 其它、`-` 没命中
    private func hitTarget(for view: UIView?, at point: CGPoint) -> String {
        guard let view else { return "-" }
        var current: UIView? = view
        while let node = current {
            if node === toolbar {
                if view === toolbar { return "栏" }
                return toolbar.touchTargetName(at: convert(point, to: toolbar)) ?? "?"
            }
            if let bar = barIfLoaded, node === bar {
                return bar.touchTargetName(at: convert(point, to: bar)) ?? "候选栏"
            }
            if node === keyboard { return "键" }
            current = node.superview
        }
        return "?"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let barInset = (landscape || unfolded) ? max(safeAreaInsets.left, safeAreaInsets.right) : 0
        let top = Self.topHeight(landscape: landscape)
        let stripHeight = Self.stripHeight(landscape: landscape)
        let width = bounds.width

        toolbar.frame = CGRect(x: 0, y: 0, width: width, height: top)
        stripIfLoaded?.frame = CGRect(x: 0, y: 1, width: width, height: stripHeight)
        barIfLoaded?.frame = CGRect(x: 0, y: stripHeight + 1, width: width, height: top - stripHeight - 1)
        let keysFrame = CGRect(x: 0, y: top, width: width, height: max(0, bounds.height - top))
        keyboard.frame = keysFrame
        gridIfLoaded?.frame = keysFrame
        symbolPanelIfLoaded?.frame = isComposing ? keysFrame : bounds
        settingsPanelIfLoaded?.frame = keysFrame
        voicePanelIfLoaded?.frame = keysFrame
        toolbar.horizontalInset = barInset
        stripIfLoaded?.horizontalInset = barInset
        barIfLoaded?.horizontalInset = barInset
        // 展开候选按钮的热区要盖住拼音行 + 候选行，告诉候选栏上方还有多高（拼音行 + 1pt 间距）
        barIfLoaded?.topRowExtraHeight = stripHeight + 1
        gridIfLoaded?.horizontalInset = barInset
        symbolPanelIfLoaded?.horizontalInset = barInset
        settingsPanelIfLoaded?.horizontalInset = barInset
        voicePanelIfLoaded?.horizontalInset = barInset
        if unfolded && !landscape {
            keyboard.horizontalInset = 0
            keyboard.leftSafeInset = safeAreaInsets.left
            keyboard.rightSafeInset = safeAreaInsets.right
        } else {
            keyboard.horizontalInset = barInset
            keyboard.leftSafeInset = safeAreaInsets.left
            keyboard.rightSafeInset = safeAreaInsets.right
        }
    }

    /// 顶部条上一根手指落下：换算到工具栏 / 候选栏的坐标系，看它落在哪颗按钮上。
    ///
    /// 先问候选栏：展开 / 收起按钮的热区向上盖住拼音行，`frame` 的 y 是负的，
    /// 用根视图去判断「在不在候选栏里」会把它上半截漏掉。
    private func noteStripTouch(at point: CGPoint, touchTime: CFTimeInterval) {
        guard KeyboardTapDiagnostics.shared.isEnabled else { return }
        var name: String?
        if let bar = barIfLoaded {
            name = bar.touchTargetName(at: convert(point, to: bar))
        }
        if name == nil {
            name = toolbar.touchTargetName(at: convert(point, to: toolbar))
        }
        // 没命中按钮也记（记为「空」）：只记命中的话，「点了 6 下只显示 2 次」分不清是
        // 手指点偏了还是触摸根本没到 —— 前者不用修，后者才是要找的问题
        KeyboardTapDiagnostics.shared.noteTouch(name, at: touchTime)
    }

    private func updateVisibility() {
        let showGrid = isComposing && isGridExpanded
        let showVoice = isVoiceActive && !isComposing
        let showSettings = !isComposing && isSettingsExpanded && !showVoice
        let showSymbols = isSymbolPanelVisible && !showSettings && !showGrid && !showVoice
        toolbar.isHidden = isComposing || showSymbols
        if isComposing {
            _ = strip
            _ = bar
        }
        stripIfLoaded?.isHidden = !isComposing
        barIfLoaded?.isHidden = !isComposing
        if showGrid { _ = grid }
        if showSymbols { _ = symbolPanel }
        if showSettings { _ = settingsPanel }
        if showVoice { _ = voicePanel }
        gridIfLoaded?.isHidden = !showGrid
        symbolPanelIfLoaded?.isHidden = !showSymbols
        settingsPanelIfLoaded?.isHidden = !showSettings
        voicePanelIfLoaded?.isHidden = !showVoice
        keyboard.isHidden = showGrid || showSettings || showSymbols || showVoice
        if keyboard.isHidden { preview.hide() }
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
    }
}

extension KeyboardRootView: UIGestureRecognizerDelegate {
    /// 计数器只是旁观：和候选格长按、候选栏滚动、按键区触摸全部同时进行
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

/// 顶部条按钮的点击诊断：回答「齿轮、展开这些按钮为什么点了像没点」。
///
/// 几个数分开量，因为几类问题的改法完全不同：
/// - **触点**：一根手指落在某颗按钮 `frame` 里的次数（由挂在根视图上的计数手势看，与控件无关）；
/// - **响应**：按钮自己的 `touchDown` 动作真的跑起来的次数 —— 触点多于响应就是
///   「触摸到了、控件没接住」（独占触摸把第二根手指丢了、命中区有洞、控件被禁用）；
/// - **延 / 卡**：手指落下到动作开始执行的间隔（延），以及动作本身占住主线程的时长（卡）。
///   延很大而卡很小，说明事件被排在了别人的重活后面（比如首次创建候选网格 / SwiftUI 面板）；
///   卡很大则是这个动作自己太重，要挪出主线程。
///
/// 只在调试开关（工具栏内存芯片）打开时计数，关掉时热路径上只剩一次布尔判断。
final class KeyboardTapDiagnostics {
    static let shared = KeyboardTapDiagnostics()

    private(set) var touchCount = 0
    private(set) var actionCount = 0
    /// 有多少次落指真的进了键盘视图树（`KeyboardRootView.hitTest` 被调用）。
    ///
    /// 和 `touchCount` 是两层：`touchCount` 数的是「到了某颗按钮框里的触摸」，
    /// 这个数的是「UIKit 把触摸交给键盘视图树」本身。`命` 多而 `点` 少 = 控件没接住；
    /// 两个都少 = 触摸没派发到键盘，改控件改不好。
    private(set) var hitCount = 0
    /// 最近一次落指命中的是哪一颗按钮（`齿轮` / `展开候选` …），
    /// 没命中按钮时是层级码：`栏` 工具栏本体、`候选栏`、`键` 按键区、`?` 其它、`-` 没命中
    private(set) var hitTargetCode = "-"
    /// 落在顶部条上、但没命中任何按钮的触摸（手指点偏、点在状态文字或按钮间隙）。
    ///
    /// 单独计数而不是并进 `touchCount`：只记命中的话，「点了 6 下只显示 2 次」分不清是
    /// 手指点偏了（用户操作）还是触摸被吞了（真要修的问题）。有「空N」就能一眼区分。
    private(set) var blankTouchCount = 0
    /// 触摸被系统取消的次数（`touchesCancelled`）。`touchDown` 回调里同步重排视图，
    /// UIKit 会把这根手指的触摸判成无效 —— 这是「点了没反应」最直接的现场证据。
    private(set) var cancelCount = 0
    private(set) var maxLatencyMs: Double = 0
    private(set) var maxBlockMs: Double = 0

    /// 读数变化时回调：控制器只重设空格键角标，不走整屏 `render()`
    var onChange: (() -> Void)?
    var isEnabled = false {
        didSet { if isEnabled != oldValue, isEnabled { reset() } }
    }

    /// 键盘扩展进程被创建过几次（跨进程累计，存 UserDefaults）。
    ///
    /// 进程被系统回收重启后，本类所有内存计数都会归零。`点1/1` 这种读数因此有两种解释：
    /// 「只有 1 次触摸到了」还是「计数被重启清掉了」。`g` 变大就是重启过。
    var generation = 0

    private static let lifetimeKey = "keyboard.diag.lifetimeTouches"
    private static let generationKey = "keyboard.diag.generation"

    /// 跨进程累计的落指次数（存 UserDefaults，`reset()` 不清）。
    /// 和 `touchCount` 一比就知道有没有被重启清零过：`Σ` 涨而 `点` 不涨 = 中途重启了。
    private(set) var lifetimeTouchCount = UserDefaults.standard.integer(forKey: lifetimeKey)

    /// 进程启动时调用一次：`g` 自增并存盘
    func noteProcessStart() {
        let next = UserDefaults.standard.integer(forKey: Self.generationKey) + 1
        UserDefaults.standard.set(next, forKey: Self.generationKey)
        generation = next
    }

    /// 每颗按钮最近一次手指落下的时刻（算「延」用）；同一颗键再来一次就覆盖。
    ///
    /// 存的是 `UITouch.timestamp`（硬件落指时刻，与 `CACurrentMediaTime()` 同一时钟），
    /// 不是「手势回调里读到的现在」：主线程被占住时事件整段排队，两种时钟差出来的正是
    /// 「手指落下 → 动作执行」里被吞掉的那段时间，这才是「按钮不跟手」要看的数。
    private var touchBeganAt: [String: CFTimeInterval] = [:]

    func reset() {
        touchCount = 0
        actionCount = 0
        hitCount = 0
        hitTargetCode = "-"
        blankTouchCount = 0
        cancelCount = 0
        maxLatencyMs = 0
        maxBlockMs = 0
        touchBeganAt.removeAll()
        onChange?()
    }

    /// 手指落下进入了键盘视图树。**故意不判 `isEnabled`**：这一项是用来验证
    /// 「计数链路本身有没有漏」的，再挂一个开关上去，故障时就没有可信的基准了。
    func noteHit(_ code: String) {
        hitCount += 1
        hitTargetCode = code
        if isEnabled { onChange?() }
    }

    func noteCancel() {
        guard isEnabled else { return }
        cancelCount += 1
        onChange?()
    }

    /// `name == nil` 表示这次触摸没命中任何按钮，只计入「空点」
    func noteTouch(_ name: String?, at touchTime: CFTimeInterval) {
        guard isEnabled else { return }
        guard let name else {
            blankTouchCount += 1
            onChange?()
            return
        }
        touchCount += 1
        touchBeganAt[name] = touchTime
        // 跨进程累计：重启后 `touchCount` 归零，这个数还在，用来分辨
        // 「只到了 1 次」和「计数被重启清掉了」
        lifetimeTouchCount += 1
        UserDefaults.standard.set(lifetimeTouchCount, forKey: Self.lifetimeKey)
        onChange?()
    }

    /// 包住按钮的动作：先记「延」，跑完动作再记「卡」
    func runAction(_ name: String, _ body: () -> Void) {
        guard isEnabled else {
            body()
            return
        }
        let start = CACurrentMediaTime()
        actionCount += 1
        if let began = touchBeganAt.removeValue(forKey: name) {
            // 计数器手势比控件先拿到触摸，正常情况下这段差值是正的；
            // 万一是负的（顺序不如预期），说明这次配对本身不可信，不记
            let latency = (start - began) * 1000
            if latency >= 0 { maxLatencyMs = max(maxLatencyMs, latency) }
        }
        body()
        maxBlockMs = max(maxBlockMs, (CACurrentMediaTime() - start) * 1000)
        onChange?()
    }

    /// 状态行里的那一段：`点2/2·命6齿轮·空3·取消0·延20·卡4`
    ///
    /// - 点 a/b：命中按钮的触摸数 / 真正执行了动作的次数
    /// - 命 N + 哪颗按钮：落指进入键盘视图树的次数 + 最近一次落在哪颗按钮上
    ///   （没命中按钮时是层级码：`栏` / `候选栏` / `键` / `?`）。
    ///   **`命` 比 `点` 多说明触摸到了键盘却没到按钮；`命` 本身也少说明触摸没派发到键盘**
    ///   —— 这两种故障的改法完全不同，必须能一眼分开
    /// - 漏：到了按钮上却没执行（`a - b`）
    /// - 空：落在顶部条上但没命中任何按钮 —— 手指点偏，不是按钮的锅
    /// - 取消：触摸被系统取消（`touchesCancelled`）
    /// - 延 / 卡：落指到动作开始的间隔 / 动作自身耗时（毫秒，单位省略换一个字符的位置）
    var summary: String {
        guard touchCount > 0 || actionCount > 0 || blankTouchCount > 0
            || cancelCount > 0 || hitCount > 0 else {
            return ""
        }
        var text = "点\(touchCount)/\(actionCount)"
        if hitCount > 0 { text += "·命\(hitCount)\(hitTargetCode)" }
        let missed = touchCount - actionCount
        if missed > 0 { text += "·漏\(missed)" }
        if blankTouchCount > 0 { text += "·空\(blankTouchCount)" }
        if cancelCount > 0 { text += "·取消\(cancelCount)" }
        if maxLatencyMs >= 1 { text += "·延\(Int(maxLatencyMs.rounded()))" }
        if maxBlockMs >= 1 { text += "·卡\(Int(maxBlockMs.rounded()))" }
        return text
    }
}

/// 只记「哪根手指落在了哪里」的观察手势：从不识别、不取消、不延迟，纯粹给
/// `KeyboardTapDiagnostics` 供触点计数。留在 `.possible` 不置失败，是为了让同一时刻
/// 落下的每一根手指都还能报到（判失败后 UIKit 就不再给它后续触摸了）。
///
/// 不重写 `init(target:action:)`：子类一旦自定义初始化器，就要连带满足父类那几个
/// （`init(coder:)` 之类）的继承规则，为省两行属性赋值不值得冒这个编译风险。
/// `cancelsTouchesInView` / `delaysTouches*` 由持有方在 `KeyboardRootView` 里设。
final class KeyboardStripTouchCounter: UIGestureRecognizer {
    /// 落指位置（手势 view 坐标系）+ 硬件落指时刻（`UITouch.timestamp`）
    var onTouchDown: ((CGPoint, CFTimeInterval) -> Void)?
    /// 触摸被系统取消（没走到 `touchesEnded`）。`touchDown` 回调里同步重排视图会让 UIKit
    /// 判定这根手指的触摸失效 —— 记下来才能区分「点了没反应」是被取消还是压根没派发。
    var onTouchCancel: (() -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let view else { return }
        for touch in touches {
            onTouchDown?(touch.location(in: view), touch.timestamp)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        for _ in touches { onTouchCancel?() }
    }
}
