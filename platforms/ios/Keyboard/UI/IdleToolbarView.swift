import UIKit

/// 没在输入时候选栏位置上的工具条：
/// - 默认：左边是快捷设置按钮 + 状态文字，右边是收起键盘；
/// - 快捷设置面板展开时：左边变为返回 `<`，中间显示面板标题或提示，右边变为关闭 `⊗`（同元输入法两级防误触交互）。
final class IdleToolbarView: UIView {
    private let settingsButton = SafeHitButton(type: .system)
    private let statusLabel = UILabel()
    private let voiceButton = SafeHitButton(type: .system)
    private let splitButton = SafeHitButton(type: .system)
    private let memoryButton = SafeHitButton(type: .system)
    private let dismissButton = UIButton(type: .system)

    var onToggleSettings: (() -> Void)?
    var onToggleVoice: (() -> Void)?
    var onToggleSplit: (() -> Void)?
    var onToggleMemory: (() -> Void)?
    var onDismiss: (() -> Void)?

    private var isPanelOpen = false
    private var showsVoiceButton = false
    private var isVoiceActive = false
    private var showsSplitToggle = false
    private var isSplitActive = false
    private var showsMemoryButton = false
    private var isMemoryOn = false
    private var normalStatus = ""
    private var panelNotice: String?
    /// 当前状态文字是不是「一次性提示」（见 `setStatus(_:transient:)`）
    private var isTransientStatus = false
    /// 提示自动淡出的待办；文字一变就换新的，旧的取消
    private var hideStatusWork: DispatchWorkItem?

    /// 一次性提示停留多久后淡出
    private static let transientStatusDuration: TimeInterval = 1.0
    private static let transientStatusFadeDuration: TimeInterval = 0.25

    var horizontalInset: CGFloat = 0 {
        didSet { if horizontalInset != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        settingsButton.tintColor = KeyboardTheme.keyText
        settingsButton.addAction(UIAction { [weak self] _ in self?.onToggleSettings?() }, for: .touchUpInside)
        addSubview(settingsButton)

        statusLabel.font = .systemFont(ofSize: 13, weight: .regular)
        statusLabel.textColor = KeyboardTheme.secondaryText
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.8
        addSubview(statusLabel)

        voiceButton.addAction(UIAction { [weak self] _ in self?.onToggleVoice?() }, for: .touchUpInside)
        addSubview(voiceButton)

        splitButton.addAction(UIAction { [weak self] _ in self?.onToggleSplit?() }, for: .touchUpInside)
        addSubview(splitButton)

        // 诊断用：点一下在状态文字里显示键盘的 phys_footprint / 额度，再点一下收回去
        memoryButton.addAction(UIAction { [weak self] _ in self?.onToggleMemory?() }, for: .touchUpInside)
        addSubview(memoryButton)

        dismissButton.tintColor = KeyboardTheme.keyText
        dismissButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.isPanelOpen {
                self.onToggleSettings?()
            } else {
                self.onDismiss?()
            }
        }, for: .touchUpInside)
        addSubview(dismissButton)

        applyAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 设置状态栏文字。
    ///
    /// - `transient == true`：一次性提示（「中文 · AI选词已关闭」「基础词库，去 App 下载」等），
    ///   显示 `transientStatusDuration` 秒后淡出，把工具栏还给左边的齿轮和右边的收起键。
    ///   否则这行字会一直挂在候选栏位置上，既占地方又像是在报错。
    /// - `transient == false`：进行中的实时状态（触控板「左右滑动移动光标」、语音输入中），一直显示。
    ///
    /// 只有文字真的变了才重排计时：`render()` 每次按键都会调这里，
    /// 每次都重置的话提示永远等不到淡出。
    func setStatus(_ text: String, transient: Bool = false) {
        let changed = text != normalStatus || transient != isTransientStatus
        normalStatus = text
        isTransientStatus = transient
        if !isPanelOpen {
            statusLabel.text = text
        }
        guard changed else { return }
        scheduleStatusHide()
    }

