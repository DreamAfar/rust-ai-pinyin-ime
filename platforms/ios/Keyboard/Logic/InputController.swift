import Foundation

/// 键盘的按键规则，不含界面。界面把按键转成这里的方法调用，再按 onChange 重画。
///
/// 规则：
/// - 中文模式下字母交给引擎；.commit 用 insertText 上屏；.passThrough 时按键做它本来的事
///   （空格插空格，回车插换行，退格删一个字）。
/// - 输入中途按标点或数字：先 commitFullSentence 上屏整句，再插入标点或数字。引擎不处理标点。
/// - 一段输入开始时把上文（最多 64 字）交给 engine.setContext；之后本地维护，不每次按键都去问宿主。
/// - 引擎始终停在第 0 页：候选「加载更多」用 engine.candidates(from:count:)，不翻引擎的页，
///   所以空格上屏的总是用户看到的第一个候选。
/// - AI 结果到达时，手指正按着候选、已经往后加载了候选、或者展开了候选网格，就先压着，
///   等这些都结束（或下一次视图变化）时再刷新，不把用户正在看的列表抽走。
///
/// 所有方法都在主线程调用。
final class InputController {
    private let makeEngine: (LexiconSource?) -> IMEEngine
    /// 现在该用哪份词库（键盘里是 EngineFactory.lexiconSource）
    private let currentLexicon: () -> LexiconSource?
    private(set) var engine: IMEEngine?
    /// 建当前引擎时用的词库。键盘重新出现时词库变了（App 刚下完完整词库）就换引擎
    private(set) var engineLexicon: LexiconSource?
    /// 写入宿主的出口。键盘里是 ProxyTextOutput，测试里是记录型假实现
    var output: TextOutput?

    private(set) var view = IMEView.idle
    private(set) var pager = CandidatePager()
    private(set) var context = ContextTracker()

    /// 状态变了（视图、模式），界面据此重画
    var onChange: (() -> Void)?
    /// 引擎建好时通知外面（接 AI 选词）
    var onEngineCreated: ((IMEEngine) -> Void)?
    /// 旧引擎丢掉了（词库换了），外面据此把 AI 从它身上摘下来；新引擎建好时还会有 onEngineCreated
    var onEngineDropped: (() -> Void)?

    private var settings = IMESettings()
    /// 用户在普通输入框里选定的中 / 英文
    private var prefersChinese = true
    /// 网址、邮箱、数字等输入框强制从英文开始
    private var forcedEnglish = false
    private var pendingAIRefresh = false
    /// 刚刚在中文句内英文词/时间后先输出了 `。`：若紧接着提交纯小写域名/后缀/小数位（如 `com`、`rs`、`500`），后置升级为半角 `.`
    private var pendingRetroactiveDot = false
    /// 单调时钟（秒），默认取 `KeyboardTrace.now`；单测可替换以验证耗时统计
    var now: () -> TimeInterval = { KeyboardTrace.now }
    private var latencyStats = KeyboardTrace.KeystrokeLatencyStats()
    /// 最近一次触发异步 AI 重排的按键完成时刻；AI 结果返回或输入结束时清空
    private var aiRequestedAt: TimeInterval?
    /// 最近一次按键解码耗时（毫秒），供键盘内实时诊断读数显示（不落盘、不含输入内容）
    private(set) var lastDecodeMs: Double = 0
    /// 最近一次 `documentContextBeforeInput` 跨进程读耗时（毫秒），同上
    private(set) var lastContextXpcMs: Double = 0
    /// 删除撤销日志：删除键右滑逐步还原、下滑整批撤销都靠它
    private var journal = DeletionJournal()
    /// 正在执行右滑 / 下滑还原：此时写回的文字不该反过来把日志清掉
    private var isRestoring = false
    /// 本批删除是否已经跟宿主对过一次账。
    ///
    /// 每批删除开头读一次代理把上文对齐，之后整批都信本地副本 —— 一批删除里只有键盘自己在改文字，
    /// 副本靠 `didDeleteBackward` 就能跟上，不必逐字读代理（那是跨进程调用，连删几十个字会明显卡）。
    /// 每批开头必须对一次，是因为宿主那边可能刚动过文字或光标（点别处定位、自动更正、自动填充，
    /// 还有些 App 压根不发 `textDidChange`），副本一旦跟不上，记进撤销日志的就是别的字，
    /// 右滑时会把更早以前删掉的内容插回来。
    private var deleteSessionSynced = false
    /// 删除键上滑清空时最多删这么多字：代理只给光标前两三百字，再多多半是宿主异常，别把主线程拖死
    private static let clearLimit = 200
    /// 一次手势要连删多个字：中间过程不必每删一个字都重画界面，攒到结束再画一次
    private var isBatchingChanges = false

    // MARK: - 异步解码（路线 2 / 做法 A）

