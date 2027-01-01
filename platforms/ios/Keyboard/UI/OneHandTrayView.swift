import UIKit

/// 单手模式空出侧的「拇指托盘」：
/// - 顶部一颗手形 + 左右箭头的图标按钮，点按一键镜像键盘与托盘，长按退出单手模式；
/// - 下方竖排语音 / 剪贴板 / 全尺寸三个无底框图标，拇指不离开握持区就能完成最高频的非打字动作；
/// - 底部「全尺寸」点击直接退出单手键盘模式，恢复整宽键盘；
/// - 贴键盘一侧边缘有一根竖向拖拽把手：左右拖动实时改键盘宽度（65%–85%），松手吸附 5% 档并落盘。
final class OneHandTrayView: UIView {
    var onToggleHand: (() -> Void)?
    /// 长按顶部手形图标，或点按底部「全尺寸」：直接关闭单手模式，恢复整宽键盘
    var onTurnOff: (() -> Void)?
    var onVoice: (() -> Void)?
    var onClipboard: (() -> Void)?
    /// 拖动把手过程中（连续百分比 65–85）：调用方只更新内存与布局，不落盘
    var onWidthChanging: ((Int) -> Void)?
    /// 松手吸附到 5% 档后的最终宽度
    var onWidthCommitted: ((Int) -> Void)?

    private(set) var rightHanded = true
    private(set) var widthPercent = IMESettings.defaultOneHandWidthPercent

    private let handButton = UIButton(type: .system)
    private let handSymbolView = UIImageView()
    private let handArrowsView = UIImageView()
    private let voiceButton = UIButton(type: .system)
    private let clipboardButton = UIButton(type: .system)
    private let fullSizeButton = UIButton(type: .system)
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
    /// 托盘里四颗按钮的竖向槽位数（手形切换 / 语音 / 剪贴板 / 全尺寸）
    private let itemCount = 4

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityIdentifier = "oneHandTray"

