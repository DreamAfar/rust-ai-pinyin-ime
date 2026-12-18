import UIKit

protocol KeyboardViewDelegate: AnyObject {
    /// 键被触发（字母、字符、空格等在抬手时；上档、退格在按下时；退格按住会反复触发）
    func keyboardView(_ keyboardView: KeyboardView, didTrigger action: KeyAction)
    /// 空格弧滑扇形菜单：抬手落在某一格，执行该格绑定的动作
    func keyboardView(_ keyboardView: KeyboardView, didSelectArcFanAction action: IMESettings.SwipeAction)
    /// 扇形菜单高亮格变化（换格才振一次）
    func keyboardViewDidChangeArcFanCell(_ keyboardView: KeyboardView)
    /// 扇形候选态：高亮到某一格（0..9），控制器据此把该备选实时预览到整句上
    func keyboardView(_ keyboardView: KeyboardView, didHighlightArcFanChoice slot: Int)
    /// 扇形候选态：抬手落在某一格（0..9），控制器据此真正替换焦点块
    func keyboardView(_ keyboardView: KeyboardView, didSelectArcFanChoice slot: Int)
    /// 扇形候选态：抬手落在空格/扇环外，取消替换并还原预览
    func keyboardViewDidCancelArcFanChoice(_ keyboardView: KeyboardView)
    /// 有键被按下（用于按键音、触感）
    func keyboardViewDidTouchDownKey(_ keyboardView: KeyboardView)
    /// 长按空格进入 / 退出触控板光标控制模式
    func keyboardView(_ keyboardView: KeyboardView, didChangeTrackpadActive active: Bool)
    /// 触控板滑动产生的光标步进（负值向左，正值向右）
    func keyboardView(_ keyboardView: KeyboardView, didMoveCursorBy offset: Int)
    /// 删除键按住横向滑动：正数还原（右滑）、负数删除（左滑），单位是字符
    func keyboardView(_ keyboardView: KeyboardView, didSlideDelete steps: Int)
    /// 刚进入横向滑动删除（触感提示用）
    func keyboardViewDidBeginDeleteSlide(_ keyboardView: KeyboardView)
    /// 删除键上滑：清空拼音组合与输入框内容
    func keyboardViewDidRequestClearAll(_ keyboardView: KeyboardView)
    /// 删除键下滑：撤销刚才删除 / 清空的内容
    func keyboardViewDidRequestUndoAll(_ keyboardView: KeyboardView)
    /// 删除手势结束（抬手），据此结束撤销批次
    func keyboardViewDidEndDeleteSession(_ keyboardView: KeyboardView)
}

extension KeyboardViewDelegate {
    func keyboardView(_ keyboardView: KeyboardView, didSelectArcFanAction action: IMESettings.SwipeAction) {}
    func keyboardViewDidChangeArcFanCell(_ keyboardView: KeyboardView) {}
    func keyboardView(_ keyboardView: KeyboardView, didHighlightArcFanChoice slot: Int) {}
    func keyboardView(_ keyboardView: KeyboardView, didSelectArcFanChoice slot: Int) {}
    func keyboardViewDidCancelArcFanChoice(_ keyboardView: KeyboardView) {}
    func keyboardView(_ keyboardView: KeyboardView, didChangeTrackpadActive active: Bool) {}
    func keyboardView(_ keyboardView: KeyboardView, didMoveCursorBy offset: Int) {}
    func keyboardView(_ keyboardView: KeyboardView, didSlideDelete steps: Int) {}
    func keyboardViewDidBeginDeleteSlide(_ keyboardView: KeyboardView) {}
    func keyboardViewDidRequestClearAll(_ keyboardView: KeyboardView) {}
    func keyboardViewDidRequestUndoAll(_ keyboardView: KeyboardView) {}
    func keyboardViewDidEndDeleteSession(_ keyboardView: KeyboardView) {}
}

