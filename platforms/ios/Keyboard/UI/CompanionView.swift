import QuartzCore
import UIKit

/// 候选栏里的活动小猫（自用趣味功能，默认关闭）。
///
/// 设计边界：
/// - 只覆盖顶部 50pt 走道，不改 preferredHeight，不参与键区触摸。
/// - `hitTest` 只认猫身体那一小块矩形，其余触摸全部透传给候选栏 / 工具栏。
/// - 行为由低频 Timer 决策（走一段 / 停留 / 打盹），位移用 UIView 短动画；
///   不常驻 CADisplayLink，隐藏或内存紧张时 stop() 释放动画与计时器。
/// - 素材来自 PawCursor 的 cat0…cat13.png（抠白底后内置在 appex bundle 中）。
final class CompanionView: UIView {
    private enum State {
        case idle, walking, napping, petted, reacting
    }

    private let catContainer = UIView()
    private let imageView = UIImageView()
    private let shadow = UIView()
    private let leftEye = CAShapeLayer()
    private let rightEye = CAShapeLayer()
    private let bubble = UILabel()

    private var state: State = .idle
    private var enabled = false
    private var isComposing = false
    private var visible = false
    private var facing: CGFloat = 1
    private var x: CGFloat = 90
    private var catSize = CGSize(width: 27, height: 32)
    private var barInset: CGFloat = 0
    private var behaviorTimer: Timer?
    private var reactionWork: DispatchWorkItem?
    private var bubbleWork: DispatchWorkItem?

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

        shadow.backgroundColor = UIColor.black.withAlphaComponent(0.18)
        shadow.layer.cornerRadius = 2
        catContainer.addSubview(shadow)

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = false
        imageView.image = loadCatImage()
        catContainer.addSubview(imageView)

