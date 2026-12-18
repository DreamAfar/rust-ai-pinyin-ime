import UIKit
import XCTest

/// 键位数据和排布计算
final class KeyboardLayoutTests: XCTestCase {
    private func letters(_ row: [KeySpec]) -> String {
        String(row.compactMap {
            if case .letter(let c) = $0.action { return c }
            return nil
        })
    }

    func testLetterRows() {
        let rows = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: false)
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(letters(rows[0]), "qwertyuiop")
        XCTAssertEqual(rows[0].map(\.swipeUpAction), "1234567890".map { .symbol(String($0)) })
        XCTAssertEqual(letters(rows[1]), "asdfghjkl")
        XCTAssertEqual(rows[1].map(\.swipeUpAction), [
            .symbol("`"), .symbol("/"), .symbol(":"), .symbol(";"),
            .symbol("("), .symbol(")"), .symbol("~"), .symbol("“"), .symbol("”"),
        ])
        XCTAssertEqual(letters(rows[2]), "zxcvbnm")
        XCTAssertEqual(rows[2].first?.action, .shift)
        XCTAssertEqual(rows[2].last?.action, .backspace)
        XCTAssertEqual(Array(rows[2].dropFirst().dropLast()).map(\.swipeUpAction), [
            .symbol("@"), .literal("."), .symbol("#"), .symbol("\\"),
            .symbol("?"), .symbol("!"), .symbol("..."),
        ])
        XCTAssertEqual(rows[3].map(\.action), [.page(.numbers), .symbol(","), .space, .toggleLanguage, .returnKey])
        XCTAssertEqual(rows[3][1].swipeUpAction, .symbol("."))
    }

    func testGlobeOnlyWhenNeeded() {
        for page in [KeyboardPage.letters, .numbers, .symbols] {
            let without = KeyboardLayout.rows(for: page, chineseMode: true, showsGlobe: false).flatMap { $0 }
            let with = KeyboardLayout.rows(for: page, chineseMode: true, showsGlobe: true).flatMap { $0 }
            XCTAssertFalse(without.contains { $0.action == .globe })
            XCTAssertEqual(with.filter { $0.action == .globe }.count, 1)
        }
    }

    func testNumberAndSymbolPages() {
        let numbers = KeyboardLayout.rows(for: .numbers, chineseMode: true, showsGlobe: false)
        XCTAssertEqual(numbers[0].map(\.action), "1234567890".map { .symbol(String($0)) })
        XCTAssertEqual(numbers[2].first?.action, .page(.symbols))
        XCTAssertTrue(numbers[2].contains { $0.action == .symbol("\\") }, "中文数字页有顿号")
        XCTAssertEqual(numbers[3].first?.action, .page(.letters))
        let english = KeyboardLayout.rows(for: .numbers, chineseMode: false, showsGlobe: false)
        XCTAssertTrue(english[2].contains { $0.action == .symbol("'") })

        let symbols = KeyboardLayout.rows(for: .symbols, chineseMode: true, showsGlobe: false)
        XCTAssertEqual(symbols[2].first?.action, .page(.numbers))
        XCTAssertEqual(symbols.flatMap { $0 }.filter { $0.action == .backspace }.count, 1)
    }

    func testEveryPageHasSpaceAndReturn() {
        for page in [KeyboardPage.letters, .numbers, .symbols] {
            let keys = KeyboardLayout.rows(for: page, chineseMode: true, showsGlobe: true).flatMap { $0 }
            XCTAssertTrue(keys.contains { $0.action == .space })
            XCTAssertTrue(keys.contains { $0.action == .returnKey })
            XCTAssertTrue(keys.contains { $0.action == .backspace })
        }
    }

    func testGeometryFitsAndDoesNotOverlap() {
        for (width, height, metrics) in [(CGFloat(402), CGFloat(216), KeyboardGeometry.Metrics.portrait),
                                         (CGFloat(320), CGFloat(216), .portrait),
                                         (CGFloat(874), CGFloat(160), .landscape)] {
            for page in [KeyboardPage.letters, .numbers, .symbols] {
                for globe in [false, true] {
                    let rows = KeyboardLayout.rows(for: page, chineseMode: true, showsGlobe: globe)
                    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
                    let frames = KeyboardGeometry.layout(rows: rows, in: bounds, metrics: metrics)
                    XCTAssertEqual(frames.count, rows.flatMap { $0 }.count)
                    for f in frames {
                        XCTAssertTrue(bounds.insetBy(dx: -0.5, dy: -0.5).contains(f.frame), "\(page) \(width) \(f)")
                        XCTAssertGreaterThan(f.frame.width, 20)
                        XCTAssertTrue(f.touchFrame.contains(f.frame))
                    }
                    for row in 0..<rows.count {
                        let inRow = frames.filter { $0.row == row }
                        for (a, b) in zip(inRow, inRow.dropFirst()) {
                            XCTAssertLessThanOrEqual(a.frame.maxX, b.frame.minX + 0.01, "键重叠")
                            XCTAssertEqual(a.touchFrame.maxX, b.touchFrame.minX, accuracy: 0.01, "触摸区要连续")
                        }
                    }
                }
            }
        }
    }

    func testSecondLetterRowIsCentered() {
        let rows = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: false)
        let frames = KeyboardGeometry.layout(rows: rows, in: CGRect(x: 0, y: 0, width: 402, height: 216),
                                             metrics: .portrait)
        let second = frames.filter { $0.row == 1 }
        let left = second.first!.frame.minX
        let right = 402 - second.last!.frame.maxX
        XCTAssertEqual(left, right, accuracy: 0.5)
        // 第三行的 z 和 m 也居中，且上档、退格同宽
        let third = frames.filter { $0.row == 2 }
        XCTAssertEqual(third.first!.frame.width, third.last!.frame.width, accuracy: 0.01)
    }

    func testGridPackingFillsEveryRow() {
        // 每格 50：宽 40 占 1 格，宽 120 占 3 格
        let spans = GridPacking.spans(neededWidths: [40, 120, 40, 40, 120, 40, 400], unit: 50, columns: 6)
        XCTAssertEqual(spans, [1, 3, 1, 1, 3, 3, 6])
        var used = 0
        for span in spans {
            used += span
            if used == 6 { used = 0 }
            XCTAssertLessThanOrEqual(used, 6)
        }
        XCTAssertEqual(used, 0, "最后一行也补满")
        XCTAssertEqual(GridPacking.spans(neededWidths: [], unit: 50, columns: 6), [])
    }

    func testFunctionKeyFlags() {
        XCTAssertTrue(KeySpec(.letter("a")).showsPreview)
        XCTAssertTrue(KeySpec(.symbol(",")).showsPreview)
        XCTAssertTrue(KeySpec(.literal(".")).showsPreview)
        XCTAssertFalse(KeySpec(.space).showsPreview)
        XCTAssertTrue(KeySpec(.shift).isFunctionKey)
        XCTAssertFalse(KeySpec(.space).isFunctionKey)
        XCTAssertFalse(KeySpec(.toggleLanguage).isFunctionKey)
    }

    func testSwipeUpGesturesAndSlideDisambiguation() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 216)
        let rows = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: false)
        var metrics = KeyboardGeometry.Metrics.portrait
        metrics.rowGap = max(4, (bounds.height / CGFloat(rows.count) * 0.2).rounded())
        let frames = KeyboardGeometry.layout(rows: rows, in: bounds, metrics: metrics)
        let specs = rows.flatMap { $0 }
        var tracker = KeyboardTouchTracker(specs: specs, frames: frames)

        func center(of target: KeyAction) -> CGPoint {
            let idx = specs.firstIndex { $0.action == target }!
            return CGPoint(x: frames[idx].frame.midX, y: frames[idx].frame.midY)
        }

        // 1. 普通点按 q → .letter("q")；上划 q → 气泡先切到 .symbol("1")，松手提交 .symbol("1")
        let q = center(of: .letter("q"))
        _ = tracker.begin(id: 1, at: q)
        XCTAssertEqual(tracker.end(id: 1).triggered, [.letter("q")])

        _ = tracker.begin(id: 2, at: q)
        let movedQ = tracker.move(id: 2, to: CGPoint(x: q.x, y: q.y - 24))
        XCTAssertEqual(movedQ.preview?.action, .symbol("1"))
        XCTAssertEqual(tracker.end(id: 2).triggered, [.symbol("1")])

        // 2. 从第二行 s 直向上滑进第一行 w 的区域，应触发 s 的上划 "/" 而不误跳到 w
        let s = center(of: .letter("s"))
        let w = center(of: .letter("w"))
        _ = tracker.begin(id: 3, at: s)
        _ = tracker.move(id: 3, to: CGPoint(x: s.x, y: s.y - 10))
        _ = tracker.move(id: 3, to: CGPoint(x: s.x, y: w.y))
        XCTAssertEqual(tracker.end(id: 3).triggered, [.symbol("/")])

        // 3. 上划 b 后未抬手又滑回键帽，取消上划回到字母 b
        let b = center(of: .letter("b"))
        _ = tracker.begin(id: 4, at: b)
        XCTAssertEqual(tracker.move(id: 4, to: CGPoint(x: b.x, y: b.y - 26)).preview?.action, .symbol("?"))
        XCTAssertEqual(tracker.move(id: 4, to: b).preview?.action, .letter("b"))
        XCTAssertEqual(tracker.end(id: 4).triggered, [.letter("b")])

        // 4. 横向从 f 滑到 g，正常换键为 g，不误触上划标点
        let f = center(of: .letter("f"))
        let g = center(of: .letter("g"))
        _ = tracker.begin(id: 5, at: f)
        XCTAssertEqual(tracker.move(id: 5, to: g).preview?.action, .letter("g"))
        XCTAssertEqual(tracker.end(id: 5).triggered, [.letter("g")])

        // 5. 底排逗号键点按输 ","，上划输 "."；x 上划输原样 "."
        let comma = center(of: .symbol(","))
        let x = center(of: .letter("x"))
        _ = tracker.begin(id: 6, at: comma)
        XCTAssertEqual(tracker.end(id: 6).triggered, [.symbol(",")])
        _ = tracker.begin(id: 7, at: comma)
        _ = tracker.move(id: 7, to: CGPoint(x: comma.x, y: comma.y - 26))
        XCTAssertEqual(tracker.end(id: 7).triggered, [.symbol(".")])
        _ = tracker.begin(id: 8, at: x)
        _ = tracker.move(id: 8, to: CGPoint(x: x.x, y: x.y - 26))
        XCTAssertEqual(tracker.end(id: 8).triggered, [.literal(".")])

        // 6. 多指连打：第一指已上划 q ("1") 尚未抬起时第二指按下 w，应先提交 "1" 再提交 "w"
        _ = tracker.begin(id: 9, at: q)
        _ = tracker.move(id: 9, to: CGPoint(x: q.x, y: q.y - 24))
        let secondDown = tracker.begin(id: 10, at: w)
        XCTAssertEqual(secondDown.triggered, [.symbol("1")])
        XCTAssertTrue(tracker.end(id: 9).triggered.isEmpty)
        XCTAssertEqual(tracker.end(id: 10).triggered, [.letter("w")])
    }

    /// 快速连打时拇指上下滚动很常见：手指还在键帽里就不能把这次点按判成上划 / 下划；
    /// 斜着滑向上一行的键应当正常换键，而不是误触上划标点
    func testFastTapDriftStaysLetterAndDiagonalSlideSwitchesKey() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 216)
        let rows = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: false)
        var metrics = KeyboardGeometry.Metrics.portrait
        metrics.rowGap = max(4, (bounds.height / CGFloat(rows.count) * 0.2).rounded())
        let frames = KeyboardGeometry.layout(rows: rows, in: bounds, metrics: metrics)
        let specs = rows.flatMap { $0 }
        var tracker = KeyboardTouchTracker(specs: specs, frames: frames)

        func center(of target: KeyAction) -> CGPoint {
            let idx = specs.firstIndex { $0.action == target }!
            return CGPoint(x: frames[idx].frame.midX, y: frames[idx].frame.midY)
        }

        // 1. 点在键帽下半部，抬手时往上漂 24pt（旧阈值 16pt 会锁成上划数字），但仍在键帽里 → 仍是字母
        let qIndex = specs.firstIndex { $0.action == .letter("q") }!
        let q = center(of: .letter("q"))
        let qLow = CGPoint(x: q.x, y: frames[qIndex].frame.maxY - 4)
        _ = tracker.begin(id: 1, at: qLow)
        let drift = tracker.move(id: 1, to: CGPoint(x: qLow.x, y: qLow.y - 24))
        XCTAssertNotEqual(drift.preview?.action, .symbol("1"), "手指还在键帽里，不能锁成上划")
        XCTAssertEqual(tracker.end(id: 1).triggered, [.letter("q")])

        // 2. 键帽内上漂 20pt 也不算上划
        let s = center(of: .letter("s"))
        _ = tracker.begin(id: 2, at: s)
        _ = tracker.move(id: 2, to: CGPoint(x: s.x, y: s.y - 20))
        XCTAssertEqual(tracker.end(id: 2).triggered, [.letter("s")])

        // 3. 真正滑出键帽顶边且超过阈值才算上划（原有手势不变）
        _ = tracker.begin(id: 3, at: q)
        XCTAssertEqual(tracker.move(id: 3, to: CGPoint(x: q.x, y: q.y - 24)).preview?.action, .symbol("1"))
        XCTAssertEqual(tracker.end(id: 3).triggered, [.symbol("1")])

        // 4. 斜着滑到上一行的键（c → d）应换键成 d，而不是把 c 判成上划 "#"
        let c = center(of: .letter("c"))
        let d = center(of: .letter("d"))
        _ = tracker.begin(id: 4, at: c)
        XCTAssertEqual(tracker.move(id: 4, to: d).preview?.action, .letter("d"))
        XCTAssertEqual(tracker.end(id: 4).triggered, [.letter("d")])
    }

    /// 上划 / 下划可配：表里只有一套「数字与符号」映射，按设置绑到上划、下划，或两个都不绑
    func testSwipeBindingFollowsSettings() {
        let byDefault = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: false)
        XCTAssertEqual(byDefault[0].map(\.swipeUpAction), "1234567890".map { .symbol(String($0)) })
        XCTAssertTrue(byDefault.flatMap { $0 }.allSatisfy { $0.swipeDownAction == nil })

        // 挪到下划：同一套映射，上划空出来
        let downOnly = KeyboardLayout.rows(
            for: .letters, chineseMode: true, showsGlobe: false,
            swipes: KeyboardLayout.Swipes(up: .none, down: .numbersAndSymbols))
        XCTAssertEqual(downOnly[0].map(\.swipeDownAction), "1234567890".map { .symbol(String($0)) })
        XCTAssertTrue(downOnly.flatMap { $0 }.allSatisfy { $0.swipeUpAction == nil })
        // 主键本身不受影响
        XCTAssertEqual(downOnly.map { $0.map(\.action) }, byDefault.map { $0.map(\.action) })

        // 上下都绑：两份一样的映射
        let both = KeyboardLayout.rows(
            for: .letters, chineseMode: true, showsGlobe: false,
            swipes: KeyboardLayout.Swipes(up: .numbersAndSymbols, down: .numbersAndSymbols))
        XCTAssertEqual(both[1].map(\.swipeUpAction), both[1].map(\.swipeDownAction))

        // 都不绑：字母键一个划动动作都没有
        let neither = KeyboardLayout.rows(
            for: .letters, chineseMode: true, showsGlobe: false,
            swipes: KeyboardLayout.Swipes(up: .none, down: .none))
        XCTAssertTrue(neither.flatMap { $0 }.allSatisfy { !$0.hasSwipeAction })

        // 拆分键盘走同一套绑定
        let split = KeyboardLayout.splitRows(
            for: .letters, chineseMode: true, showsGlobe: false,
            swipes: KeyboardLayout.Swipes(up: .none, down: .numbersAndSymbols))
        let splitKeys = split.flatMap { $0.left + $0.right }
        XCTAssertTrue(splitKeys.allSatisfy { $0.swipeUpAction == nil })
        XCTAssertTrue(splitKeys.contains { $0.swipeDownAction == .symbol("1") })
    }

    /// 下划绑上「数字与符号」后，下划 q 出 1；没绑的方向照旧「滑到别的键就换键」
    func testSwipeDownGestureAndRowSwitchFallback() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 216)
        let rows = KeyboardLayout.rows(
            for: .letters, chineseMode: true, showsGlobe: false,
            swipes: KeyboardLayout.Swipes(up: .none, down: .numbersAndSymbols))
        var metrics = KeyboardGeometry.Metrics.portrait
        metrics.rowGap = max(4, (bounds.height / CGFloat(rows.count) * 0.2).rounded())
        let frames = KeyboardGeometry.layout(rows: rows, in: bounds, metrics: metrics)
        let specs = rows.flatMap { $0 }
        var tracker = KeyboardTouchTracker(specs: specs, frames: frames)

        let qIndex = specs.firstIndex { $0.action == .letter("q") }!
        let q = CGPoint(x: frames[qIndex].frame.midX, y: frames[qIndex].frame.midY)

        // 1. 下划 q → 气泡先切到 "1"，松手提交 "1"；即使滑进下一行也不换键
        _ = tracker.begin(id: 1, at: q)
        XCTAssertEqual(tracker.move(id: 1, to: CGPoint(x: q.x, y: q.y + 24)).preview?.action, .symbol("1"))
        // 锁定之后继续往下滑（已经滑进第二行）不再换键，气泡保持 "1"
        XCTAssertNil(tracker.move(id: 1, to: CGPoint(x: q.x, y: q.y + 60)).preview)
        XCTAssertEqual(tracker.end(id: 1).triggered, [.symbol("1")])

        // 2. 上划空着：朝上直滑只换键，q 上面没有行，所以还是 q
        _ = tracker.begin(id: 2, at: q)
        _ = tracker.move(id: 2, to: CGPoint(x: q.x, y: q.y - 24))
        XCTAssertEqual(tracker.end(id: 2).triggered, [.letter("q")])

        // 3. 两个方向都不绑时，向下直滑照旧换到下一行的键
        let plainRows = KeyboardLayout.rows(
            for: .letters, chineseMode: true, showsGlobe: false,
            swipes: KeyboardLayout.Swipes(up: .none, down: .none))
        let plainFrames = KeyboardGeometry.layout(rows: plainRows, in: bounds, metrics: metrics)
        let plainSpecs = plainRows.flatMap { $0 }
        var plainTracker = KeyboardTouchTracker(specs: plainSpecs, frames: plainFrames)
        let plainW = plainSpecs.firstIndex { $0.action == .letter("w") }!
        let plainS = plainSpecs.firstIndex { $0.action == .letter("s") }!
        let w = CGPoint(x: plainFrames[plainW].frame.midX, y: plainFrames[plainW].frame.midY)
        let s = CGPoint(x: plainFrames[plainS].frame.midX, y: plainFrames[plainS].frame.midY)
        _ = plainTracker.begin(id: 1, at: w)
        XCTAssertEqual(plainTracker.move(id: 1, to: s).preview?.action, .letter("s"))
        XCTAssertEqual(plainTracker.end(id: 1).triggered, [.letter("s")])
    }

    /// 删除键按住滑动：左滑按位移删（快滑删得更多）、右滑还原、上滑清空、下滑撤销
    func testBackspaceHoldSlideDeletesRestoresClearsAndUndoes() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 216)
        let rows = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: false)
        var metrics = KeyboardGeometry.Metrics.portrait
        metrics.rowGap = max(4, (bounds.height / CGFloat(rows.count) * 0.2).rounded())
        let frames = KeyboardGeometry.layout(rows: rows, in: bounds, metrics: metrics)
        let specs = rows.flatMap { $0 }
        var tracker = KeyboardTouchTracker(specs: specs, frames: frames)
        let index = specs.firstIndex { $0.action == .backspace }!
        let start = CGPoint(x: frames[index].frame.midX, y: frames[index].frame.midY)

        /// 从水平偏移 `from` 滑到 `dx`，按 `sample` 一段一段采样；返回累计的删除量（正数=删掉的字数）
        var clock: TimeInterval = 0
        func horizontalSlide(id: AnyHashable, from: CGFloat, to dx: CGFloat,
                             sample: CGFloat, interval: TimeInterval) -> Int {
            var deleted = 0
            var moved = from
            while abs(dx - moved) > 0.01 {
                let step = min(sample, abs(dx - moved)) * (dx < moved ? -1 : 1)
                moved += step
                clock += interval
                let out = tracker.move(id: id,
                                       to: CGPoint(x: start.x + moved, y: start.y),
                                       at: clock)
                deleted -= out.deleteSteps
            }
            return deleted
        }

        // 1. 按住删除：先立刻删一个（与原来的点按一致），并启动长按连删
        let down = tracker.begin(id: 1, at: start)
        XCTAssertEqual(down.triggered, [.backspace])
        XCTAssertTrue(down.startBackspaceRepeat)

        // 2. 慢慢左滑 120pt（每 5pt / 50ms = 100pt/s，不加速）→ 大致按 10pt 一个字折算
        let slow = horizontalSlide(id: 1, from: 0, to: -120, sample: 5, interval: 0.05)
        XCTAssertTrue((10...12).contains(slow), "慢滑按位移折算，120pt / 10pt 应删十个上下，实际 \(slow)")

        // 3. 再右滑 30pt → 反向撤销（deleteSteps 为正，累计删除量为负）
        let restored = horizontalSlide(id: 1, from: -120, to: -90, sample: 5, interval: 0.05)
        XCTAssertLessThan(restored, 0, "右滑是反向撤销，实际还原 \(restored) 个")
        XCTAssertGreaterThanOrEqual(restored, -4)

        // 4. 同样 120pt 但划得快（每 12pt / 8ms = 1500pt/s）→ 加速后删得更多
        _ = tracker.begin(id: 2, at: start)
        let fast = horizontalSlide(id: 2, from: 0, to: -120, sample: 12, interval: 0.008)
        XCTAssertGreaterThan(fast, slow, "滑得越快删得越多")
        XCTAssertTrue(tracker.end(id: 2).triggered.isEmpty, "滑动删除抬手不再补一次退格")

        // 5. 上滑清空：只触发一次，且要停掉长按连删；抬手不再补退格
        let upDown = tracker.begin(id: 3, at: start)
        XCTAssertTrue(upDown.startBackspaceRepeat)
        clock += 0.1
        let up = tracker.move(id: 3, to: CGPoint(x: start.x, y: start.y - 60), at: clock)
        XCTAssertTrue(up.clearAll)
        XCTAssertTrue(up.stopBackspaceRepeat, "上滑清空后要停掉长按连删，否则会一边清空一边删")
        clock += 0.1
        XCTAssertFalse(tracker.move(id: 3, to: CGPoint(x: start.x, y: start.y - 80), at: clock).clearAll,
                       "同一次按压只清空一次")
        clock += 0.1
        XCTAssertEqual(tracker.move(id: 3, to: CGPoint(x: start.x - 80, y: start.y - 80), at: clock).deleteSteps, 0,
                       "已经触发清空，继续横滑不再删除")
        let upEnd = tracker.end(id: 3)
        XCTAssertTrue(upEnd.deleteSessionEnded)
        XCTAssertTrue(upEnd.triggered.isEmpty)

        // 6. 下滑撤销：同样只触发一次
        _ = tracker.begin(id: 4, at: start)
        clock += 0.1
        XCTAssertTrue(tracker.move(id: 4, to: CGPoint(x: start.x, y: start.y + 60), at: clock).undoAll)
        clock += 0.1
        XCTAssertFalse(tracker.move(id: 4, to: CGPoint(x: start.x, y: start.y + 80), at: clock).undoAll)
        XCTAssertTrue(tracker.end(id: 4).triggered.isEmpty)

        // 7. 只是点按（不动）：仍然是普通退格，不触发清空 / 撤销 / 滑动删除
        _ = tracker.begin(id: 5, at: start)
        let still = tracker.end(id: 5)
        XCTAssertFalse(still.clearAll)
        XCTAssertFalse(still.undoAll)
        XCTAssertEqual(still.deleteSteps, 0)
        XCTAssertTrue(still.deleteSessionEnded)
    }

    /// 已经进入横向滑动后，手指往下沉、或者右滑到头往回带，都不能被当成「下滑撤销」：
    /// 那会让整个手势锁死，之后的右滑全都不响应（用户感觉像手指被松开了）。
    func testHorizontalDeleteSlideIgnoresVerticalDrift() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 216)
        let rows = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: false)
        var metrics = KeyboardGeometry.Metrics.portrait
        metrics.rowGap = max(4, (bounds.height / CGFloat(rows.count) * 0.2).rounded())
        let frames = KeyboardGeometry.layout(rows: rows, in: bounds, metrics: metrics)
        let specs = rows.flatMap { $0 }
        var tracker = KeyboardTouchTracker(specs: specs, frames: frames)
        let index = specs.firstIndex { $0.action == .backspace }!
        let start = CGPoint(x: frames[index].frame.midX, y: frames[index].frame.midY)
        var clock: TimeInterval = 0

        _ = tracker.begin(id: 1, at: start)

        // 1. 先左滑 60pt 进入滑动删除（每 5pt / 50ms）
        var moved: CGFloat = 0
        while moved > -60 {
            moved = max(-60, moved - 5)
            clock += 0.05
            _ = tracker.move(id: 1, to: CGPoint(x: start.x + moved, y: start.y), at: clock)
        }

        // 2. 右滑回来的同时手指往下沉 40pt（远超竖向阈值）。
        //    旧实现会在 dx 变小、dy 占优时判成「下滑撤销」，把整批撤销掉并锁死手势。
        var restored = 0
        while moved < -30 {
            moved = min(-30, moved + 5)
            clock += 0.05
            let sink = (moved + 60) / 30 * 40   // 从 0 沉到 40pt
            let out = tracker.move(id: 1, to: CGPoint(x: start.x + moved, y: start.y + sink), at: clock)
            XCTAssertFalse(out.undoAll, "横向滑动中不该被识别成下滑撤销")
            XCTAssertFalse(out.clearAll, "横向滑动中不该被识别成上滑清空")
            restored += out.deleteSteps   // 右滑 deleteSteps 为正
        }
        XCTAssertGreaterThan(restored, 0, "右滑仍然要能还原，实际还原 \(restored) 个")

        // 3. 手势还活着：继续右滑仍然有响应
        clock += 0.05
        let stillAlive = tracker.move(id: 1, to: CGPoint(x: start.x - 10, y: start.y + 40), at: clock)
        XCTAssertFalse(stillAlive.undoAll, "手势不该已经被锁死")
        XCTAssertGreaterThanOrEqual(stillAlive.deleteSteps, 0, "继续右滑仍然是还原方向")
    }

    /// 按住后斜着滑（横向还没到激活距离，纵向已过阈值但不够陡）不该触发清空 / 撤销
    func testShallowDiagonalSlideDoesNotTriggerVerticalActions() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 216)
        let rows = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: false)
        var metrics = KeyboardGeometry.Metrics.portrait
        metrics.rowGap = max(4, (bounds.height / CGFloat(rows.count) * 0.2).rounded())
        let frames = KeyboardGeometry.layout(rows: rows, in: bounds, metrics: metrics)
        let specs = rows.flatMap { $0 }
        var tracker = KeyboardTouchTracker(specs: specs, frames: frames)
        let index = specs.firstIndex { $0.action == .backspace }!
        let start = CGPoint(x: frames[index].frame.midX, y: frames[index].frame.midY)

        _ = tracker.begin(id: 1, at: start)
        // dx=14、dy=18：过了竖向阈值，但横向位移更大 → 这是横向滑动，不是下滑
        let out = tracker.move(id: 1, to: CGPoint(x: start.x + 14, y: start.y + 18), at: 0.05)
        XCTAssertFalse(out.undoAll, "斜着滑不该被当成下滑撤销")
        XCTAssertFalse(out.clearAll)
    }

    func testPostureDetectsIPhoneDuoFoldedVsUnfolded() {
        // 直板机竖屏（iPhone 18 Pro 402pt / Pro Max 440pt）
        XCTAssertFalse(KeyboardPosture.isUnfolded(horizontalIsRegular: false, verticalIsCompact: false, width: 402))
        XCTAssertFalse(KeyboardPosture.isUnfolded(horizontalIsRegular: false, verticalIsCompact: false, width: 440))

        // iPhone Duo 合盖外屏竖屏（1398×2034 @3x = 466×678pt，compact × regular）→ 常规单块键盘
        XCTAssertFalse(KeyboardPosture.isUnfolded(horizontalIsRegular: false, verticalIsCompact: false, width: 466))

        // iPhone Duo 合盖外屏横屏与直板机横屏（verticalSizeClass == .compact）→ 紧凑横屏模式
        XCTAssertFalse(KeyboardPosture.isUnfolded(horizontalIsRegular: false, verticalIsCompact: true, width: 678))
        XCTAssertFalse(KeyboardPosture.isUnfolded(horizontalIsRegular: true, verticalIsCompact: true, width: 956))

        // iPhone Duo 展开内屏：默认书本态 951×669pt 与旋转态 669×951pt（regular × regular）→ 展开态
        XCTAssertTrue(KeyboardPosture.isUnfolded(horizontalIsRegular: true, verticalIsCompact: false, width: 951))
        XCTAssertTrue(KeyboardPosture.isUnfolded(horizontalIsRegular: true, verticalIsCompact: false, width: 669))
        // 即使冷启动布局前 width 暂为 0，只要系统上报 regular × regular 也能在首帧准确识别
        XCTAssertTrue(KeyboardPosture.isUnfolded(horizontalIsRegular: true, verticalIsCompact: false, width: 0))
    }

    func testSplitLetterNumberAndSymbolRows() {
        let split = KeyboardLayout.splitRows(for: .letters, chineseMode: true, showsGlobe: true)
        XCTAssertEqual(split.count, 4)
        XCTAssertEqual(letters(split[0].left), "qwert")
        XCTAssertEqual(letters(split[0].right), "yuiop")
        XCTAssertEqual(letters(split[1].left), "asdfg")
        XCTAssertEqual(letters(split[1].right), "hjkl")
        XCTAssertEqual(split[2].left.first?.action, .shift)
        XCTAssertEqual(letters(split[2].left), "zxcv")
        XCTAssertEqual(letters(split[2].right), "bnm")
        XCTAssertEqual(split[2].right.last?.action, .backspace)

        // 底排左右各有一个空格键，方便左右拇指任意一侧直接上屏
        XCTAssertTrue(split[3].left.contains { $0.action == .space })
        XCTAssertTrue(split[3].right.contains { $0.action == .space })
        XCTAssertTrue(split[3].left.contains { $0.action == .globe })
        XCTAssertTrue(split[3].right.contains { $0.action == .toggleLanguage })
        XCTAssertEqual(split[3].right.last?.action, .returnKey)

        // 26 个字母键及其上划副符号与整排模式逐一完全一致
        let mergedLetters = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: true)
            .flatMap { $0 }
            .filter { if case .letter = $0.action { return true }; return false }
        let splitLetters = split
            .flatMap { $0.left + $0.right }
            .filter { if case .letter = $0.action { return true }; return false }
        XCTAssertEqual(splitLetters.map(\.action), mergedLetters.map(\.action))
        XCTAssertEqual(splitLetters.map(\.swipeUpAction), mergedLetters.map(\.swipeUpAction))

        for page in [KeyboardPage.letters, .numbers, .symbols] {
            let withoutGlobe = KeyboardLayout.splitRows(for: page, chineseMode: true, showsGlobe: false)
                .flatMap { $0.left + $0.right }
            let withGlobe = KeyboardLayout.splitRows(for: page, chineseMode: true, showsGlobe: true)
                .flatMap { $0.left + $0.right }
            XCTAssertFalse(withoutGlobe.contains { $0.action == .globe })
            XCTAssertEqual(withGlobe.filter { $0.action == .globe }.count, 1)
            XCTAssertEqual(withGlobe.filter { $0.action == .space }.count, 2, "\(page) 分离态应提供左右双空格")
            XCTAssertEqual(withGlobe.filter { $0.action == .backspace }.count, 1)
            XCTAssertEqual(withGlobe.filter { $0.action == .returnKey }.count, 1)
        }
    }

    func testSplitGeometryOnIPhoneDuoUnfoldedPostures() {
        // 覆盖 iPhone Duo 书本展开态 (951pt)、旋转展开态 (669pt) 及不对称安全区场景
        let cases: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (951, 208, 0, 0, 200),
            (669, 208, 0, 0, 72),
            (951, 208, 24, 0, 180),
        ]
        for (width, height, leftSafe, rightSafe, expectedMinValley) in cases {
            var metrics = KeyboardGeometry.SplitMetrics()
            metrics.leftSafeInset = leftSafe
            metrics.rightSafeInset = rightSafe
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)

            for page in [KeyboardPage.letters, .numbers, .symbols] {
                for globe in [false, true] {
                    let rows = KeyboardLayout.splitRows(for: page, chineseMode: true, showsGlobe: globe)
                    let result = KeyboardGeometry.layoutSplit(rows: rows, in: bounds, metrics: metrics)
                    let valley = result.rightBankFrame.minX - result.leftBankFrame.maxX
                    XCTAssertGreaterThanOrEqual(valley, expectedMinValley, "中缝宽度不足：\(valley)")
                    XCTAssertEqual(result.frames.count, rows.reduce(0) { $0 + $1.left.count + $1.right.count })

                    for (r, splitRow) in rows.enumerated() {
                        let inRow = result.frames.filter { $0.row == r }
                        let leftFrames = Array(inRow.prefix(splitRow.left.count))
                        let rightFrames = Array(inRow.suffix(splitRow.right.count))

                        for f in leftFrames {
                            XCTAssertGreaterThanOrEqual(f.frame.minX, result.leftBankFrame.minX - 0.5)
                            XCTAssertLessThanOrEqual(f.frame.maxX, result.leftBankFrame.maxX + 0.5)
                            XCTAssertGreaterThan(f.frame.width, 32)
                            XCTAssertTrue(f.touchFrame.contains(f.frame))
                        }
                        for f in rightFrames {
                            XCTAssertGreaterThanOrEqual(f.frame.minX, result.rightBankFrame.minX - 0.5)
                            XCTAssertLessThanOrEqual(f.frame.maxX, result.rightBankFrame.maxX + 0.5)
                            XCTAssertGreaterThan(f.frame.width, 32)
                            XCTAssertTrue(f.touchFrame.contains(f.frame))
                        }
                        for (a, b) in zip(leftFrames, leftFrames.dropFirst()) {
                            XCTAssertLessThanOrEqual(a.frame.maxX, b.frame.minX + 0.01)
                            XCTAssertEqual(a.touchFrame.maxX, b.touchFrame.minX, accuracy: 0.01)
                        }
                        for (a, b) in zip(rightFrames, rightFrames.dropFirst()) {
                            XCTAssertLessThanOrEqual(a.frame.maxX, b.frame.minX + 0.01)
                            XCTAssertEqual(a.touchFrame.maxX, b.touchFrame.minX, accuracy: 0.01)
                        }
                        if let lastLeft = leftFrames.last, let firstRight = rightFrames.first {
                            XCTAssertLessThanOrEqual(lastLeft.touchFrame.maxX, firstRight.touchFrame.minX + 0.01,
                                                     "左右半区触摸框在中缝处不应交叉重叠")
                        }
                    }
                }
            }
        }
    }

    func testSplitGeometryOnLandscapePhone() {
        // 直板机横屏（844×160 / 874×160 / SE 667×160）：键盘高 4×40=160，两侧安全区可能不为 0
        let cases: [(width: CGFloat, left: CGFloat, right: CGFloat)] = [
            (844, 47, 47), (874, 62, 62), (667, 0, 0),
        ]
        for (width, leftSafe, rightSafe) in cases {
            var metrics = KeyboardGeometry.SplitMetrics()
            // 与 KeyboardRootView 一致：横屏时 horizontalInset = 两侧安全区较大值，
            // SplitMetrics 取 max(horizontalInset, 对应侧安全区) 避免重复扣
            let horizontalInset = max(leftSafe, rightSafe)
            metrics.leftSafeInset = max(horizontalInset, leftSafe)
            metrics.rightSafeInset = max(horizontalInset, rightSafe)
            let bounds = CGRect(x: 0, y: 0, width: width, height: 160)
            let rows = KeyboardLayout.splitRows(for: .letters, chineseMode: true, showsGlobe: true)
            let result = KeyboardGeometry.layoutSplit(rows: rows, in: bounds, metrics: metrics)
            let valley = result.rightBankFrame.minX - result.leftBankFrame.maxX
            XCTAssertGreaterThanOrEqual(valley, 72, "横屏中缝太窄：\(valley)")
            XCTAssertEqual(result.frames.count, rows.reduce(0) { $0 + $1.left.count + $1.right.count })
            for frame in result.frames {
                XCTAssertGreaterThan(frame.frame.width, 32)
                XCTAssertGreaterThan(frame.frame.height, 20)
                XCTAssertTrue(bounds.contains(frame.frame))
                XCTAssertTrue(frame.touchFrame.contains(frame.frame))
            }
        }
    }

    func testSplitTouchTrackerIgnoresCenterValleyAndSupportsDualSpacebars() {
        let bounds = CGRect(x: 0, y: 0, width: 951, height: 208)
        let rows = KeyboardLayout.splitRows(for: .letters, chineseMode: true, showsGlobe: false)
        let result = KeyboardGeometry.layoutSplit(rows: rows, in: bounds, metrics: .init())
        let specs = rows.flatMap { $0.left + $0.right }
        var tracker = KeyboardTouchTracker(specs: specs, frames: result.frames)

        // 1. 手指落在 951pt 展开屏正中央折痕空白区（约 x=475.5）不应误触发两侧的 t 或 y
        let centerPoint = CGPoint(x: bounds.midX, y: bounds.midY)
        let centerDown = tracker.begin(id: "valley", at: centerPoint)
        XCTAssertFalse(centerDown.didTouchDown)
        XCTAssertTrue(centerDown.triggered.isEmpty)

        // 2. 左空格与右空格均可独立触发 .space
        let spaceIndices = specs.indices.filter { specs[$0].action == .space }
        XCTAssertEqual(spaceIndices.count, 2)
        for (k, idx) in spaceIndices.enumerated() {
            let f = result.frames[idx].frame
            _ = tracker.begin(id: "space-\(k)", at: CGPoint(x: f.midX, y: f.midY))
            XCTAssertEqual(tracker.end(id: "space-\(k)").triggered, [.space])
        }

        // 3. 左半区内部从 r 横滑到 t 可正常换键，但继续往中央空白区外拖不会跨区跳到右半区的 y
        let rIdx = specs.firstIndex { $0.action == .letter("r") }!
        let tIdx = specs.firstIndex { $0.action == .letter("t") }!
        let rCenter = CGPoint(x: result.frames[rIdx].frame.midX, y: result.frames[rIdx].frame.midY)
        let tCenter = CGPoint(x: result.frames[tIdx].frame.midX, y: result.frames[tIdx].frame.midY)
        _ = tracker.begin(id: "slide", at: rCenter)
        XCTAssertEqual(tracker.move(id: "slide", to: tCenter).preview?.action, .letter("t"))
        _ = tracker.move(id: "slide", to: CGPoint(x: bounds.midX, y: tCenter.y))
        XCTAssertEqual(tracker.end(id: "slide").triggered, [.letter("t")])
    }

    func testGlobeKeyViewReturnsAnchorInRegularAndSplitLayouts() {
        let view = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 216))
        var config = KeyboardView.Config()
        config.showsGlobe = true
        view.apply(config)
        view.layoutIfNeeded()

        let regularAnchor = view.globeKeyView()
        XCTAssertNotNil(regularAnchor)
        XCTAssertTrue(regularAnchor is UIControl, "地球键锚点必须是原生可交互 UIControl，确保 handleInputModeList(from:with:) 能从 event.touches(for:) 拿到触摸")
        XCTAssertEqual(regularAnchor?.isUserInteractionEnabled, true)
        XCTAssertEqual(regularAnchor?.accessibilityLabel, "切换输入法")
        XCTAssertLessThan(regularAnchor?.frame.width ?? .greatestFiniteMagnitude, view.bounds.width / 3)

        view.frame = CGRect(x: 0, y: 0, width: 951, height: 208)
        config.split = true
        view.apply(config)
        view.layoutIfNeeded()

        let splitAnchor = view.globeKeyView()
        XCTAssertNotNil(splitAnchor)
        XCTAssertTrue(splitAnchor is UIControl)
        XCTAssertEqual(splitAnchor?.isUserInteractionEnabled, true)
        XCTAssertEqual(splitAnchor?.accessibilityLabel, "切换输入法")
        XCTAssertLessThan(splitAnchor?.frame.width ?? .greatestFiniteMagnitude, view.bounds.width / 3)

        config.showsGlobe = false
        view.apply(config)
        view.layoutIfNeeded()
        XCTAssertNil(view.globeKeyView())
    }

    func testSpacebarTrackpadActivationDragCancelAndSplitDualSpacebars() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 216)
        let rows = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: false)
        let frames = KeyboardGeometry.layout(rows: rows, in: bounds, metrics: .portrait)
        let specs = rows.flatMap { $0 }
        var tracker = KeyboardTouchTracker(specs: specs, frames: frames)

        let spaceIdx = specs.firstIndex { $0.action == .space }!
        let spaceCenter = CGPoint(x: frames[spaceIdx].frame.midX, y: frames[spaceIdx].frame.midY)
        let aIdx = specs.firstIndex { $0.action == .letter("a") }!
        let aCenter = CGPoint(x: frames[aIdx].frame.midX, y: frames[aIdx].frame.midY)

        // 1. 短按空格：开始长按计时，未激活即抬手 → 取消计时并正常插入空格
        let down1 = tracker.begin(id: "tap", at: spaceCenter)
        XCTAssertTrue(down1.startSpaceTrackpad)
        let up1 = tracker.end(id: "tap")
        XCTAssertTrue(up1.cancelSpaceTrackpad)
        XCTAssertFalse(up1.trackpadEnded)
        XCTAssertEqual(up1.triggered, [.space])

        // 1b. 不等长按，直接在空格上横划 → 立即进入光标模式（用户要求「左右划动立即进入」）
        let downSlide = tracker.begin(id: "slide", at: spaceCenter)
        XCTAssertTrue(downSlide.startSpaceTrackpad)
        let slid = tracker.move(id: "slide", to: CGPoint(x: spaceCenter.x + 22, y: spaceCenter.y + 2))
        XCTAssertTrue(slid.trackpadActivated, "空格横划应立刻进入光标模式，不用等长按")
        XCTAssertEqual(slid.trackpadCursorDelta, 2, "已经划出去的距离要立刻折算成光标位移")
        XCTAssertTrue(tracker.isTrackpadActive)
        // 进入之后继续划，照常按 10pt 一步吐位移
        XCTAssertEqual(
            tracker.move(id: "slide", to: CGPoint(x: spaceCenter.x + 32, y: spaceCenter.y)).trackpadCursorDelta, 1)
        XCTAssertTrue(tracker.end(id: "slide").trackpadEnded)

        // 1c. 纵向为主的拖动不进光标模式，仍然走「取消长按」那条路（免得翻页 / 换行误触）
        let downVertical = tracker.begin(id: "v", at: spaceCenter)
        XCTAssertTrue(downVertical.startSpaceTrackpad)
        let vertical = tracker.move(id: "v", to: CGPoint(x: spaceCenter.x + 8, y: spaceCenter.y + 16))
        XCTAssertFalse(vertical.trackpadActivated)
        XCTAssertTrue(vertical.cancelSpaceTrackpad)
        _ = tracker.end(id: "v")

        // 1d. 空格上小幅横向滚动（< 14pt）只是手指抖动：不能把这次空格点按吞成触控板，抬手照常出空格
        let downJitter = tracker.begin(id: "jitter", at: spaceCenter)
        XCTAssertTrue(downJitter.startSpaceTrackpad)
        let jittered = tracker.move(id: "jitter", to: CGPoint(x: spaceCenter.x + 10, y: spaceCenter.y))
        XCTAssertFalse(jittered.trackpadActivated, "10pt 横向滚动不算横划进光标模式")
        XCTAssertEqual(tracker.end(id: "jitter").triggered, [.space])

        // 1e. 双手连打：另一根手指还按在字母键上时，空格上横划也不能进光标模式
        _ = tracker.begin(id: "typingLetter", at: aCenter)
        let downSpaceWithFinger = tracker.begin(id: "spaceWithFinger", at: spaceCenter)
        XCTAssertEqual(downSpaceWithFinger.triggered, [.letter("a")], "第二指按下时第一指的字母立即生效")
        let slidWithFinger = tracker.move(
            id: "spaceWithFinger", to: CGPoint(x: spaceCenter.x + 22, y: spaceCenter.y))
        XCTAssertFalse(slidWithFinger.trackpadActivated, "双手连打时空格横划不能进触控板")
        XCTAssertEqual(tracker.end(id: "spaceWithFinger").triggered, [.space])
        XCTAssertTrue(tracker.end(id: "typingLetter").triggered.isEmpty)

        // 2. 长按空格并左右拖动：激活后不再触发空格，按 stepWidth=10pt 累积小数余量平滑吐出光标偏移，且屏蔽其他手指误触
        let down2 = tracker.begin(id: "hold", at: spaceCenter)
        XCTAssertTrue(down2.startSpaceTrackpad)
        // 激活前轻微抖动（6pt < 14pt）不取消长按
        let jitter = tracker.move(id: "hold", to: CGPoint(x: spaceCenter.x + 6, y: spaceCenter.y))
        XCTAssertFalse(jitter.cancelSpaceTrackpad)
        let activated = tracker.activateSpaceTrackpad()
        XCTAssertTrue(activated.trackpadActivated)
        XCTAssertTrue(tracker.isTrackpadActive)
        XCTAssertTrue(tracker.pressedKeyIndices.isEmpty)

        // 激活期间其他手指按下字母键被忽略
        let palm = tracker.begin(id: "palm", at: aCenter)
        XCTAssertFalse(palm.didTouchDown)
        XCTAssertTrue(palm.triggered.isEmpty)

        // 从当前点（spaceCenter.x + 6）向右拖 6pt（未满 10pt）、再向右拖 7pt（累计 13pt -> +1，余 3pt）、再向右拖 18pt（累计 21pt -> +2，余 1pt）
        XCTAssertEqual(tracker.move(id: "hold", to: CGPoint(x: spaceCenter.x + 12, y: spaceCenter.y)).trackpadCursorDelta, 0)
        XCTAssertEqual(tracker.move(id: "hold", to: CGPoint(x: spaceCenter.x + 19, y: spaceCenter.y)).trackpadCursorDelta, 1)
        XCTAssertEqual(tracker.move(id: "hold", to: CGPoint(x: spaceCenter.x + 37, y: spaceCenter.y)).trackpadCursorDelta, 2)
        // 向左反向拖 25pt（1 - 25 = -24pt -> -2，余 -4pt）
        XCTAssertEqual(tracker.move(id: "hold", to: CGPoint(x: spaceCenter.x + 12, y: spaceCenter.y)).trackpadCursorDelta, -2)

        // 抬手退出触控板，绝不补发空格
        let endHold = tracker.end(id: "hold")
        XCTAssertTrue(endHold.trackpadEnded)
        XCTAssertTrue(endHold.triggered.isEmpty)
        XCTAssertFalse(tracker.isTrackpadActive)

        // 3. 长按等待期间手指滑动超过容错半径（横向 > 18pt 或纵向 > 14pt）取消触控板
        _ = tracker.begin(id: "drift", at: spaceCenter)
        let drifted = tracker.move(id: "drift", to: CGPoint(x: spaceCenter.x + 25, y: spaceCenter.y))
        XCTAssertTrue(drifted.cancelSpaceTrackpad)
        XCTAssertFalse(tracker.activateSpaceTrackpad().trackpadActivated)
        _ = tracker.end(id: "drift")

        // 4. 长按等待期间第二指快速敲下字母，取消空格触控板计时防止双手连打误触发
        _ = tracker.begin(id: "fastSpace", at: spaceCenter)
        let secondFinger = tracker.begin(id: "fastA", at: aCenter)
        XCTAssertTrue(secondFinger.cancelSpaceTrackpad)
        XCTAssertFalse(tracker.activateSpaceTrackpad().trackpadActivated)
        _ = tracker.end(id: "fastSpace")
        _ = tracker.end(id: "fastA")

        // 5. 折叠屏分离键盘左右双空格均可激活触控板并跨中缝顺滑拖动
        let splitBounds = CGRect(x: 0, y: 0, width: 951, height: 208)
        let splitRows = KeyboardLayout.splitRows(for: .letters, chineseMode: true, showsGlobe: false)
        let splitLayout = KeyboardGeometry.layoutSplit(rows: splitRows, in: splitBounds, metrics: .init())
        let splitSpecs = splitRows.flatMap { $0.left + $0.right }
        var splitTracker = KeyboardTouchTracker(specs: splitSpecs, frames: splitLayout.frames)
        let splitSpaceIndices = splitSpecs.indices.filter { splitSpecs[$0].action == .space }
        XCTAssertEqual(splitSpaceIndices.count, 2)
        for idx in splitSpaceIndices {
            let p = CGPoint(x: splitLayout.frames[idx].frame.midX, y: splitLayout.frames[idx].frame.midY)
            XCTAssertTrue(splitTracker.begin(id: "split-\(idx)", at: p).startSpaceTrackpad)
            XCTAssertTrue(splitTracker.activateSpaceTrackpad().trackpadActivated)
            XCTAssertEqual(splitTracker.move(id: "split-\(idx)", to: CGPoint(x: p.x - 32, y: p.y)).trackpadCursorDelta, -3)
            XCTAssertTrue(splitTracker.end(id: "split-\(idx)").trackpadEnded)
        }
    }

    /// 关闭「按键气泡」后：已有气泡立即收起，后续按键/滑键不再显示气泡，键帽按下态仍正常
    func testKeyboardViewHidesPreviewWhenKeyPreviewDisabled() {
        let view = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 216))
        let preview = KeyPreviewView()
        preview.frame = view.bounds
        view.addSubview(preview)
        view.preview = preview
        view.layoutIfNeeded()

        preview.show(title: "a", above: CGRect(x: 20, y: 100, width: 32, height: 40))
        XCTAssertFalse(preview.isHidden)

        var config = KeyboardView.Config()
        config.showsKeyPreview = false
        view.apply(config)
        XCTAssertTrue(preview.isHidden, "关掉按键气泡后已有气泡要立即隐藏")
        XCTAssertFalse(view.config.showsKeyPreview)

        // 重新打开后气泡配置恢复（具体显示由触摸驱动，这里只验证配置能切回来）
        config.showsKeyPreview = true
        view.apply(config)
        XCTAssertTrue(view.config.showsKeyPreview)
    }
}
