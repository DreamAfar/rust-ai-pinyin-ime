import XCTest

/// 全选的降级边界与动作映射。
///
/// iOS 自定义键盘没有设置选区的公开接口，宿主不给选区时只有短文本 + 光标在末尾才做组字重绘
/// （逐字删除长文慢，且光标在中间时删不干净），其余只走缓存兜底。这组测试把那条边界锁住，
/// 免得以后放宽条件后在真机上删掉用户半段正文。
final class SelectAllTests: XCTestCase {
    func testRemarkOnlyForShortTextWithCaretAtEnd() {
        XCTAssertTrue(SelectAllPolicy.canRemark(documentLength: 12, caretAtEnd: true))
        XCTAssertTrue(SelectAllPolicy.canRemark(
            documentLength: SelectAllPolicy.remarkLimit, caretAtEnd: true))
        XCTAssertFalse(SelectAllPolicy.canRemark(documentLength: 0, caretAtEnd: true),
                       "空输入框没什么可选的")
        XCTAssertFalse(SelectAllPolicy.canRemark(
            documentLength: SelectAllPolicy.remarkLimit + 1, caretAtEnd: true),
                       "长文逐字删除太慢，只走缓存兜底")
        XCTAssertFalse(SelectAllPolicy.canRemark(documentLength: 12, caretAtEnd: false),
                       "光标后还有内容时挪不到末尾，删除范围不可信")
    }

    /// 组字全选后宿主丢弃 marked text 才恢复：标志空、或正文还在（宿主 commit 成普通正文）都不动。
    /// 键盘主动输入会先清标志，所以不会把用户自己删掉的内容写回来。
    func testRestoreOnlyWhenMarkedTextWasDiscarded() {
        XCTAssertFalse(SelectAllPolicy.shouldRestoreDiscardedSelection(
            marked: nil, currentText: ""), "没做过组字全选，不恢复")
        XCTAssertFalse(SelectAllPolicy.shouldRestoreDiscardedSelection(
            marked: "", currentText: ""), "空全文不恢复")
        XCTAssertTrue(SelectAllPolicy.shouldRestoreDiscardedSelection(
            marked: "你好世界", currentText: ""), "正文被清空 = 组字被丢弃，恢复")
        XCTAssertFalse(SelectAllPolicy.shouldRestoreDiscardedSelection(
            marked: "你好世界", currentText: "你好世界"), "宿主 commit 成普通正文，内容还在，不干预")
        XCTAssertFalse(SelectAllPolicy.shouldRestoreDiscardedSelection(
            marked: "你好世界", currentText: "你"), "正文换成别的内容，不覆盖用户结果")
    }

    /// 全选要在设置页能选到，且能映射成键位动作（`keyAction` 对 none/numbersAndSymbols 才返回 nil）
    func testSelectAllIsPickerVisibleAndMapsToKeyAction() {
        XCTAssertTrue(IMESettings.SwipeAction.pickerOrder.contains(.selectAll))
        XCTAssertEqual(IMESettings.SwipeAction.selectAll.keyAction, .selectAll)
        XCTAssertFalse(IMESettings.SwipeAction.selectAll.title.isEmpty)
        XCTAssertEqual(IMESettings.SwipeAction.selectAll.shortTitle, "全选")
    }

    /// 设置页列表仍涵盖所有动作、无重复（全选加进来后别漏进 pickerOrder）
    func testPickerOrderStillCoversEveryAction() {
        let actions = IMESettings.SwipeAction.pickerOrder
        XCTAssertEqual(Set(actions), Set(IMESettings.SwipeAction.allCases))
        XCTAssertEqual(actions.count, Set(actions).count)
    }
}