/// 按键区。所有键是一组复用的 KeyView，排布由 KeyboardGeometry 计算，触摸在这里统一处理：
/// 支持多指连打（第二指按下时第一指的字立即生效）、在字母键间滑动换键、退格长按连删、长按空格移动光标。
final class KeyboardView: UIView {
    struct Config: Equatable {
        var page: KeyboardPage = .letters
        var chineseMode = true
        var shift: ShiftState.Mode = .off
        var returnTitle = "换行"
        var returnProminent = false
        var showsGlobe = false
        var landscape = false
        var split = false
        var isComposing = false
        /// 按住按键时是否在键上方弹出放大气泡（设置里的「按键气泡」）
        var showsKeyPreview = true
        /// 空格键右上角角标：当前输入方案（中英文模式下都可给，nil 表示不显示）
        var schemeBadge: String? = nil
        /// 空格键左上角角标：当前生效的 AI 模型短名（Qwen / GPT-2 / Lite）；AI 关闭或未加载成功时不显示
        var modelBadge: String? = nil
        /// 空格键左下角角标：调试读数（解码/上文耗时），仅调试开关打开时非 nil
        var diagnosticBadge: String? = nil
        /// 空格键右下角角标：键盘内存占用（如「34/77MB」），仅调试开关打开时非 nil。
        /// 以前这个读数挂在工具栏状态行上，打字时候选栏一出现就被盖住了，而空格键始终可见
        var memoryBadge: String? = nil
        /// 字母键上划 / 下划绑哪套动作（设置里的「按键与手势」）
        var swipes = KeyboardLayout.Swipes()
        /// 空格弧形上滑的扇形菜单是否启用
        var arcFanEnabled = false
        /// 扇形两圈十格各绑什么动作（内圈五格在前）
        var arcFanActions: [IMESettings.SwipeAction] = []
    /// 扇形格子底色不透明度 0–1
    var arcFanBackgroundAlpha: CGFloat = 0.8
    /// 扇形候选态：非空时十格显示焦点块的备选文字（而非动作表），最多 10 个。
    /// 由控制器在有焦点块且候选样式为整句星语时填入；空表示普通动作菜单。
    var arcFanTitles: [String] = []
}

