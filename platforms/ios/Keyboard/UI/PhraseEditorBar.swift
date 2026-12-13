import UIKit

/// 键盘里编辑常用语时，压在按键区最上面的一条编辑栏（下面照常是字母键）。
///
/// **为什么不用 `UITextField`**：键盘扩展里没有系统键盘可以给输入框用（扩展自己就是输入视图），
/// 放一个真输入框要么弹不出来、要么递归地把自己的键盘叫出来。所以这里只负责「显示」，
/// 真正吃按键的还是下面那盘字母键 —— 控制器把 `InputController.output` 换成编辑缓冲
/// （`PhraseEditingOutput`），拼音、候选、退格、空格全走原来那条路，只是落进缓冲而不是宿主输入框。
///
/// 两行分别是正文和别名，点哪一行就编哪一行。文字**右对齐**：打字是从末尾往前长的，
/// 右对齐天然把正在写的那一头留在可见范围内，不用额外做光标跟随。
final class PhraseEditorBar: UIView {
    enum Field: Equatable {
        case text
        case alias
    }

    struct State: Equatable {
        var text = ""
        var alias = ""
        var field: Field = .text
        var landscape = false
    }

    var onCancel: (() -> Void)?
    var onSave: (() -> Void)?
    var onSelectField: ((Field) -> Void)?
    /// 任何点按都给一次触感（面板不知道按键音开没开，交给控制器）
    var onTouchDown: (() -> Void)?

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    private let cancelButton = UIButton(type: .system)
    private let saveButton = UIButton(type: .system)
    private let textRow = EditorFieldRow(field: .text)
    private let aliasRow = EditorFieldRow(field: .alias)

    private var state = State()

    /// 竖屏 46、横屏 40：两条 13pt 的行，加一点上下留白
    static func height(landscape: Bool) -> CGFloat { landscape ? 40 : 46 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTheme.background

        cancelButton.setTitle("取消", for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 14)
        cancelButton.tintColor = KeyboardTheme.secondaryText
        cancelButton.accessibilityLabel = "取消编辑"
        cancelButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onTouchDown?()
            self.onCancel?()
        }, for: .touchUpInside)
        addSubview(cancelButton)

        saveButton.setTitle("保存", for: .normal)
        saveButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        saveButton.tintColor = KeyboardTheme.pinnedText
        saveButton.accessibilityLabel = "保存常用语"
        saveButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onTouchDown?()
            self.onSave?()
        }, for: .touchUpInside)
        addSubview(saveButton)

        textRow.onSelect = { [weak self] in
            guard let self else { return }
            self.onTouchDown?()
            self.onSelectField?(.text)
        }
        aliasRow.onSelect = { [weak self] in
            guard let self else { return }
            self.onTouchDown?()
            self.onSelectField?(.alias)
        }
        addSubview(textRow)
        addSubview(aliasRow)

        apply(state)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(_ newState: State) {
        guard newState != state else { return }
        state = newState
        let landscape = newState.landscape
        textRow.configure(
            text: newState.text,
            placeholder: "正文",
            isActive: newState.field == .text,
            landscape: landscape
        )
        aliasRow.configure(
            text: newState.alias,
            placeholder: "别名（可选，设了只显示别名）",
            isActive: newState.field == .alias,
            landscape: landscape
        )
        saveButton.isEnabled = !newState.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        saveButton.tintColor = saveButton.isEnabled ? KeyboardTheme.pinnedText : KeyboardTheme.secondaryText
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = horizontalInset + 6
        let buttonWidth: CGFloat = 52
        cancelButton.frame = CGRect(x: side, y: 0, width: buttonWidth, height: bounds.height)
        saveButton.frame = CGRect(
            x: bounds.maxX - side - buttonWidth, y: 0, width: buttonWidth, height: bounds.height)
        let rowX = cancelButton.frame.maxX + 6
        let rowWidth = max(0, saveButton.frame.minX - 6 - rowX)
        let half = floor(bounds.height / 2)
        textRow.frame = CGRect(x: rowX, y: 0, width: rowWidth, height: half)
        aliasRow.frame = CGRect(x: rowX, y: half, width: rowWidth, height: bounds.height - half)
    }
}

/// 编辑栏里的一行（正文 / 别名）。点它就切到这一行。
private final class EditorFieldRow: UIControl {
    private let label = UILabel()
    private let field: PhraseEditorBar.Field
    private var isActiveRow = false

    var onSelect: (() -> Void)?

    init(field: PhraseEditorBar.Field) {
        self.field = field
        super.init(frame: .zero)
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        // 打字往末尾长，右对齐把「正在写的那一头」留在可见范围里
        label.textAlignment = .right
        label.lineBreakMode = .byTruncatingHead
        label.numberOfLines = 1
        addSubview(label)
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleTap() { onSelect?() }

    override var isHighlighted: Bool {
        didSet { updateColors() }
    }

    func configure(text: String, placeholder: String, isActive: Bool, landscape: Bool) {
        isActiveRow = isActive
        let empty = text.isEmpty
        label.text = empty ? placeholder : text
        label.font = .systemFont(ofSize: landscape ? 12.5 : 13.5, weight: empty ? .regular : .medium)
        isAccessibilityElement = true
        accessibilityLabel = placeholder
        accessibilityValue = empty ? nil : text
        accessibilityTraits = isActive ? [.button, .selected] : [.button]
        updateColors()
        setNeedsLayout()
    }

    private func updateColors() {
        if isHighlighted {
            backgroundColor = KeyboardTheme.panelCardPressed
        } else {
            backgroundColor = isActiveRow ? KeyboardTheme.panelCardActive : .clear
        }
        if isActiveRow {
            label.textColor = KeyboardTheme.keyText
        } else {
            label.textColor = KeyboardTheme.secondaryText
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 6, dy: 0)
    }
}
