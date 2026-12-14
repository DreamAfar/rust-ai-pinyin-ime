import UIKit

protocol PhrasePanelDelegate: AnyObject {
    /// 点了一条常用语：把正文上屏
    func phrasePanel(_ panel: PhrasePanelView, didSelect phrase: Phrase)
    /// 左滑里的删除（面板已经做过「再点一次」确认）
    func phrasePanel(_ panel: PhrasePanelView, didDelete phrase: Phrase)
    /// 左滑里的修改
    func phrasePanel(_ panel: PhrasePanelView, didTapEdit phrase: Phrase)
    /// 点了页脚的新增
    func phrasePanelDidTapAdd(_ panel: PhrasePanelView)
    func phrasePanelDidTouchDown(_ panel: PhrasePanelView)
}

/// 常用语面板：只占按键区（工具栏留在上面），一条条上下滚动浏览。
///
/// 行上**不放常驻按钮**：修改和删除都收进左滑（`SwipeRevealRow`），
/// 列表只剩「一句话」，一屏能多放两条，也不会误点。删除仍然要点两次。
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

    /// 必须是 `TouchCancellingScrollView`：行上有拖动识别器，普通 UIScrollView
    /// 在行上起手时会把触摸扣住，竖向滚动会慢半拍（候选栏也是同一个原因）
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
            // 同时只允许一行露出按钮
            row.onWillOpen = { [weak self] opened in
                guard let self else { return }
                for other in self.rows where other !== opened { other.closeIfNeeded() }
            }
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
            row.onTap = { [weak self] in
                guard let self else { return }
                self.delegate?.phrasePanelDidTouchDown(self)
                self.delegate?.phrasePanel(self, didSelect: phrase)
            }
            row.configure(phrase, landscape: state.landscape) { [weak self] in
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

    /// 一开始滚就把露出的按钮收回去
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        for row in rows { row.closeIfNeeded() }
    }
}

/// 一行常用语：有别名就只显示别名（带一把小锁，提示这是别名），没有别名显示正文本身。
///
/// 修改和删除都在左滑里；删除点两次才真删（键盘里弹不出确认框，误删没法撤销）。
final class PhraseRowView: SwipeRevealRow {
    private let titleLabel = UILabel()
    private let aliasIcon = UIImageView()

    private var onEdit: (() -> Void)?
    private var onDelete: (() -> Void)?
    /// 上一次配的是哪一条。行是按下标复用的，换了记录就得把交互状态清掉
    private var lastID: UUID?

    /// 删除按钮的下标，二次确认要用
    private static let deleteActionIndex = 1

    override init(frame: CGRect) {
        super.init(frame: frame)

        aliasIcon.image = KeyboardSymbolCache.image(named: "lock.fill", pointSize: 10)
        aliasIcon.tintColor = KeyboardTheme.secondaryText
        aliasIcon.contentMode = .center
        aliasIcon.isHidden = true
        card.addSubview(aliasIcon)

        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textColor = KeyboardTheme.keyText
        card.addSubview(titleLabel)

        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        _ phrase: Phrase,
        landscape: Bool,
        onEdit: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        // 行被复用成另一条常用语了：确认态、展开态都要清干净
        if lastID != phrase.id {
            lastID = phrase.id
            resetInteraction()
        }
        self.onEdit = onEdit
        self.onDelete = onDelete
        // 只读 displayTitle：设了别名时正文一个字节都不能出现在这里
        titleLabel.text = phrase.displayTitle
        titleLabel.font = .systemFont(ofSize: landscape ? 13 : 14)
        aliasIcon.isHidden = !phrase.hasAlias
        accessibilityLabel = phrase.displayTitle
        accessibilityHint = phrase.hasAlias
            ? "别名，点按插入对应文字。左滑可以修改或删除"
            : "左滑可以修改或删除"
        // 按钮藏在卡片后面，读屏摸不到 —— 用自定义动作把它们暴露出来。
        // 这里直接删，不再走「点两次」：VoiceOver 的自定义动作本身就要先上下选、
        // 再双击执行，已经是两步了，再加一层只会让人删不掉
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "修改") { [weak self] _ in
                self?.onEdit?()
                return true
            },
            UIAccessibilityCustomAction(name: "删除") { [weak self] _ in
                self?.onDelete?()
                return true
            },
        ]
        setActions([
            SwipeRevealRow.Action(
                title: "修改",
                symbolName: "square.and.pencil",
                tint: KeyboardTheme.pinnedText,
                background: KeyboardTheme.panelAccentFill,
                handler: { [weak self] in self?.onEdit?() }),
            SwipeRevealRow.Action(
                title: "删除",
                symbolName: "trash",
                tint: KeyboardTheme.secondaryText,
                background: KeyboardTheme.panelCardPressed,
                // 要二次确认：第一次点只把按钮变红，不收回去
                closesOnTap: false,
                handler: { [weak self] in self?.handleDeleteTap() }),
        ])
        setNeedsLayout()
    }

    /// 删除要点两次：键盘里弹不出确认框，误删一条常用语没法撤销
    private func handleDeleteTap() {
        let armed = armConfirm(
            at: Self.deleteActionIndex, confirmTitle: "确认删除", tint: .systemRed)
        guard armed else { return }
        onDelete?()
        // 删完这一行马上会被下一条复用：确认态和展开态一起收掉
        resetInteraction()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 这些子视图挂在 `card` 上
        let width = card.bounds.width
        let height = card.bounds.height
        let padX: CGFloat = 12
        let iconWidth: CGFloat = aliasIcon.isHidden ? 0 : 18
        aliasIcon.frame = CGRect(x: padX, y: 0, width: iconWidth, height: height)
        let titleX = padX + iconWidth + (aliasIcon.isHidden ? 0 : 4)
        titleLabel.frame = CGRect(
            x: titleX, y: 0, width: max(0, width - padX - titleX), height: height)
    }
}
