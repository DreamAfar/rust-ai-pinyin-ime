import QuartzCore
import UIKit

/// 候选栏里的活动小猫（自用趣味功能，默认关闭）。
///
/// 设计边界：
/// - 只覆盖顶部 50pt 走道，不改 preferredHeight，不参与键区触摸。
/// - `hitTest` 只认猫身体那一小块矩形，其余触摸全部透传给候选栏 / 工具栏。
/// - 动画素材是 PawCursor 同一套程序化姿态系统（Idle / Locomotion / Settle / Sleep /
///   Wake / Purr / Pet / Startle）预渲染出的逐帧雪碧图，每帧 128×128；运行时只切
///   `contentsRect`，不常驻 CADisplayLink，隐藏或内存紧张时 stop() 释放当前雪碧图。
/// - 行为由低频 Timer 决策（走一段 / 停留 / 打盹），停顿或打盹结束自动回到待机帧。
final class CompanionView: UIView {
    private enum State {
        case idle, walking, napping, waking, petted, reacting
    }

    private enum ReactionKind {
        case happy, hop, startled
    }

    /// name -> (帧数, 播放帧率)
    private static let animations: [String: (frames: Int, fps: Double)] = [
        "cat_idle": (24, 6),
        "cat_walk_r": (10, 12),
        "cat_walk_l": (10, 12),
        "cat_settle": (14, 15),
        "cat_sleep": (18, 5),
        "cat_wake": (14, 15),
        "cat_purr": (24, 10),
        "cat_pet": (18, 12),
        "cat_startle": (12, 20),
    ]

    private let catContainer = UIView()
    private let spriteLayer = CALayer()
    private let bubble = UILabel()

    private var state: State = .idle
    private var enabled = false
    private var isComposing = false
    private var visible = false
    private var facing: CGFloat = 1
    private var x: CGFloat = 90
    private var catSize = CGSize(width: 32, height: 32)
    private var barInset: CGFloat = 0
    private var behaviorTimer: Timer?
    private var reactionWork: DispatchWorkItem?
    private var bubbleWork: DispatchWorkItem?
    private var napWakeWork: DispatchWorkItem?

    // 逐帧动画状态
    private var animationTimer: Timer?
    private var animationName = ""
    private var animationCompletion: (() -> Void)?
    private var animationFrame = 0
    private var animationFrameCount = 0
    private var animationFPS: Double = 6
    private var animationLoops = true

    // 走动位移状态（用于打断时从 presentation layer 接管当前位置）
    private var walkTargetX: CGFloat?

