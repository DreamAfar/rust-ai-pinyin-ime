import UIKit

/// 没在输入时候选栏位置上的工具条：
/// - 默认：左边是快捷设置，中间状态文字，右边依次是剪贴板 / 常用语 / 语音 / 分离 / 收起键盘；
/// - 快捷设置面板展开时：左边变为返回 `<`，中间显示面板标题或提示，右边变为关闭 `⊗`。
///
/// 剪贴板和常用语**放在右边**、和语音键排在一起：它们打开后只占按键区，工具栏原样留着，
/// 再点一次同一颗键就收起来（和语音一样）。放在左边时离屏幕左缘太近，
/// 而且左侧被「齿轮」占着，用户点开面板后手会下意识回右上角找关闭。
///
/// 所有按钮的 frame 都在本视图 bounds 之内，并且**左右两端各留 `edgeInset` 的内缩**：
/// 屏幕边缘是系统手势区，落在那一带的触摸会被系统压住判定，轻点容易被吞掉
/// （齿轮在离左边缘 4pt 时就是这个症状：慢慢点也丢，按住却能触发）。
///
/// 内存读数不再占工具栏：它挂到空格键右下角去了（打字时工具栏会被候选栏顶掉，空格键始终在）。
/// 开关留在快捷设置面板里。
final class IdleToolbarView: UIView, UIGestureRecognizerDelegate {
    private let settingsButton = UIButton(type: .system)
    private let clipboardButton = UIButton(type: .system)
    private let phraseButton = UIButton(type: .system)
    private let statusLabel = UILabel()
    private let voiceButton = UIButton(type: .system)
    private let splitButton = UIButton(type: .system)
    private let dismissButton = UIButton(type: .system)

    var onToggleSettings: (() -> Void)?
    var onToggleClipboard: (() -> Void)?
    var onTogglePhrase: (() -> Void)?
    var onToggleVoice: (() -> Void)?
    var onToggleSplit: (() -> Void)?
    var onDismiss: (() -> Void)?

    private var isPanelOpen = false
    private var showsVoiceButton = false
    private var isVoiceActive = false
    private var showsSplitToggle = false
    private var isSplitActive = false
    /// 剪贴板 / 常用语面板开着时对应那颗键亮着（再点一次收起）
    private var isClipboardActive = false
    private var isPhraseActive = false
    /// 设置里关掉之后这两颗键不再显示（默认都显示）
    private var showsSettingsButton = true
    private var showsClipboardButton = true
    private var showsPhraseButton = true
    private var normalStatus = ""
    private var panelNotice: String?
    /// 快捷设置提示条可点击复制的完整文本（例如 tree_lm 加载失败原文）
    var noticeCopyText: String?
    /// 当前状态文字是不是「一次性提示」（见 `setStatus(_:transient:)`）
    private var isTransientStatus = false
    /// 扇形菜单展开时状态位由根视图的浮层胶囊占用，原来的状态文字先藏起来，避免两层字叠在一起
    private var isStatusSuppressed = false
    /// 提示自动淡出的待办；文字一变就换新的，旧的取消
    private var hideStatusWork: DispatchWorkItem?
    /// 工具栏空白处（状态文字区域）长按 2 秒打开快捷设置
    private let longPressSettings = UILongPressGestureRecognizer()
    /// 本次长按已经触发过打开面板：抬手时别再被 `touchesEnded` 当成「点空白」关回去
    private var longPressOpened = false

    /// 一次性提示停留多久后淡出
    private static let transientStatusDuration: TimeInterval = 1.0
    private static let transientStatusFadeDuration: TimeInterval = 0.25

