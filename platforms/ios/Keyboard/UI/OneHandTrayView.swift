import UIKit

/// 单手模式空出侧的「拇指托盘」：
/// - 顶部一颗「切换左手 / 切换右手」胶囊，一键镜像键盘与托盘；
/// - 底部竖排语音 / 剪贴板 / 收起键盘三颗圆形大按钮，拇指不离开握持区就能完成最高频的三个非打字动作；
/// - 贴键盘一侧边缘有一根竖向拖拽把手：左右拖动实时改键盘宽度（65%–85%），松手吸附 5% 档并落盘。
final class OneHandTrayView: UIView {
    var onToggleHand: (() -> Void)?
    /// 长按顶部胶囊：直接关闭单手模式（组字时工具栏被候选行占着，这是最快的关闭入口）
    var onTurnOff: (() -> Void)?
    var onVoice: (() -> Void)?
    var onClipboard: (() -> Void)?
    var onDismiss: (() -> Void)?
    /// 拖动把手过程中（连续百分比 65–85）：调用方只更新内存与布局，不落盘
    var onWidthChanging: ((Int) -> Void)?
    /// 松手吸附到 5% 档后的最终宽度
    var onWidthCommitted: ((Int) -> Void)?

    private(set) var rightHanded = true
    private(set) var widthPercent = IMESettings.defaultOneHandWidthPercent

    private let handButton = UIButton(type: .system)
    private let voiceButton = UIButton(type: .system)
    private let clipboardButton = UIButton(type: .system)
    private let dismissButton = UIButton(type: .system)
    private let handleView = UIView()
    private let handleGrabber = UIView()
    private let widthHUD = UIView()
    private let widthLabel = UILabel()
    private let widthTrack = UIView()
    private let widthKnob = UIView()
    private var dragStartPercent = IMESettings.defaultOneHandWidthPercent
    private var hudHideWork: DispatchWorkItem?

    private let hudHeight: CGFloat = 42
    private let handleWidth: CGFloat = 14
    private let circleGap: CGFloat = 10

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityIdentifier = "oneHandTray"

