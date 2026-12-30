import QuartzCore
import UIKit

/// 候选栏里的活动小猫（自用趣味功能，默认关闭）。
///
/// 设计边界：
/// - 只覆盖顶部 50pt 走道，不改 preferredHeight，不参与键区触摸。
/// - `hitTest` 只认猫身体那一小块矩形，其余触摸全部透传给候选栏 / 工具栏。
/// - 动画素材是 PawCursor 同一套程序化姿态系统（Idle / Locomotion / Settle / Sleep /
///   Wake / Purr / Pet / Startle）预渲染出的逐帧雪碧图，每帧 104×104、按 12 列网格排布；
///   运行时只切 `contentsRect`（显式关闭隐式动画），隐藏或内存紧张时 stop() 释放当前雪碧图。
/// - 行为由低频 Timer 决策（走一段 / 停留 / 打盹），停顿或打盹结束自动回到待机帧。
final class CompanionView: UIView {
    /// 可选角色：橘猫 / 小黑猫（PawCursor coat 0/1）+ 小狗 / 白柴汤圆 / 仓鼠 / 兔子
    /// （PawCursor AnimalBook 的柴犬/兔子/仓鼠，与猫共用同一套 Cat 渲染器）。
    /// 所有角色共用同一套「cat_*」动作名与 104×104 帧网格，由 sheetPrefix 映射到各自雪碧图。
    enum Coat {
        case orange, black, dog, tangyuan, hamster, rabbit

        var isCat: Bool { self == .orange || self == .black }

        var sheetPrefix: String {
            switch self {
            case .orange: return "cat_"
            case .black: return "cat_black_"
            case .dog: return "dog_"
            case .tangyuan: return "dog_tangyuan_"
            case .hamster: return "hamster_"
            case .rabbit: return "rabbit_"
            }
        }

        /// 叫声气泡文案（新小伙伴不喵喵叫）
        var voiceBubble: String {
            switch self {
            case .orange, .black: return "喵~"
            case .dog, .tangyuan: return "汪~"
            case .hamster: return "吱~"
            case .rabbit: return "嗯~"
            }
        }

        var startFraction: CGFloat {
            switch self {
            case .black: return 0.68
            case .orange: return 0.28
            case .dog: return 0.42
            case .tangyuan: return 0.5
            case .hamster: return 0.58
            case .rabbit: return 0.34
            }
        }

        var initialDelay: TimeInterval {
            switch self {
            case .black: return 1.5
            case .orange: return 0.8
            case .dog: return 1.2
            case .tangyuan: return 1.1
            case .hamster: return 1.0
            case .rabbit: return 0.9
            }
        }

        var behaviorInterval: TimeInterval {
            switch self {
            case .black: return 2.6
            case .orange: return 2.2
            case .dog: return 2.4
            case .tangyuan: return 2.3
            case .hamster: return 2.5
            case .rabbit: return 2.2
            }
        }

        /// 发现目标后潜行叼住的专属零食（与 catch 雪碧图里叼住的同一件）。
        var treatAsset: String {
            switch self {
            case .orange, .black: return "fish_toy"
            case .dog, .tangyuan: return "bone_toy"
            case .hamster: return "broccoli_toy"
            case .rabbit: return "carrot_toy"
            }
        }

        func sheetName(for animation: String) -> String {
            guard animation.hasPrefix("cat_") else { return animation }
            if self == .orange { return animation }
            return sheetPrefix + String(animation.dropFirst(4))
        }
    }

    /// 工具栏点击后追的目标：激光红点 / 小鱼干 / 小老鼠（猫专属，先潜行再突袭叼住）。
    private enum TreatKind {
        case dot, fish, mouse
    }

    private enum ChaseKind {
        case lure, mouse
    }

    private enum State {
        case idle, walking, turning, napping, waking, petted, reacting, chasing, pouncing, acting, entrance, panicking
    }

    private enum ReactionKind {
        case happy, hop, startled
    }

    /// name -> (帧数, 播放帧率)。每帧 104×104（四周留透明边距防 contentsRect 采样串帧），
    /// 由 displayLink 按时间戳推进帧号，帧率只决定观感，不影响卡顿节奏。
    private static let animations: [String: (frames: Int, fps: Double)] = [
        "cat_idle": (48, 12),
        "cat_walk_r": (12, 16),
        "cat_walk_l": (12, 16),
        "cat_turn_r": (10, 20),
        "cat_turn_l": (10, 20),
        "cat_turn_r_front": (12, 22),
        "cat_turn_l_front": (12, 22),
        "cat_settle": (20, 21),
        "cat_sleep": (36, 10),
        "cat_wake": (32, 20),
        "cat_purr": (48, 20),
        "cat_pet": (24, 16),
        "cat_startle": (16, 26),
        "cat_pounce": (12, 34),
        "cat_pounce_l": (12, 34),
        // 落地后嘴里叼着小老鼠（小老鼠由 PawCursor CursorToys 原生图标绘制在嘴部）：8 帧 10fps 轻微呼吸循环。
        "cat_catch_r": (8, 10),
        "cat_catch_l": (8, 10),
        // 工具栏逗猫追 pointer 的完整 gallop 步态：PawCursor `Moves.Locomotion(1, phase, Dash)`
        // + 动物专属 Travel（如仓鼠的半跳步态），8 帧 16fps ≈ 0.5s 一个完整跳跃步幅。
        "cat_gallop_r": (8, 16),
        "cat_gallop_l": (8, 16),
        // 看见小老鼠后贴地潜行：PawCursor 飞扑低伏蓄力姿态混合 12 帧行走步态/四肢求解，
        // 完整一步循环（12 帧 25fps ≈ 0.48s）；五角色同源，姿态/画风与其它动作一致。
        "cat_stalk_r": (12, 25),
        "cat_stalk_l": (12, 25),
        "cat_wash": (49, 20),
        "cat_knead": (54, 20),
        "cat_stumble": (73, 20),
        "cat_swat": (28, 20),
        "cat_meow": (24, 22),
    ]

    private let catContainer = UIView()
    private let spriteLayer = CALayer()
    private let bubble = UILabel()
    // 逗猫指针：激光红点 / 小鱼干 / 小老鼠，轮换
    private let treatDot = UIView()
    private let treatFish = UILabel()
    /// 诱饵小老鼠：直接用 PawCursor CursorToys 的原生图标，不再用 emoji。
    private let treatMouse = UIImageView()
    private var coat: Coat
    private var startFraction: CGFloat
    private var didPlaceInitially = false
    private var lastLayoutCenterY: CGFloat = 0

    private var state: State = .idle
    private var enabled = false
    private var isComposing = false
    private var visible = false
    private var facing: CGFloat = 1
    private var x: CGFloat = 90
    private var catSize = CGSize(width: 32, height: 32)
    private var barInset: CGFloat = 0
    /// 小猫可以走到工具栏最左边，但左上角按钮区内的触摸仍要透传回工具栏，
    /// 避免猫身盖住快捷设置 / 粘贴键后点不到；由 KeyboardRootView 绑定同一工具栏。
    weak var toolbar: IdleToolbarView?
    private var stripHeight: CGFloat = 18
    private var behaviorTimer: Timer?
    private var reactionWork: DispatchWorkItem?
    private var bubbleWork: DispatchWorkItem?
    private var napWakeWork: DispatchWorkItem?

    // 逐帧动画状态（CADisplayLink 按时间戳推进，避免 Timer 抖动造成的跳帧/闪烁）
    private var displayLink: CADisplayLink?
    private var animationStartTime: CFTimeInterval = 0
    private var animationName = ""
    private var animationCompletion: (() -> Void)?
    private var animationFrame = 0
    private var animationFrameCount = 0
    private var animationFPS: Double = 12
    private var animationLoops = true
    /// 播放速度倍率（快速打字小跑 / 长按连删惊慌小碎步时临时加快，其他动作默认 1）
    private var animationSpeed: Double = 1

