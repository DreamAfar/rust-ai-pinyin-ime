import UIKit
import os

/// 键盘扩展的入口。
///
/// 启动顺序：loadView 只建轻量视图并画出首帧 → viewWillAppear 读设置、按输入框类型定模式；
/// 引擎已存在时，词库换了（App 刚下完完整词库）就丢掉旧引擎，否则重新读入被别的进程改过的个人词库 →
/// viewDidAppear 之后的下一拍才创建引擎、接 AI（Apple 模型预热或本地模型加载）。
/// 加载慢的键盘会被宿主杀掉，所以 viewDidLoad 里不做任何重活。
final class KeyboardViewController: UIInputViewController {
    private let input = InputController(makeEngine: { EngineFactory.makeEngine(source: $0) },
                                        currentLexicon: { EngineFactory.lexiconSource() })
    /// 键盘写宿主输入框的默认通道。编辑常用语时会临时换成 EditingBufferOutput，结束后换回来。
    private lazy var proxyOutput: ProxyTextOutput = {
        let output = ProxyTextOutput(controller: self)
        // 键盘自己写文档就是一次主动操作：组字全选态到此结束，不再把它当宿主丢弃去恢复。
        output.onWrite = { [weak self] in
            self?.remarkedSelectionText = nil
            self?.noteSelfWriteToDocument()
        }
        return output
    }()
    /// 键盘自己写文档的次数。宿主每接受一次写入都会回一次 `textDidChange`，
    /// 那是我们自己造成的回声，不能当成「宿主改了正文」——否则每次上屏 / 退格都会作废上文本地副本，
    /// 更致命的是会清空撤销日志，删除键右滑还原、下滑撤销就永远没有可还原的内容（真机上表现为「下滑没反应」）。
    private var pendingSelfWriteEchoes = 0
    /// 回声窗口：写入后这么久内到的 `textDidChange` 才算自己的回声；超过就当成宿主真改了正文。
    /// 宿主不回声时靠它把计数清掉，避免一直吞掉后面的宿主变更
    private var selfWriteEchoDeadline: CFAbsoluteTime = 0
    /// 浮动提示条：划动动作被挡下时（没开完全访问、没选中文字、剪贴板是空的）用它说话。
    private var noticeLabel: UILabel?
    private var noticeHideWork: DispatchWorkItem?
    /// 「全选」在宿主给不出选区时记下的全文。紧接的复制、剪切拿它顶替选区，用前先比对当前正文是否还是这一份。
    private var fullSelectionBuffer: String?
    /// 组字重绘（全选第三档）成功后记下的全文，宿主丢弃 marked text 时据此写回。
    private var remarkedSelectionText: String?

    /// 常用语编辑草稿状态
    private var phraseEditing: EditingBufferOutput?
    private var phraseDraftID = UUID()
    private var phraseDraftText = ""
    private var phraseDraftAlias = ""
    private var phraseField: PhraseEditorBar.Field = .text

    /// 添加词条录入草稿状态
    private var userWordEditing: EditingBufferOutput?
    private var wordDraftCode = ""
    private var wordDraftWord = ""
    private var wordField: UserWordEditorBar.Field = .code
    /// 大小写档位；nil 表示逐字改过（自定义，无档位选中）
    private var wordCaseMode: UserWordDraft.CaseMode?
    private var wordMessage: String?
    /// 这次录入是否从快捷设置磁贴进来（结束后回快捷设置）
    private var wordEditingFromSettings = false

    /// AI 控制器与暂存快照均按需懒创建：控制器 `init` / `loadView` / 冷启动 `viewWillAppear` 阶段不触碰
    /// `LocalModelCoordinator.shared`、`AppleChoiceModel`、`AppGroup`（`containermanagerd` XPC）或磁盘路径
    private var aiStorage: AIController?
    private var ai: AIController {
        if let existing = aiStorage { return existing }
        let created = AIController()
        created.onStatusChange = { [weak self] status in
            guard let self else { return }
            let loadedNow = created.localLoader.state == .loaded
            let localJustLoaded = loadedNow && !self.localModelWasLoaded
            self.localModelWasLoaded = loadedNow
            self.aiStatus = status
            self.aiNotice = created.topBarNotice ?? ""
            if localJustLoaded, self.input.isComposing {
                self.input.requestAIRefresh()
            }
            self.render()
        }
        aiStorage = created
        return created
    }

    private var voiceStorage: VoiceInputController?
    /// 内存读数开关（纯本机诊断，不进 IMESettings 的 App Group 共享配置）。
    /// 默认沿用原行为：调试构建显示、正式构建不显示；用户可在快捷设置里覆盖。
    private var showsMemoryUsage: Bool = {
        let key = KeyboardViewController.showsMemoryUsageKey
        if UserDefaults.standard.object(forKey: key) == nil {
            #if DEBUG
            return true
            #else
            return false
            #endif
        }
        return UserDefaults.standard.bool(forKey: key)
    }()
    private static let showsMemoryUsageKey = "keyboard.showsMemoryUsage"
    /// 内存读数每秒都在变，单独挂一个定时器只刷空格右下角那个角标（不整盘重配键面）
    private var memoryTicker: Timer?
    /// 剪贴板状态轻量轮询：宿主里复制并不会保证给键盘扩展送达 UIPasteboard.changedNotification，
    /// 键盘一直显示时又没有呼出 / 回前台事件，只靠通知和 render 会看不到新复制的内容。
    /// 只在键盘可见期间每 0.5 秒问一次 hasStrings（不读内容、不弹允许粘贴），变化时才重绘工具栏。
    private var pasteboardTicker: Timer?
    private static let pasteboardPollInterval: TimeInterval = 0.5
    /// 剪贴板历史存在键盘自己的容器里
    private let clipboardStore = ClipboardStore()
    /// 系统剪贴板里有没有可粘贴的文字：工具栏左上角的「粘贴」键按它显隐。
    /// 用 `hasStrings` 判（不读内容、不弹「允许粘贴」）；真正读一次只发生在用户点那颗键时
    private var pasteboardHasText = false
    /// 用户已经点「粘贴」消费掉的那次剪贴板 `changeCount`。
    /// 点完粘贴后键要立刻收起，而且同一份剪贴板内容期间不能再冒出来；等用户重新复制
    /// （`changeCount` 变化）才重新出现。`-1` 表示还没消费过任何内容。
    private var pasteboardConsumedChangeCount = -1
    /// 上次查剪贴板可用性的时刻：`render()` 一次击键就跑一次，短时间内不重复跨进程问
    private var pasteboardProbeAt: CFTimeInterval = 0
    private static let pasteboardProbeInterval: CFTimeInterval = 0.8
    /// WebDAV 同步配置与运行状态（只在同步页面打开时使用）
    private var syncConfig = SyncConfig()
    private var syncBusy = false
    /// 自动同步：键盘显示期间每 5 秒检查一次，数据变化防抖 5 秒，或每 5 分钟定期同步
    private var autoSyncTimer: Timer?
    private var autoSyncDirtyAt: Date?
    private var autoSyncNextAllowedAt: Date?
    private var autoSyncFailureCount = 0
    private var autoSyncInFlight = false
    /// 正在应用同步结果时不要把自己刚写回的数据又标记成待同步
    private var isApplyingSyncOutcome = false
    private lazy var voicePolisher: VoicePolishing = FallbackVoicePolisher(
        apple: AppleVoicePolisher(),
        local: LocalLLMVoicePolisher(preferredModelID: { [weak self] in
            self?.settings.localModelID
        })
    )
    private var voice: VoiceInputController {
        if let existing = voiceStorage { return existing }
        let created = VoiceInputController(
            makeSession: { delegate in
                AuxBridgeLoader.shared()?.makeVoiceSession(delegate: delegate)
            },
            availableMemory: { Int(os_proc_available_memory()) },
            evictHeavyModels: { [weak self] in
                if let ai = self?.aiStorage {
                    ai.yieldForTemporaryTask()
                } else {
                    LocalModelCoordinator.shared.yieldAllForTemporaryTask()
                }
            },
            vocabulary: { [weak self] in
                guard let self else { return [] }
                let engine = self.input.ensureEngine()
                _ = engine.reloadUserDictionaryIfChanged()
                return engine.voiceVocabulary(limit: 100)
            },
            correct: { [weak self] text in
                guard let self else { return text }
                let engine = self.input.ensureEngine()
                return engine.correctVoiceTranscript(text)
            },
            polisher: voicePolisher,
            polishEnabled: { [weak self] in
                self?.settings.voicePolish ?? false
            },
            asrMode: { [weak self] in
                self?.settings.voiceASRMode ?? .apple
            }
        )
        created.onChange = { [weak self] in
            guard let self else { return }
            self.render()
            if self.voiceStorage?.isActive == false && self.isVisible {
                self.aiStorage?.restoreLocalModelIfYielded()
            }
        }
        created.onLevel = { [weak self] level in self?.rootView.voicePanelIfLoaded?.setLevel(level) }
        created.onCommit = { [weak self] text in
            self?.input.commitVoiceTranscript(text)
            if self?.isVisible == true {
                self?.aiStorage?.restoreLocalModelIfYielded()
            }
        }
        created.onNotice = { [weak self] note in
            self?.showTemporaryVoiceNotice(note)
        }
        voiceStorage = created
        return created
    }

    private var voiceNotice: String?
    private var voiceNoticeClearTask: Task<Void, Never>?

