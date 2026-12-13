import UIKit

protocol PhrasePanelDelegate: AnyObject {
    /// 点了一条常用语：把正文上屏
    func phrasePanel(_ panel: PhrasePanelView, didSelect phrase: Phrase)
    /// 点了行尾的删除（面板已经做过「再点一次」确认）
    func phrasePanel(_ panel: PhrasePanelView, didDelete phrase: Phrase)
    /// 点了行尾的编辑
    func phrasePanel(_ panel: PhrasePanelView, didTapEdit phrase: Phrase)
    /// 点了页脚的新增
    func phrasePanelDidTapAdd(_ panel: PhrasePanelView)
    func phrasePanelDidTouchDown(_ panel: PhrasePanelView)
}

/// 常用语面板：只占按键区（工具栏留在上面），一条条上下滚动浏览，行尾能编辑 / 删除，
/// 页脚能新增 —— 增删改都在键盘里就能做完，不用回 App。
///
/// **隐私**：设了别名的常用语，这个面板里只显示别名 —— 正文不上屏、不进无障碍标签。
/// 所以列表文案一律走 `Phrase.displayTitle`，任何地方都不要直接读 `phrase.text`。
///
/// 落盘走 `PhraseStore.saveFromKeyboard`：开了「允许完全访问」就写 App Group（App 也能看到），
/// 没开就写键盘自己的容器（App 看不到，但键盘里改完立刻生效）。
final class PhrasePanelView: UIView, UIScrollViewDelegate {
    struct State: Equatable {
        var phrases: [Phrase] = []
        var landscape = false
    }

    weak var delegate: PhrasePanelDelegate?

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    /// 必须是 `TouchCancellingScrollView`：行是 `UIControl`，普通 UIScrollView 不会取消
    /// 落在 `UIControl` 上的触摸，手指压在行上一拖，拖动就被行吃掉、列表一动不动
    /// （候选栏也是同一个原因换成这个类的）
    private let scrollView = TouchCancellingScrollView()
    private let emptyLabel = UILabel()
    private var rows: [PhraseRowView] = []

    private let footer = UIView()
    private let footerTopLine = UIView()
    private let countLabel = UILabel()
    private let addButton = UIButton(type: .system)

    private var state = State()

    private static let portraitRowHeight: CGFloat = 46
    private static let landscapeRowHeight: CGFloat = 40
    private static let footerHeight: CGFloat = 30
    /// 列表左右边距：行不贴屏幕边
    private static let sideMargin: CGFloat = 10

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTheme.background

        scrollView.showsVerticalScrollIndicator = true
        scrollView.alwaysBounceVertical = true
        scrollView.delaysContentTouches = false
        scrollView.hideEdgeEffects()
        scrollView.delegate = self
        addSubview(scrollView)

        emptyLabel.text = "还没有常用语\n点右下角「新增」加一条"
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.font = .systemFont(ofSize: 13, weight: .regular)
        emptyLabel.textColor = KeyboardTheme.secondaryText
        addSubview(emptyLabel)

        addSubview(footer)
        footerTopLine.backgroundColor = KeyboardTheme.separator
        footer.addSubview(footerTopLine)

        countLabel.font = .systemFont(ofSize: 12)
        countLabel.textColor = KeyboardTheme.secondaryText
        footer.addSubview(countLabel)