        for eye in [leftEye, rightEye] {
            eye.strokeColor = UIColor(red: 0.42, green: 0.23, blue: 0.13, alpha: 1).cgColor
            eye.lineWidth = 1.6
            eye.lineCap = .round
            eye.fillColor = nil
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 0, y: 0))
            path.addQuadCurve(to: CGPoint(x: 6, y: 0), controlPoint: CGPoint(x: 3, y: 3))
            eye.path = path.cgPath
            eye.isHidden = true
            catContainer.layer.addSublayer(eye)
        }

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

    private func loadCatImage() -> UIImage? {
        // 兼容 Xcode group（根目录）与 folder reference（Companion/ 子目录）两种资源添加方式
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
        clearBubble()
        catContainer.layer.removeAllAnimations()
        catContainer.transform = .identity
        imageView.layer.removeAllAnimations()
        imageView.transform = .identity
        setEyesHidden(true)
        if bounds.width > 0, bounds.height > 0 {
            catContainer.center = CGPoint(x: x + catSize.width / 2,
                                          y: bounds.height - catSize.height / 2)
        }
        state = .idle
    }

    // MARK: - 布局与触摸边界

    override func layoutSubviews() {
        super.layoutSubviews()
        let preferredHeight: CGFloat = isComposing ? 29 : 32
        // 气泡画在猫顶上方 16pt：横屏顶部条只有 40pt 高，32pt 的猫会把气泡顶出视图被裁剪，
        // 这里按可用高度压一下猫的身高，保证气泡完整可见
        let maxHeight = max(14, bounds.height - 18)
        let height = min(preferredHeight, maxHeight)
        let size = imageView.image?.size ?? CGSize(width: 216, height: 253)
        let width = size.width > 0 ? height * size.width / size.height : height * 0.85
        catSize = CGSize(width: width, height: height)
        catContainer.bounds = CGRect(origin: .zero, size: catSize)
        imageView.frame = catContainer.bounds
        shadow.frame = CGRect(x: 3, y: height - 3, width: width - 6, height: 4)
        leftEye.position = CGPoint(x: width * 0.27, y: height * 0.40)
        rightEye.position = CGPoint(x: width * 0.58, y: height * 0.40)
        bubble.frame = CGRect(x: -18, y: -16, width: width + 36, height: 16)
        clampPosition()
        catContainer.center = CGPoint(x: x + width / 2, y: bounds.height - height / 2)
    }

    private func clampPosition() {
        let left = barInset + 46
        let rightReserve: CGFloat = isComposing ? 84 : 48  // 组字态额外避让右侧展开键
        let right = max(left, bounds.width - barInset - rightReserve - catSize.width)
        x = min(max(x, left), right)
    }

    /// 只拦截猫身体那一小块矩形；其余位置返回 nil，让事件透传给候选栏 / 工具栏。
    override func hitTest(_ point: CGPoint, with: UIEvent?) -> UIView? {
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
        imageView.transform = CGAffineTransform(scaleX: facing, y: 1)
        setEyesHidden(true)
        bubble.alpha = 0
        startGait()
        UIView.animate(withDuration: duration, delay: 0,
                       options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction],
                       animations: { self.catContainer.center.x = target + self.catSize.width / 2 },
                       completion: { [weak self] finished in
            guard let self, finished else { return }
            self.x = target
            self.stopGait()
            if self.state == .walking { self.state = .idle }
        })
    }

    /// 步态只作用在 imageView 上，位移作用在 catContainer.center 上，二者互不打断。
    private func startGait() {
        imageView.layer.removeAllAnimations()
        let base = CGAffineTransform(scaleX: facing, y: 1)
        UIView.animate(withDuration: 0.12, delay: 0,
                       options: [.repeat, .autoreverse, .allowUserInteraction],
                       animations: {
            self.imageView.transform = base.translatedBy(x: 0, y: -3).rotated(by: self.facing * 0.06)
        })
    }

    private func stopGait() {
        imageView.layer.removeAllAnimations()
        imageView.transform = CGAffineTransform(scaleX: facing, y: 1)
    }

    /// 只清姿态动画，不动 catContainer.center 的位移
    private func resetPose() {
        catContainer.layer.removeAnimation(forKey: "transform")
        catContainer.transform = .identity
    }

    private func pauseBriefly() {
        state = .idle
        stopGait()
        resetPose()
        setEyesHidden(false)
        UIView.animate(withDuration: 0.55, delay: 0,
                       options: [.autoreverse, .allowUserInteraction],
                       animations: { self.catContainer.transform = CGAffineTransform(scaleX: 1.03, y: 0.96) },
                       completion: { [weak self] finished in
            guard let self, finished else { return }
            self.catContainer.transform = .identity
            self.setEyesHidden(true)
        })
    }

    private func nap() {
        state = .napping
        stopGait()
        resetPose()
        setEyesHidden(false)
        showBubble("z z", duration: 2.2)
        UIView.animate(withDuration: 1.4, delay: 0,
                       options: [.repeat, .autoreverse, .allowUserInteraction],
                       animations: { self.catContainer.transform = CGAffineTransform(scaleX: 1.04, y: 0.94) })
    }

    // MARK: - 触摸互动

    @objc private func handleTap() {
        onCompanionTap?()
        react(bubbleText: "喵~", kind: .hop)
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            cancelReaction()
            state = .petted
            stopGait()
            facing = 1
            imageView.transform = .identity
            setEyesHidden(false)
            showBubble("♡ 呼噜~", duration: 0)
            UIView.animate(withDuration: 0.45, delay: 0,
                           options: [.repeat, .autoreverse, .allowUserInteraction],
                           animations: { self.catContainer.transform = CGAffineTransform(rotationAngle: 0.07) })
        case .ended, .cancelled:
            guard state == .petted else { return }
            resetPose()
            setEyesHidden(true)
            clearBubble()
            state = .idle
        default:
            break
        }
    }

    // MARK: - 输入事件反馈

    func onKeyTap() {
        guard enabled, !isHidden else { return }
        cancelReaction()
        stopGait()
        setEyesHidden(true)
        state = .walking
        let left = barInset + 46
        let right = max(left, bounds.width - barInset - (isComposing ? 84 : 48) - catSize.width)
        let target = min(max(x + facing * CGFloat.random(in: 10...18), left), right)
        UIView.animate(withDuration: 0.22, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                       animations: { self.catContainer.center.x = target + self.catSize.width / 2 },
                       completion: { [weak self] finished in
            guard let self, finished else { return }
            self.x = target
            if self.state == .walking { self.state = .idle }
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

    private enum ReactionKind { case hop, startled }

    private func react(bubbleText: String, kind: ReactionKind) {
        cancelReaction()
        state = .reacting
        stopGait()
        resetPose()
        setEyesHidden(true)
        showBubble(bubbleText, duration: 0.9)
        let duration: TimeInterval = kind == .hop ? 0.45 : 0.48
        UIView.animate(withDuration: duration, delay: 0,
                       options: [.curveEaseOut, .allowUserInteraction],
                       animations: {
            switch kind {
            case .hop:
                self.catContainer.transform = CGAffineTransform(translationX: 0, y: -10)
                    .rotated(by: -0.14).scaledBy(x: 0.95, y: 1.08)
            case .startled:
                self.catContainer.transform = CGAffineTransform(translationX: -7, y: 1)
                    .rotated(by: -0.24).scaledBy(x: 1.07, y: 0.93)
            }
        }, completion: { [weak self] _ in
            guard let self else { return }
            UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction],
                           animations: { self.catContainer.transform = .identity },
                           completion: { [weak self] _ in self?.state = .idle })
        })
    }

    private func cancelReaction() {
        reactionWork?.cancel()
        reactionWork = nil
        clearBubble()
        resetPose()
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

    private func setEyesHidden(_ hidden: Bool) {
        leftEye.isHidden = hidden
        rightEye.isHidden = hidden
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
