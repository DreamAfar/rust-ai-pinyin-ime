import XCTest

/// 剪贴板历史：重点守「用户主动点工具栏的粘贴键」这条路——
/// 它既要真的记进历史，也要把 changeCount 记为已读，免得紧接着打开面板再弹一次「允许粘贴」。
final class ClipboardStoreTests: XCTestCase {
    private var directory: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    private var fileURL: URL { directory.appendingPathComponent("clipboard.json") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipboard-\(UUID().uuidString)")
        suiteName = "clipboard-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suiteName)
    }

    /// 假剪贴板：记下 `readText` 被调了几次，用来断言「没有多余的读取（= 没有多余的授权弹窗）」
    private final class FakePasteboard {
        var changeCount = 0
        var text: String?
        private(set) var reads = 0

        func snapshot() -> ClipboardStore.Pasteboard {
            ClipboardStore.Pasteboard(
                changeCount: { [self] in changeCount },
                readText: { [self] in
                    reads += 1
                    return text
                })
        }
    }

    private func makeStore(_ fake: FakePasteboard) -> ClipboardStore {
        ClipboardStore(url: fileURL, pasteboard: fake.snapshot(), defaults: defaults)
    }

    func testRecordUserPasteAddsEntryWithoutReadingPasteboardAgain() {
        let fake = FakePasteboard()
        fake.text = "刚才复制的一段话"
        fake.changeCount = 7
        let store = makeStore(fake)

        XCTAssertTrue(store.recordUserPaste("刚才复制的一段话"), "新内容要进历史")
        XCTAssertEqual(store.entries.first?.text, "刚才复制的一段话")
        XCTAssertEqual(fake.reads, 0, "内容已经由用户点「粘贴」时读到了，不该再读一次")
        XCTAssertFalse(store.recordUserPaste("刚才复制的一段话"), "同一条重复记录不算变化")
        XCTAssertEqual(store.entries.count, 1)
    }

    func testRecordUserPasteMarksChangeCountReadSoPanelDoesNotPromptAgain() {
        let fake = FakePasteboard()
        fake.text = "abc"
        fake.changeCount = 7
        let store = makeStore(fake)

        store.recordUserPaste("abc")
        // 紧接着打开剪贴板面板：changeCount 已经是这一条，ingest 直接返回 unchanged，
        // 既不再读一次剪贴板，也不会再弹一次「允许粘贴」
        XCTAssertEqual(store.ingestPasteboard(), .unchanged)
        XCTAssertEqual(fake.reads, 0)
    }

    func testNewCopyAfterUserPasteIsIngestedAsUsual() {
        let fake = FakePasteboard()
        fake.text = "第一次"
        fake.changeCount = 7
        let store = makeStore(fake)
        store.recordUserPaste("第一次")

        fake.text = "第二次"
        fake.changeCount = 8
        XCTAssertEqual(store.ingestPasteboard(), .read)
        XCTAssertEqual(fake.reads, 1)
        XCTAssertEqual(store.entries.map(\.text), ["第二次", "第一次"])
    }

    func testRecordUserPastePersistsToDisk() {
        let fake = FakePasteboard()
        fake.text = "要留住的"
        fake.changeCount = 3
        let store = makeStore(fake)
        store.recordUserPaste("要留住的")

        let reopened = makeStore(fake)
        XCTAssertEqual(reopened.entries.first?.text, "要留住的")
    }
}