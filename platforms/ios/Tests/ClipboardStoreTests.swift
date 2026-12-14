import XCTest

/// 剪贴板历史：只增不读、清空之后那条不能再回来
final class ClipboardStoreTests: XCTestCase {
    private var url: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipboard-\(UUID().uuidString).json")
        suiteName = "clipboard-tests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: url)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeStore(
        changeCount: @escaping () -> Int,
        text: @escaping () -> String?
    ) -> ClipboardStore {
        ClipboardStore(
            url: url,
            pasteboard: .init(changeCount: changeCount, readText: text),
            defaults: defaults)
    }

    /// 用户报的「清空之后始终保留一条」：剪贴板里的内容还在，以前每次开面板都重新读一次
    func testClearedHistoryDoesNotComeBackWhilePasteboardUnchanged() {
        var count = 1
        var text: String? = "第一条"
        let store = makeStore(changeCount: { count }, text: { text })

        XCTAssertEqual(store.ingestPasteboard(), .read)
        XCTAssertEqual(store.entries.map(\.text), ["第一条"])

        XCTAssertTrue(store.removeAll())
        XCTAssertTrue(store.entries.isEmpty)

        // 再开一次面板：剪贴板没变过 → 压根不读，那条不会回来
        XCTAssertEqual(store.ingestPasteboard(), .unchanged)
        XCTAssertTrue(store.entries.isEmpty)

        // 剪贴板真的换了内容才重新记
        count = 2
        text = "第二条"
        XCTAssertEqual(store.ingestPasteboard(), .read)
        XCTAssertEqual(store.entries.map(\.text), ["第二条"])
    }

    /// 手动删掉一条之后，同一份剪贴板内容不该把它补回来
    func testDeletedEntryDoesNotComeBackWhilePasteboardUnchanged() throws {
        let store = makeStore(changeCount: { 7 }, text: { "只此一条" })
        XCTAssertEqual(store.ingestPasteboard(), .read)
        let id = try XCTUnwrap(store.entries.first?.id)
        XCTAssertTrue(store.remove(id: id))
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(store.ingestPasteboard(), .unchanged)
        XCTAssertTrue(store.entries.isEmpty)
    }

    /// 读到空串（剪贴板空，或用户点了「不允许粘贴」）要和「没变过」分开：面板要据此给提示
    func testEmptyPasteboardIsReportedSeparately() {
        let store = makeStore(changeCount: { 3 }, text: { nil })
        XCTAssertEqual(store.ingestPasteboard(), .empty)
        XCTAssertTrue(store.entries.isEmpty)
        // 同一次读取之后，再开面板就是「没变过」了
        XCTAssertEqual(store.ingestPasteboard(), .unchanged)
    }

    /// 相同内容只留一条：新读到的和第一条一样就不再记
    func testSameTextIsNotDuplicated() {
        var count = 1
        let store = makeStore(changeCount: { count }, text: { "同样的内容" })
        XCTAssertEqual(store.ingestPasteboard(), .read)
        count = 2
        XCTAssertEqual(store.ingestPasteboard(), .read)
        XCTAssertEqual(store.entries.count, 1)
    }

    // MARK: - 锁定

    /// 锁定的语义只有一条：「清空」清不掉它。删除仍然可用
    func testLockedEntrySurvivesClearAll() throws {
        let store = makeStore(changeCount: { 0 }, text: { nil })
        store.add("要留着的")
        store.add("可以清的")
        let keep = try XCTUnwrap(store.entries.first { $0.text == "要留着的" }?.id)
        XCTAssertTrue(store.togglePin(id: keep))

        XCTAssertTrue(store.removeAll())
        XCTAssertEqual(store.entries.map(\.text), ["要留着的"])
        XCTAssertEqual(store.pinnedCount, 1)

        // 删除不受锁定影响：这是用户明确要的「删除仍然可用」
        XCTAssertTrue(store.remove(id: keep))
        XCTAssertTrue(store.entries.isEmpty)
    }

    /// 全被锁定时「清空」什么也不做，按钮不该给「已经清掉了」的错觉
    func testClearAllDoesNothingWhenEverythingIsLocked() throws {
        let store = makeStore(changeCount: { 0 }, text: { nil })
        store.add("甲")
        store.add("乙")
        for entry in store.entries { store.togglePin(id: entry.id) }
        XCTAssertFalse(store.removeAll())
        XCTAssertEqual(store.entries.count, 2)
    }

    /// 超过 60 条时先挤掉最旧的**未锁定**项，锁定的留到最后才动
    func testOverflowEvictsUnpinnedFirst() throws {
        let store = makeStore(changeCount: { 0 }, text: { nil })
        // 第 1 条（最旧）锁住，然后灌满上限再超一条
        store.add("最旧的一条")
        let oldest = try XCTUnwrap(store.entries.first?.id)
        XCTAssertTrue(store.togglePin(id: oldest))
        for index in 0..<(ClipboardStore.maxEntries + 5) {
            store.add("内容\(index)")
        }
        XCTAssertLessThanOrEqual(store.entries.count, ClipboardStore.maxEntries)
        // 锁定那条一直在
        XCTAssertTrue(store.entries.contains { $0.id == oldest })
        XCTAssertTrue(store.entries.first { $0.id == oldest }?.pinned ?? false)
    }

    /// 重新复制同一条不能把锁定弄丢 —— 用户锁它就是因为内容重要
    func testRecopyKeepsPinnedState() throws {
        let store = makeStore(changeCount: { 0 }, text: { nil })
        store.add("重要的")
        store.add("别的")
        let id = try XCTUnwrap(store.entries.first { $0.text == "重要的" }?.id)
        store.togglePin(id: id)
        // 再复制一次同样的内容：会被提到最前面
        store.add("重要的")
        XCTAssertEqual(store.entries.first?.text, "重要的")
        XCTAssertTrue(store.entries.first?.pinned ?? false)
    }

    /// 旧版本存的 JSON 没有 `pinned` 字段，不能让整份历史解码失败
    func testOldJSONWithoutPinnedFieldStillLoads() throws {
        let legacy = """
        [{"id":"\(UUID().uuidString)","text":"老数据","date":780000000}]
        """
        try Data(legacy.utf8).write(to: url)
        let store = makeStore(changeCount: { 0 }, text: { nil })
        XCTAssertEqual(store.entries.map(\.text), ["老数据"])
        XCTAssertFalse(store.entries[0].pinned)
    }
}
