import UIKit

protocol CandidateBarDelegate: AnyObject {
    func candidateBar(_ bar: CandidateBarView, didSelect index: Int)
    /// 长按候选：删掉这个词的个人记忆（学习过的词频/自造词/上文改选/搭配）
    func candidateBar(_ bar: CandidateBarView, didRequestDelete index: Int)
    /// 手指按在 / 离开候选上（期间到达的 AI 结果先不刷新）
    func candidateBar(_ bar: CandidateBarView, isTouching: Bool)
    /// 滑到了末尾，需要下一页
    func candidateBarNeedsMore(_ bar: CandidateBarView)
}

/// 横向滚动的候选栏。候选格子复用。
///
/// 这里**只有候选**：展开 / 收起候选的那颗按钮已经移到 `KeyboardRootView` 的顶部条上，
/// 因为它的热区要盖住拼音行 + 候选行，而那块区域横跨两个视图。以前它长在这个视图里、
/// 用负 y 的 frame 伸到父视图外面，于是这里必须重写 `point(inside:)` 和 `hitTest`
/// 才能让它被点中 —— 命中区一旦靠重写维持，就很难再讲清楚「触摸到底该归谁」。
/// 现在这个视图的 frame 就是它的全部，不需要任何命中重写。
final class CandidateBarView: UIView, UIScrollViewDelegate {
    weak var delegate: CandidateBarDelegate?

    private let scrollView = TouchCancellingScrollView()
    /// 展开网格时候选栏位置上的提示
    private let summaryLabel = UILabel()
    private var cells: [CandidateCell] = []
    private var candidates: [IMECandidate] = []
    private var hasMore = false
    private var landscape = false
    private var requestedMore = false
    /// 候选字号倍率（设置里的「候选栏 › 候选词大小」）。改了要重排：宽度是按字号算的
    private var fontScale: CGFloat = 1

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    /// 改候选字号。候选列表没变也要重排一遍 —— 每格的宽度都是按旧字号算出来的
    func setFontScale(_ scale: CGFloat) {
        guard scale != fontScale else { return }
        fontScale = scale
        layoutCells()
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

        // 这一排不是独占触摸区：候选格各自响应，多指互不影响。
        // 以前这里设过 `isExclusiveTouch`，代价是手指压着候选时其它手指的触摸被整片丢掉，
        // 快速连点、另一只手同时在候选栏上找词都会表现成「点了像没点」。
        isMultipleTouchEnabled = true
        setExpanded(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 展开网格时，候选栏位置换成一行「全部候选」的提示
    func setExpanded(_ expanded: Bool) {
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
        layoutCells()
        if restart { scrollView.contentOffset = .zero }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let frame = CGRect(
            x: horizontalInset,
            y: 0,
            width: max(0, bounds.width - horizontalInset * 2),
            height: bounds.height
        )
        summaryLabel.frame = frame.insetBy(dx: 12, dy: 0)
        if scrollView.frame != frame {
            scrollView.frame = frame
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
            let width = CandidateCell.width(
                for: candidates[i], isFirst: isFirst, landscape: landscape, scale: fontScale)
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
                cell.configure(
                    candidates[i], index: i, isFirst: i == 0, landscape: landscape, scale: fontScale)
            }
            return
        }
        // 左右各多配一屏：滚动时不会出现"滚进来还是空白"的一瞬间
        let visible = scrollView.bounds.insetBy(dx: -max(width, 120), dy: 0)
        for (i, cell) in cells.enumerated() where i < candidates.count {
            guard !cell.isHidden, cell.frame.intersects(visible) else { continue }
            cell.configure(
                candidates[i], index: i, isFirst: i == 0, landscape: landscape, scale: fontScale)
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