    /// 串行解码队列：把中文输入的字母解码（`engine.handle(.character)`）挪出主线程，
    /// 按 FIFO 顺序执行，保证候选叠加的时序不乱。引擎内部自带锁，跨线程调用是安全的。
    private let decodeQueue = DispatchQueue(label: "ime.decode", qos: .userInteractive)
    /// 单调递增的按键序号。每个字母键拿到一个序号，解码结果回主线程时据此跳过被新字母覆盖的旧画面
    /// （新结果里已经包含这个字母的组合状态）。
    private var keySeq: UInt64 = 0
    /// 输入会话代际号：换输入框、重置组合、换引擎时递增。
    /// 和 `keySeq` 不同，它不会因为「又敲了下一个字母」而变 —— 用来区分
    /// 「被新字母覆盖的旧画面（可跳过）」和「这次输入已经整体作废（连上屏都不能做）」。
    private var decodeEpoch: UInt64 = 0
    /// 已投递、但还没回主线程落地的字母解码数量（含会被丢弃的过期结果）。
    /// 非字母键操作前要等它归零，保证时序。用计数而不是「最大序号」：计数只增只减，
    /// 不会因为某次重置把它提前清零而让排空失效。
    private var pendingDecodeResults = 0
    /// 测试开关：true 时字母解码走同步路径（`typeLetter` 直接调 `engine.handle`），
    /// 与既有单测的同步语义一致。生产环境保持 false，走异步流水线。
    /// 异步路径的正确性靠真机验证，单测仍用同步路径守住按键规则本身的正确性。
    var decodesSynchronously = false

    /// 原样输入模式（「添加词条」录入面板的**编码**栏用）：字母 / 数字 / 标点直接写进 `output`，
    /// 不进中文解码，也不产生候选。编码是纯 ASCII（如 `github`、`shurufa`），走拼音解码只会
    /// 变成汉字，没法当编码用。
    var insertsRawText = false

    /// 状态变了，通知界面重画；批量删除期间先压着
    private func notifyChange() {
        guard !isBatchingChanges else { return }
        onChange?()
    }

    /// 手指正按在某个候选上。这时到达的 AI 结果先压着，松手后再刷新，免得候选在手指下面换掉
    var isTouchingCandidate = false {
        didSet { applyPendingAIRefreshIfPossible() }
    }

    /// 候选网格展开着：用户在浏览候选，AI 结果同样先压着，收起后再刷新
    var isGridExpanded = false {
        didSet { applyPendingAIRefreshIfPossible() }
    }

    init(makeEngine: @escaping (LexiconSource?) -> IMEEngine, currentLexicon: @escaping () -> LexiconSource?) {
        self.makeEngine = makeEngine
        self.currentLexicon = currentLexicon
        // 单测里 RecordingEngine 无锁，且断言紧跟按键之后；自动切成同步解码，语义与改造前一致。
        // 生产（键盘扩展进程）里 XCTest 框架不存在，保持异步流水线。
        self.decodesSynchronously = NSClassFromString("XCTestCase") != nil
    }

    /// 测试用：引擎和词库无关
    convenience init(makeEngine: @escaping () -> IMEEngine) {
        self.init(makeEngine: { _ in makeEngine() }, currentLexicon: { nil })
    }

    // MARK: - 状态

    var isChineseMode: Bool {
        if let engine { return !engine.isEnglishMode }
        return wantsChinese
    }

    var isComposing: Bool { engine?.isComposing ?? false }

    private var wantsChinese: Bool { !forcedEnglish && prefersChinese }

    /// 拿到引擎，没有就现建。键盘在首帧画完以后调用一次；在那之前就按了字母也会走到这里
    @discardableResult
    func ensureEngine() -> IMEEngine {
        if let engine { return engine }
        let lexicon = currentLexicon()
        let created = makeEngine(lexicon)
        engine = created
        engineLexicon = lexicon
        created.apply(settings)
        created.onAsyncUpdate = { [weak self] in self?.asyncUpdateArrived() }
        if created.isEnglishMode == wantsChinese {
            _ = created.handle(.toggleChineseEnglish)
        }
        onEngineCreated?(created)
        return created
    }

    func apply(_ newSettings: IMESettings) {
        settings = newSettings
        engine?.apply(newSettings)
    }

    /// 键盘重新出现：
    /// - 词库变了（App 刚下完完整词库，或换了版本）：丢掉旧引擎，下次用到时按新词库重建。
    ///   旧引擎释放时会先把个人词库写完，新引擎读到的是最新的；
    /// - 否则个人词库若被别的键盘进程改过就重新读入，要在用户能上屏之前做，
    ///   不然这个引擎下次写盘会把那边学到的词盖掉。
    /// 引擎还没建时不用管（新建的引擎本来就用最新的词库和个人词库）
    func keyboardWillAppear() {
        guard let engine else { return }
        if currentLexicon() != engineLexicon {
            dropEngine()
            return
        }
        engine.reloadUserDictionaryIfChanged()
    }

    private func dropEngine() {
        resetComposition()
        guard let old = engine else { return }
        engine = nil
        engineLexicon = nil
        onEngineDropped?()
        EngineFactory.disposeAsync(old)
    }

