import XCTest

/// 键盘按键规则，对着记录型的假引擎和假输入框测
final class InputControllerTests: XCTestCase {
    private var engine: RecordingEngine!
    private var output: RecordingTextOutput!
    private var controller: InputController!
    private var changes = 0

    override func setUp() {
        super.setUp()
        engine = RecordingEngine()
        output = RecordingTextOutput()
        let engine = self.engine!
        controller = InputController(makeEngine: { engine })
        controller.output = output
        controller.onChange = { [weak self] in self?.changes += 1 }
    }

    private func type(_ letters: String) {
        letters.forEach { controller.typeLetter($0) }
    }

    // MARK: - 中文模式

    func testLettersGoToEngineAndCommitIsInserted() {
        type("ni")
        XCTAssertEqual(engine.handledKeys, [.character("n"), .character("i")])
        XCTAssertTrue(output.operations.isEmpty, "输入中途不应写入宿主")
        XCTAssertTrue(controller.isComposing)
        XCTAssertEqual(controller.pager.candidates.map(\.text), ["c0", "c1", "c2"])

        controller.space()
        XCTAssertEqual(output.operations, [.insert("<ni>")])
        XCTAssertFalse(controller.isComposing)
        XCTAssertEqual(controller.view, .idle)
        XCTAssertTrue(controller.pager.candidates.isEmpty)
    }

    func testEngineIsCreatedLazilyOnFirstLetter() {
        var created = 0
        controller.onEngineCreated = { _ in created += 1 }
        XCTAssertNil(controller.engine)
        type("a")
        XCTAssertNotNil(controller.engine)
        XCTAssertEqual(created, 1)
        type("b")
        XCTAssertEqual(created, 1)
    }

    func testIdleKeysPassThroughToDefaultAction() {
        controller.ensureEngine()
        controller.space()
        controller.returnKey()
        controller.backspace()
        XCTAssertEqual(engine.handledKeys, [.space, .enter, .backspace])
        XCTAssertEqual(output.operations, [.insert(" "), .insert("\n"), .delete])
    }

    func testIdleKeysWorkBeforeEngineExists() {
        controller.space()
        controller.backspace()
        XCTAssertNil(controller.engine)
        XCTAssertEqual(output.operations, [.insert(" "), .delete])
    }

    func testBackspaceWhileComposingGoesToEngine() {
        type("ni")
        controller.backspace()
        XCTAssertEqual(engine.handledKeys.last, .backspace)
        XCTAssertTrue(output.operations.isEmpty)
        XCTAssertEqual(controller.view.preeditText, "n")
    }

    func testReturnWhileComposingCommitsRawPinyin() {
        type("ni")
        controller.returnKey()
        XCTAssertEqual(output.operations, [.insert("ni")])
    }

    func testSelectCandidateCommits() {
        type("ni")
        controller.selectCandidate(at: 2)
        XCTAssertEqual(engine.calls.last, .select(2))
        XCTAssertEqual(output.inserted, ["c2"])
    }

    func testTapSyllableGoesToEngine() {
        type("nihao")
        controller.tapSyllable(at: 1)
        XCTAssertEqual(engine.calls.last, .tapSyllable(1))
        XCTAssertEqual(controller.view.activeSyllableIndex, 1)
    }

    // MARK: - 标点与数字

    func testPunctuationWhileComposingCommitsSentenceFirst() {
        type("ni")
        controller.typeSymbol(",")
        XCTAssertEqual(output.inserted, ["[ni]", "，"])
        XCTAssertEqual(engine.count(.commitFullSentence), 1)
        XCTAssertFalse(engine.handledKeys.contains(.character(",")), "标点不能送进引擎")
        XCTAssertFalse(controller.isComposing)
    }

    func testDigitWhileComposingCommitsSentenceFirst() {
        type("hao")
        controller.typeSymbol("1")
        XCTAssertEqual(output.inserted, ["[hao]", "1"])
    }

    func testIdlePunctuationIsChineseInChineseModeAndAsciiInEnglishMode() {
        controller.typeSymbol(".")
        controller.toggleLanguage()
        XCTAssertFalse(controller.isChineseMode)
        controller.typeSymbol(".")
        XCTAssertEqual(output.inserted, ["。", "."])
        XCTAssertEqual(engine.count(.commitFullSentence), 0, "空闲时不必调用 commitFullSentence")
    }

    func testLiteralKeepsHalfWidthDotEvenInChineseMode() {
        type("ni")
        controller.typeLiteral(".")
        XCTAssertEqual(output.inserted, ["[ni]", "."])
        XCTAssertEqual(engine.count(.commitFullSentence), 1)
    }

