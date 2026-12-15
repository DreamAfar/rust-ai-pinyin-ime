import UIKit

/// 一行「左滑露出操作按钮」的列表项，剪贴板与常用语共用。
///
/// 结构（从下往上）：
/// ```
/// SwipeRevealRow
/// ├── actionsView   ← 贴在右侧、宽度固定的按钮条，默认被卡片完全盖住
/// └── card          ← 内容卡片，左滑时整体左移，把按钮露出来
/// ```
///
/// 为什么不用 `UITableView` 的 `trailingSwipeActions`：这两个面板是自绘的
/// `UIScrollView` + 行视图（候选栏也是同一套），换成 UITableView 要把行高、
/// 可见行复用、横竖屏切换全部重写一遍，代价远大于自己实现一个左滑。
///
/// **手势要点**：
/// - 拖动与点按只装在 `card` 上，不装在整行上 —— 按钮条在卡片左边露出来后，
///   点按钮不会被卡片的手势截走。
/// - `gestureRecognizerShouldBegin` 只放行「横向位移大于纵向」的拖动，
///   竖向拖动仍然交给外层 `UIScrollView` 滚动，列表不会因为加了左滑就滚不动。
/// - 关闭状态下只允许往左滑（`velocity.x < 0`），往右滑不该有任何反应。
class SwipeRevealRow: UIView, UIGestureRecognizerDelegate {
    /// 一个操作按钮
    struct Action {
        /// 按钮上的文字
        let title: String
        /// SF Symbol 名字，nil 就只显示文字
        let symbolName: String?
        /// 图标 / 文字颜色
        let tint: UIColor
        /// 按钮底色
        let background: UIColor
        /// 点完是否把按钮条收回去。删除这类要二次确认的按钮设 false，
        /// 否则第一次点就收起来，用户还得再滑一次才能确认
        let closesOnTap: Bool
        let handler: () -> Void

        init(
            title: String,
            symbolName: String?,
            tint: UIColor,
            background: UIColor,
            closesOnTap: Bool = true,
            handler: @escaping () -> Void
        ) {
            self.title = title
            self.symbolName = symbolName
            self.tint = tint
            self.background = background
            self.closesOnTap = closesOnTap
            self.handler = handler
        }
    }

    /// 内容卡片。子类往 `card.content` 里加标签，位置在 `card` 的坐标系里算。
    let card = SwipeCardView()

    private let actionsView = UIStackView()
    private var buttons: [UIButton] = []
    private var actions: [Action] = []