    private func showTemporaryVoiceNotice(_ note: String) {
        voiceNotice = note
        voiceNoticeClearTask?.cancel()
        voiceNoticeClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard let self, !Task.isCancelled else { return }
            self.voiceNotice = nil
            self.render()
        }
        render()
    }

    /// 状态行文字显示 2 秒后自动收起（不再常驻显示中文/英文）。
    private func showTransientStatus(_ text: String) {
        statusTextVisible = true
        lastShownStatus = text
        statusNoticeHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.lastShownStatus == text else { return }
            self.statusTextVisible = false
            self.render()
        }
        statusNoticeHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    /// 立即收起状态行文字（从语音 / 添加词条 / 触控板等临时态回到常态时用，避免补弹模式名）。
    private func hideTransientStatus() {
        statusNoticeHideWork?.cancel()
        statusNoticeHideWork = nil
        statusTextVisible = false
        lastShownStatus = nil
    }

    private let pendingCompositions = PendingCompositionStore(fileURL: EngineFactory.pendingCompositionsURL)
    private var lifecycleObservers: [NSObjectProtocol] = []
    /// 宿主曾失活或收起过：下一次重连即使用新 documentIdentifier 也允许回退恢复原输入框的组合
    private var hostInterrupted = false
    private var rootView: KeyboardRootView!
    private var feedback: KeyFeedback!

    private var page: KeyboardPage = .letters
    private var symbolCategory: SymbolCategory = .common
    private var isSymbolPanelLocked = false
    private var shift = ShiftState()
    private var traits = FieldTraits()
    private var settings = IMESettings()
    private var hasLoadedSettings = false
    private var documentID: UUID?
    private var aiStatus = ""
    /// 顶栏只显示需要注意的 AI 状态；正常加载完成留空，模型名和内存都看空格键
    private var aiNotice = ""
    /// 状态行文字只在状态变化时显示 2 秒就自动收起（不再常驻显示「中文 / 英文」）。
    /// 内容没变时不重置计时，避免打字反复 render 把它一直挂住。
    private var statusTextVisible = false
    private var lastStatusText: String?
    private var lastStatusWasOverride = false
    private var lastShownStatus: String?
    private var statusNoticeHideWork: DispatchWorkItem?
    private var panelNotice: String?
    /// 滑动 / 扇形菜单里的「清空记忆」二次确认时间戳（快捷设置面板自己另有一套）
    private var clearMemoryActionArmedAt: CFTimeInterval = 0
    /// 键盘当前是否处在显示周期内（viewDidAppear 到 viewWillDisappear 之间）
    private var isVisible = false
    /// 当前实际显示的小伙伴角色（永远不是 `.random`）。设置里选 `.random` 时，
    /// 每次键盘唤起由 `resolvedCompanionCoat()` 抽一只；显示期间保持不变。
    private var activeCompanionCoat: IMESettings.CompanionCoat = .black
    /// 本次唤起是否还没抽随机角色（`viewWillAppear` 置位，首次解析时消费）
    private var pendingCompanionRoll = false
    private var didRegisterWithCoordinator = false
    /// `viewWillAppear` 到 `viewDidAppear` 异步收尾完成期间置为 true，避免同步到达的 `NSExtensionHostDidBecomeActive` 重复加载设置与引擎
    private var appearSetupPending = false
    /// 本次删除手势里是否真的通过左滑删除过内容（抬手后据此触发小猫转晕跌倒）
    private var companionDidSlideDelete = false
    /// 普通按住退格键进入自动连删后的状态（小猫原地小碎步越来越慌）
    private var isLongPressDeleting = false
    private var longPressDeleteCount = 0
    /// 键盘在可见状态下经历过宿主失活（下拉控制中心 / 切后台但未走 viewWillDisappear）：
    /// 只有这种真正从失活切回的场景才需要由 `hostDidBecomeActive` 补做设置与模型恢复，正常呼出末尾迟到的通知不重复执行
    private var resignedWhileVisible = false
    /// 本轮输入是否进入过组合态：只在组合结束瞬间按需清理暂存快照，空闲态每次 `render()` 不再做磁盘 `stat`
    private var hadActiveComposition = false
    /// 星语竖条备选栏的展开来源（每次输入重绘都收起）：点词块
    private enum NovaVerticalStripMode: Equatable {
        case block(Int)
    }
    private var novaStripMode: NovaVerticalStripMode?
    /// 短词备选自动展开：点备选要一次上屏；手动点词块展开仍保持「替换后继续组句」
    private var novaShortAlternativesAutoOpened = false
    /// 点音节改字时，展示下标 → pager 候选下标的 1:1 映射
    private var novaLocalCandidateIndices: [Int] = []
    /// 编码行与候选栏共用栅格、滚动联动，只绑一次
    private var novaScrollSyncBound = false
    /// 本地模型上一次状态回调时是否已加载：只在「刚加载好」那一下请求按 AI 重排
    private var localModelWasLoaded = false
    /// 快捷设置面板打开的时刻。刚打开的一小段时间内忽略面板上的点按：
    /// 面板盖住了字母键，快速打字时紧跟着的几下不能误改 AI 模式或开关
    private var settingsOpenedAt: CFTimeInterval = 0
    private var settingsOpenGeneration: UInt64 = 0
    private static let panelTouchLockout: CFTimeInterval = 0.4

    private var panelAcceptsTouches: Bool {
        CACurrentMediaTime() - settingsOpenedAt >= Self.panelTouchLockout
    }

    private var effectiveHasFullAccess: Bool {
        #if DEBUG
        if let marker = AppGroup.debugSimulateFullAccessURL,
           FileManager.default.fileExists(atPath: marker.path) {
            return true
        }
        #endif
        return hasFullAccess
    }

    #if DEBUG && targetEnvironment(simulator)
    private var simulatedUnfolded = false
    #endif

    private var isUnfoldedDisplay: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if simulatedUnfolded {
            return true
        }
        #endif
        return KeyboardPosture.isUnfolded(
            horizontalIsRegular: traitCollection.horizontalSizeClass == .regular,
            verticalIsCompact: traitCollection.verticalSizeClass == .compact,
            width: viewIfLoaded?.bounds.width ?? 0
        )
    }

    private var pendingDeferredRestore: (docID: UUID, excluded: UUID?)?
    /// 本次 viewWillAppear 的时刻（诊断记录里算呼出各阶段的耗时）
    private var appearStartedAt: TimeInterval = 0

    private enum RestorePolicy {
        /// 冷启动首帧前：零磁盘 I/O、零宿主 XPC，留到 viewDidAppear 首帧之后恢复
        case deferAll
        /// 热呼出 viewWillAppear 首帧前：同一 documentID 精确命中时立即恢复（零宿主 XPC）；
        /// 需要跨进程读 documentContextBeforeInput 的回退匹配留到紧随其后的 viewDidAppear 恢复
        case exactOnlyDeferFallback
        /// 键盘已在屏幕上切换输入框（textDidChange / hostDidBecomeActive）：立即完整匹配恢复
        case immediate
    }

    deinit {
        KeyboardTrace.event("controller.deinit")
        autoSyncTimer?.invalidate()
        autoSyncTimer = nil
        pasteboardTicker?.invalidate()
        pasteboardTicker = nil
        if didRegisterWithCoordinator {
            LocalModelCoordinator.shared.controllerDidDisappear(ObjectIdentifier(self))
        }
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        EngineFactory.disposeAsync(input.takeEngineForAsyncDispose())
    }

    // MARK: - 生命周期

    override func loadView() {
        let start = KeyboardTrace.now
        KeyboardTrace.controllerCreated(phase: "loadView")
        let root = KeyboardRootView()
        rootView = root
        view = root
        KeyboardTrace.event("controller.loadViewDone", "\(KeyboardTrace.ms(since: start))ms")
    }

    override func viewDidLoad() {
        let start = KeyboardTrace.now
        super.viewDidLoad()
        feedback = KeyFeedback(view: rootView)
        rootView.keyboard.delegate = self
        rootView.keyboard.globeButton.addTarget(
            self,
            action: #selector(handleInputModeList(from:with:)),
            for: .allTouchEvents
        )
        rootView.onCreateBar = { [weak self] bar in
            bar.delegate = self
        }
        rootView.onCreateStrip = { [weak self] strip in
            strip.delegate = self
        }
        rootView.onCreateGrid = { [weak self] grid in
            grid.delegate = self
        }
        rootView.onCreateCenterCandidates = { [weak self] list in
            list.delegate = self
        }
        rootView.onCreateSymbolPanel = { [weak self] panel in
            panel.delegate = self
        }
        rootView.onCreateClipboardPanel = { [weak self] panel in
            panel.delegate = self
        }
        rootView.onCreatePhrasePanel = { [weak self] panel in
            panel.delegate = self
        }
        rootView.onCreateUserWordPanel = { [weak self] panel in
            panel.delegate = self
        }
        rootView.onCreateUserWordEditor = { [weak self] editor in
            guard let self else { return }
            editor.onCancel = { [weak self] in self?.cancelUserWordEditing() }
            editor.onSave = { [weak self] in self?.saveUserWordEditing() }
            editor.onSelectField = { [weak self] field in self?.switchUserWordField(to: field) }
            editor.onSelectCaseMode = { [weak self] mode in self?.applyUserWordCaseMode(mode) }
            editor.onToggleLetterCase = { [weak self] index in self?.toggleUserWordLetterCase(at: index) }
            editor.onTouchDown = { [weak self] in self?.feedback.keyDown() }
        }
        rootView.onCreatePhraseEditor = { [weak self] editor in
            guard let self else { return }
            editor.onCancel = { [weak self] in self?.cancelPhraseEditing() }
            editor.onSave = { [weak self] in self?.savePhraseEditing() }
            editor.onSelectField = { [weak self] field in self?.switchPhraseField(to: field) }
            editor.onTouchDown = { [weak self] in self?.feedback.keyDown() }
        }
        rootView.onCreateSettingsPanel = { [weak self] panel in
            guard let self else { return }
            panel.delegate = self
            panel.installLinkHosts(in: self)
        }
        rootView.onCreateLetterSwipeConfig = { [weak self] panel in
            guard let self else { return }
            panel.delegate = self
        }
        rootView.onCreateSyncConfig = { [weak self] panel in
            guard let self else { return }
            panel.delegate = self
            panel.onEditAction = { [weak self] action in
                self?.handleSyncEditAction(action)
            }
        }
        rootView.onCreateVoicePanel = { [weak self] panel in
            guard let self else { return }
            panel.installLinkHost(in: self)
            panel.onFinish = { [weak self] in
                guard let self else { return }
                self.feedback.keyDown()
                self.voiceStorage?.finish()
            }
            panel.onCancel = { [weak self] in
                guard let self else { return }
                self.feedback.keyDown()
                self.voiceStorage?.cancel()
            }
            panel.onTogglePause = { [weak self] in
                guard let self else { return }
                self.feedback.keyDown()
                self.voiceStorage?.togglePause()
            }
            panel.onRetry = { [weak self] in
                guard let self else { return }
                self.feedback.keyDown()
                self.voiceNotice = nil
                self.voiceNoticeClearTask?.cancel()
                self.voice.begin(hasFullAccess: self.effectiveHasFullAccess)
                self.render()
            }
        }
        rootView.onCreateT9CandidatePanel = { [weak self] panel in
            panel.delegate = self
        }
        rootView.toolbar.onToggleSettings = { [weak self] in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            self.voiceStorage?.cancel()
            self.setSettingsExpanded(!self.rootView.isSettingsExpanded)
            self.render()
        }
        rootView.toolbar.onToggleClipboard = { [weak self] in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            self.toggleToolPanel(.clipboard)
        }
        rootView.toolbar.onPasteFromClipboard = { [weak self] in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            self.pasteFromSystemClipboard()
        }
        rootView.toolbar.onTogglePhrase = { [weak self] in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            self.toggleToolPanel(.phrase)
        }
        rootView.toolbar.onToggleVoice = { [weak self] in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            if self.voiceStorage?.isActive == true {
                self.voiceStorage?.finish()
            } else {
                self.setSettingsExpanded(false)
                self.voiceNotice = nil
                self.voiceNoticeClearTask?.cancel()
                self.voice.begin(hasFullAccess: self.effectiveHasFullAccess)
            }
            self.render()
        }
        rootView.toolbar.onToggleSplit = { [weak self] in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            self.settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
            // 展开内屏切折叠屏专用开关；直板机横屏切横屏专用开关（竖屏时工具栏不显示这颗键）
            if self.input.isT9ModeActive {
                self.settings.nineKeyRightHanded.toggle()
            } else if self.isUnfoldedDisplay {
                self.settings.splitUnfoldedKeyboard.toggle()
            } else {
                self.settings.splitLandscapeKeyboard.toggle()
            }
            self.settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
            self.input.apply(self.settings)
            self.render()
        }
        rootView.toolbar.onDismiss = { [weak self] in self?.dismissKeyboard() }
        // 顶部工具栏横扫手势开启单手模式：往右滑（往右手边）→ 右手单手键盘；往左滑 → 左手单手键盘
        rootView.toolbar.onSwipeOneHand = { [weak self] mode in
            self?.activateOneHandFromToolbarSwipe(mode)
        }
        // 单手模式拇指托盘：切换左右手 / 长按手形或点「全尺寸」退出 / 语音 / 剪贴板 / 拖动把手调宽
        rootView.onOneHandToggle = { [weak self] in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            self.settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
            guard self.settings.oneHandMode != .off else { return }
            self.settings.oneHandMode = self.settings.oneHandMode == .right ? .left : .right
            self.settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
            self.markAutoSyncDirty()
            self.panelNotice = "单手模式：\(self.settings.oneHandMode.title)"
            self.render()
        }
        rootView.onOneHandTurnOff = { [weak self] in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            self.settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
            guard self.settings.oneHandMode != .off else { return }
            self.settings.oneHandMode = .off
            self.settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
            self.markAutoSyncDirty()
            self.panelNotice = "单手模式：关闭"
            self.render()
        }
        rootView.onOneHandVoice = { [weak self] in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            if self.voiceStorage?.isActive == true {
                self.voiceStorage?.finish()
            } else {
                self.setSettingsExpanded(false)
                self.voiceNotice = nil
                self.voiceNoticeClearTask?.cancel()
                self.voice.begin(hasFullAccess: self.effectiveHasFullAccess)
            }
            self.render()
        }
        rootView.onOneHandClipboard = { [weak self] in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            self.toggleToolPanel(.clipboard)
        }
        rootView.onOneHandWidthChanging = { [weak self] percent in
            guard let self else { return }
            let clamped = IMESettings.oneHandWidthRange.clamped(percent)
            guard clamped != self.settings.oneHandWidthPercent else { return }
            // 拖动过程只改内存中的宽度并即时排布，不每帧写盘
            self.settings.oneHandWidthPercent = clamped
            self.rootView.setOneHand(mode: self.effectiveOneHandMode(), widthPercent: clamped)
        }
        rootView.onOneHandWidthCommitted = { [weak self] percent in
            guard let self else { return }
            let snapped = IMESettings.snappedOneHandWidthPercent(percent)
            let previous = self.settings.oneHandWidthPercent
            self.settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
            guard self.settings.oneHandWidthPercent != snapped || previous != snapped else {
                self.render()
                return
            }
            self.settings.oneHandWidthPercent = snapped
            self.settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
            self.markAutoSyncDirty()
            self.render()
        }
        rootView.toolbar.onSelectIdlePrediction = { [weak self] word in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            self.input.commitIdlePrediction(word)
        }

        registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) { (self: Self, _) in
            guard self.isViewLoaded else { return }
            let landscape = self.traitCollection.verticalSizeClass == .compact
            let unfolded = self.isUnfoldedDisplay
            if unfolded && !self.hasLoadedSettings {
                self.ensureSettingsLoaded()
            }
            self.rootView.landscape = landscape
            self.rootView.unfolded = unfolded
            self.rootView.updateHeight(landscape: landscape, unfolded: unfolded, width: self.view.bounds.width)
            self.render()
        }

        input.output = proxyOutput
        input.onChange = { [weak self] in self?.render() }
        input.onEngineCreated = { [weak self] engine in self?.ai.attach(engine) }
        input.onEngineDropped = { [weak self] in self?.aiStorage?.detachEngine() }
        let center = NotificationCenter.default
        lifecycleObservers = [
            center.addObserver(forName: .NSExtensionHostWillResignActive, object: nil, queue: .main) { [weak self] note in
                let sender = note.object as AnyObject?
                MainActor.assumeIsolated {
                    guard let self, self.matchesExtensionContext(sender: sender) else { return }
                    KeyboardTrace.event("host.willResignActive", "visible=\(self.isVisible)")
                    if self.isVisible {
                        self.resignedWhileVisible = true
                    }
                    self.hostInterrupted = true
                    // 首次请求麦克风权限弹出系统授权框时也会触发 willResignActive：
                    // 保留 .preparing 阶段等待用户授权返回；已处于收音/识别/整理态时立即中止
                    if let vc = self.voiceStorage, vc.isActive, vc.phase != .preparing {
                        vc.cancel()
                    }
                    self.saveCurrentComposition()
                    if self.rootView.isSettingsExpanded {
                        self.setSettingsExpanded(false)
                        self.render()
                    }
                    if self.didRegisterWithCoordinator {
                        LocalModelCoordinator.shared.controllerDidDisappear(ObjectIdentifier(self))
                    }
                }
            },
            center.addObserver(forName: .NSExtensionHostDidBecomeActive, object: nil, queue: .main) { [weak self] note in
                let sender = note.object as AnyObject?
                MainActor.assumeIsolated {
                    guard let self, self.matchesExtensionContext(sender: sender) else { return }
                    KeyboardTrace.event("host.didBecomeActive",
                                        "visible=\(self.isVisible) resigned=\(self.resignedWhileVisible) pending=\(self.appearSetupPending)")
                    self.hostDidBecomeActive()
                }
            },
            // 剪贴板内容变化（在宿主里长按复制、或别的应用复制后切回来）：立刻补一次探测，
            // 让左上角的「粘贴」键在该出现的时候出现。系统不保证每个版本都跨进程送达，
            // 所以呼出、回前台两条路也会各查一次，不依赖这条通知
            center.addObserver(forName: UIPasteboard.changedNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.probePasteboardAndRefreshToolbar()
                }
            },
            center.addObserver(forName: UIPasteboard.removedNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.probePasteboardAndRefreshToolbar()
                }
            }
        ]

        // 键盘高度由根视图里的内容约束决定；真正的首次键位构建推迟到 viewWillAppear 拿到宿主 traits 与地球键需求后一次完成
        rootView.updateHeight(landscape: false, unfolded: false, width: view.bounds.width)
        KeyboardTrace.event("controller.viewDidLoadDone", "\(KeyboardTrace.ms(since: start))ms")
    }

    /// 同一键盘扩展进程会同时驻留多个宿主应用的控制器，只响应属于自己宿主会话（extensionContext）的通知
    private func matchesExtensionContext(sender: AnyObject?) -> Bool {
        if let expected = extensionContext, let sender {
            return sender === expected
        }
        return true
    }

    private func reloadSettings() {
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        #if DEBUG && targetEnvironment(simulator)
        if let marker = AppGroup.debugSimulateUnfoldedURL {
            simulatedUnfolded = FileManager.default.fileExists(atPath: marker.path)
        } else {
            simulatedUnfolded = false
        }
        #endif
        hasLoadedSettings = true
        input.apply(settings)
        feedback.configure(settings: settings, hasFullAccess: hasFullAccess)
        // 字号设置随设置一起生效：冷启动首帧就按已保存的字号算好顶部条与键盘高度
        if isViewLoaded {
            rootView.setFontSizes(candidate: settings.candidateFontSize,
                                  encoding: settings.syllableFontSize)
            rootView.setShowsCandidateProbability(settings.showCandidateProbability)
        }
    }

    private func ensureSettingsLoaded() {
        if !hasLoadedSettings {
            reloadSettings()
        }
    }

    /// 顶部工具栏横扫手势：往右滑开启右手单手键盘，往左滑开启左手单手键盘。
    /// 只在竖屏整排全键盘下生效（横屏 / 折叠屏展开 / 九宫格 / 分离键盘不支持单手模式）；已开启时横扫可换手位
    private func activateOneHandFromToolbarSwipe(_ mode: IMESettings.OneHandMode) {
        guard mode != .off, isViewLoaded else { return }
        guard !rootView.landscape, !rootView.unfolded, !input.isT9ModeActive,
              !rootView.splitCenterLayout else { return }
        ensureSettingsLoaded()
        feedback.keyDown()
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        guard settings.oneHandMode != mode else { return }
        settings.oneHandMode = mode
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        markAutoSyncDirty()
        panelNotice = "单手模式：\(mode.title)"
        render()
    }

    /// 当前姿态下实际生效的单手模式：仅竖屏整排全键盘启用；横屏、折叠屏展开、九宫格与分离键盘暂时关闭
    /// （设置本身保留，转回竖屏自动恢复）
    private func effectiveOneHandMode() -> IMESettings.OneHandMode {
        guard settings.oneHandActive(unfolded: rootView.unfolded,
                                     landscape: rootView.landscape,
                                     nineKey: input.isT9ModeActive) else { return .off }
        if rootView.splitCenterLayout { return .off }
        return settings.oneHandMode
    }

    private func hostDidBecomeActive() {
        guard isViewLoaded else { return }
        if currentDocumentID != nil, currentDocumentID != documentID {
            syncField(policy: appearSetupPending ? .deferAll : (isVisible ? .immediate : .deferAll))
        } else {
            // 下拉控制中心等回到同一个输入框：这次中断已经结束，之后从 A 直接点到 B 时仍要排除 A
            hostInterrupted = false
        }
        // 只有「键盘原本可见、经历过 willResignActive 且未重走 viewWillAppear」时才在这里补做设置与模型恢复；
        // 正常呼出滑入动画尾声迟到的 DidBecomeActive 不重复读盘或重置冷加载倒计时
        guard isVisible, !appearSetupPending, resignedWhileVisible else { return }
        resignedWhileVisible = false
        didRegisterWithCoordinator = true
        LocalModelCoordinator.shared.controllerWillAppear(ObjectIdentifier(self))
        reloadSettings()
        if !input.isComposing {
            input.keyboardWillAppear()
        }
        ensureEngineAndAI(deferColdLocalLoad: true)
        probePasteboardAndRefreshToolbar()
        render()
    }

    private func ensureEngineAndAI(deferColdLocalLoad: Bool = false) {
        ai.apply(settings, deferColdLocalLoad: deferColdLocalLoad)
        input.ensureEngine()
        if settings.aiMode != .off, input.isComposing {
            input.requestAIRefresh()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        appearStartedAt = KeyboardTrace.now
        appearSetupPending = true
        // 每次键盘唤起都重新抽一次「随机」角色（固定角色在解析时直接覆盖，不受影响）
        pendingCompanionRoll = true
        resignedWhileVisible = false
        let isWarm = input.engine != nil
        KeyboardTrace.event("appear.will",
                            "engine=\(isWarm ? "warm" : "cold") sinceSpawn=\(KeyboardTrace.sinceProcessSpawnMs)ms")
        #if DEBUG && targetEnvironment(simulator)
        if let marker = AppGroup.debugSimulateUnfoldedURL {
            simulatedUnfolded = FileManager.default.fileExists(atPath: marker.path)
        }
        #endif
        let landscape = traitCollection.verticalSizeClass == .compact
        let unfolded = isUnfoldedDisplay
        if unfolded && !isWarm {
            // 展开内屏首帧需按用户偏好决定采用两侧分离还是整排布局
            ensureSettingsLoaded()
        }
        rootView.landscape = landscape
        rootView.unfolded = unfolded
        rootView.updateHeight(landscape: landscape, unfolded: unfolded, width: view.bounds.width)
        setSettingsExpanded(false)
        if isWarm {
            // 热呼出（引擎已驻留，AppGroup 路径已缓存）：同步刷新设置与个人词库变更；
            // 暂存组合只在精确命中同一 documentID 时当场恢复（零宿主 XPC），跨输入框回退匹配留到首帧之后
            didRegisterWithCoordinator = true
            LocalModelCoordinator.shared.controllerWillAppear(ObjectIdentifier(self))
            reloadSettings()
            input.keyboardWillAppear()
            syncField(policy: .exactOnlyDeferFallback)
        } else {
            // 直板机与合盖外屏冷呼出（input.engine == nil, unfolded == false）：
            // 首帧前零 containermanagerd AppGroup XPC、零磁盘 stat / read、零引擎创建、零宿主 XPC，且只做单次键位构建
            syncField(policy: .deferAll)
        }
        KeyboardTrace.event("appear.willDone",
                            "\(KeyboardTrace.ms(since: appearStartedAt))ms sinceSpawn=\(KeyboardTrace.sinceProcessSpawnMs)ms")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isVisible = true
        syncMemoryTicker()
        startAutoSyncTimer()
        didRegisterWithCoordinator = true
        KeyboardTrace.event("appear.did",
                            "+\(KeyboardTrace.ms(since: appearStartedAt))ms sinceSpawn=\(KeyboardTrace.sinceProcessSpawnMs)ms")
        LocalModelCoordinator.shared.controllerWillAppear(ObjectIdentifier(self))

        if currentDocumentID != nil, currentDocumentID != documentID {
            syncField(policy: input.engine != nil ? .exactOnlyDeferFallback : .deferAll)
        }
        // 屏幕底边的系统手势会推迟最下一行键的 touchesBegan
        view.window?.gestureRecognizers?.forEach { $0.delaysTouchesBegan = false }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible else { return }
            self.appearSetupPending = false
            let settingsStart = KeyboardTrace.now
            self.ensureSettingsLoaded()
            self.rootView.setCompanionEnabled(self.settings.companionEnabled,
                                              coat: self.resolvedCompanionCoat())
            self.rootView.companionAppear()
            // 首帧之后、设置也读好之后再查剪贴板（冷启动路径上不查）：常见用法是先在别的应用里
            // 复制、再切回来打字，这里查一次，工具栏的「粘贴」键一呼出就在；放在设置之后是为了
            // 万一要重绘也按用户真实配置（`toolbarClipboard` 等）画，不用默认值闪一下
            self.probePasteboardAndRefreshToolbar(alwaysRender: true)
            self.startPasteboardTicker()
            let postureChanged = self.rootView.unfolded != self.isUnfoldedDisplay
            if postureChanged {
                self.rootView.unfolded = self.isUnfoldedDisplay
            }
            let settingsMs = KeyboardTrace.ms(since: settingsStart)
            if !self.input.isComposing {
                self.input.keyboardWillAppear()
            }
            self.restoreDeferredPendingCompositionIfNeeded()
            let engineStart = KeyboardTrace.now
            self.ensureEngineAndAI(deferColdLocalLoad: true)
            let engineMs = KeyboardTrace.ms(since: engineStart)
            if postureChanged
                || self.rootView.keyboard.config.nineKey != self.input.isT9ModeActive
                || self.rootView.unfoldedNineKey
                || self.settings.portraitIdleNextWordBar {
                self.render()
            }
            if self.pendingCompositions.mayHaveEntries {
                self.pendingCompositions.purgeExpired()
            }
            let loaderState = self.aiStorage?.localLoader.state ?? .idle
            KeyboardTrace.event(
                "appear.ready",
                "+\(KeyboardTrace.ms(since: self.appearStartedAt))ms settings=\(settingsMs)ms engine=\(engineMs)ms ai=\(self.settings.aiMode.rawValue) model=\(loaderState)"
            )
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let shown = "shownFor=\(KeyboardTrace.ms(since: appearStartedAt))ms"
        let report = input.takeLatencyReport()
        if let latency = report.summary {
            KeyboardTrace.event("disappear.will", "\(shown) \(latency)")
        } else {
            KeyboardTrace.event("disappear.will", shown)
        }
        if report.stats.hasActivity {
            KeyboardTrace.saveDiagnostics(
                report.stats.makeSnapshot(
                    lexiconKind: diagnosticsLexiconLabel,
                    aiRoute: diagnosticsAIRouteLabel
                )
            )
        }
        isVisible = false
        appearSetupPending = false
        resignedWhileVisible = false
        hostInterrupted = true
        // 状态行的 2 秒提示：撤掉定时器并复位，下次呼出键盘时提示能重新显示一轮
        statusNoticeHideWork?.cancel()
        statusNoticeHideWork = nil
        statusTextVisible = false
        lastShownStatus = nil
        lastStatusText = nil
        lastStatusWasOverride = false
        memoryTicker?.invalidate()
        memoryTicker = nil
        pasteboardTicker?.invalidate()
        pasteboardTicker = nil
        rootView.companionDisappear()
        stopAutoSyncTimer()
        voiceStorage?.cancel()
        rootView.keyboard.cancelActiveTouches()
        saveCurrentComposition()
        pendingDeferredRestore = nil
        documentID = nil
        hadActiveComposition = false
        input.resetComposition()
        aiStorage?.keyboardWillHide()
        if didRegisterWithCoordinator {
            LocalModelCoordinator.shared.controllerDidDisappear(ObjectIdentifier(self))
        }
        page = traits.startPage
        isSymbolPanelLocked = false
        setGridExpanded(false)
        setSettingsExpanded(false)
    }

    override func viewWillLayoutSubviews() {
        let landscape = traitCollection.verticalSizeClass == .compact
        let unfolded = isUnfoldedDisplay
        if unfolded && !hasLoadedSettings {
            ensureSettingsLoaded()
        }
        let nineKey = input.isT9ModeActive
        let unfoldedNineKey = unfolded && !landscape && nineKey
        // 横屏也支持分离键盘（Nova 行为）：展开内屏跟随 splitUnfoldedKeyboard，直板机横屏跟随 splitLandscapeKeyboard
        let split = !nineKey && settings.splitKeyboardActive(unfolded: unfolded, landscape: landscape)
        let splitCenterLayout = split && landscape
        rootView.landscape = landscape
        rootView.unfolded = unfolded
        rootView.splitCenterLayout = splitCenterLayout
        let screenBounds = view.window?.screen.bounds ?? UIScreen.main.bounds
        rootView.portraitWidth = min(screenBounds.width, screenBounds.height)
        rootView.updateHeight(landscape: landscape, unfolded: unfolded, width: view.bounds.width)
        if !rootView.keyboard.isConfigured
            || rootView.keyboard.config.showsGlobe != needsInputModeSwitchKey
            || rootView.keyboard.config.landscape != landscape
            || rootView.keyboard.config.split != split
            || rootView.keyboard.config.splitCenterLayout != splitCenterLayout
            || rootView.keyboard.config.nineKey != nineKey
            || rootView.unfoldedNineKey != unfoldedNineKey {
            render()
        }
        super.viewWillLayoutSubviews()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        if let ai = aiStorage {
            ai.didReceiveMemoryWarning()
        } else {
            LocalModelCoordinator.shared.handleUIKitMemoryWarning()
        }
        if voiceStorage?.isActive != true {
            voiceStorage?.releaseSession()
        }
        if isViewLoaded {
            rootView.releaseHiddenPanels()
        }
    }

    // MARK: - 输入框

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        guard isViewLoaded else { return }
        guard let newID = currentDocumentID else {
            // 宿主切后台、截图或输入框收起瞬间 documentIdentifier 可能短暂为 nil：先保存快照，不清空屏幕上的未完成输入
            // 此时不恢复组字：换输入框后把旧框全文写进新框是错的，只把标志作废
            remarkedSelectionText = nil
            hostInterrupted = true
            saveCurrentComposition()
            return
        }
        if newID != documentID || currentTraits() != traits {
            // 换了输入框：组字全选态作废，避免把旧框内容恢复到新框
            remarkedSelectionText = nil
            // 新输入框没有待回声的写入，计数清零，别吞掉新框里的真实变化
            pendingSelfWriteEchoes = 0
            // 换了输入框（或同一输入框在消失后重新获得焦点）：首帧前或异步收尾未完时不抢做磁盘/XPC
            let policy: RestorePolicy = (!isVisible || appearSetupPending) ? .deferAll : .immediate
            syncField(policy: policy)
            // 换了输入框：顺手看一眼剪贴板（在宿主里复制完直接点另一个输入框是最常见的用法）
            probePasteboardAndRefreshToolbar()
        } else if consumeSelfWriteEcho() {
            // 同一个输入框、而且刚才是键盘自己写的：正文变化是键盘造成的，
            // 上文副本与撤销日志都保持有效，这里只重画
            hostInterrupted = false
            render()
        } else {
            // 同一个输入框：组字全选后宿主若丢弃了 marked text，正文会被清空，这里把全文写回。
            // 键盘自己写文档会先清标志，故标志还在就说明变化来自宿主，不会误伤用户主动输入/删除。
            restoreRemarkedSelectionIfDiscarded()
            hostInterrupted = false
            input.hostTextDidChange()
            render()
        }
    }

    /// 键盘刚写过一次宿主文档：等着宿主回一次 `textDidChange` 回声
    private func noteSelfWriteToDocument() {
        pendingSelfWriteEchoes = min(pendingSelfWriteEchoes + 1, 8)
        selfWriteEchoDeadline = CFAbsoluteTimeGetCurrent() + 0.25
    }

    /// 这次 `textDidChange` 是不是刚才键盘自己写入的回声。是的话不当作「宿主改了正文」
    private func consumeSelfWriteEcho() -> Bool {
        guard pendingSelfWriteEchoes > 0,
              CFAbsoluteTimeGetCurrent() <= selfWriteEchoDeadline else {
            pendingSelfWriteEchoes = 0
            return false
        }
        pendingSelfWriteEchoes -= 1
        return true
    }

    /// 当前输入框的标识。头文件里写的是非可选的 UUID，但输入框正在消失时系统会给 nil，
    /// 直接读 textDocumentProxy.documentIdentifier 会在桥接成 UUID 时崩溃（2026-11-12 在模拟器里遇到：
    /// 点「收起键盘」后再点输入框，textDidChange 里读到 nil）。所以按 Objective-C 的方式读出可选值
    private var currentDocumentID: UUID? {
        let getter = #selector(getter: UITextDocumentProxy.documentIdentifier)
        guard let proxy = textDocumentProxy as? NSObject, proxy.responds(to: getter) else { return nil }
        return proxy.perform(getter)?.takeUnretainedValue() as? UUID
    }

    private func currentTraits() -> FieldTraits {
        let proxy = textDocumentProxy
        return FieldTraits(keyboardType: proxy.keyboardType ?? .default,
                           returnKeyType: proxy.returnKeyType ?? .default)
    }

    private func saveCurrentComposition() {
        guard let docID = documentID else { return }
        let currentIsT9 = settings.keyboardLayout == .nineKey
        if let snapshot = input.compositionSnapshot() {
            pendingCompositions.save(
                snapshot,
                for: docID,
                traits: traits,
                isT9: currentIsT9,
                contextBefore: input.context.text
            )
        } else if pendingDeferredRestore?.docID != docID {
            pendingCompositions.remove(for: docID, matchingIsT9: currentIsT9)
        }
    }

    private func restoreDeferredPendingCompositionIfNeeded() {
        guard let pending = pendingDeferredRestore else { return }
        pendingDeferredRestore = nil
        guard documentID == pending.docID,
              !input.isComposing,
              !traits.startsInEnglish,
              pendingCompositions.mayHaveEntries else { return }
        let snapshot = pendingCompositions.take(
            for: pending.docID,
            traits: traits,
            isT9: settings.keyboardLayout == .nineKey,
            contextBefore: textDocumentProxy.documentContextBeforeInput,
            excludingFallbackID: pending.excluded
        )
        if let snapshot, !snapshot.isEmpty {
            input.beginField(traits, restoring: snapshot)
        }
    }

    private func syncField(policy: RestorePolicy = .immediate) {
        voiceStorage?.cancel()
        pendingDeferredRestore = nil
        let previousDocID = documentID
        let wasInterrupted = hostInterrupted
        hostInterrupted = false
        saveCurrentComposition()

        let newTraits = currentTraits()
        let newID = currentDocumentID
        traits = newTraits
        // 先把 documentID 置空，避免 beginField 内部 resetComposition 触发 render 时误删即将接管的记录
        documentID = nil
        rootView.overrideUserInterfaceStyle = textDocumentProxy.keyboardAppearance == .dark ? .dark : .unspecified
        shift.reset()
        page = newTraits.startPage
        isSymbolPanelLocked = false
        switch newTraits.keyboardType {
        case .URL, .emailAddress:
            symbolCategory = .network
        case _ where newTraits.startsInEnglish:
            symbolCategory = .english
        default:
            symbolCategory = .common
        }
        setGridExpanded(false)
        setSettingsExpanded(false)
        let currentIsT9 = settings.keyboardLayout == .nineKey
        let snapshot: String?
        if let newID, !newTraits.startsInEnglish {
            // 同一屏幕直接从输入框 A 点到另一个同类型输入框 B 时（previousDocID 非空且未经过收起 / 失活），
            // 排除刚存下的 A，不把 A 的未完成拼音带到 B；等稍后点回 A 时再恢复
            let excluded = (!wasInterrupted && previousDocID != newID) ? previousDocID : nil
            switch policy {
            case .deferAll:
                // 冷启动首帧前：不访问磁盘（零 stat）、不访问宿主 XPC，留到 viewDidAppear 首帧之后按需检查恢复
                pendingDeferredRestore = (docID: newID, excluded: excluded)
                snapshot = nil
            case .exactOnlyDeferFallback:
                if pendingCompositions.hasExactEntry(for: newID, isT9: currentIsT9) {
                    snapshot = pendingCompositions.take(
                        for: newID,
                        traits: newTraits,
                        isT9: currentIsT9,
                        contextBefore: textDocumentProxy.documentContextBeforeInput,
                        excludingFallbackID: excluded
                    )
                } else if pendingCompositions.mayHaveEntries {
                    pendingDeferredRestore = (docID: newID, excluded: excluded)
                    snapshot = nil
                } else {
                    snapshot = nil
                }
            case .immediate:
                if pendingCompositions.mayHaveEntries {
                    snapshot = pendingCompositions.take(
                        for: newID,
                        traits: newTraits,
                        isT9: currentIsT9,
                        contextBefore: textDocumentProxy.documentContextBeforeInput,
                        excludingFallbackID: excluded
                    )
                } else {
                    snapshot = nil
                }
            }
        } else {
            snapshot = nil
        }
        input.beginField(newTraits, restoring: snapshot)
        documentID = newID
    }

    // MARK: - 刷新界面

    private func render() {
        guard isViewLoaded else { return }
        let composing = input.isComposing
        let chinese = input.isChineseMode
        let landscape = rootView.landscape
        let unfolded = rootView.unfolded
        let nineKey = input.isT9ModeActive
        let unfoldedNineKey = unfolded && !landscape && nineKey
        let split = !nineKey && settings.splitKeyboardActive(unfolded: unfolded, landscape: landscape)
        let splitCenterLayout = split && landscape

        let t9RailMode: T9SideRailView.Mode
        if !nineKey {
            t9RailMode = .empty
        } else if page == .numbers {
            t9RailMode = .punctuation(T9SideRailView.numericSymbols)
        } else if composing && !unfoldedNineKey {
            let syls = input.view.effectiveT9Syllables
            t9RailMode = syls.isEmpty ? .punctuation(T9SideRailView.chinesePunctuation) : .syllables(syls)
        } else {
            t9RailMode = .punctuation(T9SideRailView.chinesePunctuation)
        }

        rootView.unfoldedNineKey = unfoldedNineKey
        rootView.nineKeyRightHanded = settings.nineKeyRightHanded
        rootView.splitCenterLayout = splitCenterLayout
        // 横屏分离中心列常驻竖排候选，不再使用全屏展开网格，避免两个候选面同时存在
        if splitCenterLayout && (rootView.isGridExpanded || input.isGridExpanded) {
            setGridExpanded(false)
        }
        // 组合中途由直板展开为双区九宫格时，立即同步清除旧的候选网格展开状态，防止不可见的 isGridExpanded 持续拦截异步 AI 改选
        if unfoldedNineKey && (rootView.isGridExpanded || input.isGridExpanded) {
            setGridExpanded(false)
        }

        var config = KeyboardView.Config()
        config.page = page
        config.chineseMode = chinese
        config.shift = shift.mode
        config.returnTitle = traits.returnKeyTitle(isComposing: composing)
        config.returnProminent = traits.returnKeyIsProminent && !composing
        config.showsGlobe = needsInputModeSwitchKey
        config.landscape = landscape
        config.split = split
        config.splitCenterLayout = splitCenterLayout
        config.portraitWidth = rootView.portraitWidth > 0
            ? rootView.portraitWidth
            : min(UIScreen.main.bounds.width, UIScreen.main.bounds.height)
        config.nineKey = nineKey
        config.t9SideRailMode = t9RailMode
        config.isComposing = composing
        // 空格键三个角标：右上=输入方案（英文态显示「英文」），左上=模型短名，右下=内存读数（调试开关开时才显示）
        config.schemeBadge = chinese
            ? (hasLoadedSettings ? settings.shuangpin.badgeTitle : nil)
            : "英文"
        config.modelBadge = aiStorage?.activeModelBadge
        config.memoryBadge = showsMemoryUsage ? KeyboardMemory.badgeText : nil
        config.arcFanEnabled = settings.spaceArcFanEnabled
        config.arcFanActions = settings.spaceArcFanActions
        config.arcFanBackgroundPercent = settings.spaceArcFanBackgroundPercent
        config.letterSwipeMap = settings.letterSwipeMap.isEmpty ? nil : settings.letterSwipeMap
        config.keyPreviewEnabled = settings.keyPreview
        // 单手模式：竖屏整排全键盘下把键区与编码 / 候选条缩窄贴靠拇指侧，键帽字号同步略缩
        let oneHandActive = effectiveOneHandMode() != .off
        config.oneHand = oneHandActive
        rootView.keyboard.apply(config)

        // 候选样式由快捷设置切换：经典候选栏 / 星语整句词块行，两者同框不同时可见。
        // 星语样式始终渲染；「整条编码首选是原样英文」（`ios` → `iOS`）时不再退回经典候选栏，
        // 而是留在星语样式、由引擎把候选表补进备选池（见 `novaInlineAlternatives(for:)`）。
        let novaStyleOnScreen = isNovaStyleOnScreen
        rootView.setCandidateStyle(novaStyleOnScreen ? .nova : .classic)
        // 候选词 / 编码字号：下发到各候选视图，并按新字号重算顶部条与键盘高度
        rootView.setFontSizes(candidate: settings.candidateFontSize,
                              encoding: settings.syllableFontSize)
        // 候选概率显示开关：控制星语词块与备选是否显示置信度百分比
        rootView.setShowsCandidateProbability(settings.showCandidateProbability)
        rootView.setCompanionEnabled(settings.companionEnabled, coat: resolvedCompanionCoat())
        // 单手模式：竖屏整排全键盘下把键区与编码 / 候选条缩窄贴靠拇指侧，另一侧显示拇指托盘
        rootView.setOneHand(mode: oneHandActive ? settings.oneHandMode : .off,
                            widthPercent: settings.oneHandWidthPercent)

        rootView.isComposing = composing
        if composing {
            hadActiveComposition = true
            if rootView.isSettingsExpanded {
                setSettingsExpanded(false)
            }
            let pager = input.pager
            let novaStyleEnabled = novaStyleOnScreen
            // 整句星语模式下词块行承担整句展示，音节行右侧的灰色预览藏掉省空间
            rootView.strip.showsSentence = !novaStyleEnabled
            let composition = CompositionModel(view: input.view, display: settings.syllableDisplay)
            rootView.strip.show(composition, landscape: landscape, prominent: unfoldedNineKey)
            if splitCenterLayout {
                // 横屏分离中心列：左右键区之间竖排展示候选，顶部编码栏继续可点音节改字。
                // 星语样式在中间列直接列整句候选；点编码进入局部单字候选时同样把局部候选交给中间列，
                // 不再堆在横向词块行里（窄列放不下词块 + 备选）。
                let panel = rootView.centerCandidates
                panel.delegate = self
                rootView.novaOverlayIfLoaded?.close()
                rootView.novaVerticalStripIfLoaded?.close()
                novaShortAlternativesAutoOpened = false
                if novaStyleEnabled {
                    if input.view.activeSyllableIndex != nil {
                        novaStripMode = nil
                        // 局部候选只认引擎按当前点选音节算出的 focusSyllableCandidates。
                        // 不能为空时退回 pager.candidates（整句候选表）：那会出现点 uu 却显示 shui 的字。
                        let focusTexts = input.view.focusSyllableCandidates ?? []
                        novaLocalCandidateIndices = []
                        let localCandidates = focusTexts.map { text in
                            IMECandidate(text: text, preedit: "", consumedLen: 0, tag: "", aiBoosted: false)
                        }
                        panel.show(localCandidates, hasMore: false, landscape: landscape,
                                   preferredColumns: 2, compactHeight: true)
                    } else {
                        novaStripMode = nil
                        novaLocalCandidateIndices = []
                        panel.show(pager.candidates, hasMore: pager.hasMore, landscape: landscape,
                                   preferredColumns: 2, compactHeight: true)
                    }
                } else {
                    novaStripMode = nil
                    novaLocalCandidateIndices = []
                    panel.show(pager.candidates, hasMore: pager.hasMore, landscape: landscape,
                               preferredColumns: 2, compactHeight: true)
                }
            } else if !unfoldedNineKey {
                if novaStyleEnabled {
                    // 编码行与候选栏共用栅格、滚动联动，只绑一次
                    bindNovaScrollSyncIfNeeded()
                    // 星语整句词块行：候选 blocks 由引擎 candidateBlocks 提供，点词块展开备选浮层
                    let panel = rootView.novaBar
                    panel.delegate = self
                    let blocks = novaBlocks()
                    let alignment = NovaBlockAlignment(blocks: blocks,
                                                       syllableCount: composition.syllables.count)
                    let widths = rootView.strip.alignedChipWidths
                    if input.view.activeSyllableIndex != nil {
                        // 点音节改字：候选栏改画该音节的横向局部单字候选（保留编码栏可退格/追加），
                        // 不弹竖条备选，避免挡住编码编辑与按键区。
                        rootView.novaOverlayIfLoaded?.close()
                        rootView.novaVerticalStripIfLoaded?.close()
                        novaStripMode = nil
                        novaShortAlternativesAutoOpened = false
                        let focusTexts = input.view.focusSyllableCandidates ?? []
                        // 只画当前点选音节的局部候选；不要拿整句 pager 候选表兜底（会显示别的编码的字）。
                        novaLocalCandidateIndices = []
                        panel.showLocalCandidates(focusTexts, landscape: landscape)
                    } else {
                        novaStripMode = nil
                        rootView.novaVerticalStripIfLoaded?.close()
                        novaLocalCandidateIndices = []
                        // 短词单块、至少 1 个备选：备选内联显示在首选后面（数量按词长封顶），点一下直接上屏。
                        // 不再自动弹浮层——浮层会盖住编码行，导致无法接着打字。
                        let inlineAlts = novaInlineAlternatives(for: blocks)
                        panel.show(blocks, landscape: landscape, openedBlock: nil,
                                   alignment: alignment, syllableWidths: widths,
                                   inlineAlts: inlineAlts)
                        panel.highlightBlock(forSyllable: nil)
                    }
                } else {
                    let inlineAlts = pager.candidates.indices.map { inlineAlternatives(for: $0) }
                    rootView.bar.show(pager.candidates, alternatives: inlineAlts,
                                      hasMore: pager.hasMore, landscape: landscape)
                }
                if rootView.isGridExpanded {
                    rootView.grid.show(pager.candidates, hasMore: pager.hasMore, landscape: landscape)
                }
            }
        } else {
            if hadActiveComposition {
                hadActiveComposition = false
                rootView.companionCommit()
                if pendingDeferredRestore == nil, pendingCompositions.mayHaveEntries, let docID = documentID {
                    pendingCompositions.remove(for: docID, matchingIsT9: settings.keyboardLayout == .nineKey)
                }
            }
            setGridExpanded(false)
        }
        let mode = chinese ? (nineKey ? "九宫格" : "中文") : "英文"
        let notice: String? = lexiconNote ?? (aiNotice.isEmpty ? nil : aiNotice)
        let voiceActive = voiceStorage?.isActive == true && !composing
        // 状态行不再常驻显示「中文 / 英文」：只在状态变化时出现，2 秒后自动收起。
        // 语音 / 添加词条 / 触控板等临时态也按 2 秒消失；从临时态回到常态时直接收起，不补弹模式名。
        var status = notice.map { "\(mode) · \($0)" } ?? mode
        var statusIsOverride = false
        if let vNote = voiceNotice, !composing {
            status = vNote
            statusIsOverride = true
        }
        if rootView.isEditingUserWord && !composing {
            status = "添加词条"
            statusIsOverride = true
        }
        if rootView.keyboard.isTrackpadActive {
            status = "左右滑动移动光标"
            statusIsOverride = true
        }
        if voiceActive {
            status = "语音输入中"
            statusIsOverride = true
        }
        rootView.isVoiceActive = voiceActive
        // 语音面板占的也是按键区：开语音就把工具面板收掉（编辑中的常用语 / 词条一并作废）
        if voiceActive {
            endPhraseEditing()
            endUserWordEditing()
            if rootView.toolPanel != nil { rootView.toolPanel = nil }
        }
        if voiceActive, let vc = voiceStorage {
            let panel = rootView.voicePanel
            panel.apply(.init(
                phase: vc.phase,
                transcript: vc.transcript,
                landscape: landscape,
                asrMode: vc.activeASRMode,
                elapsedSeconds: vc.elapsedSeconds
            ))
            if let cap = vc.captureView, cap.superview !== panel.captureContainer {
                cap.removeFromSuperview()
                cap.frame = panel.captureContainer.bounds
                panel.captureContainer.addSubview(cap)
                rootView.layoutIfNeeded()
            }
        }
        let statusChanged = status != lastStatusText
        let cameFromOverride = lastStatusWasOverride
        lastStatusText = status
        lastStatusWasOverride = statusIsOverride
        if statusIsOverride {
            if statusChanged { showTransientStatus(status) }
        } else if statusChanged {
            if cameFromOverride {
                hideTransientStatus()
            } else {
                showTransientStatus(status)
            }
        }
        rootView.toolbar.setStatus(statusTextVisible ? status : "")
        refreshPasteboardAvailability()
        // 粘贴键独立于「工具栏显示剪贴板按钮」开关：关掉右侧的剪贴板/常用语等工具键后，
        // 只要系统剪贴板里有新复制的文字，左上角这颗一键粘贴仍然出现。
        rootView.toolbar.setPasteControl(
            visible: pasteboardHasText && !composing && !voiceActive)
        rootView.toolbar.setClipboardControl(
            visible: settings.toolbarClipboard && !composing && !voiceActive,
            active: rootView.toolPanel == .clipboard)
        rootView.toolbar.setPhraseControl(
            visible: settings.toolbarPhrase && !composing && !voiceActive,
            active: rootView.toolPanel == .phrase)
        rootView.toolbar.setVoiceControl(
            visible: settings.voiceInput && !composing && !rootView.isEditingPhrase
                && !rootView.isEditingUserWord,
            active: voiceActive)
        rootView.toolbar.setSettingsControl(visible: settings.toolbarQuickSettings)
        // 单手模式不再放工具栏按钮，改成在顶部工具栏横向滑动（约 2/3 宽度）触发：
        // 竖屏整排全键盘的空闲态才允许，横屏 / 展开 / 九宫格 / 组字 / 语音 / 编辑栏时关掉手势
        rootView.toolbar.setOneHandSwipeEnabled(
            !landscape && !unfolded && !nineKey && !composing && !voiceActive
                && !rootView.isEditingPhrase && !rootView.isEditingUserWord)
        // 展开内屏或横屏都提供分离键盘按钮：展开内屏配 Duo，直板机横屏一键切换整排/分离
        let unfoldedAccessory: IdleToolbarView.UnfoldedAccessory
        if nineKey {
            unfoldedAccessory = unfolded
                ? .nineKeyHandedness(rightHanded: settings.nineKeyRightHanded)
                : .hidden
        } else if unfolded || landscape {
            unfoldedAccessory = .splitKeyboard(isSplit: split)
        } else {
            unfoldedAccessory = .hidden
        }
        rootView.toolbar.setUnfoldedAccessory(unfoldedAccessory)
        let showSettings = !composing && !voiceActive && rootView.isSettingsExpanded
        rootView.toolbar.setPanelOpen(showSettings, notice: panelNotice)
        if showSettings {
            rootView.settingsPanel.apply(makeSettingsPanelState(landscape: landscape, isUnfolded: unfolded))
        }
        let showSymbols = page == .symbols
        rootView.isSymbolPanelVisible = showSymbols
        if showSymbols {
            rootView.symbolPanel.apply(.init(category: symbolCategory, isLocked: isSymbolPanelLocked, landscape: landscape))
        }
        if unfoldedNineKey && !showSettings && !showSymbols && !voiceActive {
            rootView.toolbar.setIdlePredictions([])
            if composing {
                rootView.t9CandidatePanel.apply(
                    .composing(
                        candidates: input.pager.candidates,
                        hasMore: input.pager.hasMore,
                        syllables: input.view.effectiveT9Syllables
                    ),
                    landscape: landscape
                )
            } else {
                input.refreshIdlePredictions()
                rootView.t9CandidatePanel.apply(.idle(words: input.idlePredictions), landscape: landscape)
            }
        } else {
            let showPortraitIdlePredictions = settings.portraitIdleNextWordBar
                && !composing
                && !voiceActive
                && !showSettings
                && !showSymbols
                && chinese
                && !rootView.keyboard.isTrackpadActive
                && voiceNotice == nil
                && lexiconNote == nil
            if showPortraitIdlePredictions {
                input.refreshIdlePredictions(limit: 16)
                rootView.toolbar.setIdlePredictions(input.idlePredictions)
            } else {
                rootView.toolbar.setIdlePredictions([])
            }
        }
    }

    /// 还没有完整词库时，状态栏提示去 App 里下载（比 AI 选词的状态要紧）
    private var lexiconNote: String? {
        // 引擎根本没建起来（ABI 版本不符、词库打不开、内存不够…）：这时什么都打不了，
        // 只剩英文直通。必须把原因显示出来，否则现场表现只是「变成英文键盘」。
        if let failure = EngineFactory.lastFailure {
            // 状态栏一行放不下整段原因，保留开头即可辨认；完整原因在诊断页与 trace 日志里
            return failure.count > 30 ? String(failure.prefix(30)) + "…" : failure
        }
        guard input.engine != nil else { return nil }
        switch input.engineLexicon {
        case .downloaded, .bundledFull: return nil
        case .fallback: return "基础词库，打开 AI 拼音 App 下载完整词库"
        case nil: return "还没有中文词库，打开 AI 拼音 App 下载"
        }
    }

    private var diagnosticsLexiconLabel: String {
        if let failure = EngineFactory.lastFailure {
            return "未加载（\(failure)）"
        }
        switch input.engineLexicon {
        case .downloaded: return "完整词库（已下载）"
        case .bundledFull: return "完整词库（内置）"
        case .fallback: return "基础词库"
        case nil: return "未加载"
        }
    }

    private var diagnosticsAIRouteLabel: String {
        switch settings.aiMode {
        case .off:
            return "仅规则"
        case .apple:
            if aiStorage?.chooser.knownAvailability == true {
                return "Apple 智能"
            }
            return aiStatus.isEmpty ? "Apple 智能" : aiStatus
        case .local:
            let model = ModelCatalog.find(settings.localModelID) ?? ModelCatalog.all.first(where: \.isDownloaded)
            if let model, model.isDownloaded {
                return "本地模型（\(model.title)）"
            }
            return "本地模型（未下载）"
        case .nova:
            let model = NovaModel.resolved(preferenceID: settings.novaModelID)
            return "星语 Nova（\(model.shortTitle)）"
        }
    }

    /// 内存读数每秒都在变，而 render() 只在按键/切态时跑：开着显示时单独挂一个 1 秒定时器，
    /// 只换空格键右下角那个角标（不整盘重配键面，也不碰工具栏状态行）。
    /// 用 .common 模式，手指按在候选上滚动时也照常刷新。
    private func syncMemoryTicker() {
        memoryTicker?.invalidate()
        memoryTicker = nil
        guard showsMemoryUsage else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.showsMemoryUsage else { return }
            self.rootView.keyboard.setMemoryBadge(KeyboardMemory.badgeText)
        }
        RunLoop.main.add(timer, forMode: .common)
        memoryTicker = timer
    }

    /// 展开 / 收起候选网格。InputController 要知道：网格开着时到达的 AI 结果先压着，收起后再刷新
    private func setGridExpanded(_ expanded: Bool) {
        rootView.isGridExpanded = expanded
        input.isGridExpanded = expanded
    }

    private func setSettingsExpanded(_ expanded: Bool) {
        panelNotice = nil
        settingsOpenGeneration &+= 1
        if expanded && !rootView.isSettingsExpanded {
            settingsOpenedAt = CACurrentMediaTime()
            rootView.settingsPanel.setLinksInteractive(false)
            rootView.settingsPanel.resetToGrid()
            let generation = settingsOpenGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.panelTouchLockout) { [weak self] in
                guard let self,
                      self.settingsOpenGeneration == generation,
                      self.rootView.isSettingsExpanded else { return }
                self.rootView.settingsPanel.setLinksInteractive(true)
            }
        } else if !expanded {
            rootView.settingsPanelIfLoaded?.resetToGrid()
            rootView.settingsPanelIfLoaded?.setLinksInteractive(false)
        }
        rootView.isSettingsExpanded = expanded
    }

    private func makeSettingsPanelState(landscape: Bool, isUnfolded: Bool) -> QuickSettingsPanelView.State {
        let downloaded = ModelCatalog.all.filter(\.isDownloaded)
        let selected = ModelCatalog.find(settings.localModelID)
        let active = (selected?.isDownloaded == true) ? selected : downloaded.first
        let subtitle: String
        if let model = active {
            let shortTitle = model.title.replacingOccurrences(of: "通义", with: "")
            subtitle = downloaded.count > 1 && settings.aiMode == .local
                ? "\(shortTitle) · 切换"
                : shortTitle
        } else {
            subtitle = "去 App 下载"
        }
        // `.local` / `.off` 模式下尚未探测过 Apple 智能可用性时，绝不在主线程同步访问 `chooser.isAvailable`（会触发 0.6–1.5s 跨进程 XPC 阻塞），
        // 先用缓存值绘制面板并在后台探测后自动刷新
        let appleAvailable: Bool
        if let known = ai.chooser.knownAvailability {
            appleAvailable = known
        } else {
            appleAvailable = false
            ai.probeAppleAvailabilityIfNeeded { [weak self] in
                guard let self, self.rootView.isSettingsExpanded else { return }
                self.render()
            }
        }
        return QuickSettingsPanelView.State(
            settings: settings,
            hasFullAccess: effectiveHasFullAccess,
            appleAvailable: appleAvailable,
            localModelSubtitle: subtitle,
            hasDownloadedLocalModel: active != nil,
            landscape: landscape,
            isUnfolded: isUnfolded,
            showsMemoryUsage: showsMemoryUsage
        )
    }

    private func pickCandidate(at index: Int) {
        // 界面先收起，InputController 等选完词再知道：收起会放出压着的 AI 刷新，不能抢在选词之前改掉下标
        rootView.isGridExpanded = false
        input.selectCandidate(at: index)
        input.isGridExpanded = false
    }
}