    func testChineseQuotesPairUsingLocalContext() {
        output.hostText = "他说"
        controller.typeSymbol("\"")
        type("ni")
        controller.space()
        controller.typeSymbol("\"")
        XCTAssertEqual(output.inserted, ["“", "<ni>", "”"])
    }

    func testSmartPunctuationForTimeDecimalAndHostPortInChineseMode() {
        // 1. 12:00（空闲直接敲数字与冒号，首次读宿主上文后自动输出半角 :）
        controller.typeSymbol("1")
        controller.typeSymbol("2")
        controller.typeSymbol(":")
        controller.typeSymbol("0")
        controller.typeSymbol("0")
        XCTAssertEqual(output.hostText, "12:00")

        // 2. 3.14
        output.hostText = "价格"
        controller.hostTextDidChange()
        controller.typeSymbol("3")
        controller.typeSymbol(".")
        controller.typeSymbol("1")
        controller.typeSymbol("4")
        XCTAssertEqual(output.hostText, "价格3.14")

        // 3. localhost:8080（组合态输入英文词后直接按冒号，提交后立即看到 localhost 并输出半角 :）
        output.hostText = "访问"
        controller.hostTextDidChange()
        type("localhost")
        controller.returnKey() // 提交原文 localhost
        controller.typeSymbol(":")
        for d in "8080" { controller.typeSymbol(String(d)) }
        XCTAssertEqual(output.hostText, "访问localhost:8080")

        // 4. 中文句中英文词后打句号再接纯小写域名后缀：后置将「。」自动升级为「.」
        output.hostText = "打开GitHub"
        controller.hostTextDidChange()
        controller.typeSymbol(".")
        XCTAssertEqual(output.hostText, "打开GitHub。")
        type("com")
        controller.returnKey()
        XCTAssertEqual(output.hostText, "打开GitHub.com")

        // 5. 中文句中英文词后打句号再接中文句子：保持中文句号「。」
        output.hostText = "我买了iPhone"
        controller.hostTextDidChange()
        controller.typeSymbol(".")
        XCTAssertEqual(output.hostText, "我买了iPhone。")
        type("hao")
        controller.space() // RecordingEngine 提交 "<hao>"（非纯小写英文后缀）
        XCTAssertEqual(output.hostText, "我买了iPhone。<hao>")

        // 6. 英文词后打中文句号「。」，随后用语音上屏纯小写英文（如 ok / com）：绝不把上一句的「。」回溯改成「.」
        output.hostText = "打开GitHub"
        controller.hostTextDidChange()
        controller.typeSymbol(".")
        XCTAssertEqual(output.hostText, "打开GitHub。")
        controller.commitVoiceTranscript("ok")
        XCTAssertEqual(output.hostText, "打开GitHub。ok")
    }

    // MARK: - 上文

    func testContextIsReadOncePerCompositionAndTrackedLocally() {
        output.hostText = "今天天气"
        type("ni")
        XCTAssertEqual(engine.contexts, ["今天天气"])
        XCTAssertEqual(output.contextReads, 1, "只在输入开始时读一次")
        controller.space()
        type("h")
        XCTAssertEqual(output.contextReads, 1, "上屏之后用本地副本，不再问宿主")
        XCTAssertEqual(engine.contexts, ["今天天气", "今天天气<ni>"])
    }

    func testHostChangeInvalidatesLocalContext() {
        output.hostText = "甲"
        type("a")
        controller.space()
        output.hostText = "乙"
        controller.hostTextDidChange()
        type("b")
        XCTAssertEqual(output.contextReads, 2)
        XCTAssertEqual(engine.contexts.last, "乙")
    }

    func testContextIsTrimmedTo64Characters() {
        output.hostText = String(repeating: "一二三四五", count: 30)
        type("a")
        let context = engine.contexts.first ?? nil
        XCTAssertEqual(context?.count, 64)
        XCTAssertEqual(context, String(output.hostText.suffix(64)))
    }

    /// 宿主给 nil（空输入框）就是没有上文：传 ""，不能传 nil 让引擎沿用之前输入框里的上屏历史（SW-3）
    func testNilHostContextIsPassedAsEmptyText() {
        output.contextUnavailable = true
        type("a")
        XCTAssertEqual(engine.contexts, [""])
        controller.space()
        type("b")
        XCTAssertEqual(engine.contexts, ["", "<a>"], "之后用本地副本")
    }