        addButton.setTitle("新增", for: .normal)
        addButton.setImage(
            KeyboardSymbolCache.image(named: "plus", pointSize: 11, weight: .semibold), for: .normal)
        addButton.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .medium)
        addButton.tintColor = KeyboardTheme.pinnedText
        addButton.accessibilityLabel = "新增常用语"
        addButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.delegate?.phrasePanelDidTouchDown(self)
            self.delegate?.phrasePanelDidTapAdd(self)
        }, for: .touchUpInside)
        footer.addSubview(addButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 内容

    func apply(_ newState: State) {
        guard newState != state else { return }
        state = newState
        setNeedsLayout()
        layoutRows()
    }

    private var rowHeight: CGFloat {
        state.landscape ? Self.landscapeRowHeight : Self.portraitRowHeight
    }

    /// 横竖屏切换：只改行高，不重新读文件
    func setLandscape(_ landscape: Bool) {
        guard state.landscape != landscape else { return }
        state.landscape = landscape
        setNeedsLayout()
        layoutRows()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let footerHeight = Self.footerHeight
        let listFrame = CGRect(
            x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - footerHeight))
        if scrollView.frame != listFrame { scrollView.frame = listFrame }
        let side = Self.sideMargin + horizontalInset
        emptyLabel.frame = listFrame.insetBy(dx: max(side, 24), dy: 0)

        footer.frame = CGRect(
            x: 0, y: bounds.height - footerHeight, width: bounds.width, height: footerHeight)
        footerTopLine.frame = CGRect(
            x: side, y: 0, width: max(0, bounds.width - side * 2),
            height: 1 / max(1, traitCollection.displayScale))
        countLabel.frame = CGRect(x: side + 2, y: 0, width: 120, height: footerHeight)
        addButton.frame = CGRect(
            x: bounds.width - side - 64, y: 0, width: 64, height: footerHeight)
        countLabel.text = "共 \(state.phrases.count) 条"

        layoutRows()
    }

    private func layoutRows() {
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        let height = rowHeight
        let side = Self.sideMargin + horizontalInset
        let rowWidth = max(0, width - side * 2)

        while rows.count < state.phrases.count {
            let row = PhraseRowView()
            scrollView.addSubview(row)
            rows.append(row)
        }
        var y: CGFloat = 0
        for (index, row) in rows.enumerated() {
            guard index < state.phrases.count else {
                row.isHidden = true
                continue
            }
            row.isHidden = false
            row.frame = CGRect(x: side, y: y, width: rowWidth, height: height - 6)
            y += height
        }
        scrollView.contentSize = CGSize(width: width, height: y)
        emptyLabel.isHidden = !state.phrases.isEmpty
        updateVisibleRows()
    }

    private func updateVisibleRows() {
        guard !rows.isEmpty else { return }
        let visible = scrollView.bounds.insetBy(dx: 0, dy: -rowHeight)
        for (index, row) in rows.enumerated() where index < state.phrases.count {
            guard !row.isHidden, row.frame.intersects(visible) else { continue }
            let phrase = state.phrases[index]
            row.configure(phrase, landscape: state.landscape) { [weak self] in
                guard let self else { return }
                self.delegate?.phrasePanelDidTouchDown(self)
                self.delegate?.phrasePanel(self, didSelect: phrase)
            } onEdit: { [weak self] in
                guard let self else { return }
                self.delegate?.phrasePanelDidTouchDown(self)
                self.delegate?.phrasePanel(self, didTapEdit: phrase)
            } onDelete: { [weak self] in
                guard let self else { return }
                self.delegate?.phrasePanelDidTouchDown(self)
                self.delegate?.phrasePanel(self, didDelete: phrase)
            }
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateVisibleRows()
    }
}