// MARK: - 按键

extension KeyboardViewController: KeyboardViewDelegate {
    func keyboardView(_ keyboardView: KeyboardView, didTrigger action: KeyAction) {
        ensureSettingsLoaded()
        // 同步数据页面：按键用于输入网址 / 账号 / 密码，复制/剪切/粘贴/全选作用于同步页输入框，其余动作屏蔽
        if rootView.isSyncConfigMode {
            let panel = rootView.syncConfig
            switch action {
            case .selectAll:
                handleSyncEditAction(.selectAll)
                return
            case .copy:
                handleSyncEditAction(.copy)
                return
            case .cut:
                handleSyncEditAction(.cut)
                return
            case .paste:
                handleSyncEditAction(.paste)
                return
            default:
                break
            }
            guard panel.activeField != nil else { return }
            feedback.keyDown()
            switch action {
            case .letter(let c):
                let letter = shift.isUppercase ? String(c).uppercased() : String(c)
                shift.didTypeLetter()
                panel.insertText(letter)
            case .symbol(let s), .literal(let s):
                panel.insertText(s)
            case .space:
                panel.insertText(" ")
            case .backspace:
                panel.deleteBackward()
            case .shift:
                shift.tap(at: CACurrentMediaTime())
                render()
            case .page(let newPage):
                page = newPage
                shift.reset()
                render()
            case .returnKey:
                panel.commitField()
            default:
                break
            }
            return
        }
        // 字母滑动设置模式：键盘只作「选字母」用，其余输入动作一律屏蔽，
        // 避免配置过程中误上屏 / 误触发模型加载；面板本身的按钮由面板自己处理。
        if rootView.isLetterSwipeConfigMode {
            let config = rootView.letterSwipeConfig
            if config.isCustomInputActive {
                feedback.keyDown()
                switch action {
                case .letter(let c):
                    config.insertCustomText(String(c))
                case .symbol(let s), .literal(let s):
                    config.insertCustomText(s)
                case .backspace:
                    config.deleteCustomBackward()
                case .page(let newPage):
                    // 自定义字符允许切到数字/符号页去取符号
                    page = newPage
                    shift.reset()
                    render()
                case .returnKey:
                    config.commitCustomInput()
                default:
                    break
                }
                return
            }
            if case .letter(let c) = action {
                feedback.keyDown()
                config.selectLetter(String(c))
            }
            return
        }
        switch action {
        case .letter(let c):
            restoreDeferredPendingCompositionIfNeeded()
            if isVisible { aiStorage?.restoreLocalModelIfYielded() }
            let letter = shift.isUppercase ? Character(c.uppercased()) : c
            shift.didTypeLetter()
            input.typeLetter(letter)
        case .t9Key(let digit, _):
            restoreDeferredPendingCompositionIfNeeded()
            if isVisible { aiStorage?.restoreLocalModelIfYielded() }
            input.typeT9Key(digit)
        case .t9Separator:
            if input.isComposing {
                input.typeT9Key("'")
            } else {
                page = .symbols
                shift.reset()
                render()
            }
        case .t9Clear:
            input.clearComposition()
        case .symbol(let s):
            input.typeSymbol(s)
        case .literal(let s):
            input.typeLiteral(s)
        case .shift:
            shift.tap(at: CACurrentMediaTime())
            rootView.companionTurn()
            render()
        case .backspace:
            input.backspace()
            if isLongPressDeleting {
                longPressDeleteCount += 1
                rootView.companionRepeatDelete(count: longPressDeleteCount)
            } else {
                rootView.companionDelete()
            }
        case .space:
            input.space()
        case .returnKey:
            input.returnKey()
        case .toggleLanguage:
            input.toggleLanguage()
            rootView.companionTurn()
        case .page(let newPage):
            page = newPage
            shift.reset()
            render()
        case .globe:
            break
        case .newline:
            input.insertNewline()
            render()
        case .commitFirstCandidate:
            if !input.pager.candidates.isEmpty { pickCandidate(at: 0) }
        case .clearComposition:
            if input.clearComposition() { feedback.deleteStep() }
            render()
        case .paste:
            pasteFromPasteboard()
        case .selectAll:
            selectAllDocumentText()
        case .copy:
            copySelection(cutting: false)
        case .cut:
            copySelection(cutting: true)
        case .voiceInput:
            // 复用工具栏的语音开关
            rootView.toolbar.onToggleVoice?()
        case .quickSettings:
            setSettingsExpanded(!rootView.isSettingsExpanded)
            // 和工具栏齿轮入口走同一条刷新：扇形菜单是转发到这里来的，
            // 少了 render() 面板就停在旧状态（默认 apple），跟工具栏进来的信息不一致。
            render()
        case .phrases:
            toggleToolPanel(.phrase)
        case .clipboard:
            toggleToolPanel(.clipboard)
        case .cycleInputScheme:
            cycleInputScheme()
        case .toggleKeyboardLayout:
            let next: IMESettings.KeyboardLayoutMode = settings.keyboardLayout == .qwerty ? .nineKey : .qwerty
            applyKeyboardLayout(next)
        case .cycleAIMode:
            let order: [IMESettings.AIMode] = [.apple, .local, .nova, .off]
            let idx = order.firstIndex(of: settings.aiMode) ?? 0
            applyAIMode(order[(idx + 1) % order.count])
        case .cycleCandidateStyle:
            cycleCandidateStyle()
        case .restartModel:
            restartNovaShortcut()
        case .cycleNovaTreeCap:
            cycleNovaTreeCap()
        case .toggleSyllableDisplay:
            toggleSyllableDisplayShortcut()
        case .addUserWord:
            startUserWordEditing(fromSettings: false)
        case .manageUserWords:
            toggleToolPanel(.userWords)
        case .letterSwipeSettings:
            enterLetterSwipeConfigMode()
        case .openAppSettings:
            openAppSettingsFromShortcut()
        case .clearMemory:
            clearMemoryFromShortcut()
        case .toggleQuickSetting(let item):
            toggleQuickSetting(item)
        }
    }

