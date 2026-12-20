import UIKit

protocol SyncConfigViewDelegate: AnyObject {
    /// 点「完成」：保存配置并退出同步页面
    func syncConfigViewDidTapFinish(_ view: SyncConfigView, config: SyncConfig)
    /// 点「测试连接」
    func syncConfigView(_ view: SyncConfigView, didRequestTest config: SyncConfig)
    /// 点「同步」
    func syncConfigView(_ view: SyncConfigView, didRequestSync config: SyncConfig)
}

/// 键盘侧「同步数据」页面：盖在键盘上方（键盘整体向上长高一截），下方按键照常显示，
/// 由控制器把按键转发到当前选中的输入框（与滑动设置的自定义字符输入同一套机制）。
///
/// 纯 UIKit 轻量视图，不加载任何模型；只在用户从快捷设置点进「同步数据」时创建，
/// 内存警告时随其他隐藏面板一起释放，不增加键盘常驻内存。
final class SyncConfigView: UIView {
    enum Field: Int, CaseIterable {
        case url, username, password
    }

    weak var delegate: SyncConfigViewDelegate?

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    private let titleLabel = UILabel()
    private let testButton = UIButton(type: .system)
    private let syncButton = UIButton(type: .system)
    private let finishButton = UIButton(type: .system)
    private let statusLabel = UILabel()

    private var fieldLabels: [UILabel] = []
    private var fieldRows: [UIView] = []
    private var fields: [UITextField] = []
    private var fieldButtons: [UIButton] = []
    private var chipButtons: [UIButton] = []

    private var config = SyncConfig()
    private var selectedChips: [Bool] = [true, true, true, true]
    private var hasFullAccess = false
    private var busy = false
    private(set) var activeField: Field?

    private static let chipTitles = ["设置", "常用语", "剪贴板", "用户词"]
    private static let fieldTitles = ["网址", "账号", "密码"]
    private static let placeholders = ["https://dav.jianguoyun.com/dav/", "网盘账号 / 邮箱", "应用密码"]