    func testBackspaceUpdatesLocalContext() {
        output.hostText = "你好吗"
        type("a")
        controller.space()  // 上文：你好吗<a>
        controller.backspace()
        type("b")
        XCTAssertEqual(engine.contexts.last, "你好吗<a")
        XCTAssertEqual(output.contextReads, 1)
    }

    func testMoveCursorWhenIdleAdjustsHostPositionAndInvalidatesContext() {
        output.hostText = "今天天气很好"
        type("a")
        controller.space()
        XCTAssertEqual(output.contextReads, 1)
        XCTAssertTrue(controller.context.isFresh)

        controller.moveCursor(byCharacterOffset: -2)
        controller.moveCursor(byCharacterOffset: 1)
        XCTAssertEqual(output.operations.suffix(2), [.moveCursor(-2), .moveCursor(1)])
        XCTAssertFalse(controller.context.isFresh, "移动光标后必须作废本地上文缓存")

        output.hostText = "今天天"
        type("b")
        XCTAssertEqual(output.contextReads, 2, "光标移动后下次输入应重新读取宿主上文")
        XCTAssertEqual(engine.contexts.last, "今天天")
    }

    func testMoveCursorWhileComposingMovesSyllableCursorInsteadOfHostText() {
        type("nihao")
        XCTAssertTrue(controller.moveCursor(byCharacterOffset: -2))
        XCTAssertTrue(controller.moveCursor(byCharacterOffset: 1))
        XCTAssertEqual(engine.handledKeys.suffix(3), [.cursorLeft, .cursorLeft, .cursorRight])
        XCTAssertTrue(output.operations.isEmpty, "组合态移动光标不应移动宿主输入框光标")

        // 撞到左/右边界后立即停止，不再向引擎重复发送冗余光标键且返回 false
        XCTAssertTrue(controller.moveCursor(byCharacterOffset: -10))
        XCTAssertEqual(controller.view.cursorBytePos, 0)
        let callCountAtLeftWall = engine.handledKeys.count
        XCTAssertFalse(controller.moveCursor(byCharacterOffset: -3))
        XCTAssertEqual(engine.handledKeys.count, callCountAtLeftWall)

        XCTAssertTrue(controller.moveCursor(byCharacterOffset: 10))
        XCTAssertEqual(controller.view.cursorBytePos, 5)
        let callCountAtRightWall = engine.handledKeys.count
        XCTAssertFalse(controller.moveCursor(byCharacterOffset: 1))
        XCTAssertFalse(controller.moveCursor(byCharacterOffset: 2))
    }

    // MARK: - 中英文与输入框

    func testEnglishModeInsertsLettersDirectly() {
        controller.toggleLanguage()
        type("Hi")
        controller.space()
        XCTAssertEqual(output.inserted, ["H", "i", " "])
        XCTAssertFalse(engine.handledKeys.contains(.character("H")))
    }

    func testToggleWhileComposingCommitsRawLetters() {
        type("ni")
        controller.toggleLanguage()
        XCTAssertEqual(output.inserted, ["ni"])
        XCTAssertFalse(controller.isChineseMode)
    }

    func testAsciiFieldStartsInEnglishAndNormalFieldRestoresChinese() {
        controller.beginField(FieldTraits(keyboardType: .URL))
        XCTAssertFalse(controller.isChineseMode)
        type("a")
        XCTAssertEqual(output.inserted, ["a"])
        // 引擎此时才建，也应是英文
        controller.ensureEngine()
        XCTAssertTrue(engine.isEnglishMode)

        controller.beginField(FieldTraits(keyboardType: .default))
        XCTAssertTrue(controller.isChineseMode)
    }

    func testUserChoiceOfEnglishSurvivesFieldChange() {
        controller.ensureEngine()
        controller.toggleLanguage()
        controller.beginField(FieldTraits(keyboardType: .default))
        XCTAssertFalse(controller.isChineseMode)
    }

    func testTemporaryToggleInAsciiFieldDoesNotChangePreference() {
        controller.ensureEngine()
        controller.beginField(FieldTraits(keyboardType: .emailAddress))
        controller.toggleLanguage()
        XCTAssertTrue(controller.isChineseMode)
        controller.beginField(FieldTraits(keyboardType: .emailAddress))
        XCTAssertFalse(controller.isChineseMode)
        controller.beginField(FieldTraits(keyboardType: .default))
        XCTAssertTrue(controller.isChineseMode)
    }