    // MARK: - 快捷设置动作的共享实现（面板与上下滑 / 扇形菜单共用）

    private func applyAIMode(_ mode: IMESettings.AIMode) {
        panelNotice = nil
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        switch mode {
        case .local:
            let downloaded = ModelCatalog.all.filter(\.isDownloaded)
            guard !downloaded.isEmpty else {
                panelNotice = "尚未下载本地模型，请从主屏幕打开「AI 拼音」下载"
                render()
                return
            }
            if settings.aiMode == .local,
               downloaded.count > 1,
               let currentIdx = downloaded.firstIndex(where: { $0.id == settings.localModelID }) {
                let next = downloaded[(currentIdx + 1) % downloaded.count]
                settings.localModelID = next.id
                panelNotice = "已切换为\(next.title)"
            } else if ModelCatalog.find(settings.localModelID)?.isDownloaded != true {
                settings.localModelID = downloaded[0].id
            }
            settings.aiMode = .local
        case .apple:
            settings.aiMode = .apple
            if ai.chooser.knownAvailability == false {
                panelNotice = "当前设备或系统设置未启用 Apple 智能"
            }
        case .nova:
            guard NovaModel.resolved(preferenceID: settings.novaModelID).isReady else {
                panelNotice = "当前构建未内置可用的星语 Nova 模型"
                render()
                return
            }
            if settings.aiMode == .nova {
                let available = NovaModel.all.filter(\.isReady)
                if available.count > 1 {
                    let current = NovaModel.resolved(preferenceID: settings.novaModelID)
                    let idx = available.firstIndex(where: { $0.id == current.id }) ?? 0
                    settings.novaModelID = available[(idx + 1) % available.count].id
                }
            }
            settings.aiMode = .nova
        case .off:
            settings.aiMode = .off
        }
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        input.apply(settings)
        input.ensureEngine()
        ai.apply(settings)
        render()
    }

    private func applyKeyboardLayout(_ layout: IMESettings.KeyboardLayoutMode) {
        panelNotice = nil
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        guard settings.keyboardLayout != layout else { return }
        settings.keyboardLayout = layout
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        input.apply(settings)
        if layout == .nineKey && !traits.startsInEnglish && !input.isChineseMode {
            input.toggleLanguage()
        }
        page = .letters
        shift.reset()
        panelNotice = layout == .nineKey ? "已切换为九宫格拼音" : "已切换为 26 键全键盘"
        render()
    }

    /// 把设置里的小伙伴偏好解析成实际角色：
    /// - 固定角色：直接用它；
    /// - `.random`：本次唤起（`pendingCompanionRoll`）抽一只，且尽量避开当前这只；同一显示周期内每次 render 返回同一只。
    /// 设置还没加载时不动 pending，避免冷启动首帧用默认值误消费掉随机机会。
    private func resolvedCompanionCoat() -> IMESettings.CompanionCoat {
        guard hasLoadedSettings else { return activeCompanionCoat }
        let configured = settings.companionCoat
        if configured != .random {
            activeCompanionCoat = configured
            pendingCompanionRoll = false
        } else if pendingCompanionRoll {
            activeCompanionCoat = IMESettings.CompanionCoat.random(excluding: activeCompanionCoat)
            pendingCompanionRoll = false
        }
        return activeCompanionCoat
    }

    /// 快捷设置「小伙伴角色」子页面里选中角色 / 随机：落盘并立即刷新键盘显示。
    /// 选「随机」时当场先抽一只；之后每次重新唤起键盘还会再抽（且避开当前这只）。
    private func applyCompanionCoat(_ coat: IMESettings.CompanionCoat) {
        panelNotice = nil
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        settings.companionCoat = coat
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        markAutoSyncDirty()
        pendingCompanionRoll = false
        if coat == .random {
            activeCompanionCoat = IMESettings.CompanionCoat.random(excluding: activeCompanionCoat)
            panelNotice = "小伙伴：随机（本次 \(activeCompanionCoat.title)）"
        } else {
            activeCompanionCoat = coat
            panelNotice = "小伙伴：\(coat.title)"
        }
        render()
    }

    /// 快捷设置「输入方案」子页面选中方案后落盘并热应用（不重建键盘、不退出宿主 App）。
    /// 也负责记住「上次用的双拼」，工具栏那个一键切换动作（全拼 ↔ 上次双拼）还靠它。
    private func applyShuangpin(_ scheme: IMESettings.ShuangpinScheme) {
        panelNotice = nil
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        guard settings.shuangpin != scheme else { return }
        let previous = settings.shuangpin
        settings.shuangpin = scheme
        if scheme != .none {
            settings.lastShuangpin = scheme
        } else if previous != .none {
            settings.lastShuangpin = previous
        }
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        input.resetComposition()
        input.apply(settings)
        input.ensureEngine()
        panelNotice = "输入方案：\(scheme.title)"
        render()
    }

    /// 工具栏动作 / 手势里的一键切换：在「全拼 ↔ 上次选过的双拼」之间来回切。
    /// 要选具体方案请进快捷设置的「输入方案」子页面（九种方案逐个轮换没法用）。
    private func cycleInputScheme() {
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        let scheme: IMESettings.ShuangpinScheme
        if settings.shuangpin == .none {
            scheme = settings.lastShuangpin == .none ? .xiaohe : settings.lastShuangpin
        } else {
            scheme = .none
        }
        applyShuangpin(scheme)
    }

    private func cycleCandidateStyle() {
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        settings.candidateStyle = settings.candidateStyle == .nova ? .classic : .nova
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        // 候选样式同时决定引擎的候选栏模式（星语 = 整句面板），必须下发给引擎：
        // 不 apply 的话切到星语后引擎仍在传统模式、内联池恒空，备选还是旧的同音字。
        input.apply(settings)
        panelNotice = "候选样式：\(settings.candidateStyle.title)"
        render()
    }

