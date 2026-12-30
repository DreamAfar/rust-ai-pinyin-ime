import UIKit

/// 小伙伴角色设置子页面：在快捷设置面板的按键区原位显示，不改变键盘高度。
/// 与「输入方案」一致，点一格即落盘并立即刷新键盘；最后一格是「随机」——
/// 每次唤起键盘时从全部实际角色里随机抽一只（尽量不跟上一次重复）。
protocol CompanionCoatSettingsViewDelegate: AnyObject {
    /// 选中某个角色或随机（调用方负责保存并刷新键盘）
    func companionCoatSettingsView(_ view: CompanionCoatSettingsView,
                                   didSelect coat: IMESettings.CompanionCoat)
    /// 点「完成」返回快捷设置网格
    func companionCoatSettingsViewDidFinish(_ view: CompanionCoatSettingsView)
}

final class CompanionCoatSettingsView: UIView {
    private static let coats = IMESettings.CompanionCoat.pickerOrder

    private let titleLabel = UILabel()
    private let doneButton = UIButton(type: .system)
    private let captionLabel = UILabel()
    private let cellButtons: [UIButton] = CompanionCoatSettingsView.coats.map { _ in
        UIButton(type: .system)
    }

    weak var delegate: CompanionCoatSettingsViewDelegate?

    private var selected: IMESettings.CompanionCoat = .black
    private var landscape = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTheme.background

        titleLabel.text = "小伙伴角色"
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = KeyboardTheme.keyText
        addSubview(titleLabel)

        doneButton.setTitle("完成", for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        doneButton.setTitleColor(KeyboardTheme.accent, for: .normal)
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        doneButton.accessibilityLabel = "完成小伙伴角色设置"
        addSubview(doneButton)

        captionLabel.text = "点一下即生效；“随机”每次唤起键盘换一只"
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

    /// 面板每次 render 都会同步当前设置（含键盘里刚选过的角色）与横竖屏
    func apply(_ newSettings: IMESettings, landscape newLandscape: Bool) {
        selected = newSettings.companionCoat
        landscape = newLandscape
        refreshCells()
        setNeedsLayout()
    }

    private func refreshCells() {
        for (index, button) in cellButtons.enumerated() {
            guard Self.coats.indices.contains(index) else { continue }
            let coat = Self.coats[index]
            let isOn = coat == selected
            button.setTitle((isOn ? "✓ " : "") + coat.title, for: .normal)
            button.backgroundColor = isOn ? KeyboardTheme.panelAccentFill : KeyboardTheme.panelCard
            button.setTitleColor(isOn ? KeyboardTheme.pinnedText : KeyboardTheme.keyText,
                                 for: .normal)
            button.accessibilityLabel = coat == .random ? "随机（每次唤起键盘换一只）" : coat.title
            button.accessibilityTraits = isOn ? [.button, .selected] : [.button]
        }
    }

    @objc private func cellTapped(_ sender: UIButton) {
        guard Self.coats.indices.contains(sender.tag) else { return }
        let coat = Self.coats[sender.tag]
        guard coat != selected else { return }
        selected = coat
        refreshCells()
        delegate?.companionCoatSettingsView(self, didSelect: coat)
    }

    @objc private func doneTapped() {
        delegate?.companionCoatSettingsViewDidFinish(self)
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
        let columns = 4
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