import CoreText
import UIKit

enum KeyTypography {
    private static let fullWidthPunctuation: Set<Character> = [
        "，", "。", "、", "：", "；", "？", "！", "（", "）",
        "「", "」", "『", "』", "【", "】", "《", "》", "〈", "〉",
        "〔", "〕", "〖", "〗", "〘", "〙", "〚", "〛", "［", "］", "｛", "｝",
    ]

    private static var halfWidthFontCache: [Int: UIFont] = [:]

    /// 单字全角中文标点在苹方里默认占满 1em、墨迹偏左；开启半宽字距后裁掉右侧留白，在键帽与放大气泡里水平正居中
    static func font(ofSize size: CGFloat, weight: UIFont.Weight = .regular, for text: String?) -> UIFont {
        guard let text, text.count == 1, let ch = text.first, fullWidthPunctuation.contains(ch) else {
            return .systemFont(ofSize: size, weight: weight)
        }
        let cacheKey = Int((size * 10).rounded())
        if let cached = halfWidthFontCache[cacheKey] {
            return cached
        }
        let base = UIFont(name: "PingFangSC-Regular", size: size) ?? .systemFont(ofSize: size, weight: weight)
        let desc = base.fontDescriptor.addingAttributes([
            .featureSettings: [[
                UIFontDescriptor.FeatureKey.type: kTextSpacingType,
                UIFontDescriptor.FeatureKey.selector: kHalfWidthTextSelector,
            ]]
        ])
        let font = UIFont(descriptor: desc, size: size)
        halfWidthFontCache[cacheKey] = font
        return font
    }
}

/// 进程内复用常用 SF Symbols 图标，避免每次呼出与重排键位时重复向系统符号表查询
enum KeyboardSymbolCache {
    static let hasSpaceSymbol: Bool = UIImage(systemName: "space") != nil

    private struct Key: Hashable {
        let name: String
        let tenthsPointSize: Int
        let weightRaw: Int
    }

    private static var cache: [Key: UIImage] = [:]

    static func image(named name: String, pointSize: CGFloat, weight: UIImage.SymbolWeight = .regular) -> UIImage? {
        let key = Key(name: name, tenthsPointSize: Int((pointSize * 10).rounded()), weightRaw: weight.rawValue)
        if let cached = cache[key] {
            return cached
        }
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let image = UIImage(systemName: name, withConfiguration: config) else { return nil }
        cache[key] = image
        return image
    }
}

/// 一个键的外观。不接收触摸，触摸统一由 KeyboardView 处理（键缝里也能按到）。
final class KeyView: UIView {
    /// 键上显示什么
    struct Face: Equatable {
        var title: String?
        /// 双语切换键（中/En、En/中）右下角的副标识
        var badgeSuffix: String? = nil
        /// 键帽顶部的上划副符号提示
        var subTitle: String? = nil
        /// 键帽底部的下划副符号提示。和上划提示同字时上层不会给（同一个符号标两遍只会更乱）
        var bottomSubTitle: String? = nil
        var symbolName: String?
        var fontSize: CGFloat
        var subFontSize: CGFloat = 10.5
        var isFunction: Bool
        /// 回车键在发送、搜索等场景下用强调色
        var isProminent = false
        /// 上档键锁定 / 单次大写、当前语言等「开启」状态，用字母键底色
        var isOn = false
        /// 键帽右上角的小角标（空格键显示当前输入方案，如「全拼」「小鹤」）
        var cornerBadge: String? = nil
        var cornerBadgeFontSize: CGFloat = 9.5
        /// 键帽左上角的小角标（空格键显示当前模型短名，如「Qwen」「GPT-2」「Lite」；没开就不显示）
        var topLeadingBadge: String? = nil
        var topLeadingBadgeFontSize: CGFloat = 9.5
        /// 键帽左下角的小角标（空格键在调试开关打开时显示解码/上文耗时，如「解码1.2ms·上文38ms」）
        var bottomCornerBadge: String? = nil
        var bottomCornerBadgeFontSize: CGFloat = 8.5
        /// 键帽右下角的小角标（空格键在调试开关打开时显示内存占用，如「34/77MB」）
        var trailingBottomBadge: String? = nil
        var trailingBottomBadgeFontSize: CGFloat = 8.5
    }

    private let subLabel = UILabel()
    private let bottomSubLabel = UILabel()
    private let label = UILabel()
    private let icon = UIImageView()
    private let cornerLabel = UILabel()
    private let topLeadingLabel = UILabel()
    private let bottomCornerLabel = UILabel()
    private let trailingBottomLabel = UILabel()
    private(set) var face: Face?

