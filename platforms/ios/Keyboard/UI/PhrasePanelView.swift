import UIKit

protocol PhrasePanelDelegate: AnyObject {
    /// 点了一条常用语：把正文上屏
    func phrasePanel(_ panel: PhrasePanelView, didSelect phrase: Phrase)
    func phrasePanelDidTapBack(_ panel: PhrasePanelView)
    func phrasePanelDidTouchDown(_ panel: PhrasePanelView)
}

/// 常用语面板：占满整个键盘，自带底部「返回」条。
///
/// **隐私**：设了别名的常用语，这个面板里只显示别名 —— 正文不上屏、不进无障碍标签。
/// 所以列表文案一律走 `Phrase.displayTitle`，任何地方都不要直接读 `phrase.text`。
/// 常用语只读：键盘扩展对 App Group 只读，编辑放在 App 里。
final class PhrasePanelView: UIView, UIScrollViewDelegate {
    struct State: Equatable {
        var phrases: [Phrase] = []
        var landscape = false
    }

    weak var delegate: PhrasePanelDelegate?

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    private let scrollView = UIScrollView()
    private let emptyLabel = UILabel()
    private var rows: [PhraseRowView] = []

    private let bottomBar = UIView()
    private let bottomTopLine = UIView()
    private let backButton = UIButton(type: .system)
    private let titleLabel = UILabel()

    private var state = State()

    private static let portraitRowHeight: CGFloat = 46
    private static let landscapeRowHeight: CGFloat = 40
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

        emptyLabel.text = "还没有常用语\n打开 AI 拼音 App 添加"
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
            self.delegate?.phrasePanelDidTouchDown(self)
            self.delegate?.phrasePanelDidTapBack(self)
        }, for: .touchUpInside)
        bottomBar.addSubview(backButton)

        // 常用语只能在 App 里编辑（键盘对 App Group 只读），这行字就是告诉用户去哪儿加
        titleLabel.text = "常用语 · 在 App 里编辑"
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = KeyboardTheme.secondaryText
        titleLabel.textAlignment = .center
        bottomBar.addSubview(titleLabel)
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
        let barHeight = Self.bottomBarHeight
        let listFrame = CGRect(
            x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - barHeight))
        if scrollView.frame != listFrame { scrollView.frame = listFrame }
        emptyLabel.frame = listFrame.insetBy(dx: 24, dy: 0)

        bottomBar.frame = CGRect(x: 0, y: bounds.height - barHeight, width: bounds.width, height: barHeight)
        bottomTopLine.frame = CGRect(
            x: 0, y: 0, width: bounds.width, height: 1 / max(1, traitCollection.displayScale))
        backButton.frame = CGRect(x: horizontalInset + 8, y: 0, width: 64, height: barHeight)
        let titleX = backButton.frame.maxX + 4
        titleLabel.frame = CGRect(
            x: titleX, y: 0,
            width: max(0, bounds.width - horizontalInset - 8 - titleX), height: barHeight)

        layoutRows()
    }

    private func layoutRows() {
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        let height = rowHeight
        let inset = horizontalInset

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
            row.frame = CGRect(x: inset, y: y, width: max(0, width - inset * 2), height: height - 6)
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
            }
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateVisibleRows()
    }
}

/// 一行常用语：有别名就只显示别名（带一把小锁，提示这是别名），没有别名显示正文本身
final class PhraseRowView: UIControl {
    private let titleLabel = UILabel()
    private let lockIcon = UIImageView()

    private var onSelect: (() -> Void)?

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

    func configure(_ phrase: Phrase, landscape: Bool, onSelect: @escaping () -> Void) {
        self.onSelect = onSelect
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
        let lockWidth: CGFloat = lockIcon.isHidden ? 0 : 18
        lockIcon.frame = CGRect(x: padX, y: 0, width: lockWidth, height: bounds.height)
        let titleX = padX + lockWidth + (lockIcon.isHidden ? 0 : 4)
        titleLabel.frame = CGRect(
            x: titleX, y: 0, width: max(0, bounds.width - titleX - padX), height: bounds.height)
    }
}