/// 一行常用语：有别名就只显示别名（带一把小锁，提示这是别名），没有别名显示正文本身。
/// 行尾两颗键：编辑（铅笔）、删除（垃圾桶，点两次才真删）。
final class PhraseRowView: UIControl {
    private let titleLabel = UILabel()
    private let lockIcon = UIImageView()
    private let editButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)

    private var onSelect: (() -> Void)?
    private var onEdit: (() -> Void)?
    private var onDelete: (() -> Void)?

    /// 删除要点两次：键盘里弹不出确认框，误删一条常用语没法撤销
    private var deleteArmed = false
    private var disarmWork: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTheme.panelCard
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous

        lockIcon.image = KeyboardSymbolCache.image(named: "lock.fill", pointSize: 10)
        lockIcon.tintColor = KeyboardTheme.secondaryText
        lockIcon.contentMode = .center
        addSubview(lockIcon)

        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textColor = KeyboardTheme.keyText
        addSubview(titleLabel)

        editButton.setImage(
            KeyboardSymbolCache.image(named: "square.and.pencil", pointSize: 14), for: .normal)
        editButton.tintColor = KeyboardTheme.secondaryText
        editButton.accessibilityLabel = "编辑"
        editButton.addAction(UIAction { [weak self] _ in self?.onEdit?() }, for: .touchUpInside)
        addSubview(editButton)

        deleteButton.setImage(
            KeyboardSymbolCache.image(named: "trash", pointSize: 14), for: .normal)
        deleteButton.tintColor = KeyboardTheme.secondaryText
        deleteButton.accessibilityLabel = "删除"
        deleteButton.addAction(UIAction { [weak self] _ in self?.handleDeleteTap() }, for: .touchUpInside)
        addSubview(deleteButton)

        addTarget(self, action: #selector(handleTouchUpInside), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit { disarmWork?.cancel() }

    @objc private func handleTouchUpInside() { onSelect?() }

    private func handleDeleteTap() {
        guard !deleteArmed else {
            disarmWork?.cancel()
            disarmWork = nil
            deleteArmed = false
            onDelete?()
            return
        }
        deleteArmed = true
        deleteButton.setImage(
            KeyboardSymbolCache.image(named: "trash.fill", pointSize: 14), for: .normal)
        deleteButton.tintColor = .systemRed
        deleteButton.accessibilityLabel = "确认删除"
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.deleteArmed = false
            self.deleteButton.setImage(
                KeyboardSymbolCache.image(named: "trash", pointSize: 14), for: .normal)
            self.deleteButton.tintColor = KeyboardTheme.secondaryText
            self.deleteButton.accessibilityLabel = "删除"
        }
        disarmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            backgroundColor = isHighlighted ? KeyboardTheme.panelCardPressed : KeyboardTheme.panelCard
        }
    }

    func configure(
        _ phrase: Phrase,
        landscape: Bool,
        onSelect: @escaping () -> Void,
        onEdit: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.onSelect = onSelect
        self.onEdit = onEdit
        self.onDelete = onDelete
        // 换了内容就把「待确认删除」清掉：这一行已经不是刚才那条了
        if deleteArmed {
            disarmWork?.cancel()
            disarmWork = nil
            deleteArmed = false
            deleteButton.setImage(
                KeyboardSymbolCache.image(named: "trash", pointSize: 14), for: .normal)
            deleteButton.tintColor = KeyboardTheme.secondaryText
            deleteButton.accessibilityLabel = "删除"
        }
        // 只读 displayTitle：设了别名时正文一个字节都不能出现在这里
        titleLabel.text = phrase.displayTitle
        titleLabel.font = .systemFont(ofSize: landscape ? 13 : 14)
        lockIcon.isHidden = !phrase.hasAlias
        accessibilityLabel = phrase.displayTitle
        accessibilityHint = phrase.hasAlias ? "别名，点按插入对应文字" : nil
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let padX: CGFloat = 12
        let buttonWidth: CGFloat = 32
        let lockWidth: CGFloat = lockIcon.isHidden ? 0 : 18
        lockIcon.frame = CGRect(x: padX, y: 0, width: lockWidth, height: bounds.height)
        deleteButton.frame = CGRect(
            x: bounds.width - padX - buttonWidth + 6, y: 0, width: buttonWidth, height: bounds.height)
        editButton.frame = CGRect(
            x: deleteButton.frame.minX - buttonWidth, y: 0, width: buttonWidth, height: bounds.height)
        let titleX = padX + lockWidth + (lockIcon.isHidden ? 0 : 4)
        titleLabel.frame = CGRect(
            x: titleX, y: 0,
            width: max(0, editButton.frame.minX - 4 - titleX), height: bounds.height)
    }
}