    /// 供控制器 `deinit` 取出底层引擎交由后台队列析构，避免主线程等待个人词库落盘或工作线程退出
    func takeEngineForAsyncDispose() -> IMEEngine? {
        guard let old = engine else { return nil }
        onChange = nil
        onEngineCreated = nil
        onEngineDropped = nil
        engine = nil
        engineLexicon = nil
        return old
    }

    // MARK: - 输入框变化

    /// 当前未完成组合的快照；空闲时返回 nil
    func compositionSnapshot() -> String? {
        guard let engine, engine.isComposing else { return nil }
        return engine.compositionSnapshot()
    }

    /// 换了一个输入框（或键盘重新出现）：清掉输入，按输入框类型决定中英文；
    /// 若同一输入框有暂存的未完成组合快照且不强制英文，则恢复该组合继续选字
    func beginField(_ traits: FieldTraits, restoring snapshot: String? = nil) {
        resetComposition()
        journal.removeAll()
        context.invalidate()
        deleteSessionSynced = false
        pendingRetroactiveDot = false
        forcedEnglish = traits.startsInEnglish
        if let snapshot, !snapshot.isEmpty, !forcedEnglish {
            prefersChinese = true
            let engine = ensureEngine()
            // 先换成当前输入框的上文再恢复：快照不带上文，恢复后的候选按这个输入框的上文重排
            context.refresh(from: output?.documentContextBeforeInput)
            engine.setContext(context.text ?? "")
            if case .update(let restoredView) = engine.restoreComposition(snapshot) {
                setView(restoredView)
                return
            }
        }
        guard let engine else {
            notifyChange()
            return
        }
        if engine.isEnglishMode == wantsChinese {
            apply(engine.handle(.toggleChineseEnglish))
        } else {
            notifyChange()
        }
    }

    /// 宿主那边的文字或光标变了：本地上文作废，下次开始输入时重读
    func hostTextDidChange() {
        // 这里**不能**动在途字母解码的序号 / 排空状态：引擎里的拼音组合是引擎自己的状态，
        // 宿主改正文不会让它失效。以前这里把 keySeq 递增、inFlightSeq 清零，后果是快速连打时
        // 刚敲的字母结果被整体丢弃（大写直通是直接 insert，丢了就真没了），而且排空会提前返回，
        // 空格 / 标点可能抢在字母解码前面进引擎，把刚敲的字母漏掉。
        // 真正需要整体作废的是换输入框 / 重置组合 / 换引擎，那些走 `decodeEpoch`。
        context.invalidate()
        pendingRetroactiveDot = false
        // 宿主刚动过文字：下一批删除开头必须重新对账，否则会拿旧副本记撤销日志
        deleteSessionSynced = false
    }

    /// 放弃当前输入（键盘收起、换输入框）
    func resetComposition() {
        drainPendingLetters()
        // 使在途解码结果作废：接下来的操作（换输入框/取消）产生的视图才是最新的
        decodeEpoch &+= 1
        keySeq &+= 1
        pendingAIRefresh = false
        aiRequestedAt = nil
        if let engine, engine.isComposing { engine.reset() }
        setView(.idle)
    }

    /// 取出并清空本次键盘显示周期的匿名聚合按键与 AI 耗时报告（供 `viewWillDisappear` 写日志与诊断快照）
    func takeLatencyReport() -> (summary: String?, stats: KeyboardTrace.KeystrokeLatencyStats) {
        aiRequestedAt = nil
        let snapshot = latencyStats
        let summary = snapshot.summary()
        latencyStats.reset()
        return (summary, snapshot)
    }

    /// 取出并清空本次键盘显示周期的匿名聚合按键与 AI 耗时摘要（供 `viewWillDisappear` 写入 `KeyboardTrace`）
    func takeLatencySummary() -> String? {
        takeLatencyReport().summary
    }

    // MARK: - 按键

    /// 字母。大小写已由界面按上档键处理好
    func typeLetter(_ letter: Character) {
        if insertsRawText {
            insert(String(letter))
            notifyChange()
            return
        }
        guard isChineseMode else {
            insert(String(letter))
            return
        }
        let engine = ensureEngine()
        if !engine.isComposing { prepareContext(for: engine) }
        // 测试走同步路径：单测的 RecordingEngine 无锁，且断言紧跟在 typeLetter 之后，
        // 异步会让它们失效。生产走异步流水线（见下方 decodeQueue.async）。
        if decodesSynchronously {
            let start = now()
            let result = engine.handle(.character(letter))
            let end = now()
            if case .passThrough = result {
                // 未进入中文解码，不计入解码耗时
            } else {
                let decodeMs = (end - start) * 1000.0
                lastDecodeMs = decodeMs
                latencyStats.recordDecode(ms: decodeMs)
                aiRequestedAt = engine.aiPending ? end : nil
            }
            apply(result) { insert(String(letter)) }
            return
        }
        // 路线 2 / 做法 A：把字母解码挪出主线程，主线程这一拍极短，触摸事件能及时派发。
        // 英文直通（大写首字母）等不进中文解码的路径也走同一流水线，保证顺序一致。
        keySeq &+= 1
        let seq = keySeq
        let epoch = decodeEpoch
        pendingDecodeResults += 1
        let start = now()
        decodeQueue.async { [weak self, weak engine] in
            guard let self else { return }
            // 引擎可能已被 drop / dispose（词库换了）。解码前重新取当前引擎，
            // 若已经不是投递时那个，说明结果必然过期，直接放弃，避免访问已释放的 FFI 句柄。
            guard let engine, self.engine === engine else {
                // 引擎已换：本次解码放弃。回主线程清掉在途计数，避免后续 drain 死等
                DispatchQueue.main.async {
                    self.pendingDecodeResults = max(0, self.pendingDecodeResults - 1)
                }
                return
            }
            // 引擎内部自带锁，跨线程调用安全
            let result = engine.handle(.character(letter))
            let end = self.now()
            DispatchQueue.main.async {
                self.pendingDecodeResults = max(0, self.pendingDecodeResults - 1)
                self.finishLetterDecode(result, letter: letter, seq: seq, epoch: epoch, start: start, end: end)
            }
        }
    }