    private func restartNovaShortcut() {
        panelNotice = nil
        guard ai.restartNova() else {
            panelNotice = "只有星语 Nova 模式需要重启模型"
            render()
            return
        }
        panelNotice = "正在重启星语 Nova 模型…"
        render()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.panelNotice == "正在重启星语 Nova 模型…" else { return }
            self.panelNotice = nil
            self.render()
        }
    }

    private func cycleNovaTreeCap() {
        panelNotice = nil
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        guard settings.aiMode == .nova else {
            panelNotice = "只有星语 Nova 模式需要调树容量"
            render()
            return
        }
        let tiers = IMESettings.NovaTreeCap.allCases
        let current = tiers.firstIndex(of: settings.novaTreeCap) ?? 0
        let next = tiers[(current + 1) % tiers.count]
        settings.novaTreeCap = next
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        input.apply(settings)
        input.ensureEngine()
        ai.apply(settings)
        panelNotice = "树容量 \(next.rawValue)，正在重载模型…"
        render()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.panelNotice == "树容量 \(next.rawValue)，正在重载模型…" else { return }
            self.panelNotice = nil
            self.render()
        }
    }

    private func toggleSyllableDisplayShortcut() {
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        guard settings.shuangpin != .none else {
            panelNotice = "全拼不需要切换音节编码"
            render()
            return
        }
        settings.syllableDisplay = settings.syllableDisplay == .pinyin ? .keys : .pinyin
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        panelNotice = settings.syllableDisplay == .pinyin ? "音节栏：拼音编码" : "音节栏：输入编码"
        render()
    }

    private func openAppSettingsFromShortcut() {
        panelNotice = nil
        guard hasFullAccess else {
            panelNotice = "跳转需开启「允许完全访问」，请从主屏幕打开 AI 拼音"
            render()
            return
        }
        let url = URL(string: "aipinyin://settings")!
        guard let context = extensionContext else {
            panelNotice = "当前宿主不允许跳转 App"
            render()
            return
        }
        context.open(url, completionHandler: nil)
        render()
    }

    private func clearMemoryFromShortcut() {
        let now = CACurrentMediaTime()
        if clearMemoryActionArmedAt == 0 || now - clearMemoryActionArmedAt > 3 {
            clearMemoryActionArmedAt = now
            panelNotice = "再滑一次确认清空个人记忆"
            render()
            return
        }
        clearMemoryActionArmedAt = 0
        input.clearUserMemory()
        panelNotice = "已清空个人记忆（系统词库不受影响）"
        render()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.panelNotice == "已清空个人记忆（系统词库不受影响）" else { return }
            self.panelNotice = nil
            self.render()
        }
    }

    private func enterLetterSwipeConfigMode() {
        panelNotice = nil
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        if input.isComposing { _ = input.clearComposition() }
        setSettingsExpanded(false)
        page = .letters
        shift.reset()
        rootView.isLetterSwipeConfigMode = true
        rootView.letterSwipeConfig.configure(map: settings.letterSwipeMap, letter: "q")
        render()
    }


    // MARK: - 工具面板（剪贴板 / 常用语）

    private func toggleToolPanel(_ panel: KeyboardToolPanel) {
        setSettingsExpanded(false)
        if rootView.toolPanel == panel {
            rootView.toolPanel = nil
            render()
            return
        }
        rootView.toolPanel = panel
        switch panel {
        case .clipboard:
            refreshClipboardPanel()
            triggerSyncOnPanelOpen()
        case .phrase:
            refreshPhrasePanel()
            triggerSyncOnPanelOpen()
        case .userWords:
            refreshUserWordPanel()
        }
        render()
    }

    /// 打开面板时读一次系统剪贴板（iOS 不允许键盘后台监听，读一次弹一次「允许粘贴」）
    private func refreshClipboardPanel() {
        var hint: String?
        let ingest = clipboardStore.ingestPasteboard()
        if ingest == .read { markAutoSyncDirty() }
        if ingest == .empty {
            hint = "剪贴板里没有文字\n若刚才点了「不允许粘贴」，重新打开面板再允许一次"
        }
        rootView.clipboardPanel.apply(.init(
            entries: clipboardStore.entries,
            landscape: rootView.landscape,
            hint: hint
        ))
    }

    private func refreshPhrasePanel() {
        rootView.phrasePanel.apply(.init(
            phrases: PhraseStore.loadForKeyboard(overrideURL: EngineFactory.phrasesOverrideURL),
            landscape: rootView.landscape
        ))
    }

    /// 面板里点了一条文字：原样上屏（不走标点全半角转换）
    private func insertPanelText(_ text: String) {
        guard !text.isEmpty else { return }
        input.typeLiteral(text)
        render()
        rootView.companionPaste()
    }

    // MARK: - 工具栏「粘贴」键

    /// 刷新「剪贴板里有没有可粘贴的文字」。
    ///
    /// `UIPasteboard.general.hasStrings` 只回答有没有，不读出内容，也就不会弹系统的
    /// 「允许粘贴」；本方法自己**不触发重绘**——它只在 `render()` 里被调用，紧接着的
    /// `setPasteControl` 就会读到新值。冷启动首帧前（`appearSetupPending`）与键盘不可见时
    /// 一律不查，免得在首帧路径上多一次跨进程调用。
    private func refreshPasteboardAvailability(force: Bool = false) {
        guard isViewLoaded, isVisible, !appearSetupPending else { return }
        let now = CACurrentMediaTime()
        if !force, now - pasteboardProbeAt < Self.pasteboardProbeInterval { return }
        pasteboardProbeAt = now
        let pasteboard = UIPasteboard.general
        // 同一份内容刚被用户点「粘贴」消费过：即使 hasStrings 仍为真也不再显示按钮，
        // 直到用户重新复制（changeCount 变化）才重新出现。
        pasteboardHasText = pasteboard.hasStrings
            && pasteboard.changeCount != pasteboardConsumedChangeCount
    }

    /// 键盘可见期间轻量轮询系统剪贴板有没有文字。
    /// 宿主里复制时系统不保证把 UIPasteboard.changedNotification 跨进程送到键盘扩展，
    /// 键盘一直显示也没有呼出 / 回前台事件；只靠通知会漏掉，粘贴键就一直不出现。
    private func startPasteboardTicker() {
        pasteboardTicker?.invalidate()
        let timer = Timer(timeInterval: Self.pasteboardPollInterval, repeats: true) { [weak self] _ in
            guard let self, self.isVisible, !self.appearSetupPending else { return }
            self.probePasteboardAndRefreshToolbar()
        }
        RunLoop.main.add(timer, forMode: .common)
        pasteboardTicker = timer
    }

    /// 强制查一次剪贴板，值变了才重绘工具栏；`alwaysRender` 用于键盘重新呼出时
    /// 兜底刷新可能残留的旧显隐状态（例如上次隐藏前正在组字，粘贴键被 render 藏起过）。
    /// 只在「键盘呼出、回到前台、系统剪贴板发生变化、可见期轮询」这些时点调用，击键路径不走这里。
    private func probePasteboardAndRefreshToolbar(alwaysRender: Bool = false) {
        let before = pasteboardHasText
        refreshPasteboardAvailability(force: true)
        guard (pasteboardHasText != before || alwaysRender), isViewLoaded else { return }
        render()
    }

    /// 工具栏左上角的「粘贴」键：把系统剪贴板里的内容原样上屏。
    ///
    /// 和剪贴板面板里点一条记录的落点完全一样（`insertPanelText`，会先把正在打的字上屏）。
    /// 这里才是真正读剪贴板内容的地方，iOS 可能因此弹一次「允许粘贴」——系统行为，绕不过去；
    /// 读到的内容同时记进历史，并存下 `changeCount`，紧接着打开面板不会再弹第二次。
    private func pasteFromSystemClipboard() {
        let pasteboard = UIPasteboard.general
        guard let text = pasteboard.string, !text.isEmpty else {
            // 读不到不代表剪贴板空了（未开完全访问 / 系统未返回字符串）。不要把
            // pasteboardHasText 置 false：否则 0.5 秒轮询看到 hasStrings 为真又会把键显示出来，
            // 点一次藏一下、再冒出来，来回闪。是否还有内容交给下一次探测按 hasStrings 判定。
            showTransientNotice(
                effectiveHasFullAccess
                    ? "没读到剪贴板里的文字，重新复制一次再点"
                    : "请在系统键盘设置里开启「允许完全访问」")
            return
        }
        // 先记下这次消费的剪贴板版本：点完粘贴按钮立刻收起，同一份内容不再被轮询重新显示。
        pasteboardConsumedChangeCount = pasteboard.changeCount
        if clipboardStore.recordUserPaste(text) { markAutoSyncDirty() }
        pasteboardHasText = false
        insertPanelText(text)
        showTransientNotice("已粘贴 \(text.count) 个字")
    }

    // MARK: - 划动动作：全选 / 复制 / 剪切 / 粘贴

    /// 复制或剪切输入框里选中的内容。
    /// 宿主给不出选区时，用「全选」记下的全文顶替——用前先比对正文还是不是缓存那一份，改过就不算数。
    /// 组字中不剪切，先把字选上屏。
    private func copySelection(cutting: Bool) {
        let selected = input.selectedText ?? ""
        let buffered = fullSelectionBuffer == documentTextAroundCursor() ? (fullSelectionBuffer ?? "") : ""
        let target = selected.isEmpty ? buffered : selected
        guard !target.isEmpty else {
            showTransientNotice("先在输入框里选中要\(cutting ? "剪切" : "复制")的文字，或先划「全选」")
            return
        }
        guard effectiveHasFullAccess else {
            showTransientNotice("请在系统键盘设置里开启「允许完全访问」")
            return
        }
        if cutting, input.isComposing {
            showTransientNotice("组字时不能剪切，先把字选上屏")
            return
        }
        UIPasteboard.general.string = target
        // 刚写进剪贴板：工具栏左上角的「粘贴」键立刻可用（不必等下一次探测）
        pasteboardHasText = true
        if cutting {
            // 有真选区时 deleteBackward 删的就是选区；走全选缓存时选区为空，得删整段
            if selected.isEmpty {
                guard deleteWholeDocument() else {
                    showTransientNotice("整段没删干净，文字已放进剪贴板")
                    return
                }
            } else {
                input.output?.deleteBackward()
            }
            input.hostTextDidChange()
            fullSelectionBuffer = nil
        }
        // 剪切动了正文，组字全选态结束；否则随后的 textDidChange 会把刚删掉的内容误当丢弃恢复回来
        if cutting { remarkedSelectionText = nil }
        feedback.keyDown()
        showTransientNotice(cutting ? "已剪切" : "已复制 \(target.count) 个字")
        render()
    }

    /// 全选输入框里的文字。`UITextDocumentProxy` 没有设置选区的公开接口，按四档走，哪档真成了就停：
    /// 1. 代理对象实际实现了 UITextInput 时直接写选区；2. 转发宿主的 selectAll: 编辑动作；
    /// 3. 短文本且光标在末尾时做组字重绘，让宿主画出高亮；4. 都不成时只把全文记进缓存，让紧接的复制/剪切仍能工作。
    private func selectAllDocumentText() {
        // 预编辑是自绘的、不进宿主正文，先落地才选得到正在打的这段字
        if input.commitCompositionIfNeeded() { render() }
        let text = documentTextAroundCursor()
        guard !text.isEmpty else {
            fullSelectionBuffer = nil
            showTransientNotice("输入框里没有可全选的文字")
            return
        }
        if selectWholeDocumentViaTextInput() { return }
        if forwardSelectAllAction() { return }
        fullSelectionBuffer = text
        if remarkDocumentAsSelection(text) { return }
        feedback.keyDown()
        showTransientNotice("已选中全文 \(text.count) 字，可接着划「复制」或「剪切」")
    }

    /// 光标前后的整段文字。宿主只给插入点附近的上下文，长文可能被截断，这里拿到的是「能看到的全部」。
    private func documentTextAroundCursor() -> String {
        (textDocumentProxy.documentContextBeforeInput ?? "")
            + (textDocumentProxy.selectedText ?? "")
            + (textDocumentProxy.documentContextAfterInput ?? "")
    }

    /// 部分编辑器把代理对象做成真的 UITextInput（iOS 18 的富文本那一层），这时可以像普通输入框一样写选区。
    /// 写完读一次 selectedText 验证，读不回来就当没选上，不假装成功。
    private func selectWholeDocumentViaTextInput() -> Bool {
        guard let input = textDocumentProxy as? UITextInput,
              input.responds(to: NSSelectorFromString("setSelectedTextRange:")),
              let range = input.textRange(from: input.beginningOfDocument, to: input.endOfDocument),
              !range.isEmpty else { return false }
        input.selectedTextRange = range
        guard !(textDocumentProxy.selectedText ?? "").isEmpty else { return false }
        feedback.keyDown()
        UIAccessibility.post(notification: .announcement,
                             argument: "已全选 \((textDocumentProxy.selectedText ?? "").count) 个字")
        return true
    }

    /// 把宿主的 selectAll: 标准编辑动作转过去。多数 App 不实现。转完读一次 selectedText 确认。
    private func forwardSelectAllAction() -> Bool {
        let selector = #selector(UIResponderStandardEditActions.selectAll(_:))
        if let object = textDocumentProxy as? NSObject, object.responds(to: selector) {
            _ = object.perform(selector, with: nil)
            if !(textDocumentProxy.selectedText ?? "").isEmpty {
                feedback.keyDown()
                return true
            }
        }
        if let responder = textDocumentProxy as? UIResponder,
           responder.canPerformAction(selector, withSender: nil) {
            _ = responder.perform(selector, with: nil)
            if !(textDocumentProxy.selectedText ?? "").isEmpty {
                feedback.keyDown()
                return true
            }
        }
        return false
    }

    /// 组字重绘：删掉正文，再以组字状态把全文写回去并全选组字区，宿主把组字区画成选中态。
    /// 逐字删除只适合短文本，范围由 SelectAllPolicy 卡住；写回去后读一遍确认，没写成就补回原文。
    private func remarkDocumentAsSelection(_ text: String) -> Bool {
        let caretAtEnd = (textDocumentProxy.documentContextAfterInput ?? "").isEmpty
        guard SelectAllPolicy.canRemark(documentLength: text.count, caretAtEnd: caretAtEnd) else { return false }
        guard deleteWholeDocument() else { return false }
        textDocumentProxy.setMarkedText(text, selectedRange: NSRange(location: 0, length: (text as NSString).length))
        let restored = documentTextAroundCursor()
        guard restored == text else {
            // 宿主不吃组字：取消标记，把手上这份正文原样写回去，不留空白
            textDocumentProxy.unmarkText()
            if restored.isEmpty { textDocumentProxy.insertText(text) }
            return false
        }
        // 键盘自己的后续输入会经 proxyOutput.onWrite 清掉这个标志，不会误判成丢弃
        remarkedSelectionText = text
        input.hostTextDidChange()
        feedback.keyDown()
        UIAccessibility.post(notification: .announcement, argument: "已全选 \(text.count) 个字")
        return true
    }

    /// 宿主在组字全选后丢弃 marked text 时，把全文作为普通正文写回去，避免点击文本令内容消失。
    private func restoreRemarkedSelectionIfDiscarded() {
        guard let marked = remarkedSelectionText else { return }
        remarkedSelectionText = nil
        guard SelectAllPolicy.shouldRestoreDiscardedSelection(
            marked: marked,
            currentText: documentTextAroundCursor()
        ) else { return }
        fullSelectionBuffer = nil
        textDocumentProxy.insertText(marked)
        input.hostTextDidChange()
        render()
        UIAccessibility.post(notification: .announcement, argument: "已恢复全选的文字")
    }

    /// 删掉整段正文：先把插入点挪到光标后内容的末尾，再逐字删除。删完还读得到文字就算失败。
    private func deleteWholeDocument() -> Bool {
        let after = (textDocumentProxy.documentContextAfterInput ?? "").count
        if after > 0 { textDocumentProxy.adjustTextPosition(byCharacterOffset: after) }
        var deleted = 0
        while let before = textDocumentProxy.documentContextBeforeInput, !before.isEmpty, deleted < 20_000 {
            textDocumentProxy.deleteBackward()
            deleted += 1
        }
        return documentTextAroundCursor().isEmpty
    }

    private func pasteFromPasteboard() {
        guard effectiveHasFullAccess else {
            showTransientNotice("请在系统键盘设置里开启「允许完全访问」")
            return
        }
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            showTransientNotice("剪贴板里没有文字")
            return
        }
        input.commitExternalText(text)
        render()
        rootView.companionPaste()
    }

    /// 键盘上方浮一行提示，1.6 秒后自己淡出。键盘扩展里弹不出 UIAlertController，只能这样回话。
    private func showTransientNotice(_ text: String) {
        let label: UILabel
        if let existing = noticeLabel {
            label = existing
        } else {
            label = UILabel()
            label.backgroundColor = UIColor.black.withAlphaComponent(0.78)
            label.textColor = .white
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.textAlignment = .center
            label.numberOfLines = 2
            label.layer.cornerRadius = 10
            label.layer.cornerCurve = .continuous
            label.clipsToBounds = true
            label.isUserInteractionEnabled = false
            label.alpha = 0
            view.addSubview(label)
            noticeLabel = label
        }
        label.text = text
        label.sizeToFit()
        let maxWidth = max(120, view.bounds.width - 32)
        var size = label.bounds.size
        size.width = min(size.width + 28, maxWidth)
        size.height = max(32, size.height + 14)
        label.bounds = CGRect(origin: .zero, size: size)
        label.center = CGPoint(x: view.bounds.midX, y: max(size.height / 2 + 8, view.bounds.height * 0.3))
        view.bringSubviewToFront(label)
        UIView.animate(withDuration: 0.15) { label.alpha = 1 }
        noticeHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let label = self.noticeLabel else { return }
            UIView.animate(withDuration: 0.25, animations: { label.alpha = 0 })
        }
        noticeHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    // MARK: - 空格弧滑扇形菜单

    func keyboardView(_ keyboardView: KeyboardView, didSelectArcFanAction action: IMESettings.SwipeAction) {
        ensureSettingsLoaded()
        feedback.keyDown()
        if let keyAction = action.keyAction {
            self.keyboardView(keyboardView, didTrigger: keyAction)
        }
    }

    func keyboardViewDidChangeArcFanCell(_ keyboardView: KeyboardView) {
        // 扇形菜单与整句备选浮层共用顶部空间：扇形一弹出就收起备选
        if novaStripMode != nil {
            dismissNovaVerticalStrip()
        }
        feedback.keyDown()
    }

    func keyboardViewDidOpenArcFan(_ keyboardView: KeyboardView) {
        ensureSettingsLoaded()
        rootView.companionCurious()
    }

    func keyboardViewDidBeginBackspaceRepeat(_ keyboardView: KeyboardView) {
        ensureSettingsLoaded()
        isLongPressDeleting = true
        longPressDeleteCount = 0
    }

    func keyboardViewDidEndBackspaceRepeat(_ keyboardView: KeyboardView) {
        guard isLongPressDeleting else { return }
        isLongPressDeleting = false
        let count = longPressDeleteCount
        longPressDeleteCount = 0
        rootView.companionEndRepeatDelete(count: count)
    }

    func keyboardViewDidTouchDownKey(_ keyboardView: KeyboardView) {
        ensureSettingsLoaded()
        feedback.keyDown()
        rootView.companionKeyTap()
    }

    func keyboardView(_ keyboardView: KeyboardView, isLetterComing: Bool) {
        input.holdAI(isLetterComing)
    }

    func keyboardView(_ keyboardView: KeyboardView, didChangeTrackpadActive active: Bool) {
        ensureSettingsLoaded()
        if active {
            feedback.trackpadActivated()
        }
        render()
    }

    func keyboardView(_ keyboardView: KeyboardView, didMoveCursorBy offset: Int) {
        guard offset != 0 else { return }
        if input.moveCursor(byCharacterOffset: offset) {
            feedback.trackpadStep()
        }
    }

    // MARK: - 删除键滑动

    func keyboardView(_ keyboardView: KeyboardView, didSlideDelete steps: Int) {
        ensureSettingsLoaded()
        if input.slideDelete(steps) {
            feedback.deleteStep()
            if steps < 0 {
                // 左滑删除过程中先不做每步受惊动作，抬手删完统一做「转晕跌倒」
                companionDidSlideDelete = true
            } else {
                rootView.companionDelete()
            }
        }
    }

    func keyboardViewDidBeginDeleteSlide(_ keyboardView: KeyboardView) {
        ensureSettingsLoaded()
        companionDidSlideDelete = false
        feedback.deleteSlideBegan()
    }

    func keyboardViewDidRequestClearAll(_ keyboardView: KeyboardView) {
        ensureSettingsLoaded()
        if input.clearAll() {
            feedback.deleteBurst()
            rootView.companionStumble()
        }
    }

    func keyboardViewDidRequestUndoAll(_ keyboardView: KeyboardView) {
        ensureSettingsLoaded()
        if input.undoLastDeletion() {
            feedback.deleteBurst()
            rootView.companionUndo()
        }
    }

    func keyboardViewDidEndDeleteSession(_ keyboardView: KeyboardView) {
        input.sealDeleteBurst()
        if companionDidSlideDelete {
            companionDidSlideDelete = false
            rootView.companionStumble()
        }
    }

    func keyboardView(_ keyboardView: KeyboardView, didSelectT9Punctuation symbol: String) {
        ensureSettingsLoaded()
        input.typeLiteral(symbol)
    }

    func keyboardView(_ keyboardView: KeyboardView, didSelectT9Syllable syllable: IMET9Syllable) {
        ensureSettingsLoaded()
        input.selectT9Syllable(syllable)
    }
}

