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
    /// 在底部页脚上滑：收起面板
    func phrasePanelDidRequestDismiss(_ panel: PhrasePanelView)
    func phrasePanelDidTouchDown(_ panel: PhrasePanelView)
}

/// 常用语面板：只占按键区（工具栏留在上面），一条条上下滚动浏览。
///
/// 行上**不放常驻按钮**：修改和删除都收进系统左滑操作（`UITableView` 的
/// trailing swipe actions），列表只剩「一句话」，一屏能多放两条，也不会误点。
/// 删除仍然要点两次（第一次进入待确认，卡片变浅红、删除按钮变「确认删除」）。
///
/// **隐私**：设了别名的常用语，这个面板里只显示别名 —— 正文不上屏、不进无障碍标签。
/// 所以列表文案一律走 `Phrase.displayTitle`，任何地方都不要直接读 `phrase.text`。
///
/// 落盘走 `PhraseStore.saveFromKeyboard`：开了「允许完全访问」就写 App Group（App 也能看到），
/// 没开就写键盘自己的容器（App 看不到，但键盘里改完立刻生效）。
final class PhrasePanelView: UIView, UITableViewDataSource, UITableViewDelegate {
    struct State: Equatable {
        var phrases: [Phrase] = []
        var landscape = false
    }

    weak var delegate: PhrasePanelDelegate?

    var horizontalInset: CGFloat = 0 {
        didSet {
            guard horizontalInset != oldValue else { return }
            setNeedsLayout()
        }
    }

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()

    private let footer = UIView()
    private let footerTopLine = UIView()
    /// 页脚中间的小横条（视觉提示：这里可以上滑收起）。本身不吃触摸，上滑由 footer 上的 pan 统一处理。
    private let dismissGrabber = UIView()
    private let countLabel = UILabel()
    private let addButton = UIButton(type: .system)

    private var state = State()

    /// 点了第一次「删除」的常用语：3 秒内再点一次「确认删除」才真删
    private var pendingDeleteID: UUID?
    private var pendingDeleteWork: DispatchWorkItem?

    private static let portraitRowHeight: CGFloat = 46
    private static let landscapeRowHeight: CGFloat = 40
    private static let footerHeight: CGFloat = 30
    /// 列表左右边距：行不贴屏幕边
    private static let sideMargin: CGFloat = 10

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTheme.background

        tableView.dataSource = self
        tableView.delegate = self
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.rowHeight = Self.portraitRowHeight
        tableView.estimatedRowHeight = 0
        tableView.sectionHeaderHeight = 0
        tableView.sectionFooterHeight = 0
        tableView.sectionHeaderTopPadding = 0
        tableView.contentInset = .zero
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.showsVerticalScrollIndicator = true
        tableView.alwaysBounceVertical = true
        tableView.delaysContentTouches = false
        tableView.hideEdgeEffects()
        tableView.register(PhraseCell.self, forCellReuseIdentifier: PhraseCell.reuseIdentifier)
        addSubview(tableView)

        emptyLabel.text = "还没有常用语\n点右下角「新增」加一条"
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.font = .systemFont(ofSize: 13, weight: .regular)
        emptyLabel.textColor = KeyboardTheme.secondaryText
        addSubview(emptyLabel)

        addSubview(footer)
        footerTopLine.backgroundColor = KeyboardTheme.separator
        footer.addSubview(footerTopLine)