    /// 字母解码结果回主线程。
    /// - `epoch` 不一致：期间换过输入框 / 重置过组合 / 换过引擎，这次输入整体作废，结果直接丢弃；
    /// - 英文直通 / 空闲大写：引擎没缓存这个字母，必须由这里上屏。不能因为「后面又敲了下一个字母」
    ///   就跳过 —— 以前被 `seq != keySeq` 拦掉，快速连打时前一个大写字母会凭空消失；
    /// - 中文组合：被更新的字母结果覆盖时只跳过旧画面，新结果里已经包含这个字母的组合状态。
    private func finishLetterDecode(_ result: IMEResult, letter: Character, seq: UInt64, epoch: UInt64, start: TimeInterval, end: TimeInterval) {
        // 过期结果丢弃：期间发生了使本次输入整体失效的操作（换输入框、取消输入、引擎已重置）
        guard epoch == decodeEpoch else { return }
        if case .passThrough = result {
            // 未进入中文解码，不计入解码耗时
            insert(String(letter))
            notifyChange()
            return
        }
        guard seq == keySeq else { return }
        let decodeMs = (end - start) * 1000.0
        lastDecodeMs = decodeMs
        latencyStats.recordDecode(ms: decodeMs)
        aiRequestedAt = engine?.aiPending == true ? end : nil
        apply(result)
    }