// MARK: - 候选与音节

extension KeyboardViewController: CandidateBarDelegate, CandidateGridDelegate, CompositionStripDelegate,
                                  T9CandidatePanelDelegate, NovaCandidatePanelDelegate, NovaChoiceOverlayDelegate,
                                  NovaVerticalAltStripDelegate {
    func candidateBar(_ bar: CandidateBarView, didSelect index: Int) {
        pickCandidate(at: index)
    }

    /// 长按候选：震动一下，并判断这个词是不是个人记忆（只有个人记忆才弹删除按钮）
    func candidateBar(_ bar: CandidateBarView, didLongPress index: Int) -> Bool {
        feedback.keyDown()
        let canDelete = input.canForgetCandidate(at: index)
        if !canDelete {
            UIAccessibility.post(notification: .announcement, argument: "这个词来自系统词库，没有个人记忆可删")
        }
        return canDelete
    }

    /// 在删除按钮上点了确认：真正删掉个人记忆并播报
    func candidateBar(_ bar: CandidateBarView, didConfirmDelete index: Int) {
        if input.forgetCandidate(at: index) {
            feedback.keyDown()
            rootView.companionForgetWord()
            UIAccessibility.post(notification: .announcement, argument: "已删除这个词的个人记忆")
        }
    }

    func candidateBar(_ bar: CandidateBarView, isTouching: Bool) {
        input.isTouchingCandidate = isTouching
    }

    func candidateBarNeedsMore(_ bar: CandidateBarView) {
        input.loadMoreCandidates()
    }

    /// 短词常显备选：优先按候选下标取词块，列表过滤过不可显示候选时再按文字回退匹配。
    private func inlineAlternatives(for candidateIndex: Int) -> [IMECandidateAlternative] {
        // 快捷设置关掉后完全走原候选栏；候选只有 2-3 个时一屏放得下，才常显备选
        guard settings.inlineAlternatives,
              (2...3).contains(input.pager.candidates.count),
              input.pager.candidates.indices.contains(candidateIndex) else { return [] }
        let candidate = input.pager.candidates[candidateIndex]
        let blocks = input.view.candidateBlocks
        let byIndex = blocks.indices.contains(candidateIndex) ? blocks[candidateIndex].first : nil
        let byText = blocks.first(where: { $0.first?.text == candidate.text })?.first
        for block in [byIndex, byText].compactMap({ $0 }) {
            let alts = block.alternatives
            if CandidateCell.showsInlineAlternatives(candidate: candidate, alternatives: alts) {
                return alts
            }
        }
        return []
    }

    func candidateBar(_ bar: CandidateBarView, didPickAlternative alternativeIndex: Int,
                      forCandidate candidateIndex: Int) {
        guard input.pager.candidates.indices.contains(candidateIndex),
              let engineIndex = input.pager.engineIndex(at: candidateIndex) else { return }
        let alts = inlineAlternatives(for: candidateIndex)
        guard alts.indices.contains(alternativeIndex) else { return }
        let alt = alts[alternativeIndex]
        let blocks = input.view.candidateBlocks
        let block = (blocks.indices.contains(candidateIndex) ? blocks[candidateIndex].first : nil)
            ?? blocks.first(where: { $0.first?.text == input.pager.candidates[candidateIndex].text })?.first
        guard let block else { return }
        feedback.keyDown()
        input.pickNovaChoiceAndCommit(
            visibleIndex: engineIndex, start: block.start, end: block.end,
            from: alt.from ?? block.start, text: alt.text)
        render()
    }

    func candidateBarDidToggleExpand(_ bar: CandidateBarView) {
        setGridExpanded(!rootView.isGridExpanded)
        render()
    }

    func candidateGrid(_ grid: CandidateGridView, didSelect index: Int) {
        // 横屏分离中心列的星语局部单字候选：列表里是 focusSyllableCandidates 或候选表文本，
        // 与横向星语面板点击局部候选走同一条替换路径，不能直接按整句下标 pickCandidate。
        if grid === rootView.centerCandidatesIfLoaded,
           isNovaStyleOnScreen, let syl = input.view.activeSyllableIndex {
            feedback.keyDown()
            let focusTexts = input.view.focusSyllableCandidates ?? []
            if focusTexts.indices.contains(index), let engineIndex = input.pager.engineIndex(at: 0) {
                input.pickNovaChoice(visibleIndex: engineIndex, start: syl, end: syl + 1,
                                     from: syl, text: focusTexts[index])
                render()
                return
            }
            guard novaLocalCandidateIndices.indices.contains(index) else { return }
            input.selectCandidate(at: novaLocalCandidateIndices[index])
            return
        }
        pickCandidate(at: index)
    }

    func candidateGrid(_ grid: CandidateGridView, isTouching: Bool) {
        input.isTouchingCandidate = isTouching
    }

    func candidateGridNeedsMore(_ grid: CandidateGridView) {
        input.loadMoreCandidates()
    }

    func compositionStrip(_ strip: CompositionStripView, didTapSyllable index: Int, anchorX: CGFloat) {
        // 点编码 = 进入该音节的单字编辑态：候选栏由 render() 切成横向局部单字候选，
        // 编码栏保持可退格、追加和切换音节；不再弹竖条备选（会挡住编码编辑）。
        rootView.novaVerticalStripIfLoaded?.close()
        rootView.novaOverlayIfLoaded?.close()
        novaStripMode = nil
        novaLocalCandidateIndices = []
        input.tapSyllable(at: index)
    }

    func t9CandidatePanel(_ panel: T9CandidatePanelView, didSelectCandidateAt index: Int) {
        pickCandidate(at: index)
    }

    func t9CandidatePanel(_ panel: T9CandidatePanelView, didSelectIdleWord word: String) {
        ensureSettingsLoaded()
        input.commitIdlePrediction(word)
    }

    func t9CandidatePanel(_ panel: T9CandidatePanelView, didSelectSyllable syllable: IMET9Syllable) {
        ensureSettingsLoaded()
        input.selectT9Syllable(syllable)
    }

    func t9CandidatePanel(_ panel: T9CandidatePanelView, isTouchingCandidate: Bool) {
        input.isTouchingCandidate = isTouchingCandidate
    }

    func t9CandidatePanelNeedsMoreCandidates(_ panel: T9CandidatePanelView) {
        input.loadMoreCandidates()
    }

    func t9CandidatePanelDidTouchDown(_ panel: T9CandidatePanelView) {
        ensureSettingsLoaded()
        feedback.keyDown()
    }

    // MARK: 星语整句候选

    /// 这一屏是否真的按「星语整句词块行」渲染：只看设置。
    /// 以前还有一条例外——「整条编码的首选是原样英文」（`ios` → `iOS`）时退回经典候选栏，
    /// 理由是这个英文块自带备选为空、中文候选没有绘制位置；现在改为留在星语样式，
    /// 由引擎（`ime-session`）把候选表里其余的整串英文候选补进备选池，
    /// 宿主按「内联数量」截断后与中文读法同屏显示（见 `novaInlineAlternatives(for:)`）。
    private var isNovaStyleOnScreen: Bool {
        settings.candidateStyle == .nova
    }

    /// 当前首选整句的词块。引擎没给词块时退化成一个整句块，面板不至于空白。
    private func novaBlocks() -> [IMECandidateBlock] {
        let blocks = input.view.candidateBlocks.first ?? []
        if !blocks.isEmpty { return blocks }
        let text = input.view.composedFullSentence
        guard !text.isEmpty else { return [] }
        return [IMECandidateBlock(text: text, start: 0, end: text.count, confidence: 0,
                                  pinned: false, focused: false, corrected: false,
                                  uncertain: false, alternatives: [])]
    }

    /// 星语整句模式下短词的内联备选：整句只有一个词块、1-4 字、该词长合计数量 > 1、池里至少 1 项就内联；
    /// 显示数量按词长封顶（合计默认单字 8、双字 7、三字 5、四字 4，即备选上限 7/6/4/3 个），
    /// 可在快捷设置「内联数量」页按词长调节。多词块整句仍需点词块展开，避免把整句挤成一屏。
    ///
    /// 池子直接来自引擎（`ime-session`）：整段输入就是一个英文词时（小鹤 `ios` → `iOS`、
    /// `pc` → `PC`），引擎把候选表里其余的整串英文候选**提到池首**、中文同音字跟在后面，
    /// 所以英文与中文同屏可见、两端（PC 面板 / iOS 内联）用同一份数据。
    /// 宿主只负责按「内联数量」截断，不再自己拼候选表。
    private func novaInlineAlternatives(for blocks: [IMECandidateBlock]) -> [IMECandidateAlternative] {
        guard settings.inlineAlternatives, blocks.count == 1, let first = blocks.first else { return [] }
        let pool = (input.view.novaInlineAlts?.isEmpty == false)
            ? (input.view.novaInlineAlts ?? [])
            : first.alternatives
        guard NovaChipMetrics.showsInlineAlternatives(textLength: first.text.count,
                                                     blockCount: blocks.count,
                                                     poolCount: pool.count,
                                                     settings: settings) else { return [] }
        let limit = NovaChipMetrics.inlineAlternativeLimit(forTextLength: first.text.count,
                                                           settings: settings)
        return Array(pool.prefix(limit))
    }

    /// 音节 ↔ 词块对齐数据：音节 chip 的实际宽度 + 词块覆盖关系
    private func novaAlignmentAndWidths() -> (NovaBlockAlignment, [CGFloat]) {
        let blocks = novaBlocks()
        let composition = CompositionModel(view: input.view, display: settings.syllableDisplay)
        return (NovaBlockAlignment(blocks: blocks, syllableCount: composition.syllables.count),
                rootView.strip.alignedChipWidths)
    }

    /// 编码行与词块行共用栅格、滚动联动；只绑一次，setScrollOffset 内部挡回环
    private func bindNovaScrollSyncIfNeeded() {
        guard !novaScrollSyncBound else { return }
        novaScrollSyncBound = true
        let strip = rootView.strip
        let panel = rootView.novaBar
        // 候选栏按内容补足出的列宽回写编码行，两行逐列对齐
        panel.onSyllableWidthsChanged = { [weak self] widths in
            self?.rootView.strip.applySyllableWidths(widths)
        }
        // 拖动任一行，另一行跟随
        panel.onScroll = { [weak self] x in
            self?.rootView.strip.setScrollOffset(x)
        }
        strip.onScroll = { [weak self] x in
            self?.rootView.novaBarIfLoaded?.setScrollOffset(x)
        }
    }

    /// 点词块 / 在词块下滑：展开竖条备选栏；再次点已展开的同块则收起
    func novaPanel(_ panel: NovaCandidatePanelView, didTapBlock index: Int, anchorX: CGFloat) {
        // 点编码进入局部单字候选态时面板画的是横向候选表，不响应词块点击
        guard input.view.activeSyllableIndex == nil else { return }
        if novaStripMode == .block(index) {
            dismissNovaVerticalStrip()
            return
        }
        openNovaVerticalStrip(for: index, anchorX: anchorX)
    }

    /// 长按星语词块：震动一下，并判断该词是不是个人记忆（只有个人记忆才弹删除按钮）
    func novaPanel(_ panel: NovaCandidatePanelView, didLongPressBlock index: Int) -> Bool {
        guard input.view.activeSyllableIndex == nil else { return false }
        let blocks = novaBlocks()
        guard blocks.indices.contains(index) else { return false }
        let block = blocks[index]
        // 竖条备选栏展开时覆盖按键区，先收起，避免遮挡弹出的删除按钮
        if novaStripMode != nil { dismissNovaVerticalStrip() }
        feedback.keyDown()
        let canDelete = input.canForgetNovaBlock(start: block.start, end: block.end, text: block.text)
        if !canDelete {
            UIAccessibility.post(notification: .announcement, argument: "这个词来自系统词库，没有个人记忆可删")
        }
        return canDelete
    }

    /// 在删除按钮上点了确认：真正删掉该词块的个人记忆并播报
    func novaPanel(_ panel: NovaCandidatePanelView, didConfirmDeleteBlock index: Int) {
        let blocks = novaBlocks()
        guard blocks.indices.contains(index) else { return }
        let block = blocks[index]
        if input.forgetNovaBlock(start: block.start, end: block.end, text: block.text) {
            feedback.keyDown()
            rootView.companionForgetWord()
            UIAccessibility.post(notification: .announcement, argument: "已删除这个词的个人记忆")
        }
    }

    /// 点短词内联备选：直接上屏该备选（和经典候选栏 didPickAlternative 同一路径）。
    /// 内联只在单块短词时出现，下标对应 `novaInlineAlternatives(for:)` 截断后的列表；
    /// 池子由引擎给出（含整段英文编码的中文读法与其它英文候选），宿主不区分来源。
    func novaPanel(_ panel: NovaCandidatePanelView, didPickInlineAlternative index: Int) {
        let blocks = novaBlocks()
        guard blocks.count == 1, let block = blocks.first else { return }
        let alts = novaInlineAlternatives(for: blocks)
        guard alts.indices.contains(index) else { return }
        let alt = alts[index]
        feedback.keyDown()
        guard let engineIndex = input.pager.engineIndex(at: 0) else { return }
        input.pickNovaChoiceAndCommit(
            visibleIndex: engineIndex, start: block.start, end: block.end,
            from: alt.from ?? block.start, text: alt.text)
        render()
    }

    /// 展开某个词块的竖条备选栏（点词块 / 下滑手动触发）。短词备选已内联常显，不再自动弹。
    /// 备选数据一律按该块覆盖的音节区间向引擎现算完整备选池（对齐星语 all_alternatives）：
    /// 不依赖 focused 标记或生成候选时挂在该块上的静态切片，因此手动改词（如「妈妈」→「麻麻」）
    /// 后再次点开，备选栏会刷新且包含被替换掉的原词，可随时换回去。
    private func openNovaVerticalStrip(for index: Int, anchorX: CGFloat) {
        guard isNovaStyleOnScreen else { return }
        let blocks = novaBlocks()
        guard blocks.indices.contains(index) else { return }
        let block = blocks[index]
        let pool = input.engine?.novaBlockAltPool(start: block.start, end: block.end) ?? []
        guard !pool.isEmpty else { return }
        feedback.keyDown()
        novaStripMode = .block(index)
        let panel = rootView.novaBar
        let (alignment, widths) = novaAlignmentAndWidths()
        panel.show(blocks, landscape: rootView.landscape, openedBlock: index,
                   alignment: alignment, syllableWidths: widths)
        if let range = panel.coveredSyllables(forBlock: index), let first = range.min() {
            // 目标词块高亮黄色（与 PC 候选栏一致），其它块保持原色；编码行同步高亮覆盖音节
            panel.highlightBlock(forSyllable: first)
            rootView.strip.highlightSyllables(range)
            rootView.strip.ensureVisibleSyllable(first)
        } else {
            panel.highlightBlock(forSyllable: nil)
        }
        let strip = rootView.novaVerticalStrip
        strip.delegate = self
        strip.show(pool, anchor: rootView.novaBar.frame.minX + anchorX,
                   inset: rootView.novaBar.horizontalInset,
                   hideConfidence: false)
    }

    /// 收起竖条备选栏，恢复内联备选并清除音节 / 词块高亮
    private func dismissNovaVerticalStrip() {
        novaStripMode = nil
        rootView.novaVerticalStripIfLoaded?.close()
        rootView.strip.highlightSyllables(nil)
        // 点编码进入横向局部候选态时不把候选栏覆盖回整句，交给 render() 维护
        guard input.view.activeSyllableIndex == nil else { return }
        let (alignment, widths) = novaAlignmentAndWidths()
        let blocks = novaBlocks()
        let panel = rootView.novaBarIfLoaded
        panel?.show(blocks, landscape: rootView.landscape,
                    openedBlock: nil, alignment: alignment,
                    syllableWidths: widths,
                    inlineAlts: novaInlineAlternatives(for: blocks))
        panel?.highlightBlock(forSyllable: nil)
    }

    /// 点音节局部候选：面板此时画的是该音节的局部候选（同音单字 + 从这里起的词组）。
    /// 星语整句模式下整句候选表不能用来选局部字，交给引擎按焦点音节替换该段（覆盖整段时直接上屏）。
    func novaPanel(_ panel: NovaCandidatePanelView, didSelectLocalCandidate index: Int) {
        guard isNovaStyleOnScreen, let syl = input.view.activeSyllableIndex else { return }
        feedback.keyDown()
        let focusTexts = input.view.focusSyllableCandidates ?? []
        if focusTexts.indices.contains(index), let engineIndex = input.pager.engineIndex(at: 0) {
            input.pickNovaChoice(visibleIndex: engineIndex, start: syl, end: syl + 1,
                                 from: syl, text: focusTexts[index])
            render()
            return
        }
        guard novaLocalCandidateIndices.indices.contains(index) else { return }
        input.selectCandidate(at: novaLocalCandidateIndices[index])
    }

    func novaChoiceOverlayDidDismiss(_ overlay: NovaChoiceOverlayView) {
        novaShortAlternativesAutoOpened = false
        overlay.close()
        dismissNovaVerticalStrip()
    }

    // MARK: - 竖条备选栏（NovaVerticalAltStripDelegate）

    func novaVerticalAltStripDidDismiss(_ strip: NovaVerticalAltStripView) {
        dismissNovaVerticalStrip()
    }

    func novaVerticalAltStrip(_ strip: NovaVerticalAltStripView, didPick alt: IMECandidateAlternative,
                              alternativeIndex: Int) {
        switch novaStripMode {
        case .block(let blockIndex):
            let blocks = novaBlocks()
            guard blocks.indices.contains(blockIndex) else {
                dismissNovaVerticalStrip()
                return
            }
            feedback.keyDown()
            let block = blocks[blockIndex]
            guard let engineIndex = input.pager.engineIndex(at: 0) else {
                dismissNovaVerticalStrip()
                return
            }
            input.pickNovaChoice(visibleIndex: engineIndex, start: block.start, end: block.end,
                                 from: alt.from ?? block.start, text: alt.text)
            dismissNovaVerticalStrip()
            render()
        case .none:
            return
        }
    }

    func novaChoiceOverlay(_ overlay: NovaChoiceOverlayView, didPick alternativeIndex: Int,
                           candidateIndex: Int, blockIndex: Int) {
        let blocks = novaBlocks()
        guard blocks.indices.contains(blockIndex),
              blocks[blockIndex].alternatives.indices.contains(alternativeIndex) else {
            novaChoiceOverlayDidDismiss(overlay)
            return
        }
        feedback.keyDown()
        let block = blocks[blockIndex]
        let alternative = block.alternatives[alternativeIndex]
        if novaShortAlternativesAutoOpened {
            input.pickNovaChoiceAndCommit(visibleIndex: candidateIndex,
                                          start: block.start, end: block.end,
                                          from: alternative.from ?? block.start, text: alternative.text)
        } else {
            input.pickNovaChoice(visibleIndex: candidateIndex,
                                 start: block.start, end: block.end,
                                 from: alternative.from ?? block.start, text: alternative.text)
        }
        novaStripMode = nil
        novaShortAlternativesAutoOpened = false
        overlay.close()
    }
}

// MARK: - 快捷设置面板

