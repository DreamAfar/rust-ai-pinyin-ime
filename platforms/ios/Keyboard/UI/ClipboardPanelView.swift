import UIKit

protocol ClipboardPanelDelegate: AnyObject {
    /// 点了一条记录：把内容上屏
    func clipboardPanel(_ panel: ClipboardPanelView, didSelect text: String)
    func clipboardPanel(_ panel: ClipboardPanelView, didDelete id: UUID)
    /// 左滑里的「锁定 / 解锁」
    func clipboardPanel(_ panel: ClipboardPanelView, didTogglePin id: UUID)
    func clipboardPanelDidTapClear(_ panel: ClipboardPanelView)
    /// 任何点按都给一次触感（面板不知道按键音开没开，交给控制器）
    func clipboardPanelDidTouchDown(_ panel: ClipboardPanelView)
}

/// 剪贴板面板：只占按键区（工具栏留在上面），一条条记录上下滚动浏览。
///
/// 历史存在键盘自己的容器里（`ClipboardStore`）。系统剪贴板只在面板打开时读一次 ——
/// iOS 不允许键盘后台监听剪贴板，读一次就会弹一次「允许粘贴」，这是系统行为。
///
/// 布局要点：
/// - **列表左右留边距**，行是浮在背景上的圆角卡片，不贴着屏幕边（贴边时手指一滑就出屏）；
/// - 底部一条 30pt 的页脚放「共 N 条」和「清空」，不再像以前那样占一条整高的返回条 ——
///   收起面板靠工具栏上那颗剪贴板键再点一次，和语音面板一样；
/// - 行尾**不放常驻按钮**，锁定和删除都收进左滑里（`SwipeRevealRow`），列表更干净。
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

    /// 必须是 `TouchCancellingScrollView`：行上有拖动识别器，普通 UIScrollView
    /// 在行上起手时会把触摸扣住，竖向滚动会慢半拍（候选栏也是同一个原因）
    private let scrollView = TouchCancellingScrollView()
    private let emptyLabel = UILabel()
    private var rows: [ClipboardRowView] = []

    private let footer = UIView()
    private let footerTopLine = UIView()
    private let countLabel = UILabel()
    private let clearButton = UIButton(type: .system)

    private var state = State()

    private static let portraitRowHeight: CGFloat = 58
    private static let landscapeRowHeight: CGFloat = 46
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

        // 清空是破坏性操作：点两次才执行（键盘扩展里弹不出确认框），和「清空记忆」同一个套路
        clearButton.setTitle("清空", for: .normal)
        clearButton.titleLabel?.font = .systemFont(ofSize: 12.5)
        clearButton.tintColor = KeyboardTheme.secondaryText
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
        footer.addSubview(clearButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 清空的二次确认

    private var clearArmed = false
    private var clearDisarmWork: DispatchWorkItem?

    /// 有锁定项时按钮要说明「锁定项会留下」，否则用户以为清干净了
    private var hasPinned: Bool { state.entries.contains(where: \.pinned) }

    private func armClear() {
        clearArmed = true
        clearButton.setTitle(hasPinned ? "确认清空（保留锁定）" : "确认清空", for: .normal)
        clearButton.tintColor = .systemRed
        clearButton.accessibilityLabel = hasPinned ? "确认清空，锁定的记录会保留" : "确认清空剪贴板历史"
        // 标题变长了，得让底栏按新文字重新算按钮宽度（不重排的话按钮还停在「清空」的 48pt 上，
        // 文字会被系统按中间截断显示成「确认…保留锁定」）
        setNeedsLayout()
        clearDisarmWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.disarmClear()
        }
        clearDisarmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func disarmClear() {
        clearDisarmWork?.cancel()
        clearDisarmWork = nil
        clearArmed = false
        clearButton.setTitle("清空", for: .normal)
        clearButton.tintColor = KeyboardTheme.secondaryText
        clearButton.accessibilityLabel = hasPinned ? "清空剪贴板历史，锁定的记录会保留" : "清空剪贴板历史"
        setNeedsLayout()
    }

    // MARK: - 内容

    func apply(_ newState: State) {
        guard newState != state else { return }
        state = newState
        if newState.entries.isEmpty { disarmClear() }
        clearButton.accessibilityLabel =
            hasPinned ? "清空剪贴板历史，锁定的记录会保留" : "清空剪贴板历史"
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
        // 按当前标题实际宽度给按钮留位：「确认清空（保留锁定）」比「清空」宽得多，
        // 写死宽度容易把字挤掉（系统默认按中间截断）
        let clearTitle = clearButton.title(for: .normal) ?? ""
        let clearFont = clearButton.titleLabel?.font ?? .systemFont(ofSize: 12.5)
        let clearTextWidth = (clearTitle as NSString)
            .size(withAttributes: [.font: clearFont]).width
        let clearWidth = max(48, ceil(clearTextWidth) + 14)
        clearButton.frame = CGRect(
            x: bounds.width - side - clearWidth, y: 0, width: clearWidth, height: footerHeight)
        // 条数文字不能压到清空按钮上：按钮变宽时同步收窄左边这块
        countLabel.frame = CGRect(
            x: side + 2, y: 0, width: max(0, clearButton.frame.minX - 8 - (side + 2)),
            height: footerHeight)
        let pinnedCount = state.entries.filter(\.pinned).count
        countLabel.text = pinnedCount > 0
            ? "共 \(state.entries.count) 条 · \(pinnedCount) 条锁定"
            : "共 \(state.entries.count) 条"
        clearButton.isHidden = state.entries.isEmpty

        layoutRows()
    }

    private func layoutRows() {
        updateEmptyState()
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        let height = rowHeight
        let side = Self.sideMargin + horizontalInset
        let rowWidth = max(0, width - side * 2)

        while rows.count < state.entries.count {
            let row = ClipboardRowView()
            // 同时只允许一行露出按钮：开新行前把别的行收起来
            row.onWillOpen = { [weak self] opened in
                guard let self else { return }
                for other in self.rows where other !== opened { other.closeIfNeeded() }
            }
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
            row.frame = CGRect(x: side, y: y, width: rowWidth, height: height - 6)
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
            row.onTap = { [weak self] in
                guard let self else { return }
                self.delegate?.clipboardPanelDidTouchDown(self)
                self.delegate?.clipboardPanel(self, didSelect: entry.text)
            }
            row.configure(entry, landscape: state.landscape) { [weak self] in
                guard let self else { return }
                self.delegate?.clipboardPanelDidTouchDown(self)
                self.delegate?.clipboardPanel(self, didTogglePin: entry.id)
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

    /// 一开始滚就把露出的按钮收回去，免得滚动中半开的行挂在屏幕上
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        for row in rows { row.closeIfNeeded() }
    }
}

/// 一行剪贴板记录：正文（最多两行）+ 时间。锁定项在左侧带一把小锁。
///
/// 锁定与删除都收在左滑里（`SwipeRevealRow`），卡片上不再放常驻按钮 ——
/// 一屏能多放小半行字，也不会让人误点。
final class ClipboardRowView: SwipeRevealRow {
    private let textLabel = UILabel()
    private let timeLabel = UILabel()
    private let lockIcon = UIImageView()

    private var onTogglePin: (() -> Void)?
    private var onDelete: (() -> Void)?
    /// 上一次配的是哪一条。行是按下标复用的，换了记录就得把交互状态清掉
    private var lastID: UUID?

    /// 删除按钮的下标，二次确认要用
    private static let deleteActionIndex = 1

    override init(frame: CGRect) {
        super.init(frame: frame)

        lockIcon.image = KeyboardSymbolCache.image(named: "lock.fill", pointSize: 10)
        lockIcon.tintColor = KeyboardTheme.pinnedText
        lockIcon.contentMode = .center
        lockIcon.isHidden = true
        card.addSubview(lockIcon)

        textLabel.numberOfLines = 2
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.textColor = KeyboardTheme.keyText
        card.addSubview(textLabel)

        timeLabel.font = .systemFont(ofSize: 10.5)
        timeLabel.textColor = KeyboardTheme.secondaryText
        timeLabel.textAlignment = .right
        card.addSubview(timeLabel)

        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        _ entry: ClipboardEntry,
        landscape: Bool,
        onTogglePin: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        // 行被复用成另一条记录了：确认态、展开态都要清干净
        if lastID != entry.id {
            lastID = entry.id
            resetInteraction()
        }
        self.onTogglePin = onTogglePin
        self.onDelete = onDelete
        textLabel.text = entry.text
        textLabel.font = .systemFont(ofSize: landscape ? 12.5 : 13.5)
        timeLabel.text = Self.timeText(entry.date)
        lockIcon.isHidden = !entry.pinned
        accessibilityLabel = entry.text
        accessibilityHint = entry.pinned
            ? "已锁定，「清空」不会删掉它。左滑可以解锁或删除"
            : "左滑可以锁定或删除"
        // 锁定的行底色稍微提亮一点，一眼能看出它不会被清掉
        card.normalColor = entry.pinned ? KeyboardTheme.panelCardActive : KeyboardTheme.panelCard
        // 按钮藏在卡片后面，读屏摸不到 —— 用自定义动作把它们暴露出来。
        // 这里直接删，不再走「点两次」：VoiceOver 的自定义动作本身就要先上下选、
        // 再双击执行，已经是两步了，再加一层只会让人删不掉
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: entry.pinned ? "解锁" : "锁定") { [weak self] _ in
                self?.onTogglePin?()
                return true
            },
            UIAccessibilityCustomAction(name: "删除") { [weak self] _ in
                self?.onDelete?()
                return true
            },
        ]
        setActions([
            SwipeRevealRow.Action(
                title: entry.pinned ? "解锁" : "锁定",
                symbolName: entry.pinned ? "lock.open.fill" : "lock.fill",
                tint: KeyboardTheme.pinnedText,
                background: KeyboardTheme.panelAccentFill,
                handler: { [weak self] in self?.onTogglePin?() }),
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

    /// 删除要点两次：键盘里弹不出确认框，误删一条剪贴板记录没法撤销
    private func handleDeleteTap() {
        guard armConfirm(at: Self.deleteActionIndex, confirmTitle: "确认删除", tint: .systemRed)
        else { return }
        onDelete?()
        // 删完这一行马上会被下一条复用：确认态和展开态一起收掉
        resetInteraction()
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
        // 注意坐标系：这些子视图都挂在 `card` 上，不是行本身
        let width = card.bounds.width
        let height = card.bounds.height
        let padX: CGFloat = 10
        let timeWidth: CGFloat = 36
        let lockWidth: CGFloat = lockIcon.isHidden ? 0 : 16
        lockIcon.frame = CGRect(x: padX, y: 0, width: lockWidth, height: height)
        timeLabel.frame = CGRect(
            x: width - padX - timeWidth, y: 0, width: timeWidth, height: height)
        let textX = padX + lockWidth + (lockIcon.isHidden ? 0 : 2)
        textLabel.frame = CGRect(
            x: textX, y: 4, width: max(0, timeLabel.frame.minX - 6 - textX),
            height: max(0, height - 8))
    }
}
