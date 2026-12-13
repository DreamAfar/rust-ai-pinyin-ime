import UIKit

protocol CandidateBarDelegate: AnyObject {
    func candidateBar(_ bar: CandidateBarView, didSelect index: Int)
    /// 长按候选：删掉这个词的个人记忆（学习过的词频/自造词/上文改选/搭配）
    func candidateBar(_ bar: CandidateBarView, didRequestDelete index: Int)
    /// 手指按在 / 离开候选上（期间到达的 AI 结果先不刷新）
    func candidateBar(_ bar: CandidateBarView, isTouching: Bool)
    /// 滑到了末尾，需要下一页
    func candidateBarNeedsMore(_ bar: CandidateBarView)
    func candidateBarDidToggleExpand(_ bar: CandidateBarView)
}

/// 横向滚动的候选栏，右侧是展开候选网格的按钮。候选格子复用。
final class CandidateBarView: UIView, UIScrollViewDelegate {
    weak var delegate: CandidateBarDelegate?

    private let scrollView = TouchCancellingScrollView()
    private let expandButton = UIButton(type: .system)
    private let expandSeparator = UIView()
    /// 展开网格时候选栏位置上的提示
    private let summaryLabel = UILabel()
    private var cells: [CandidateCell] = []
    private var candidates: [IMECandidate] = []
    private var hasMore = false
    private var landscape = false
    private var requestedMore = false

    static let expandButtonWidth: CGFloat = 44

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    /// 候选栏上方的拼音（编码）行高度，由 `KeyboardRootView` 在布局时给。
    /// 展开按钮的可点区域要覆盖「拼音行 + 候选行」整行，跟空闲工具栏的收起键盘按钮一样大，
    /// 不能只有候选词那么高（那样图标和词一样大，手指很难点中）。
    var topRowExtraHeight: CGFloat = 0 {
        didSet { if topRowExtraHeight != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.delaysContentTouches = false
        scrollView.delegate = self
        scrollView.hideEdgeEffects()
        addSubview(scrollView)

        summaryLabel.text = "全部候选"
        summaryLabel.font = .systemFont(ofSize: 15, weight: .medium)
        summaryLabel.textColor = KeyboardTheme.secondaryText
        addSubview(summaryLabel)
        expandSeparator.backgroundColor = KeyboardTheme.separator
        addSubview(expandSeparator)
        expandButton.tintColor = KeyboardTheme.keyText
        expandButton.accessibilityLabel = "展开候选"
        // 展开 / 收起是打字途中最高频的「点一下就切状态」，没有拖拽语义，多指各自生效。
        // 以前这里设了 `isExclusiveTouch`，想让展开按钮的触摸不被候选 cell 抢走；代价是
        // 手指压着展开按钮期间（按下到抬手），同一窗口里其它手指的触摸会被整片丢掉 ——
        // 快速连点、另一只手同时在候选栏上找词，都会表现成「点了像没点」。
        isMultipleTouchEnabled = true
        // 按下即切换，不等抬手：候选栏很矮，等 `touchUpInside` 的这段时间里手指稍微一动，
        // 触摸就被判成滑走丢掉，用户只会觉得「点空了」
        expandButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            KeyboardTapDiagnostics.shared.runAction("展开候选") {
                self.delegate?.candidateBarDidToggleExpand(self)
            }
        }, for: .touchDown)
        addSubview(expandButton)
        setExpanded(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setExpanded(_ expanded: Bool) {
        expandButton.setImage(
            KeyboardSymbolCache.image(named: expanded ? "chevron.up" : "chevron.down", pointSize: 16, weight: .semibold),
            for: .normal
        )
        expandButton.accessibilityLabel = expanded ? "收起候选" : "展开候选"
        scrollView.isHidden = expanded
        summaryLabel.isHidden = !expanded
    }

    /// 显示候选。列表没变就什么都不做；第一项变了（新输入）就滚回开头
    func show(_ newCandidates: [IMECandidate], hasMore newHasMore: Bool, landscape newLandscape: Bool) {
        hasMore = newHasMore
        requestedMore = false
        guard newCandidates != candidates || newLandscape != landscape else { return }
        let restart = newCandidates.first != candidates.first || newCandidates.count < candidates.count
        candidates = newCandidates
        landscape = newLandscape
        expandButton.isHidden = newCandidates.isEmpty
        expandSeparator.isHidden = newCandidates.isEmpty
        layoutCells()
        if restart { scrollView.contentOffset = .zero }
    }

    /// 展开按钮向上伸出候选栏、盖住拼音行（`topRowExtraHeight`）。默认的 `hitTest` 只在
    /// 父视图自己的 bounds 里遍历子视图，伸出去那一段根本收不到触摸——按钮看着在那儿、
    /// 按上去却没反应，就是因为这里。命中区跟按钮 frame 完全重合。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if !expandButton.isHidden, expandButton.frame.contains(point) { return true }
        return super.point(inside: point, with: event)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if !expandButton.isHidden, expandButton.frame.contains(point) { return expandButton }
        return super.hitTest(point, with: event)
    }