        // 页脚上滑收起：整条页脚都能起手，和「新增」按钮的 tap 不冲突（方向不同）
        let dismissPan = UIPanGestureRecognizer(
            target: self, action: #selector(handleFooterPan(_:)))
        dismissPan.delegate = self
        // 不吞掉「新增」按钮的 tap
        dismissPan.cancelsTouchesInView = false
        footer.addGestureRecognizer(dismissPan)

        dismissGrabber.backgroundColor = KeyboardTheme.separator
        dismissGrabber.isUserInteractionEnabled = false
        footer.addSubview(dismissGrabber)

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
            self.clearPendingDelete(refresh: true)
            self.delegate?.phrasePanelDidTouchDown(self)
            self.delegate?.phrasePanelDidTapAdd(self)
        }, for: .touchUpInside)
        footer.addSubview(addButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit { pendingDeleteWork?.cancel() }

    // MARK: - 内容

    func apply(_ newState: State) {
        guard newState != state else { return }
        state = newState
        // 待确认的记录被删掉 / 清空了：确认状态作废
        if let pending = pendingDeleteID,
            !newState.phrases.contains(where: { $0.id == pending })
        {
            clearPendingDelete(refresh: false)
        }
        setNeedsLayout()
        tableView.reloadData()
    }

    private var rowHeight: CGFloat {
        state.landscape ? Self.landscapeRowHeight : Self.portraitRowHeight
    }

    /// 横竖屏切换：只改行高，不重新读文件
    func setLandscape(_ landscape: Bool) {
        guard state.landscape != landscape else { return }
        state.landscape = landscape
        setNeedsLayout()
        tableView.reloadData()
    }

    private var sideInset: CGFloat { Self.sideMargin + horizontalInset }

    override func layoutSubviews() {
        super.layoutSubviews()
        let footerHeight = Self.footerHeight
        let listFrame = CGRect(
            x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - footerHeight))
        if tableView.frame != listFrame { tableView.frame = listFrame }
        let side = sideInset
        for indexPath in tableView.indexPathsForVisibleRows ?? [] {
            (tableView.cellForRow(at: indexPath) as? PhraseCell)?.sideInset = side
        }
        emptyLabel.frame = listFrame.insetBy(dx: max(side, 24), dy: 0)
        emptyLabel.isHidden = !state.phrases.isEmpty

        footer.frame = CGRect(
            x: 0, y: bounds.height - footerHeight, width: bounds.width, height: footerHeight)
        footerTopLine.frame = CGRect(
            x: side, y: 0, width: max(0, bounds.width - side * 2),
            height: 1 / max(1, traitCollection.displayScale))
        countLabel.frame = CGRect(x: side + 2, y: 0, width: 120, height: footerHeight)
        addButton.frame = CGRect(
            x: bounds.width - side - 64, y: 0, width: 64, height: footerHeight)
        countLabel.text = "共 \(state.phrases.count) 条"

        // 小横条放在页脚正中（「共 N 条」和「新增」之间），和上滑热点同一块区域
        let grabberWidth: CGFloat = 44
        let grabberHeight = max(3, 1 / max(1, traitCollection.displayScale) * 3)
        dismissGrabber.frame = CGRect(
            x: (bounds.width - grabberWidth) / 2,
            y: (footerHeight - grabberHeight) / 2,
            width: grabberWidth, height: grabberHeight)
        dismissGrabber.layer.cornerRadius = grabberHeight / 2
    }

    // MARK: - 页脚上滑收起

    /// 上滑超过阈值就收起面板；点「新增」和横滑都不会触发。
    @objc private func handleFooterPan(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .ended || gesture.state == .changed else { return }
        let translation = gesture.translation(in: footer)
        guard translation.y <= -Self.dismissPanThreshold else { return }
        guard !dismissPanFired else { return }
        dismissPanFired = true
        delegate?.phrasePanelDidTouchDown(self)
        delegate?.phrasePanelDidRequestDismiss(self)
    }

    private var dismissPanFired = false
    private static let dismissPanThreshold: CGFloat = 18

    // MARK: - 删除二次确认

    /// 第一次点「删除」只记下待确认（不删），返回 true 表示这是第二次点、该动手了。
    /// 系统会在第一次点击后把这一行收回去，所以卡片上会显示红字「再左滑确认删除」，
    /// 再次左滑时删除按钮也变成「确认删除」；3 秒内没再点就自动作废。
    private func confirmDelete(_ id: UUID) -> Bool {
        if pendingDeleteID == id {
            clearPendingDelete(refresh: true)
            return true
        }
        pendingDeleteID = id
        pendingDeleteWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingDeleteID = nil
            self.pendingDeleteWork = nil
            self.refreshConfirmationUI()
        }
        pendingDeleteWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
        refreshConfirmationUI()
        return false
    }

    private func clearPendingDelete(refresh: Bool) {
        pendingDeleteWork?.cancel()
        pendingDeleteWork = nil
        let hadPending = pendingDeleteID != nil
        pendingDeleteID = nil
        if refresh, hadPending { refreshConfirmationUI() }
    }

    private func refreshConfirmationUI() {
        for indexPath in tableView.indexPathsForVisibleRows ?? [] {
            guard let cell = tableView.cellForRow(at: indexPath) as? PhraseCell,
                state.phrases.indices.contains(indexPath.row) else { continue }
            let phrase = state.phrases[indexPath.row]
            cell.setConfirmingDelete(pendingDeleteID == phrase.id)
        }
    }

    // MARK: - UITableViewDataSource

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        state.phrases.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell =
            tableView.dequeueReusableCell(withIdentifier: PhraseCell.reuseIdentifier, for: indexPath)
            as! PhraseCell
        guard state.phrases.indices.contains(indexPath.row) else { return cell }
        let phrase = state.phrases[indexPath.row]
        cell.configure(
            phrase,
            landscape: state.landscape,
            sideInset: sideInset,
            confirmingDelete: pendingDeleteID == phrase.id,
            onTap: { [weak self] in
                guard let self else { return }
                self.clearPendingDelete(refresh: true)
                self.delegate?.phrasePanelDidTouchDown(self)
                self.delegate?.phrasePanel(self, didSelect: phrase)
            },
            onEdit: { [weak self] in
                guard let self else { return }
                self.clearPendingDelete(refresh: true)
                self.delegate?.phrasePanelDidTouchDown(self)
                self.delegate?.phrasePanel(self, didTapEdit: phrase)
            },
            onDelete: { [weak self] in
                guard let self else { return }
                self.clearPendingDelete(refresh: true)
                self.delegate?.phrasePanelDidTouchDown(self)
                self.delegate?.phrasePanel(self, didDelete: phrase)
            })
        return cell
    }

    // MARK: - UITableViewDelegate

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        rowHeight
    }

    func tableView(
        _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard state.phrases.indices.contains(indexPath.row) else { return nil }
        let phrase = state.phrases[indexPath.row]

        let editAction = UIContextualAction(style: .normal, title: "修改") { [weak self] _, _, completion in
            guard let self else {
                completion(false)
                return
            }
            self.clearPendingDelete(refresh: true)
            self.delegate?.phrasePanelDidTouchDown(self)
            self.delegate?.phrasePanel(self, didTapEdit: phrase)
            completion(true)
        }
        editAction.image = KeyboardSymbolCache.image(
            named: "square.and.pencil", pointSize: 17, weight: .medium)
        editAction.backgroundColor = KeyboardTheme.accent

        let deleteAction = UIContextualAction(
            style: .destructive, title: pendingDeleteID == phrase.id ? "确认删除" : "删除"
        ) { [weak self] _, _, completion in
            guard let self else {
                completion(false)
                return
            }
            self.delegate?.phrasePanelDidTouchDown(self)
            if self.confirmDelete(phrase.id) {
                self.delegate?.phrasePanel(self, didDelete: phrase)
                completion(true)
            } else {
                // 第一次点只进入待确认状态：收回去，3 秒内再左滑点「确认删除」才真删
                completion(false)
            }
        }
        deleteAction.image = KeyboardSymbolCache.image(named: "trash", pointSize: 17, weight: .medium)
        deleteAction.backgroundColor = .systemRed

        // trailing 配置里数组第一个在最靠右；旧的自绘按钮条顺序是「修改在内、删除在最右」
        let configuration = UISwipeActionsConfiguration(actions: [deleteAction, editAction])
        // 全滑直接触发第一个（删除）太容易误删，必须关掉
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }
}

