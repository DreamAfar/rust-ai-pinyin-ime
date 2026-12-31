import UIKit

/// 没在输入时候选栏位置上的工具条：
/// - 默认：左边是快捷设置按钮 + 状态文字，右边是收起键盘；
/// - 快捷设置面板展开时：左边变为返回 `<`，中间显示面板标题或提示，右边变为关闭 `⊗`（同元输入法两级防误触交互）。
final class IdleToolbarView: UIView, UIGestureRecognizerDelegate {
    /// 折叠屏展开态右上角形态快捷切换按钮
    enum UnfoldedAccessory: Equatable {
        case hidden
        case splitKeyboard(isSplit: Bool)
        case nineKeyHandedness(rightHanded: Bool)
    }

    private let settingsButton = SafeHitButton(type: .system)
    /// 左上角的「粘贴」键：系统剪贴板里有文字时才出现，点一下直接贴上刚复制的内容（不走面板）
    private let pasteButton = SafeHitButton(type: .system)
    private let clipboardButton = SafeHitButton(type: .system)
    private let phraseButton = SafeHitButton(type: .system)
    private let statusLabel = UILabel()
    private let voiceButton = SafeHitButton(type: .system)
    private let splitButton = SafeHitButton(type: .system)
    /// 单手模式一键开关：竖屏整排全键盘空闲态显示在右侧（靠近拇指）
    private let oneHandButton = SafeHitButton(type: .system)
    private let dismissButton = UIButton(type: .system)

    var onToggleSettings: (() -> Void)?
    var onPasteFromClipboard: (() -> Void)?
    var onToggleClipboard: (() -> Void)?
    var onTogglePhrase: (() -> Void)?
    var onToggleVoice: (() -> Void)?
    var onToggleSplit: (() -> Void)?
    var onToggleOneHand: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onSelectIdlePrediction: ((String) -> Void)?
    /// 点中工具栏空白区域（没点中任何按钮 / 联想词 / 滚动区）：用于逗猫，坐标是工具栏自身坐标
    var onTapBlankArea: ((CGPoint) -> Void)?

    private var isPanelOpen = false
    private var showsVoiceButton = false
    /// 剪贴板里有文字时才显示左上角的「粘贴」键；它和右侧的剪贴板面板键是两件事
    private var showsPasteButton = false
    /// 剪贴板 / 常用语键：设置里关掉就不显示；面板展开时对应键点亮，再点一次收起
    private var showsClipboardButton = false
    private var showsPhraseButton = false
    private var isClipboardActive = false
    private var isPhraseActive = false
    /// 左上角快捷设置（齿轮）键是否显示；面板展开时的返回箭头不受影响
    private var showsSettingsButton = true
    private var isVoiceActive = false
    private var showsOneHandButton = false
    private var isOneHandActive = false
    private var oneHandRightHanded = true
    private var unfoldedAccessory: UnfoldedAccessory = .hidden
    private var normalStatus = ""
    private var panelNotice: String?
    /// 扇形菜单状态胶囊浮在状态槽位上时，暂时藏掉工具栏自己的状态文字（收起后恢复）
    private var isStatusSuppressed = false
    /// 候选栏小猫开启并占着工具栏时，收起状态文字与空闲联想词，避免和猫叠在一起；
    /// 快捷设置面板展开后的标题 / 提示不受影响
    private var hidesStatusForCompanion = false
    private var idlePredictions: [String] = []
    /// 仅在开启「空闲态显示下一词联想」且有词可展时按需创建，关闭状态下零冷启动视图开销
    private var predictionScrollView: TouchCancellingScrollView?
    private static let predictionFont = UIFont.systemFont(ofSize: 16, weight: .regular)
    private var predictionButtons: [SafeHitButton] = []

    /// 左上角按钮区右边界（齿轮 + 可能出现的粘贴键），供候选栏小猫透传按钮区触摸。
    var leftControlsMaxX: CGFloat {
        if compact {
            return [settingsButton, pasteButton].filter { !$0.isHidden }.map { $0.frame.maxX }.max() ?? 0
        }
        let leading = horizontalInset + 4
        let width: CGFloat = 42
        if showsSettingsButton {
            return showsPasteButton ? leading + width * 2 : leading + width
        }
        return showsPasteButton ? leading + width : 0
    }

