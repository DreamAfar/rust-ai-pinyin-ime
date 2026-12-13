import UIKit

protocol ClipboardPanelDelegate: AnyObject {
    /// 点了一条记录：把内容上屏
    func clipboardPanel(_ panel: ClipboardPanelView, didSelect text: String)
    func clipboardPanel(_ panel: ClipboardPanelView, didDelete id: UUID)
    func clipboardPanelDidTapClear(_ panel: ClipboardPanelView)
    func clipboardPanelDidTapBack(_ panel: ClipboardPanelView)
    /// 任何点按都给一次触感（面板不知道按键音开没开，交给控制器）
    func clipboardPanelDidTouchDown(_ panel: ClipboardPanelView)
}

/// 剪贴板面板：占满整个键盘（和符号面板一样），自带底部「返回 / 清空」条。
///
/// 历史存在键盘自己的容器里（`ClipboardStore`）。系统剪贴板只在面板打开时读一次 ——
/// iOS 不允许键盘后台监听剪贴板，读一次就会弹一次「允许粘贴」，这是系统行为。
final class ClipboardPanelView: UIView, UIScrollViewDelegate {
    struct State: Equatable {
        var entries: [ClipboardEntry] = []
        var landscape = false
        /// 读取系统剪贴板失败时的提示（用户点了「不允许」，或者剪贴板本来就是空的）
        var hint: String?
    }

    weak var delegate: ClipboardPanelDelegate?

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    private let scrollView = UIScrollView()
    private let emptyLabel = UILabel()
    private var rows: [ClipboardRowView] = []

    private let bottomBar = UIView()
    private let bottomTopLine = UIView()
    private let backButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let clearButton = UIButton(type: .system)

    private var state = State()

    private static let portraitRowHeight: CGFloat = 56
    private static let landscapeRowHeight: CGFloat = 46
    private static let bottomBarHeight: CGFloat = 40

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTheme.background

        scrollView.showsVerticalScrollIndicator = true
        scrollView.alwaysBounceVertical = true
        scrollView.delaysContentTouches = false
        scrollView.hideEdgeEffects()
        scrollView.delegate = self
        addSubview(scrollView)

        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.font = .systemFont(ofSize: 13, weight: .regular)
        emptyLabel.textColor = KeyboardTheme.secondaryText
        addSubview(emptyLabel)

        bottomBar.backgroundColor = KeyboardTheme.background
        addSubview(bottomBar)

        bottomTopLine.backgroundColor = KeyboardTheme.separator
        bottomBar.addSubview(bottomTopLine)

        backButton.setTitle("返回", for: .normal)
        backButton.titleLabel?.font = .systemFont(ofSize: 14)
        backButton.tintColor = KeyboardTheme.keyText
        backButton.accessibilityLabel = "返回"
        backButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.delegate?.clipboardPanelDidTouchDown(self)
            self.delegate?.clipboardPanelDidTapBack(self)
        }, for: .touchUpInside)
        bottomBar.addSubview(backButton)

        titleLabel.text = "剪贴板"
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = KeyboardTheme.secondaryText
        titleLabel.textAlignment = .center
        bottomBar.addSubview(titleLabel)

        // 清空是破坏性操作：点两次才执行（键盘扩展里弹不出确认框），和「清空记忆」同一个套路
        clearButton.setTitle("清空", for: .normal)
        clearButton.titleLabel?.font = .systemFont(ofSize: 14)
        clearButton.tintColor = KeyboardTheme.keyText
        clearButton.accessibilityLabel = "清空剪贴板历史"
        clearButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.delegate?.clipboardPanelDidTouchDown(self)
            if self.clearArmed {
                self.disarmClear()
                self.delegate?.clipboardPanelDidTapClear(self)
            } else {
                self.armClear()
            }
        }, for: .touchUpInside)
        bottomBar.addSubview(clearButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 清空的二次确认

    private var clearArmed = false
    private var clearDisarmWork: DispatchWorkItem?

    private func armClear() {
        clearArmed = true
        clearButton.setTitle("确认清空", for: .normal)
        clearButton.tintColor = .systemRed
        clearDisarmWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.clearArmed = false
            self.clearButton.setTitle("清空", for: .normal)
            self.clearButton.tintColor = KeyboardTheme.keyText
        }
        clearDisarmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func disarmClear() {
        clearDisarmWork?.cancel()
        clearDisarmWork = nil
        clearArmed = false
        clearButton.setTitle("清空", for: .normal)
        clearButton.tintColor = KeyboardTheme.keyText
    }

    // MARK: - 内容

    func apply(_ newState: State) {
        guard newState != state else { return }
        state = newState
        if newState.entries.isEmpty { disarmClear() }
        setNeedsLayout()
        layoutRows()
    }

    var rowHeight: CGFloat {
        state.landscape ? Self.landscapeRowHeight : Self.portraitRowHeight
    }

    /// 横竖屏切换：只改行高，不重新读剪贴板（读一次就会弹一次系统确认）
    func setLandscape(_ landscape: Bool) {
        guard state.landscape != landscape else { return }
        state.landscape = landscape
        setNeedsLayout()
        layoutRows()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let barHeight = Self.bottomBarHeight
        let listFrame = CGRect(
            x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - barHeight))
        if scrollView.frame != listFrame { scrollView.frame = listFrame }
        emptyLabel.frame = listFrame.insetBy(dx: 24, dy: 0)

        bottomBar.frame = CGRect(x: 0, y: bounds.height - barHeight, width: bounds.width, height: barHeight)
        bottomTopLine.frame = CGRect(
            x: 0, y: 0, width: bounds.width, height: 1 / max(1, traitCollection.displayScale))
        backButton.frame = CGRect(x: horizontalInset + 8, y: 0, width: 64, height: barHeight)
        clearButton.frame = CGRect(
            x: bounds.width - horizontalInset - 8 - 82, y: 0, width: 82, height: barHeight)
        let titleX = backButton.frame.maxX + 4
        titleLabel.frame = CGRect(
            x: titleX, y: 0, width: max(0, clearButton.frame.minX - 4 - titleX), height: barHeight)
        clearButton.isHidden = state.entries.isEmpty

        layoutRows()
    }

    private func layoutRows() {
        updateEmptyState()
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        let height = rowHeight
        let inset = horizontalInset

        while rows.count < state.entries.count {
            let row = ClipboardRowView()
            scrollView.addSubview(row)
            rows.append(row)
        }
        var y: CGFloat = 0
        for (index, row) in rows.enumerated() {
            guard index < state.entries.count else {
                row.isHidden = true
                continue
            }
            row.isHidden = false
            row.frame = CGRect(x: inset, y: y, width: max(0, width - inset * 2), height: height - 6)
            y += height
        }
        scrollView.contentSize = CGSize(width: width, height: y)
        updateVisibleRows()
    }

    private func updateEmptyState() {
        if !state.entries.isEmpty {
            emptyLabel.isHidden = true
            return
        }
        emptyLabel.isHidden = false
        emptyLabel.text = state.hint ?? "剪贴板是空的\n复制点文字再来看看"
    }

    /// 只给真正看得见的行配内容（和候选栏同一个思路：一屏放不下全部时，别把几十行都配一遍）
    private func updateVisibleRows() {
        guard !rows.isEmpty else { return }
        let visible = scrollView.bounds.insetBy(dx: 0, dy: -rowHeight)
        for (index, row) in rows.enumerated() where index < state.entries.count {
            guard !row.isHidden, row.frame.intersects(visible) else { continue }
            let entry = state.entries[index]
            row.configure(entry, landscape: state.landscape) { [weak self] in
                guard let self else { return }
                self.delegate?.clipboardPanelDidTouchDown(self)
                self.delegate?.clipboardPanel(self, didSelect: entry.text)
            } onDelete: { [weak self] in
                guard let self else { return }
                self.delegate?.clipboardPanelDidTouchDown(self)
                self.delegate?.clipboardPanel(self, didDelete: entry.id)
            }
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateVisibleRows()
    }
}

