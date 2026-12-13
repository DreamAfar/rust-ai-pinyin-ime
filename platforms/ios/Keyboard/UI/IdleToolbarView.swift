import UIKit

/// 没在输入时候选栏位置上的工具条：
/// - 默认：左边是快捷设置按钮 + 状态文字，右边是收起键盘；
/// - 快捷设置面板展开时：左边变为返回 `<`，中间显示面板标题或提示，右边变为关闭 `⊗`（同元输入法两级防误触交互）。
final class IdleToolbarView: UIView {
    private let settingsButton = UIButton(type: .system)
    private let statusLabel = UILabel()
    private let voiceButton = UIButton(type: .system)
    private let splitButton = UIButton(type: .system)
    private let memoryButton = UIButton(type: .system)
    private let dismissButton = UIButton(type: .system)

    var onToggleSettings: (() -> Void)?
    var onToggleVoice: (() -> Void)?
    var onToggleSplit: (() -> Void)?
    var onToggleMemory: (() -> Void)?
    var onDismiss: (() -> Void)?

    private var isPanelOpen = false
    private var showsVoiceButton = false
    private var isVoiceActive = false
    private var showsSplitToggle = false
    private var isSplitActive = false
    private var showsMemoryButton = false
    private var isMemoryOn = false
    private var normalStatus = ""
    private var panelNotice: String?
    /// 当前状态文字是不是「一次性提示」（见 `setStatus(_:transient:)`）
    private var isTransientStatus = false
    /// 提示自动淡出的待办；文字一变就换新的，旧的取消
    private var hideStatusWork: DispatchWorkItem?
    /// 这一轮点击里「按下已经触发过」的键名，用来让抬手那次不重复触发（见 `attach`）
    private var firedOnDown: Set<String> = []

    /// 一次性提示停留多久后淡出
    private static let transientStatusDuration: TimeInterval = 1.0
    private static let transientStatusFadeDuration: TimeInterval = 0.25

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        // 这一排不是独占触摸区：工具栏上全是「点一下就切状态」的按钮，没有拖拽语义。
        // 之前给齿轮设了 `isExclusiveTouch`（想让它的触摸不被别的视图抢走），副作用是
        // 手指还压着齿轮时，同一窗口里其它手指的触摸会被整片丢掉 —— 快速连点、拇指换手、
        // 打字途中顺手点一下，都会表现成「点了像没点」。多指各自生效才是按键区一直以来的规则。
        isMultipleTouchEnabled = true

        settingsButton.tintColor = KeyboardTheme.keyText
        // 按下即响应：等抬手（touchUpInside）期间手指一动就被判成滑走，
        // 面板的打开 / 返回全靠这一颗键，不能有这样一段真空
        attach(settingsButton, "齿轮") { [weak self] in self?.onToggleSettings?() }
        addSubview(settingsButton)

        statusLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        statusLabel.textColor = KeyboardTheme.secondaryText
        // 诊断读数（内存 + 点击统计）一行放不下，会被截成「延 20…」—— 后面「卡120ms」整段看不到，
        // 而那正是判断「这个动作自己太重」的唯一依据，等于白测。
        // 改成两行、按字符断行（中文没有空格，`byWordWrapping` 断不开）。
        // 多行时 `adjustsFontSizeToFitWidth` 根本不生效，所以关掉它 ——
        // 原来那个 0.8 倍下限也只是让截断来得晚一点，仍然看不全。
        statusLabel.numberOfLines = 2
        statusLabel.lineBreakMode = .byCharWrapping
        statusLabel.adjustsFontSizeToFitWidth = false
        addSubview(statusLabel)

        // 工具栏这一排全部按下即触发：这里没有需要「按住不放」的操作，
        // 多等一次抬手只会让点按变成「点了没反应」。
        // 五颗键都过一遍点击读数，触点 / 响应才配得平（只包一部分的话，
        // 没包的那几颗会一直算成「到了没响应」）。
        attach(voiceButton, "语音") { [weak self] in self?.onToggleVoice?() }
        addSubview(voiceButton)