    /// 左右两端的内缩，避开屏幕边缘的系统手势区。
    /// 曾经 14pt 太宽，收到 8pt；别再往 4pt 压 —— 齿轮在离边缘 4pt 时会被系统手势区
    /// 吞掉轻点（慢慢点也丢，按住才触发）。
    static let edgeInset: CGFloat = 8

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        // 这一排不是独占触摸区：工具栏上全是「点一下就切状态」的按钮，没有拖拽语义。
        // 以前给齿轮设了 `isExclusiveTouch`（想让它的触摸不被别的视图抢走），副作用是
        // 手指还压着齿轮时，同一窗口里其它手指的触摸会被整片丢掉 —— 快速连点、拇指换手、
        // 打字途中顺手点一下，都会表现成「点了像没点」。多指各自生效才是按键区一直以来的规则。
        isMultipleTouchEnabled = true

        settingsButton.tintColor = KeyboardTheme.keyText
        // 按下即响应：等抬手（touchUpInside）期间手指一动就被判成滑走，
        // 面板的打开 / 返回全靠这一颗键，不能有这样一段真空
        settingsButton.addAction(UIAction { [weak self] _ in self?.fire(.settings) }, for: .touchDown)
        addSubview(settingsButton)

        // 剪贴板 / 常用语：一按直达（要点两下才到的地方，用户就不会用）
        clipboardButton.tintColor = KeyboardTheme.keyText
        clipboardButton.setImage(
            KeyboardSymbolCache.image(named: "doc.on.clipboard", pointSize: 15.5), for: .normal)
        clipboardButton.accessibilityLabel = "剪贴板"
        clipboardButton.addAction(UIAction { [weak self] _ in self?.fire(.clipboard) }, for: .touchDown)
        addSubview(clipboardButton)

        phraseButton.tintColor = KeyboardTheme.keyText
        phraseButton.setImage(
            KeyboardSymbolCache.image(named: "text.bubble", pointSize: 15.5), for: .normal)
        phraseButton.accessibilityLabel = "常用语"
        phraseButton.addAction(UIAction { [weak self] _ in self?.fire(.phrase) }, for: .touchDown)
        addSubview(phraseButton)

        statusLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        statusLabel.textColor = KeyboardTheme.secondaryText
        // 诊断读数（内存 + 点击统计）一行放不下，会被截成「延 20…」—— 后面「卡120ms」整段看不到。
        // 改成两行、按字符断行（中文没有空格，`byWordWrapping` 断不开）。
        // 多行时 `adjustsFontSizeToFitWidth` 根本不生效，所以关掉它。
        statusLabel.numberOfLines = 2
        statusLabel.lineBreakMode = .byCharWrapping
        statusLabel.adjustsFontSizeToFitWidth = false
        statusLabel.isUserInteractionEnabled = true
        let noticeTap = UITapGestureRecognizer(target: self, action: #selector(copyNotice))
        noticeTap.cancelsTouchesInView = false
        statusLabel.addGestureRecognizer(noticeTap)
        addSubview(statusLabel)

        // 工具栏这一排全部按下即触发：这里没有需要「按住不放」的操作，
        // 多等一次抬手只会让点按变成「点了没反应」。
        voiceButton.addAction(UIAction { [weak self] _ in self?.fire(.voice) }, for: .touchDown)
        addSubview(voiceButton)

        splitButton.addAction(UIAction { [weak self] _ in self?.fire(.split) }, for: .touchDown)
        addSubview(splitButton)

        dismissButton.tintColor = KeyboardTheme.keyText
        dismissButton.addAction(UIAction { [weak self] _ in self?.fire(.dismiss) }, for: .touchDown)
        addSubview(dismissButton)

        // 工具栏空白处（状态文字那一带，不压在任何按钮上）按住 2 秒也能打开快捷设置：
        // 齿轮被设置藏掉之后，这里就是唯一的入口。按钮仍是按下即触发，长按不改变它们。
        longPressSettings.minimumPressDuration = 2.0
        longPressSettings.numberOfTouchesRequired = 1
        longPressSettings.delegate = self
        longPressSettings.addTarget(self, action: #selector(handleLongPressSettings(_:)))
        addGestureRecognizer(longPressSettings)

        applyAppearance()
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

    /// 剪贴板 / 常用语面板开着时把对应那颗键点亮（和语音键「正在用」的样子一致）
    func setToolControl(clipboardActive: Bool, phraseActive: Bool) {
        guard clipboardActive != isClipboardActive || phraseActive != isPhraseActive else { return }
        isClipboardActive = clipboardActive
        isPhraseActive = phraseActive
        applyAppearance()
    }

    /// 剪贴板 / 常用语两颗键显不显示（设置里可以关掉；默认都显示）
    func setToolButtons(visibleClipboard: Bool, visiblePhrase: Bool) {
        guard visibleClipboard != showsClipboardButton || visiblePhrase != showsPhraseButton else { return }
        showsClipboardButton = visibleClipboard
        showsPhraseButton = visiblePhrase
        applyAppearance()
    }

    /// 左上角快捷设置（齿轮）键显不显示（设置里可以关掉；面板展开时的返回箭头不受影响）
    func setSettingsControl(visible: Bool) {
        guard visible != showsSettingsButton else { return }
        showsSettingsButton = visible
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

    @objc private func copyNotice() {
        guard let text = noticeCopyText, !text.isEmpty else { return }
        UIPasteboard.general.string = text
        let previous = statusLabel.text
        statusLabel.text = "已复制完整错误"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, self.noticeCopyText == text else { return }
            statusLabel.text = previous
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    /// 扇形菜单的状态胶囊浮在状态槽位上时，暂时藏掉工具栏自己的状态文字，收起后恢复
    func setStatusSuppressed(_ suppressed: Bool) {
        guard suppressed != isStatusSuppressed else { return }
        isStatusSuppressed = suppressed
        statusLabel.isHidden = suppressed
    }

    private func applyAppearance() {
        if isPanelOpen {
            // 面板展开时这行字是面板标题 / 操作提示，要一直看得见
            hideStatusWork?.cancel()
            hideStatusWork = nil
            statusLabel.alpha = 1

            settingsButton.isHidden = false
            settingsButton.setImage(KeyboardSymbolCache.image(named: "chevron.left", pointSize: 16), for: .normal)
            settingsButton.accessibilityLabel = "返回键盘"

            voiceButton.isHidden = true
            splitButton.isHidden = true
            clipboardButton.isHidden = true
            phraseButton.isHidden = true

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
            settingsButton.isHidden = !showsSettingsButton
            settingsButton.setImage(KeyboardSymbolCache.image(named: "gearshape", pointSize: 16), for: .normal)
            settingsButton.accessibilityLabel = "快捷设置"

            clipboardButton.isHidden = !showsClipboardButton
            phraseButton.isHidden = !showsPhraseButton
            // 面板开着的那一颗点亮，再点一次就收起
            clipboardButton.tintColor = isClipboardActive ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
            phraseButton.tintColor = isPhraseActive ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
            clipboardButton.accessibilityValue = isClipboardActive ? "已展开" : nil
            phraseButton.accessibilityValue = isPhraseActive ? "已展开" : nil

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
        statusLabel.isHidden = isStatusSuppressed
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 所有按钮统一 48×48 正方形热区（≥ 44pt 最小点击尺寸），垂直居中。
        // 按钮本身透明、只有居中图标，所以热区变大不会改变外观。
        // 横屏工具栏高 46pt，按钮上下各溢出 1pt，被父视图 bounds 裁掉，实际命中 48×46。
        let side: CGFloat = 48
        let buttonY = (bounds.height - side) / 2
        // 左右两端各留 `edgeInset`：按钮不贴屏幕边缘（见类型注释）。
        // 左边只有齿轮（设置里关掉后整颗隐藏）；右边从右往左依次是 收起键盘 / 分离 / 语音 / 常用语 / 剪贴板，
        // 中间剩下的宽度归状态文字。
        if settingsButton.isHidden {
            settingsButton.frame = .zero
        } else {
            settingsButton.frame = CGRect(
                x: horizontalInset + Self.edgeInset,
                y: buttonY,
                width: side,
                height: side
            )
        }
        dismissButton.frame = CGRect(
            x: bounds.maxX - horizontalInset - Self.edgeInset - side,
            y: buttonY,
            width: side,
            height: side
        )
        var trailingLimitX = dismissButton.frame.minX
        for button in [splitButton, voiceButton, phraseButton, clipboardButton] {
            if button.isHidden {
                button.frame = .zero
            } else {
                button.frame = CGRect(
                    x: trailingLimitX - side, y: buttonY, width: side, height: side)
                trailingLimitX = button.frame.minX
            }
        }
        let labelX = settingsButton.isHidden
            ? horizontalInset + Self.edgeInset
            : settingsButton.frame.maxX + 4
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
        if longPressOpened {
            longPressOpened = false
            return
        }
        guard isPanelOpen, let touch = touches.first else { return }
        // 再判一次：万一某颗按钮没接住自己的触摸，冒泡上来也不该被当成「点空白」
        guard target(at: touch.location(in: self)) == nil else { return }
        onToggleSettings?()
    }

    /// 兜底：万一某颗按钮没接住自己的触摸（触摸落到了本视图而不是按钮上），按落点再路由一次。
    ///
    /// 落点确实在按钮上时 UIKit 会把触摸直接交给按钮，本方法根本不会被调用，所以不会重复触发；
    /// `touch.view === self` 再兜一层 —— 某些版本里 `UIControl` 会把 `touchesBegan` 往上传，
    /// 那样就会「按下 + 兜底」各触发一次，开关面板瞬间一开一关，看起来还是「点了没反应」。
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        if touches.first?.view === self {
            longPressOpened = false
        }
        guard let touch = touches.first, touch.view === self else { return }
        guard let hit = target(at: touch.location(in: self)) else { return }
        fire(hit)
    }

    // MARK: - 长按打开快捷设置

    /// 长按只在工具栏空白处、且面板没展开时生效；按在按钮上不触发（按钮自己按下即响应）
    /// 注意：`UIView` 本身就有同名方法 `gestureRecognizerShouldBegin(_:)`，必须带 `override`
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === longPressSettings else { return true }
        guard !isPanelOpen else { return false }
        return target(at: gestureRecognizer.location(in: self)) == nil
    }

    @objc private func handleLongPressSettings(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        guard !isPanelOpen, target(at: gesture.location(in: self)) == nil else { return }
        longPressOpened = true
        onToggleSettings?()
    }

    // MARK: - 触发

    /// 工具栏上的六颗键。路由和触发都走这一个枚举，避免「判定按名字、执行按按钮」两套逻辑对不上
    private enum Target {
        case settings, clipboard, phrase, voice, split, dismiss
    }

    private func fire(_ target: Target) {
        switch target {
        case .settings:
            onToggleSettings?()
        case .clipboard:
            onToggleClipboard?()
        case .phrase:
            onTogglePhrase?()
        case .voice:
            onToggleVoice?()
        case .split:
            onToggleSplit?()
        case .dismiss:
            // 面板展开时这一颗是「关闭设置」，回到键盘
            if isPanelOpen {
                onToggleSettings?()
            } else {
                onDismiss?()
            }
        }
    }

    /// 这个点落在哪颗键上（没落在任何一颗上返回 nil）
    private func target(at point: CGPoint) -> Target? {
        // 顺序和视觉上的层级无关：这几颗键的 frame 互不重叠，命中哪一颗都是唯一的
        let candidates: [(Target, UIButton)] = [
            (.settings, settingsButton),
            (.clipboard, clipboardButton),
            (.phrase, phraseButton),
            (.dismiss, dismissButton),
            (.voice, voiceButton),
            (.split, splitButton),
        ]
        for (target, button) in candidates where !button.isHidden && button.frame.contains(point) {
            return target
        }
        return nil
    }
}