    /// 按当前文字的性质安排淡出：面板展开中、或者这是实时状态时立刻恢复不透明并取消计时
    private func scheduleStatusHide() {
        hideStatusWork?.cancel()
        hideStatusWork = nil
        guard !isPanelOpen, isTransientStatus else {
            statusLabel.alpha = 1
            return
        }
        statusLabel.alpha = 1
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isPanelOpen, self.isTransientStatus else { return }
            UIView.animate(withDuration: Self.transientStatusFadeDuration) {
                self.statusLabel.alpha = 0
            }
        }
        hideStatusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.transientStatusDuration, execute: work)
    }

    func setSplitControl(visible: Bool, isSplit: Bool) {
        guard visible != showsSplitToggle || isSplit != isSplitActive else { return }
        showsSplitToggle = visible
        isSplitActive = isSplit
        applyAppearance()
    }

    func setVoiceControl(visible: Bool, active: Bool) {
        guard visible != showsVoiceButton || active != isVoiceActive else { return }
        showsVoiceButton = visible
        isVoiceActive = active
        applyAppearance()
    }

    /// 内存按钮：`visible` 决定显不显示，`active` 决定它是不是正亮着（状态文字里已经在显示占用）
    func setMemoryControl(visible: Bool, active: Bool) {
        guard visible != showsMemoryButton || active != isMemoryOn else { return }
        showsMemoryButton = visible
        isMemoryOn = active
        applyAppearance()
    }

    func setPanelOpen(_ open: Bool, notice: String? = nil) {
        guard open != isPanelOpen || notice != panelNotice else {
            // 面板状态没变：只保证文字是正常态，绝不碰淡出计时 ——
            // `render()` 每次按键都会调这里，重置计时的话提示永远等不到淡出
            if !open { statusLabel.text = normalStatus }
            return
        }
        isPanelOpen = open
        panelNotice = notice
        applyAppearance()
    }

    private func applyAppearance() {
        if isPanelOpen {
            // 面板展开时这行字是面板标题 / 操作提示，要一直看得见
            hideStatusWork?.cancel()
            hideStatusWork = nil
            statusLabel.alpha = 1

            settingsButton.setImage(KeyboardSymbolCache.image(named: "chevron.left", pointSize: 16), for: .normal)
            settingsButton.accessibilityLabel = "返回键盘"

            voiceButton.isHidden = true
            splitButton.isHidden = true
            memoryButton.isHidden = true

            dismissButton.setImage(KeyboardSymbolCache.image(named: "xmark.circle", pointSize: 17), for: .normal)
            dismissButton.accessibilityLabel = "关闭设置"

            if let notice = panelNotice, !notice.isEmpty {
                statusLabel.text = notice
                statusLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
                statusLabel.textColor = KeyboardTheme.pinnedText
            } else {
                statusLabel.text = "快捷设置"
                statusLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
                statusLabel.textColor = KeyboardTheme.keyText
            }
        } else {
            settingsButton.setImage(KeyboardSymbolCache.image(named: "gearshape", pointSize: 16), for: .normal)
            settingsButton.accessibilityLabel = "快捷设置"

            voiceButton.isHidden = !showsVoiceButton
            if showsVoiceButton {
                let symbol = isVoiceActive ? "mic.fill" : "mic"
                voiceButton.setImage(KeyboardSymbolCache.image(named: symbol, pointSize: 15.5), for: .normal)
                voiceButton.tintColor = isVoiceActive ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
                voiceButton.accessibilityLabel = isVoiceActive ? "完成语音输入" : "语音输入"
            }

            splitButton.isHidden = !showsSplitToggle
            if showsSplitToggle {
                let symbol = isSplitActive ? "rectangle.split.2x1.fill" : "rectangle.split.2x1"
                splitButton.setImage(KeyboardSymbolCache.image(named: symbol, pointSize: 15.5), for: .normal)
                splitButton.tintColor = isSplitActive ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
                splitButton.accessibilityLabel = isSplitActive ? "合并键盘" : "分离键盘"
                splitButton.accessibilityValue = isSplitActive ? "当前为两侧分离" : "当前为整排合并"
            }

            memoryButton.isHidden = !showsMemoryButton
            if showsMemoryButton {
                memoryButton.setImage(KeyboardSymbolCache.image(named: "memorychip", pointSize: 15.5), for: .normal)
                memoryButton.tintColor = isMemoryOn ? KeyboardTheme.pinnedText : KeyboardTheme.keyText
                memoryButton.accessibilityLabel = isMemoryOn ? "隐藏内存占用" : "显示内存占用"
                if isMemoryOn {
                    memoryButton.accessibilityValue = KeyboardMemory.accessibilityText
                } else {
                    memoryButton.accessibilityValue = nil
                }
            }

            dismissButton.setImage(KeyboardSymbolCache.image(named: "keyboard.chevron.compact.down", pointSize: 16), for: .normal)
            dismissButton.accessibilityLabel = "收起键盘"

            statusLabel.text = normalStatus
            statusLabel.font = .systemFont(ofSize: 13, weight: .regular)
            statusLabel.textColor = KeyboardTheme.secondaryText
            // 只有「还没排过淡出」才排（首次设置、从面板退回键盘）。
            // 展开 / 收起键盘、语音按钮显隐这类纯外观刷新不该把已经淡出的提示重新点亮。
            if hideStatusWork == nil {
                scheduleStatusHide()
            }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rightWidth: CGFloat = 48
        let splitWidth: CGFloat = 42
        let voiceWidth: CGFloat = 42
        let memoryWidth: CGFloat = 40
        let leftWidth: CGFloat = 42
        let deadZone: CGFloat = isPanelOpen ? 0 : (bounds.height >= 46 ? 4 : 2)
        // 视觉上与文字、右侧收起按钮严格同高垂直居中；未展开面板时底部留一点防误触死区，避免敲击正下方首行键时误触。
        // 6pt 偏大，点得稍偏下就落空（用户感觉「点了没反应」），收到 4pt 兼顾防误触与可点性。
        settingsButton.bottomDeadZone = deadZone
        voiceButton.bottomDeadZone = deadZone
        splitButton.bottomDeadZone = deadZone
        memoryButton.bottomDeadZone = deadZone
        settingsButton.frame = CGRect(
            x: horizontalInset + 4,
            y: 0,
            width: leftWidth,
            height: bounds.height
        )
        dismissButton.frame = CGRect(
            x: bounds.maxX - horizontalInset - rightWidth,
            y: 0,
            width: rightWidth,
            height: bounds.height
        )
        var trailingLimitX = dismissButton.frame.minX
        if !splitButton.isHidden {
            splitButton.frame = CGRect(
                x: trailingLimitX - splitWidth,
                y: 0,
                width: splitWidth,
                height: bounds.height
            )
            trailingLimitX = splitButton.frame.minX
        } else {
            splitButton.frame = .zero
        }
        if !voiceButton.isHidden {
            voiceButton.frame = CGRect(
                x: trailingLimitX - voiceWidth,
                y: 0,
                width: voiceWidth,
                height: bounds.height
            )
            trailingLimitX = voiceButton.frame.minX
        } else {
            voiceButton.frame = .zero
        }
        if !memoryButton.isHidden {
            memoryButton.frame = CGRect(
                x: trailingLimitX - memoryWidth,
                y: 0,
                width: memoryWidth,
                height: bounds.height
            )
            trailingLimitX = memoryButton.frame.minX
        } else {
            memoryButton.frame = .zero
        }
        let labelX = settingsButton.frame.maxX + 4
        statusLabel.frame = CGRect(
            x: labelX,
            y: 0,
            width: max(0, trailingLimitX - labelX - 8),
            height: bounds.height
        )
    }
}

private final class SafeHitButton: UIButton {
    var bottomDeadZone: CGFloat = 0

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard point.y < bounds.height - bottomDeadZone else { return false }
        return super.point(inside: point, with: event)
    }
}