    /// 已经左滑露出按钮
    private(set) var isOpen = false
    /// 一次拖动开始时的偏移（0 或 `-actionsWidth`）
    private var dragOrigin: CGFloat = 0
    /// 按钮条总宽
    private var actionsWidth: CGFloat = 0
    /// 行上的左滑手势。保存下来是为了让它和外层滚动视图的手势排好先后
    private lazy var panRecognizer: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        return pan
    }()

    /// 即将打开时通知面板，让面板把别的行收起来 —— 同时只允许一行露出按钮
    var onWillOpen: ((SwipeRevealRow) -> Void)?
    /// 点了一下卡片（未左滑打开时）
    var onTap: (() -> Void)?

    /// 按钮条每个按钮的宽度。剪贴板 / 常用语都只有两个按钮，72pt 够放两个字
    static let actionWidth: CGFloat = 72
    /// 左滑超过按钮条宽度的这个比例就停在「打开」，否则弹回
    private static let openThreshold: CGFloat = 0.45
    /// 甩动速度超过这个值（pt/s）就按方向定去留，不再看位移
    private static let flingVelocity: CGFloat = 320

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true

        actionsView.axis = .horizontal
        actionsView.distribution = .fillEqually
        actionsView.spacing = 0
        // 收起时按钮条整条藏起来：卡片在浅色下是半透明的、四角还有圆角，
        // 不藏的话按钮会透过卡片显出来（看起来像常驻按钮，点了却没反应），
        // 圆角外侧也会漏出一圈按钮底色。
        actionsView.isHidden = true
        addSubview(actionsView)

        addSubview(card)
        card.onTap = { [weak self] in
            guard let self else { return }
            if self.isOpen {
                self.setOpen(false, animated: true)
            } else {
                self.onTap?()
            }
        }

        card.addGestureRecognizer(panRecognizer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit { confirmWork?.cancel() }

    /// 挂进滚动视图时，让滚动视图的拖动手势等行上的左滑手势先失败：
    /// 否则横向拖动会被外层 `UIScrollView` 的 pan 抢走（`alwaysBounceVertical` 下它
    /// 横向也会起手），行上的 `handlePan` 收不到事件，左滑永远露不出按钮。
    /// 竖向拖动时 `gestureRecognizerShouldBegin` 直接返回 false，行手势立刻失败，
    /// 列表滚动照常。
    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        guard let scrollView = enclosingScrollView() else { return }
        scrollView.panGestureRecognizer.require(toFail: panRecognizer)
    }

    private func enclosingScrollView() -> UIScrollView? {
        var view = superview
        while let current = view {
            if let scrollView = current as? UIScrollView { return scrollView }
            view = current.superview
        }
        return nil
    }

    // MARK: - 配置

    /// 装按钮。传空数组等于这一行不支持左滑（手势也会被关掉）。
    ///
    /// **闭包必须每次都换**：行是按下标复用的，`apply()` 之后同一行的 `Action.handler`
    /// 指向的是新的那一条记录。如果因为「按钮标题没变」就整体跳过，
    /// 用户点删除删掉的就是上一条 —— 所以这里只跳过**重建按钮**，不跳过存闭包。
    func setActions(_ newActions: [Action]) {
        let needsRebuild = newActions.count != actions.count || !actionsAreSame(newActions)
        // 按钮要重建了，之前那个「待确认删除」就作废 —— 否则新按钮看起来是「删除」，
        // 但 `confirmIndex` 还指着它，第一次点就直接删了。
        // 必须在替换 `actions` 之前清，否则恢复标题会把新的标题（如「解锁」）覆盖回旧的
        if needsRebuild { clearConfirm() }
        actions = newActions
        guard needsRebuild else { return }
        for button in buttons {
            actionsView.removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        buttons.removeAll()
        actionsWidth = Self.actionWidth * CGFloat(newActions.count)

        for (index, action) in newActions.enumerated() {
            let button = UIButton(type: .custom)
            button.tag = index
            button.backgroundColor = action.background
            button.tintColor = action.tint
            button.setTitleColor(action.tint, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .medium)
            button.titleLabel?.numberOfLines = 1
            if let name = action.symbolName {
                button.setImage(KeyboardSymbolCache.image(named: name, pointSize: 15), for: .normal)
            }
            button.setTitle(action.title, for: .normal)
            button.accessibilityLabel = action.title
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                // 需要二次确认的按钮保持展开，否则第一次点就收起来，用户还得再滑一次
                let action = self.actions[safe: index]
                if action?.closesOnTap ?? true {
                    self.setOpen(false, animated: true)
                }
                action?.handler()
            }, for: .touchUpInside)
            actionsView.addArrangedSubview(button)
            buttons.append(button)
        }
        // 按钮宽度变了，已经打开的行要重新收好，避免露出半截
        if newActions.isEmpty { setOpen(false, animated: false) }
        setNeedsLayout()
    }

    /// 动作列表是否与当前一致（避免每次刷新都重建按钮）
    private func actionsAreSame(_ other: [Action]) -> Bool {
        guard other.count == actions.count else { return false }
        for (lhs, rhs) in zip(other, actions) {
            if lhs.title != rhs.title || lhs.symbolName != rhs.symbolName { return false }
        }
        return true
    }

    // MARK: - 二次确认

    private var confirmIndex: Int?
    private var confirmWork: DispatchWorkItem?
    private var confirmOriginal: (title: String, tint: UIColor)?

    /// 让第 `index` 个按钮进入「再点一次才生效」的状态。
    ///
    /// 键盘扩展里弹不出 `UIAlertController`，所有破坏性操作都靠这个套路：
    /// 第一次点把按钮变成红色的「确认删除」，3 秒内再点一次才真的执行，
    /// 超时自己退回原样。返回 true 表示这是第二次点，调用方该动手了。
    func armConfirm(at index: Int, confirmTitle: String, tint: UIColor) -> Bool {
        if confirmIndex == index {
            clearConfirm()
            return true
        }
        clearConfirm()
        guard actions.indices.contains(index), buttons.indices.contains(index) else { return true }
        confirmIndex = index
        confirmOriginal = (actions[index].title, actions[index].tint)
        setActionTitle(confirmTitle, at: index)
        setActionTint(tint, at: index)
        let work = DispatchWorkItem { [weak self] in self?.clearConfirm() }
        confirmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
        return false
    }

    /// 撤销待确认状态，把按钮文字和颜色退回原样
    func clearConfirm() {
        confirmWork?.cancel()
        confirmWork = nil
        guard let index = confirmIndex else { return }
        if let original = confirmOriginal {
            setActionTitle(original.title, at: index)
            setActionTint(original.tint, at: index)
        }
        confirmIndex = nil
        confirmOriginal = nil
    }

    private func setActionTitle(_ title: String, at index: Int) {
        guard actions.indices.contains(index), buttons.indices.contains(index) else { return }
        actions[index] = Action(
            title: title,
            symbolName: actions[index].symbolName,
            tint: actions[index].tint,
            background: actions[index].background,
            closesOnTap: actions[index].closesOnTap,
            handler: actions[index].handler)
        buttons[index].setTitle(title, for: .normal)
        buttons[index].accessibilityLabel = title
    }

    private func setActionTint(_ tint: UIColor, at index: Int) {
        guard actions.indices.contains(index), buttons.indices.contains(index) else { return }
        actions[index] = Action(
            title: actions[index].title,
            symbolName: actions[index].symbolName,
            tint: tint,
            background: actions[index].background,
            closesOnTap: actions[index].closesOnTap,
            handler: actions[index].handler)
        buttons[index].tintColor = tint
        buttons[index].setTitleColor(tint, for: .normal)
    }

    // MARK: - 开合

    func setOpen(_ open: Bool, animated: Bool) {
        // 没有按钮就没什么可露的
        guard open == false || !actions.isEmpty else { return }
        if open, !isOpen { onWillOpen?(self) }
        // 收起时把待确认状态一并作废：按钮已经看不见了，留着只会误伤下一次
        if !open { clearConfirm() }
        isOpen = open
        if open { actionsView.isHidden = false }
        let target = open ? -actionsWidth : 0
        let apply = { self.card.transform = CGAffineTransform(translationX: target, y: 0) }
        guard animated else {
            apply()
            if !open { actionsView.isHidden = true }
            return
        }
        UIView.animate(
            withDuration: 0.22, delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState],
            animations: apply,
            completion: { [weak self] _ in
                guard let self else { return }
                // 收起动画途中可能又被滑开，这时保持按钮可见
                if !self.isOpen { self.actionsView.isHidden = true }
            })
    }

    /// 面板在别处开始滚动 / 点了另一行时调用
    func closeIfNeeded() {
        guard isOpen else { return }
        setOpen(false, animated: true)
    }

    /// 这一行换了内容（被复用成另一条记录）时调用。
    ///
    /// 行是按下标复用的：删掉一条之后，同一行立刻会显示下一条。
    /// 如果不管，上一个「待确认删除」还挂着，用户再点一次删掉的就是**新那一条**。
    func resetInteraction() {
        clearConfirm()
        setOpen(false, animated: false)
    }

    // MARK: - 手势

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard !actions.isEmpty else { return }
        let translation = pan.translation(in: self).x
        switch pan.state {
        case .began:
            dragOrigin = isOpen ? -actionsWidth : 0
            // 拖的时候手指已经算「在用这一行」了，把动画停在当前位置
            card.layer.removeAllAnimations()
        case .changed:
            let raw = dragOrigin + translation
            // 夹在 [-actionsWidth, 0]：不能拖出按钮条之外，也不能往右拖出原位
            let offset = max(-actionsWidth, min(0, raw))
            // 卡片一开始往左移就露出按钮条；拖回原位时再藏回去
            actionsView.isHidden = offset == 0
            card.transform = CGAffineTransform(translationX: offset, y: 0)
        case .ended, .cancelled, .failed:
            let velocity = pan.velocity(in: self).x
            let current = card.transform.tx
            let open: Bool
            if velocity < -Self.flingVelocity {
                open = true
            } else if velocity > Self.flingVelocity {
                open = false
            } else {
                open = current < -actionsWidth * Self.openThreshold
            }
            setOpen(open, animated: true)
        default:
            break
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        actionsView.frame = CGRect(
            x: max(0, bounds.width - actionsWidth), y: 0,
            width: actionsWidth, height: bounds.height)
        // 卡片始终和行同尺寸；靠 transform 左移，位置与尺寸都不变
        card.frame = bounds
        // 打开状态下转屏 / 改行高：按钮条宽度没变，把卡片摆回打开位置
        if isOpen {
            card.transform = CGAffineTransform(translationX: -actionsWidth, y: 0)
        }
    }

    override var isHidden: Bool {
        didSet {
            if isHidden { closeIfNeeded() }
        }
    }

    /// 只接管横向拖动，竖向留给外层滚动视图。
    /// UIView 自身实现了 UIGestureRecognizerDelegate 的这个方法，必须是 override；
    /// 放在 extension 里编译器会当成「未标注 override 的覆盖」而报错。
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        guard !actions.isEmpty else { return false }
        let velocity = pan.velocity(in: self)
        let horizontal: Bool
        if abs(velocity.x) > 0 || abs(velocity.y) > 0 {
            horizontal = abs(velocity.x) > abs(velocity.y)
        } else {
            // 极慢的拖动偶尔拿不到速度，退回看位移方向
            let translation = pan.translation(in: self)
            horizontal = abs(translation.x) > abs(translation.y)
        }
        // 竖向占优 = 用户在滚列表，别抢
        guard horizontal else { return false }
        // 关着的时候只能往左滑
        if !isOpen, velocity.x > 0 { return false }
        return true
    }
}