    // 走动位移状态（用于打断时从 presentation layer 接管当前位置）
    private var walkTargetX: CGFloat?
    /// 动作切换时盖在 spriteLayer 上的旧帧快照，做短促交叉淡出，避免转身/起跑硬切
    private var crossfadeSnapshot: CALayer?

    // 点击工具栏空白处逗猫：追过去 → 快到位置时飞扑跳跃到点击点
    private var chaseTargetX: CGFloat = 0
    private var chaseTargetPoint: CGPoint = .zero
    private var pounceStartX: CGFloat = 0
    private var pounceElapsed: TimeInterval = 0
    private var pounceDuration: TimeInterval = 0.52
    private var nextTreatIndex = 0
    private var chaseKind: ChaseKind = .lure
    private var chaseSpeed: CGFloat = 0
    private var pounceIsMouseCatch = false
    private var mouseCaught = false

    // 每次唤起键盘：先在最左边随机做一个入场动作，再往右走起来
    private var pendingEntranceWake = false

    // 组字态：小猫贴着最后一个编码位置后面走，不挡编码
    private var composingTailX: CGFloat?
    private var composingTargetX: CGFloat = 0
    private var needsComposingSnap = false
    private var lastTickTimestamp: CFTimeInterval = 0
    // 连续快速打字检测 + 停顿后坐下舔爪
    private var lastComposingTailValue: CGFloat?
    private var lastComposingTailChangeTime: CFTimeInterval = 0
    private var composingBurstCount = 0
    private var composingFastUntil: CFTimeInterval = 0
    private var composingGroomWork: DispatchWorkItem?
    private var composingGroomGeneration = 0
    private var composingIsGrooming = false
    private var composingIdleGroomed = false

    var onCompanionTap: (() -> Void)?

    init(coat: Coat) {
        self.coat = coat
        self.startFraction = coat.startFraction
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        // 飞扑动画帧本身已画出腾空姿态，保持和待机同样大小即可；不裁剪是为了让
        // 腾空帧最上方那 1~2pt 的白描边完整显示，不被工具栏顶边切掉。
        clipsToBounds = false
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
        // 逗猫指针放在猫下层，猫扑到点击点时自然把红点/小鱼干盖住
        treatDot.isUserInteractionEnabled = false
        treatDot.backgroundColor = UIColor(red: 1, green: 0.14, blue: 0.10, alpha: 1)
        treatDot.layer.cornerRadius = 4
        treatDot.layer.shadowColor = UIColor(red: 1, green: 0.1, blue: 0.05, alpha: 1).cgColor
        treatDot.layer.shadowOpacity = 0.95
        treatDot.layer.shadowRadius = 3.5
        treatDot.layer.shadowOffset = .zero
        treatDot.isHidden = true
        addSubview(treatDot)

        treatFish.isUserInteractionEnabled = false
        treatFish.text = "🐟"
        treatFish.font = .systemFont(ofSize: 13)
        treatFish.textAlignment = .center
        treatFish.isHidden = true
        addSubview(treatFish)

        treatMouse.isUserInteractionEnabled = false
        treatMouse.image = loadStandaloneAsset(coat.treatAsset)
        treatMouse.contentMode = .scaleAspectFit
        treatMouse.isHidden = true
        addSubview(treatMouse)

        catContainer.isUserInteractionEnabled = false
        addSubview(catContainer)

        spriteLayer.contentsGravity = .resizeAspect
        spriteLayer.contentsScale = UIScreen.main.scale
        spriteLayer.magnificationFilter = .linear
        spriteLayer.minificationFilter = .linear
        spriteLayer.isOpaque = false
        spriteLayer.backgroundColor = UIColor.clear.cgColor
        // 关键：独立的 CALayer 默认会对 contents / contentsRect 做 0.25s 隐式动画。
        // 切动作换图 + 逐帧改 contentsRect 同时发生时，会短暂叠影/切片，看起来就是闪烁。
        spriteLayer.actions = ["contents": NSNull(), "contentsRect": NSNull()]
        catContainer.layer.addSublayer(spriteLayer)

        bubble.font = .systemFont(ofSize: 11, weight: .semibold)
        bubble.textColor = UIColor(red: 1, green: 0.55, blue: 0.37, alpha: 1)
        bubble.textAlignment = .center
        bubble.alpha = 0
        bubble.isUserInteractionEnabled = false
        // 气泡挂在 CompanionView 上而不是 catContainer 里：位置直接按猫在工具栏中的位置算，
        // 不会被猫容器的缩放/位移/裁剪带着跑，也不会被“安全区”推回工具栏中间。
        addSubview(bubble)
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
        let actual = coat.sheetName(for: name)
        for path in ["Companion/\(actual)", actual] {
            if let file = Bundle.main.path(forResource: path, ofType: "png"),
               let img = UIImage(contentsOfFile: file) {
                return img
            }
        }
        return nil
    }

    /// 不随动作变化、按角色切换的零食道具图（fish_toy / bone_toy / broccoli_toy / carrot_toy）。
    private func loadStandaloneAsset(_ name: String) -> UIImage? {
        for path in ["Companion/\(name)", name] {
            if let file = Bundle.main.path(forResource: path, ofType: "png"),
               let img = UIImage(contentsOfFile: file) {
                return img
            }
        }
        return nil
    }

    private func loadFallbackImage() -> UIImage? {
        // 兜底图也按当前毛色取：黑猫缺某个动作雪碧图时绝不能退回橘猫静态图
        let fallback = coat == .black ? "cat0" : "cat1"
        if coat.isCat {
            for path in ["Companion/\(fallback)", fallback] {
                if let file = Bundle.main.path(forResource: path, ofType: "png"),
                   let img = UIImage(contentsOfFile: file) {
                    return img
                }
            }
            return nil
        }
        // 新角色没有单独静态图：取自己待机雪碧图的首帧（12 列 × 4 行里的左上格）
        guard let sheet = loadSheet("cat_idle")?.cgImage,
              let first = sheet.cropping(to: CGRect(x: 0, y: 0,
                                                   width: sheet.width / 12,
                                                   height: sheet.height / 4)) else { return nil }
        return UIImage(cgImage: first)
    }

    // MARK: - 外部配置与生命周期

    /// 切换角色（黑猫 / 橘猫）：停掉当前动作与走动，换一套雪碧图并从起始位置重新开始。
    func setCoat(_ newCoat: Coat) {
        guard coat != newCoat else { return }
        let wasVisible = visible
        stop()
        coat = newCoat
        treatMouse.layer.removeAllAnimations()
        treatMouse.image = loadStandaloneAsset(newCoat.treatAsset)
        startFraction = newCoat.startFraction
        didPlaceInitially = false
        x = 90
        nextTreatIndex = 0
        chaseKind = .lure
        clearCaughtMouse()
        if enabled {
            start()
            updateHidden()
            if wasVisible { setNeedsLayout() }
        }
    }

