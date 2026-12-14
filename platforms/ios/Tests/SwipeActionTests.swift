import XCTest

/// 字母键上划 / 下划的新动作：全局动作怎么绑、哪些键不参与、主动作不受影响
final class SwipeActionTests: XCTestCase {
    private func letterRows(
        up: IMESettings.SwipeAction, down: IMESettings.SwipeAction, showsGlobe: Bool = true
    ) -> [KeySpec] {
        KeyboardLayout.rows(
            for: .letters, chineseMode: true, showsGlobe: showsGlobe,
            swipes: KeyboardLayout.Swipes(up: up, down: down)
        ).flatMap { $0 }
    }

    /// 全局动作绑到这一页每个能划的键上；退格键（有自己的竖向手势）和地球键（归系统）除外
    func testGlobalActionSkipsBackspaceAndGlobe() {
        let specs = letterRows(up: .backspace, down: .none)
        var sawBackspace = false
        var sawGlobe = false
        for spec in specs {
            switch spec.action {
            case .backspace:
                sawBackspace = true
                XCTAssertNil(spec.swipeUpAction, "退格键有自己的上滑清空，不能被全局动作顶掉")
            case .globe:
                sawGlobe = true
                XCTAssertNil(spec.swipeUpAction, "地球键的划动归系统管")
            default:
                XCTAssertEqual(spec.swipeUpAction, .backspace)
            }
            XCTAssertNil(spec.swipeDownAction)
        }
        XCTAssertTrue(sawBackspace, "字母页应当有退格键")
        XCTAssertTrue(sawGlobe, "showsGlobe 为真时字母页应当有地球键")
    }

    /// 全局动作会盖掉「数字与符号」那套按键盘位
    func testGlobalActionReplacesPerKeySymbolMapping() {
        let specs = letterRows(up: .clipboard, down: .none)
        let q = specs.first { $0.action == .letter("q") }
        XCTAssertEqual(q?.swipeUpAction, .clipboard, "绑了全局动作就不再是角标符号")
    }

    /// 两个方向可以各绑各的
    func testUpAndDownCanDiffer() {
        let specs = letterRows(up: .newline, down: .backspace)
        let w = specs.first { $0.action == .letter("w") }
        XCTAssertEqual(w?.swipeUpAction, .newline)
        XCTAssertEqual(w?.swipeDownAction, .backspace)
    }

    /// 全局动作只改划动，键本身按下去做什么不变
    func testGlobalActionKeepsPrimaryAction() {
        let base = letterRows(up: .numbersAndSymbols, down: .none)
        let custom = letterRows(up: .phrases, down: .quickSettings)
        XCTAssertEqual(base.map(\.action), custom.map(\.action))
        XCTAssertEqual(base.map(\.width), custom.map(\.width))
    }

    /// 「换行」和「回车」是两个不同的动作，不能合并
    func testNewlineAndReturnAreDifferentActions() {
        XCTAssertNotEqual(KeyAction.newline, KeyAction.returnKey)
        XCTAssertEqual(IMESettings.SwipeAction.newline.keyAction, .newline)
        XCTAssertEqual(IMESettings.SwipeAction.returnKey.keyAction, .returnKey)
    }

    /// 设置页里每个动作都要能变成键位动作（「无」和「数字与符号」按定义返回 nil）
    func testEveryPickerActionMapsOrIsIntentionallyEmpty() {
        for action in IMESettings.SwipeAction.pickerOrder {
            switch action {
            case .none, .numbersAndSymbols:
                XCTAssertNil(action.keyAction)
            default:
                XCTAssertNotNil(action.keyAction, "\(action.title) 没有对应的键位动作")
            }
            XCTAssertFalse(action.title.isEmpty)
        }
    }

    /// 键帽短名：除了「数字与符号」（提示是键自己的角标）以外都得有，否则键面上什么都不显示
    func testShortTitleCoversEveryActionExceptSymbolMapping() {
        for action in IMESettings.SwipeAction.allCases {
            if action == .numbersAndSymbols {
                XCTAssertNil(action.shortTitle)
            } else {
                XCTAssertNotNil(action.shortTitle, "\(action.title) 缺少键帽短名")
            }
        }
    }
}