extension KeyboardViewController: QuickSettingsPanelDelegate, LetterSwipeConfigDelegate {
    func quickSettingsPanel(_ panel: QuickSettingsPanelView, didSelectAIMode mode: IMESettings.AIMode) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
        applyAIMode(mode)
    }

    func quickSettingsPanel(_ panel: QuickSettingsPanelView, didSelectKeyboardLayout layout: IMESettings.KeyboardLayoutMode) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
        applyKeyboardLayout(layout)
    }

    func quickSettingsPanel(_ panel: QuickSettingsPanelView, didToggle item: QuickSettingsToggle) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
        applyQuickSettingToggle(item)
    }

    /// 快捷设置开关的共享实现：面板点击和上下滑 / 扇形菜单走同一条路径。
    private func applyQuickSettingToggle(_ item: QuickSettingsToggle) {
        panelNotice = nil
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        switch item {
        case .splitKeyboard:
            if settings.keyboardLayout == .nineKey {
                settings.nineKeyRightHanded.toggle()
            } else if isUnfoldedDisplay {
                settings.splitUnfoldedKeyboard.toggle()
            } else {
                // 直板机横屏（含竖屏预设）切横屏分离开关
                settings.splitLandscapeKeyboard.toggle()
            }
        case .idlePrediction:
            settings.portraitIdleNextWordBar.toggle()
        case .emoji:
            settings.emojiCandidates.toggle()
        case .candidateDatetime:
            settings.datetimeCandidates.toggle()
            panelNotice = settings.datetimeCandidates ? "时间日期：显示" : "时间日期：关闭"
        case .singleCharFirstPage:
            settings.singleCharFirstPage.toggle()
            panelNotice = settings.singleCharFirstPage ? "单字提前：开启" : "单字提前：关闭"
        case .novaRerankShortInputs:
            settings.novaRerankShortInputs.toggle()
            panelNotice = settings.novaRerankShortInputs ? "快速重排：开启" : "快速重排：关闭"
        case .companion:
            settings.companionEnabled.toggle()
            panelNotice = settings.companionEnabled ? "候选小猫：开启" : "候选小猫：关闭"
        case .typoCorrection:
            guard settings.keyboardLayout != .nineKey else { return }
            settings.fuzzy.typoCorrection.toggle()
        case .keyClickSound:
            settings.keyClickSound.toggle()
            if settings.keyClickSound && !hasFullAccess {
                panelNotice = "按键音需开启「允许完全访问」后生效"
            }
        case .haptics:
            settings.haptics.toggle()
            if settings.haptics && !hasFullAccess {
                panelNotice = "触感反馈需开启「允许完全访问」后生效"
            }
        case .keyPreview:
            settings.keyPreview.toggle()
            if !settings.keyPreview { rootView.preview.hide() }
        case .candidateStyle:
            settings.candidateStyle = settings.candidateStyle == .nova ? .classic : .nova
            panelNotice = "候选样式：\(settings.candidateStyle.title)"
        case .inlineAlternatives:
            settings.inlineAlternatives.toggle()
            panelNotice = settings.inlineAlternatives ? "短词备选：常显" : "短词备选：关闭"
        case .candidateProbability:
            settings.showCandidateProbability.toggle()
            panelNotice = settings.showCandidateProbability ? "候选概率：显示" : "候选概率：隐藏"
        case .pairedSymbols:
            settings.pairedSymbols.toggle()
            panelNotice = settings.pairedSymbols ? "成对符号：开启" : "成对符号：关闭"
        case .syllablePinyin:
            settings.syllableDisplay = settings.syllableDisplay == .pinyin ? .keys : .pinyin
            panelNotice = settings.syllableDisplay == .pinyin
                ? "音节栏：拼音编码"
                : "音节栏：输入编码"
        case .spaceArcFan:
            settings.spaceArcFanEnabled.toggle()
        case .toolbarQuickSettings:
            settings.toolbarQuickSettings.toggle()
        case .toolbarClipboard:
            settings.toolbarClipboard.toggle()
        case .toolbarPhrase:
            settings.toolbarPhrase.toggle()
        case .toolbarVoice:
            settings.voiceInput.toggle()
        case .memoryReadout:
            // 内存读数走本机 UserDefaults，不进 IMESettings
            showsMemoryUsage.toggle()
            UserDefaults.standard.set(showsMemoryUsage, forKey: Self.showsMemoryUsageKey)
            syncMemoryTicker()
            render()
            return
        }
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        markAutoSyncDirty()
        input.apply(settings)
        feedback.configure(settings: settings, hasFullAccess: hasFullAccess)
        render()
    }

    private func toggleQuickSetting(_ item: QuickSettingsToggle) {
        feedback.keyDown()
        applyQuickSettingToggle(item)
    }

    func quickSettingsPanelDidTapOpenApp(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
        // 已开启完全访问时由面板上的原生 SwiftUI Link 直接跳转 aipinyin://settings；未开启时原位提示
        panelNotice = "跳转需开启「允许完全访问」，请从主屏幕打开 AI 拼音"
        render()
    }

    func quickSettingsPanelDidTouchDownLink(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
    }

    func quickSettingsPanelDidTapAddUserWord(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
        startUserWordEditing(fromSettings: true)
    }

    func quickSettingsPanelDidTapManageUserWords(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
        setSettingsExpanded(false)
        endPhraseEditing()
        endUserWordEditing()
        rootView.toolPanel = .userWords
        refreshUserWordPanel()
        render()
    }

    /// 快捷面板「输入方案」子页面里选中某个方案。先读最新设置再改这一项，避免用键盘里的旧副本盖掉其它设置。
    /// 自签名安装没有 App Group 权限、主 App 的设置键盘读不到，这里是唯一能选全部双拼方案的入口。
    func quickSettingsPanel(_ panel: QuickSettingsPanelView,
                            didSelectShuangpin scheme: IMESettings.ShuangpinScheme) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
        applyShuangpin(scheme)
    }

    /// 快捷设置「小伙伴角色」子页面里选中某个角色或随机。
    func quickSettingsPanel(_ panel: QuickSettingsPanelView,
                            didSelectCompanionCoat coat: IMESettings.CompanionCoat) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
        applyCompanionCoat(coat)
    }

    func quickSettingsPanelDidTapRestartModel(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
        restartNovaShortcut()
    }

    // MARK: - 字母滑动设置模式

    func quickSettingsPanelDidTapLetterSwipe(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
        enterLetterSwipeConfigMode()
    }

    func letterSwipeConfigDidChangeLetter(_ letter: String) {
        // 只更新提示（面板自己已刷新 header），无需整盘 render
        _ = letter
    }

    func letterSwipeConfig(_ view: LetterSwipeConfigView, didApply map: [String: IMESettings.LetterSwipe]) {
        feedback.keyDown()
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        settings.letterSwipeMap = map
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        markAutoSyncDirty()
        // render 会把新的 letterSwipeMap 传给键盘，字母键上滑/下滑即时生效
        render()
    }

    func letterSwipeConfigDidFinish(_ view: LetterSwipeConfigView) {
        feedback.keyDown()
        exitLetterSwipeConfigMode()
    }

    private func exitLetterSwipeConfigMode() {
        rootView.isLetterSwipeConfigMode = false
        render()
    }

    func quickSettingsPanelDidTapNovaTreeCap(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
        cycleNovaTreeCap()
    }

    func quickSettingsPanelDidTapClearMemory(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        input.clearUserMemory()
        feedback.keyDown()
        panelNotice = "已清空个人记忆（系统词库不受影响）"
        render()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.panelNotice == "已清空个人记忆（系统词库不受影响）" else { return }
            self.panelNotice = nil
            self.render()
        }
    }

    func quickSettingsPanelDidTapSync(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
        enterSyncConfigMode()
    }

    // MARK: - 候选设置（候选词 / 编码字号）

    func quickSettingsPanelDidOpenCandidateSettings(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
    }

    func quickSettingsPanelDidFinishCandidateSettings(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
    }

    /// 候选设置页里调字号：即时保存并刷新键盘（键盘整体向上长高，不压缩按键高度）
    func quickSettingsPanel(_ panel: QuickSettingsPanelView,
                            didChangeCandidateFontSize candidateFontSize: Int,
                            syllableFontSize: Int) {
        panelNotice = nil
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        let candidate = IMESettings.candidateFontSizeRange.clamped(candidateFontSize)
        let syllable = IMESettings.syllableFontSizeRange.clamped(syllableFontSize)
        guard settings.candidateFontSize != candidate || settings.syllableFontSize != syllable else { return }
        settings.candidateFontSize = candidate
        settings.syllableFontSize = syllable
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        markAutoSyncDirty()
        input.apply(settings)
        render()
        rootView.updateHeight(landscape: rootView.landscape,
                              unfolded: rootView.unfolded,
                              width: view.bounds.width)
    }

    // MARK: - 星语内联显示数量

    func quickSettingsPanelDidOpenNovaInlineSettings(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
    }

    func quickSettingsPanelDidFinishNovaInlineSettings(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
    }

    /// 星语内联数量页调整数量：即时保存；下次组字 render 即按新数量截断内联备选
    func quickSettingsPanel(_ panel: QuickSettingsPanelView,
                            didChangeNovaInlineSingle single: Int,
                            double: Int,
                            triple: Int,
                            quad: Int) {
        panelNotice = nil
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        let range = IMESettings.novaInlineTotalRange
        let s = range.clamped(single)
        let d = range.clamped(double)
        let t = range.clamped(triple)
        let q = range.clamped(quad)
        guard settings.novaInlineSingleTotal != s || settings.novaInlineDoubleTotal != d
                || settings.novaInlineTripleTotal != t || settings.novaInlineQuadTotal != q else { return }
        settings.novaInlineSingleTotal = s
        settings.novaInlineDoubleTotal = d
        settings.novaInlineTripleTotal = t
        settings.novaInlineQuadTotal = q
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        markAutoSyncDirty()
        input.apply(settings)
        render()
    }

    // MARK: - 扇形菜单设置

    func quickSettingsPanelDidOpenSpaceArcFanSettings(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
    }

    func quickSettingsPanelDidFinishSpaceArcFanSettings(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
    }

    /// 扇形菜单页改了十格动作或底色：即时保存；render 会把新动作表 / 不透明度下发键盘视图
    func quickSettingsPanel(_ panel: QuickSettingsPanelView,
                            didChangeSpaceArcFanActions actions: [IMESettings.SwipeAction],
                            backgroundPercent: Int) {
        panelNotice = nil
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        let fan: [IMESettings.SwipeAction]
        if actions.count == IMESettings.SwipeAction.defaultFanActions.count,
           actions.allSatisfy({ IMESettings.SwipeAction.fanOptions.contains($0) }) {
            fan = actions
        } else {
            fan = IMESettings.SwipeAction.defaultFanActions
        }
        let percent = IMESettings.spaceArcFanBackgroundRange.clamped(backgroundPercent)
        guard settings.spaceArcFanActions != fan
                || settings.spaceArcFanBackgroundPercent != percent else { return }
        settings.spaceArcFanActions = fan
        settings.spaceArcFanBackgroundPercent = percent
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        markAutoSyncDirty()
        input.apply(settings)
        render()
    }

    // MARK: - 单手模式（单手打字）

    func quickSettingsPanelDidOpenOneHandSettings(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
    }

    func quickSettingsPanelDidFinishOneHandSettings(_ panel: QuickSettingsPanelView) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
    }

    /// 单手模式子页面选了 关闭 / 右手 / 左手：落盘并立即刷新键盘（面板收起后直接就是新手位）
    func quickSettingsPanel(_ panel: QuickSettingsPanelView,
                            didSelectOneHand mode: IMESettings.OneHandMode) {
        guard panelAcceptsTouches else { return }
        feedback.keyDown()
        panelNotice = nil
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        guard settings.oneHandMode != mode else { return }
        settings.oneHandMode = mode
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        markAutoSyncDirty()
        panelNotice = mode == .off ? "单手模式：关闭" : "单手模式：\(mode.title)"
        render()
    }

    /// 单手模式子页面调键盘宽度：即时保存并刷新（范围 65–85，步进 5%）
    func quickSettingsPanel(_ panel: QuickSettingsPanelView,
                            didChangeOneHandWidthPercent percent: Int) {
        panelNotice = nil
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        let clamped = IMESettings.oneHandWidthRange.clamped(percent)
        guard settings.oneHandWidthPercent != clamped else { return }
        settings.oneHandWidthPercent = clamped
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        markAutoSyncDirty()
        rootView.setOneHand(mode: effectiveOneHandMode(), widthPercent: clamped)
    }
}

// MARK: - 分类符号面板

extension KeyboardViewController: SymbolPanelDelegate {
    func symbolPanel(_ panel: SymbolPanelView, didSelectSymbol text: String) {
        input.typeLiteral(text)
        if !isSymbolPanelLocked {
            page = traits.startPage
        }
        render()
    }

    func symbolPanel(_ panel: SymbolPanelView, didSelectCategory category: SymbolCategory) {
        symbolCategory = category
        render()
    }

    func symbolPanelDidToggleLock(_ panel: SymbolPanelView) {
        isSymbolPanelLocked.toggle()
        render()
    }

    func symbolPanelDidTapBack(_ panel: SymbolPanelView) {
        page = traits.startPage
        isSymbolPanelLocked = false
        render()
    }

    func symbolPanelDidTriggerBackspace(_ panel: SymbolPanelView) {
        input.backspace()
    }

    func symbolPanelDidTouchDown(_ panel: SymbolPanelView) {
        ensureSettingsLoaded()
        feedback.keyDown()
    }
}

// MARK: - 剪贴板面板

extension KeyboardViewController: ClipboardPanelDelegate {
    func clipboardPanel(_ panel: ClipboardPanelView, didSelect text: String) {
        // 面板只占按键区，上屏后不收起：连续粘贴几条更顺手
        insertPanelText(text)
    }

    func clipboardPanel(_ panel: ClipboardPanelView, didDelete id: UUID) {
        guard clipboardStore.remove(id: id) else { return }
        markAutoSyncDirty()
        refreshClipboardPanel()
    }

    func clipboardPanel(_ panel: ClipboardPanelView, didTogglePin id: UUID) {
        clipboardStore.togglePin(id: id)
        markAutoSyncDirty()
        refreshClipboardPanel()
    }

    func clipboardPanelDidTapClear(_ panel: ClipboardPanelView) {
        guard clipboardStore.removeAll() else { return }
        markAutoSyncDirty()
        refreshClipboardPanel()
    }

    func clipboardPanelDidRequestDismiss(_ panel: ClipboardPanelView) {
        // 页脚上滑：和再点一次工具栏剪贴板键等效，收起面板
        guard rootView.toolPanel == .clipboard else { return }
        rootView.toolPanel = nil
        render()
    }

    func clipboardPanelDidTouchDown(_ panel: ClipboardPanelView) {
        feedback.keyDown()
    }
}

// MARK: - 常用语面板

extension KeyboardViewController: PhrasePanelDelegate {
    func phrasePanel(_ panel: PhrasePanelView, didSelect phrase: Phrase) {
        // 隐私别名只影响显示，上屏仍用正文
        insertPanelText(phrase.text)
    }

    func phrasePanel(_ panel: PhrasePanelView, didDelete phrase: Phrase) {
        let phrases = PhraseStore.loadForKeyboard(overrideURL: EngineFactory.phrasesOverrideURL)
        let remaining = phrases.filter { $0.id != phrase.id }
        _ = PhraseStore.saveFromKeyboard(remaining, overrideURL: EngineFactory.phrasesOverrideURL)
        markAutoSyncDirty()
        refreshPhrasePanel()
    }

    func phrasePanel(_ panel: PhrasePanelView, didTapEdit phrase: Phrase) {
        startPhraseEditing(phrase)
    }

    func phrasePanelDidTapAdd(_ panel: PhrasePanelView) {
        startPhraseEditing(nil)
    }

    func phrasePanelDidRequestDismiss(_ panel: PhrasePanelView) {
        // 页脚上滑：和再点一次工具栏常用语键等效，收起面板
        guard rootView.toolPanel == .phrase else { return }
        rootView.toolPanel = nil
        render()
    }

    func phrasePanelDidTouchDown(_ panel: PhrasePanelView) {
        feedback.keyDown()
    }
}

// MARK: - 词条管理

extension KeyboardViewController: UserWordPanelDelegate {
    func userWordPanel(_ panel: UserWordPanelView, didSelect word: IMEUserWord) {
        // 面板不收起来，一次可以连着插几条（与常用语、剪贴板一致）
        input.commitExternalText(word.text)
        render()
    }

    func userWordPanel(_ panel: UserWordPanelView, didDelete word: IMEUserWord) {
        deleteUserWord(word)
    }

    func userWordPanelDidTapAdd(_ panel: UserWordPanelView) {
        startUserWordEditing(fromSettings: false)
    }

    func userWordPanelDidTapClose(_ panel: UserWordPanelView) {
        rootView.toolPanel = nil
        render()
    }

    func userWordPanelDidRequestDismiss(_ panel: UserWordPanelView) {
        // 页脚上滑：和点「完成」等效，收起面板
        guard rootView.toolPanel == .userWords else { return }
        rootView.toolPanel = nil
        render()
    }

    func userWordPanelDidTouchDown(_ panel: UserWordPanelView) {
        feedback.keyDown()
    }
}

// MARK: - 常用语编辑（键盘内复用自己这盘键输入）

extension KeyboardViewController {
    /// 进入编辑：把 input.output 换成假输入框，拼音解码/候选/退格/空格全走原路，只是文字落进缓冲
    private func startPhraseEditing(_ phrase: Phrase?) {
        // 宿主那边还挂着的半截拼音先落地上屏，再切通道；否则它会在切换后被写进编辑缓冲
        input.resetComposition()
        let capture = EditingBufferOutput()
        capture.onChange = { [weak self] in self?.refreshPhraseEditor() }
        phraseEditing = capture
        phraseDraftID = phrase?.id ?? UUID()
        phraseDraftText = phrase?.text ?? ""
        phraseDraftAlias = phrase?.trimmedAlias ?? ""
        phraseField = .text
        capture.replace(with: phraseDraftText)
        input.output = capture
        input.hostTextDidChange()
        rootView.isEditingPhrase = true
        // 编辑栏是 isEditingPhrase 置位时才懒加载的，这里先灌一次草稿，
        // 否则要等用户敲一下触发 onChange 才会显示已有内容
        refreshPhraseEditor()
        render()
    }

    /// 切换「编正文 / 编别名」：把当前栏写回草稿，再把另一栏装进缓冲
    private func switchPhraseField(to field: PhraseEditorBar.Field) {
        guard field != phraseField, phraseEditing != nil else { return }
        commitPhraseFieldBuffer()
        phraseField = field
        phraseEditing?.replace(with: field == .text ? phraseDraftText : phraseDraftAlias)
        input.hostTextDidChange()
        refreshPhraseEditor()
    }

    private func commitPhraseFieldBuffer() {
        guard let capture = phraseEditing else { return }
        if phraseField == .text {
            phraseDraftText = capture.text
        } else {
            phraseDraftAlias = capture.text
        }
    }

    private func refreshPhraseEditor() {
        guard rootView.isEditingPhrase, let capture = phraseEditing else { return }
        var text = phraseDraftText
        var alias = phraseDraftAlias
        if phraseField == .text {
            text = capture.text
        } else {
            alias = capture.text
        }
        rootView.phraseEditor.apply(.init(
            text: text,
            alias: alias,
            field: phraseField,
            landscape: rootView.landscape
        ))
    }

    private func savePhraseEditing() {
        guard phraseEditing != nil else { return }
        commitPhraseFieldBuffer()
        let text = phraseDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let alias = phraseDraftAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        var phrases = PhraseStore.loadForKeyboard(overrideURL: EngineFactory.phrasesOverrideURL)
        let entry = Phrase(id: phraseDraftID, text: text, alias: alias.isEmpty ? nil : alias)
        if let index = phrases.firstIndex(where: { $0.id == phraseDraftID }) {
            phrases[index] = entry
        } else {
            phrases.insert(entry, at: 0)
        }
        PhraseStore.saveFromKeyboard(phrases, overrideURL: EngineFactory.phrasesOverrideURL)
        markAutoSyncDirty()
        endPhraseEditing()
        refreshPhrasePanel()
        render()
    }

    private func cancelPhraseEditing() {
        guard phraseEditing != nil else { return }
        endPhraseEditing()
        refreshPhrasePanel()
        render()
    }

    /// 退出编辑：先把组合排空再换回宿主通道，否则排空时落地的在途字母会写进宿主输入框
    private func endPhraseEditing() {
        guard phraseEditing != nil else { return }
        input.resetComposition()
        phraseEditing?.onChange = nil
        phraseEditing = nil
        input.output = proxyOutput
        input.hostTextDidChange()
        rootView.isEditingPhrase = false
    }

    // MARK: - 添加词条 / 词条管理

    private func refreshUserWordPanel() {
        let engine = input.ensureEngine()
        // 列全部个人词条（手动添加 + 打字学来的）：只列手动的话，用户只能看到自己加过的英文词，
        // 中文输入记录学来的词一个都看不见。词库最多两万条，面板只列最近的一批
        let list = engine.listUserEntries(limit: Self.userWordPanelLimit)
        rootView.userWordPanel.apply(.init(
            words: list.words,
            total: list.total,
            landscape: rootView.landscape
        ))
    }

    /// 词条管理面板最多列多少条（按最近使用倒序取前面的）
    private static let userWordPanelLimit = 300