    var isPressed = false {
        didSet { if isPressed != oldValue { updateColors() } }
    }

    /// 长按空格进入光标触控板模式时隐去键帽字面（对齐原生 iOS 触控板视觉反馈），独立于 isHidden 避免刷新配置时恢复显示
    var isTrackpadDimmed = false {
        didSet {
            guard isTrackpadDimmed != oldValue else { return }
            let alpha: CGFloat = isTrackpadDimmed ? 0 : 1
            subLabel.alpha = alpha
            bottomSubLabel.alpha = alpha
            label.alpha = alpha
            icon.alpha = alpha
            cornerLabel.alpha = alpha
            topLeadingLabel.alpha = alpha
            bottomCornerLabel.alpha = alpha
            trailingBottomLabel.alpha = alpha
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0
        layer.shadowOpacity = 1

        subLabel.textAlignment = .center
        subLabel.adjustsFontSizeToFitWidth = true
        subLabel.minimumScaleFactor = 0.65
        subLabel.baselineAdjustment = .alignCenters

        bottomSubLabel.textAlignment = .center
        bottomSubLabel.adjustsFontSizeToFitWidth = true
        bottomSubLabel.minimumScaleFactor = 0.65
        bottomSubLabel.baselineAdjustment = .alignCenters

        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.baselineAdjustment = .alignCenters
        icon.contentMode = .center

        cornerLabel.textAlignment = .right
        cornerLabel.adjustsFontSizeToFitWidth = true
        cornerLabel.minimumScaleFactor = 0.7
        cornerLabel.baselineAdjustment = .alignCenters
        cornerLabel.isHidden = true

        topLeadingLabel.textAlignment = .left
        topLeadingLabel.adjustsFontSizeToFitWidth = true
        topLeadingLabel.minimumScaleFactor = 0.7
        topLeadingLabel.baselineAdjustment = .alignCenters
        topLeadingLabel.isHidden = true

        bottomCornerLabel.textAlignment = .left
        bottomCornerLabel.adjustsFontSizeToFitWidth = true
        bottomCornerLabel.minimumScaleFactor = 0.7
        bottomCornerLabel.baselineAdjustment = .alignCenters
        bottomCornerLabel.isHidden = true

        trailingBottomLabel.textAlignment = .right
        trailingBottomLabel.adjustsFontSizeToFitWidth = true
        trailingBottomLabel.minimumScaleFactor = 0.7
        trailingBottomLabel.baselineAdjustment = .alignCenters
        trailingBottomLabel.isHidden = true

        addSubview(subLabel)
        addSubview(bottomSubLabel)
        addSubview(label)
        addSubview(icon)
        addSubview(cornerLabel)
        addSubview(topLeadingLabel)
        addSubview(bottomCornerLabel)
        addSubview(trailingBottomLabel)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: KeyView, _: UITraitCollection) in
            view.updateColors()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 只换右下角那个角标（内存读数每秒刷一次，不必整面重配四十几个键）
    func setTrailingBottomBadge(_ text: String?) {
        guard face?.trailingBottomBadge != text else { return }
        face?.trailingBottomBadge = text
        trailingBottomLabel.text = text
        trailingBottomLabel.isHidden = text == nil
        if let text {
            trailingBottomLabel.font = KeyTypography.font(
                ofSize: face?.trailingBottomBadgeFontSize ?? 8.5, weight: .regular, for: text)
        }
        setNeedsLayout()
    }

    func configure(_ newFace: Face, accessibilityLabel: String, accessibilityHint: String? = nil) {
        // 无障碍属性只在真的变了才写：每写一次 UIKit 都要作废并重建这个键的无障碍缓存，
        // 而 `KeyboardView.apply` 一次要过四十几个键 —— 键盘每次刷新都白烧一遍，是打字卡顿的一部分
        if self.accessibilityLabel != accessibilityLabel {
            self.accessibilityLabel = accessibilityLabel
        }
        if self.accessibilityHint != accessibilityHint {
            self.accessibilityHint = accessibilityHint
        }
        guard newFace != face else { return }
        let layoutChanged = (newFace.subTitle != nil) != (face?.subTitle != nil)
            || (newFace.bottomSubTitle != nil) != (face?.bottomSubTitle != nil)
            || newFace.fontSize != face?.fontSize
            || newFace.subFontSize != face?.subFontSize
            || newFace.symbolName != face?.symbolName
            || newFace.cornerBadge != face?.cornerBadge
            || newFace.cornerBadgeFontSize != face?.cornerBadgeFontSize
            || newFace.topLeadingBadge != face?.topLeadingBadge
            || newFace.topLeadingBadgeFontSize != face?.topLeadingBadgeFontSize
            || newFace.bottomCornerBadge != face?.bottomCornerBadge
            || newFace.bottomCornerBadgeFontSize != face?.bottomCornerBadgeFontSize
            || newFace.trailingBottomBadge != face?.trailingBottomBadge
            || newFace.trailingBottomBadgeFontSize != face?.trailingBottomBadgeFontSize
        face = newFace

        subLabel.text = newFace.subTitle
        subLabel.isHidden = newFace.subTitle == nil
        if newFace.subTitle != nil {
            subLabel.font = KeyTypography.font(ofSize: newFace.subFontSize, weight: .regular, for: newFace.subTitle)
        }

        bottomSubLabel.text = newFace.bottomSubTitle
        bottomSubLabel.isHidden = newFace.bottomSubTitle == nil
        if newFace.bottomSubTitle != nil {
            bottomSubLabel.font = KeyTypography.font(
                ofSize: newFace.subFontSize, weight: .regular, for: newFace.bottomSubTitle)
        }

        cornerLabel.text = newFace.cornerBadge
        cornerLabel.isHidden = newFace.cornerBadge == nil
        if let badge = newFace.cornerBadge {
            cornerLabel.font = KeyTypography.font(ofSize: newFace.cornerBadgeFontSize, weight: .medium, for: badge)
        }

        topLeadingLabel.text = newFace.topLeadingBadge
        topLeadingLabel.isHidden = newFace.topLeadingBadge == nil
        if let badge = newFace.topLeadingBadge {
            topLeadingLabel.font = KeyTypography.font(
                ofSize: newFace.topLeadingBadgeFontSize, weight: .medium, for: badge)
        }

        bottomCornerLabel.text = newFace.bottomCornerBadge
        bottomCornerLabel.isHidden = newFace.bottomCornerBadge == nil
        if let badge = newFace.bottomCornerBadge {
            bottomCornerLabel.font = KeyTypography.font(ofSize: newFace.bottomCornerBadgeFontSize, weight: .regular, for: badge)
        }

        trailingBottomLabel.text = newFace.trailingBottomBadge
        trailingBottomLabel.isHidden = newFace.trailingBottomBadge == nil
        if let badge = newFace.trailingBottomBadge {
            trailingBottomLabel.font = KeyTypography.font(
                ofSize: newFace.trailingBottomBadgeFontSize, weight: .regular, for: badge)
        }

        label.isHidden = newFace.title == nil
        if let name = newFace.symbolName,
           let image = KeyboardSymbolCache.image(named: name, pointSize: newFace.fontSize, weight: .regular) {
            icon.image = image
            icon.isHidden = false
        } else {
            icon.image = nil
            icon.isHidden = true
        }
        if layoutChanged { setNeedsLayout() }
        updateColors()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let compact = bounds.height < 36
        let subTop: CGFloat = compact ? 1.5 : 2.5
        let subHeight: CGFloat = compact ? 10 : 13
        let hasTop = face?.subTitle != nil
        let hasBottom = face?.bottomSubTitle != nil

        if hasTop {
            subLabel.frame = CGRect(x: 2, y: subTop, width: max(0, bounds.width - 4), height: subHeight)
        } else {
            subLabel.frame = .zero
        }
        if hasBottom {
            bottomSubLabel.frame = CGRect(
                x: 2, y: bounds.height - subHeight - subTop,
                width: max(0, bounds.width - 4), height: subHeight)
        } else {
            bottomSubLabel.frame = .zero
        }

        if hasTop || hasBottom {
            // 有提示的那一侧让出一条给小字，没有提示的那一侧保留和平时一样的留白。
            // 上下两条小字的字号一样，所以两侧让出的高度也取同一个值，主字始终居中
            let inset = round(bounds.height * (compact ? 0.26 : 0.22))
            let mainTop = hasTop ? inset : subTop
            let mainBottom = hasBottom ? bounds.height - inset : bounds.height - 1
            label.frame = CGRect(x: 2, y: mainTop, width: max(0, bounds.width - 4),
                                 height: max(0, mainBottom - mainTop))
        } else {
            label.frame = bounds.insetBy(dx: 2, dy: 0)
        }
        icon.frame = bounds
        if let badge = face?.cornerBadge {
            let size = (badge as NSString).size(withAttributes: [
                .font: KeyTypography.font(ofSize: face?.cornerBadgeFontSize ?? 9.5, weight: .medium, for: badge),
            ])
            let badgeWidth = min(bounds.width * 0.5, ceil(size.width) + 2)
            let badgeHeight = ceil(size.height)
            // 贴右上角；键矮（横屏）时上边距再压一点
            let top: CGFloat = bounds.height < 36 ? 1.5 : 3
            cornerLabel.frame = CGRect(x: max(1, bounds.width - badgeWidth - 4), y: top,
                                       width: badgeWidth, height: badgeHeight)
        } else {
            cornerLabel.frame = .zero
        }
        if let badge = face?.topLeadingBadge {
            let size = (badge as NSString).size(withAttributes: [
                .font: KeyTypography.font(
                    ofSize: face?.topLeadingBadgeFontSize ?? 9.5, weight: .medium, for: badge),
            ])
            let badgeWidth = min(bounds.width * 0.5, ceil(size.width) + 2)
            let badgeHeight = ceil(size.height)
            let top: CGFloat = bounds.height < 36 ? 1.5 : 3
            topLeadingLabel.frame = CGRect(x: 4, y: top, width: badgeWidth, height: badgeHeight)
        } else {
            topLeadingLabel.frame = .zero
        }
        if let badge = face?.bottomCornerBadge {
            let size = (badge as NSString).size(withAttributes: [
                .font: KeyTypography.font(ofSize: face?.bottomCornerBadgeFontSize ?? 8.5, weight: .regular, for: badge),
            ])
            // 贴左下角；宽度上限给键宽的一半，超长自动缩字号
            let badgeWidth = min(bounds.width * 0.5, ceil(size.width) + 2)
            let badgeHeight = ceil(size.height)
            let bottom: CGFloat = bounds.height < 36 ? 1.5 : 2.5
            bottomCornerLabel.frame = CGRect(x: 4, y: bounds.height - badgeHeight - bottom,
                                             width: badgeWidth, height: badgeHeight)
        } else {
            bottomCornerLabel.frame = .zero
        }
        if let badge = face?.trailingBottomBadge {
            let size = (badge as NSString).size(withAttributes: [
                .font: KeyTypography.font(
                    ofSize: face?.trailingBottomBadgeFontSize ?? 8.5, weight: .regular, for: badge),
            ])
            // 贴右下角，和左下角那个角标分居两端
            let badgeWidth = min(bounds.width * 0.5, ceil(size.width) + 2)
            let badgeHeight = ceil(size.height)
            let bottom: CGFloat = bounds.height < 36 ? 1.5 : 2.5
            trailingBottomLabel.frame = CGRect(
                x: max(4, bounds.width - badgeWidth - 4),
                y: bounds.height - badgeHeight - bottom,
                width: badgeWidth,
                height: badgeHeight)
        } else {
            trailingBottomLabel.frame = .zero
        }
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    private func updateColors() {
        guard let face else { return }
        let background: UIColor
        let foreground: UIColor
        if face.isProminent && !isPressed {
            background = KeyboardTheme.accent
            foreground = KeyboardTheme.accentText
        } else if face.isFunction {
            background = (isPressed || face.isOn) ? KeyboardTheme.functionKeyPressed : KeyboardTheme.functionKey
            foreground = KeyboardTheme.keyText
        } else {
            background = isPressed ? KeyboardTheme.letterKeyPressed : KeyboardTheme.letterKey
            foreground = KeyboardTheme.keyText
        }
        backgroundColor = background
        subLabel.textColor = KeyboardTheme.keyHintText
        cornerLabel.textColor = KeyboardTheme.keyHintText
        bottomCornerLabel.textColor = KeyboardTheme.keyHintText
        trailingBottomLabel.textColor = KeyboardTheme.keyHintText
        if let title = face.title, let suffix = face.badgeSuffix {
            let text = NSMutableAttributedString(
                string: title,
                attributes: [
                    .font: UIFont.systemFont(ofSize: face.fontSize, weight: .regular),
                    .foregroundColor: foreground,
                ]
            )
            text.append(NSAttributedString(
                string: suffix,
                attributes: [
                    .font: UIFont.systemFont(ofSize: face.subFontSize, weight: .regular),
                    .foregroundColor: KeyboardTheme.keyHintText,
                    .baselineOffset: -2,
                ]
            ))
            label.attributedText = text
        } else {
            label.attributedText = nil
            label.text = face.title
            label.font = KeyTypography.font(ofSize: face.fontSize, weight: .regular, for: face.title)
            label.textColor = foreground
        }
        icon.tintColor = foreground
        layer.shadowColor = KeyboardTheme.keyShadow.resolvedColor(with: traitCollection).cgColor
    }
}