    private var allControlButtons: [UIButton] {
        [settingsButton, pasteButton, clipboardButton, phraseButton, voiceButton, splitButton,
         oneHandButton, dismissButton]
    }

    /// 小猫覆盖在紧凑工具条上时，把落在任意可见按钮上的触摸透传回工具栏。
    func controlPointPassThrough(_ point: CGPoint) -> Bool {
        allControlButtons.contains { !$0.isHidden && $0.frame.contains(point) }
    }

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    /// 横屏分离中心列的紧凑工具条：去掉中间状态文字，把可见图标按键按可用宽度均分排布。
    /// 中心列通常只有约 200–280pt，原来的左右分组布局会互相重叠。
    var compact = false {
        didSet { if compact != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        settingsButton.tintColor = KeyboardTheme.keyText
        settingsButton.addAction(UIAction { [weak self] _ in self?.onToggleSettings?() }, for: .touchUpInside)
        addSubview(settingsButton)

        // 粘贴键紧挨着齿轮靠左对齐：剪贴板里有东西时一眼就能看到，点一下直接上屏。
        // 用「实心剪贴板」和右侧面板的「空心剪贴板」区分：实心 = 有内容、点了就贴上
        pasteButton.tintColor = KeyboardTheme.accent
        pasteButton.setImage(
            KeyboardSymbolCache.image(named: "doc.on.clipboard.fill", pointSize: 15.5)
                ?? KeyboardSymbolCache.image(named: "doc.on.clipboard", pointSize: 15.5),
            for: .normal)
        pasteButton.accessibilityLabel = "粘贴"
        pasteButton.accessibilityHint = "贴上刚才复制的内容"
        pasteButton.accessibilityIdentifier = "toolbarPaste"
        pasteButton.addAction(UIAction { [weak self] _ in self?.onPasteFromClipboard?() }, for: .touchUpInside)
        addSubview(pasteButton)

        clipboardButton.tintColor = KeyboardTheme.keyText
        clipboardButton.setImage(
            KeyboardSymbolCache.image(named: "doc.on.clipboard", pointSize: 15.5), for: .normal)
        clipboardButton.accessibilityLabel = "剪贴板"
        clipboardButton.addAction(UIAction { [weak self] _ in self?.onToggleClipboard?() }, for: .touchUpInside)
        addSubview(clipboardButton)

        phraseButton.tintColor = KeyboardTheme.keyText
        phraseButton.setImage(
            KeyboardSymbolCache.image(named: "text.bubble", pointSize: 15.5), for: .normal)
        phraseButton.accessibilityLabel = "常用语"
        phraseButton.addAction(UIAction { [weak self] _ in self?.onTogglePhrase?() }, for: .touchUpInside)
        addSubview(phraseButton)

        statusLabel.font = .systemFont(ofSize: 13, weight: .regular)
        statusLabel.textColor = KeyboardTheme.secondaryText
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.8
        addSubview(statusLabel)

        voiceButton.addAction(UIAction { [weak self] _ in self?.onToggleVoice?() }, for: .touchUpInside)
        addSubview(voiceButton)

        splitButton.addAction(UIAction { [weak self] _ in self?.onToggleSplit?() }, for: .touchUpInside)
        addSubview(splitButton)

        oneHandButton.tintColor = KeyboardTheme.keyText
        oneHandButton.setImage(
            KeyboardSymbolCache.image(named: "hand.point.up.left", pointSize: 15.5), for: .normal)
        oneHandButton.accessibilityLabel = "开启单手模式"
        oneHandButton.addAction(UIAction { [weak self] _ in self?.onToggleOneHand?() }, for: .touchUpInside)
        addSubview(oneHandButton)

        dismissButton.tintColor = KeyboardTheme.keyText
        dismissButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.isPanelOpen {
                self.onToggleSettings?()
            } else {
                self.onDismiss?()
            }
        }, for: .touchUpInside)
        addSubview(dismissButton)

        applyAppearance()

