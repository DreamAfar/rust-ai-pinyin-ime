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
}
