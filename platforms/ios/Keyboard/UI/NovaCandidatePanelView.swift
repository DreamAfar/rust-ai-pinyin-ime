import UIKit

/// 星语整句候选的词块行。候选行高度不变，词块横向滚动；点词块把该块的备选交给浮层。
protocol NovaCandidatePanelDelegate: AnyObject {
    func novaPanel(_ panel: NovaCandidatePanelView, didTapBlock index: Int, anchorX: CGFloat)
}

/// 备选浮层：盖住音节行 + 候选行，键盘高度不变。点空白处收起，点格子选备选。
protocol NovaChoiceOverlayDelegate: AnyObject {
    func novaChoiceOverlay(_ overlay: NovaChoiceOverlayView, didPick alternativeIndex: Int,
                           candidateIndex: Int, blockIndex: Int)
    func novaChoiceOverlayDidDismiss(_ overlay: NovaChoiceOverlayView)
}

private func novaPercent(_ confidence: Float) -> String {
    String(format: "%.0f%%", max(0, min(1, confidence)) * 100)
}

private final class NovaChip: UIControl {
    let textLabel = UILabel()
    let shareLabel = UILabel()
    private var focused = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        layer.cornerRadius = 6
        layer.borderWidth = 0.5
        layer.borderColor = KeyboardTheme.separator.cgColor
        textLabel.textAlignment = .center
        shareLabel.textAlignment = .center
        addSubview(textLabel)
        addSubview(shareLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ block: IMECandidateBlock, font: UIFont, shareFont: UIFont) {
        focused = block.focused
        textLabel.text = block.text
        textLabel.font = font
        shareLabel.text = novaPercent(block.confidence)
        shareLabel.font = shareFont
        let fg = block.focused ? KeyboardTheme.novaFocusText : KeyboardTheme.keyText
        textLabel.textColor = fg
        shareLabel.textColor = block.focused
            ? KeyboardTheme.novaFocusText.withAlphaComponent(0.75)
            : KeyboardTheme.novaShareText
        if block.focused {
            backgroundColor = KeyboardTheme.novaFocusFill
        } else if block.pinned {
            backgroundColor = KeyboardTheme.novaPinned
        } else if block.corrected {
            backgroundColor = KeyboardTheme.novaCorrected
        } else if block.uncertain {
            backgroundColor = KeyboardTheme.novaUncertain
        } else {
            backgroundColor = KeyboardTheme.novaChip
        }
        layer.borderColor = block.focused
            ? KeyboardTheme.novaFocusFill.cgColor
            : KeyboardTheme.separator.cgColor
        accessibilityLabel = "\(block.text)，置信度 \(novaPercent(block.confidence))"
        setNeedsLayout()
    }

    static func preferredWidth(for block: IMECandidateBlock, font: UIFont, shareFont: UIFont) -> CGFloat {
        let textWidth = (block.text as NSString).size(withAttributes: [.font: font]).width
        let shareWidth = (novaPercent(block.confidence) as NSString).size(withAttributes: [.font: shareFont]).width
        return max(56, ceil(max(textWidth, shareWidth)) + 16)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        let showShare = h >= 30
        textLabel.frame = CGRect(x: 4, y: showShare ? 1 : 0, width: bounds.width - 8,
                                 height: showShare ? h - 13 : h)
        shareLabel.frame = CGRect(x: 4, y: h - 13, width: bounds.width - 8, height: 12)
        shareLabel.isHidden = !showShare
    }
}

final class NovaCandidatePanelView: UIView, UIScrollViewDelegate {
    weak var delegate: NovaCandidatePanelDelegate?

    private let scroll = TouchCancellingScrollView()
    private var chips: [NovaChip] = []
    private var blocks: [IMECandidateBlock] = []
    private var landscape = false
    private var fontScale: CGFloat = 1
    private var openedBlock: Int?
    /// 扇形滑格预览：把某个词块临时显示成备选文字（只改显示，不落库）
    private var previewBlock: Int?
    private var previewText: String?

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.delaysContentTouches = false
        scroll.delegate = self
        scroll.hideEdgeEffects()
        addSubview(scroll)
        isMultipleTouchEnabled = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setFontScale(_ scale: CGFloat) {
        guard scale != fontScale else { return }
        fontScale = scale
        setNeedsLayout()
    }

