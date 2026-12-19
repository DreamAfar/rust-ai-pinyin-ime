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
    /// AI 控制器与暂存快照均按需懒创建：控制器 `init` / `loadView` / 冷启动 `viewWillAppear` 阶段不触碰
    /// `LocalModelCoordinator.shared`、`AppleChoiceModel`、`AppGroup`（`containermanagerd` XPC）或磁盘路径
    private var aiStorage: AIController?
    private var ai: AIController {
        if let existing = aiStorage { return existing }
        let created = AIController()
        created.onStatusChange = { [weak self] text in
            guard let self else { return }
            let loadedNow = created.localLoader.state == .loaded
            let localJustLoaded = loadedNow && !self.localModelWasLoaded
            self.localModelWasLoaded = loadedNow
            // 星语模型降级 / 失败时，把含失败原因的一行放到快捷设置的提示位，
            // 方便直接看出 tree_lm 到底为什么没加载 GPT-2（工具条平时不放长文本）。
            if self.settings.aiMode == .nova,
               self.panelNotice == nil || self.panelNotice?.hasPrefix("已切换") == true,
               text.contains("回退") || text.contains("加载失败"),
               let reason = text.firstIndex(of: "[") {
                self.panelNotice = String(text[reason...])
            }
            if localJustLoaded, self.input.isComposing {
                self.input.requestAIRefresh()
            }
            self.render()
        }
        aiStorage = created
        return created
    }

    private var voiceStorage: VoiceInputController?
    /// 编码行与候选栏共用栅格、滚动联动，只绑一次。
    private var novaScrollSyncBound = false
    private lazy var voicePolisher = AppleVoicePolisher()
    private var voice: VoiceInputController {
        if let existing = voiceStorage { return existing }
        let created = VoiceInputController(
            makeSession: { delegate in
                AuxBridgeLoader.shared()?.makeVoiceSession(delegate: delegate)
            },
            availableMemory: { Int(os_proc_available_memory()) },
            evictHeavyModels: { [weak self] in
                if let ai = self?.aiStorage {
                    ai.didReceiveMemoryWarning()
                } else {
                    LocalModelCoordinator.shared.evictAllForMemoryWarning()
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
            }
        )
        created.onChange = { [weak self] in self?.render() }
        created.onLevel = { [weak self] level in self?.rootView.voicePanelIfLoaded?.setLevel(level) }
        created.onCommit = { [weak self] text in self?.input.commitVoiceTranscript(text) }
        voiceStorage = created
        return created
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
    private var panelNotice: String?
    /// 浮动提示条：划动动作被挡下时（没开完全访问、没选中文字、剪贴板是空的）用它说话。
    /// 键盘扩展里弹不出 UIAlertController，只能自己在键盘上方浮一行字
    private var noticeLabel: UILabel?
    private var noticeHideWork: DispatchWorkItem?
    /// 「全选」在宿主给不出选区时记下的全文。紧接的复制、剪切拿它顶替选区，
    /// 用之前先比对输入框当前文字还是不是这一份（改过就不算数）。
    private var fullSelectionBuffer: String?
    /// 组字重绘（全选第三档）成功后记下的全文。正文此时是一段 marked text，宿主可能在用户点击文本时丢弃它。
    /// 键盘自己写文档会经 `proxyOutput.onWrite` 清掉本标志，所以它还非 nil 时的 `textDidChange` 必是宿主动的文档。
    private var remarkedSelectionText: String?
    /// 键盘当前是否处在显示周期内（viewDidAppear 到 viewWillDisappear 之间）
    private var isVisible = false
    private var didRegisterWithCoordinator = false
    /// `viewWillAppear` 到 `viewDidAppear` 异步收尾完成期间置为 true，避免同步到达的 `NSExtensionHostDidBecomeActive` 重复加载设置与引擎
    private var appearSetupPending = false
    /// 键盘在可见状态下经历过宿主失活（下拉控制中心 / 切后台但未走 viewWillDisappear）：
    /// 只有这种真正从失活切回的场景才需要由 `hostDidBecomeActive` 补做设置与模型恢复，正常呼出末尾迟到的通知不重复执行
    private var resignedWhileVisible = false
    /// 本轮输入是否进入过组合态：只在组合结束瞬间按需清理暂存快照，空闲态每次 `render()` 不再做磁盘 `stat`
    private var hadActiveComposition = false
    /// 本地模型上一次状态回调时是否已加载：只在「刚加载好」那一下请求按 AI 重排
    private var localModelWasLoaded = false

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

    // MARK: - 内存占用显示（诊断）

    /// 状态栏是否显示内存占用。点工具栏上的芯片按钮切换。
    ///
    /// 不放进 `IMESettings`：那是 App 写进 App Group 的共享配置，加字段要处理旧 JSON 的
    /// `Codable` 兼容；这个开关纯属本机诊断，没有跨 App 同步的必要。
    /// 调试构建默认开着（以前是 `#if DEBUG` 无条件显示），正式构建默认关着。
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
    /// 内存数字每秒都在变，而 `render()` 只在按键时才跑：开着显示时单独挂一个 1 秒的定时器
    private var memoryTicker: Timer?

    /// 剪贴板历史。存在键盘自己的容器里（没开「允许完全访问」也能写），面板打开时才读写
    private let clipboardStore = ClipboardStore()

    /// 往宿主输入框写字的默认通道。编辑常用语时会临时换成 `phraseEditing`，
    /// 让拼音解码、候选、退格全落进编辑缓冲而不是宿主
    private lazy var proxyOutput: ProxyTextOutput = {
        let output = ProxyTextOutput(controller: self)
        // 键盘自己写文档就是一次主动操作：组字全选态到此结束，不再把它当宿主丢弃去恢复。
        output.onWrite = { [weak self] in self?.remarkedSelectionText = nil }
        return output
    }()
    /// 非 nil 表示正在键盘里编辑常用语
    private var phraseEditing: EditingBufferOutput?
    /// 编辑中的草稿：`text` / `alias` 两栏，编辑缓冲里只放当前这一栏
    private var phraseDraftID = UUID()
    private var phraseDraftText = ""
    private var phraseDraftAlias = ""
    private var phraseField: PhraseEditorBar.Field = .text

    /// 非 nil 表示正在「添加词条」录入栏里编辑
    private var userWordEditing: EditingBufferOutput?
    /// 录入中的草稿：编码 / 词两栏，编辑缓冲里只放当前这一栏
    private var wordDraftCode = ""
    private var wordDraftWord = ""
    private var wordField: UserWordEditorBar.Field = .code
    /// 段控件选中的大小写档位；nil 表示逐字改过、属于自定义大小写
    private var wordCaseMode: UserWordDraft.CaseMode?
    /// 保存校验失败的提示；改动输入或切换栏时清掉
    private var wordMessage: String?
    /// 这次录入是从快捷设置磁贴进来的（结束后回快捷设置）；否则回词条管理面板
    private var wordEditingFromSettings = false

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
        if didRegisterWithCoordinator {
            LocalModelCoordinator.shared.controllerDidDisappear(ObjectIdentifier(self))
        }
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        EngineFactory.disposeAsync(input.takeEngineForAsyncDispose())
    }

    // MARK: - 生命周期

    // 试过 `preferredScreenEdgesDeferringSystemGestures = [.left, .right]`（d6），
    // 想让左右边缘的系统手势门控「多滑一次」、把第一次触摸让给键盘 —— **实测无效**。
    // 键盘扩展是远程视图，这个属性由宿主窗口的根控制器决定，扩展里声明了也轮不到它。
    // 已撤掉：留着只会让宿主 App 的左缘返回手势白多滑一次。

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
            // 新建出来就是设置里的字号，免得第一帧按标准字号排一遍再跳一次
            if let self { bar.setFontScale(CGFloat(self.settings.candidateFontScale.multiplier)) }
        }
        rootView.onCreateStrip = { [weak self] strip in
            strip.delegate = self
        }
        rootView.onCreateGrid = { [weak self] grid in
            grid.delegate = self
            if let self { grid.setFontScale(CGFloat(self.settings.candidateFontScale.multiplier)) }
        }
        rootView.onCreateSymbolPanel = { [weak self] panel in
            panel.delegate = self
        }
        rootView.onCreateSettingsPanel = { [weak self] panel in
            guard let self else { return }
            panel.delegate = self
            panel.installLinkHosts(in: self)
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
        }
        rootView.onCreateClipboardPanel = { [weak self] panel in
            panel.delegate = self
        }
        rootView.onCreatePhrasePanel = { [weak self] panel in
            panel.delegate = self
        }
        rootView.onCreatePhraseEditor = { [weak self] bar in
            guard let self else { return }
            bar.onCancel = { [weak self] in self?.cancelPhraseEditing() }
            bar.onSave = { [weak self] in self?.savePhraseEditing() }
            bar.onSelectField = { [weak self] field in self?.switchPhraseField(to: field) }
            bar.onTouchDown = { [weak self] in self?.feedback.keyDown() }
        }
        rootView.onCreateUserWordPanel = { [weak self] panel in
            panel.delegate = self
        }
        rootView.onCreateUserWordEditor = { [weak self] bar in
            guard let self else { return }
            bar.onCancel = { [weak self] in self?.cancelUserWordEditing() }
            bar.onSave = { [weak self] in self?.saveUserWordEditing() }
            bar.onSelectField = { [weak self] field in self?.switchUserWordField(to: field) }
            bar.onSelectCaseMode = { [weak self] mode in self?.applyUserWordCaseMode(mode) }
            bar.onToggleLetterCase = { [weak self] index in self?.toggleUserWordLetterCase(at: index) }
            bar.onTouchDown = { [weak self] in self?.feedback.keyDown() }
        }
        // 下面这几个工具栏回调都挂在按钮的 `.touchDown` 上（按下即响应，不等抬手）。
        //
        // 这里一律走 `scheduleRender()`：`.touchDown` 触发时这根手指的触摸序列还没走完
        // （up 还没到），同步重排视图有被 UIKit 判成触摸无效的风险。异步到下一个 runloop，
        // 触摸序列先正常结束，视觉上仍是「按下即变」（一帧，人眼看不出来）。
        //
        // 注意：这条**不是**「点齿轮没反应」的根因。那一轮试过把 `render()` 换成
        // `scheduleRender()`，实测完全无效（读数一点没变）。一帧只有 16ms，而手指按住
        // 50~150ms，照样落在序列中途。真正的修复是把边缘按钮从屏幕边缘内缩 14pt，
        // 并让展开按钮搬出候选栏、不再靠负 frame 伸到父视图外 —— 见 `KeyboardRootView`。
        rootView.onToggleExpand = { [weak self] in
            self?.topBarDidToggleExpand()
        }
        rootView.toolbar.onToggleSettings = { [weak self] in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            self.voiceStorage?.cancel()
            self.setSettingsExpanded(!self.rootView.isSettingsExpanded)
            self.scheduleRender()
        }
        rootView.toolbar.onToggleVoice = { [weak self] in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            if self.voiceStorage?.isActive == true {
                self.voiceStorage?.finish()
            } else {
                self.setSettingsExpanded(false)
                self.voice.begin(hasFullAccess: self.effectiveHasFullAccess)
            }
            self.scheduleRender()
        }
        rootView.toolbar.onToggleSplit = { [weak self] in
            guard let self else { return }
            self.ensureSettingsLoaded()
            self.feedback.keyDown()
            self.settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
            // 展开内屏切的是折叠屏专用开关；直板机横屏切的是横屏专用开关
            if self.isUnfoldedDisplay {
                self.settings.splitUnfoldedKeyboard.toggle()
            } else {
                self.settings.splitLandscapeKeyboard.toggle()
            }
            self.settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
            self.scheduleRender()
        }
        rootView.toolbar.onDismiss = { [weak self] in self?.dismissKeyboard() }
        // 剪贴板 / 常用语：只占按键区，工具栏留在上面；再点同一颗键收起。
        // 两个面板互斥（都占按键区），开一个就把另一个关掉
        rootView.toolbar.onToggleClipboard = { [weak self] in
            guard let self else { return }
            self.feedback.keyDown()
            self.toggleToolPanel(.clipboard)
        }
        rootView.toolbar.onTogglePhrase = { [weak self] in
            guard let self else { return }
            self.feedback.keyDown()
            self.toggleToolPanel(.phrase)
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
        // 打字热路径的刷新合帧：按键 → 引擎解码 → onChange 在同一个 runloop 里同步走完，
        // 若这里直接 `render()`（四十几个键面重比 + 候选栏重排 + 状态行重算），主线程会整段被占住，
        // 期间到达的触摸事件（比如点「展开候选」）只能排队等，表现就是「点了没反应，要多点几次」。
        // 改成合帧后，解码与重绘拆成两个 runloop，触摸事件在两者之间就能被派发，按钮立刻有反应。
        input.onChange = { [weak self] in self?.scheduleRender() }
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
    }

    private func ensureSettingsLoaded() {
        if !hasLoadedSettings {
            reloadSettings()
        }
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
        // 上次退出时内存显示是开着的：把 1 秒的刷新定时器接回来
        syncMemoryTicker()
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
            if self.rootView.unfolded != self.isUnfoldedDisplay {
                self.rootView.unfolded = self.isUnfoldedDisplay
                self.render()
            }
            let settingsMs = KeyboardTrace.ms(since: settingsStart)
            if !self.input.isComposing {
                self.input.keyboardWillAppear()
            }
            self.restoreDeferredPendingCompositionIfNeeded()
            let engineStart = KeyboardTrace.now
            self.ensureEngineAndAI(deferColdLocalLoad: true)
            let engineMs = KeyboardTrace.ms(since: engineStart)
            if self.pendingCompositions.mayHaveEntries {
                self.pendingCompositions.purgeExpired()
            }
            let loaderState = self.aiStorage?.localLoader.state ?? .idle
            KeyboardTrace.event(
                "appear.ready",
                "+\(KeyboardTrace.ms(since: self.appearStartedAt))ms settings=\(settingsMs)ms engine=\(engineMs)ms ai=\(self.settings.aiMode.rawValue) model=\(loaderState)"
            )
            // 预热候选网格与快捷设置面板：首次创建（UICollectionView / SwiftUI 链接宿主）很贵，
            // 放在这里不阻塞首帧。之后展开/收起候选、展开/返回设置都只剩一次显隐切换，点一下就有反应。
            self.rootView.prewarmHeavyPanels()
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
        // 键盘收起来了：内存显示的 1 秒定时器停掉，别在后台空转
        memoryTicker?.invalidate()
        memoryTicker = nil
        voiceStorage?.cancel()
        // 收起键盘时放弃编辑（草稿不落盘），并把输出通道换回宿主
        endPhraseEditing()
        endUserWordEditing()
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
        let split = settings.splitKeyboardActive(unfolded: unfolded, landscape: landscape)
        rootView.landscape = landscape
        rootView.unfolded = unfolded
        rootView.updateHeight(landscape: landscape, unfolded: unfolded, width: view.bounds.width)
        if !rootView.keyboard.isConfigured
            || rootView.keyboard.config.showsGlobe != needsInputModeSwitchKey
            || rootView.keyboard.config.landscape != landscape
            || rootView.keyboard.config.split != split {
            render()
        }
        super.viewWillLayoutSubviews()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        if let ai = aiStorage {
            ai.didReceiveMemoryWarning()
        } else {
            LocalModelCoordinator.shared.evictAllForMemoryWarning()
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
            // 宿主换输入框了：编辑中的常用语作废（草稿本来就不该跟输入框走）
            // 同理作废组字全选态，避免把旧框内容恢复到新框
            remarkedSelectionText = nil
            endPhraseEditing()
            endUserWordEditing()
            // 换了输入框（或同一输入框在消失后重新获得焦点）：首帧前或异步收尾未完时不抢做磁盘/XPC
            let policy: RestorePolicy = (!isVisible || appearSetupPending) ? .deferAll : .immediate
            syncField(policy: policy)
        } else {
            // 同一个输入框：组字全选后宿主若丢弃了 marked text，正文会被清空，这里把全文写回。
            // 键盘自己写文档会先清标志，故标志还在就说明变化来自宿主，不会误伤用户主动输入/删除。
            restoreRemarkedSelectionIfDiscarded()
            hostInterrupted = false
            input.hostTextDidChange()
            // 合帧重画：宿主文字变化（包括自己上屏的回声）可能在触摸序列中途到达，
            // 同步 render() 会把主线程占住，触摸派发只能排队；放到下一拍不影响结果
            scheduleRender()
        }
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
        // 编辑常用语时的拼音属于编辑缓冲，不是宿主的未完成输入：存下来只会在回到这个输入框时
        // 把半截拼音还原到宿主里
        guard phraseEditing == nil else { return }
        guard let docID = documentID else { return }
        if let snapshot = input.compositionSnapshot() {
            pendingCompositions.save(snapshot, for: docID, traits: traits, contextBefore: input.context.text)
        } else if pendingDeferredRestore?.docID != docID {
            pendingCompositions.remove(for: docID)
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
                if pendingCompositions.hasExactEntry(for: newID) {
                    snapshot = pendingCompositions.take(
                        for: newID,
                        traits: newTraits,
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

    /// 打字热路径的合帧渲染闸门：`input.onChange` 高频触发，这里把它并进下一个 runloop，
    /// 让按键解码与画面重绘之间留出给触摸事件派发的空档。已排过就不再重复排队。
    private var renderScheduled = false
    /// 整句样式里展开的备选属于哪个词块；每次输入重绘都收起，避免整句变了还留着旧备选
    private var novaOpenedBlock: Int?
    /// 扇形候选态：十格 → 焦点块备选的映射。render 时按当前焦点块重建，弧滑期间保持不变。
    private var arcFanChoices: [(block: Int, alternative: IMECandidateAlternative)] = []
    /// 扇形候选态正在预览的格（nil = 无预览），松手/取消后清空
    private var arcFanPreviewSlot: Int?
    /// 触屏点音节后引擎已按「4 单字 + 2 词」重排，这里保留展示下标 → pager 下标的 1:1 映射
    private var novaLocalCandidateIndices: [Int] = []

    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.renderScheduled = false
            self.render()
        }
    }

    private func render() {
        guard isViewLoaded else { return }
        let renderStarted = KeyboardTrace.now
        defer {
            let cost = KeyboardTrace.ms(since: renderStarted)
            if cost >= 16 {
                KeyboardTrace.noteRender(costMs: cost)
                KeyboardTrace.event("render.slow", "cost=\(cost)ms")
            }
        }
        let composing = input.isComposing
        let chinese = input.isChineseMode
        let landscape = rootView.landscape
        let unfolded = rootView.unfolded
        let split = settings.splitKeyboardActive(unfolded: unfolded, landscape: landscape)
        let novaStyleEnabled = settings.candidateStyle == .nova

        var config = KeyboardView.Config()
        config.page = page
        config.chineseMode = chinese
        config.shift = shift.mode
        config.returnTitle = traits.returnKeyTitle(isComposing: composing)
        config.returnProminent = traits.returnKeyIsProminent && !composing
        config.showsGlobe = needsInputModeSwitchKey
        config.landscape = landscape
        config.split = split
        config.isComposing = composing
        // 按键气泡提示（按住键时键上方的放大气泡）：关掉后只保留键帽高亮，减少每次按下/滑键的重绘
        config.showsKeyPreview = settings.keyPreview
        // 字母键上划 / 下划绑哪套动作（设置 › 按键与手势）。表里只留一套「数字与符号」映射，
        // 这里决定它落到哪个方向、还是两个方向都不绑
        config.swipes = KeyboardLayout.Swipes(
            up: settings.swipeUpAction, down: settings.swipeDownAction)
        // 空格弧形上滑的扇形菜单：开关、十格动作、底色深浅都来自设置
        config.arcFanEnabled = settings.spaceArcFanEnabled
        config.arcFanActions = settings.spaceArcFanActions
        config.arcFanBackgroundAlpha = CGFloat(settings.spaceArcFanBackgroundPercent) / 100
        // 扇形候选态：整句样式 + 有备选的词块时，十格显示该块备选；空格补齐（空串格不响应）。
        // 弧滑期间不重算：config/arcFanChoices 都保留弹菜单那一刻的映射，松手才落库。
        if rootView.keyboard.isArcFanActive {
            config.arcFanTitles = rootView.keyboard.config.arcFanTitles
        } else if novaStyleEnabled && composing {
            config.arcFanTitles = rebuildArcFanChoices()
            arcFanPreviewSlot = nil
        } else {
            arcFanChoices = []
            arcFanPreviewSlot = nil
            config.arcFanTitles = []
        }
        // 空格键右上角角标：中文下报当前拼音方案（全拼 / 小鹤…），英文下报「英文」。
        // 设置还没从磁盘读回来时先留空，免得把默认的全拼名闪一下再改
        config.schemeBadge = chinese ? (hasLoadedSettings ? settings.shuangpin.badgeTitle : nil) : "英文"
        // 当前模型短名挂空格左上角；AI 没开/没加载成功时 AIController 返回 nil（短名与工具栏解耦）
        config.modelBadge = ai.activeModelBadge
        // 空格键左下角角标：调试开关打开时显示解码/上文耗时。
        // 内存读数挂在**右下角**（见 `memoryBadge`）：它每秒都在变，而工具栏在打字时会被候选栏顶掉，
        // 空格键是唯一始终可见的地方。
        config.diagnosticBadge = showsMemoryUsage ? diagnosticTimingText : nil
        config.memoryBadge = showsMemoryUsage ? KeyboardMemory.badgeText : nil
        rootView.keyboard.apply(config)

        // 候选样式由快捷设置切换：经典候选栏 / 星语整句词块行，两者同框不同时可见
        novaOpenedBlock = nil
        rootView.setCandidateStyle(settings.candidateStyle)

        // 候选字号：候选栏和展开网格各存一份，两个都只在自己已经建出来时更新
        let candidateScale = CGFloat(settings.candidateFontScale.multiplier)
        rootView.barIfLoaded?.setFontScale(candidateScale)
        rootView.novaBarIfLoaded?.setFontScale(candidateScale)
        rootView.novaOverlayIfLoaded?.setFontScale(candidateScale)
        rootView.gridIfLoaded?.setFontScale(candidateScale)

        rootView.isComposing = composing
        if composing {
            hadActiveComposition = true
            if rootView.isSettingsExpanded {
                setSettingsExpanded(false)
            }
            // 工具面板不再因为开始打字就被关掉：它只占按键区，组合态下由显隐逻辑自己藏起来，
            // 选完字回到空闲态就原样回来（以前这里直接清空，打个拼音面板就没了）
            let pager = input.pager
            rootView.strip.showsSentence = !novaStyleEnabled
            let composition = CompositionModel(view: input.view, display: settings.syllableDisplay)
            rootView.strip.show(composition, landscape: landscape)
            if novaStyleEnabled {
                bindNovaScrollSyncIfNeeded()
                let panel = rootView.novaBar
                panel.delegate = self
                let blocks = novaBlocks()
                let alignment = NovaBlockAlignment(blocks: blocks,
                                                   syllableCount: composition.syllables.count)
                let widths = rootView.strip.alignedChipWidths
                if input.view.activeSyllableIndex != nil {
                    // 点音节改字：整句词块语义不适用，改画该音节的整张候选表，隐藏无意义的 0%。
                    rootView.novaOverlayIfLoaded?.close()
                    novaLocalCandidateIndices = Array(pager.candidates.indices)
                    let texts = pager.candidates.map(\.text)
                    panel.showLocalCandidates(texts, landscape: landscape)
                } else {
                    novaLocalCandidateIndices = []
                    panel.show(blocks,
                               landscape: landscape, openedBlock: nil,
                               alignment: alignment, syllableWidths: widths)
                    panel.highlightBlock(forSyllable: nil)
                }
            } else {
                rootView.bar.show(pager.candidates, hasMore: pager.hasMore, landscape: landscape)
            }
            // 整句星语模式没有展开候选按钮（词块行已够用，也让出宽度显示更多词块）；
            // 经典模式才按「真有候选」出现。从经典切过来时若网格还开着，先收起避免叠层残留。
            if novaStyleEnabled && rootView.isGridExpanded { setGridExpanded(false) }
            rootView.isExpandAvailable = !novaStyleEnabled && !pager.candidates.isEmpty
            if rootView.isGridExpanded {
                rootView.grid.show(pager.candidates, hasMore: pager.hasMore, landscape: landscape)
            }
        } else {
            rootView.isExpandAvailable = false
            if hadActiveComposition {
                hadActiveComposition = false
                if pendingDeferredRestore == nil, pendingCompositions.mayHaveEntries, let docID = documentID {
                    pendingCompositions.remove(for: docID)
                }
            }
            setGridExpanded(false)
        }
        // 状态文字分两类：
        // - 一次性提示（「中文 · AI选词已关闭」「基础词库，去 App 下载」）：显示 1 秒后自动淡出，
        //   不然这行字会一直挂在候选栏位置上报错一样地待着；
        // - 进行中的实时状态（触控板、语音输入）：一直显示。
        // 内存读数不在这一行：它挂在空格键右下角（见 `config.memoryBadge`）
        var statusIsTransient = true
        let mode = chinese ? "中文" : "英文"
        // AI 模型状态（「AI 选词 · 星语 Nova-1（12 层）（进程内）」等）太长，不再占工具栏；
        // 当前模型短名改挂空格左上角（见 config.modelBadge）。
        var status = mode
        if let note = lexiconNote { status = "\(mode) · \(note)" }
        if showsMemoryUsage { status += " · " + KeyboardTrace.interactionSummary }
        if rootView.isEditingUserWord && !composing { status = "添加词条" }
        if rootView.keyboard.isTrackpadActive {
            status = "左右滑动移动光标"
            statusIsTransient = false
        }
        let voiceActive = voiceStorage?.isActive == true && !composing
        rootView.isVoiceActive = voiceActive
        // 语音面板占的也是按键区：开语音就把工具面板收掉（编辑中的常用语 / 词条一并作废）
        if voiceActive {
            endPhraseEditing()
            endUserWordEditing()
            if rootView.toolPanel != nil { rootView.toolPanel = nil }
        }
        if voiceActive, let vc = voiceStorage {
            status = "语音输入中"
            statusIsTransient = false
            let panel = rootView.voicePanel
            panel.apply(.init(phase: vc.phase, transcript: vc.transcript, landscape: landscape))
            if let cap = vc.captureView, cap.superview !== panel.captureContainer {
                cap.removeFromSuperview()
                cap.frame = panel.captureContainer.bounds
                panel.captureContainer.addSubview(cap)
                rootView.layoutIfNeeded()
            }
        }
        let showSettings = !composing && !voiceActive && rootView.isSettingsExpanded
        // 内存读数不再占工具栏：它挂到空格键右下角了（见上面的 `config.memoryBadge`）。
        // 状态行照旧显示「中文 · AI 选词」这类信息，不再被内存读数挤掉
        rootView.toolbar.setStatus(status, transient: statusIsTransient)
        rootView.toolbar.setSettingsControl(visible: settings.toolbarQuickSettings)
        rootView.toolbar.setVoiceControl(
            visible: settings.voiceInput && !composing && !rootView.isEditingPhrase
                && !rootView.isEditingUserWord,
            active: voiceActive)
        // 展开内屏或横屏都提供分离键盘按钮：展开内屏配 Duo，直板机横屏可一键切换整排/分离
        rootView.toolbar.setSplitControl(visible: unfolded || landscape, isSplit: split)
        rootView.toolbar.setToolControl(
            clipboardActive: rootView.toolPanel == .clipboard,
            phraseActive: rootView.toolPanel == .phrase)
        rootView.toolbar.setToolButtons(
            visibleClipboard: settings.toolbarClipboard,
            visiblePhrase: settings.toolbarPhrase)
        rootView.toolbar.noticeCopyText = showSettings ? aiStorage?.novaFailureCopyText : nil
        rootView.toolbar.setPanelOpen(showSettings, notice: panelNotice)
        if showSettings {
            rootView.settingsPanel.apply(makeSettingsPanelState(landscape: landscape, isUnfolded: unfolded))
        }
        let showSymbols = page == .symbols
        rootView.isSymbolPanelVisible = showSymbols
        if showSymbols {
            rootView.symbolPanel.apply(.init(category: symbolCategory, isLocked: isSymbolPanelLocked, landscape: landscape))
        }
        // 工具面板开着时转屏：只调行高，不重读剪贴板 / 文件
        if rootView.toolPanel == .clipboard {
            rootView.clipboardPanelIfLoaded?.setLandscape(landscape)
        } else if rootView.toolPanel == .phrase {
            rootView.phrasePanelIfLoaded?.setLandscape(landscape)
        } else if rootView.toolPanel == .userWords {
            rootView.userWordPanelIfLoaded?.setLandscape(landscape)
        }
        if rootView.isEditingPhrase {
            refreshPhraseEditor()
        }
        if rootView.isEditingUserWord {
            refreshUserWordEditor()
        }
    }

    /// 还没有完整词库时，状态栏提示去 App 里下载（比 AI 选词的状态要紧）
    private var lexiconNote: String? {
        guard input.engine != nil else { return nil }
        switch input.engineLexicon {
        case .downloaded, .bundledFull: return nil
        case .fallback: return "基础词库，打开 AI 拼音 App 下载完整词库"
        case nil: return "还没有中文词库，打开 AI 拼音 App 下载"
        }
    }

    private var diagnosticsLexiconLabel: String {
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
            return aiStorage?.statusText ?? "Apple 智能"
        case .local:
            let model = ModelCatalog.find(settings.localModelID) ?? ModelCatalog.all.first(where: \.isDownloaded)
            if let model, model.isDownloaded {
                return "本地模型（\(model.title)）"
            }
            return "本地模型（未下载）"
        case .nova:
            let model = NovaModel.resolved(preferenceID: settings.novaModelID)
            if model.isReady {
                return "星语 Nova（\(model.shortTitle)）"
            }
            return "星语 Nova（未内置）"
        }
    }

    /// 空格键左下角的调试读数：只含解码 / 上文耗时。
    /// 内存读数留在工具栏状态行，两者分开放，避免一行挤太长。
    private var diagnosticTimingText: String {
        "解码\(Int(input.lastDecodeMs.rounded()))ms·上文\(Int(input.lastContextXpcMs.rounded()))ms"
    }

    /// 内存占用每秒都在变，而 `render()` 只在按键时才跑：开着显示时单独挂一个 1 秒的定时器，
    /// 只换空格键右下角那个角标（不整盘重配键面，也不碰工具栏状态行）。
    /// 用 `.common` 模式，手指按在候选上滚动时也照常刷新。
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
        if expanded && !rootView.isSettingsExpanded {
            // 面板里的「去 App 下载」等 SwiftUI 链接立即可点：以前靠 0.15s 时间锁挡余指，
            // 代价是用户真去点时前几下被吞。点得到就该立刻生效。
            rootView.settingsPanel.setLinksInteractive(true)
            // 工具面板和设置面板互斥（都占按键区）；正在编辑的常用语 / 词条一并作废
            endPhraseEditing()
            endUserWordEditing()
            rootView.toolPanel = nil
        } else if !expanded {
            rootView.settingsPanelIfLoaded?.setLinksInteractive(false)
        }
        rootView.isSettingsExpanded = expanded
    }

    // MARK: - 剪贴板 / 常用语

    private func toggleToolPanel(_ panel: KeyboardToolPanel) {
        setSettingsExpanded(false)
        if rootView.toolPanel == panel {
            endPhraseEditing()
            endUserWordEditing()
            rootView.toolPanel = nil
            scheduleRender()
            return
        }
        // 换面板就是放弃正在编辑的那条
        endPhraseEditing()
        endUserWordEditing()
        rootView.toolPanel = panel
        switch panel {
        case .clipboard:
            refreshClipboardPanel()
        case .phrase:
            refreshPhrasePanel()
        case .userWords:
            refreshUserWordPanel()
        }
        scheduleRender()
    }

    /// 读一次系统剪贴板并刷新面板。
    ///
    /// iOS 不允许键盘后台监听剪贴板，只能在这里读一次 —— 系统会弹「允许粘贴」，
    /// 用户点了「不允许」时读到空串，面板里给一句提示，不假装是空的。
    ///
    /// 剪贴板自上次读取之后没变过（`changeCount` 相同）就**完全不读**：既省掉一次
    /// 「允许粘贴」弹窗，也修掉「清空 / 删掉之后那条又回来了」—— 以前每次都重新读，
    /// 剪贴板里的内容还在，于是又被插回列表。
    private func refreshClipboardPanel() {
        var hint: String?
        if clipboardStore.ingestPasteboard() == .empty {
            // 这里不再探 `hasStrings` 去区分「空」还是「被拒绝」：那又是一次剪贴板访问，
            // 可能再弹一次「允许粘贴」。给一句两头都说得通的话。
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

    // MARK: - 常用语编辑

    /// 进入编辑。`phrase == nil` 表示新增。
    ///
    /// 编辑期间把 `input.output` 换成编辑缓冲：拼音解码、候选、退格、空格全走原来那条路，
    /// 只是文字落进缓冲而不是宿主输入框 —— 键盘扩展里没法给 `UITextField` 提供系统键盘，
    /// 只能这样复用自己这盘键来输入中文。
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
        render()
    }

    /// 切换「编正文 / 编别名」：把缓冲里那栏写回草稿，再把另一栏装进缓冲
    private func switchPhraseField(to field: PhraseEditorBar.Field) {
        guard field != phraseField, phraseEditing != nil else { return }
        commitPhraseFieldBuffer()
        phraseField = field
        phraseEditing?.replace(with: field == .text ? phraseDraftText : phraseDraftAlias)
        // 换栏等于换了上文：引擎要按新的内容重排候选
        input.hostTextDidChange()
        refreshPhraseEditor()
    }

    /// 把编辑缓冲里的内容写回当前这一栏的草稿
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

    /// 退出编辑：**先**把组合排空再换回宿主通道，否则排空时落地的在途字母会写进宿主输入框
    private func endPhraseEditing() {
        guard phraseEditing != nil else { return }
        input.resetComposition()
        phraseEditing?.onChange = nil
        phraseEditing = nil
        input.output = proxyOutput
        // 上文重新按宿主输入框来
        input.hostTextDidChange()
        rootView.isEditingPhrase = false
    }

    private func deletePhrase(_ phrase: Phrase) {
        var phrases = PhraseStore.loadForKeyboard(overrideURL: EngineFactory.phrasesOverrideURL)
        phrases.removeAll { $0.id == phrase.id }
        PhraseStore.saveFromKeyboard(phrases, overrideURL: EngineFactory.phrasesOverrideURL)
        refreshPhrasePanel()
    }

    // MARK: - 添加词条 / 词条管理

    private func refreshUserWordPanel() {
        let engine = input.ensureEngine()
        rootView.userWordPanel.apply(.init(
            words: engine.listUserWords(),
            landscape: rootView.landscape
        ))
    }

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
        render()
    }

    /// 切换「编编码 / 编词条」：把缓冲里那栏写回草稿，再把另一栏装进缓冲
    private func switchUserWordField(to field: UserWordEditorBar.Field) {
        guard field != wordField, userWordEditing != nil else { return }
        // 词栏里还有没选完的拼音：先按当前首选落地，别让刚敲的字母凭空消失
        if input.isComposing { input.commitCompositionIfNeeded() }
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
        if input.isComposing { input.commitCompositionIfNeeded() }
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
        if input.isComposing { input.commitCompositionIfNeeded() }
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
        refreshUserWordPanel()
    }

    private func makeSettingsPanelState(landscape: Bool, isUnfolded: Bool) -> QuickSettingsPanelView.State {
        let downloaded = ModelCatalog.all.filter(\.isDownloaded)
        let selected = ModelCatalog.find(settings.localModelID)
        let active = (selected?.isDownloaded == true) ? selected : downloaded.first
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
            hasDownloadedLocalModel: active != nil,
            landscape: landscape,
            isUnfolded: isUnfolded,
            showsMemoryUsage: showsMemoryUsage
        )
    }

    private func pickCandidate(at index: Int) {
        // 候选词块不是键盘按键，touchDown 不走 keyboardViewDidTouchDownKey，原先点候选上屏没有任何反馈。
        // 候选栏和展开网格两条路径都汇到这里，统一在这里补一次按键音 + 震动（受设置里的按键音/触感开关控制）。
        feedback.keyDown()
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
        // 模型被 Jetsam 卸掉后，任何按键都要给一次补加载机会；之前只有字母键会触发，
        // 退格 / 符号 / 空格 / 上屏之后模型一直不回来。
        if isVisible { aiStorage?.restoreLocalModelIfYielded() }
        switch action {
        case .letter(let c):
            restoreDeferredPendingCompositionIfNeeded()
            let letter = shift.isUppercase ? Character(c.uppercased()) : c
            shift.didTypeLetter()
            input.typeLetter(letter)
        case .symbol(let s):
            input.typeSymbol(s)
        case .literal(let s):
            input.typeLiteral(s)
        case .shift:
            shift.tap(at: CACurrentMediaTime())
            render()
        case .backspace:
            input.backspace()
        case .space:
            input.space()
        case .returnKey:
            // 编辑常用语 / 添加词条时回车就是「保存」：里面塞换行没意义，而这里正好少一颗保存键
            if rootView.isEditingPhrase {
                savePhraseEditing()
            } else if rootView.isEditingUserWord {
                saveUserWordEditing()
            } else {
                input.returnKey()
            }
        case .toggleLanguage:
            input.toggleLanguage()
        case .page(let newPage):
            page = newPage
            shift.reset()
            render()
        case .globe:
            break
        case .newline:
            input.insertNewline()
        case .commitFirstCandidate:
            // 没有候选时什么也不做：划一下就冒出一个空格更奇怪
            if !input.pager.candidates.isEmpty { pickCandidate(at: 0) }
        case .clearComposition:
            if input.clearComposition() { feedback.deleteStep() }
        case .selectAll:
            selectAllDocumentText()
        case .copy:
            copySelection(cutting: false)
        case .cut:
            copySelection(cutting: true)
        case .paste:
            pasteFromPasteboard()
        case .voiceInput:
            toggleVoiceFromSwipe()
        case .phrases:
            toggleToolPanel(.phrase)
        case .clipboard:
            toggleToolPanel(.clipboard)
        case .quickSettings:
            voiceStorage?.cancel()
            setSettingsExpanded(!rootView.isSettingsExpanded)
            scheduleRender()
        }
    }

    // MARK: - 空格弧滑扇形菜单

    func keyboardView(_ keyboardView: KeyboardView, didSelectArcFanAction action: IMESettings.SwipeAction) {
        ensureSettingsLoaded()
        feedback.keyDown()
        // 扇形十格和上下滑动共用同一套动作与执行入口，别在这里另写一份。
        // 用 self. 显式调用，否则参数名 keyboardView 会遮蔽同名方法。
        if let keyAction = action.keyAction {
            self.keyboardView(keyboardView, didTrigger: keyAction)
        }
    }

    func keyboardViewDidChangeArcFanCell(_ keyboardView: KeyboardView) {
        // 扇形菜单与整句备选浮层共用顶部空间：扇形一弹出就收起备选
        if novaOpenedBlock != nil {
            novaOpenedBlock = nil
            rootView.novaOverlayIfLoaded?.close()
            rootView.strip.highlightSyllables(nil)
            let (alignment, widths) = novaAlignmentAndWidths()
            rootView.novaBarIfLoaded?.show(novaBlocks(),
                                           landscape: rootView.landscape, openedBlock: nil,
                                           alignment: alignment, syllableWidths: widths)
        }
        feedback.keyDown()
    }

    /// 扇形候选态：滑到某格 → 只把该备选临时显示到焦点词块上，不提交引擎
    func keyboardView(_ keyboardView: KeyboardView, didHighlightArcFanChoice slot: Int) {
        feedback.keyDown()
        guard arcFanChoices.indices.contains(slot) else { return }
        arcFanPreviewSlot = slot
        let choice = arcFanChoices[slot]
        rootView.novaBarIfLoaded?.preview(block: choice.block, text: choice.alternative.text)
    }

    /// 扇形候选态：抬手落在某格 → 还原预览，真正替换焦点块（锁段 / 上屏）
    func keyboardView(_ keyboardView: KeyboardView, didSelectArcFanChoice slot: Int) {
        feedback.keyDown()
        guard arcFanChoices.indices.contains(slot) else {
            clearArcFanPreview()
            return
        }
        let choice = arcFanChoices[slot]
        clearArcFanPreview()
        let blocks = novaBlocks()
        guard blocks.indices.contains(choice.block) else { return }
        input.pickNovaChoice(visibleIndex: 0, block: blocks[choice.block],
                             alternative: choice.alternative)
    }

    /// 扇形候选态：落在空格/取消 → 还原预览，不提交
    func keyboardViewDidCancelArcFanChoice(_ keyboardView: KeyboardView) {
        clearArcFanPreview()
    }

    private func clearArcFanPreview() {
        arcFanPreviewSlot = nil
        rootView.novaBarIfLoaded?.preview(block: nil, text: nil)
    }

    // MARK: - 划动动作：复制 / 剪切 / 粘贴 / 语音

    /// 复制或剪切输入框里选中的内容。
    ///
    /// 键盘扩展没有「选中文字」的公开接口，宿主给不出选区时，用「全选」记下的全文顶替 ——
    /// 用之前先比对输入框里的文字还是不是缓存那一份，改过就不算数（水杉踩过的坑：
    /// 不比对就会把已经被用户改掉的内容复制出去，或删错）。组字中不剪切，先把字选上屏。
    private func copySelection(cutting: Bool) {
        let selected = input.selectedText ?? ""
        // 缓存只有和当前正文一致才作数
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

    // MARK: - 划动动作：全选

    /// 全选输入框里的文字。
    ///
    /// `UITextDocumentProxy` 没有设置选区的公开接口，Apple 的自定义键盘指南也写明「选择文字归宿主 App」，
    /// 所以按四档走，哪一档真成了就停（水杉同款，避开了逐级静默失败的坑）：
    /// 1. 代理对象实际实现了 `UITextInput` 时直接写选区；
    /// 2. 把 `selectAll:` 标准编辑动作转给宿主；
    /// 3. 短文本且光标在末尾时做组字重绘，让宿主画出高亮；
    /// 4. 都不成时只把全文记进缓存，让紧接的复制 / 剪切仍能工作，并明确提示用户。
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

    /// 部分编辑器把代理对象做成真的 `UITextInput`（iOS 18 的富文本那一层），这时可以像普通输入框一样写选区。
    /// 写完读一次 `selectedText` 验证，读不回来就当没选上，不假装成功。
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

    /// 把宿主的 `selectAll:` 标准编辑动作转过去。宿主自己的编辑菜单实现了才有反应，多数 App 不实现。
    /// 转完必须读一次 `selectedText` 确认，不能因为「perform 没报错」就当成选上了。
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

    /// 组字重绘：删掉正文，再以组字状态把全文写回去并全选组字区。宿主把组字区画成选中态，于是真能看到整段高亮，
    /// 接着输入会替换掉它。代价是正文变成组字、宿主的撤销记录断在这里，而且逐字删除只适合短文本，
    /// 所以范围由 `SelectAllPolicy` 卡住；写回去之后读一遍确认文字还在，没写成就补回原文，不留空白。
    private func remarkDocumentAsSelection(_ text: String) -> Bool {
        let caretAtEnd = (textDocumentProxy.documentContextAfterInput ?? "").isEmpty
        guard SelectAllPolicy.canRemark(documentLength: text.count, caretAtEnd: caretAtEnd) else { return false }
        guard deleteWholeDocument() else { return false }
        textDocumentProxy.setMarkedText(text, selectedRange: NSRange(location: 0, length: (text as NSString).length))
        let restored = documentTextAroundCursor()
        guard restored == text else {
            // 宿主不吃组字：取消标记，把手上这份正文原样写回去。
            textDocumentProxy.unmarkText()
            if restored.isEmpty { textDocumentProxy.insertText(text) }
            return false
        }
        // 记下这份全文：宿主若在用户点文本时丢弃 marked text，textDidChange 里据此把它写回。
        // 键盘自己的后续输入会经 proxyOutput.onWrite 清掉这个标志，不会误判成丢弃。
        remarkedSelectionText = text
        input.hostTextDidChange()
        feedback.keyDown()
        UIAccessibility.post(notification: .announcement, argument: "已全选 \(text.count) 个字")
        return true
    }

    /// 宿主在组字全选后丢弃 marked text 时，把全文作为普通正文写回去，避免点击文本令内容消失。
    /// 只在标志还在（期间没有键盘主动写文档）且正文确实被清空时动作；宿主把组字 commit 成正文时不干预。
    private func restoreRemarkedSelectionIfDiscarded() {
        // 走到这里说明宿主刚动过文档：无论结果是丢弃还是 commit，这次组字全选态都结束了，先清标志。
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

    /// 删掉整段正文：先把插入点挪到光标后内容的末尾（`adjustTextPosition` 一次挪不完时也够用），再逐字删除。
    /// 删完还读得到文字就算失败，由调用方退回缓存方案，不静默吞掉半段。循环上限只是防宿主不理会删除时空转。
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
        // 走 commitExternalText：原样插入，不做标点全半角转换
        input.commitExternalText(text)
        render()
    }

    /// 划动触发语音输入：和工具栏那颗麦克风走同一条路
    private func toggleVoiceFromSwipe() {
        guard settings.voiceInput else {
            showTransientNotice("语音输入在设置里关掉了")
            return
        }
        if voiceStorage?.isActive == true {
            voiceStorage?.finish()
        } else {
            setSettingsExpanded(false)
            voice.begin(hasFullAccess: effectiveHasFullAccess)
        }
        scheduleRender()
    }

    /// 键盘上方浮一行提示，1.6 秒后自己淡出。
    ///
    /// 键盘扩展里没有 `UIAlertController`，破坏性/失败的操作只能这样回话。
    /// 复用同一个 label：连续触发时只换文字、重置计时，不会堆出一摞。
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

    func keyboardViewDidTouchDownKey(_ keyboardView: KeyboardView) {
        ensureSettingsLoaded()
        feedback.keyDown()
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
        if input.slideDelete(steps) { feedback.deleteStep() }
    }

    func keyboardViewDidBeginDeleteSlide(_ keyboardView: KeyboardView) {
        ensureSettingsLoaded()
        feedback.deleteSlideBegan()
    }

    func keyboardViewDidRequestClearAll(_ keyboardView: KeyboardView) {
        ensureSettingsLoaded()
        if input.clearAll() { feedback.deleteBurst() }
    }

    func keyboardViewDidRequestUndoAll(_ keyboardView: KeyboardView) {
        ensureSettingsLoaded()
        if input.undoLastDeletion() { feedback.deleteBurst() }
    }

    func keyboardViewDidEndDeleteSession(_ keyboardView: KeyboardView) {
        input.sealDeleteBurst()
    }
}