        // 空白区域的逗猫点击：不吃掉按钮触摸，只观察没有落到控件上的轻点
        let blankTap = UITapGestureRecognizer(target: self, action: #selector(handleBlankAreaTap(_:)))
        blankTap.cancelsTouchesInView = false
        blankTap.delegate = self
        addGestureRecognizer(blankTap)
    }

    @objc private func handleBlankAreaTap(_ gesture: UITapGestureRecognizer) {
        guard !isPanelOpen, gesture.state == .ended else { return }
        onTapBlankArea?(gesture.location(in: self))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        guard let view = touch.view else { return false }
        // 按钮 / 联想词等控件正常响应，不当作逗猫点击
        return !(view is UIControl) && !(view is UIScrollView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setStatus(_ text: String) {
        normalStatus = text
        if !isPanelOpen {
            statusLabel.text = text
        }
    }

    func setSplitControl(visible: Bool, isSplit: Bool) {
        setUnfoldedAccessory(visible ? .splitKeyboard(isSplit: isSplit) : .hidden)
    }

    /// 单手模式一键开关：空闲工具栏右侧显示（靠近拇指），点一下开 / 关，图标与高亮反映当前状态
    func setOneHandControl(visible: Bool, active: Bool, rightHanded: Bool = true) {
        guard visible != showsOneHandButton || active != isOneHandActive
                || rightHanded != oneHandRightHanded else { return }
        showsOneHandButton = visible
        isOneHandActive = active
        oneHandRightHanded = rightHanded
        applyAppearance()
    }

    func setUnfoldedAccessory(_ accessory: UnfoldedAccessory) {
        guard accessory != unfoldedAccessory else { return }
        unfoldedAccessory = accessory
        applyAppearance()
    }

    /// 左上角快捷设置（齿轮）键显不显示；面板展开时的返回箭头不受影响
    func setSettingsControl(visible: Bool) {
        guard visible != showsSettingsButton else { return }
        showsSettingsButton = visible
        applyAppearance()
        setNeedsLayout()
    }

    /// 左上角「粘贴」键显隐：系统剪贴板里有可粘贴的文字时由控制器打开。
    /// 隐藏时它不占位，状态文字的起点自动回到齿轮右边
    func setPasteControl(visible: Bool) {
        guard visible != showsPasteButton else { return }
        showsPasteButton = visible
        applyAppearance()
    }

    /// 剪贴板键显隐与展开态（与语音键一样，再点一次收起）
    func setClipboardControl(visible: Bool, active: Bool) {
        guard visible != showsClipboardButton || active != isClipboardActive else { return }
        showsClipboardButton = visible
        isClipboardActive = active
        applyAppearance()
    }

    /// 常用语键显隐与展开态
    func setPhraseControl(visible: Bool, active: Bool) {
        guard visible != showsPhraseButton || active != isPhraseActive else { return }
        showsPhraseButton = visible
        isPhraseActive = active
        applyAppearance()
    }

    func setVoiceControl(visible: Bool, active: Bool) {
        guard visible != showsVoiceButton || active != isVoiceActive else { return }
        showsVoiceButton = visible
        isVoiceActive = active
        applyAppearance()
    }

    func setPanelOpen(_ open: Bool, notice: String? = nil) {
        guard open != isPanelOpen || notice != panelNotice else {
            if !open { statusLabel.text = normalStatus }
            return
        }
        isPanelOpen = open
        panelNotice = notice
        applyAppearance()
    }

    /// 设置直板/常规空闲态顶栏的下一词联想列表；传空数组时恢复展示原状态文字
    func setIdlePredictions(_ words: [String]) {
        guard words != idlePredictions else { return }
        idlePredictions = words
        rebuildPredictionButtonsIfNeeded()
        updateMiddleVisibility()
        setNeedsLayout()
    }

    private func ensurePredictionScrollView() -> TouchCancellingScrollView {
        if let existing = predictionScrollView { return existing }
        let scroll = TouchCancellingScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.delaysContentTouches = false
        scroll.accessibilityIdentifier = "idlePredictionScroll"
        addSubview(scroll)
        predictionScrollView = scroll
        return scroll
    }

    private func rebuildPredictionButtonsIfNeeded() {
        guard !idlePredictions.isEmpty else {
            for btn in predictionButtons { btn.isHidden = true }
            return
        }
        let scroll = ensurePredictionScrollView()
        while predictionButtons.count < idlePredictions.count {
            let button = SafeHitButton(type: .system)
            button.titleLabel?.font = Self.predictionFont
            button.setTitleColor(KeyboardTheme.keyText, for: .normal)
            button.backgroundColor = KeyboardTheme.panelCard
            button.layer.cornerRadius = 8
            button.layer.cornerCurve = .continuous
            let idx = predictionButtons.count
            button.addAction(UIAction { [weak self] _ in
                guard let self, idx < self.idlePredictions.count else { return }
                self.onSelectIdlePrediction?(self.idlePredictions[idx])
            }, for: .touchUpInside)
            scroll.addSubview(button)
            predictionButtons.append(button)
        }
        for (idx, button) in predictionButtons.enumerated() {
            if idx < idlePredictions.count {
                let word = idlePredictions[idx]
                button.isHidden = false
                button.setTitle(word, for: .normal)
                button.accessibilityLabel = word
                button.accessibilityIdentifier = "idlePrediction-\(idx)"
            } else {
                button.isHidden = true
            }
        }
        scroll.setContentOffset(.zero, animated: false)
    }

    private func updateMiddleVisibility() {
        let showPredictions = !isPanelOpen && !idlePredictions.isEmpty
        let hideForCompanion = hidesStatusForCompanion && !isPanelOpen
        // 扇形菜单胶囊浮上来时连状态文字一起藏掉，避免两层字叠在顶部条正中
        statusLabel.isHidden = showPredictions || isStatusSuppressed || hideForCompanion
        predictionScrollView?.isHidden = !showPredictions || isStatusSuppressed || hideForCompanion
    }

    /// 扇形菜单状态胶囊出现 / 消失时调用：藏掉 / 恢复工具栏状态文字与联想词。
    func setStatusSuppressed(_ suppressed: Bool) {
        guard suppressed != isStatusSuppressed else { return }
        isStatusSuppressed = suppressed
        updateMiddleVisibility()
        setNeedsLayout()
    }

    /// 候选栏小猫可见时把工具栏中间区域让给小猫（面板展开后的标题不受影响）。
    func setCompanionHidesStatus(_ hide: Bool) {
        guard hide != hidesStatusForCompanion else { return }
        hidesStatusForCompanion = hide
        updateMiddleVisibility()
        setNeedsLayout()
    }

    private func applyAppearance() {
        if isPanelOpen {
            settingsButton.setImage(KeyboardSymbolCache.image(named: "chevron.left", pointSize: 16), for: .normal)
            settingsButton.accessibilityLabel = "返回键盘"

            clipboardButton.isHidden = true
            phraseButton.isHidden = true
            voiceButton.isHidden = true
            splitButton.isHidden = true
            oneHandButton.isHidden = true
            pasteButton.isHidden = true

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
            settingsButton.isHidden = !showsSettingsButton

            pasteButton.isHidden = !showsPasteButton

            clipboardButton.isHidden = !showsClipboardButton
            if showsClipboardButton {
                clipboardButton.tintColor = isClipboardActive ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
                clipboardButton.accessibilityValue = isClipboardActive ? "已展开" : nil
            }

            phraseButton.isHidden = !showsPhraseButton
            if showsPhraseButton {
                phraseButton.tintColor = isPhraseActive ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
                phraseButton.accessibilityValue = isPhraseActive ? "已展开" : nil
            }

            voiceButton.isHidden = !showsVoiceButton
            if showsVoiceButton {
                let symbol = isVoiceActive ? "mic.fill" : "mic"
                voiceButton.setImage(KeyboardSymbolCache.image(named: symbol, pointSize: 15.5), for: .normal)
                voiceButton.tintColor = isVoiceActive ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
                voiceButton.accessibilityLabel = isVoiceActive ? "完成语音输入" : "语音输入"
            }

            switch unfoldedAccessory {
            case .hidden:
                splitButton.isHidden = true
            case .splitKeyboard(let isSplit):
                splitButton.isHidden = false
                let symbol = isSplit ? "rectangle.split.2x1.fill" : "rectangle.split.2x1"
                splitButton.setImage(KeyboardSymbolCache.image(named: symbol, pointSize: 15.5), for: .normal)
                splitButton.tintColor = isSplit ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
                splitButton.accessibilityLabel = isSplit ? "合并键盘" : "分离键盘"
                splitButton.accessibilityValue = isSplit ? "当前为两侧分离" : "当前为整排合并"
            case .nineKeyHandedness(let rightHanded):
                splitButton.isHidden = false
                splitButton.setImage(KeyboardSymbolCache.image(named: "arrow.left.arrow.right", pointSize: 15), for: .normal)
                splitButton.tintColor = KeyboardTheme.keyText
                splitButton.accessibilityLabel = "切换左右手九宫格"
                splitButton.accessibilityValue = rightHanded ? "当前九宫格居右" : "当前九宫格居左"
            }

            oneHandButton.isHidden = !showsOneHandButton
            if showsOneHandButton {
                oneHandButton.setImage(
                    KeyboardSymbolCache.image(named: "hand.point.up.left", pointSize: 15.5), for: .normal)
                oneHandButton.tintColor = isOneHandActive ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
                oneHandButton.accessibilityLabel = isOneHandActive ? "关闭单手模式" : "开启单手模式"
                oneHandButton.accessibilityValue = isOneHandActive
                    ? (oneHandRightHanded ? "当前右手模式" : "当前左手模式") : nil
            }

            dismissButton.setImage(KeyboardSymbolCache.image(named: "keyboard.chevron.compact.down", pointSize: 16), for: .normal)
            dismissButton.accessibilityLabel = "收起键盘"

            statusLabel.text = normalStatus
            statusLabel.font = .systemFont(ofSize: 13, weight: .regular)
            statusLabel.textColor = KeyboardTheme.secondaryText
        }
        updateMiddleVisibility()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if compact {
            layoutCompact()
            return
        }
        let rightWidth: CGFloat = 48
        let splitWidth: CGFloat = 42
        let voiceWidth: CGFloat = 42
        let phraseWidth: CGFloat = 42
        let clipboardWidth: CGFloat = 42
        let pasteWidth: CGFloat = 42
        let leftWidth: CGFloat = 42
        let deadZone: CGFloat = isPanelOpen ? 0 : (bounds.height >= 46 ? 6 : 3)
        // 视觉上与文字、右侧收起按钮严格同高垂直居中；未展开面板时底部留出 6pt 防误触死区，避免敲击正下方首行键时误触
        settingsButton.bottomDeadZone = deadZone
        pasteButton.bottomDeadZone = deadZone
        clipboardButton.bottomDeadZone = deadZone
        phraseButton.bottomDeadZone = deadZone
        voiceButton.bottomDeadZone = deadZone
        splitButton.bottomDeadZone = deadZone
        oneHandButton.bottomDeadZone = deadZone
        settingsButton.frame = CGRect(
            x: horizontalInset + 4,
            y: 0,
            width: leftWidth,
            height: bounds.height
        )
        // 粘贴键靠左对齐在齿轮右边；齿轮被设置关掉时它就是最左边那一颗
        if !pasteButton.isHidden {
            pasteButton.frame = CGRect(
                x: settingsButton.isHidden ? horizontalInset + 4 : settingsButton.frame.maxX,
                y: 0,
                width: pasteWidth,
                height: bounds.height
            )
        } else {
            pasteButton.frame = .zero
        }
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
        if !oneHandButton.isHidden {
            oneHandButton.frame = CGRect(
                x: trailingLimitX - splitWidth,
                y: 0,
                width: splitWidth,
                height: bounds.height
            )
            trailingLimitX = oneHandButton.frame.minX
        } else {
            oneHandButton.frame = .zero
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
        if !phraseButton.isHidden {
            phraseButton.frame = CGRect(
                x: trailingLimitX - phraseWidth,
                y: 0,
                width: phraseWidth,
                height: bounds.height
            )
            trailingLimitX = phraseButton.frame.minX
        } else {
            phraseButton.frame = .zero
        }
        if !clipboardButton.isHidden {
            clipboardButton.frame = CGRect(
                x: trailingLimitX - clipboardWidth,
                y: 0,
                width: clipboardWidth,
                height: bounds.height
            )
            trailingLimitX = clipboardButton.frame.minX
        } else {
            clipboardButton.frame = .zero
        }
        let labelX: CGFloat
        if !pasteButton.isHidden {
            labelX = pasteButton.frame.maxX + 4
        } else if settingsButton.isHidden {
            labelX = horizontalInset + 4
        } else {
            labelX = settingsButton.frame.maxX + 4
        }
        let middleRect = CGRect(
            x: labelX,
            y: 0,
            width: max(0, trailingLimitX - labelX - 8),
            height: bounds.height
        )
        statusLabel.frame = middleRect
        if let scroll = predictionScrollView, !scroll.isHidden {
            scroll.frame = middleRect
            let pillH = max(24, min(32, bounds.height - 10))
            let pillY = floor((bounds.height - pillH) / 2)
            let gap: CGFloat = 6
            var x: CGFloat = 0
            for idx in 0..<idlePredictions.count where idx < predictionButtons.count {
                let btn = predictionButtons[idx]
                btn.bottomDeadZone = deadZone > 0 ? 3 : 0
                let textW = ceil((idlePredictions[idx] as NSString).size(withAttributes: [.font: Self.predictionFont]).width)
                let w = max(38, textW + 20)
                btn.frame = CGRect(x: x, y: pillY, width: w, height: pillH)
                x += w + gap
            }
            scroll.contentSize = CGSize(width: max(0, x - gap), height: middleRect.height)
        }
    }

    /// 紧凑布局：仅图标，无状态文字 / 联想词区域。
    /// 对齐方式与竖屏整排工具栏一致：设置/粘贴贴左，剪贴板/常用语/语音/分离/收起贴右，
    /// 不再把整组按钮居中（横屏分离键盘中间列变宽后居中会显得两边悬空）。
    private func layoutCompact() {
        let deadZone: CGFloat = isPanelOpen ? 0 : (bounds.height >= 46 ? 6 : 3)
        let safeButtons: [SafeHitButton] = [settingsButton, pasteButton, clipboardButton,
                                            phraseButton, voiceButton, splitButton, oneHandButton]
        for button in safeButtons { button.bottomDeadZone = deadZone }
        let allControls: [UIButton] = [settingsButton, pasteButton, clipboardButton,
                                       phraseButton, voiceButton, splitButton, oneHandButton, dismissButton]
        let controls = allControls.filter { !$0.isHidden }
        let available = max(0, bounds.width - 2 * horizontalInset)
        guard !controls.isEmpty, available > 0 else {
            for control in allControls { control.frame = .zero }
            statusLabel.frame = .zero
            predictionScrollView?.frame = .zero
            return
        }
        // 留出左侧 4pt 外边距（与竖屏工具栏设置键 x = inset + 4 一致），再按可见按钮数均分槽位。
        let leadingPad: CGFloat = 4
        let slot = min(42, max(1, floor((available - leadingPad) / CGFloat(controls.count))))
        let leftControls: [UIButton] = [settingsButton, pasteButton]
        let rightControls: [UIButton] = [dismissButton, splitButton, oneHandButton, voiceButton,
                                         phraseButton, clipboardButton]
        var leftX = horizontalInset + leadingPad
        for control in leftControls where !control.isHidden {
            control.frame = CGRect(x: leftX, y: 0, width: slot, height: bounds.height)
            leftX += slot
        }
        var rightX = bounds.maxX - horizontalInset
        for control in rightControls where !control.isHidden {
            rightX -= slot
            control.frame = CGRect(x: rightX, y: 0, width: slot, height: bounds.height)
        }
        for control in allControls where control.isHidden {
            control.frame = .zero
        }
        statusLabel.frame = .zero
        predictionScrollView?.frame = .zero
    }
}

private final class SafeHitButton: UIButton {
    var bottomDeadZone: CGFloat = 0

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard point.y < bounds.height - bottomDeadZone else { return false }
        return super.point(inside: point, with: event)
    }
}