    /// 同步页面高度（长在键盘上方，不改变按键区高度）
    static func height(landscape: Bool) -> CGFloat {
        landscape ? 148 : 182
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTheme.background

        titleLabel.text = "同步数据"
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = KeyboardTheme.keyText
        addSubview(titleLabel)

        testButton.setTitle("测试连接", for: .normal)
        testButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        testButton.setTitleColor(KeyboardTheme.accent, for: .normal)
        testButton.backgroundColor = KeyboardTheme.panelCard
        testButton.layer.cornerRadius = 7
        testButton.layer.cornerCurve = .continuous
        testButton.addTarget(self, action: #selector(tapTest), for: .touchUpInside)
        addSubview(testButton)

        syncButton.setTitle("同步", for: .normal)
        syncButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        syncButton.setTitleColor(KeyboardTheme.accentText, for: .normal)
        syncButton.backgroundColor = KeyboardTheme.accent
        syncButton.layer.cornerRadius = 7
        syncButton.layer.cornerCurve = .continuous
        syncButton.addTarget(self, action: #selector(tapSync), for: .touchUpInside)
        addSubview(syncButton)

        finishButton.setTitle("完成", for: .normal)
        finishButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        finishButton.setTitleColor(KeyboardTheme.secondaryText, for: .normal)
        finishButton.addTarget(self, action: #selector(tapFinish), for: .touchUpInside)
        addSubview(finishButton)

        for index in 0..<Field.allCases.count {
            let row = UIView()
            row.layer.cornerRadius = 7
            row.layer.cornerCurve = .continuous
            row.clipsToBounds = true
            addSubview(row)
            fieldRows.append(row)

            let label = UILabel()
            label.text = Self.fieldTitles[index]
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textAlignment = .center
            row.addSubview(label)
            fieldLabels.append(label)

            let field = UITextField()
            field.font = .systemFont(ofSize: 13)
            field.textColor = KeyboardTheme.keyText
            field.backgroundColor = .clear
            field.borderStyle = .none
            field.placeholder = Self.placeholders[index]
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.spellCheckingType = .no
            field.smartQuotesType = .no
            field.smartDashesType = .no
            field.isSecureTextEntry = index == Field.password.rawValue
            field.isUserInteractionEnabled = false
            row.addSubview(field)
            fields.append(field)

            let button = UIButton(type: .custom)
            button.backgroundColor = .clear
            button.tag = index
            button.addTarget(self, action: #selector(tapField(_:)), for: .touchUpInside)
            row.addSubview(button)
            fieldButtons.append(button)
        }

        for index in 0..<Self.chipTitles.count {
            let button = UIButton(type: .system)
            button.setTitle(Self.chipTitles[index], for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
            button.layer.cornerRadius = 7
            button.layer.cornerCurve = .continuous
            button.tag = index
            button.addTarget(self, action: #selector(tapChip(_:)), for: .touchUpInside)
            addSubview(button)
            chipButtons.append(button)
        }

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = KeyboardTheme.secondaryText
        statusLabel.numberOfLines = 1
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.8
        addSubview(statusLabel)

        refreshChips()
        refreshFieldStyles()
        refreshButtons()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 内容

    func configure(config: SyncConfig, hasFullAccess: Bool, busy: Bool, status: String) {
        self.config = config
        self.hasFullAccess = hasFullAccess
        self.busy = busy
        fields[0].text = config.url
        fields[1].text = config.username
        fields[2].text = config.password
        selectedChips = [config.syncSettings, config.syncPhrases, config.syncClipboard, config.syncUserWords]
        statusLabel.text = status
        if config.normalizedURL.isEmpty {
            activeField = .url
        } else if config.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            activeField = .username
        } else {
            activeField = nil
        }
        refreshChips()
        refreshFieldStyles()
        refreshButtons()
        setNeedsLayout()
    }

    func setStatus(_ text: String, busy: Bool) {
        statusLabel.text = text
        self.busy = busy
        refreshButtons()
    }

    func currentConfig() -> SyncConfig {
        var value = config
        value.url = fields[0].text ?? ""
        value.username = fields[1].text ?? ""
        value.password = fields[2].text ?? ""
        value.syncSettings = selectedChips[0]
        value.syncPhrases = selectedChips[1]
        value.syncClipboard = selectedChips[2]
        value.syncUserWords = selectedChips[3]
        return value
    }

    // MARK: - 输入转发（由控制器在按键时调用）

    func insertText(_ text: String) {
        guard let field = activeField else { return }
        let target = fields[field.rawValue]
        target.text = (target.text ?? "") + text
    }

    func deleteBackward() {
        guard let field = activeField else { return }
        let target = fields[field.rawValue]
        var value = target.text ?? ""
        if !value.isEmpty { value.removeLast() }
        target.text = value
    }

    /// 回车键：依次跳到下一个输入框，密码框回车结束输入
    func commitField() {
        switch activeField {
        case .url?:
            selectField(.username)
        case .username?:
            selectField(.password)
        case .password?:
            activeField = nil
            refreshFieldStyles()
        case nil:
            selectField(.url)
        }
    }

    // MARK: - 交互

    private func selectField(_ field: Field) {
        activeField = field
        refreshFieldStyles()
    }

    @objc private func tapField(_ sender: UIButton) {
        guard let field = Field(rawValue: sender.tag) else { return }
        selectField(field)
    }

    @objc private func tapChip(_ sender: UIButton) {
        let index = sender.tag
        guard selectedChips.indices.contains(index) else { return }
        selectedChips[index].toggle()
        refreshChips()
    }

    @objc private func tapTest() {
        guard hasFullAccess, !busy else { return }
        delegate?.syncConfigView(self, didRequestTest: currentConfig())
    }

    @objc private func tapSync() {
        guard hasFullAccess, !busy else { return }
        delegate?.syncConfigView(self, didRequestSync: currentConfig())
    }

    @objc private func tapFinish() {
        guard !busy else { return }
        activeField = nil
        refreshFieldStyles()
        delegate?.syncConfigViewDidTapFinish(self, config: currentConfig())
    }

    private func refreshChips() {
        for (index, button) in chipButtons.enumerated() where selectedChips.indices.contains(index) {
            let on = selectedChips[index]
            button.backgroundColor = on ? KeyboardTheme.panelAccentFill : KeyboardTheme.panelCard
            button.setTitleColor(on ? KeyboardTheme.pinnedText : KeyboardTheme.keyText, for: .normal)
            button.layer.borderWidth = on ? 1 : 0
            button.layer.borderColor = on
                ? KeyboardTheme.panelAccentBorder.resolvedColor(with: traitCollection).cgColor
                : nil
            button.accessibilityLabel = Self.chipTitles[index]
            button.accessibilityValue = on ? "已勾选" : "未勾选"
            button.accessibilityTraits = on ? [.button, .selected] : [.button]
        }
    }

    private func refreshFieldStyles() {
        for (index, row) in fieldRows.enumerated() {
            guard let field = Field(rawValue: index) else { continue }
            let active = activeField == field
            row.backgroundColor = active ? KeyboardTheme.panelCardActive : KeyboardTheme.panelCard
            row.layer.borderWidth = active ? 1.2 : 0
            row.layer.borderColor = active
                ? KeyboardTheme.accent.resolvedColor(with: traitCollection).cgColor
                : nil
            fieldLabels[index].textColor = active ? KeyboardTheme.accent : KeyboardTheme.secondaryText
        }
    }

    private func refreshButtons() {
        let enabled = hasFullAccess && !busy
        testButton.isEnabled = enabled
        syncButton.isEnabled = enabled
        finishButton.isEnabled = !busy
        testButton.alpha = enabled ? 1 : 0.45
        syncButton.alpha = enabled ? 1 : 0.45
        syncButton.setTitle(busy ? "同步中" : "同步", for: .normal)
    }

    // MARK: - 布局

    override func layoutSubviews() {
        super.layoutSubviews()
        let compact = bounds.height < 165
        let inset = 8 + horizontalInset
        let width = bounds.width
        let headerH: CGFloat = compact ? 26 : 30

        titleLabel.frame = CGRect(x: inset + 4, y: 0, width: 76, height: headerH)
        let finishW: CGFloat = 40
        let syncW: CGFloat = 54
        let testW: CGFloat = 64
        let gap: CGFloat = 5
        finishButton.frame = CGRect(x: width - inset - finishW, y: 2, width: finishW, height: headerH - 4)
        syncButton.frame = CGRect(x: finishButton.frame.minX - gap - syncW, y: 2, width: syncW, height: headerH - 4)
        testButton.frame = CGRect(x: syncButton.frame.minX - gap - testW, y: 2, width: testW, height: headerH - 4)

        let rowH: CGFloat = compact ? 24 : 28
        let rowGap: CGFloat = compact ? 2 : 4
        var y = headerH + (compact ? 2 : 4)
        let labelW: CGFloat = 38
        let contentW = max(0, width - inset * 2)
        for index in 0..<fieldRows.count {
            let row = fieldRows[index]
            row.frame = CGRect(x: inset, y: y, width: contentW, height: rowH)
            fieldLabels[index].frame = CGRect(x: 4, y: 0, width: labelW, height: rowH)
            fields[index].frame = CGRect(x: 6 + labelW, y: 0, width: max(0, contentW - labelW - 14), height: rowH)
            fieldButtons[index].frame = row.bounds
            y += rowH + rowGap
        }

        let chipGap: CGFloat = 6
        let chipW = max(0, (contentW - chipGap * 3) / 4)
        let chipH: CGFloat = compact ? 22 : 26
        y += compact ? 1 : 2
        for index in 0..<chipButtons.count {
            chipButtons[index].frame = CGRect(x: inset + CGFloat(index) * (chipW + chipGap), y: y, width: chipW, height: chipH)
        }
        y += chipH + (compact ? 2 : 3)
        statusLabel.frame = CGRect(x: inset + 4, y: y, width: max(0, contentW - 8), height: max(0, bounds.height - y - 2))
    }
}