    weak var delegate: KeyboardViewDelegate?
    /// 放大气泡，由外层视图持有（要画到候选栏上面去）
    weak var preview: KeyPreviewView?
    /// 横屏时左右让出安全区
    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }
    /// 折叠屏展开态支持左右不对称安全区（如单侧屏下镜头或侧栏）
    var leftSafeInset: CGFloat = 0 {
        didSet { if leftSafeInset != oldValue { setNeedsLayout() } }
    }
    var rightSafeInset: CGFloat = 0 {
        didSet { if rightSafeInset != oldValue { setNeedsLayout() } }
    }
    /// 按键区上方的顶部工具栏高度（空闲时工具栏 / 打字时拼音条 + 候选行），不含常用语编辑栏。
    /// 由根视图同步；扇形菜单的外半径 = 按键区高度 + 这一截，遮罩与扇环也要铺到工具栏顶边。
    var overlayTopInset: CGFloat = 0 {
        didSet { if overlayTopInset != oldValue { setNeedsLayout() } }
    }

    private(set) var config = Config()
    private(set) var isConfigured = false
    /// 空格弧滑是否正在展开。弧滑期间冻结候选态标题，避免异步重绘把候选换成动作。
    var isArcFanActive: Bool { arcFanGeometry != nil }
    private var rows: [[KeySpec]] = []
    private var splitRows: [SplitRowSpec] = []
    private var specs: [KeySpec] = []
    private var keyViews: [KeyView] = []
    private var keyFrames: [KeyboardGeometry.KeyFrame] = []
    private let leftBankPlate = UIView()
    private let rightBankPlate = UIView()
    /// 覆盖在地球键上的原生透明 UIButton，直接绑定 `UIInputViewController.handleInputModeList(from:with:)`（`.allTouchEvents`）：
    /// UIKit 内部按 `event.touches(for: view)` 追踪按压并以该 view 的 frame 锚定输入法切换弹窗，
    /// 必须是实际接收触摸的控件（不能是 `isUserInteractionEnabled = false` 的 KeyView，也不能是整块 KeyboardView）。
    let globeButton: UIButton = {
        let button = UIButton(type: .custom)
        button.backgroundColor = .clear
        button.isHidden = true
        button.isExclusiveTouch = true
        button.accessibilityLabel = "切换输入法"
        button.accessibilityTraits = .keyboardKey
        return button
    }()

    private var touchTracker = KeyboardTouchTracker()
    private var repeatTimer: Timer?
    private var spaceTrackpadTimer: Timer?
    private(set) var isTrackpadActive = false

    /// 空格弧滑扇形菜单：遮罩与扇环都不吃触摸（手势由 touches* 统一处理），
    /// 铺到整个键盘（按键区 + 顶部工具栏），外半径才能扫到键盘顶边。
    private let arcFanDim = SpaceArcFanMenuView.makeDimView()
    private lazy var arcFanMenu = SpaceArcFanMenuView()
    /// 本次弧滑的几何（起手时算一次，横屏圆心按起手点定），命中与绘制共用
    private var arcFanGeometry: SpaceArcFanGeometry?
    private var arcFanSide: SpaceArcFanSide?
    private var arcFanHighlight: SpaceArcFanCell?
    /// 扇形菜单顶部状态胶囊的内容变化（nil 隐藏）。由根视图接到最上层的浮层胶囊上
    /// （组合态音节栏 / 候选栏排在键盘之上，胶囊不能放在 KeyboardView 里）
    var onArcFanStatusChange: ((SpaceArcFanStatusView.Content?) -> Void)?

    static let repeatDelay: TimeInterval = 0.45
    static let repeatInterval: TimeInterval = 0.08
    static let spaceTrackpadDelay: TimeInterval = 0.35
    static let composingTrackpadStepWidth: CGFloat = 24

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        for plate in [leftBankPlate, rightBankPlate] {
            plate.isUserInteractionEnabled = false
            plate.isHidden = true
            plate.backgroundColor = KeyboardTheme.splitBankPlate
            plate.layer.cornerRadius = 13
            plate.layer.cornerCurve = .continuous
            addSubview(plate)
        }
        globeButton.addTarget(self, action: #selector(globeButtonTouchDown), for: .touchDown)
        globeButton.addTarget(self, action: #selector(globeButtonTouchEnter), for: .touchDragEnter)
        globeButton.addTarget(self, action: #selector(globeButtonTouchEnd),
                              for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        addSubview(globeButton)
        for view in [arcFanDim, arcFanMenu] {
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 只更新空格键右下角的内存读数。每秒刷一次，走这里就不必让 `apply` 把四十几个键面重配一遍
    func setMemoryBadge(_ text: String?) {
        guard config.memoryBadge != text else { return }
        config.memoryBadge = text
        var spaceOrdinal = 0
        for (i, spec) in specs.enumerated() where spec.action == .space {
            // 分离键盘有两个空格键，角标只挂在左边那个
            if config.split && spaceOrdinal > 0 { break }
            spaceOrdinal += 1
            keyViews[i].setTrailingBottomBadge(text)
        }
    }

    /// 候选态十格标题更新：点开某个词块时同步扇形菜单，不重建按键区。
    func setArcFanTitles(_ titles: [String]) {
        guard config.arcFanTitles != titles else { return }
        config.arcFanTitles = titles
        touchTracker.arcFanEnabled = config.arcFanEnabled
            && max(config.arcFanActions.count, config.arcFanTitles.count) == 10
    }

    func apply(_ newConfig: Config, force: Bool = false) {
        let forceBuild = force || !isConfigured
        var effective = newConfig
        // 弧滑过程中收到的异步重绘（AI 结果、内存读数等）不能把候选标题清空；
        // 保留旧标题直到松手，否则扇形菜单会中途变回动作表。
        if isArcFanActive, effective.arcFanTitles.isEmpty, !config.arcFanTitles.isEmpty {
            effective.arcFanTitles = config.arcFanTitles
        }
        guard forceBuild || effective != config else { return }
        let rowsChanged = forceBuild
            || effective.page != config.page
            || effective.showsGlobe != config.showsGlobe
            || effective.split != config.split
            || effective.swipes != config.swipes
            || (effective.page != .letters && effective.chineseMode != config.chineseMode)
        isConfigured = true
        config = effective
        if !effective.showsKeyPreview {
            preview?.hide()
        }
        touchTracker.trackpadStepWidth = effective.isComposing
            ? Self.composingTrackpadStepWidth
            : KeyboardTouchTracker.defaultTrackpadStepWidth
        // 空格弧滑：开关、判向位移（键盘高度的 20%）都随设置与布局走
        // 候选态十格用备选标题，动作态十格用动作表；各自满十格才允许弹菜单
        touchTracker.arcFanEnabled = effective.arcFanEnabled
            && max(effective.arcFanActions.count, effective.arcFanTitles.count) == 10
        touchTracker.arcFanActivationDistance = max(20, bounds.height * 0.2)
        if rowsChanged {
            cancelAllTouches()
            if newConfig.split {
                rows = []
                splitRows = KeyboardLayout.splitRows(for: newConfig.page, chineseMode: newConfig.chineseMode,
                                                     showsGlobe: newConfig.showsGlobe,
                                                     swipes: newConfig.swipes)
                specs = splitRows.flatMap { $0.left + $0.right }
            } else {
                splitRows = []
                rows = KeyboardLayout.rows(for: newConfig.page, chineseMode: newConfig.chineseMode,
                                           showsGlobe: newConfig.showsGlobe,
                                           swipes: newConfig.swipes)
                specs = rows.flatMap { $0 }
            }
            while keyViews.count < specs.count {
                let view = KeyView()
                addSubview(view)
                keyViews.append(view)
            }
            for (i, view) in keyViews.enumerated() { view.isHidden = i >= specs.count }
            setNeedsLayout()
        }
        var spaceOrdinal = 0
        for (i, spec) in specs.enumerated() {
            var face = face(for: spec)
            if spec.action == .space, !newConfig.split || spaceOrdinal == 0 {
                // 分离键盘有两个空格键，角标只挂在左边那个
                face.cornerBadge = newConfig.schemeBadge
                face.topLeadingBadge = newConfig.modelBadge
                face.bottomCornerBadge = newConfig.diagnosticBadge
                face.trailingBottomBadge = newConfig.memoryBadge
            }
            keyViews[i].configure(face,
                                  accessibilityLabel: accessibilityTitle(for: spec),
                                  accessibilityHint: accessibilityHint(for: spec))
            // 地球键的无障碍与触摸统一由覆盖其上的原生 globeButton 承担，避免重复朗读/命中
            keyViews[i].isAccessibilityElement = (spec.action != .globe)
            if newConfig.split, spec.action == .space {
                keyViews[i].accessibilityIdentifier = spaceOrdinal == 0 ? "spaceLeft" : "spaceRight"
                spaceOrdinal += 1
            } else {
                keyViews[i].accessibilityIdentifier = nil
            }
        }
        if !specs.contains(where: { $0.action == .globe }) {
            globeButton.isHidden = true
            globeButton.frame = .zero
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 键盘高度变了（转屏 / 展开）就同步弧滑判向位移
        touchTracker.arcFanActivationDistance = max(20, bounds.height * 0.2)
        // 扇形遮罩 / 扇环向上铺到整个键盘（含顶部工具栏）：坐标沿用按键区坐标系，
        // bounds 顶部扩到 -overlayTopInset，圆心仍在按键区底角，外半径随之覆盖到键盘顶边。
        let overlayTop = max(0, overlayTopInset)
        let overlayWidth = bounds.width
        let overlayHeight = bounds.height + overlayTop
        for view in [arcFanDim, arcFanMenu] {
            view.bounds = CGRect(x: 0, y: -overlayTop, width: overlayWidth, height: overlayHeight)
            view.center = CGPoint(x: overlayWidth / 2, y: (bounds.height - overlayTop) / 2)
        }
        if config.split {
            let rowCount = max(1, splitRows.count)
            var metrics = KeyboardGeometry.SplitMetrics()
            metrics.leftSafeInset = max(horizontalInset, leftSafeInset)
            metrics.rightSafeInset = max(horizontalInset, rightSafeInset)
            metrics.rowGap = max(4, (bounds.height / CGFloat(rowCount) * 0.19).rounded())
            let result = KeyboardGeometry.layoutSplit(rows: splitRows, in: bounds, metrics: metrics)
            leftBankPlate.isHidden = false
            rightBankPlate.isHidden = false
            leftBankPlate.frame = result.leftBankFrame
            rightBankPlate.frame = result.rightBankFrame
            keyFrames = result.frames
        } else {
            leftBankPlate.isHidden = true
            rightBankPlate.isHidden = true
            var metrics: KeyboardGeometry.Metrics = config.landscape ? .landscape : .portrait
            metrics.sideInset += horizontalInset
            // 行距随系统给的高度走：键高约占行高的八成
            if !rows.isEmpty {
                metrics.rowGap = max(4, (bounds.height / CGFloat(rows.count) * 0.2).rounded())
            }
            keyFrames = KeyboardGeometry.layout(rows: rows, in: bounds, metrics: metrics)
        }
        touchTracker.specs = specs
        touchTracker.frames = keyFrames
        for (i, frame) in keyFrames.enumerated() where i < keyViews.count {
            keyViews[i].frame = frame.frame
        }
        if let globeIndex = specs.firstIndex(where: { $0.action == .globe }),
           globeIndex < keyFrames.count {
            globeButton.isHidden = false
            globeButton.frame = keyFrames[globeIndex].touchFrame
            bringSubviewToFront(globeButton)
        } else {
            globeButton.isHidden = true
            globeButton.frame = .zero
        }
    }

    /// 返回当前地球键对应的原生按钮视图（供 `handleInputModeList(from:with:)` 接收触摸并锚定输入法切换弹窗）
    func globeKeyView() -> UIView? {
        globeButton.isHidden ? nil : globeButton
    }

    private func setGlobePressed(_ pressed: Bool) {
        if let globeIndex = specs.firstIndex(where: { $0.action == .globe }),
           globeIndex < keyViews.count {
            keyViews[globeIndex].isPressed = pressed
        }
    }

    @objc private func globeButtonTouchDown() {
        setGlobePressed(true)
        delegate?.keyboardViewDidTouchDownKey(self)
    }

    @objc private func globeButtonTouchEnter() {
        setGlobePressed(true)
    }

    @objc private func globeButtonTouchEnd() {
        setGlobePressed(false)
    }

    // MARK: - 键面

    private func subLabelTitle(for action: KeyAction) -> String? {
        switch action {
        case .letter(let c): return String(c)
        case .symbol(let s): return PunctuationMap.subLabel(for: s, chineseMode: config.chineseMode)
        case .literal(let s): return s
        // 全局划动动作（退格 / 换行 / 剪贴板…）用小字标在键帽上，让用户知道划下去会发生什么
        default: return action.shortLabel
        }
    }

    private func face(for spec: KeySpec) -> KeyView.Face {
        let small: CGFloat = config.landscape ? 13 : 16
        let large: CGFloat = config.landscape ? 18 : 23
        let sub: CGFloat = config.landscape ? 9 : 10.5
        let icon: CGFloat = config.landscape ? 15 : 18
        let upTitle = spec.swipeUpAction.flatMap { subLabelTitle(for: $0) }
        // 两个方向绑的是同一套动作时只在上边标一次：同一个符号上下各标一遍只会更乱
        let downTitle: String? = spec.swipeDownAction == spec.swipeUpAction
            ? nil
            : spec.swipeDownAction.flatMap { subLabelTitle(for: $0) }
        var face = KeyView.Face(title: nil, subTitle: upTitle, bottomSubTitle: downTitle,
                                symbolName: nil,
                                fontSize: small, subFontSize: sub, isFunction: spec.isFunctionKey)
        face.cornerBadgeFontSize = config.landscape ? 8.5 : 9.5
        let hasSwipeHint = spec.hasSwipeAction
        switch spec.action {
        case .letter(let c):
            face.title = config.shift == .off ? String(c) : c.uppercased()
            face.fontSize = hasSwipeHint ? (config.landscape ? 16 : 22) : large
        case .symbol(let s):
            let text = PunctuationMap.label(for: s, chineseMode: config.chineseMode)
            face.title = text
            if text.count > 1 {
                face.fontSize = small + 2
            } else {
                face.fontSize = hasSwipeHint ? (config.landscape ? 16 : 20) : large - 1
            }
        case .literal(let s):
            face.title = s
            face.fontSize = s.count > 1 ? small + 2 : large - 1
        case .shift:
            switch config.shift {
            case .off: face.symbolName = "shift"
            case .once: face.symbolName = "shift.fill"
            case .locked: face.symbolName = "capslock.fill"
            }
            face.fontSize = icon
            face.isOn = config.shift != .off
        case .backspace:
            face.symbolName = "delete.left"
            face.fontSize = icon
        case .globe:
            face.symbolName = "globe"
            face.fontSize = icon
        case .space:
            if KeyboardSymbolCache.hasSpaceSymbol {
                face.symbolName = "space"
                face.fontSize = icon
            } else {
                face.title = config.chineseMode ? "空格" : "space"
            }
        case .returnKey:
            face.title = config.returnTitle
            face.isProminent = config.returnProminent
        case .toggleLanguage:
            face.title = config.chineseMode ? "中" : "En"
            face.badgeSuffix = config.chineseMode ? "/En" : "/中"
            face.fontSize = config.landscape ? 13 : 15
            face.subFontSize = config.landscape ? 8.5 : 9.5
        case .page(let page):
            switch page {
            case .letters: face.title = config.chineseMode ? "拼音" : "ABC"
            case .numbers: face.title = "123"
            case .symbols: face.title = config.chineseMode ? "符号" : "#+="
            }
        case .newline, .commitFirstCandidate, .clearComposition, .selectAll, .copy, .cut, .paste,
             .voiceInput, .phrases, .clipboard, .quickSettings:
            // 这些动作正常只出现在划动上，不会成为某个键的主动作。
            // 万一以后有人把它放上键面，也得画得出来，别变成空白键
            face.title = spec.action.shortLabel
            face.fontSize = small + 2
        }
        return face
    }

    private func accessibilityTitle(for spec: KeySpec) -> String {
        switch spec.action {
        case .letter(let c): return String(c)
        case .symbol(let s): return PunctuationMap.label(for: s, chineseMode: config.chineseMode)
        case .literal(let s): return s
        case .shift: return "上档"
        case .backspace: return "删除"
        case .globe: return "切换输入法"
        case .space: return "空格"
        case .returnKey: return config.returnTitle
        case .toggleLanguage: return config.chineseMode ? "中文，点按切换到英文" : "英文，点按切换到中文"
        case .page(let page):
            switch page {
            case .letters: return "字母"
            case .numbers: return "数字"
            case .symbols: return "符号"
            }
        case .newline, .commitFirstCandidate, .clearComposition, .selectAll, .copy, .cut, .paste,
             .voiceInput, .phrases, .clipboard, .quickSettings:
            return spec.action.shortLabel ?? ""
        }
    }

    private func accessibilityHint(for spec: KeySpec) -> String? {
        if spec.action == .backspace {
            return "按住左右滑动连续删除，右滑恢复，上滑清空，下滑撤销"
        }
        var hints: [String] = []
        if let up = spec.swipeUpAction, let text = actionTitle(for: up) {
            hints.append("上划输入 \(text)")
        }
        if let down = spec.swipeDownAction, let text = actionTitle(for: down) {
            hints.append("下划输入 \(text)")
        }
        return hints.isEmpty ? nil : hints.joined(separator: "，")
    }

    /// 键面上或上划对应的显示文字（给放大气泡用）
    private func actionTitle(for action: KeyAction) -> String? {
        switch action {
        case .letter(let c): return config.shift == .off ? String(c) : c.uppercased()
        case .symbol(let s): return PunctuationMap.label(for: s, chineseMode: config.chineseMode)
        case .literal(let s): return s
        default: return action.shortLabel
        }
    }

    // MARK: - 触摸

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            applyOutcome(touchTracker.begin(id: ObjectIdentifier(touch), at: touch.location(in: self)), event: event)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            applyOutcome(touchTracker.move(id: ObjectIdentifier(touch),
                                           to: touch.location(in: self),
                                           at: touch.timestamp),
                         event: event)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            applyOutcome(touchTracker.end(id: ObjectIdentifier(touch), trigger: true), event: event)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            applyOutcome(touchTracker.end(id: ObjectIdentifier(touch), trigger: false), event: event)
        }
    }

    private func applyOutcome(_ outcome: KeyboardTouchTracker.Outcome, event: UIEvent?) {
        if outcome.didTouchDown {
            delegate?.keyboardViewDidTouchDownKey(self)
        }
        if outcome.startBackspaceRepeat {
            startRepeating()
        }
        if outcome.stopBackspaceRepeat {
            stopRepeating()
        }
        if outcome.startSpaceTrackpad {
            startSpaceTrackpadTimer()
        }
        if outcome.cancelSpaceTrackpad {
            stopSpaceTrackpadTimer()
        }
        if outcome.trackpadActivated {
            setTrackpadActive(true)
        }
        if outcome.trackpadCursorDelta != 0 {
            delegate?.keyboardView(self, didMoveCursorBy: outcome.trackpadCursorDelta)
        }
        if outcome.trackpadEnded {
            setTrackpadActive(false)
        }
        if outcome.deleteSlideBegan {
            delegate?.keyboardViewDidBeginDeleteSlide(self)
        }
        if outcome.deleteSteps != 0 {
            delegate?.keyboardView(self, didSlideDelete: outcome.deleteSteps)
        }
        if outcome.clearAll {
            delegate?.keyboardViewDidRequestClearAll(self)
        }
        if outcome.undoAll {
            delegate?.keyboardViewDidRequestUndoAll(self)
        }
        if outcome.deleteSessionEnded {
            delegate?.keyboardViewDidEndDeleteSession(self)
        }
        applyArcFan(outcome)
        for action in outcome.triggered {
            delegate?.keyboardView(self, didTrigger: action)
        }
        syncPressedStates()
        if let p = outcome.preview {
            showPreview(for: p.keyIndex, action: p.action)
        } else if outcome.hidePreview {
            preview?.hide()
        }
    }

    // MARK: - 空格弧滑扇形菜单

    /// 处理 TouchTracker 上报的弧滑事件：确认方向时弹菜单、移动时高亮命中格、抬手时执行动作。
    private func applyArcFan(_ outcome: KeyboardTouchTracker.Outcome) {
        let activated = outcome.arcFanActivatedSide != nil
        if let side = outcome.arcFanActivatedSide,
           let start = outcome.arcFanStart,
           let geometry = SpaceArcFanGeometry.make(
            viewWidth: bounds.width, viewHeight: bounds.height,
            topInset: overlayTopInset, start: start) {
            arcFanGeometry = geometry
            arcFanSide = side
            arcFanHighlight = nil
            arcFanDim.isHidden = false
            arcFanMenu.isHidden = false
            bringSubviewToFront(arcFanDim)
            bringSubviewToFront(arcFanMenu)
            redrawArcFan()
        }
        guard let side = outcome.arcFanActiveSide ?? outcome.arcFanEndedSide,
              let geometry = arcFanGeometry else {
            if outcome.arcFanEndedSide != nil {
                hideArcFan()
            } else if activated {
                notifyArcFanStatus()
            }
            return
        }
        let point = outcome.arcFanPoint ?? .zero
        let cell = SpaceArcFanLayout.cell(at: point, side: side, geometry: geometry)
        let choiceMode = !config.arcFanTitles.isEmpty
        if outcome.arcFanEndedSide != nil {
            if let cell = cell {
                let slot = cell.ring * SpaceArcFanLayout.cellsPerRing + cell.index
                if choiceMode {
                    if slot < config.arcFanTitles.count {
                        delegate?.keyboardView(self, didSelectArcFanChoice: slot)
                    } else {
                        delegate?.keyboardViewDidCancelArcFanChoice(self)
                    }
                } else if slot < config.arcFanActions.count {
                    delegate?.keyboardView(self, didSelectArcFanAction: config.arcFanActions[slot])
                }
            } else if choiceMode {
                delegate?.keyboardViewDidCancelArcFanChoice(self)
            }
            hideArcFan()
            return
        }
        // 换格才振一次：同一格内移动不重复反馈
        if cell != arcFanHighlight {
            arcFanHighlight = cell
            if cell != nil {
                delegate?.keyboardViewDidChangeArcFanCell(self)
                if choiceMode {
                    let slot = cell!.ring * SpaceArcFanLayout.cellsPerRing + cell!.index
                    if slot < config.arcFanTitles.count {
                        delegate?.keyboardView(self, didHighlightArcFanChoice: slot)
                    }
                }
            } else if choiceMode {
                delegate?.keyboardViewDidCancelArcFanChoice(self)
            }
        }
        arcFanMenu.highlight(cell)
        notifyArcFanStatus()
    }

    /// 把当前高亮格同步给顶部状态胶囊：命中给动作短名（与扇面格内文字一致），
    /// 菜单已弹出但落在空格 / 扇环外 / 底行裁剪区时给「松手取消」。
    private func notifyArcFanStatus() {
        guard arcFanGeometry != nil, !arcFanMenu.isHidden else {
            onArcFanStatusChange?(nil)
            return
        }
        guard let cell = arcFanHighlight else {
            onArcFanStatusChange?(.cancel)
            return
        }
        let slot = cell.ring * SpaceArcFanLayout.cellsPerRing + cell.index
        if !config.arcFanTitles.isEmpty {
            guard slot < config.arcFanTitles.count, !config.arcFanTitles[slot].isEmpty else {
                onArcFanStatusChange?(.cancel)
                return
            }
            onArcFanStatusChange?(.action(config.arcFanTitles[slot]))
            return
        }
        guard slot < config.arcFanActions.count,
              let title = config.arcFanActions[slot].shortTitle, !title.isEmpty else {
            onArcFanStatusChange?(.cancel)
            return
        }
        onArcFanStatusChange?(.action(title))
    }

    private func redrawArcFan() {
        guard let geometry = arcFanGeometry, let side = arcFanSide else { return }
        let titles = config.arcFanTitles.isEmpty
            ? config.arcFanActions.map { $0.shortTitle ?? "" }
            : config.arcFanTitles
        arcFanMenu.configure(side: side, geometry: geometry, titles: titles,
                             backgroundAlpha: config.arcFanBackgroundAlpha,
                             highlighted: arcFanHighlight)
    }

    private func hideArcFan() {
        arcFanGeometry = nil
        arcFanSide = nil
        arcFanHighlight = nil
        arcFanDim.isHidden = true
        arcFanMenu.isHidden = true
        arcFanMenu.highlight(nil)
        onArcFanStatusChange?(nil)
    }

    private func syncPressedStates() {
        let pressed = touchTracker.pressedKeyIndices
        for i in 0..<min(specs.count, keyViews.count) {
            keyViews[i].isPressed = pressed.contains(i)
        }
    }

    /// 供控制器在收起键盘时安全终止长按计时、触控板状态与高亮键帽
    func cancelActiveTouches() {
        cancelAllTouches()
    }

    private func cancelAllTouches() {
        stopRepeating()
        stopSpaceTrackpadTimer()
        touchTracker.cancelAll()
        hideArcFan()
        setTrackpadActive(false)
        delegate?.keyboardViewDidEndDeleteSession(self)
        for i in 0..<keyViews.count {
            keyViews[i].isPressed = false
        }
        preview?.hide()
    }

    // MARK: - 空格触控板光标

    private func startSpaceTrackpadTimer() {
        stopSpaceTrackpadTimer()
        let timer = Timer(timeInterval: Self.spaceTrackpadDelay, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.spaceTrackpadTimer = nil
            self.applyOutcome(self.touchTracker.activateSpaceTrackpad(), event: nil)
        }
        RunLoop.main.add(timer, forMode: .common)
        spaceTrackpadTimer = timer
    }

    private func stopSpaceTrackpadTimer() {
        spaceTrackpadTimer?.invalidate()
        spaceTrackpadTimer = nil
    }

    private func setTrackpadActive(_ active: Bool) {
        guard isTrackpadActive != active else { return }
        isTrackpadActive = active
        globeButton.isUserInteractionEnabled = !active
        let applyDimming = {
            for view in self.keyViews {
                view.isTrackpadDimmed = active
            }
        }
        if window != nil {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: applyDimming)
        } else {
            applyDimming()
        }
        delegate?.keyboardView(self, didChangeTrackpadActive: active)
    }

    private func showPreview(for index: Int, action: KeyAction) {
        guard config.showsKeyPreview else { return }
        guard let preview, let container = preview.superview,
              specs[index].showsPreview, let title = actionTitle(for: action) else {
            preview?.hide()
            return
        }
        preview.show(title: title, above: convert(keyViews[index].frame, to: container))
    }

    // MARK: - 退格连删

    private func startRepeating() {
        stopRepeating()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: Self.repeatDelay, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.repeatTimer = Timer.scheduledTimer(withTimeInterval: Self.repeatInterval, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.delegate?.keyboardView(self, didTrigger: .backspace)
            }
        }
    }

    private func stopRepeating() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelAllTouches() }
    }
}