extension PhrasePanelView: UIGestureRecognizerDelegate {
    /// 新手势开始时重置触发标记；方向由位移判断（慢速上滑也要能触发）
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        dismissPanFired = false
        return true
    }
}

/// 一行常用语：有别名就只显示别名（带一把小锁，提示这是别名），没有别名显示正文本身。
///
/// 修改和删除都在系统左滑操作里；删除点两次才真删（键盘里弹不出确认框，误删没法撤销）。
/// 待确认时卡片变浅红、右侧显示红字「再左滑确认删除」。
final class PhraseCell: UITableViewCell {
    static let reuseIdentifier = "PhraseCell"

    private let card = SwipeCardView()
    private let titleLabel = UILabel()
    private let aliasIcon = UIImageView()
    private let confirmLabel = UILabel()

    private var onTap: (() -> Void)?
    private var onEdit: (() -> Void)?
    private var onDelete: (() -> Void)?
    private var isConfirming = false

    /// 列表左右边距（含分屏 / 横屏安全区），由面板在布局时同步
    var sideInset: CGFloat = 0 {
        didSet { if sideInset != oldValue { setNeedsLayout() } }
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        card.onTap = { [weak self] in self?.onTap?() }
        contentView.addSubview(card)

        aliasIcon.image = KeyboardSymbolCache.image(named: "lock.fill", pointSize: 10)
        aliasIcon.tintColor = KeyboardTheme.secondaryText
        aliasIcon.contentMode = .center
        aliasIcon.isHidden = true
        card.addSubview(aliasIcon)

        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textColor = KeyboardTheme.keyText
        card.addSubview(titleLabel)

        confirmLabel.text = "再左滑确认删除"
        confirmLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        confirmLabel.textColor = .systemRed
        confirmLabel.textAlignment = .right
        confirmLabel.isHidden = true
        card.addSubview(confirmLabel)

        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onTap = nil
        onEdit = nil
        onDelete = nil
    }

