import XCTest

/// 删除撤销日志：删除键右滑逐步还原、下滑整批撤销都靠它
final class DeletionJournalTests: XCTestCase {
    func testLastDeletedComesBackFirst() {
        // 从 "abc" 连续退格三次：先删 c，再删 b，最后删 a
        var journal = DeletionJournal()
        for ch in "cba" { journal.record(.text(ch)) }
        XCTAssertEqual(journal.undoCharacters(1).text, "a")
        XCTAssertEqual(journal.undoCharacters(2).text, "bc")
        XCTAssertTrue(journal.isEmpty)
        XCTAssertTrue(journal.undoCharacters(1).isEmpty, "没有可还原的内容时返回空")
    }

    func testKeysAndTextAreRestoredSeparately() {
        var journal = DeletionJournal()
        journal.record(.text("好"))
        journal.record(.key("i"))
        let plan = journal.undoCharacters(2)
        XCTAssertEqual(plan.text, "好")
        XCTAssertEqual(plan.keys, "i")
        XCTAssertNil(plan.composition)
        XCTAssertFalse(plan.isEmpty)
    }

    func testEachGestureIsItsOwnBurst() {
        var journal = DeletionJournal()
        for ch in "cba" { journal.record(.text(ch)) }
        journal.sealBurst()
        for ch in "ed" { journal.record(.text(ch)) }
        XCTAssertEqual(journal.undoLastBurst().text, "de")
        XCTAssertEqual(journal.undoLastBurst().text, "abc")
        XCTAssertTrue(journal.undoLastBurst().isEmpty, "批次撤销完就没有了")
    }

    func testCompositionSnapshotBlocksStepUndoButComesBackWithTheBurst() {
        var journal = DeletionJournal()
        journal.record(.text("好"))
        journal.record(.composition("{\"input\":\"ni\"}"))
        XCTAssertTrue(journal.undoCharacters(3).isEmpty, "整批清空的快照没法按字符拆开还原")
        let plan = journal.undoLastBurst()
        XCTAssertEqual(plan.text, "好")
        XCTAssertEqual(plan.composition, "{\"input\":\"ni\"}")
        XCTAssertTrue(journal.isEmpty)
    }

    func testOverflowDropsOldestEntries() {
        var journal = DeletionJournal()
        for _ in 0..<(DeletionJournal.maxEntries + 25) { journal.record(.text("x")) }
        XCTAssertEqual(journal.count, DeletionJournal.maxEntries)
        XCTAssertEqual(journal.undoCharacters(DeletionJournal.maxEntries).text.count, DeletionJournal.maxEntries)
        XCTAssertTrue(journal.isEmpty)
    }

    func testSealWithoutRecordsKeepsJournalEmpty() {
        var journal = DeletionJournal()
        journal.sealBurst()
        journal.sealBurst()
        XCTAssertTrue(journal.isEmpty)
        journal.record(.text("a"))
        XCTAssertEqual(journal.undoLastBurst().text, "a")
    }
}
