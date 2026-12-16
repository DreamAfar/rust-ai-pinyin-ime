import UIKit

/// 候选栏里的一个候选。首选加粗并带浅色底；AI 提上来的候选右上角有个小星标。
final class CandidateCell: UIControl {
    static let horizontalPadding: CGFloat = 12
    static let minimumWidth: CGFloat = 40

    private let label = UILabel()
    private let marker = UIImageView()
    private let backdrop = UIView()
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
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// `scale` 是设置里的候选字号倍率（1 为标准）。宽度必须和字号一起算：
    /// 只改字号不改宽度，候选会被裁掉尾巴
    static func font(isFirst: Bool, landscape: Bool, scale: CGFloat = 1) -> UIFont {
        .systemFont(ofSize: (landscape ? 17 : 20) * scale, weight: isFirst ? .semibold : .regular)
    }

    static func hintFont(landscape: Bool, scale: CGFloat = 1) -> UIFont {
        .systemFont(ofSize: (landscape ? 11.5 : 13) * scale, weight: .regular)
    }

    static func attributedTitle(
        for candidate: IMECandidate, isFirst: Bool, landscape: Bool, scale: CGFloat = 1
    ) -> NSAttributedString {
        let primaryFont = font(isFirst: isFirst, landscape: landscape, scale: scale)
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
                    .font: hintFont(landscape: landscape, scale: scale),
                    .foregroundColor: KeyboardTheme.secondaryText,
                ]
            ))
        }
        return result
    }

    /// 按文字算出这个候选需要的宽度
    static func width(for text: String, isFirst: Bool, landscape: Bool, scale: CGFloat = 1) -> CGFloat {
        let size = (text as NSString).size(
            withAttributes: [.font: font(isFirst: isFirst, landscape: landscape, scale: scale)])
        return max(minimumWidth, ceil(size.width) + 2 * horizontalPadding)
    }

    /// 按完整候选（含可选的正音提示）算出需要的宽度
    static func width(
        for candidate: IMECandidate, isFirst: Bool, landscape: Bool, scale: CGFloat = 1
    ) -> CGFloat {
        guard let hint = candidate.pronunciationHint, !hint.isEmpty else {
            return width(for: candidate.text, isFirst: isFirst, landscape: landscape, scale: scale)
        }
        let attr = attributedTitle(for: candidate, isFirst: isFirst, landscape: landscape, scale: scale)
        return max(minimumWidth, ceil(attr.size().width) + 2 * horizontalPadding)
    }

    func configure(
        _ candidate: IMECandidate, index: Int, isFirst: Bool, landscape: Bool, scale: CGFloat = 1
    ) {
        // 已经是这个候选了就别再配一遍：拼富文本、设 label、设无障碍属性都是主线程上的实打实开销，
        // 键盘每次刷新、每次布局都会走到这里，重复配置纯属白烧
        let boosted = Self.isAIBoosted(candidate)
        let key = ConfigureKey(text: candidate.text,
                               hint: candidate.pronunciationHint ?? "",
                               isFirst: isFirst,
                               landscape: landscape,
                               scale: scale,
                               boosted: boosted)
        guard key != configuredKey else {
            self.index = index
            return
        }
        configuredKey = key
        self.index = index
        label.attributedText = Self.attributedTitle(
            for: candidate, isFirst: isFirst, landscape: landscape, scale: scale)
        marker.isHidden = !boosted
        backdrop.backgroundColor = isFirst ? KeyboardTheme.firstCandidateBackground : .clear
        accessibilityIdentifier = candidate.text
        accessibilityLabel = Self.accessibilityDescription(for: candidate, boosted: boosted)
        setNeedsLayout()
    }

    private struct ConfigureKey: Equatable {
        let text: String
        let hint: String
        let isFirst: Bool
        let landscape: Bool
        let scale: CGFloat
        let boosted: Bool
    }

    private var configuredKey: ConfigureKey?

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

    /// 模型生成/重排的候选：aiBoosted 为真，或标签里写着 AI / Nova。
    /// 星语 Nova 候选的 tag 形如 `[Nova nova-1-lite]`，不含 "AI"，
    /// 旧判定让 Nova 模式完全没有可视标识，用户无法判断模型是否生效。
    static func isAIBoosted(_ candidate: IMECandidate) -> Bool {
        candidate.aiBoosted || candidate.tag.contains("AI") || candidate.tag.contains("Nova")
    }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? KeyboardTheme.candidatePressed : .clear }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = 6
        backdrop.frame = bounds.insetBy(dx: 2, dy: 4)
        label.frame = bounds.insetBy(dx: 4, dy: 0)
        marker.frame = CGRect(x: bounds.maxX - 14, y: 5, width: 10, height: 10)
    }
}