    func setEnabled(_ on: Bool) {
        guard enabled != on else { return }
        enabled = on
        // 组字态小猫只在编码栏里走，不拦截音节 chip / 候选栏的点按
        isUserInteractionEnabled = on && !isComposing
        if on {
            start()
        } else {
            pendingEntranceWake = false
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
        if composing {
            // 进入组字态：停掉空闲走动 / 打盹 / 摸头气泡，等编码行给出末尾位置后贴过去
            pendingEntranceWake = false
            isUserInteractionEnabled = false
            cancelReaction()
            resetComposingFollowState()
            walkTargetX = nil
            catContainer.layer.removeAllAnimations()
            state = .idle
            needsComposingSnap = true
            if enabled, visible { play("cat_idle", loops: true) }
        } else {
            isUserInteractionEnabled = enabled
            cancelComposingGroom()
            resetComposingFollowState()
            composingTailX = nil
            composingTargetX = 0
            needsComposingSnap = false
            cancelReaction()
            walkTargetX = nil
            catContainer.layer.removeAllAnimations()
            state = .idle
            if enabled, visible { play("cat_idle", loops: true) }
        }
        setNeedsLayout()
    }

    /// 编码行末尾位置（编码行与 CompanionView 同一坐标系）变化：
    /// 记录新的尾巴，displayLink 每帧驱动小猫朝它走；首次进入组字态直接贴过去。
    func setComposingTail(_ tailX: CGFloat) {
        guard isComposing else { return }
        if let last = lastComposingTailValue, abs(tailX - last) > 0.5 {
            let now = CACurrentMediaTime()
            let gap = now - lastComposingTailChangeTime
            if gap < 0.30, lastComposingTailChangeTime > 0 {
                composingBurstCount += 1
            } else {
                composingBurstCount = 1
            }
            if composingBurstCount >= 2 {
                composingFastUntil = now + 0.38
            }
            lastComposingTailChangeTime = now
            composingIdleGroomed = false
            cancelComposingGroom()
        }
        lastComposingTailValue = tailX
        composingTailX = tailX
        if needsComposingSnap { setNeedsLayout() }
    }

    private func resetComposingFollowState() {
        composingGroomWork?.cancel()
        composingGroomWork = nil
        composingGroomGeneration += 1
        composingIsGrooming = false
        composingIdleGroomed = false
        lastComposingTailValue = nil
        lastComposingTailChangeTime = 0
        composingBurstCount = 0
        composingFastUntil = 0
    }

    func setStripHeight(_ height: CGFloat) {
        guard abs(stripHeight - height) > 0.1 else { return }
        stripHeight = height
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
        pendingEntranceWake = !isComposing
        start()
        if pendingEntranceWake { setNeedsLayout() }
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
        if pendingEntranceWake, didPlaceInitially, bounds.width > 0, !isHidden, !isComposing {
            pendingEntranceWake = false
            beginEntranceSequence()
        } else {
            state = .idle
            play("cat_idle", loops: true)
        }
        if isComposing {
            needsComposingSnap = true
            setNeedsLayout()
        }
        let timer = Timer.scheduledTimer(withTimeInterval: coat.behaviorInterval, repeats: true) { [weak self] _ in
            self?.chooseBehavior()
        }
        timer.tolerance = 0.4
        behaviorTimer = timer
        // 第一次出现稍等一下再动，避免刚弹出键盘就乱跑；黑猫节奏稍慢一些。
        scheduleReaction(delay: coat.initialDelay) { [weak self] in self?.chooseBehavior() }
    }

    func stop() {
        behaviorTimer?.invalidate()
        behaviorTimer = nil
        reactionWork?.cancel()
        reactionWork = nil
        napWakeWork?.cancel()
        napWakeWork = nil
        resetComposingFollowState()
        clearBubble()
        freezeWalkPosition()
        cancelToolbarChase()
        hideTreat()
        clearCaughtMouse()
        crossfadeSnapshot?.removeFromSuperlayer()
        crossfadeSnapshot = nil
        catContainer.layer.removeAllAnimations()
        catContainer.transform = .identity
        stopAnimation()
        spriteLayer.contents = nil
        if bounds.width > 0, bounds.height > 0 {
            catContainer.center = CGPoint(x: x + catSize.width / 2, y: catCenterY())
        }
        state = .idle
    }

    // MARK: - 逐帧动画

    private func play(_ name: String, loops: Bool, speed: Double = 1, completion: (() -> Void)? = nil) {
        let targetSpeed = max(Double(speed), 0.01)
        if name == animationName, displayLink != nil, loops == animationLoops, completion == nil {
            if abs(animationSpeed - targetSpeed) > 0.001 {
                // 同一段动画只改速度：按已播进度重算起点，保持当前帧相位连续不跳帧
                let now = CACurrentMediaTime()
                let spent = max(0, now - animationStartTime) * animationSpeed
                animationStartTime = now - spent / targetSpeed
                animationSpeed = targetSpeed
            }
            return
        }
        guard let info = Self.animations[name], let sheet = loadSheet(name)?.cgImage else {
            stopAnimation()
            showFallbackFrame()
            if let completion {
                DispatchQueue.main.async { completion() }
            }
            return
        }
        let oldAnimationName = animationName
        let oldContents = spriteLayer.contents
        let oldContentsRect = spriteLayer.contentsRect
        displayLink?.invalidate()
        displayLink = nil
        animationName = name
        if oldAnimationName != name, !isComposing, visible {
            // 不同动作的显示尺寸可能不同（如飞扑要收小一点留出腾空高度），切换时重新算一次布局。
            setNeedsLayout()
        }
        animationFrameCount = info.frames
        animationFPS = info.fps
        animationSpeed = targetSpeed
        animationLoops = loops
        animationFrame = 0
        animationCompletion = completion
        animationStartTime = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spriteLayer.contents = sheet
        showCurrentFrame()
        CATransaction.commit()
        if oldAnimationName != name, oldAnimationName != "", let oldContents,
           !isComposing, visible, !isHidden {
            startCrossfade(from: oldContents, rect: oldContentsRect)
        }
        let link = CADisplayLink(target: self, selector: #selector(animationTick(_:)))
        if #available(iOS 15.0, *) {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 60)
        }
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func showFallbackFrame() {
        guard let image = loadFallbackImage()?.cgImage else { return }
        spriteLayer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        spriteLayer.contents = image
    }

    /// 雪碧图按 12 列（帧数不足 12 时按帧数铺满一行）排成网格，
    /// 避免 48 帧横排成 4992px 宽超过旧设备 4096 纹理上限而被驱动分块。
    private static let atlasColumns = 12

    private func showCurrentFrame() {
        guard animationFrameCount > 0 else { return }
        let cols = min(animationFrameCount, Self.atlasColumns)
        let rows = (animationFrameCount + cols - 1) / cols
        let col = animationFrame % cols
        let row = animationFrame / cols
        let rect = CGRect(x: CGFloat(col) / CGFloat(cols),
                          y: CGFloat(row) / CGFloat(rows),
                          width: 1.0 / CGFloat(cols),
                          height: 1.0 / CGFloat(rows))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spriteLayer.contentsRect = rect
        CATransaction.commit()
    }

    @objc private func animationTick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt: CGFloat
        if lastTickTimestamp > 0 {
            dt = CGFloat(min(max(now - lastTickTimestamp, 1.0 / 240.0), 1.0 / 30.0))
        } else {
            dt = 1.0 / 60.0
        }
        lastTickTimestamp = now
        advanceComposingFollow(dt: dt)
        advanceToolbarChase(dt: dt)
        guard animationFrameCount > 1, animationFPS > 0 else { return }
        let elapsed = max(0, now - animationStartTime) * max(animationSpeed, 0.01)
        let raw = Int(floor(elapsed * animationFPS + 0.0001))
        if raw < animationFrameCount {
            if raw != animationFrame {
                animationFrame = raw
                showCurrentFrame()
            }
            return
        }
        if animationLoops {
            // 用累计时间取模保持相位连续，不在每轮重设起点，避免循环处轻微顿挫
            let cycle = Double(animationFrameCount) / animationFPS
            let cycles = floor(elapsed / cycle)
            let phase = max(0, elapsed - cycles * cycle)
            let wrapped = Int(floor(phase * animationFPS + 0.0001)) % animationFrameCount
            if wrapped != animationFrame {
                animationFrame = max(0, wrapped)
                showCurrentFrame()
            }
            return
        }
        animationFrame = animationFrameCount - 1
        showCurrentFrame()
        displayLink?.invalidate()
        displayLink = nil
        let done = animationCompletion
        animationCompletion = nil
        done?()
    }

    private func stopAnimation() {
        displayLink?.invalidate()
        displayLink = nil
        animationCompletion = nil
        animationName = ""
        animationFrameCount = 0
        animationSpeed = 1
        lastTickTimestamp = 0
        crossfadeSnapshot?.removeFromSuperlayer()
        crossfadeSnapshot = nil
    }

    /// 动作切换的短交叉淡出：新动作立刻接管 spriteLayer，旧动作最后一帧作为快照
    /// 在 0.16s 内淡出，避免待机正面转身到侧面步态时轮廓硬切。
    private func startCrossfade(from oldContents: Any, rect: CGRect) {
        crossfadeSnapshot?.removeFromSuperlayer()
        crossfadeSnapshot = nil
        let snap = CALayer()
        snap.frame = spriteLayer.bounds
        snap.contents = oldContents
        snap.contentsRect = rect
        snap.contentsGravity = .resizeAspect
        snap.contentsScale = spriteLayer.contentsScale
        snap.magnificationFilter = .linear
        snap.minificationFilter = .linear
        snap.actions = ["contents": NSNull(), "contentsRect": NSNull(), "opacity": NSNull()]
        snap.opacity = 0
        spriteLayer.addSublayer(snap)
        crossfadeSnapshot = snap
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        snap.add(fade, forKey: "crossfade")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self, weak snap] in
            guard let snap else { return }
            snap.removeFromSuperlayer()
            if self?.crossfadeSnapshot === snap { self?.crossfadeSnapshot = nil }
        }
    }

    /// 组字态里小猫容器应处的 X：紧跟在编码末尾右侧（按猫身可见区域留缝，不压住编码）
    private func composingDesiredX(tailX: CGFloat) -> CGFloat {
        let gap = 3 + catSize.width * 0.16
        let (left, right) = walkLimits()
        return min(max(tailX + gap, left), right)
    }

    /// 由 CADisplayLink 每帧推进：打字时编码末尾右移 → 小猫朝右走；删编码左移 → 朝左走。
    /// 不依赖 UIView.animate，避免和键盘频繁布局打断；到达后切回待机帧。
    private func advanceComposingFollow(dt: CGFloat) {
        guard isComposing, enabled, visible, !isHidden, let tailX = composingTailX else { return }
        // 正在播放专属动作（转晕跌倒 / 开心反应）或长按连删惊慌时，不抢着切走路，动作结束再追上编码末尾
        if state == .acting || state == .panicking || state == .reacting { return }
        let desired = composingDesiredX(tailX: tailX)
        composingTargetX = desired
        let diff = desired - x
        let now = CACurrentMediaTime()
        let fastTyping = now < composingFastUntil
        if abs(diff) <= 0.4 {
            if state == .walking {
                x = desired
                catContainer.center.x = x + catSize.width / 2
                layoutBubble()
                state = .idle
                play("cat_idle", loops: true)
            }
            if state == .idle, !composingIsGrooming {
                scheduleComposingGroom()
            }
            return
        }
        cancelComposingGroom()
        let dir: CGFloat = diff > 0 ? 1 : -1
        // 编码栏里是小尺寸侧身小跑：放慢追随速度并匹配步频，不再用 280~430pt/s 推着走
        let moveSpeed: CGFloat = fastTyping ? 96 : 70
        let step = min(abs(diff), moveSpeed * dt)
        x += dir * step
        facing = dir
        catContainer.center.x = x + catSize.width / 2
        layoutBubble()
        let sheet = dir > 0 ? "cat_walk_r" : "cat_walk_l"
        // 走多少路就按多少路的速度播腿：避免位移过快而步频还是慢悠悠的，看起来像被推着走。
        let speed = walkPlaybackSpeed(pointsPerSecond: moveSpeed)
        if state != .walking || animationName != sheet || abs(animationSpeed - speed) > 0.08 {
            state = .walking
            play(sheet, loops: true, speed: speed)
        }
    }

    /// 让步频跟上水平移动速度：一个循环走约 0.75 倍猫高，按位移速度换算动画倍速。
    /// 同时限制最大倍速，避免超过屏幕刷新率导致帧被跳过、脚步反而抖。
    private func walkPlaybackSpeed(pointsPerSecond: CGFloat) -> Double {
        let info = Self.animations["cat_walk_r"] ?? (frames: 12, fps: 16)
        let cycleSeconds = Double(info.frames) / info.fps
        let stride = max(10, catSize.height * 0.75)
        let naturalSpeed = Double(stride) / cycleSeconds
        return min(max(Double(pointsPerSecond) / max(naturalSpeed, 1), 0.7), 3.4)
    }

    /// 停下打字后延迟一下，小猫坐下舔爪 / 踩奶一遍；期间继续打字会立刻打断并追上去
    private func scheduleComposingGroom() {
        guard composingGroomWork == nil, !composingIsGrooming, !composingIdleGroomed else { return }
        composingGroomGeneration += 1
        let generation = composingGroomGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.composingGroomGeneration == generation else { return }
            self.composingGroomWork = nil
            guard self.isComposing, self.enabled, self.visible, !self.isHidden,
                  self.state == .idle, !self.composingIsGrooming, let tail = self.composingTailX else { return }
            let desired = self.composingDesiredX(tailX: tail)
            guard abs(desired - self.x) <= 0.6 else { return }
            self.composingIsGrooming = true
            self.composingIdleGroomed = true
            let sheet = Bool.random() ? "cat_wash" : "cat_knead"
            self.play(sheet, loops: false) { [weak self] in
                guard let self, self.composingIsGrooming else { return }
                self.composingIsGrooming = false
                self.play("cat_idle", loops: true)
            }
        }
        composingGroomWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
    }

    private func cancelComposingGroom() {
        guard composingGroomWork != nil || composingIsGrooming else { return }
        composingGroomGeneration += 1
        composingGroomWork?.cancel()
        composingGroomWork = nil
        guard composingIsGrooming else { return }
        composingIsGrooming = false
        state = .idle
        play("cat_idle", loops: true)
    }

    // MARK: - 逗猫：点工具栏空白 → 追指针（或潜行接近小老鼠）→ 飞扑跳跃

    /// 用户点中空工具栏空白处：在点击位置放一个目标（激光红点 / 小鱼干轮换；猫角色每三次轮到一个
    /// 小老鼠）。猫朝目标跑过去，快要到达时飞扑跳跃到点击位置并落地；目标是小老鼠时先贴地潜行，
    /// 靠近后蹬地腾空扑过去，前爪落地时嘴里叼住小老鼠，停留一会儿再放下。
    func onToolbarTap(at point: CGPoint) {
        guard enabled, visible, !isHidden, !isComposing, bounds.width > 0, bounds.height > 0 else { return }
        cancelReaction()
        clearCaughtMouse()
        let (left, right) = walkLimits()
        let targetLeft = min(max(point.x - catSize.width / 2, left), right)
        let kind = nextTreatKind()
        beginChase(targetLeft: targetLeft, point: point, kind: kind)
    }

    /// 开始追目标（工具栏点击或猫自主发现小老鼠共用）：
    /// 小老鼠用贴地潜行循环，其他诱饵用大步跳跑循环；之后由 advanceToolbarChase 推进到飞扑。
    private func beginChase(targetLeft: CGFloat, point: CGPoint, kind: TreatKind) {
        chaseTargetX = targetLeft
        chaseTargetPoint = CGPoint(
            x: min(max(point.x, 8), max(8, bounds.width - 8)),
            y: min(max(point.y, 8), max(8, bounds.height - 8)))
        catContainer.transform = .identity
        clearBubble()
        chaseKind = kind == .mouse ? .mouse : .lure
        showTreat(at: chaseTargetPoint, kind: kind)
        chaseSpeed = 0
        state = .chasing
        facing = chaseTargetPoint.x >= x + catSize.width / 2 ? 1 : -1
        if chaseKind == .mouse {
            // 看见小老鼠：先伏低身体慢步潜行，靠近后由 advanceToolbarChase 切飞扑
            play(facing > 0 ? "cat_stalk_r" : "cat_stalk_l", loops: true)
            showBubble("盯——", duration: 1.0)
        } else {
            // 点击空白处是「追诱饵」而不是普通散步：切换 PawCursor 式大步跳跑循环，
            // 固定按原速播放（步幅本身已经拉大，不再套用小步走的 walkPlaybackSpeed）。
            play(facing > 0 ? "cat_gallop_r" : "cat_gallop_l", loops: true)
        }
    }

    /// 空闲时角色偶尔自己发现专属零食：在离当前位置较远的一侧生成目标并开始潜行突袭。
    private func startMouseAmbush() {
        guard enabled, visible, !isHidden, !isComposing, state == .idle,
              bounds.width > 140, bounds.height > 0 else { return }
        let (left, right) = walkLimits()
        guard right > left else { return }
        // 优先挑距离至少 60pt 的落点，保证能看清潜行段；实在没有就取较远的一端
        let farLeft = x >= (left + right) / 2
        let targetLeft = farLeft ? left + CGFloat.random(in: 0...max(0, min(24, (right - left) * 0.2))) : right - CGFloat.random(in: 0...max(0, min(24, (right - left) * 0.2)))
        let pointX = min(max(targetLeft + catSize.width / 2, 10), max(10, bounds.width - 10))
        beginChase(targetLeft: targetLeft,
                   point: CGPoint(x: pointX, y: bounds.height * 0.55),
                   kind: .mouse)
    }

    private func nextTreatKind() -> TreatKind {
        let kinds: [TreatKind] = coat.isCat ? [.dot, .fish, .mouse] : [.dot, .mouse]
        let kind = kinds[nextTreatIndex % kinds.count]
        nextTreatIndex += 1
        return kind
    }

    /// 空闲工具栏里追逗猫指针的速度：配合 8 帧 16fps 的大步跳跑循环，
    /// 0.5s 一个步幅约 110pt，既能明显看到蹬地腾空，又不会追得太拖沓。
    private static let toolbarChaseSpeed: CGFloat = 220
    /// 潜行接近小老鼠的速度：贴地匍匐但保持跟手，约 100pt/s 时常见 150~250pt 距离
    /// 1~2 秒逼近，随后 0.35 秒飞扑；配 12 帧 25fps 的潜行循环（约 0.48s 一循环）。
    private static let toolbarStalkSpeed: CGFloat = 100
    /// 开始飞扑的提前距离：蓄力扑击要留出约一个身位的腾空距离，不能贴到目标边上才起跳。
    /// 小老鼠按接近一个精灵宽度（约 1.4 个猫身宽）起扑；激光点/小鱼干稍近一些。
    private static let mousePounceDistance: CGFloat = 96
    private static let lurePounceDistance: CGFloat = 72

    /// 工具栏态所有动作统一使用的精灵缩放。相比旧的 1.25，留出约 16% 的上下余量，
    /// 给大步跳跑和飞扑的腾空帧预留空间；呼噜、洗脸等动作也用同一尺寸，避免缩放跳变。
    private static let toolbarSpriteScale: CGFloat = 1.08

    private func showTreat(at point: CGPoint, kind: TreatKind) {
        hideTreat()
        // 猎物按角色显示尺寸等比缩放（约 30% 精灵边长，与预览器 30/104 一致）：
        // 工具栏里猫本体只有约 30pt，旧版 22~26pt 的鱼/骨头几乎和猫一样大，显得不真实。
        let spriteSide = catSize.height > 0 ? catSize.height : 47
        let preySize = max(12, min(18, spriteSide * 0.30))
        switch kind {
        case .dot:
            treatDot.bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            treatDot.center = point
            treatDot.isHidden = false
            let pulse = CABasicAnimation(keyPath: "transform.scale")
            pulse.fromValue = 0.85
            pulse.toValue = 1.35
            pulse.duration = 0.55
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            treatDot.layer.add(pulse, forKey: "treat.pulse")
            let glow = CABasicAnimation(keyPath: "opacity")
            glow.fromValue = 1.0
            glow.toValue = 0.55
            glow.duration = 0.55
            glow.autoreverses = true
            glow.repeatCount = .infinity
            glow.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            treatDot.layer.add(glow, forKey: "treat.glow")
        case .fish:
            treatFish.bounds = CGRect(x: 0, y: 0, width: preySize, height: preySize)
            treatFish.center = point
            treatFish.isHidden = false
            let bob = CABasicAnimation(keyPath: "transform.translation.y")
            bob.fromValue = 0
            bob.toValue = -2.4
            bob.duration = 0.42
            bob.autoreverses = true
            bob.repeatCount = .infinity
            bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            treatFish.layer.add(bob, forKey: "treat.bob")
        case .mouse:
            treatMouse.bounds = CGRect(x: 0, y: 0, width: preySize, height: preySize)
            treatMouse.center = point
            treatMouse.isHidden = false
            // 小老鼠警觉地左右张望、轻微挪动，吸引猫去扑
            let peek = CAKeyframeAnimation(keyPath: "transform.translation.x")
            peek.values = [0, -1.6, 1.6, -1.0, 0]
            peek.duration = 0.9
            peek.repeatCount = .infinity
            peek.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            treatMouse.layer.add(peek, forKey: "treat.peek")
            let bob = CABasicAnimation(keyPath: "transform.translation.y")
            bob.fromValue = 0
            bob.toValue = -1.8
            bob.duration = 0.38
            bob.autoreverses = true
            bob.repeatCount = .infinity
            bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            treatMouse.layer.add(bob, forKey: "treat.bob")
        }
    }

    private func hideTreat() {
        treatDot.isHidden = true
        treatFish.isHidden = true
        treatMouse.isHidden = true
        treatDot.layer.removeAllAnimations()
        treatFish.layer.removeAllAnimations()
        treatMouse.layer.removeAllAnimations()
    }

    /// 嘴里叼住的小老鼠已经烘焙在 cat_catch_r/l 雪碧图里，这里只清理状态即可。
    private func clearCaughtMouse() {
        mouseCaught = false
    }

    /// 取消正在进行的追逗猫指针 / 飞扑（打字、组字、摸头、切角色、隐藏时都要收干净）
    private func cancelToolbarChase() {
        guard state == .chasing || state == .pouncing else { return }
        if state == .pouncing, let presentation = catContainer.layer.presentation() {
            x = presentation.position.x - catSize.width / 2
        }
        catContainer.layer.removeAllAnimations()
        catContainer.transform = .identity
        hideTreat()
        clearCaughtMouse()
        chaseSpeed = 0
        state = .idle
        if bounds.width > 0, bounds.height > 0 {
            // 飞扑途中被打断可能正悬在半空：清掉叠加的抛物线位移，落回统一中心线
            catContainer.center = CGPoint(x: x + catSize.width / 2, y: catCenterY())
            layoutBubble()
        }
    }

    /// 由 CADisplayLink 每帧推进：追指针时右/左走；进入起扑距离（小老鼠约 96pt、红点/小鱼约 72pt）便切飞扑，
    /// 同时沿水平方向滑到点击点（腾空姿态由侧面飞扑帧本身表现），落地收指针。
    /// 起跑用 chaseSpeed 做一小段加速，不再一帧内从静止跳到全速，动作更顺。
    private func advanceToolbarChase(dt: CGFloat) {
        guard enabled, visible, !isHidden, !isComposing else { return }
        switch state {
        case .chasing:
            let isMouse = chaseKind == .mouse
            let diff = chaseTargetX - x
            let stopDistance: CGFloat = isMouse ? Self.mousePounceDistance : Self.lurePounceDistance
            if abs(diff) <= stopDistance {
                startPounce()
                return
            }
            let dir: CGFloat = diff > 0 ? 1 : -1
            let targetSpeed = isMouse ? Self.toolbarStalkSpeed : Self.toolbarChaseSpeed
            chaseSpeed += (targetSpeed - chaseSpeed) * min(1, dt * 9)
            let maxStep = max(0, abs(diff) - stopDistance)
            let step = min(maxStep, chaseSpeed * dt)
            x += dir * step
            facing = dir
            catContainer.center = CGPoint(x: x + catSize.width / 2, y: catCenterY())
            layoutBubble()
            let sheet: String
            if isMouse {
                sheet = dir > 0 ? "cat_stalk_r" : "cat_stalk_l"
            } else {
                sheet = dir > 0 ? "cat_gallop_r" : "cat_gallop_l"
            }
            if animationName != sheet || !animationLoops {
                play(sheet, loops: true)
            }
        case .pouncing:
            pounceElapsed += TimeInterval(dt)
            let progress = min(1.0, pounceElapsed / max(0.1, pounceDuration))
            let p = CGFloat(progress)
            // easeInOutCubic：起跳与落地都减速，中途最快，比先快后慢更自然
            let eased: CGFloat = p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2
            x = pounceStartX + (chaseTargetX - pounceStartX) * eased
            // 飞扑雪碧图本身带腾空姿态；再叠加一点真实抛物线位移（小老鼠突袭略高一点）
            let lift: CGFloat = pounceIsMouseCatch ? 3.4 : 2.2
            let arc = CGFloat(sin(Double.pi * progress)) * lift
            catContainer.center = CGPoint(x: x + catSize.width / 2, y: catCenterY() - arc)
            // 突袭小老鼠：前爪落地前（约 72% 行程）收起诱饵，落地后切 cat_catch_r/l（嘴里已叼着）。
            if pounceIsMouseCatch, !mouseCaught, progress >= 0.72 {
                mouseCaught = true
                hideTreat()
                layoutBubble()
            }
            layoutBubble()
            if progress >= 1.0 {
                finishPounce()
            }
        default:
            break
        }
    }

    private func startPounce() {
        guard state == .chasing else { return }
        state = .pouncing
        pounceElapsed = 0
        pounceIsMouseCatch = chaseKind == .mouse
        mouseCaught = false
        facing = chaseTargetPoint.x >= x + catSize.width / 2 ? 1 : -1
        pounceStartX = x
        // 飞扑保持和待机相同尺寸，不做缩放；腾空由侧面飞扑帧本身表现
        catContainer.transform = .identity
        let sheet = facing > 0 ? "cat_pounce" : "cat_pounce_l"
        let info = Self.animations[sheet] ?? (frames: 12, fps: 24)
        pounceDuration = Double(info.frames) / info.fps
        // 结束同时挂到动画完成回调上：飞扑帧播完即使 displayLink 停了也会落回待机，
        // 不会卡在 .pouncing 冻住、逗猫指针留在屏幕上。
        play(sheet, loops: false) { [weak self] in
            self?.finishPounce()
        }
    }

    private func finishPounce() {
        guard state == .pouncing else { return }
        let wasMouse = pounceIsMouseCatch
        catContainer.transform = .identity
        x = chaseTargetX
        catContainer.center = CGPoint(x: x + catSize.width / 2, y: catCenterY())
        chaseSpeed = 0
        if wasMouse {
            hideTreat()
            mouseCaught = true
            // 咬住小老鼠后原地叼一会儿（cat_catch_r/l 里小老鼠与猫一起逐帧播放），再放下恢复待机
            state = .reacting
            play(facing > 0 ? "cat_catch_r" : "cat_catch_l", loops: true)
            showBubble("抓到啦！", duration: 1.2)
            scheduleReaction(delay: 1.8) { [weak self] in
                guard let self, self.state == .reacting else { return }
                self.clearCaughtMouse()
                self.state = .idle
                self.play("cat_idle", loops: true)
            }
        } else {
            hideTreat()
            state = .idle
            play("cat_idle", loops: true)
            showBubble(coat.voiceBubble, duration: 0.9)
        }
    }

    // MARK: - 布局与触摸边界

    override func layoutSubviews() {
        super.layoutSubviews()
        let height: CGFloat
        let centerY: CGFloat
        if isComposing {
            // 组字态：小猫缩小后待在顶部编码栏（音节条）里，不占候选行、不遮候选词
            height = max(16, min(stripHeight + 4, 24))
            centerY = stripHeight / 2
        } else {
            // 空闲态（含飞扑 / 跳跑 / 呼噜 / 摸头等所有工具栏动作）共用同一尺寸：
            // 旧版飞扑用 1.25、呼噜单独用 1.12，切换动作会忽大忽小。统一缩到 1.08 后，
            // 猫本体几乎垂直居中，上下各留出腾空余量，高姿态帧也不会顶到工具栏上缘。
            height = max(20, bounds.height * Self.toolbarSpriteScale)
            centerY = bounds.height / 2
        }
        // 正在走动（UIView 水平位移动画进行中）且尺寸/高度没变：键盘打字触发的
        // 反复 layoutSubviews 绝不能把 catContainer.center 写回起点，否则会一帧帧来回闪跳。
        let newSize = CGSize(width: height, height: height)
        if walkTargetX != nil {
            if newSize == catSize, abs(centerY - lastLayoutCenterY) < 0.1 {
                return
            }
            // 模式/尺寸变了（如进入组字态）：先按当前 presentation 位置冻结，再平滑切回待机
            if let presentation = catContainer.layer.presentation() {
                x = presentation.position.x - catSize.width / 2
            }
            catContainer.layer.removeAllAnimations()
            walkTargetX = nil
            state = .idle
            play("cat_idle", loops: true)
        }
        // 雪碧图每帧是 104×104 正方形，猫本体在画布内留了透明边距
        catSize = newSize
        catContainer.bounds = CGRect(origin: .zero, size: catSize)
        spriteLayer.frame = catContainer.bounds
        crossfadeSnapshot?.frame = spriteLayer.bounds
        if !didPlaceInitially, bounds.width > 0 {
            didPlaceInitially = true
            let (left, right) = walkLimits()
            x = left + (right - left) * startFraction
        }
        if pendingEntranceWake, bounds.width > 0, enabled, visible, !isHidden, !isComposing {
            pendingEntranceWake = false
            beginEntranceSequence()
        }
        if isComposing, let tailX = composingTailX {
            let desired = composingDesiredX(tailX: tailX)
            composingTargetX = desired
            if needsComposingSnap {
                needsComposingSnap = false
                x = desired
            }
        }
        clampPosition()
        catContainer.center = CGPoint(x: x + catSize.width / 2, y: centerY)
        lastLayoutCenterY = centerY
        layoutBubble()
    }

    /// 气泡：挂在猫脑袋旁边（优先右侧，右边放不下就翻到左侧），跟着猫的位置走；
    /// 不再把气泡硬塞到工具栏中间的“安全区”，也不会被猫容器或工具栏顶边裁掉。
    private func layoutBubble() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let text = bubble.text ?? ""
        let font = bubble.font ?? .systemFont(ofSize: 11, weight: .semibold)
        let textWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let bubbleW = min(max(22, textWidth + 10), max(22, bounds.width - 6))
        let bubbleH: CGFloat = 17
        let catCenter = catContainer.center
        // 取猫身体中部高度作为气泡中心；侧身走路时猫更宽，左右判断留出猫身宽度
        let bodyHalf = max(10, catSize.width * 0.30)
        let rightX = catCenter.x + bodyHalf + 2
        let leftX = catCenter.x - bodyHalf - 2 - bubbleW
        let absX: CGFloat
        if rightX + bubbleW <= bounds.width - 2 {
            absX = rightX
        } else if leftX >= 2 {
            absX = leftX
        } else {
            absX = min(max(2, bounds.width - 2 - bubbleW), max(2, catCenter.x - bubbleW / 2))
        }
        let absY = min(max(2, catCenter.y - bubbleH / 2), max(2, bounds.height - bubbleH - 2))
        bubble.frame = CGRect(x: absX, y: absY, width: bubbleW, height: bubbleH)
    }

    /// 可走动区间：空闲时避让左右工具按钮（按可见猫身而不是整张雪碧图留边）；
    /// 组字态沿编码栏整条走
    private func walkLimits() -> (left: CGFloat, right: CGFloat) {
        // 空闲态左侧只留 2pt 透明边距，让猫能真正走到工具栏最左边；
        // 左上角按钮区不靠边界避让（会留出 44pt 空隙），改由 hitTest 把按钮区触摸透传回工具栏。
        let leftReserve: CGFloat = isComposing ? 8 : 2
        let rightReserve: CGFloat = isComposing ? 8 : 48
        let leftVisible: CGFloat = isComposing ? 0.24 : 0.16
        let rightVisible: CGFloat = isComposing ? 0.78 : 0.82
        let left = barInset + leftReserve - catSize.width * leftVisible
        let right = max(left, bounds.width - barInset - rightReserve - catSize.width * rightVisible)
        return (left, right)
    }

    private func catCenterY() -> CGFloat {
        if isComposing { return stripHeight / 2 }
        // 与 layoutSubviews 的工具栏统一中心保持一致，避免飞扑/跳跑时上下跳动。
        return bounds.height / 2
    }

    private func clampPosition() {
        let (left, right) = walkLimits()
        x = min(max(x, left), right)
    }

    /// 只拦截猫身体那一小块矩形；其余位置返回 nil，让事件透传给候选栏 / 工具栏。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard enabled, !isHidden, isUserInteractionEnabled else { return nil }
        // 空闲态小猫会走到最左边，与工具栏左上角按钮重叠；按钮区内的触摸交还工具栏，
        // 保证齿轮 / 粘贴键始终可点，其余位置仍按猫身判定。
        if !isComposing, point.x <= (toolbar?.leftControlsMaxX ?? 0) { return nil }
        // 横屏分离中心列的紧凑工具栏按钮会铺满窄列，猫身下的任意图标按钮都优先把触摸还给工具栏
        if !isComposing, toolbar?.controlPointPassThrough(point) == true { return nil }
        // 雪碧图四周有透明边距，按可见猫身（而不是整张 104×104 画布）判定触摸；
        // UIView.animate 走动时 model center 已指向终点，必须用 presentation 层当前中心，
        // 否则猫还在半路、点击热区已经跳到终点，会抢走终点空白处的逗猫点击。
        let center = catContainer.layer.presentation()?.position ?? catContainer.center
        let currentFrame = CGRect(x: center.x - catSize.width / 2,
                                  y: center.y - catSize.height / 2,
                                  width: catSize.width,
                                  height: catSize.height)
        let body = currentFrame.inset(by: UIEdgeInsets(
            top: catSize.height * 0.10,
            left: catSize.width * 0.15,
            bottom: catSize.height * 0.04,
            right: catSize.width * 0.15))
        return body.contains(point) ? self : nil
    }

    // MARK: - 自主行为

    /// 每次唤起键盘的入场：先出现在工具栏最左边，随机做一个专属动作，
    /// 再往右走起来（伸懒腰醒来 / 开心转圈 / 喵一声 / 洗脸 / 踩奶 / 三连拍）
    private func beginEntranceSequence() {
        cancelReaction()
        let (left, _) = walkLimits()
        x = left + 1
        catContainer.transform = .identity
        state = .entrance
        clearBubble()
        if bounds.width > 0, bounds.height > 0 {
            let centerY = catCenterY()
            catContainer.center = CGPoint(x: x + catSize.width / 2, y: centerY)
            layoutBubble()
        }
        let entranceSheets = ["cat_wake", "cat_purr", "cat_meow", "cat_wash", "cat_knead", "cat_swat"]
        let sheet = entranceSheets.randomElement() ?? "cat_wake"
        if sheet == "cat_meow" { showBubble(coat.voiceBubble, duration: 0.9) }
        play(sheet, loops: false) { [weak self] in
            guard let self, self.state == .entrance, self.enabled, self.visible,
                  !self.isComposing, !self.isHidden else { return }
            self.state = .idle
            self.walkRightAfterWake()
        }
    }

    private func walkRightAfterWake() {
        let (_, right) = walkLimits()
        let span = right - x
        guard span > 30 else {
            state = .idle
            play("cat_idle", loops: true)
            return
        }
        let target = min(right, x + max(80, span * CGFloat.random(in: 0.45...0.65)))
        let duration = TimeInterval(min(2.6, max(1.6, Double((target - x) / 60.0))))
        walk(to: target, duration: duration)
    }

    private func chooseBehavior() {
        guard enabled, !isHidden, !isComposing, state == .idle,
              !UIAccessibility.isReduceMotionEnabled else { return }
        let r = Double.random(in: 0..<1)
        // 角色偶尔自己发现专属零食，跑一遍「潜行 → 蹬地腾空 → 落地叼住」完整动作
        if r < 0.08 {
            startMouseAmbush()
            return
        }
        let p = (r - 0.08) / 0.92
        if p < 0.28 {
            walkRandom()
        } else if p < 0.40 {
            pauseBriefly()
        } else if p < 0.52 {
            nap()
        } else if p < 0.64 {
            performIdleAction("cat_wash")
        } else if p < 0.76 {
            performIdleAction("cat_knead")
        } else if p < 0.83 {
            performIdleAction("cat_stumble")
        } else if p < 0.92 {
            performIdleAction("cat_swat")
        } else {
            performIdleAction("cat_meow")
        }
    }

    /// 播放一次性的专属动作（洗脸 / 踩奶 / 转晕跌倒 / 三连拍 / 喵一声），结束后回到待机
    private func performIdleAction(_ sheet: String) {
        cancelReaction()
        state = .acting
        // 叫声不再用雪碧图自带的顶部 MEOW 大字（会把整只猫缩小组进工具栏），
        // 改在猫侧边显示气泡，猫本体保持和待机完全相同的大小与位置。
        if sheet == "cat_meow" { showBubble(coat.voiceBubble, duration: 0.9) }
        play(sheet, loops: false) { [weak self] in
            guard let self, self.state == .acting else { return }
            self.state = .idle
            self.play("cat_idle", loops: true)
        }
    }

    private func walkRandom() {
        let (left, right) = walkLimits()
        let dir: CGFloat = Bool.random() ? 1 : -1
        let distance = CGFloat.random(in: isComposing ? 28...72 : 45...115)
        let target = min(max(x + dir * distance, left), right)
        walk(to: target, duration: TimeInterval.random(in: 0.9...1.9))
    }

    private func walk(to target: CGFloat, duration: TimeInterval) {
        guard abs(target - x) > 2 else { pauseBriefly(); return }
        state = .walking
        facing = target > x ? 1 : -1
        clearBubble()
        // 从正面待机平滑转身到 3/4 侧面步态，再切循环步态；末尾转身回正面待机
        let turnIn = facing > 0 ? "cat_turn_r" : "cat_turn_l"
        let walkSheet = facing > 0 ? "cat_walk_r" : "cat_walk_l"
        let startX = x
        // 先在原地播完转身帧，再开始水平位移和循环走路，避免没转完就横着滑走。
        let turnInfo = Self.animations[turnIn] ?? (frames: 10, fps: 20)
        let turnSeconds = Double(turnInfo.frames) / turnInfo.fps
        let walkSeconds = max(0.45, duration - TimeInterval(turnSeconds))
        play(turnIn, loops: false) { [weak self] in
            guard let self, self.state == .walking else { return }
            let avgSpeed = abs(target - startX) / CGFloat(max(walkSeconds, 0.1))
            self.play(walkSheet, loops: true, speed: self.walkPlaybackSpeed(pointsPerSecond: avgSpeed))
            UIView.animate(withDuration: walkSeconds, delay: 0,
                           options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction],
                           animations: { self.catContainer.center.x = target + self.catSize.width / 2 },
                           completion: { [weak self] finished in
                guard let self, finished, self.state == .walking else { return }
                self.walkTargetX = nil
                self.x = target
                self.state = .turning
                let turnOut = self.facing > 0 ? "cat_turn_r_front" : "cat_turn_l_front"
                self.play(turnOut, loops: false) { [weak self] in
                    guard let self, self.state == .turning else { return }
                    self.state = .idle
                    self.play("cat_idle", loops: true)
                }
            })
        }
        walkTargetX = target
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
            catContainer.center = CGPoint(x: x + catSize.width / 2, y: catCenterY())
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
        // 点猫一声「喵」：猫本体保持原大小，气泡显示在猫侧边；新角色用各自叫声
        performIdleAction("cat_meow")
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            cancelReaction()
            state = .petted
            showBubble("♡ 呼噜~", duration: 0)
            // Purr 会原地转满一整圈：正面、侧面、背面各角度都看得到
            play("cat_purr", loops: true)
            setNeedsLayout()
        case .ended, .cancelled:
            guard state == .petted else { return }
            clearBubble()
            state = .idle
            play("cat_idle", loops: true)
            setNeedsLayout()
        default:
            break
        }
    }

    // MARK: - 输入事件反馈

    func onKeyTap() {
        guard enabled, !isHidden, !isComposing else { return }
        if state == .napping {
            wakeFromNap()
            return
        }
        if state == .waking { return }
        let wasPetted = state == .petted
        cancelReaction()
        // 从长按呼噜切回普通尺寸时先完成重排，否则紧随其后的布局会把
        // 刚启动的 0.24s 小步反馈当成尺寸变化打断掉。
        if wasPetted { layoutIfNeeded() }
        state = .walking
        let (left, right) = walkLimits()
        var dir = facing
        if dir > 0 && x >= right - 0.5 { dir = -1 }
        else if dir < 0 && x <= left + 0.5 { dir = 1 }
        facing = dir
        let target = min(max(x + dir * CGFloat.random(in: 10...18), left), right)
        guard abs(target - x) > 0.5 else {
            state = .idle
            play("cat_idle", loops: true)
            return
        }
        let tapSpeed = abs(target - x) / 0.24
        play(facing > 0 ? "cat_walk_r" : "cat_walk_l", loops: true,
             speed: walkPlaybackSpeed(pointsPerSecond: tapSpeed))
        walkTargetX = target
        UIView.animate(withDuration: 0.24, delay: 0,
                       options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction],
                       animations: { self.catContainer.center.x = target + self.catSize.width / 2 },
                       completion: { [weak self] finished in
            guard let self, finished, self.state == .walking else { return }
            self.walkTargetX = nil
            self.x = target
            self.state = .turning
            let turnOut = self.facing > 0 ? "cat_turn_r_front" : "cat_turn_l_front"
            self.play(turnOut, loops: false) { [weak self] in
                guard let self, self.state == .turning else { return }
                self.state = .idle
                self.play("cat_idle", loops: true)
            }
        })
    }

    func onCommit() {
        guard enabled, !isHidden else { return }
        react(bubbleText: "叼走~", kind: .hop)
    }

    func onDelete() {
        guard enabled, !isHidden, !isComposing else { return }
        react(bubbleText: "!", kind: .startled)
    }

    /// 删除键左滑删除完 / 上滑清空后触发：原地转圈眼冒金星跌倒再爬起
    func onStumble() {
        guard enabled, visible, !isHidden else { return }
        performIdleAction("cat_stumble")
    }

    /// 普通按住删除键连删：每删一下更慌，原地小碎步 + 抖动；速度随连删次数加快
    func onRepeatDelete(count: Int) {
        guard enabled, visible, !isHidden, count > 0 else { return }
        if state != .panicking {
            cancelReaction()
            state = .panicking
            // 极小幅度的原地抖动，配合原地小碎步表现「慌」
            let shake = CABasicAnimation(keyPath: "transform.translation.x")
            shake.fromValue = -1.2
            shake.toValue = 1.2
            shake.duration = 0.055
            shake.autoreverses = true
            shake.repeatCount = .infinity
            catContainer.layer.add(shake, forKey: "panic.jitter")
        }
        let urgency = min(1.0, CGFloat(count) / 8.0)
        let speed = 1.25 + Double(urgency) * 1.35
        let sheet = facing > 0 ? "cat_walk_r" : "cat_walk_l"
        play(sheet, loops: true, speed: speed)
        showBubble(count >= 5 ? "!!!" : "!!", duration: 0.38)
    }

    /// 松开长按删除：删得少喘口气，删得多直接转晕跌倒
    func onEndRepeatDelete(count: Int) {
        guard state == .panicking else { return }
        catContainer.layer.removeAnimation(forKey: "panic.jitter")
        clearBubble()
        if count >= 6 {
            performIdleAction("cat_stumble")
            return
        }
        state = .reacting
        play("cat_idle", loops: true, speed: 2.4)
        showBubble("哈…哈", duration: 0.9)
        scheduleReaction(delay: 0.9) { [weak self] in
            guard let self, self.state == .reacting else { return }
            self.state = .idle
            self.play("cat_idle", loops: true)
        }
    }

    /// 删除键下滑撤销：开心地把字「叼回来」
    func onUndo() {
        guard enabled, visible, !isHidden else { return }
        react(bubbleText: "叼回来~", kind: .happy)
    }

    /// 中英切换 / Shift：复用正面转身帧做个小转身
    func onTurn() {
        guard enabled, visible, !isHidden, !isComposing else { return }
        if state == .entrance || state == .panicking { return }
        cancelReaction()
        state = .turning
        let sheet = facing > 0 ? "cat_turn_r_front" : "cat_turn_l_front"
        play(sheet, loops: false) { [weak self] in
            guard let self, self.state == .turning else { return }
            self.state = .idle
            self.play("cat_idle", loops: true)
        }
    }

    /// 空格弧滑扇形菜单弹出：好奇歪头「?」
    func onCurious() {
        guard enabled, visible, !isHidden else { return }
        cancelReaction()
        state = .reacting
        showBubble("?", duration: 0.8)
        let tilt: CGFloat = facing > 0 ? 0.16 : -0.16
        UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
            self.catContainer.transform = CGAffineTransform(rotationAngle: tilt)
        }, completion: { [weak self] _ in
            guard let self, self.state == .reacting else { return }
            UIView.animate(withDuration: 0.22, delay: 0.55, options: [.curveEaseInOut, .allowUserInteraction], animations: {
                self.catContainer.transform = .identity
            })
        })
        play("cat_idle", loops: true)
        scheduleReaction(delay: 0.95) { [weak self] in
            guard let self, self.state == .reacting else { return }
            self.state = .idle
            self.catContainer.transform = .identity
        }
    }

    /// 长按候选确认删除个人词条：嫌弃地挥爪拍走
    func onForgetWord() {
        guard enabled, visible, !isHidden else { return }
        cancelReaction()
        state = .acting
        showBubble("呸！", duration: 0.9)
        play("cat_swat", loops: false) { [weak self] in
            guard let self, self.state == .acting else { return }
            self.state = .idle
            self.play("cat_idle", loops: true)
        }
    }

    /// 点粘贴 / 剪贴板 / 常用语上屏：叼到小鱼干，开心蹦一下
    func onPaste() {
        guard enabled, visible, !isHidden, !isComposing else { return }
        react(bubbleText: "🐟 好吃~", kind: .happy)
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
        composingGroomGeneration += 1
        composingGroomWork?.cancel()
        composingGroomWork = nil
        composingIsGrooming = false
        let needsResize = state == .petted
        clearBubble()
        freezeWalkPosition()
        cancelToolbarChase()
        hideTreat()
        clearCaughtMouse()
        catContainer.layer.removeAllAnimations()
        catContainer.transform = .identity
        state = .idle
        if needsResize { setNeedsLayout() }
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
        layoutBubble()
        bubble.alpha = 1
        bubble.transform = .identity
        UIView.animate(withDuration: 0.25, delay: 0, options: [.allowUserInteraction], animations: {
            // 只做很小的上浮，避免贴顶时飘出工具栏被裁
            self.bubble.transform = CGAffineTransform(translationX: 0, y: -1.5)
        })
        guard duration > 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.35, animations: { self?.bubble.alpha = 0 })
        }
        bubbleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}