    /// 等待所有在途字母解码回主线程落地（非字母键操作前调用，保证时序）。
    /// 必须在主线程调用；decodeQueue 是串行的，`sync {}` 会排在已投递的解码之后，
    /// 但那只是等「执行完」，结果回主线程是另一次 async，所以要再等计数归零。
    private func drainPendingLetters() {
        assert(Thread.isMainThread)
        // 同步路径没有在途解码，无需排空
        guard !decodesSynchronously, pendingDecodeResults > 0 else { return }
        let started = now()
        let pending = pendingDecodeResults
        // 先等队列里已排队的解码执行完（回主线程落地由 runloop 驱动）
        decodeQueue.sync {}
        // 执行完后，结果回主线程是 async，这里主动跑一拍 runloop 让它们落地
        while pendingDecodeResults > 0 {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        let waited = (now() - started) * 1000.0
        if waited >= 8 {
            let ms = Int(waited.rounded())
            KeyboardTrace.noteDrain(waitMs: ms)
            KeyboardTrace.event("decode.drain", "pending=\(pending) wait=\(ms)ms")
        }
    }

    /// 数字或标点（ASCII）。中文模式按光标前上文智能判定全/半角标点
    func typeSymbol(_ ascii: String) {
        if insertsRawText {
            insert(ascii)
            notifyChange()
            return
        }
        // 输入中途按标点会 commit 整句，必须排在在途字母解码之后
        drainPendingLetters()
        // 分号键方案（微软 / 搜狗 / 紫光）把 `;` 当编码字母：正在组合时并进拼音串，
        // 未组合时仍按标点走（`;` 只能跟在声母后面，不会作为音节首键）
        if ascii == ";", isChineseMode, settings.shuangpin.usesSemicolon,
           let engine, engine.isComposing {
            typeLetter(";")
            return
        }
        let chinese = isChineseMode
        if chinese, PunctuationMap.usesContext(for: ascii), !context.isFresh {
            // 在提交当前组合前先同步宿主上文，避免 insertText 后同帧读 documentContextBeforeInput 出现宿主延迟
            context.refresh(from: output?.documentContextBeforeInput)
        }
        if let engine, engine.isComposing {
            apply(engine.commitFullSentence())
        }
        let contextBefore = context.text
        let out = PunctuationMap.output(for: ascii, chineseMode: chinese, contextBefore: contextBefore)
        let armRetroactiveDot = chinese
            && ascii == "."
            && out == "。"
            && PunctuationMap.canRetroactivelyConvertDot(contextBefore: contextBefore)
        insert(out)
        pendingRetroactiveDot = armRetroactiveDot
    }

    /// 原样上屏的字符（中英文模式都不经全角转换，如 x 上划输入半角小数点 `.`）
    func typeLiteral(_ text: String) {
        if insertsRawText {
            insert(text)
            notifyChange()
            return
        }
        drainPendingLetters()
        if let engine, engine.isComposing {
            apply(engine.commitFullSentence())
        }
        insert(text)
    }

    /// 语音识别结果上屏（不触发上一句句号 `。` 的半角回溯升级）
    func commitVoiceTranscript(_ text: String) {
        commitExternalText(text)
    }

    /// 外部来源的文字上屏：剪贴板、常用语。
    ///
    /// 原样插入，不做标点全半角转换，也不参与「上一句句号」的回溯升级 ——
    /// 粘贴进来的一段话不是「正在打的这一句」，不该被智能标点改写。
    func commitExternalText(_ text: String) {
        guard !text.isEmpty else { return }
        drainPendingLetters()
        if let engine, engine.isComposing {
            apply(engine.commitFullSentence())
        }
        pendingRetroactiveDot = false
        insert(text)
    }

    func space() {
        // 原样输入模式（编码栏）里空格没有意义：编码会去掉分隔符，别让用户以为空格算进去了
        if insertsRawText {
            notifyChange()
            return
        }
        let wasComposing = engine?.isComposing ?? false
        let aiReady = wasComposing ? (!(engine?.aiPending ?? false) && !pendingAIRefresh) : false
        send(.space) { insert(" ") }
        if wasComposing, engine?.isComposing != true {
            latencyStats.recordSpaceCommit(aiReady: aiReady)
        }
    }

    func returnKey() {
        send(.enter) { insert("\n") }
    }

    /// 软换行：先把正在组合的拼音落地，再往输入框写一个 `\n`。
    ///
    /// 和 `returnKey()` 的区别：这里**不走引擎的 `.enter`**。
    /// 有些宿主把回车键当成「发送」，用户想换行只能靠这条路径；
    /// 而 `.enter` 在引擎里带有「确认组字」的语义，聊天框里按下去可能直接发出去。
    func insertNewline() {
        drainPendingLetters()
        if let engine, engine.isComposing {
            apply(engine.commitFullSentence())
        }
        pendingRetroactiveDot = false
        insert("\n")
    }

    /// 把正在组的拼音原样上屏（用于全选 / 剪切前落地）。
    ///
    /// 当前实现的预编辑是自绘的、不写进宿主的组字区，所以宿主看到的正文里没有正在打的拼音。
    /// 全选要选宿主里的正文，先落地才不会把这段字漏掉。没在组字时什么也不做。
    @discardableResult
    func commitCompositionIfNeeded() -> Bool {
        drainPendingLetters()
        guard let engine, engine.isComposing else { return false }
        apply(engine.commitFullSentence())
        pendingRetroactiveDot = false
        return true
    }

    /// 清空正在打的拼音编码（等于 Esc），不动输入框里已有的字。
    /// 没在组合时什么也不做，返回 false。
    @discardableResult
    func clearComposition() -> Bool {
        drainPendingLetters()
        guard engine?.isComposing == true else { return false }
        send(.escape) { }
        return true
    }

    /// 输入框里当前选中的文字。没选中时为 nil
    var selectedText: String? { output?.selectedText }

    func backspace() {
        if insertsRawText {
            deleteBackward()
            notifyChange()
            return
        }
        // 先等字母解码落地，再读 preeditText / 组合快照，否则撤销日志会记错（`send` 里还有一次 drain，幂等）
        drainPendingLetters()
        let before = view.preeditText
        let wasComposing = engine?.isComposing == true
        // 双拼下 `preeditText` 是全拼音节串（敲 `wom` 显示 `wo'men`），一个按键对应好几个显示字符，
        // 从字符差集反推按键必然多算。删之前拍一份组合快照，右滑恢复时整串交回引擎。
        let snapshot = wasComposing ? engine?.compositionSnapshot() : nil
        send(.backspace) { deleteBackwardRecording() }
        guard wasComposing else { return }
        // 引擎没吃这次退格（走了 passThrough，删的是输入框里的字，已经记过 `.text`）：
        // 再补一条组合快照就会凭空多出一步可还原的量
        guard view.preeditText != before else { return }
        if let snapshot {
            journal.record(.compositionStep(snapshot))
        } else {
            // 引擎没给快照：退回按字符差集记按键，全拼下这条路是对的
            recordRemovedKeys(from: before, to: view.preeditText)
        }
    }

    // MARK: - 删除键滑动（按住不放左右滑 / 上滑 / 下滑）

    /// 删除键按住横向滑动：`steps` 为负是继续删（左滑），为正是还原（右滑）。
    /// 返回是否真的产生了变化（触感只在有变化时给）
    @discardableResult
    func slideDelete(_ steps: Int) -> Bool {
        guard steps != 0 else { return false }
        // 一次滑动可能删好几个字：逐字重画界面会明显卡顿，攒到最后统一画一次
        isBatchingChanges = true
        defer {
            isBatchingChanges = false
            onChange?()
        }
        if steps < 0 {
            var changed = false
            for _ in 0..<(-steps) {
                if !backspaceOneStep() { break }
                changed = true
            }
            return changed
        }
        return restore(journal.undoCharacters(steps))
    }

    /// 删除键上滑：清空正在输入的拼音组合；输入框里还有内容时从光标处往前一并清空
    @discardableResult
    func clearAll() -> Bool {
        drainPendingLetters()
        isBatchingChanges = true
        var changed = false
        defer {
            isBatchingChanges = false
            if changed { onChange?() }
        }
        if let engine, engine.isComposing {
            if let snapshot = engine.compositionSnapshot() {
                journal.record(.composition(snapshot))
            }
            engine.reset()
            setView(engine.currentView())
            changed = true
        }
        // 代理只能从光标处往前删，没有「全选删除」：逐字删到没有为止。
        //
        // 上文只读**一次**：每删一个字都去问代理是跨进程调用，长文本下 200 次能把主线程拖住，
        // 用户看到的就是「上滑清空卡一下」。读到的这一窗（≤ clearLimit）正好就是要删的量。
        let before = output?.documentContextBeforeInput ?? ""
        for ch in before.suffix(Self.clearLimit).reversed() {
            journal.record(.text(ch))
            deleteBackward()
            changed = true
        }
        pendingRetroactiveDot = false
        return changed
    }

    /// 删除键下滑：撤销上一个删除批次（一整段滑动删除，或一次上滑清空）
    @discardableResult
    func undoLastDeletion() -> Bool {
        restore(journal.undoLastBurst())
    }

    /// 删除手势结束（抬手）：之后的下滑只撤销新手势里删掉的东西
    func sealDeleteBurst() {
        journal.sealBurst()
        // 下一批删除开头重新跟宿主对账
        deleteSessionSynced = false
    }

    /// 退格一次，返回是否真的删掉了什么
    private func backspaceOneStep() -> Bool {
        if engine?.isComposing != true {
            let available = context.isFresh
                ? (context.text ?? "")
                : (output?.documentContextBeforeInput ?? "")
            guard !available.isEmpty else { return false }
        }
        backspace()
        return true
    }

    /// 退格一次，并把删掉的字符记进撤销日志。
    ///
    /// 每批删除的第一个字以宿主为准（读一次代理），之后整批信本地副本：一批删除里只有键盘自己在改
    /// 文字，副本一定跟得上；而逐字读代理是跨进程调用，连删几十个字会明显卡。
    private func deleteBackwardRecording() {
        if !deleteSessionSynced {
            // 和宿主对账：宿主给的可能是空串（真没东西可删），也可能是刚被自动更正改过的文字
            context.refresh(from: output?.documentContextBeforeInput)
            deleteSessionSynced = true
        }
        let cached = context.isFresh ? context.text?.last : nil
        if let deleted = cached ?? output?.documentContextBeforeInput?.last {
            journal.record(.text(deleted))
        }
        deleteBackward()
    }

    /// 引擎吃掉了一次退格：拼音串少了几个按键，逐个记下来供还原。
    /// `preeditText` 就是按键串（双拼下两键一个音节，分隔符 `'` 不是按键，要滤掉）
    private func recordRemovedKeys(from before: String, to after: String) {
        guard before != after, before.hasPrefix(after) else { return }
        for ch in before.dropFirst(after.count) where ch != "'" {
            journal.record(.key(ch))
        }
    }

    /// 执行一次还原：写回文字 → 重新键入按键 → 恢复拼音组合，顺序与删除时相反
    private func restore(_ plan: DeletionJournal.Restore) -> Bool {
        guard !plan.isEmpty else { return false }
        // 还原过程中写回的文字不能反过来把日志清掉（见 `insert`）。要在 `drainPendingLetters`
        // 之前置位：排空时落地的在途字母也会走 `insert`，那时清日志会把剩下的可还原量一起清掉
        isRestoring = true
        defer { isRestoring = false }
        // 还原会重新键入按键、恢复组合，必须排在在途字母解码之后
        drainPendingLetters()
        if !plan.text.isEmpty {
            insert(plan.text)
        }
        if !plan.keys.isEmpty, let engine {
            var result = IMEResult.update(view)
            for ch in plan.keys {
                result = engine.handle(.character(ch))
            }
            apply(result)
        }
        if let snapshot = plan.composition, let engine {
            switch engine.restoreComposition(snapshot) {
            case .update(let restored):
                setView(restored)
            case .commit(let text, let restored):
                insert(text)
                setView(restored)
            case .passThrough:
                // 快照没能恢复（引擎换了、快照过期）：把视图对齐引擎现状，
                // 免得界面停在一个引擎里已经不存在的组合上
                setView(engine.currentView())
            }
        }
        notifyChange()
        return true
    }

    /// 空格触控板左右移动光标：
    /// - 正在拼音组合时按音节左右移动拼音光标（方便滑动定位要改写的音节），到达首尾边界后立即停止，避免无意义的重复解码与触感抖动；
    /// - 空闲时直接移动宿主输入框光标，并作废本地上文缓存以便下次输入重新读取新光标处的上文。
    /// 返回本次调用是否实际产生了光标移动。
    @discardableResult
    func moveCursor(byCharacterOffset offset: Int) -> Bool {
        guard offset != 0 else { return false }
        if let engine, engine.isComposing {
            drainPendingLetters()
            let key: IMEKey = offset < 0 ? .cursorLeft : .cursorRight
            var moved = false
            for _ in 0..<abs(offset) {
                if offset < 0,
                   view.cursorBytePos == 0,
                   view.editedByteRange == nil,
                   view.activeSyllableIndex == 0 || view.syllableSpans.isEmpty {
                    break
                }
                let rightEnd = view.syllableSpans.last?.end ?? view.preeditText.utf8.count
                if offset > 0,
                   view.activeSyllableIndex == nil,
                   view.editedByteRange == nil,
                   view.cursorBytePos >= rightEnd {
                    break
                }
                let before = (view.activeSyllableIndex, view.cursorBytePos, view.editedByteRange)
                apply(engine.handle(key))
                let after = (view.activeSyllableIndex, view.cursorBytePos, view.editedByteRange)
                if after == before {
                    break
                }
                moved = true
            }
            return moved
        }
        output?.adjustTextPosition(byCharacterOffset: offset)
        context.invalidate()
        pendingRetroactiveDot = false
        return true
    }

    func toggleLanguage() {
        // 原样输入模式（编码栏）里中英切换没有意义，别让它把引擎的语言偏好改掉
        guard !insertsRawText else { return }
        drainPendingLetters()
        pendingRetroactiveDot = false
        let engine = ensureEngine()
        let wasEnglish = engine.isEnglishMode
        apply(engine.handle(.toggleChineseEnglish))
        // 强制英文的输入框里临时切换，不改变用户平时的选择。引擎没切过去（还没有中文词库时只能打英文）也不改：
        // 否则词库下完、换了引擎之后会从英文开始
        if !forcedEnglish, engine.isEnglishMode != wasEnglish { prefersChinese = !engine.isEnglishMode }
    }

    /// 点选候选，index 是 pager.candidates 里的下标（不一定等于引擎的全局下标，见 CandidatePager）
    func selectCandidate(at index: Int) {
        drainPendingLetters()
        guard let engine, engine.isComposing, let globalIndex = pager.engineIndex(at: index) else { return }
        apply(engine.selectCandidate(at: globalIndex))
    }

    /// 整句样式里点备选：把词块的字符区间和备选起点交给引擎锁段 / 上屏。
    func pickNovaChoice(visibleIndex: Int, block: IMECandidateBlock,
                        alternative: IMECandidateAlternative) {
        drainPendingLetters()
        guard let engine, engine.isComposing, block.end > block.start else { return }
        let from = alternative.from.map { max(block.start, min($0, block.end - 1)) } ?? block.start
        apply(engine.pickNovaChoice(
            visibleIndex: visibleIndex,
            start: block.start,
            end: block.end,
            from: from,
            text: alternative.text))
    }

    func tapSyllable(at index: Int) {
        drainPendingLetters()
        guard let engine, engine.isComposing else { return }
        let result = engine.tapSyllable(at: index)
        aiRequestedAt = engine.aiPending ? now() : nil
        apply(result)
    }

    /// 长按候选「删除这个词」：删掉这条个人记忆（词频、自造词、上文改选、搭配）并刷新候选。
    /// index 是 pager.candidates 的下标；列表会过滤掉显示不出来的候选，先换算成引擎下标。
    /// 返回是否真的删到了——系统词库自带的词删不掉，这时候候选不会变
    @discardableResult
    func forgetCandidate(at index: Int) -> Bool {
        drainPendingLetters()
        guard let engine, engine.isComposing, let global = pager.engineIndex(at: index) else { return false }
        let (deleted, newView) = engine.forgetCandidate(atVisibleIndex: global)
        guard deleted else { return false }
        aiRequestedAt = nil
        setView(newView)
        return true
    }

    /// 清空全部个人记忆（快捷设置里用）。系统词库不受影响，正在输入的候选按清空后的词库重算
    func clearUserMemory() {
        drainPendingLetters()
        guard let engine else { return }
        aiRequestedAt = nil
        setView(engine.clearUserMemory())
    }

    /// 往后再取一批候选（一页的量），接在列表后面。不翻引擎的页。取到能显示的新候选返回 true
    @discardableResult
    func loadMoreCandidates() -> Bool {
        guard let engine, engine.isComposing else { return false }
        let shownBefore = pager.candidates.count
        // 一批全是显示不出来的生僻字时接着取下一批，免得列表停在那里滚不动
        var attempts = 0
        while pager.hasMore && pager.candidates.count == shownBefore && attempts < 8 {
            attempts += 1
            let offset = pager.fetchedCount
            let more = engine.candidates(from: offset, count: max(1, pager.pageSize))
            pager.append(more, at: offset)
            guard pager.fetchedCount > offset else { break }
        }
        guard pager.candidates.count > shownBefore else { return false }
        notifyChange()
        return true
    }

    // MARK: - AI

    /// AI 结果到了：重排候选（引擎返回的总是第 0 页，往后加载过的候选一并丢掉）
    func refreshAfterAI() {
        pendingAIRefresh = false
        guard let engine, engine.isComposing else { return }
        setView(engine.refreshAfterAI())
    }

    /// 宿主那边（如本地模型刚加载好）要求按 AI 重排：用户正在看候选列表时先压着，松手或收起后再刷新，
    /// 不在手指底下换掉候选
    func requestAIRefresh() {
        scheduleAIRefresh()
    }

    /// 用户正在看候选列表：手指按着候选、往后加载过候选，或者展开了网格
    private var holdsAIRefresh: Bool {
        isTouchingCandidate || isGridExpanded || pager.hasLoadedMore
    }

    private func asyncUpdateArrived() {
        if let requestedAt = aiRequestedAt {
            aiRequestedAt = nil
            if engine?.isComposing == true {
                latencyStats.recordAIWait(ms: (now() - requestedAt) * 1000.0)
            }
        }
        scheduleAIRefresh()
    }

    private func scheduleAIRefresh() {
        guard engine?.isComposing == true else { return }
        if holdsAIRefresh {
            pendingAIRefresh = true
        } else {
            refreshAfterAI()
        }
    }

    private func applyPendingAIRefreshIfPossible() {
        guard pendingAIRefresh, !holdsAIRefresh else { return }
        refreshAfterAI()
    }

    // MARK: - 内部

    private func send(_ key: IMEKey, passThrough: () -> Void) {
        // 空格/回车/退格必须排在在途字母解码之后，否则拼音还没解码完就上屏/删错
        drainPendingLetters()
        guard let engine, isChineseMode || engine.isComposing else {
            passThrough()
            notifyChange()
            return
        }
        let measureDecode = (key == .backspace && engine.isComposing)
        let start = measureDecode ? now() : 0
        let result = engine.handle(key)
        if measureDecode {
            let end = now()
            if case .passThrough = result {
                // 未走引擎解码，不计入解码耗时
            } else {
                latencyStats.recordDecode(ms: (end - start) * 1000.0)
                aiRequestedAt = engine.aiPending ? end : nil
            }
        } else if !engine.isComposing {
            aiRequestedAt = nil
        }
        apply(result, passThrough: passThrough)
    }

    private func prepareContext(for engine: IMEEngine) {
        if !context.isFresh {
            let start = now()
            context.refresh(from: output?.documentContextBeforeInput)
            lastContextXpcMs = (now() - start) * 1000.0
        }
        // 刚问过宿主：给 nil（空输入框通常如此）就是没有上文。传 nil 会让引擎沿用之前输入框里的上屏历史
        engine.setContext(context.text ?? "")
    }

    private func apply(_ result: IMEResult, passThrough: () -> Void = {}) {
        switch result {
        case .update(let newView):
            setView(newView)
        case .commit(let text, let newView):
            insert(text)
            setView(newView)
        case .passThrough:
            passThrough()
            notifyChange()
        }
    }

    private func setView(_ newView: IMEView) {
        view = newView
        pager.apply(newView)
        if engine?.isComposing != true {
            aiRequestedAt = nil
        }
        if pendingAIRefresh {
            if engine?.isComposing != true {
                // 输入已经结束，压着的结果没用了
                pendingAIRefresh = false
            } else if !holdsAIRefresh, let engine {
                // 新视图回到了第一页、用户也不在看列表了：把压着的 AI 结果补上
                pendingAIRefresh = false
                let refreshed = engine.refreshAfterAI()
                view = refreshed
                pager.apply(refreshed)
            }
        }
        notifyChange()
    }

    private func insert(_ text: String) {
        guard !text.isEmpty else { return }
        // 有新内容上屏，撤销链就断了：之前删掉的字符再「还原」只会插到新内容后面，
        // 位置和上下文都不对（删了「今天」、又打了「明天」、右滑把「今天」插到「明天」后面）。
        // 所以用户输入一旦落地就把日志作废；右滑 / 下滑自己写回文字时不走这条清理。
        if !isRestoring {
            journal.removeAll()
        }
        if pendingRetroactiveDot {
            pendingRetroactiveDot = false
            if context.text?.last == "。", PunctuationMap.shouldRetroactivelyUpgradeDot(followedBy: text) {
                output?.deleteBackward()
                context.didDeleteBackward()
                output?.insertText(".")
                context.didInsert(".")
            }
        }
        output?.insertText(text)
        context.didInsert(text)
    }

    private func deleteBackward() {
        pendingRetroactiveDot = false
        output?.deleteBackward()
        context.didDeleteBackward()
    }
}