    func testFieldChangeResetsComposition() {
        type("ni")
        controller.beginField(FieldTraits())
        XCTAssertTrue(engine.calls.contains(.reset))
        XCTAssertFalse(controller.isComposing)
        XCTAssertEqual(controller.view, .idle)
        XCTAssertTrue(output.operations.isEmpty, "换输入框时丢弃拼音，不上屏")
    }

    func testResetComposition() {
        type("ni")
        controller.resetComposition()
        XCTAssertFalse(controller.isComposing)
        XCTAssertTrue(controller.pager.candidates.isEmpty)
    }

    // MARK: - 候选翻页

    func testLoadMoreCandidatesAppendsPagesWithoutPagingTheEngine() {
        engine.candidateCount = 25
        engine.pageSize = 10
        type("a")
        XCTAssertEqual(controller.pager.candidates.count, 10)
        let before = changes
        XCTAssertTrue(controller.loadMoreCandidates())
        XCTAssertEqual(controller.pager.candidates.count, 20)
        XCTAssertGreaterThan(changes, before, "加载了更多要重画")
        XCTAssertTrue(controller.loadMoreCandidates())
        XCTAssertEqual(controller.pager.candidates.map(\.text), (0..<25).map { "c\($0)" })
        XCTAssertFalse(controller.loadMoreCandidates())
        XCTAssertEqual(engine.calls.filter { if case .candidates = $0 { return true } else { return false } },
                       [.candidates(10, 10), .candidates(20, 10)])
        XCTAssertFalse(engine.handledKeys.contains(.pageDown), "不翻引擎的页（SW-1）")
        XCTAssertEqual(controller.view.pageIndex, 0)
    }

    func testSpaceAfterLoadingMoreGoesToTheEngineOnPageZero() {
        engine.candidateCount = 25
        engine.pageSize = 10
        type("a")
        controller.loadMoreCandidates()
        controller.space()
        XCTAssertEqual(engine.handledKeys.last, .space)
        XCTAssertEqual(output.inserted, ["<a>"])
    }

    // MARK: - AI 异步结果

    func testAsyncUpdateRefreshesImmediately() {
        type("ni")
        engine.fireAsyncUpdate()
        XCTAssertEqual(engine.count(.refreshAfterAI), 1)
    }

    func testAsyncUpdateWaitsWhileTouchingCandidate() {
        type("ni")
        controller.isTouchingCandidate = true
        engine.fireAsyncUpdate()
        XCTAssertEqual(engine.count(.refreshAfterAI), 0, "手指按着候选时不能刷新")
        controller.isTouchingCandidate = false
        XCTAssertEqual(engine.count(.refreshAfterAI), 1)
        controller.isTouchingCandidate = true
        controller.isTouchingCandidate = false
        XCTAssertEqual(engine.count(.refreshAfterAI), 1, "没有新结果就不刷新")
    }

    func testAsyncUpdateWhenIdleIsIgnored() {
        controller.ensureEngine()
        engine.fireAsyncUpdate()
        XCTAssertEqual(engine.count(.refreshAfterAI), 0)
    }

    /// 已经往后加载了候选：AI 结果先压着，不把用户正在看的列表抽走；下一次视图变化时补上（SW-2）
    func testAsyncUpdateWaitsWhileBrowsingMoreCandidates() {
        engine.candidateCount = 25
        engine.pageSize = 10
        type("ab")
        controller.loadMoreCandidates()
        engine.fireAsyncUpdate()
        XCTAssertEqual(engine.count(.refreshAfterAI), 0, "浏览中不刷新")
        XCTAssertEqual(controller.pager.candidates.count, 20, "加载的候选还在")

        // 下一次视图变化（这里是退格）回到第一页，压着的结果随即补上
        controller.backspace()
        XCTAssertEqual(engine.count(.refreshAfterAI), 1)
        XCTAssertEqual(controller.pager.candidates.count, 10)
        XCTAssertEqual(controller.view.pageIndex, 0)
        controller.backspace()
        XCTAssertEqual(engine.count(.refreshAfterAI), 1, "补过一次就不再刷新")
    }

    func testAsyncUpdateWaitsWhileGridIsExpanded() {
        type("ni")
        controller.isGridExpanded = true
        engine.fireAsyncUpdate()
        XCTAssertEqual(engine.count(.refreshAfterAI), 0, "网格开着不刷新")
        controller.isGridExpanded = false
        XCTAssertEqual(engine.count(.refreshAfterAI), 1, "收起后补上")
    }