    /// 进入「添加词条」录入。`fromSettings` 为 true 表示从快捷设置磁贴进来（结束后回快捷设置），
    /// false 表示从词条管理面板的「新增」进来（结束后回面板）。
    ///
    /// 录入期间把 `input.output` 换成编辑缓冲，复用自己这盘键输入：
    /// 编码栏走原样输入（`input.insertsRawText = true`，字母直接写进缓冲，不进中文解码）；
    /// 词栏走正常输入法（中文选候选、英文选原样候选，也可以切英文直通直接打大小写）。
    private func startUserWordEditing(fromSettings: Bool) {
        ensureSettingsLoaded()
        // 正在组合的拼音先记下来当编码预填（全拼 ni'hao → nihao；双拼按键串同样去掉分隔符），
        // 再清掉组合、切到编辑缓冲 —— 否则它会在切换后被写进编辑缓冲
        let prefill = UserWordDraft.normalizedCode(input.view.preeditText)
        input.resetComposition()
        setSettingsExpanded(false)
        endPhraseEditing()
        if fromSettings {
            rootView.toolPanel = nil
        }
        wordEditingFromSettings = fromSettings
        let capture = EditingBufferOutput()
        capture.onChange = { [weak self] in self?.handleUserWordBufferChange() }
        userWordEditing = capture
        wordDraftCode = prefill
        wordDraftWord = ""
        wordField = .code
        wordCaseMode = nil
        wordMessage = nil
        capture.replace(with: wordDraftCode)
        input.output = capture
        input.insertsRawText = true
        input.hostTextDidChange()
        rootView.isEditingUserWord = true
        // 录入栏是 isEditingUserWord 置位时才懒加载的，先灌一次预填编码，避免空白要点一下才出
        refreshUserWordEditor()
        render()
    }

    /// 切换「编编码 / 编词条」：把缓冲里那栏写回草稿，再把另一栏装进缓冲
    private func switchUserWordField(to field: UserWordEditorBar.Field) {
        guard field != wordField, userWordEditing != nil else { return }
        // 词栏里还有没选完的拼音：先按当前首选落地，别让刚敲的字母凭空消失
        if input.isComposing { _ = input.commitCompositionIfNeeded() }
        commitUserWordFieldBuffer()
        wordField = field
        userWordEditing?.replace(with: field == .code ? wordDraftCode : wordDraftWord)
        input.insertsRawText = field == .code
        wordMessage = nil
        // 换栏等于换了上文：引擎要按新的内容重排候选
        input.hostTextDidChange()
        refreshUserWordEditor()
    }

    /// 把编辑缓冲里的内容写回当前这一栏的草稿
    private func commitUserWordFieldBuffer() {
        guard let capture = userWordEditing else { return }
        if wordField == .code {
            wordDraftCode = capture.text
        } else {
            wordDraftWord = capture.text
        }
    }

    /// 编辑缓冲内容变了（打字 / 选候选 / 切栏 / 大小写转换）：按档位转换后重画录入栏
    private func handleUserWordBufferChange() {
        guard let capture = userWordEditing else { return }
        // 选了大小写档位时，新打进来的字母也按档位转换（先选 Aa 再打 github → Github）
        if wordField == .word, let mode = wordCaseMode {
            let converted = UserWordDraft.applying(mode, to: capture.text)
            if converted != capture.text {
                capture.replace(with: converted)
                return  // replace 会再触发一次 onChange，下一拍统一刷新
            }
        }
        refreshUserWordEditor()
    }

    private func refreshUserWordEditor() {
        guard rootView.isEditingUserWord, let capture = userWordEditing else { return }
        var code = wordDraftCode
        var word = wordDraftWord
        if wordField == .code {
            code = capture.text
        } else {
            word = capture.text
        }
        rootView.userWordEditor.apply(.init(
            code: code,
            word: word,
            field: wordField,
            caseMode: wordCaseMode,
            message: wordMessage,
            landscape: rootView.landscape
        ))
    }

    /// 段控件切大小写档位：整词按档位转换；之后打进来的字母也按这个档位走
    private func applyUserWordCaseMode(_ mode: UserWordDraft.CaseMode) {
        guard userWordEditing != nil else { return }
        if input.isComposing { _ = input.commitCompositionIfNeeded() }
        commitUserWordFieldBuffer()
        wordDraftWord = UserWordDraft.applying(mode, to: wordDraftWord)
        wordCaseMode = mode
        wordMessage = nil
        if wordField == .word { userWordEditing?.replace(with: wordDraftWord) }
        refreshUserWordEditor()
    }

    /// 点词条里的某个字母：只切换它自己的大小写（GitHub 这类驼峰词），段控件转为「自定义」
    private func toggleUserWordLetterCase(at index: Int) {
        guard userWordEditing != nil else { return }
        commitUserWordFieldBuffer()
        let toggled = UserWordDraft.togglingCase(wordDraftWord, at: index)
        guard toggled != wordDraftWord else { return }
        wordDraftWord = toggled
        wordCaseMode = nil
        wordMessage = nil
        if wordField == .word { userWordEditing?.replace(with: wordDraftWord) }
        refreshUserWordEditor()
    }

    private func saveUserWordEditing() {
        guard userWordEditing != nil else { return }
        // 词栏里还有没选完的拼音：先按当前首选落地再校验
        if input.isComposing { _ = input.commitCompositionIfNeeded() }
        commitUserWordFieldBuffer()
        let code = wordDraftCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let word = wordDraftWord.trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = UserWordDraft.validationError(code: code, word: word) {
            wordMessage = error
            refreshUserWordEditor()
            return
        }
        let engine = input.ensureEngine()
        guard engine.addUserWord(code: UserWordDraft.normalizedCode(code), text: word) else {
            wordMessage = "添加失败，请检查编码与词条"
            refreshUserWordEditor()
            return
        }
        markAutoSyncDirty()
        let fromSettings = wordEditingFromSettings
        endUserWordEditing()
        if rootView.toolPanel == .userWords {
            refreshUserWordPanel()
            render()
        } else if fromSettings {
            // 回到快捷设置，在状态行提示一句
            setSettingsExpanded(true)
            panelNotice = "已添加词条：\(word)"
            render()
        } else {
            render()
        }
    }

    private func cancelUserWordEditing() {
        guard userWordEditing != nil else { return }
        let fromSettings = wordEditingFromSettings
        endUserWordEditing()
        if rootView.toolPanel == .userWords {
            refreshUserWordPanel()
            render()
        } else if fromSettings {
            setSettingsExpanded(true)
            render()
        } else {
            render()
        }
    }

    /// 退出添加词条：**先**把组合排空再换回宿主通道，否则排空时落地的在途字母会写进宿主输入框
    private func endUserWordEditing() {
        guard userWordEditing != nil else { return }
        input.resetComposition()
        input.insertsRawText = false
        userWordEditing?.onChange = nil
        userWordEditing = nil
        wordMessage = nil
        wordEditingFromSettings = false
        input.output = proxyOutput
        // 上文重新按宿主输入框来
        input.hostTextDidChange()
        rootView.isEditingUserWord = false
    }

    private func deleteUserWord(_ word: IMEUserWord) {
        let engine = input.ensureEngine()
        guard engine.removeUserWord(code: word.code, text: word.text) else { return }
        markAutoSyncDirty()
        refreshUserWordPanel()
    }
}

// MARK: - WebDAV 同步（设置 / 常用语 / 剪贴板 / 用户词）

extension KeyboardViewController: SyncConfigViewDelegate {
    func syncConfigViewDidTapFinish(_ view: SyncConfigView, config: SyncConfig) {
        feedback.keyDown()
        saveSyncConfig(config)
        autoSyncFailureCount = 0
        autoSyncNextAllowedAt = nil
        autoSyncDirtyAt = config.autoSync ? Date() : nil
        exitSyncConfigMode()
    }

    func syncConfigView(_ view: SyncConfigView, didRequestTest config: SyncConfig) {
        feedback.keyDown()
        runSyncTest(config)
    }

    func syncConfigView(_ view: SyncConfigView, didRequestSync config: SyncConfig) {
        feedback.keyDown()
        runSyncNow(config)
    }

    // MARK: - 同步数据页：输入框编辑动作（长按菜单 / 键盘划动共用）

    private func handleSyncEditAction(_ action: SyncConfigView.EditMenuAction) {
        let panel = rootView.syncConfig
        switch action {
        case .selectAll:
            guard panel.hasActiveField else { return }
            if panel.selectAllText() {
                feedback.keyDown()
                showTransientNotice("已选中全文 \(panel.activeFieldText().count) 字，可直接输入或粘贴覆盖")
            } else {
                showTransientNotice("输入框里没有可全选的文字")
            }
        case .paste:
            guard panel.hasActiveField else { return }
            guard effectiveHasFullAccess else {
                showTransientNotice("请在系统键盘设置里开启「允许完全访问」")
                return
            }
            guard let text = UIPasteboard.general.string, !text.isEmpty else {
                showTransientNotice("剪贴板里没有文字")
                return
            }
            panel.pasteText(text)
            feedback.keyDown()
            showTransientNotice("已粘贴 \(text.count) 个字")
        case .copy:
            guard panel.hasActiveField else { return }
            guard let text = panel.copyText() else {
                showTransientNotice("输入框里没有可复制的文字")
                return
            }
            guard effectiveHasFullAccess else {
                showTransientNotice("请在系统键盘设置里开启「允许完全访问」")
                return
            }
            UIPasteboard.general.string = text
            feedback.keyDown()
            showTransientNotice("已复制 \(text.count) 个字")
        case .cut:
            guard panel.hasActiveField else { return }
            guard let text = panel.copyText() else {
                showTransientNotice("输入框里没有可剪切的文字")
                return
            }
            guard effectiveHasFullAccess else {
                showTransientNotice("请在系统键盘设置里开启「允许完全访问」")
                return
            }
            UIPasteboard.general.string = text
            _ = panel.cutText()
            feedback.keyDown()
            showTransientNotice("已剪切 \(text.count) 个字")
        }
    }

    private func enterSyncConfigMode() {
        panelNotice = nil
        ensureSettingsLoaded()
        if input.isComposing { _ = input.clearComposition() }
        setSettingsExpanded(false)
        endPhraseEditing()
        endUserWordEditing()
        rootView.toolPanel = nil
        page = .letters
        shift.reset()
        syncConfig = SyncConfig.load()
        syncBusy = false
        rootView.isSyncConfigMode = true
        rootView.syncConfig.configure(
            config: syncConfig,
            hasFullAccess: effectiveHasFullAccess,
            busy: false,
            status: syncStatusText(for: syncConfig)
        )
        rootView.updateHeight(landscape: rootView.landscape, unfolded: rootView.unfolded, width: view.bounds.width)
        render()
    }

    private func exitSyncConfigMode() {
        rootView.isSyncConfigMode = false
        rootView.updateHeight(landscape: rootView.landscape, unfolded: rootView.unfolded, width: view.bounds.width)
        render()
    }

    private func syncStatusText(for config: SyncConfig) -> String {
        if config.lastResult.isEmpty {
            return effectiveHasFullAccess
                ? "填写 https 地址、账号与同步加密口令，勾选数据后点「同步」"
                : "同步需开启「允许完全访问」；当前可先填写并保存配置"
        }
        if config.lastSyncAt > 0 {
            let formatter = DateFormatter()
            formatter.dateFormat = "MM-dd HH:mm"
            let date = Date(timeIntervalSince1970: config.lastSyncAt)
            return "上次同步 \(formatter.string(from: date)) · \(config.lastResult)"
        }
        return config.lastResult
    }

    private func saveSyncConfig(_ config: SyncConfig) {
        var value = config
        if value.lastSyncAt == 0 { value.lastSyncAt = syncConfig.lastSyncAt }
        if value.lastResult.isEmpty { value.lastResult = syncConfig.lastResult }
        value.save()
        syncConfig = value
    }

    private func updateSyncPanel(status: String, busy: Bool) {
        rootView.syncConfigIfLoaded?.setStatus(status, busy: busy)
    }

    // MARK: - 自动同步

    private func startAutoSyncTimer() {
        autoSyncTimer?.invalidate()
        autoSyncTimer = nil
        let timer = Timer(timeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.autoSyncTick()
        }
        timer.tolerance = 1.0
        RunLoop.main.add(timer, forMode: .common)
        autoSyncTimer = timer
        // 呼出键盘后稍等首帧与设置加载完成，再检查一次是否需要同步
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.autoSyncTick()
        }
    }

    private func stopAutoSyncTimer() {
        autoSyncTimer?.invalidate()
        autoSyncTimer = nil
    }

    /// 本地常用语 / 剪贴板 / 用户词 / 设置发生变化：自动同步会在 5 秒防抖后静默执行
    private func markAutoSyncDirty() {
        guard !isApplyingSyncOutcome else { return }
        autoSyncDirtyAt = Date()
    }

    /// 打开剪贴板 / 常用语面板时立即同步一次：不等 5 秒防抖与 5 分钟周期，
    /// 面板内容会在同步完成后由 applySyncOutcome 刷新。
    private func triggerSyncOnPanelOpen() {
        guard isVisible, !appearSetupPending, !syncBusy, !autoSyncInFlight else { return }
        guard !rootView.isSyncConfigMode, !input.isComposing else { return }
        guard effectiveHasFullAccess else { return }
        let config = SyncConfig.load()
        syncConfig = config
        guard config.autoSync, config.isValid, config.hasAnyCategorySelected else { return }
        startAutoSync(config)
    }

    /// 定时检查：仅键盘可见、未在同步页、未组字、已开启完全访问且配置有效时执行。
    /// 触发条件：本地数据变化满 5 秒，或距上次成功同步满 5 分钟。
    private func autoSyncTick() {
        guard isVisible, !appearSetupPending, !syncBusy, !autoSyncInFlight else { return }
        guard !rootView.isSyncConfigMode, !input.isComposing else { return }
        guard effectiveHasFullAccess else { return }
        let config = SyncConfig.load()
        syncConfig = config
        guard config.autoSync, config.isValid, config.hasAnyCategorySelected else { return }
        let now = Date()
        if let next = autoSyncNextAllowedAt, now < next { return }
        let periodicDue: Bool
        if config.lastSyncAt <= 0 {
            periodicDue = true
        } else {
            periodicDue = now.timeIntervalSince(Date(timeIntervalSince1970: config.lastSyncAt)) >= 300
        }
        let dirtyDue: Bool
        if let dirtyAt = autoSyncDirtyAt {
            dirtyDue = now.timeIntervalSince(dirtyAt) >= 5
        } else {
            dirtyDue = false
        }
        guard periodicDue || dirtyDue else { return }
        startAutoSync(config)
    }

    private func startAutoSync(_ config: SyncConfig) {
        guard !syncBusy, !autoSyncInFlight, !input.isComposing else { return }
        ensureSettingsLoaded()
        let engine = input.ensureEngine()
        let snapshot = SyncLocalSnapshot(
            settings: settings,
            phrases: PhraseStore.loadForKeyboard(overrideURL: EngineFactory.phrasesOverrideURL),
            clipboard: clipboardStore.entries,
            userWords: engine.listUserWords()
        )
        let state = SyncState.load()
        autoSyncInFlight = true
        autoSyncDirtyAt = nil
        DispatchQueue.global(qos: .utility).async {
            let result = SyncEngine.sync(config: config, snapshot: snapshot, state: state)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.autoSyncInFlight = false
                switch result {
                case .success(let outcome):
                    self.applySyncOutcome(outcome)
                    outcome.state.save()
                    var updated = SyncConfig.load()
                    updated.lastSyncAt = Date().timeIntervalSince1970
                    updated.lastResult = outcome.summary
                    updated.save()
                    self.syncConfig = updated
                    self.autoSyncFailureCount = 0
                    self.autoSyncNextAllowedAt = nil
                    self.rootView.syncConfigIfLoaded?.setStatus(outcome.summary, busy: false)
                    self.render()
                case .failure(let error):
                    var updated = SyncConfig.load()
                    updated.lastResult = "同步失败：\(error.message)"
                    updated.save()
                    self.syncConfig = updated
                    self.autoSyncFailureCount += 1
                    let delays: [TimeInterval] = [60, 120, 300, 600]
                    let delay = delays[min(self.autoSyncFailureCount, delays.count) - 1]
                    self.autoSyncNextAllowedAt = Date().addingTimeInterval(delay)
                    self.rootView.syncConfigIfLoaded?.setStatus(error.message, busy: false)
                }
            }
        }
    }

    private func runSyncTest(_ config: SyncConfig) {
        let value = config
        guard value.isValid else {
            updateSyncPanel(status: "请填写 https WebDAV 地址、账号和同步加密口令", busy: false)
            return
        }
        guard effectiveHasFullAccess else {
            updateSyncPanel(status: "同步需开启「允许完全访问」", busy: false)
            return
        }
        guard !syncBusy, !autoSyncInFlight else { return }
        saveSyncConfig(value)
        syncBusy = true
        updateSyncPanel(status: "正在测试连接…", busy: true)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = SyncEngine.testConnection(value)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.syncBusy = false
                switch result {
                case .success:
                    self.updateSyncPanel(status: "连接成功，可以开始同步", busy: false)
                case .failure(let error):
                    self.updateSyncPanel(status: error.message, busy: false)
                }
            }
        }
    }

    private func runSyncNow(_ config: SyncConfig) {
        let value = config
        guard value.isValid else {
            updateSyncPanel(status: "请填写 https WebDAV 地址、账号和同步加密口令", busy: false)
            return
        }
        guard effectiveHasFullAccess else {
            updateSyncPanel(status: "同步需开启「允许完全访问」", busy: false)
            return
        }
        guard value.hasAnyCategorySelected else {
            updateSyncPanel(status: "请至少勾选一项要同步的数据", busy: false)
            return
        }
        guard !syncBusy, !autoSyncInFlight else { return }
        saveSyncConfig(value)
        ensureSettingsLoaded()
        if input.isComposing { _ = input.clearComposition() }
        let engine = input.ensureEngine()
        let snapshot = SyncLocalSnapshot(
            settings: settings,
            phrases: PhraseStore.loadForKeyboard(overrideURL: EngineFactory.phrasesOverrideURL),
            clipboard: clipboardStore.entries,
            userWords: engine.listUserWords()
        )
        let state = SyncState.load()
        syncBusy = true
        updateSyncPanel(status: "正在同步…", busy: true)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = SyncEngine.sync(config: value, snapshot: snapshot, state: state)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.syncBusy = false
                switch result {
                case .success(let outcome):
                    self.applySyncOutcome(outcome)
                    outcome.state.save()
                    var updated = value
                    updated.lastSyncAt = Date().timeIntervalSince1970
                    updated.lastResult = outcome.summary
                    updated.save()
                    self.syncConfig = updated
                    self.autoSyncDirtyAt = nil
                    self.autoSyncFailureCount = 0
                    self.autoSyncNextAllowedAt = nil
                    self.updateSyncPanel(status: outcome.summary, busy: false)
                    self.render()
                case .failure(let error):
                    var updated = value
                    updated.lastResult = "同步失败：\(error.message)"
                    updated.save()
                    self.syncConfig = updated
                    self.autoSyncFailureCount += 1
                    let delays: [TimeInterval] = [60, 120, 300, 600]
                    let delay = delays[min(self.autoSyncFailureCount, delays.count) - 1]
                    self.autoSyncNextAllowedAt = Date().addingTimeInterval(delay)
                    self.updateSyncPanel(status: error.message, busy: false)
                }
            }
        }
    }

    private func applySyncOutcome(_ outcome: SyncOutcome) {
        isApplyingSyncOutcome = true
        defer { isApplyingSyncOutcome = false }
        if let newSettings = outcome.settings {
            settings = newSettings
            settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
            input.apply(settings)
            input.ensureEngine()
            ai.apply(settings)
            feedback.configure(settings: settings, hasFullAccess: hasFullAccess)
        }
        if let phrases = outcome.phrases {
            _ = PhraseStore.saveFromKeyboard(phrases, overrideURL: EngineFactory.phrasesOverrideURL)
            if rootView.toolPanel == .phrase { refreshPhrasePanel() }
        }
        if let clipboard = outcome.clipboard {
            clipboardStore.replaceEntries(clipboard)
            if rootView.toolPanel == .clipboard { refreshClipboardPanel() }
        }
        if !outcome.userWordsToAdd.isEmpty || !outcome.userWordsToRemove.isEmpty {
            let engine = input.ensureEngine()
            for word in outcome.userWordsToRemove {
                _ = engine.removeUserWord(code: word.code, text: word.text)
            }
            for word in outcome.userWordsToAdd {
                _ = engine.addUserWord(code: word.code, text: word.text)
            }
            if rootView.toolPanel == .userWords { refreshUserWordPanel() }
        }
    }
}