        // 切换左右手：手形 + 下方左右双向小箭头，无底框；点按切换、长按退出单手模式
        handButton.backgroundColor = .clear
        handButton.accessibilityIdentifier = "oneHandToggleHand"
        handButton.addAction(UIAction { [weak self] _ in self?.onToggleHand?() }, for: .touchUpInside)
        handSymbolView.image = KeyboardSymbolCache.image(named: "hand.raised", pointSize: 20)
        handSymbolView.tintColor = KeyboardTheme.keyText
        handSymbolView.contentMode = .scaleAspectFit
        handSymbolView.isUserInteractionEnabled = false
        handButton.addSubview(handSymbolView)
        handArrowsView.image = KeyboardSymbolCache.image(named: "arrow.left.arrow.right", pointSize: 8)
        handArrowsView.tintColor = KeyboardTheme.secondaryText
        handArrowsView.contentMode = .scaleAspectFit
        handArrowsView.isUserInteractionEnabled = false
        handButton.addSubview(handArrowsView)
        let handLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handButtonLongPressed(_:)))
        handLongPress.minimumPressDuration = 0.45
        handButton.addGestureRecognizer(handLongPress)
        addSubview(handButton)

        configureBareIcon(voiceButton, symbol: "mic", label: "语音输入",
                          identifier: "oneHandVoice", pointSize: 22) { [weak self] in self?.onVoice?() }
        configureBareIcon(clipboardButton, symbol: "doc.on.clipboard", label: "剪贴板",
                          identifier: "oneHandClipboard", pointSize: 21) { [weak self] in self?.onClipboard?() }
        configureFullSizeButton()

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

    /// 托盘里的按钮统一去掉圆形 / 胶囊底框：只留线条图标直接落在键盘背景上
    private func configureBareIcon(_ button: UIButton, symbol: String, label: String,
                                   identifier: String, pointSize: CGFloat,
                                   action: @escaping () -> Void) {
        button.backgroundColor = .clear
        button.tintColor = KeyboardTheme.keyText
        button.setImage(KeyboardSymbolCache.image(named: symbol, pointSize: pointSize), for: .normal)
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        addSubview(button)
    }

    /// 底部「全尺寸」：展开图标在上、文字在下，点击退出单手键盘模式恢复整宽
    private func configureFullSizeButton() {
        var config = UIButton.Configuration.plain()
        config.image = KeyboardSymbolCache.image(named: "arrow.up.left.and.arrow.down.right", pointSize: 15)
        config.attributedTitle = AttributedString(
            "全尺寸",
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 10.5, weight: .medium)]))
        config.imagePlacement = .top
        config.imagePadding = 2
        config.contentInsets = .zero
        config.baseForegroundColor = KeyboardTheme.keyText
        fullSizeButton.configuration = config
        fullSizeButton.backgroundColor = .clear
        fullSizeButton.tintColor = KeyboardTheme.keyText
        fullSizeButton.accessibilityLabel = "全尺寸"
        fullSizeButton.accessibilityHint = "退出单手键盘模式，恢复全尺寸键盘"
        fullSizeButton.accessibilityIdentifier = "oneHandFullSize"
        fullSizeButton.addAction(UIAction { [weak self] _ in self?.onTurnOff?() }, for: .touchUpInside)
        addSubview(fullSizeButton)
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
        handButton.accessibilityLabel = title
        handButton.accessibilityHint = "点按切换左右手，长按退出单手模式"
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
            fullSizeButton.frame = .zero
            handleView.frame = .zero
            widthHUD.frame = .zero
            return
        }
        let topPad: CGFloat = 6
        let bottomPad: CGFloat = 8
        let usable = max(0, h - topPad - bottomPad)
        let slot = usable / CGFloat(itemCount)
        let itemHeight = min(54, max(32, slot))
        let itemWidth = min(w, 64)
        // 四颗按钮在托盘里均匀竖向分布：手形切换 → 语音 → 剪贴板 → 全尺寸
        let buttons = [handButton, voiceButton, clipboardButton, fullSizeButton]
        for (index, button) in buttons.enumerated() {
            let centerY = topPad + slot * (CGFloat(index) + 0.5)
            button.frame = CGRect(x: (w - itemWidth) / 2, y: centerY - itemHeight / 2,
                                  width: itemWidth, height: itemHeight)
        }
        layoutHandIcon()

        // 贴键盘一侧边缘的竖向拖拽把手：键盘在右时托盘在左，把手在托盘右缘；键盘在左时反过来
        let handleHeight = min(56, max(36, slot * 1.15))
        let handleX = rightHanded ? w - handleWidth : 0
        let handleCenterY = topPad + usable / 2
        handleView.frame = CGRect(x: handleX, y: handleCenterY - handleHeight / 2,
                                  width: handleWidth, height: handleHeight)
        handleView.layer.cornerRadius = handleWidth / 2
        handleGrabber.frame = CGRect(x: (handleWidth - 2) / 2, y: (handleHeight - 16) / 2,
                                     width: 2, height: 16)

        let hudWidth = max(0, w - 4)
        let hudY = min(max(6, handleView.frame.minY - hudHeight - 8), max(6, h - hudHeight - 6))
        widthHUD.frame = CGRect(x: (w - hudWidth) / 2, y: hudY, width: hudWidth, height: hudHeight)
        layoutHUD()
    }

    /// 手形图标 + 下方左右双向小箭头，叠放在切换左右手按钮里
    private func layoutHandIcon() {
        let buttonBounds = handButton.bounds
        guard buttonBounds.width > 0, buttonBounds.height > 0 else { return }
        let handSize = handSymbolView.image?.size ?? CGSize(width: 22, height: 22)
        let arrowSize = handArrowsView.image?.size ?? CGSize(width: 10, height: 7)
        let gap: CGFloat = 1
        let total = handSize.height + gap + arrowSize.height
        let top = (buttonBounds.height - total) / 2
        handSymbolView.frame = CGRect(x: (buttonBounds.width - handSize.width) / 2, y: top,
                                      width: handSize.width, height: handSize.height)
        handArrowsView.frame = CGRect(x: (buttonBounds.width - arrowSize.width) / 2,
                                      y: top + handSize.height + gap,
                                      width: arrowSize.width, height: arrowSize.height)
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