    func testHeldAsyncUpdateIsDroppedWhenCompositionEnds() {
        type("ni")
        controller.isGridExpanded = true
        engine.fireAsyncUpdate()
        controller.selectCandidate(at: 0)
        controller.isGridExpanded = false
        XCTAssertEqual(engine.count(.refreshAfterAI), 0, "输入结束了，压着的结果没用了")
        type("a")
        XCTAssertEqual(engine.count(.refreshAfterAI), 0)
    }

    /// SW-5：键盘再次出现时让已有的引擎检查个人词库；还没有引擎时什么都不做（也不为此建引擎）
    func testKeyboardAppearanceReloadsTheUserDictionary() {
        controller.keyboardWillAppear()
        XCTAssertNil(controller.engine)
        controller.ensureEngine()
        controller.keyboardWillAppear()
        XCTAssertEqual(engine.count(.reloadUserDictionary), 1)
    }

    func testSettingsAreAppliedToEngine() {
        controller.apply(IMESettings())
        controller.ensureEngine()
        controller.apply(IMESettings())
        XCTAssertEqual(engine.count(.apply), 2)
    }

    func testBeginFieldRestoresSavedCompositionOnlyForChineseCapableFields() {
        type("nihao")
        let snapshot = controller.compositionSnapshot()
        XCTAssertEqual(snapshot, "nihao")

        // 切到网址框（强制英文）：即使传入快照也不恢复，从英文空闲态开始
        controller.beginField(FieldTraits(keyboardType: .URL, returnKeyType: .go), restoring: snapshot)
        XCTAssertFalse(controller.isComposing)
        XCTAssertFalse(controller.isChineseMode)

        // 回到原输入框：恢复之前的未完成组合，继续选字并上屏
        controller.beginField(FieldTraits(), restoring: snapshot)
        XCTAssertTrue(controller.isComposing)
        XCTAssertTrue(controller.isChineseMode)
        XCTAssertEqual(controller.view.preeditText, "nihao")
        controller.space()
        XCTAssertEqual(output.hostText, "<nihao>")
    }

    func testPendingCompositionStorePersistsExpiresAndCapsEntries() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PendingCompositionStoreTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("pending.json")

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let id1 = UUID()
        let id2 = UUID()
        let id3 = UUID()

        let writer = PendingCompositionStore(fileURL: file, ttl: 60, maxEntries: 2)
        writer.save("snap-1", for: id1, contextBefore: "上文一", now: t0)
        writer.save("snap-2", for: id2, contextBefore: "上文二", now: t0.addingTimeInterval(5))
        // 超出 maxEntries = 2 时淘汰最早的 id1
        writer.save("snap-3", for: id3, contextBefore: "上文三", now: t0.addingTimeInterval(10))

