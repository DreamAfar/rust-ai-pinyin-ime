import UIKit

/// 音节栏里的一个音节
final class SyllableChip: UIControl {
    private let label = UILabel()
    private(set) var index = 0
    private var isActive = false
    /// 点候选词块时反查覆盖的音节，用淡蓝底 + 描边高亮（不改变引擎的 active 状态）
    var alignedHighlight = false {
        didSet { if alignedHighlight != oldValue { updateBackground() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 4
        layer.cornerCurve = .continuous
        label.textAlignment = .center
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ syllable: CompositionModel.Syllable, index: Int, font: UIFont) {
        self.index = index
        isActive = syllable.isActive
        label.font = font
        label.text = syllable.code
        label.textColor = syllable.isActive ? KeyboardTheme.accentText
            : (syllable.isPinned ? KeyboardTheme.pinnedText : KeyboardTheme.keyText)
        accessibilityLabel = "音节 \(syllable.code)" + (syllable.isPinned ? "，已选定" : "")
        // 当前点着的音节标成「已选中」（读屏和 UI 测试据此知道选的是哪个）
        accessibilityTraits = syllable.isActive ? [.button, .selected] : .button
        updateBackground()
    }

    var preferredWidth: CGFloat {
        let text = (label.text ?? "") as NSString
        return ceil(text.size(withAttributes: [.font: label.font as Any]).width) + 8
    }

    /// 星语整句栅格对齐用：只留 4pt 内边距。原来的 +8pt 会被回写成每列下限，
    /// 同一词块内几个双拼编码（如 ds / bu / ds）之间就被撑得很宽，和候选字块对不上。
    var compactWidth: CGFloat {
        let text = (label.text ?? "") as NSString
        return ceil(text.size(withAttributes: [.font: label.font as Any]).width) + 4
    }

    override var isHighlighted: Bool {
        didSet { updateBackground() }
    }

    private func updateBackground() {
        if isActive {
            backgroundColor = KeyboardTheme.accent
            layer.borderWidth = 0
        } else if alignedHighlight {
            backgroundColor = KeyboardTheme.panelAccentFill
            layer.borderWidth = 0.5
            layer.borderColor = KeyboardTheme.panelAccentBorder.cgColor
        } else {
            backgroundColor = isHighlighted ? KeyboardTheme.candidatePressed : .clear
            layer.borderWidth = 0
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
    }
}