// MARK: - 候选与音节

extension KeyboardViewController: CandidateBarDelegate, CandidateGridDelegate, CompositionStripDelegate,
                                  NovaCandidatePanelDelegate, NovaChoiceOverlayDelegate {
    func candidateBar(_ bar: CandidateBarView, didSelect index: Int) {
        pickCandidate(at: index)
    }

    func candidateBar(_ bar: CandidateBarView, didRequestDelete index: Int) {
        deleteLearnedCandidate(at: index)
    }

    func candidateBar(_ bar: CandidateBarView, isTouching: Bool) {
        input.isTouchingCandidate = isTouching
    }

    func candidateBarNeedsMore(_ bar: CandidateBarView) {
        input.loadMoreCandidates()
    }

    /// 顶部条最右侧的展开 / 收起按钮（由 `KeyboardRootView` 自己持有，不再挂在候选栏上）
    func topBarDidToggleExpand() {
        let expanded = !rootView.isGridExpanded
        let started = KeyboardTrace.now
        // 一经按下就有触感与画面反馈：开关候选区这种高频操作，先给回应再谈速度
        feedback.keyDown()
        setGridExpanded(expanded)
        // 展开 / 收起只是候选区这一层覆盖物的显隐，不走整屏 `render()`：
        // `render()` 要把四十几个键面重新比一遍、候选栏重排、状态行和工具栏重算，
        // 点下去到画面变化之间那几十毫秒就是这么来的。
        let pager = input.pager
        if expanded {
            rootView.grid.show(pager.candidates, hasMore: pager.hasMore, landscape: rootView.landscape)
        } else {
            // 收起时把网格开着期间积累的候选（含后到的 AI 结果）补回候选栏
            rootView.bar.show(pager.candidates, hasMore: pager.hasMore, landscape: rootView.landscape)
        }
        let elapsed = KeyboardTrace.ms(since: started)
        KeyboardTrace.noteExpandToggle(costMs: elapsed)
        if elapsed >= 8 {
            KeyboardTrace.event("expand.toggle",
                                "expanded=\(expanded) n=\(pager.candidates.count) cost=\(elapsed)ms")
        }
    }

    func candidateGrid(_ grid: CandidateGridView, didSelect index: Int) {
        pickCandidate(at: index)
    }

    func candidateGrid(_ grid: CandidateGridView, didRequestDelete index: Int) {
        deleteLearnedCandidate(at: index)
    }

    /// 长按候选「删除这个词」：只删个人记忆，系统词库里的词删不掉。
    /// 两种情况都给震动，用户才知道长按生效了；删不掉时用播报说明原因（候选不变）
    private func deleteLearnedCandidate(at index: Int) {
        if input.forgetCandidate(at: index) {
            feedback.keyDown()
            UIAccessibility.post(notification: .announcement, argument: "已删除这个词的个人记忆")
        } else {
            feedback.keyDown()
            UIAccessibility.post(notification: .announcement, argument: "这个词来自系统词库，没有个人记忆可删")
        }
    }

    func candidateGrid(_ grid: CandidateGridView, isTouching: Bool) {
        input.isTouchingCandidate = isTouching
    }

    func candidateGridNeedsMore(_ grid: CandidateGridView) {
        input.loadMoreCandidates()
    }

    func compositionStrip(_ strip: CompositionStripView, didTapSyllable index: Int) {
        input.tapSyllable(at: index)
        rootView.novaBarIfLoaded?.highlightBlock(forSyllable: index)
        rootView.novaBarIfLoaded?.ensureVisibleBlock(forSyllable: index)
    }

    // MARK: 星语整句候选

    /// 当前首选整句的词块。非 Nova 模式没有词块数据时退化成一个整句块，面板不至于空白。
    private func novaBlocks() -> [IMECandidateBlock] {
        let blocks = input.view.candidateBlocks.first ?? []
        if !blocks.isEmpty { return blocks }
        let text = input.view.composedFullSentence
        guard !text.isEmpty else { return [] }
        return [IMECandidateBlock(text: text, start: 0, end: text.count, confidence: 0,
                                  pinned: false, focused: false, corrected: false,
                                  uncertain: false, alternatives: [])]
    }

    /// 音节 ↔ 词块对齐数据：音节 chip 的实际宽度 + 词块覆盖关系
    private func novaAlignmentAndWidths() -> (NovaBlockAlignment, [CGFloat]) {
        let blocks = novaBlocks()
        let composition = CompositionModel(view: input.view, display: settings.syllableDisplay)
        return (NovaBlockAlignment(blocks: blocks, syllableCount: composition.syllables.count),
                rootView.strip.alignedChipWidths)
    }

    private func bindNovaScrollSyncIfNeeded() {
        guard !novaScrollSyncBound else { return }
        novaScrollSyncBound = true
        let strip = rootView.strip
        let panel = rootView.novaBar
        // 候选栏按内容补足出的列宽回写编码行，两行逐列对齐
        panel.onSyllableWidthsChanged = { [weak self] widths in
            self?.rootView.strip.applySyllableWidths(widths)
        }
        // 拖动任一行，另一行跟随；setScrollOffset 内部挡回环
        panel.onScroll = { [weak self] x in
            self?.rootView.strip.setScrollOffset(x)
        }
        strip.onScroll = { [weak self] x in
            self?.rootView.novaBarIfLoaded?.setScrollOffset(x)
        }
    }

    /// 选择扇形候选要改的词块，并重建十格映射。iOS 整句样式由 UI 驱动，引擎仍是传统模式，
    /// 所以这里不能只等 `block.focused`：优先用户展开的块，其次引擎焦点块，再退到不确定块/最后一块。
    @discardableResult
    private func rebuildArcFanChoices(preferredBlock: Int? = nil) -> [String] {
        let blocks = novaBlocks()
        var target: Int?
        if let preferredBlock, blocks.indices.contains(preferredBlock),
           !blocks[preferredBlock].alternatives.isEmpty {
            target = preferredBlock
        } else if let idx = blocks.firstIndex(where: { $0.focused && !$0.alternatives.isEmpty }) {
            target = idx
        } else if let idx = blocks.firstIndex(where: { $0.uncertain && !$0.alternatives.isEmpty }) {
            target = idx
        } else if let idx = blocks.lastIndex(where: { !$0.alternatives.isEmpty }) {
            target = idx
        }
        guard let idx = target else {
            arcFanChoices = []
            return []
        }
        let alts = Array(blocks[idx].alternatives.prefix(10))
        arcFanChoices = alts.enumerated().map { (idx, $0.element) }
        return alts.map(\.text) + Array(repeating: "", count: 10 - alts.count)
    }

    func novaPanel(_ panel: NovaCandidatePanelView, didTapBlock index: Int, anchorX: CGFloat) {
        guard settings.candidateStyle == .nova else { return }
        let blocks = novaBlocks()
        guard blocks.indices.contains(index), !blocks[index].alternatives.isEmpty else { return }
        feedback.keyDown()
        novaOpenedBlock = index
        let (alignment, widths) = novaAlignmentAndWidths()
        panel.show(blocks, landscape: rootView.landscape, openedBlock: index,
                   alignment: alignment, syllableWidths: widths)
        // 反向高亮：词块覆盖的音节在编码行里用淡蓝底标出，并滚到可见处
        if let range = panel.coveredSyllables(forBlock: index), let first = range.min() {
            rootView.strip.highlightSyllables(range)
            rootView.strip.ensureVisibleSyllable(first)
        }
        let overlay = rootView.novaOverlay
        overlay.delegate = self
        overlay.show(blocks[index].alternatives, candidate: 0, block: index,
                     highlighted: 0, landscape: rootView.landscape)
        // 展开哪一块，空格扇形就切到哪一块的备选；不必等下一次 render。
        rootView.keyboard.setArcFanTitles(rebuildArcFanChoices(preferredBlock: index))
    }

    /// 点音节局部候选：面板此时画的是候选表，下标直接交给 pager 选词。
    func novaPanel(_ panel: NovaCandidatePanelView, didSelectLocalCandidate index: Int) {
        guard settings.candidateStyle == .nova, input.view.activeSyllableIndex != nil,
              novaLocalCandidateIndices.indices.contains(index) else { return }
        feedback.keyDown()
        // 引擎已按触屏点音节的规则重排过，展示与 pager 一一对应。
        input.selectCandidate(at: novaLocalCandidateIndices[index])
    }

    func novaChoiceOverlayDidDismiss(_ overlay: NovaChoiceOverlayView) {
        novaOpenedBlock = nil
        overlay.close()
        rootView.strip.highlightSyllables(nil)
        let (alignment, widths) = novaAlignmentAndWidths()
        rootView.novaBarIfLoaded?.show(novaBlocks(),
                                       landscape: rootView.landscape, openedBlock: nil,
                                       alignment: alignment, syllableWidths: widths)
        rootView.keyboard.setArcFanTitles(rebuildArcFanChoices())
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
        input.pickNovaChoice(visibleIndex: candidateIndex,
                             block: blocks[blockIndex],
                             alternative: blocks[blockIndex].alternatives[alternativeIndex])
        novaOpenedBlock = nil
        overlay.close()
        rootView.keyboard.setArcFanTitles(rebuildArcFanChoices())
    }
}