        // 模拟键盘扩展进程重启：新建实例从磁盘读取
        let reader = PendingCompositionStore(fileURL: file, ttl: 60, maxEntries: 2)
        XCTAssertNil(reader.take(for: id1, contextBefore: "上文一", now: t0.addingTimeInterval(15)), "最早的记录应已被淘汰")
        XCTAssertEqual(reader.take(for: id2, contextBefore: "上文二", now: t0.addingTimeInterval(15)), "snap-2")
        XCTAssertNil(reader.take(for: id2, contextBefore: "上文二", now: t0.addingTimeInterval(15)), "取出一次后即移除")
        // 超过 TTL 后自动失效
        XCTAssertNil(reader.take(for: id3, contextBefore: "上文三", now: t0.addingTimeInterval(100)), "超时记录不应恢复")
    }

    func testPendingCompositionStoreFallbackMatchesRotatedDocumentIDWithoutLeakingToSiblingField() {
        let store = PendingCompositionStore()
        let fieldA1 = UUID()
        let fieldB = UUID()
        let fieldA2 = UUID() // SwiftUI 输入框重新聚焦后分配的新 UUID
        let chatTraits = FieldTraits(keyboardType: .default, returnKeyType: .send)

        store.save("snap-a", for: fieldA1, traits: chatTraits, contextBefore: "今天天气")

        // 1. 直接点同屏幕另一个同类型但上文不同的输入框 B：上文不匹配且排除刚离开的 fieldA1，不串入
        XCTAssertNil(store.take(for: fieldB, traits: chatTraits, contextBefore: "", excludingFallbackID: fieldA1))

        // 2. 点回原输入框（即使系统换成了新 UUID fieldA2）：traits 与上文后缀一致，恢复成功
        XCTAssertEqual(store.take(for: fieldA2, traits: chatTraits, contextBefore: "今天天气"), "snap-a")
    }

    /// 空白输入框之间无法区分：没有上文的快照只在很短时间内回退匹配，免得被带进别的 App 的空白输入框
    func testPendingCompositionStoreEmptyContextFallbackIsShortLived() {
        let store = PendingCompositionStore()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        store.save("snap-empty", for: UUID(), contextBefore: "", now: t0)
        XCTAssertNil(store.take(for: UUID(), contextBefore: "", now: t0.addingTimeInterval(5 * 60)),
                     "空上文的快照过了短窗口不再回退匹配")

        store.save("snap-empty-2", for: UUID(), contextBefore: "", now: t0.addingTimeInterval(1))
        XCTAssertEqual(store.take(for: UUID(), contextBefore: "", now: t0.addingTimeInterval(30)), "snap-empty-2")
    }

    /// 多个宿主进程共用一个文件：remove 每次重读，不会用旧副本把别的进程已经取走的记录写回来
    func testPendingCompositionStoreRemoveDoesNotResurrectEntriesTakenElsewhere() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PendingCompositionStoreTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("pending.json")
        let a = UUID(), b = UUID()
        let processA = PendingCompositionStore(fileURL: file)
        let processB = PendingCompositionStore(fileURL: file)
        processA.save("snap-a", for: a, contextBefore: "上文甲")
        processA.save("snap-b", for: b, contextBefore: "上文乙")
        processB.remove(for: UUID()) // B 读入一次
        XCTAssertEqual(processA.take(for: a, contextBefore: "上文甲"), "snap-a")
        processB.remove(for: b)
        let reader = PendingCompositionStore(fileURL: file)
        XCTAssertNil(reader.take(for: a, contextBefore: "上文甲"), "A 已经取走的记录不能被 B 写回")
        XCTAssertNil(reader.take(for: b, contextBefore: "上文乙"))
    }

    // MARK: - 删除键滑动（左滑删、右滑还原、上滑清空、下滑撤销）

    func testSlideDeleteRemovesTextAndRightSlideRestoresIt() {
        output.hostText = "你好世界"
        controller.hostTextDidChange()

        XCTAssertTrue(controller.slideDelete(-2))
        XCTAssertEqual(output.hostText, "你好")

        // 右滑还回来的是「最后删掉的那个」，也就是「世」
        XCTAssertTrue(controller.slideDelete(1), "右滑把刚删掉的字还回来")
        XCTAssertEqual(output.hostText, "你好世")

        XCTAssertFalse(controller.slideDelete(5), "没有可还原的内容时不做任何事")
        XCTAssertEqual(output.hostText, "你好世")
    }

    /// 抬手之后重新按下列删键、还什么都没删：右滑不该恢复上一次删掉的内容。
    ///
    /// 回归守护：右滑的语义是「我这次删多了，往回带一点」，所以只在本次按住内还原。
    /// 以前日志没有批次边界，右滑会一路往回弹，把上一次甚至上上一次删掉的字符插回光标处。
    func testRightSlideAfterSealDoesNotRestoreThePreviousGesture() {
        output.hostText = "你好世界"
        controller.hostTextDidChange()
        XCTAssertTrue(controller.slideDelete(-2))
        XCTAssertEqual(output.hostText, "你好")
        controller.sealDeleteBurst()

        XCTAssertFalse(controller.slideDelete(1), "本次按住还没删过东西，右滑不该动")
        XCTAssertEqual(output.hostText, "你好")

        XCTAssertTrue(controller.undoLastDeletion(), "下滑仍然能撤销上一批")
        XCTAssertEqual(output.hostText, "你好世界")
    }

    /// 删完又打了新内容：撤销链断了，右滑不能把之前删掉的字插到新内容后面
    func testNewInputDropsTheUndoJournal() {
        output.hostText = "你好世界"
        controller.hostTextDidChange()
        XCTAssertTrue(controller.slideDelete(-1))
        XCTAssertEqual(output.hostText, "你好世")

        controller.typeLiteral("x")
        XCTAssertEqual(output.hostText, "你好世x")

        XCTAssertFalse(controller.slideDelete(1), "新内容落地后旧删除记录作废")
        XCTAssertEqual(output.hostText, "你好世x")
    }

    /// 宿主背着键盘改过文字（自动更正、自动填充、点别处定位光标，以及压根不发 `textDidChange` 的 App）时，
    /// 撤销日志必须记**宿主里真正被删掉的那个字**。
    ///
    /// 回归守护：以前直接用本地缓存里最后一个字，缓存一旦跟不上，右滑还原插回来的就是更早以前的字
    /// —— 用户看到的就是「有时会恢复成之前删除的文字」。
    func testDeleteRecordsHostTruthWhenLocalContextIsStale() {
        output.hostText = "今天天气不错"
        controller.hostTextDidChange()
        // 敲一个字让本地上下文对齐到「今天天气不错」（此时 isFresh = true）
        type("n")
        XCTAssertEqual(controller.view.preeditText, "n")
        // 放弃这次组合，但不碰上下文
        controller.resetComposition()
        // 宿主把文字整个换掉，却没有通知键盘：本地缓存还停在「今天天气不错」
        output.hostText = "你好"

        XCTAssertTrue(controller.slideDelete(-1))
        XCTAssertEqual(output.hostText, "你")

        XCTAssertTrue(controller.slideDelete(1), "右滑还回来的是宿主里真正被删掉的那个字")
        XCTAssertEqual(output.hostText, "你好", "不能把缓存里更早以前的「错」插回来")
    }

    func testSlideDeleteInsideCompositionRestoresTheTypedKeys() {
        type("ni")
        XCTAssertEqual(controller.view.preeditText, "ni")

        XCTAssertTrue(controller.slideDelete(-1))
        XCTAssertEqual(controller.view.preeditText, "n")

        XCTAssertTrue(controller.slideDelete(1))
        XCTAssertEqual(controller.view.preeditText, "ni", "还原的是按键，不是宿主里的文字")
        XCTAssertTrue(output.operations.isEmpty)
    }

    /// 双拼的预编辑串是「全拼音节」，一个按键对应好几个显示字符。
    /// 右滑还原必须还回原来那**一个**按键，不能按显示串的字符差集去补。
    ///
    /// 回归守护：旧实现记的是 `preeditText` 的字符差集 —— 敲 `wo` 显示 `wwoo`，
    /// 删一个键后显示 `ww`，差出 `oo` 两个「按键」，还原时重新键入就变成 `woo`，
    /// 编码整个错乱；删到哪一步、删了几步不同，错乱结果也不同（用户看到的「每次都不一样」）。
    func testSlideDeleteRestoresOneKeyWhenDisplayIsLongerThanKeys() {
        engine.preeditMapper = { $0.map { ch in "\(ch)\(ch)" }.joined() }
        type("wo")
        XCTAssertEqual(controller.view.preeditText, "wwoo")

        XCTAssertTrue(controller.slideDelete(-1))
        XCTAssertEqual(engine.buffer, "w")
        XCTAssertEqual(controller.view.preeditText, "ww")

        XCTAssertTrue(controller.slideDelete(1))
        XCTAssertEqual(engine.buffer, "wo", "还原的是原来那一个按键，不是显示串差出来的两个字符")
        XCTAssertEqual(controller.view.preeditText, "wwoo")
        XCTAssertTrue(output.operations.isEmpty)
    }

    /// 来回滑动多次，编码必须每次都回到原样（用户报的就是「来回几次就乱，每次都不一样」）
    func testRepeatedSlideDeleteAndRestoreKeepsCompositionStable() {
        engine.preeditMapper = { $0.map { ch in "\(ch)\(ch)" }.joined() }
        type("wom")
        let original = controller.view.preeditText
        XCTAssertEqual(engine.buffer, "wom")

        for round in 0..<4 {
            XCTAssertTrue(controller.slideDelete(-1), "第 \(round) 轮左滑")
            XCTAssertTrue(controller.slideDelete(1), "第 \(round) 轮右滑")
            XCTAssertEqual(engine.buffer, "wom", "第 \(round) 轮来回后按键串应原样回来")
            XCTAssertEqual(controller.view.preeditText, original, "第 \(round) 轮来回后预编辑串应原样回来")
        }

        // 一次删三步、再分三次还回来，也必须回到原样
        XCTAssertTrue(controller.slideDelete(-3))
        XCTAssertFalse(engine.isComposing, "三个键删完组合就空了")
        XCTAssertTrue(controller.slideDelete(1))
        XCTAssertTrue(controller.slideDelete(1))
        XCTAssertTrue(controller.slideDelete(1))
        XCTAssertEqual(engine.buffer, "wom")
        XCTAssertEqual(controller.view.preeditText, original)
    }

    func testSwipeUpClearsCompositionAndDocumentThenSwipeDownRestoresBoth() {
        output.hostText = "前文"
        controller.hostTextDidChange()
        type("ni")

        XCTAssertTrue(controller.clearAll())
        XCTAssertFalse(controller.isComposing, "上滑清空要取消正在输入的组合")
        XCTAssertEqual(output.hostText, "", "输入框里的内容也要一并清空")

        XCTAssertTrue(controller.undoLastDeletion(), "下滑撤销整批清空")
        XCTAssertEqual(output.hostText, "前文")
        XCTAssertEqual(controller.view.preeditText, "ni", "拼音组合也一起恢复")
    }

    func testUndoOnlyCoversTheLastDeleteGesture() {
        output.hostText = "甲乙丙"
        controller.hostTextDidChange()

        // 第一次手势：删两个字，抬手
        controller.slideDelete(-2)
        XCTAssertEqual(output.hostText, "甲")
        controller.sealDeleteBurst()

        // 第二次手势：删一个字，抬手
        controller.slideDelete(-1)
        XCTAssertEqual(output.hostText, "")

        // 下滑只撤销第二次手势里的那一个字
        XCTAssertTrue(controller.undoLastDeletion())
        XCTAssertEqual(output.hostText, "甲")
        // 再下滑一次撤销第一次手势（两个字一起回来）
        XCTAssertTrue(controller.undoLastDeletion())
        XCTAssertEqual(output.hostText, "甲乙丙")
        XCTAssertFalse(controller.undoLastDeletion())
    }

    func testClearAllWithNothingToClearReportsNoChange() {
        XCTAssertFalse(controller.clearAll(), "空输入框 + 无组合时不该触发触感")
        XCTAssertFalse(controller.undoLastDeletion())
    }

    // MARK: - 原样输入（添加词条的编码栏）

    /// 原样输入模式下字母 / 数字直接写进 output，不进中文解码，也不产生候选
    func testRawInputModeBypassesChineseDecoding() {
        controller.ensureEngine()
        controller.insertsRawText = true
        type("github")
        XCTAssertTrue(engine.handledKeys.isEmpty, "原样输入不应把字母交给引擎解码")
        XCTAssertEqual(
            output.operations,
            [.insert("g"), .insert("i"), .insert("t"), .insert("h"), .insert("u"), .insert("b")])
        XCTAssertFalse(controller.isComposing)

        controller.typeSymbol("1")
        XCTAssertEqual(output.operations.last, .insert("1"))

        let countBeforeSpace = output.operations.count
        controller.space()
        XCTAssertEqual(output.operations.count, countBeforeSpace, "编码不含空格：空格不写入")

        controller.backspace()
        XCTAssertEqual(output.operations.last, .delete)

        // 中英切换键在原样输入模式下不改引擎语言偏好
        let handledBefore = engine.handledKeys
        controller.toggleLanguage()
        XCTAssertEqual(engine.handledKeys, handledBefore)
    }

    // MARK: - 异步解码流水线（生产路径）

    /// 等主线程队列把在途的异步解码结果落地
    private func waitForMainQueue(_ seconds: TimeInterval = 0.25) {
        let exp = expectation(description: "async decode lands")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exp.fulfill() }
        wait(for: [exp], timeout: seconds + 2)
    }

    /// 快速连打：前一个「英文直通」的大写字母不能因为后面又敲了字母就被丢弃
    func testAsyncPassThroughLetterSurvivesNextKeystroke() {
        engine.passThroughIdleUppercase = true
        controller.decodesSynchronously = false
        controller.typeLetter("H")
        controller.typeLetter("e")
        waitForMainQueue()
        XCTAssertEqual(output.inserted, ["H"], "空闲大写走直通上屏，不能被下一个字母的序号覆盖掉")
        XCTAssertEqual(controller.view.preeditText, "e")
        XCTAssertTrue(controller.isComposing)
    }

    /// 宿主改正文时，在途字母解码结果不能被作废（否则刚敲的字母画面会丢）
    func testHostTextChangeDoesNotDropInFlightLetter() {
        controller.decodesSynchronously = false
        controller.typeLetter("n")
        controller.hostTextDidChange()
        waitForMainQueue()
        XCTAssertEqual(controller.view.preeditText, "n")
        XCTAssertTrue(controller.isComposing)
    }

    /// 宿主改正文后在途字母仍然要能被排空等到：空格按下去必须提交含这个字母的组合
    func testSpaceAfterHostTextChangeWaitsForInFlightLetter() {
        controller.decodesSynchronously = false
        controller.typeLetter("n")
        controller.hostTextDidChange()
        controller.space()
        XCTAssertEqual(output.inserted, ["<n>"], "空格必须排在在途字母解码之后")
        XCTAssertFalse(controller.isComposing)
    }
}
