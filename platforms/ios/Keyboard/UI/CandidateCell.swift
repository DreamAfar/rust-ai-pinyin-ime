import UIKit

/// 候选栏里的一个候选。首选加粗并带浅色底；AI 提上来的候选右上角有个小星标。
final class CandidateCell: UIControl {
    static let horizontalPadding: CGFloat = 12
    static let minimumWidth: CGFloat = 40

    private let label = UILabel()
    private let marker = UIImageView()
    private let backdrop = UIView()
    /// 首选与常显备选之间的分隔符（灰色，和电脑端 dim 编号同一层级）
    private let separatorLabel = UILabel()
    private var alternativeButtons: [UIButton] = []
    private var alternativesVisible = false
    private var layoutLandscape = false
    /// 点常显备选：下标是备选在当前候选里的序号
    var onAlternative: ((Int) -> Void)?
    /// 在全部候选里的下标
    var index = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backdrop.isUserInteractionEnabled = false
        backdrop.layer.cornerRadius = 6
        backdrop.layer.cornerCurve = .continuous
        addSubview(backdrop)
        label.textAlignment = .center
        label.textColor = KeyboardTheme.keyText
        addSubview(label)
        marker.image = UIImage(systemName: "sparkle",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .bold))
        marker.tintColor = KeyboardTheme.aiMarker
        marker.contentMode = .center
        addSubview(marker)

        separatorLabel.text = "｜"
        separatorLabel.textColor = KeyboardTheme.secondaryText
        separatorLabel.textAlignment = .center
        separatorLabel.isHidden = true
        addSubview(separatorLabel)

        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func font(isFirst: Bool, landscape: Bool) -> UIFont {
        .systemFont(ofSize: landscape ? 17 : 20, weight: isFirst ? .semibold : .regular)
    }

    static func hintFont(landscape: Bool) -> UIFont {
        .systemFont(ofSize: landscape ? 11.5 : 13, weight: .regular)
    }

    static func attributedTitle(for candidate: IMECandidate, isFirst: Bool, landscape: Bool) -> NSAttributedString {
        let primaryFont = font(isFirst: isFirst, landscape: landscape)
        let result = NSMutableAttributedString(
            string: candidate.text,
            attributes: [
                .font: primaryFont,
                .foregroundColor: KeyboardTheme.keyText,
            ]
        )
        if let hint = candidate.pronunciationHint, !hint.isEmpty {
            result.append(NSAttributedString(
                string: " ",
                attributes: [.font: primaryFont]
            ))
            result.append(NSAttributedString(
                string: hint,
                attributes: [
                    .font: hintFont(landscape: landscape),
                    .foregroundColor: KeyboardTheme.secondaryText,
                ]
            ))
        }
        return result
    }

    /// 按文字算出这个候选需要的宽度
    static func width(for text: String, isFirst: Bool, landscape: Bool) -> CGFloat {
        let size = (text as NSString).size(withAttributes: [.font: font(isFirst: isFirst, landscape: landscape)])
        return max(minimumWidth, ceil(size.width) + 2 * horizontalPadding)
    }

    /// 按完整候选（含可选的正音提示）算出需要的宽度
    static func width(for candidate: IMECandidate, isFirst: Bool, landscape: Bool) -> CGFloat {
        guard let hint = candidate.pronunciationHint, !hint.isEmpty else {
            return width(for: candidate.text, isFirst: isFirst, landscape: landscape)
        }
        let attr = attributedTitle(for: candidate, isFirst: isFirst, landscape: landscape)
        return max(minimumWidth, ceil(attr.size().width) + 2 * horizontalPadding)
    }

    /// 短词、且备选只有 2-3 个时一屏放得下，常显备选；点备选直接上屏。
    static func showsInlineAlternatives(
        candidate: IMECandidate, alternatives: [IMECandidateAlternative]
    ) -> Bool {
        (1...4).contains(candidate.text.count) && (2...3).contains(alternatives.count)
    }

    private static func alternativeFont(landscape: Bool) -> UIFont {
        .systemFont(ofSize: landscape ? 14 : 16, weight: .regular)
    }

    private static func alternativeWidth(_ text: String, landscape: Bool) -> CGFloat {
        let size = (text as NSString).size(withAttributes: [.font: alternativeFont(landscape: landscape)])
        return max(32, ceil(size.width) + 14)
    }

    /// 含常显备选的整格宽度，候选栏按它排布，保证一屏显示得下。
    static func width(
        for candidate: IMECandidate,
        isFirst: Bool,
        landscape: Bool,
        alternatives: [IMECandidateAlternative]
    ) -> CGFloat {
        let base = width(for: candidate, isFirst: isFirst, landscape: landscape)
        guard showsInlineAlternatives(candidate: candidate, alternatives: alternatives) else { return base }
        let altWidth = alternatives.reduce(0) { $0 + alternativeWidth($1.text, landscape: landscape) + 3 }
        return base + 14 + altWidth
    }

    func configure(
        _ candidate: IMECandidate,
        index: Int,
        isFirst: Bool,
        landscape: Bool,
        alternatives: [IMECandidateAlternative] = [],
        onAlternative: ((Int) -> Void)? = nil
    ) {
        self.index = index
        label.attributedText = Self.attributedTitle(for: candidate, isFirst: isFirst, landscape: landscape)
        let boosted = Self.isAIBoosted(candidate)
        marker.isHidden = !boosted
        backdrop.backgroundColor = isFirst ? KeyboardTheme.firstCandidateBackground : .clear
        self.onAlternative = onAlternative

        let inline = Self.showsInlineAlternatives(candidate: candidate, alternatives: alternatives)
        alternativesVisible = inline
        layoutLandscape = landscape
        separatorLabel.isHidden = !inline
        separatorLabel.font = Self.alternativeFont(landscape: landscape)
        while alternativeButtons.count < alternatives.count {
            let button = UIButton(type: .system)
            button.tag = alternativeButtons.count
            button.addTarget(self, action: #selector(alternativeTapped(_:)), for: .touchUpInside)
            addSubview(button)
            alternativeButtons.append(button)
        }
        for (i, button) in alternativeButtons.enumerated() {
            guard inline, i < alternatives.count else {
                button.isHidden = true
                continue
            }
            button.isHidden = false
            button.setTitle(alternatives[i].text, for: .normal)
            button.titleLabel?.font = Self.alternativeFont(landscape: landscape)
            button.tintColor = KeyboardTheme.keyText
            button.backgroundColor = KeyboardTheme.panelCard
            button.layer.cornerRadius = 6
            button.layer.cornerCurve = .continuous
            button.accessibilityLabel = "备选 \(i + 1)：\(alternatives[i].text)"
        }

        accessibilityIdentifier = candidate.text
        var description = Self.accessibilityDescription(for: candidate, boosted: boosted)
        if inline {
            description += "，" + alternatives.enumerated().map { "备选 \($0.offset + 1) \($0.element.text)" }
                .joined(separator: "，")
        }
        accessibilityLabel = description
        setNeedsLayout()
    }

    @objc private func alternativeTapped(_ button: UIButton) {
        onAlternative?(button.tag)
    }

    static func accessibilityDescription(for candidate: IMECandidate, boosted: Bool) -> String {
        var parts = [candidate.text]
        if let hint = candidate.pronunciationHint, !hint.isEmpty {
            parts.append("读音 \(hint)")
        }
        if boosted {
            parts.append("AI 推荐")
        }
        return parts.joined(separator: "，")
    }

    /// AI 提上来的候选：aiBoosted 为真，或标签里写着 AI
    static func isAIBoosted(_ candidate: IMECandidate) -> Bool {
        candidate.aiBoosted || candidate.tag.contains("AI")
    }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? KeyboardTheme.candidatePressed : .clear }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = 6
        backdrop.frame = bounds.insetBy(dx: 2, dy: 4)

        if alternativesVisible {
            let primaryWidth = ceil(label.attributedText?.size().width ?? 0) + 12
            label.frame = CGRect(x: 4, y: 0, width: max(0, primaryWidth), height: bounds.height)
            separatorLabel.frame = CGRect(
                x: label.frame.maxX + 2, y: 0, width: 10, height: bounds.height)
            var x = separatorLabel.frame.maxX + 3
            let buttonHeight: CGFloat = min(28, max(1, bounds.height - 6))
            for button in alternativeButtons where !button.isHidden {
                let width = Self.alternativeWidth(button.title(for: .normal) ?? "", landscape: layoutLandscape)
                button.frame = CGRect(
                    x: x, y: (bounds.height - buttonHeight) / 2, width: width, height: buttonHeight)
                x += width + 3
            }
        } else {
            label.frame = bounds.insetBy(dx: 4, dy: 0)
            separatorLabel.frame = .zero
        }
        marker.frame = CGRect(
            x: min(bounds.maxX - 14, label.frame.maxX - 10), y: 5, width: 10, height: 10)
    }
}