// MARK: - 快捷设置面板

extension KeyboardViewController: QuickSettingsPanelDelegate {
    func quickSettingsPanel(_ panel: QuickSettingsPanelView, didSelectAIMode mode: IMESettings.AIMode) {
        feedback.keyDown()
        panelNotice = nil
        // 先读最新的设置再改这一项：App 在前台改过的别的设置不能被键盘手里的旧副本覆盖
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        switch mode {
        case .local:
            let downloaded = ModelCatalog.all.filter(\.isDownloaded)
            guard !downloaded.isEmpty else {
                // 已开启完全访问时该卡片由原生 SwiftUI Link 直接跳转 aipinyin://ai；走到这里是未开启完全访问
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
            // 4 个模式开关保持互斥；再点一次「星语 Nova」就在内置的两个模型间轮换，
            // 与本地模型开关「已选中再点换下一个」同一套手感，不再单列一个模型磁贴。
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

    func quickSettingsPanel(_ panel: QuickSettingsPanelView, didToggle item: QuickSettingsToggle) {
        feedback.keyDown()
        panelNotice = nil
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        switch item {
        case .splitKeyboard:
            if isUnfoldedDisplay {
                settings.splitUnfoldedKeyboard.toggle()
            } else {
                settings.splitLandscapeKeyboard.toggle()
            }
        case .emoji:
            settings.emojiCandidates.toggle()
        case .typoCorrection:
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
            if !settings.keyPreview {
                rootView.preview.hide()
            }
        case .candidateStyle:
            settings.candidateStyle = settings.candidateStyle == .nova ? .classic : .nova
            panelNotice = "候选样式：\(settings.candidateStyle.title)"
        case .syllablePinyin:
            settings.syllableDisplay = settings.syllableDisplay == .pinyin ? .keys : .pinyin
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
            // 内存读数不在 IMESettings 里，走本机的 UserDefaults（见 showsMemoryUsage）
            showsMemoryUsage.toggle()
            UserDefaults.standard.set(showsMemoryUsage, forKey: Self.showsMemoryUsageKey)
            syncMemoryTicker()
            render()
            return
        }
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        input.apply(settings)
        feedback.configure(settings: settings, hasFullAccess: hasFullAccess)
        render()
    }

    /// 快捷面板里直接切换输入方案。没有 App Group 写权限时（未开启完全访问）也能生效：
    /// `saveFromKeyboard` 会退回写键盘自己的容器，键盘下次出现时按修改时间取较新的那份。
    func quickSettingsPanelDidTapScheme(_ panel: QuickSettingsPanelView) {
        feedback.keyDown()
        panelNotice = nil
        // 先读最新设置再改这一项，别用键盘手里的旧副本盖掉 App 端改过的其它设置
        settings = IMESettings.loadForKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        // 顺序：全拼 -> 小鹤 -> 自然码 -> 微软 -> 搜狗 -> 紫光 -> 智能ABC -> 拼音加加 -> 全拼
        let all = IMESettings.ShuangpinScheme.pickerOrder
        let idx = all.firstIndex(of: settings.shuangpin) ?? 0
        let scheme = all[(idx + 1) % all.count]
        settings.shuangpin = scheme
        settings.saveFromKeyboard(overrideURL: EngineFactory.keyboardSettingsURL)
        // 方案换了，拼音串的切分规则跟着变；还没上屏的输入按旧规则解析会错位，直接放弃
        input.resetComposition()
        input.apply(settings)
        input.ensureEngine()
        panelNotice = "输入方案：\(scheme.title)"
        render()
    }

    func quickSettingsPanelDidTapRestartModel(_ panel: QuickSettingsPanelView) {
        feedback.keyDown()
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

    func quickSettingsPanelDidTapNovaTreeCap(_ panel: QuickSettingsPanelView) {
        feedback.keyDown()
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
        // apply 检测到 cap 变化会卸载旧后端并按新 cap 重新加载。
        ai.apply(settings)
        panelNotice = "树容量 \(next.rawValue)，正在重载模型…"
        render()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.panelNotice == "树容量 \(next.rawValue)，正在重载模型…" else { return }
            self.panelNotice = nil
            self.render()
        }
    }

    func quickSettingsPanelDidTapOpenApp(_ panel: QuickSettingsPanelView) {
        feedback.keyDown()
        // 已开启完全访问时由面板上的原生 SwiftUI Link 直接跳转 aipinyin://settings；未开启时原位提示
        panelNotice = "跳转需开启「允许完全访问」，请从主屏幕打开 AI 拼音"
        render()
    }

    func quickSettingsPanelDidTapClearMemory(_ panel: QuickSettingsPanelView) {
        input.clearUserMemory()
        feedback.keyDown()
        panelNotice = "已清空个人记忆（系统词库不受影响）"
        render()
        // 提示是一次性的，1 秒后收起，别一直挂在面板上
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.panelNotice == "已清空个人记忆（系统词库不受影响）" else { return }
            self.panelNotice = nil
            self.render()
        }
    }

    func quickSettingsPanelDidTouchDownLink(_ panel: QuickSettingsPanelView) {
        feedback.keyDown()
    }

    func quickSettingsPanelDidTapAddUserWord(_ panel: QuickSettingsPanelView) {
        feedback.keyDown()
        startUserWordEditing(fromSettings: true)
    }

    func quickSettingsPanelDidTapManageUserWords(_ panel: QuickSettingsPanelView) {
        feedback.keyDown()
        setSettingsExpanded(false)
        endPhraseEditing()
        endUserWordEditing()
        rootView.toolPanel = .userWords
        refreshUserWordPanel()
        render()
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

// MARK: - 剪贴板

extension KeyboardViewController: ClipboardPanelDelegate {
    func clipboardPanel(_ panel: ClipboardPanelView, didSelect text: String) {
        // 面板只占按键区，上屏后不用收起来：连续粘贴几条更顺手，收起靠工具栏那颗键
        input.commitExternalText(text)
        render()
    }

    func clipboardPanel(_ panel: ClipboardPanelView, didDelete id: UUID) {
        guard clipboardStore.remove(id: id) else { return }
        refreshClipboardPanel()
    }

    func clipboardPanel(_ panel: ClipboardPanelView, didTogglePin id: UUID) {
        clipboardStore.togglePin(id: id)
        refreshClipboardPanel()
    }

    func clipboardPanelDidTapClear(_ panel: ClipboardPanelView) {
        // `removeAll` 只清没锁定的：锁定项是用户明确要求「不要被清空」的
        guard clipboardStore.removeAll() else { return }
        refreshClipboardPanel()
    }

    func clipboardPanelDidTouchDown(_ panel: ClipboardPanelView) {
        feedback.keyDown()
    }
}

// MARK: - 常用语

extension KeyboardViewController: PhrasePanelDelegate {
    func phrasePanel(_ panel: PhrasePanelView, didSelect phrase: Phrase) {
        // 上屏的是正文，界面上从来只显示 `displayTitle`（有别名就是别名）。
        // 面板不收起来，一次可以连着插几条
        input.commitExternalText(phrase.trimmedText)
        render()
    }

    func phrasePanel(_ panel: PhrasePanelView, didDelete phrase: Phrase) {
        deletePhrase(phrase)
    }

    func phrasePanel(_ panel: PhrasePanelView, didTapEdit phrase: Phrase) {
        startPhraseEditing(phrase)
    }

    func phrasePanelDidTapAdd(_ panel: PhrasePanelView) {
        startPhraseEditing(nil)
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

    func userWordPanelDidTouchDown(_ panel: UserWordPanelView) {
        feedback.keyDown()
    }
}