    /// `openedBlock` 是正在展开备选的词块下标；同一次 render 里保留它，避免点开后立刻被重绘关掉
    func show(_ newBlocks: [IMECandidateBlock], landscape newLandscape: Bool, openedBlock: Int?) {
        let changed = blocks != newBlocks || landscape != newLandscape || openedBlock != self.openedBlock
            || (previewBlock != nil && previewBlock != openedBlock)
        blocks = newBlocks
        landscape = newLandscape
        self.openedBlock = openedBlock
        if previewBlock != nil && previewBlock != openedBlock {
            previewBlock = nil
            previewText = nil
        }
        if changed { setNeedsLayout() }
    }

    /// 扇形候选态滑格预览：把某个词块临时显示成备选文字（只改显示，不落库）；nil 还原
    func preview(block: Int?, text: String?) {
        guard previewBlock != block || previewText != text else { return }
        previewBlock = block
        previewText = text
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = horizontalInset
        let frame = bounds.insetBy(dx: inset, dy: 0)
        if scroll.frame != frame { scroll.frame = frame }
        while chips.count < blocks.count {
            let chip = NovaChip()
            chip.addTarget(self, action: #selector(chipTapped(_:)), for: .touchUpInside)
            scroll.addSubview(chip)
            chips.append(chip)
        }
        let font = UIFont.systemFont(ofSize: (landscape ? 15 : 17) * fontScale, weight: .medium)
        let shareFont = UIFont.monospacedDigitSystemFont(ofSize: landscape ? 9 : 10, weight: .regular)
        let height = max(1, bounds.height - 4)
        var x: CGFloat = 8
        for (i, chip) in chips.enumerated() {
            guard i < blocks.count else {
                chip.isHidden = true
                continue
            }
            chip.isHidden = false
            let block = blocks[i]
            let shown: IMECandidateBlock
            if i == previewBlock, let text = previewText {
                shown = IMECandidateBlock(text: text, start: block.start, end: block.end,
                                          confidence: block.confidence, pinned: block.pinned,
                                          focused: block.focused, corrected: block.corrected,
                                          uncertain: block.uncertain, alternatives: block.alternatives)
            } else {
                shown = block
            }
            chip.configure(shown, font: font, shareFont: shareFont)
            let width = NovaChip.preferredWidth(for: shown, font: font, shareFont: shareFont)
            chip.frame = CGRect(x: x, y: 2, width: width, height: height)
            chip.layer.opacity = openedBlock == nil || openedBlock == i ? 1 : 0.55
            x += width + 6
        }
        scroll.contentSize = CGSize(width: max(scroll.bounds.width, x + 8), height: scroll.bounds.height)
    }

    @objc private func chipTapped(_ chip: NovaChip) {
        guard let index = chips.firstIndex(of: chip), blocks.indices.contains(index) else { return }
        feedbackLight()
        delegate?.novaPanel(self, didTapBlock: index, anchorX: chip.frame.midX)
    }

    /// 面板自己不持有音频 / 触感对象，点词块的反馈由控制器统一给；这里只留扩展点避免 UIKit 警告
    private func feedbackLight() {}
}

private final class NovaChoiceButton: UIControl {
    let textLabel = UILabel()
    let shareLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 8
        layer.borderWidth = 0.5
        layer.borderColor = KeyboardTheme.separator.cgColor
        backgroundColor = KeyboardTheme.novaChoiceFill
        textLabel.textAlignment = .center
        shareLabel.textAlignment = .center
        textLabel.textColor = KeyboardTheme.keyText
        shareLabel.textColor = KeyboardTheme.novaShareText
        addSubview(textLabel)
        addSubview(shareLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ alternative: IMECandidateAlternative, font: UIFont, shareFont: UIFont, selected: Bool) {
        textLabel.text = alternative.text
        textLabel.font = font
        shareLabel.text = novaPercent(alternative.confidence)
        shareLabel.font = shareFont
        backgroundColor = selected ? KeyboardTheme.novaChoiceSelected : KeyboardTheme.novaChoiceFill
        accessibilityLabel = "\(alternative.text)，置信度 \(novaPercent(alternative.confidence))"
        setNeedsLayout()
    }

