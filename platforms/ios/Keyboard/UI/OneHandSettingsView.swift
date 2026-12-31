import UIKit

/// 单手模式设置子页面：在快捷设置面板的按键区原位显示，不改变键盘高度。
/// 上半是「关闭 / 右手 / 左手」三选一，下半是键盘宽度滑杆（65%–85%，步进 5%）。
protocol OneHandSettingsViewDelegate: AnyObject {
    /// 选了关闭 / 左手 / 右手（调用方负责保存并刷新键盘）
    func oneHandSettingsView(_ view: OneHandSettingsView, didSelect mode: IMESettings.OneHandMode)
    /// 调了键盘宽度百分比（65–85）
    func oneHandSettingsView(_ view: OneHandSettingsView, didChangeWidthPercent percent: Int)
    /// 点「完成」返回快捷设置网格
    func oneHandSettingsViewDidFinish(_ view: OneHandSettingsView)
}

final class OneHandSettingsView: UIView {
    private static let modes: [IMESettings.OneHandMode] = IMESettings.OneHandMode.pickerOrder

    private let titleLabel = UILabel()
    private let doneButton = UIButton(type: .system)
    private let captionLabel = UILabel()
    private let modeButtons: [UIButton] = OneHandSettingsView.modes.map { _ in UIButton(type: .system) }
    private let widthRow = NumericControlRow(
        title: "键盘宽度",
        range: IMESettings.oneHandWidthRange,
        defaultValue: IMESettings.defaultOneHandWidthPercent,
        unit: "%",
        stepNames: (decrease: "变窄", increase: "变宽"),
        sliderSuffix: "百分比"
    )

    weak var delegate: OneHandSettingsViewDelegate?

    private var selected: IMESettings.OneHandMode = .off
    private var landscape = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTheme.background

        titleLabel.text = "单手模式"
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = KeyboardTheme.keyText
        addSubview(titleLabel)

        doneButton.setTitle("完成", for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        doneButton.setTitleColor(KeyboardTheme.accent, for: .normal)
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        doneButton.accessibilityLabel = "完成单手模式设置"
        addSubview(doneButton)

        captionLabel.text = "键盘贴靠拇指一侧，另一侧为拇指托盘；横屏与折叠屏展开时自动关闭"
        captionLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        captionLabel.textColor = KeyboardTheme.secondaryText
        captionLabel.adjustsFontSizeToFitWidth = true
        captionLabel.minimumScaleFactor = 0.85
        addSubview(captionLabel)

        for (index, button) in modeButtons.enumerated() {
            button.tag = index
            button.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.75
            button.layer.cornerRadius = 8
            button.layer.cornerCurve = .continuous
            button.addTarget(self, action: #selector(modeTapped(_:)), for: .touchUpInside)
            addSubview(button)
        }

        widthRow.onChange = { [weak self] percent in
            guard let self else { return }
            self.delegate?.oneHandSettingsView(self, didChangeWidthPercent: percent)
        }
        addSubview(widthRow)

        refreshCells()
        refreshWidthRow()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 面板每次 render 都会同步当前设置与横竖屏
    func apply(_ newSettings: IMESettings, landscape newLandscape: Bool) {
        selected = newSettings.oneHandMode
        landscape = newLandscape
        widthRow.configure(value: IMESettings.oneHandWidthRange.clamped(newSettings.oneHandWidthPercent))
        refreshCells()
        refreshWidthRow()
        setNeedsLayout()
    }

    private func refreshCells() {
        for (index, button) in modeButtons.enumerated() {
            guard Self.modes.indices.contains(index) else { continue }
            let mode = Self.modes[index]
            let isOn = mode == selected
            button.setTitle((isOn ? "✓ " : "") + mode.title, for: .normal)
            button.backgroundColor = isOn ? KeyboardTheme.panelAccentFill : KeyboardTheme.panelCard
            button.setTitleColor(isOn ? KeyboardTheme.pinnedText : KeyboardTheme.keyText, for: .normal)
            button.accessibilityLabel = "单手模式\(mode.title)"
            button.accessibilityTraits = isOn ? [.button, .selected] : [.button]
        }
    }

    private func refreshWidthRow() {
        let enabled = selected != .off
        widthRow.isUserInteractionEnabled = enabled
        widthRow.alpha = enabled ? 1 : 0.45
        widthRow.accessibilityElementsHidden = !enabled
    }

    @objc private func modeTapped(_ sender: UIButton) {
        guard Self.modes.indices.contains(sender.tag) else { return }
        let mode = Self.modes[sender.tag]
        guard mode != selected else { return }
        selected = mode
        refreshCells()
        refreshWidthRow()
        delegate?.oneHandSettingsView(self, didSelect: mode)
    }

    @objc private func doneTapped() {
        delegate?.oneHandSettingsViewDidFinish(self)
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

        titleLabel.frame = CGRect(x: padX, y: topPad, width: 160, height: headerH)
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
        let columns = modeButtons.count
        let cellGap: CGFloat = compact ? 3 : 5
        let cellH = min(compact ? 26 : 32, max(22, (available - (compact ? gap : gap * 2)) * 0.45))
        let rowH = min(compact ? 28 : 36, max(24, available - cellH - gap))
        let totalH = cellH + gap + rowH
        let startY = contentTop + max(0, (available - totalH) / 2)

        let cellW = max(0, (contentWidth - cellGap * CGFloat(columns - 1)) / CGFloat(columns))
        for (index, button) in modeButtons.enumerated() {
            button.frame = CGRect(x: padX + CGFloat(index) * (cellW + cellGap),
                                  y: startY, width: cellW, height: cellH)
            button.titleLabel?.font = .systemFont(ofSize: compact ? 11 : 12, weight: .medium)
        }
        widthRow.frame = CGRect(x: padX + 2, y: startY + cellH + gap,
                                width: contentWidth - 4, height: rowH)
    }
}
