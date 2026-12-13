import UIKit

protocol CandidateGridDelegate: AnyObject {
    func candidateGrid(_ grid: CandidateGridView, didSelect index: Int)
    /// 长按候选：删掉这个词的个人记忆
    func candidateGrid(_ grid: CandidateGridView, didRequestDelete index: Int)
    func candidateGrid(_ grid: CandidateGridView, isTouching: Bool)
    /// 快滚到底了，需要下一页
    func candidateGridNeedsMore(_ grid: CandidateGridView)
}

/// 展开后盖在按键区上的候选网格，纵向滚动，滚到底时按需取下一页。
final class CandidateGridView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    weak var delegate: CandidateGridDelegate?

    private let layout = UICollectionViewFlowLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private var candidates: [IMECandidate] = []
    private var hasMore = false
    private var landscape = false
    private var requestedMore = false
    /// 每个候选的宽度，按 GridPacking 排好，每行正好排满
    private var cellWidths: [CGFloat] = []
    private var packedWidth: CGFloat = 0
    /// 上一次量出来的候选固有宽度（与可用宽度无关），以及量它们时的候选指纹
    private var neededWidths: [CGFloat] = []
    private var measuredFingerprint: Int?
    /// 候选字号倍率（设置里的「候选栏 › 候选词大小」）
    private var fontScale: CGFloat = 1

    /// 默认列数；展开内屏等宽幅画面（≥600pt）自动扩至 8 列
    static let columns: CGFloat = 6
    static let wideColumns: CGFloat = 8

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTheme.background
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0
        collectionView.backgroundColor = .clear
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.alwaysBounceVertical = true
        // 按下立刻高亮（didHighlightItemAt），压着的 AI 刷新才能在短促的点按里也拦住；默认会推迟到快松手时
        collectionView.delaysContentTouches = false
        collectionView.hideEdgeEffects()
        collectionView.register(CandidateGridCell.self, forCellWithReuseIdentifier: CandidateGridCell.reuseIdentifier)
        // 长按删词：网格里候选很多，长按比先点开再找更直接
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.55
        collectionView.addGestureRecognizer(longPress)
        addSubview(collectionView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ newCandidates: [IMECandidate], hasMore newHasMore: Bool, landscape newLandscape: Bool) {
        hasMore = newHasMore
        requestedMore = false
        guard newCandidates != candidates || newLandscape != landscape else { return }
        let restart = newCandidates.first != candidates.first
        candidates = newCandidates
        landscape = newLandscape
        pack()
        collectionView.reloadData()
        if restart { collectionView.setContentOffset(.zero, animated: false) }
    }

    /// 改候选字号。每格宽度是按字号量出来的，改了要连量带排一起重来
    func setFontScale(_ scale: CGFloat) {
        guard scale != fontScale else { return }
        fontScale = scale
        measuredFingerprint = nil
        pack()
        collectionView.reloadData()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let frame = bounds.insetBy(dx: horizontalInset, dy: 0)
        if collectionView.frame != frame {
            collectionView.frame = frame
            pack()
            layout.invalidateLayout()
        }
    }

    private var columnCount: CGFloat {
        collectionView.bounds.width >= 600 ? Self.wideColumns : Self.columns
    }

    private func pack() {
        let available = collectionView.bounds.width
        packedWidth = available
        guard available > 0 else {
            cellWidths = []
            return
        }
        let cols = columnCount
        let unit = available / cols
        // 候选没变就别重新排版量宽度：`pack()` 会在 `show()` 和 `layoutSubviews` 里反复走到，
        // 展开网格后又可能攒到上百个候选，每次全量 `size(withAttributes:)` 一遍会明显卡一下
        let fingerprint = candidateFingerprint()
        if fingerprint != measuredFingerprint || neededWidths.count != candidates.count {
            neededWidths = candidates.map {
                CandidateCell.width(for: $0, isFirst: true, landscape: landscape, scale: fontScale)
            }
            measuredFingerprint = fingerprint
        }
        let spans = GridPacking.spans(neededWidths: neededWidths, unit: unit, columns: Int(cols))
        // 向下取整，免得一行的总宽因为小数超出而折行
        cellWidths = spans.map { floor(CGFloat($0) * unit) }
    }

    private func candidateFingerprint() -> Int {
        var hasher = Hasher()
        hasher.combine(landscape)
        hasher.combine(fontScale)
        for candidate in candidates {
            hasher.combine(candidate.text)
            hasher.combine(candidate.pronunciationHint)
        }
        return hasher.finalize()
    }

    private var rowHeight: CGFloat { landscape ? 40 : 48 }

    // MARK: - UICollectionView

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        candidates.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: CandidateGridCell.reuseIdentifier, for: indexPath)
        if let gridCell = cell as? CandidateGridCell {
            gridCell.configure(
                candidates[indexPath.item], isFirst: indexPath.item == 0,
                landscape: landscape, scale: fontScale)
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        if packedWidth != collectionView.bounds.width || cellWidths.count != candidates.count { pack() }
        let width = indexPath.item < cellWidths.count ? cellWidths[indexPath.item] : collectionView.bounds.width
        return CGSize(width: max(1, width), height: rowHeight)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        delegate?.candidateGrid(self, didSelect: indexPath.item)
    }

    func collectionView(_ collectionView: UICollectionView, didHighlightItemAt indexPath: IndexPath) {
        delegate?.candidateGrid(self, isTouching: true)
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let point = gesture.location(in: collectionView)
        guard let indexPath = collectionView.indexPathForItem(at: point) else { return }
        delegate?.candidateGrid(self, isTouching: false)
        delegate?.candidateGrid(self, didRequestDelete: indexPath.item)
    }

    func collectionView(_ collectionView: UICollectionView, didUnhighlightItemAt indexPath: IndexPath) {
        // 取消高亮发生在 didSelect 之前；推迟一拍，保证选词先于压着的 AI 刷新
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.candidateGrid(self, isTouching: false)
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        guard hasMore, !requestedMore, indexPath.item >= candidates.count - Int(columnCount) else { return }
        requestedMore = true
        // 不在 willDisplay 里直接改数据源
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.candidateGridNeedsMore(self)
        }
    }
}