    static func preferredWidth(for alternative: IMECandidateAlternative, font: UIFont, shareFont: UIFont) -> CGFloat {
        let textWidth = (alternative.text as NSString).size(withAttributes: [.font: font]).width
        let shareWidth = (novaPercent(alternative.confidence) as NSString).size(withAttributes: [.font: shareFont]).width
        return max(60, ceil(max(textWidth, shareWidth)) + 18)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        textLabel.frame = CGRect(x: 4, y: 4, width: bounds.width - 8, height: bounds.height - 24)
        shareLabel.frame = CGRect(x: 4, y: bounds.height - 19, width: bounds.width - 8, height: 14)
    }
}

final class NovaChoiceOverlayView: UIView, UIScrollViewDelegate {
    weak var delegate: NovaChoiceOverlayDelegate?

    private let dismissButton = UIButton(type: .custom)
    private let scroll = TouchCancellingScrollView()
    private var buttons: [NovaChoiceButton] = []
    private var alternatives: [IMECandidateAlternative] = []
    private var candidateIndex = 0
    private var blockIndex = 0
    private var highlightedIndex = 0
    private var landscape = false

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTheme.novaOverlayFill
        dismissButton.setTitle("收起", for: .normal)
        dismissButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        dismissButton.setTitleColor(KeyboardTheme.secondaryText, for: .normal)
        dismissButton.addTarget(self, action: #selector(dismissTapped), for: .touchUpInside)
        addSubview(dismissButton)
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.delaysContentTouches = false
        scroll.delegate = self
        scroll.hideEdgeEffects()
        addSubview(scroll)
        isHidden = true
        isMultipleTouchEnabled = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ newAlternatives: [IMECandidateAlternative], candidate: Int, block: Int,
              highlighted: Int, landscape newLandscape: Bool) {
        alternatives = newAlternatives
        candidateIndex = candidate
        blockIndex = block
        highlightedIndex = highlighted
        landscape = newLandscape
        isHidden = newAlternatives.isEmpty
        setNeedsLayout()
    }

    func close() {
        isHidden = true
    }

    @objc private func dismissTapped() {
        delegate?.novaChoiceOverlayDidDismiss(self)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = horizontalInset
        // 右侧留一条「收起」热区：滚动视图铺满时点空白只会滚，关不掉浮层
        let closeWidth: CGFloat = 48
        let frame = CGRect(x: inset, y: 0,
                           width: max(0, bounds.width - inset * 2 - closeWidth),
                           height: bounds.height)
        if scroll.frame != frame { scroll.frame = frame }
        dismissButton.frame = CGRect(x: frame.maxX, y: 0,
                                     width: max(0, bounds.width - frame.maxX),
                                     height: bounds.height)
        while buttons.count < alternatives.count {
            let index = buttons.count
            let button = NovaChoiceButton()
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.delegate?.novaChoiceOverlay(self, didPick: index,
                                                 candidateIndex: self.candidateIndex,
                                                 blockIndex: self.blockIndex)
            }, for: .touchUpInside)
            scroll.addSubview(button)
            buttons.append(button)
        }
        let font = UIFont.systemFont(ofSize: landscape ? 14 : 16, weight: .medium)
        let shareFont = UIFont.monospacedDigitSystemFont(ofSize: landscape ? 9 : 10, weight: .regular)
        let height = max(1, bounds.height - 8)
        var x: CGFloat = 8
        for (i, button) in buttons.enumerated() {
            guard i < alternatives.count else {
                button.isHidden = true
                continue
            }
            button.isHidden = false
            button.configure(alternatives[i], font: font, shareFont: shareFont,
                             selected: i == highlightedIndex)
            let width = NovaChoiceButton.preferredWidth(for: alternatives[i], font: font, shareFont: shareFont)
            button.frame = CGRect(x: x, y: 4, width: width, height: height)
            x += width + 6
        }
        scroll.contentSize = CGSize(width: max(scroll.bounds.width, x + 8), height: scroll.bounds.height)
    }
}