        attach(splitButton, "分离") { [weak self] in self?.onToggleSplit?() }
        addSubview(splitButton)

        // 诊断用：点一下在状态文字里显示键盘的 phys_footprint / 额度，再点一下收回去
        attach(memoryButton, "内存") { [weak self] in self?.onToggleMemory?() }
        addSubview(memoryButton)

        dismissButton.tintColor = KeyboardTheme.keyText
        attach(dismissButton, "收起键盘") { [weak self] in
            guard let self else { return }
            if self.isPanelOpen {
                self.onToggleSettings?()
            } else {
                self.onDismiss?()
            }
        }
        addSubview(dismissButton)

        applyAppearance()
    }

    /// 给一颗按钮接上「按下即响应，抬手兜底」。
    ///
    /// 两个事件都注册同一个回调：正常情况按下那一下就跑了，抬手这一次由 `firedOnDown` 挡掉；
    /// 万一按下这一下没派发到控件（正是「点了没反应」要修的那种），还有抬手这一次能救回来。
    /// 不用时间窗口去重 —— 用户连点可以快到 100ms 一次，窗口要么挡不住重复、要么吃掉连点。
    private func attach(_ button: UIButton, _ name: String, _ action: @escaping () -> Void) {
        button.addAction(UIAction { [weak self] _ in
            self?.trigger(name, onTouchDown: true, action)
        }, for: .touchDown)
        button.addAction(UIAction { [weak self] _ in
            self?.trigger(name, onTouchDown: false, action)
        }, for: .touchUpInside)
    }

    private func trigger(_ name: String, onTouchDown down: Bool, _ action: () -> Void) {
        if down {
            firedOnDown.insert(name)
        } else if firedOnDown.remove(name) != nil {
            // 按下那一下已经触发过，这次抬手属于同一次点击
            return
        }
        KeyboardTapDiagnostics.shared.runAction(name, action)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 设置状态栏文字。
    ///
    /// - `transient == true`：一次性提示（「中文 · AI选词已关闭」「基础词库，去 App 下载」等），
    ///   显示 `transientStatusDuration` 秒后淡出，把工具栏还给左边的齿轮和右边的收起键。
    ///   否则这行字会一直挂在候选栏位置上，既占地方又像是在报错。
    /// - `transient == false`：进行中的实时状态（触控板「左右滑动移动光标」、语音输入中），一直显示。
    ///
    /// 只有文字真的变了才重排计时：`render()` 每次按键都会调这里，
    /// 每次都重置的话提示永远等不到淡出。
    func setStatus(_ text: String, transient: Bool = false) {
        let changed = text != normalStatus || transient != isTransientStatus
        normalStatus = text
        isTransientStatus = transient
        if !isPanelOpen {
            statusLabel.text = text
        }
        guard changed else { return }
        scheduleStatusHide()
    }

    /// 按当前文字的性质安排淡出：面板展开中、或者这是实时状态时立刻恢复不透明并取消计时
    private func scheduleStatusHide() {
        hideStatusWork?.cancel()
        hideStatusWork = nil
        guard !isPanelOpen, isTransientStatus else {
            statusLabel.alpha = 1
            return
        }
        statusLabel.alpha = 1
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isPanelOpen, self.isTransientStatus else { return }
            UIView.animate(withDuration: Self.transientStatusFadeDuration) {
                self.statusLabel.alpha = 0
            }
        }
        hideStatusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.transientStatusDuration, execute: work)
    }

    func setSplitControl(visible: Bool, isSplit: Bool) {
        guard visible != showsSplitToggle || isSplit != isSplitActive else { return }
        showsSplitToggle = visible
        isSplitActive = isSplit
        applyAppearance()
    }

    func setVoiceControl(visible: Bool, active: Bool) {
        guard visible != showsVoiceButton || active != isVoiceActive else { return }
        showsVoiceButton = visible
        isVoiceActive = active
        applyAppearance()
    }

    /// 内存按钮：`visible` 决定显不显示，`active` 决定它是不是正亮着（状态文字里已经在显示占用）
    func setMemoryControl(visible: Bool, active: Bool) {
        guard visible != showsMemoryButton || active != isMemoryOn else { return }
        showsMemoryButton = visible
        isMemoryOn = active
        applyAppearance()
    }

    func setPanelOpen(_ open: Bool, notice: String? = nil) {
        guard open != isPanelOpen || notice != panelNotice else {
            // 面板状态没变：只保证文字是正常态，绝不碰淡出计时 ——
            // `render()` 每次按键都会调这里，重置计时的话提示永远等不到淡出
            if !open { statusLabel.text = normalStatus }
            return
        }
        isPanelOpen = open
        panelNotice = notice
        applyAppearance()
    }

    private func applyAppearance() {
        if isPanelOpen {
            // 面板展开时这行字是面板标题 / 操作提示，要一直看得见
            hideStatusWork?.cancel()
            hideStatusWork = nil
            statusLabel.alpha = 1

            settingsButton.setImage(KeyboardSymbolCache.image(named: "chevron.left", pointSize: 16), for: .normal)
            settingsButton.accessibilityLabel = "返回键盘"

            voiceButton.isHidden = true
            splitButton.isHidden = true
            memoryButton.isHidden = true

            dismissButton.setImage(KeyboardSymbolCache.image(named: "xmark.circle", pointSize: 17), for: .normal)
            dismissButton.accessibilityLabel = "关闭设置"

            if let notice = panelNotice, !notice.isEmpty {
                statusLabel.text = notice
                statusLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
                statusLabel.textColor = KeyboardTheme.pinnedText
            } else {
                statusLabel.text = "快捷设置"
                statusLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
                statusLabel.textColor = KeyboardTheme.keyText
            }
        } else {
            settingsButton.setImage(KeyboardSymbolCache.image(named: "gearshape", pointSize: 16), for: .normal)
            settingsButton.accessibilityLabel = "快捷设置"

            voiceButton.isHidden = !showsVoiceButton
            if showsVoiceButton {
                let symbol = isVoiceActive ? "mic.fill" : "mic"
                voiceButton.setImage(KeyboardSymbolCache.image(named: symbol, pointSize: 15.5), for: .normal)
                voiceButton.tintColor = isVoiceActive ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
                voiceButton.accessibilityLabel = isVoiceActive ? "完成语音输入" : "语音输入"
            }

            splitButton.isHidden = !showsSplitToggle
            if showsSplitToggle {
                let symbol = isSplitActive ? "rectangle.split.2x1.fill" : "rectangle.split.2x1"
                splitButton.setImage(KeyboardSymbolCache.image(named: symbol, pointSize: 15.5), for: .normal)
                splitButton.tintColor = isSplitActive ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
                splitButton.accessibilityLabel = isSplitActive ? "合并键盘" : "分离键盘"
                splitButton.accessibilityValue = isSplitActive ? "当前为两侧分离" : "当前为整排合并"
            }

            memoryButton.isHidden = !showsMemoryButton
            if showsMemoryButton {
                memoryButton.setImage(KeyboardSymbolCache.image(named: "memorychip", pointSize: 15.5), for: .normal)
                memoryButton.tintColor = isMemoryOn ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
                memoryButton.accessibilityLabel = isMemoryOn ? "隐藏内存占用" : "显示内存占用"
                if isMemoryOn {
                    memoryButton.accessibilityValue = KeyboardMemory.accessibilityText
                } else {
                    memoryButton.accessibilityValue = nil
                }
            }

            dismissButton.setImage(KeyboardSymbolCache.image(named: "keyboard.chevron.compact.down", pointSize: 16), for: .normal)
            dismissButton.accessibilityLabel = "收起键盘"

            statusLabel.text = normalStatus
            statusLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
            statusLabel.textColor = KeyboardTheme.secondaryText
            // 只有「还没排过淡出」才排（首次设置、从面板退回键盘）。
            // 展开 / 收起键盘、语音按钮显隐这类纯外观刷新不该把已经淡出的提示重新点亮。
            if hideStatusWork == nil {
                scheduleStatusHide()
            }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rightWidth: CGFloat = 48
        let splitWidth: CGFloat = 42
        let voiceWidth: CGFloat = 42
        let memoryWidth: CGFloat = 40
        let leftWidth: CGFloat = 42
        // 不再留底部「防误触死区」：那一小段不响应触摸，落在这里的点击直接丢给下层，
        // 用户只会觉得按钮时灵时不灵。这四个按钮的命中区就是它们各自的 frame。
        settingsButton.frame = CGRect(
            x: horizontalInset + 4,
            y: 0,
            width: leftWidth,
            height: bounds.height
        )
        dismissButton.frame = CGRect(
            x: bounds.maxX - horizontalInset - rightWidth,
            y: 0,
            width: rightWidth,
            height: bounds.height
        )
        var trailingLimitX = dismissButton.frame.minX
        if !splitButton.isHidden {
            splitButton.frame = CGRect(
                x: trailingLimitX - splitWidth,
                y: 0,
                width: splitWidth,
                height: bounds.height
            )
            trailingLimitX = splitButton.frame.minX
        } else {
            splitButton.frame = .zero
        }
        if !voiceButton.isHidden {
            voiceButton.frame = CGRect(
                x: trailingLimitX - voiceWidth,
                y: 0,
                width: voiceWidth,
                height: bounds.height
            )
            trailingLimitX = voiceButton.frame.minX
        } else {
            voiceButton.frame = .zero
        }
        if !memoryButton.isHidden {
            memoryButton.frame = CGRect(
                x: trailingLimitX - memoryWidth,
                y: 0,
                width: memoryWidth,
                height: bounds.height
            )
            trailingLimitX = memoryButton.frame.minX
        } else {
            memoryButton.frame = .zero
        }
        let labelX = settingsButton.frame.maxX + 4
        statusLabel.frame = CGRect(
            x: labelX,
            y: 0,
            width: max(0, trailingLimitX - labelX - 8),
            height: bounds.height
        )
    }

    /// 面板展开时，点工具栏的空白处（状态文字、按钮之间的缝）也返回键盘。
    ///
    /// 返回箭头在最左、关闭键在最右，中间这一大片原本是死的：用户点上去毫无反应，
    /// 就会以为「面板卡住了、关不掉」。落在按钮上的触摸由按钮自己消化，不会走到这里。
    ///
    /// 签名必须和 `UIResponder` 一致：`event` 是 `UIEvent?`（系统有时不传事件对象），
    /// 写成非可选会报 "cannot override instance method parameter of type 'UIEvent?'"。
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard isPanelOpen, let touch = touches.first else { return }
        // 再判一次：万一某颗按钮没接住自己的触摸，冒泡上来也不该被当成「点空白」
        guard touchTargetName(at: touch.location(in: self)) == nil else { return }
        onToggleSettings?()
    }

    /// 诊断用：本视图坐标系里的这个点落在哪颗按钮上（没落在按钮上返回 nil）。
    /// 状态文字、按钮之间的空隙都不算 —— 那里的点击本来就没有对应动作，
    /// 混进来会把「触点 / 响应」的对比搅浑。
    func touchTargetName(at point: CGPoint) -> String? {
        guard !isHidden, window != nil else { return nil }
        let targets: [(String, UIButton)] = [
            ("齿轮", settingsButton),
            ("收起键盘", dismissButton),
            ("语音", voiceButton),
            ("分离", splitButton),
            ("内存", memoryButton),
        ]
        for (name, button) in targets where !button.isHidden && button.frame.contains(point) {
            return name
        }
        return nil
    }
}