/// 一行剪贴板记录：正文（最多两行）+ 时间 + 删除。
///
/// 行本身是 `UIControl`（和候选格一样），点它上屏；删除键是它的子视图，
/// 落在删除键上的触摸由删除键自己接住，不会再冒到行上 —— 用 `UITapGestureRecognizer`
/// 就会有这个问题：手势识别器连子视图上的触摸一起收，点删除会既删掉又上屏。
final class ClipboardRowView: UIControl {
    private let textLabel = UILabel()
    private let timeLabel = UILabel()
    private let deleteButton = UIButton(type: .system)

    private var onSelect: (() -> Void)?
    private var onDelete: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTheme.panelCard
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous

        textLabel.numberOfLines = 2
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.textColor = KeyboardTheme.keyText
        addSubview(textLabel)

        timeLabel.font = .systemFont(ofSize: 10.5)
        timeLabel.textColor = KeyboardTheme.secondaryText
        timeLabel.textAlignment = .right
        addSubview(timeLabel)

        deleteButton.setImage(
            KeyboardSymbolCache.image(named: "xmark.circle.fill", pointSize: 15), for: .normal)
        deleteButton.tintColor = KeyboardTheme.secondaryText
        deleteButton.accessibilityLabel = "删除这条记录"
        deleteButton.addAction(UIAction { [weak self] _ in self?.onDelete?() }, for: .touchUpInside)
        addSubview(deleteButton)

        addTarget(self, action: #selector(handleTouchUpInside), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleTouchUpInside() { onSelect?() }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            backgroundColor = isHighlighted ? KeyboardTheme.panelCardPressed : KeyboardTheme.panelCard
        }
    }

    func configure(
        _ entry: ClipboardEntry,
        landscape: Bool,
        onSelect: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.onSelect = onSelect
        self.onDelete = onDelete
        textLabel.text = entry.text
        textLabel.font = .systemFont(ofSize: landscape ? 12.5 : 13.5)
        timeLabel.text = Self.timeText(entry.date)
        accessibilityLabel = entry.text
        setNeedsLayout()
    }

    /// 时间只精确到分钟，跨天换成日期：够区分「刚才复制的」和「昨天的」
    private static func timeText(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: date)
        }
        if calendar.isDateInYesterday(date) { return "昨天" }
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter.string(from: date)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let padX: CGFloat = 10
        let deleteWidth: CGFloat = 32
        let timeWidth: CGFloat = 36
        deleteButton.frame = CGRect(
            x: bounds.width - padX - deleteWidth, y: 0, width: deleteWidth, height: bounds.height)
        timeLabel.frame = CGRect(
            x: deleteButton.frame.minX - timeWidth - 4, y: 0, width: timeWidth, height: bounds.height)
        let textWidth = max(0, timeLabel.frame.minX - padX - 6)
        textLabel.frame = CGRect(x: padX, y: 4, width: textWidth, height: max(0, bounds.height - 8))
    }
}