    var onCompanionTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
        setupViews()
        setupGestures()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        stop()
    }

    private func setupViews() {
        catContainer.isUserInteractionEnabled = false
        addSubview(catContainer)

        spriteLayer.contentsGravity = .resizeAspect
        spriteLayer.contentsScale = UIScreen.main.scale
        spriteLayer.magnificationFilter = .linear
        spriteLayer.minificationFilter = .linear
        spriteLayer.isOpaque = false
        spriteLayer.backgroundColor = UIColor.clear.cgColor
        catContainer.layer.addSublayer(spriteLayer)

        bubble.font = .systemFont(ofSize: 11, weight: .semibold)
        bubble.textColor = UIColor(red: 1, green: 0.55, blue: 0.37, alpha: 1)
        bubble.textAlignment = .center
        bubble.alpha = 0
        bubble.isUserInteractionEnabled = false
        catContainer.addSubview(bubble)
    }

    private func setupGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        addGestureRecognizer(longPress)
        addGestureRecognizer(tap)
    }

    private func loadSheet(_ name: String) -> UIImage? {
        // 兼容 Xcode group（根目录）与 folder reference（Companion/ 子目录）两种资源添加方式
        for path in ["Companion/\(name)", name] {
            if let file = Bundle.main.path(forResource: path, ofType: "png"),
               let img = UIImage(contentsOfFile: file) {
                return img
            }
        }
        return nil
    }

    private func loadFallbackImage() -> UIImage? {
        for path in ["Companion/cat1", "cat1"] {
            if let file = Bundle.main.path(forResource: path, ofType: "png"),
               let img = UIImage(contentsOfFile: file) {
                return img
            }
        }
        return nil
    }

    // MARK: - 外部配置与生命周期

    func setEnabled(_ on: Bool) {
        guard enabled != on else { return }
        enabled = on
        isUserInteractionEnabled = on
        if on {
            start()
        } else {
            stop()
        }
        updateHidden()
    }

    func setVisible(_ on: Bool) {
        visible = on
        updateHidden()
    }

    func setComposing(_ composing: Bool) {
        guard isComposing != composing else { return }
        isComposing = composing
        setNeedsLayout()
    }

    var horizontalInset: CGFloat {
        get { barInset }
        set {
            guard barInset != newValue else { return }
            barInset = newValue
            setNeedsLayout()
        }
    }

    func onAppear() {
        guard enabled else { return }
        start()
    }

    func onDisappear() {
        stop()
    }

    private func updateHidden() {
        let shouldHide = !enabled || !visible
        isHidden = shouldHide
        if shouldHide { stop() } else if enabled { start() }
    }

    private func start() {
        guard enabled, visible, behaviorTimer == nil else { return }
        state = .idle
        play("cat_idle", loops: true)
        let timer = Timer.scheduledTimer(withTimeInterval: 2.2, repeats: true) { [weak self] _ in
            self?.chooseBehavior()
        }
        timer.tolerance = 0.4
        behaviorTimer = timer
        // 第一次出现稍等一下再动，避免刚弹出键盘就乱跑
        scheduleReaction(delay: 0.8) { [weak self] in self?.chooseBehavior() }
    }

    func stop() {
        behaviorTimer?.invalidate()
        behaviorTimer = nil
        reactionWork?.cancel()
        reactionWork = nil
        napWakeWork?.cancel()
        napWakeWork = nil
        clearBubble()
        freezeWalkPosition()
        catContainer.layer.removeAllAnimations()
        catContainer.transform = .identity
        stopAnimation()
        spriteLayer.contents = nil
        if bounds.width > 0, bounds.height > 0 {
            catContainer.center = CGPoint(x: x + catSize.width / 2,
                                          y: bounds.height - catSize.height / 2)
        }
        state = .idle
    }

    // MARK: - 逐帧动画

    private func play(_ name: String, loops: Bool, completion: (() -> Void)? = nil) {
        if name == animationName, animationTimer != nil, loops == animationLoops, completion == nil {
            return
        }
        guard let info = Self.animations[name], let sheet = loadSheet(name)?.cgImage else {
            showFallbackFrame()
            return
        }
        animationTimer?.invalidate()
        animationTimer = nil
        animationName = name
        animationFrameCount = info.frames
        animationFPS = info.fps
        animationLoops = loops
        animationFrame = 0
        animationCompletion = completion
        spriteLayer.contents = sheet
        showCurrentFrame()
        scheduleAnimationTimer()
    }

    private func showFallbackFrame() {
        guard let image = loadFallbackImage()?.cgImage else { return }
        spriteLayer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        spriteLayer.contents = image
    }

    private func scheduleAnimationTimer() {
        guard animationFrameCount > 1, animationFPS > 0 else { return }
        let interval = 1.0 / animationFPS
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.advanceFrame()
        }
        timer.tolerance = interval * 0.15
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func showCurrentFrame() {
        guard animationFrameCount > 0 else { return }
        let w = 1.0 / CGFloat(animationFrameCount)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spriteLayer.contentsRect = CGRect(x: w * CGFloat(animationFrame), y: 0, width: w, height: 1)
        CATransaction.commit()
    }

    private func advanceFrame() {
        guard animationFrameCount > 1 else { return }
        let next = animationFrame + 1
        if next < animationFrameCount {
            animationFrame = next
            showCurrentFrame()
            return
        }
        if animationLoops {
            animationFrame = 0
            showCurrentFrame()
            return
        }
        animationFrame = animationFrameCount - 1
        animationTimer?.invalidate()
        animationTimer = nil
        let done = animationCompletion
        animationCompletion = nil
        done?()
    }

    private func stopAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
        animationCompletion = nil
        animationName = ""
        animationFrameCount = 0
    }

    // MARK: - 布局与触摸边界

    override func layoutSubviews() {
        super.layoutSubviews()
        let preferredHeight: CGFloat = isComposing ? 29 : 32
        // 气泡画在猫顶上方 16pt：横屏顶部条只有 40pt 高，32pt 的猫会把气泡顶出视图被裁剪，
        // 这里按可用高度压一下猫的身高，保证气泡完整可见
        let maxHeight = max(14, bounds.height - 18)
        let height = min(preferredHeight, maxHeight)
        // 雪碧图每帧是 128×128 正方形，猫本体在画布内留了透明边距
        catSize = CGSize(width: height, height: height)
        catContainer.bounds = CGRect(origin: .zero, size: catSize)
        spriteLayer.frame = catContainer.bounds
        bubble.frame = CGRect(x: -18, y: -16, width: catSize.width + 36, height: 16)
        clampPosition()
        catContainer.center = CGPoint(x: x + catSize.width / 2, y: bounds.height - catSize.height / 2)
    }

    private func clampPosition() {
        let left = barInset + 46
        let rightReserve: CGFloat = isComposing ? 84 : 48  // 组字态额外避让右侧展开键
        let right = max(left, bounds.width - barInset - rightReserve - catSize.width)
        x = min(max(x, left), right)
    }

    /// 只拦截猫身体那一小块矩形；其余位置返回 nil，让事件透传给候选栏 / 工具栏。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard enabled, !isHidden, isUserInteractionEnabled else { return nil }
        let body = catContainer.frame.insetBy(dx: -2, dy: -2)
        return body.contains(point) ? self : nil
    }

    // MARK: - 自主行为

    private func chooseBehavior() {
        guard enabled, !isHidden, state == .idle, !UIAccessibility.isReduceMotionEnabled else { return }
        let r = Double.random(in: 0..<1)
        if r < 0.55 {
            walkRandom()
        } else if r < 0.78 {
            pauseBriefly()
        } else {
            nap()
        }
    }

    private func walkRandom() {
        let left = barInset + 46
        let right = max(left, bounds.width - barInset - (isComposing ? 84 : 48) - catSize.width)
        let dir: CGFloat = Bool.random() ? 1 : -1
        let distance = CGFloat.random(in: 45...115)
        let target = min(max(x + dir * distance, left), right)
        walk(to: target, duration: TimeInterval.random(in: 0.9...1.9))
    }

    private func walk(to target: CGFloat, duration: TimeInterval) {
        guard abs(target - x) > 2 else { pauseBriefly(); return }
        state = .walking
        facing = target > x ? 1 : -1
        clearBubble()
        play(facing > 0 ? "cat_walk_r" : "cat_walk_l", loops: true)
        walkTargetX = target
        UIView.animate(withDuration: duration, delay: 0,
                       options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction],
                       animations: { self.catContainer.center.x = target + self.catSize.width / 2 },
                       completion: { [weak self] finished in
            guard let self, finished, self.state == .walking else { return }
            self.walkTargetX = nil
            self.x = target
            self.state = .idle
            self.play("cat_idle", loops: true)
        })
    }

    /// 打断走动时把 x 对齐到动画当前的真实位置，避免下一次 layout 瞬移回起点。
    private func freezeWalkPosition() {
        guard walkTargetX != nil else { return }
        if let presentation = catContainer.layer.presentation() {
            x = presentation.position.x - catSize.width / 2
        } else if let target = walkTargetX {
            x = target
        }
        walkTargetX = nil
        catContainer.layer.removeAllAnimations()
        clampPosition()
        if bounds.width > 0, bounds.height > 0 {
            catContainer.center = CGPoint(x: x + catSize.width / 2,
                                          y: bounds.height - catSize.height / 2)
        }
    }

    private func pauseBriefly() {
        state = .idle
        play("cat_idle", loops: true)
    }

    private func nap() {
        state = .napping
        clearBubble()
        play("cat_settle", loops: false) { [weak self] in
            guard let self, self.state == .napping else { return }
            self.play("cat_sleep", loops: true)
        }
        napWakeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.wakeFromNap() }
        napWakeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + TimeInterval.random(in: 7...12), execute: work)
    }

    private func wakeFromNap(completion: (() -> Void)? = nil) {
        guard state == .napping else { completion?(); return }
        napWakeWork?.cancel()
        napWakeWork = nil
        state = .waking
        play("cat_wake", loops: false) { [weak self] in
            guard let self else { return }
            if self.state == .waking {
                self.state = .idle
                self.play("cat_idle", loops: true)
            }
            completion?()
        }
    }

    // MARK: - 触摸互动

    @objc private func handleTap() {
        onCompanionTap?()
        react(bubbleText: "喵~", kind: .happy)
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            cancelReaction()
            state = .petted
            showBubble("♡ 呼噜~", duration: 0)
            // Purr 会原地转满一整圈：正面、侧面、背面各角度都看得到
            play("cat_purr", loops: true)
        case .ended, .cancelled:
            guard state == .petted else { return }
            clearBubble()
            state = .idle
            play("cat_idle", loops: true)
        default:
            break
        }
    }

    // MARK: - 输入事件反馈

    func onKeyTap() {
        guard enabled, !isHidden else { return }
        if state == .napping {
            wakeFromNap()
            return
        }
        if state == .waking { return }
        cancelReaction()
        state = .walking
        let left = barInset + 46
        let right = max(left, bounds.width - barInset - (isComposing ? 84 : 48) - catSize.width)
        let target = min(max(x + facing * CGFloat.random(in: 10...18), left), right)
        guard abs(target - x) > 1 else {
            state = .idle
            play("cat_idle", loops: true)
            return
        }
        facing = target > x ? 1 : -1
        play(facing > 0 ? "cat_walk_r" : "cat_walk_l", loops: true)
        walkTargetX = target
        UIView.animate(withDuration: 0.22, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                       animations: { self.catContainer.center.x = target + self.catSize.width / 2 },
                       completion: { [weak self] finished in
            guard let self, finished, self.state == .walking else { return }
            self.walkTargetX = nil
            self.x = target
            self.state = .idle
            self.play("cat_idle", loops: true)
        })
    }

    func onCommit() {
        guard enabled, !isHidden else { return }
        react(bubbleText: "叼走~", kind: .hop)
    }

    func onDelete() {
        guard enabled, !isHidden else { return }
        react(bubbleText: "!", kind: .startled)
    }

    private func react(bubbleText: String, kind: ReactionKind) {
        cancelReaction()
        state = .reacting
        showBubble(bubbleText, duration: 1.1)
        let sheet: String
        switch kind {
        case .happy: sheet = "cat_pet"      // 眯眼笑、歪头蹭、飘爱心
        case .hop: sheet = "cat_startle"    // 炸毛小跳
        case .startled: sheet = "cat_startle"
        }
        play(sheet, loops: false) { [weak self] in
            guard let self, self.state == .reacting else { return }
            self.state = .idle
            self.play("cat_idle", loops: true)
        }
    }

    private func cancelReaction() {
        reactionWork?.cancel()
        reactionWork = nil
        napWakeWork?.cancel()
        napWakeWork = nil
        clearBubble()
        freezeWalkPosition()
        state = .idle
    }

    /// 撤掉当前气泡：长按摸头的「♡ 呼噜~」是常驻气泡，被键击等其他动作打断时必须主动清掉
    private func clearBubble() {
        bubbleWork?.cancel()
        bubbleWork = nil
        bubble.layer.removeAllAnimations()
        bubble.alpha = 0
        bubble.transform = .identity
    }

    private func scheduleReaction(delay: TimeInterval, block: @escaping () -> Void) {
        let work = DispatchWorkItem(block: block)
        reactionWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func showBubble(_ text: String, duration: TimeInterval) {
        bubbleWork?.cancel()
        bubble.text = text
        bubble.alpha = 1
        bubble.transform = CGAffineTransform(translationX: 0, y: 0)
        UIView.animate(withDuration: 0.25, delay: 0, options: [.allowUserInteraction], animations: {
            self.bubble.transform = CGAffineTransform(translationX: 0, y: -3)
        })
        guard duration > 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.35, animations: { self?.bubble.alpha = 0 })
        }
        bubbleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}