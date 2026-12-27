import UIKit

/// 输入方案设置子页面：在快捷设置面板的按键区原位显示，不改变键盘高度。
///
/// **自签名安装时键盘扩展拿不到 App Group 权限，主 App 里改的设置键盘读不到**
/// （`IMESettings.loadForKeyboard` 读的是键盘容器里的覆盖文件），所以这里是键盘内
/// 唯一能选双拼方案的地方：全拼 + 8 种双拼，3 列 × 3 行一格一项，点一下即生效。
protocol InputSchemeSettingsViewDelegate: AnyObject {
    /// 选中某个方案（调用方负责保存并刷新键盘）
    func inputSchemeSettingsView(_ view: InputSchemeSettingsView,
                                 didSelect scheme: IMESettings.ShuangpinScheme)
    /// 点「完成」返回快捷设置网格
    func inputSchemeSettingsViewDidFinish(_ view: InputSchemeSettingsView)
}

final class InputSchemeSettingsView: UIView {
    private static let schemes = IMESettings.ShuangpinScheme.pickerOrder

    private let titleLabel = UILabel()
    private let doneButton = UIButton(type: .system)
    private let captionLabel = UILabel()
    private let cellButtons: [UIButton] = InputSchemeSettingsView.schemes.map { _ in
        UIButton(type: .system)
    }

    weak var delegate: InputSchemeSettingsViewDelegate?

    private var selected: IMESettings.ShuangpinScheme = .none
    private var landscape = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTheme.background

        titleLabel.text = "输入方案"
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = KeyboardTheme.keyText
        addSubview(titleLabel)

        doneButton.setTitle("完成", for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        doneButton.setTitleColor(KeyboardTheme.accent, for: .normal)
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        doneButton.accessibilityLabel = "完成输入方案设置"
        addSubview(doneButton)

        captionLabel.text = "点一下即生效；双拼只在 26 键全键盘下生效"
        captionLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        captionLabel.textColor = KeyboardTheme.secondaryText
        captionLabel.adjustsFontSizeToFitWidth = true
        captionLabel.minimumScaleFactor = 0.85
        addSubview(captionLabel)

        for (index, button) in cellButtons.enumerated() {
            button.tag = index
            button.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.75
            button.layer.cornerRadius = 8
            button.layer.cornerCurve = .continuous
            button.addTarget(self, action: #selector(cellTapped(_:)), for: .touchUpInside)
            addSubview(button)
        }

        refreshCells()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 面板每次 render 都会同步当前设置（含键盘里刚选过的方案）与横竖屏
    func apply(_ newSettings: IMESettings, landscape newLandscape: Bool) {
        selected = newSettings.shuangpin
        landscape = newLandscape
        refreshCells()
        setNeedsLayout()
    }

    private func refreshCells() {
        for (index, button) in cellButtons.enumerated() {
            guard Self.schemes.indices.contains(index) else { continue }
            let scheme = Self.schemes[index]
            let isOn = scheme == selected
            button.setTitle((isOn ? "✓ " : "") + scheme.title, for: .normal)
            button.backgroundColor = isOn ? KeyboardTheme.panelAccentFill : KeyboardTheme.panelCard
            button.setTitleColor(isOn ? KeyboardTheme.pinnedText : KeyboardTheme.keyText,
                                 for: .normal)
            button.accessibilityLabel = scheme.title
            button.accessibilityTraits = isOn ? [.button, .selected] : [.button]
        }
    }

    @objc private func cellTapped(_ sender: UIButton) {
        guard Self.schemes.indices.contains(sender.tag) else { return }
        let scheme = Self.schemes[sender.tag]
        guard scheme != selected else { return }
        selected = scheme
        refreshCells()
        delegate?.inputSchemeSettingsView(self, didSelect: scheme)
    }

    @objc private func doneTapped() {
        delegate?.inputSchemeSettingsViewDidFinish(self)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let compact = landscape || bounds.height < 200
        let padX: CGFloat = 10
        let topPad: CGFloat = compact ? 2 : 6
        let bottomPad: CGFloat = compact ? 2 : 6
        let headerH: CGFloat = compact ? 20 : 26
        let gap: CGFloat = compact ? 2 : 4
        let captionH: CGFloat = compact ? 0 : 13
        let width = bounds.width
        let contentWidth = max(0, width - padX * 2)

        titleLabel.frame = CGRect(x: padX, y: topPad, width: 140, height: headerH)
        let doneWidth: CGFloat = 44
        doneButton.frame = CGRect(x: width - padX - doneWidth, y: topPad,
                                  width: doneWidth, height: headerH)

        captionLabel.isHidden = compact
        captionLabel.frame = compact
            ? CGRect.zero
            : CGRect(x: padX + 2, y: topPad + headerH + gap,
                     width: contentWidth - 4, height: captionH)

        let contentTop = topPad + headerH + gap + (compact ? 0 : captionH + gap) + gap
        let available = max(0, bounds.height - bottomPad - contentTop)
        let columns = 3
        let rows = max(1, (cellButtons.count + columns - 1) / columns)
        let cellGap: CGFloat = compact ? 3 : 5
        let cellH = min(compact ? 26 : 32,
                        max(20, (available - cellGap * CGFloat(rows - 1)) / CGFloat(rows)))
        let gridH = cellH * CGFloat(rows) + cellGap * CGFloat(rows - 1)
        let gridY = contentTop + max(0, (available - gridH) / 2)
        let cellW = max(0, (contentWidth - cellGap * CGFloat(columns - 1)) / CGFloat(columns))
        for (index, button) in cellButtons.enumerated() {
            let row = index / columns
            let column = index % columns
            button.frame = CGRect(x: padX + CGFloat(column) * (cellW + cellGap),
                                  y: gridY + CGFloat(row) * (cellH + cellGap),
                                  width: cellW, height: cellH)
            button.titleLabel?.font = .systemFont(ofSize: compact ? 11 : 12, weight: .medium)
        }
    }
}