    /// 诊断用：本视图坐标系里的这个点是否落在展开按钮上（按钮向上盖住拼音行，`frame` 的 y 是负的，
    /// 传进来的点已经换算到这个坐标系，不用再补高度）。
    /// 名字用固定的「展开候选」而不是 `accessibilityLabel`：后者会在展开 / 收起之间变，
    /// 和动作那一侧记的名字对不上，延迟就配不起来了。
    func touchTargetName(at point: CGPoint) -> String? {
        guard !isHidden, window != nil, !expandButton.isHidden, expandButton.frame.contains(point) else { return nil }
        return "展开候选"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let buttonX = bounds.maxX - Self.expandButtonWidth - horizontalInset
        // 热区从候选栏向上盖住拼音行，高度 = 拼音行 + 候选行，与收起键盘按钮等高。
        let fullHeight = bounds.height + topRowExtraHeight
        expandButton.frame = CGRect(x: buttonX, y: -topRowExtraHeight, width: Self.expandButtonWidth, height: fullHeight)
        expandSeparator.frame = CGRect(x: buttonX, y: -topRowExtraHeight + fullHeight * 0.25,
                                       width: 1 / max(1, traitCollection.displayScale), height: fullHeight * 0.5)
        let newFrame = CGRect(x: horizontalInset, y: 0, width: buttonX - horizontalInset, height: bounds.height)
        summaryLabel.frame = newFrame.insetBy(dx: 12, dy: 0)
        if scrollView.frame != newFrame {
            scrollView.frame = newFrame
            layoutCells()
        }
    }

    private func layoutCells() {
        while cells.count < candidates.count {
            let cell = CandidateCell()
            cell.addTarget(self, action: #selector(cellTouchDown(_:)), for: .touchDown)
            cell.addTarget(self, action: #selector(cellTouchUpInside(_:)), for: .touchUpInside)
            cell.addTarget(self, action: #selector(cellTouchEnded(_:)), for: [.touchUpOutside, .touchCancel])
            // 长按删词：0.55 秒不动才算长按，正常点选（<0.3 秒）不会误触。
            // 手势识别成功后 UIControl 的触摸被取消，不会再把这次长按当成选词
            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(cellLongPress(_:)))
            longPress.minimumPressDuration = 0.55
            cell.addGestureRecognizer(longPress)
            scrollView.addSubview(cell)
            cells.append(cell)
        }
        var x: CGFloat = 4
        let height = scrollView.bounds.height
        for (i, cell) in cells.enumerated() {
            guard i < candidates.count else {
                cell.isHidden = true
                continue
            }
            let isFirst = i == 0
            let width = CandidateCell.width(for: candidates[i], isFirst: isFirst, landscape: landscape)
            cell.isHidden = false
            cell.frame = CGRect(x: x, y: 0, width: width, height: height)
            x += width
        }
        scrollView.contentSize = CGSize(width: x + 4, height: height)
        updateVisibleCells()
    }

    /// 只给真正会出现在屏幕上的候选配文字。
    ///
    /// 一次组合可能有二十几个候选，一屏只看得见五六个。每个 `configure` 都要拼一份富文本、
    /// 写一次 label、再写两次无障碍属性 —— 二十几个全配一遍是打字卡顿的主要来源。
    /// 这里按可见范围（左右各多留一屏，滑动时不会露白）挑着配，滚动时补上。
    private func updateVisibleCells() {
        guard !cells.isEmpty else { return }
        let width = scrollView.bounds.width
        guard width > 0 else {
            // 还没走完首次布局（bounds 是 0）：先按条数配几个，等 layoutSubviews 再补全
            for (i, cell) in cells.prefix(8).enumerated() where i < candidates.count {
                cell.configure(candidates[i], index: i, isFirst: i == 0, landscape: landscape)
            }
            return
        }
        // 左右各多配一屏：滚动时不会出现"滚进来还是空白"的一瞬间
        let visible = scrollView.bounds.insetBy(dx: -max(width, 120), dy: 0)
        for (i, cell) in cells.enumerated() where i < candidates.count {
            guard !cell.isHidden, cell.frame.intersects(visible) else { continue }
            cell.configure(candidates[i], index: i, isFirst: i == 0, landscape: landscape)
        }
    }

    @objc private func cellTouchDown(_ cell: CandidateCell) {
        delegate?.candidateBar(self, isTouching: true)
    }

    @objc private func cellTouchUpInside(_ cell: CandidateCell) {
        // 先选，再松开「正在触摸」：压着的 AI 刷新不能抢在选词之前改掉下标
        delegate?.candidateBar(self, didSelect: cell.index)
        delegate?.candidateBar(self, isTouching: false)
    }

    @objc private func cellTouchEnded(_ cell: CandidateCell) {
        delegate?.candidateBar(self, isTouching: false)
    }

    @objc private func cellLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let cell = gesture.view as? CandidateCell else { return }
        // 先松开「正在触摸」，让删完之后的刷新不被压着的 AI 结果挡住
        delegate?.candidateBar(self, isTouching: false)
        delegate?.candidateBar(self, didRequestDelete: cell.index)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // 滚进来的候选这时候才配文字（`layoutCells` 只配了首屏附近的）
        updateVisibleCells()
        guard hasMore, !requestedMore else { return }
        let remaining = scrollView.contentSize.width - scrollView.contentOffset.x - scrollView.bounds.width
        if remaining < scrollView.bounds.width / 2 {
            requestedMore = true
            delegate?.candidateBarNeedsMore(self)
        }
    }
}

/// 手指按在候选上也能拖动滚动（UIScrollView 默认不取消 UIControl 上的触摸）
final class TouchCancellingScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        true
    }
}