/// 卡片本体：负责按下高亮与点按回调。
///
/// 不用 `UITapGestureRecognizer` 是因为它和外层那个 `UIPanGestureRecognizer`
/// 会互相等待，快速点按时偶尔要点两下；直接处理 `touchesBegan/Ended` 最省事。
/// 手指按下后横向拖动会被 pan 识别器接走，系统随即发 `touchesCancelled`，
/// 高亮也就跟着撤掉，不会出现「滑完还亮着」。
final class SwipeCardView: UIView {
    var onTap: (() -> Void)?
    /// 正常底色 / 按下底色
    var normalColor: UIColor = KeyboardTheme.panelCard {
        didSet { if !isPressed { backgroundColor = normalColor } }
    }
    var pressedColor: UIColor = KeyboardTheme.panelCardPressed

    private var isPressed = false {
        didSet {
            guard isPressed != oldValue else { return }
            backgroundColor = isPressed ? pressedColor : normalColor
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = normalColor
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        isPressed = true
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        isPressed = false
        guard let touch = touches.first else { return }
        // 抬手时手指还在卡片上才算点中
        if bounds.contains(touch.location(in: self)) { onTap?() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        isPressed = false
    }
}

extension Array {
    /// 越界返回 nil，省掉一堆 `indices.contains` 判断
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