        handButton.titleLabel?.font = .systemFont(ofSize: 11, weight: .semibold)
        handButton.titleLabel?.adjustsFontSizeToFitWidth = true
        handButton.titleLabel?.minimumScaleFactor = 0.7
        handButton.setTitleColor(KeyboardTheme.keyText, for: .normal)
        handButton.backgroundColor = KeyboardTheme.panelCard
        handButton.layer.cornerCurve = .continuous
        handButton.accessibilityIdentifier = "oneHandToggleHand"
        handButton.addAction(UIAction { [weak self] _ in self?.onToggleHand?() }, for: .touchUpInside)
        let handLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handButtonLongPressed(_:)))
        handLongPress.minimumPressDuration = 0.45
        handButton.addGestureRecognizer(handLongPress)
        addSubview(handButton)

        configureCircle(voiceButton, symbol: "mic", label: "语音输入",
                        identifier: "oneHandVoice") { [weak self] in self?.onVoice?() }
        configureCircle(clipboardButton, symbol: "doc.on.clipboard", label: "剪贴板",
                        identifier: "oneHandClipboard") { [weak self] in self?.onClipboard?() }
        configureCircle(dismissButton, symbol: "keyboard.chevron.compact.down", label: "收起键盘",
                        identifier: "oneHandDismiss") { [weak self] in self?.onDismiss?() }

        handleView.backgroundColor = KeyboardTheme.panelCard
        handleView.layer.cornerCurve = .continuous
        handleView.accessibilityIdentifier = "oneHandWidthHandle"
        handleView.isAccessibilityElement = true
        handleView.accessibilityLabel = "调整键盘宽度"
        handleView.accessibilityTraits = [.adjustable]
        addSubview(handleView)

        handleGrabber.backgroundColor = KeyboardTheme.secondaryText
        handleGrabber.layer.cornerRadius = 1
        handleGrabber.isUserInteractionEnabled = false
        handleView.addSubview(handleGrabber)

        handleView.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))

        widthHUD.isHidden = true
        widthHUD.alpha = 0
        widthHUD.isUserInteractionEnabled = false
        widthHUD.backgroundColor = KeyboardTheme.panelCardActive
        widthHUD.layer.cornerRadius = 12
        widthHUD.layer.cornerCurve = .continuous
        widthHUD.layer.borderWidth = 0.5
        widthHUD.layer.borderColor = KeyboardTheme.separator.cgColor
        widthHUD.accessibilityIdentifier = "oneHandWidthHUD"
        addSubview(widthHUD)

        widthLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        widthLabel.textColor = KeyboardTheme.keyText
        widthLabel.textAlignment = .center
        widthLabel.adjustsFontSizeToFitWidth = true
        widthLabel.minimumScaleFactor = 0.75
        widthHUD.addSubview(widthLabel)

        widthTrack.backgroundColor = KeyboardTheme.separator
        widthTrack.layer.cornerRadius = 1.5
        widthHUD.addSubview(widthTrack)

        widthKnob.backgroundColor = KeyboardTheme.accent
        widthKnob.layer.cornerRadius = 4.5
        widthHUD.addSubview(widthKnob)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.widthHUD.layer.borderColor = KeyboardTheme.separator.cgColor
        }

        refreshTexts()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureCircle(_ button: UIButton, symbol: String, label: String,
                                 identifier: String, action: @escaping () -> Void) {
        button.backgroundColor = KeyboardTheme.letterKey
        button.tintColor = KeyboardTheme.keyText
        button.setImage(KeyboardSymbolCache.image(named: symbol, pointSize: 18), for: .normal)
        button.layer.cornerCurve = .continuous
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        addSubview(button)
    }

    /// 面板每次 render / 布局都会同步当前手位与宽度；值没变直接返回，避免重复布局
    func apply(rightHanded: Bool, widthPercent: Int) {
        let clamped = IMESettings.oneHandWidthRange.clamped(widthPercent)
        guard rightHanded != self.rightHanded || clamped != self.widthPercent else { return }
        self.rightHanded = rightHanded
        self.widthPercent = clamped
        refreshTexts()
        setNeedsLayout()
    }

    private func refreshTexts() {
        let title = rightHanded ? "切换左手" : "切换右手"
        handButton.setTitle(title, for: .normal)
        handButton.accessibilityLabel = title
        handButton.accessibilityHint = "点按切换左右手，长按关闭单手模式"
        widthLabel.text = "键盘宽度 \(widthPercent)%"
        handleView.accessibilityValue = "\(widthPercent)%"
    }

    @objc private func handButtonLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        onTurnOff?()
    }

    // MARK: - 拖动把手调宽

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let totalWidth = max(1, superview?.bounds.width ?? bounds.width)
        switch gesture.state {
        case .began:
            dragStartPercent = widthPercent
            hudHideWork?.cancel()
            widthHUD.isHidden = false
            widthHUD.alpha = 1
            updateHUDKnob()
        case .changed:
            let translation = gesture.translation(in: superview).x
            // 键盘贴右时把手往左拖（translation < 0）键盘变窄、托盘变宽；键盘贴左时方向相反
            let delta = (rightHanded ? -translation : translation) / totalWidth * 100
            let candidate = IMESettings.oneHandWidthRange.clamped(dragStartPercent + Int(delta.rounded()))
            guard candidate != widthPercent else { break }
            widthPercent = candidate
            refreshTexts()
            updateHUDKnob()
            onWidthChanging?(candidate)
        case .ended, .cancelled, .failed:
            let snapped = IMESettings.snappedOneHandWidthPercent(widthPercent)
            let changed = snapped != widthPercent
            widthPercent = snapped
            refreshTexts()
            updateHUDKnob()
            if changed { onWidthChanging?(snapped) }
            onWidthCommitted?(snapped)
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.widthHUD.alpha = 0
                self.widthHUD.isHidden = true
            }
            hudHideWork?.cancel()
            hudHideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
        default:
            break
        }
    }

    private func updateHUDKnob() {
        widthLabel.text = "键盘宽度 \(widthPercent)%"
        handleView.accessibilityValue = "\(widthPercent)%"
        setNeedsLayout()
    }

    // MARK: - 布局

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        guard w > 8, h > 40 else {
            handButton.frame = .zero
            voiceButton.frame = .zero
            clipboardButton.frame = .zero
            dismissButton.frame = .zero
            handleView.frame = .zero
            widthHUD.frame = .zero
            return
        }
        let pad: CGFloat = 6
        let pillHeight: CGFloat = 28
        let pillWidth = min(max(0, w - pad * 2), 76)
        handButton.frame = CGRect(x: (w - pillWidth) / 2, y: pad, width: pillWidth, height: pillHeight)
        handButton.layer.cornerRadius = pillHeight / 2

        let diameter = min(46, max(30, w - 20))
        let stackHeight = diameter * 3 + circleGap * 2
        let bottomPad: CGFloat = 8
        let stackY = max(handButton.frame.maxY + 8, h - bottomPad - stackHeight)
        for (index, button) in [voiceButton, clipboardButton, dismissButton].enumerated() {
            let y = stackY + CGFloat(index) * (diameter + circleGap)
            button.frame = CGRect(x: (w - diameter) / 2, y: y, width: diameter, height: diameter)
            button.layer.cornerRadius = diameter / 2
        }

        // 贴键盘一侧边缘的竖向拖拽把手：键盘在右时托盘在左，把手在托盘右缘；键盘在左时反过来
        let handleHeight = min(56, max(36, diameter * 1.25))
        let handleX = rightHanded ? w - handleWidth : 0
        let handleCenterY = stackY + stackHeight / 2
        handleView.frame = CGRect(x: handleX, y: handleCenterY - handleHeight / 2,
                                  width: handleWidth, height: handleHeight)
        handleView.layer.cornerRadius = handleWidth / 2
        handleGrabber.frame = CGRect(x: (handleWidth - 2) / 2, y: (handleHeight - 16) / 2,
                                     width: 2, height: 16)

        let hudWidth = max(0, w - 4)
        let hudY = max(handButton.frame.maxY + 4, handleView.frame.minY - hudHeight - 8)
        widthHUD.frame = CGRect(x: (w - hudWidth) / 2, y: hudY, width: hudWidth, height: hudHeight)
        layoutHUD()
    }

    private func layoutHUD() {
        let w = widthHUD.bounds.width
        let h = widthHUD.bounds.height
        guard w > 16, h > 16 else { return }
        widthLabel.frame = CGRect(x: 6, y: 3, width: max(0, w - 12), height: 18)
        let trackX: CGFloat = 9
        let trackW = max(10, w - 18)
        let trackY = h - 14
        widthTrack.frame = CGRect(x: trackX, y: trackY, width: trackW, height: 3)
        widthTrack.layer.cornerRadius = 1.5
        let range = IMESettings.oneHandWidthRange
        let span = CGFloat(max(1, range.upperBound - range.lowerBound))
        let progress = CGFloat(widthPercent - range.lowerBound) / span
        let knobSize: CGFloat = 9
        let knobCenterX = trackX + knobSize / 2 + (trackW - knobSize) * progress
        widthKnob.frame = CGRect(x: knobCenterX - knobSize / 2,
                                 y: widthTrack.frame.midY - knobSize / 2,
                                 width: knobSize, height: knobSize)
    }
}