    func configure(
        _ phrase: Phrase,
        landscape: Bool,
        sideInset: CGFloat,
        confirmingDelete: Bool,
        onTap: @escaping () -> Void,
        onEdit: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.sideInset = sideInset
        self.onTap = onTap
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
        // 按钮在系统的左滑操作里，读屏摸不到 —— 用自定义动作把它们暴露出来。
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
        isConfirming = confirmingDelete
        applyColors()
        setNeedsLayout()
    }

    /// 删除待确认态：卡片换浅红底、右侧换成红字提示
    func setConfirmingDelete(_ confirming: Bool) {
        guard isConfirming != confirming else { return }
        isConfirming = confirming
        applyColors()
        setNeedsLayout()
    }

    private func applyColors() {
        card.normalColor = isConfirming ? KeyboardTheme.destructiveSoft : KeyboardTheme.panelCard
        confirmLabel.isHidden = !isConfirming
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = sideInset
        let box = contentView.bounds
        card.frame = CGRect(
            x: side, y: 0,
            width: max(0, box.width - side * 2), height: max(0, box.height - 6))

        // 这些子视图挂在 `card` 上
        let width = card.bounds.width
        let height = card.bounds.height
        let padX: CGFloat = 12
        let iconWidth: CGFloat = aliasIcon.isHidden ? 0 : 18
        let confirmWidth: CGFloat = isConfirming ? 84 : 0
        aliasIcon.frame = CGRect(x: padX, y: 0, width: iconWidth, height: height)
        confirmLabel.frame = CGRect(
            x: width - padX - confirmWidth, y: 0, width: confirmWidth, height: height)
        let titleX = padX + iconWidth + (aliasIcon.isHidden ? 0 : 4)
        let trailingGap: CGFloat = isConfirming ? 6 : 0
        titleLabel.frame = CGRect(
            x: titleX, y: 0,
            width: max(0, width - padX - trailingGap - confirmWidth - titleX), height: height)
    }
}
