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

    func testKeyPreviewDisabledSuppressesPreview() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 216)
        let rows = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: false)
        var metrics = KeyboardGeometry.Metrics.portrait
        metrics.rowGap = max(4, (bounds.height / CGFloat(rows.count) * 0.2).rounded())
        let frames = KeyboardGeometry.layout(rows: rows, in: bounds, metrics: metrics)
        let specs = rows.flatMap { $0 }
        var tracker = KeyboardTouchTracker(specs: specs, frames: frames)
        tracker.keyPreviewEnabled = false
        let idx = specs.firstIndex { $0.action == .letter("q") }!
        let q = CGPoint(x: frames[idx].frame.midX, y: frames[idx].frame.midY)

        XCTAssertNil(tracker.begin(id: 1, at: q).preview, "关闭按键气泡后按下不应再弹气泡")
        XCTAssertNil(tracker.move(id: 1, to: CGPoint(x: q.x, y: q.y - 24)).preview,
                     "关闭按键气泡后上划也不应再弹气泡")
        XCTAssertEqual(tracker.end(id: 1).triggered, [.symbol("1")], "关闭气泡不影响上划输入")
    }

    func testCustomLongSwipeTextShowsShortLabel() {
        let view = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 216))
        var config = KeyboardView.Config()
        config.page = .letters
        config.chineseMode = true
        config.letterSwipeMap = [
            "q": IMESettings.LetterSwipe(up: .character("自定义长文本"), down: .character("哈哈")),
            "w": IMESettings.LetterSwipe(up: .character("abc"), down: .action(.copy)),
        ]
        view.apply(config, force: true)
        view.layoutIfNeeded()
        let faces = view.subviews.compactMap { $0 as? KeyView }.compactMap(\.face)
        let qFace = faces.first { $0.title == "q" }
        XCTAssertEqual(qFace?.subTitle, "文本", "超过 2 字的自定义文本不原样塞进键帽")
        XCTAssertEqual(qFace?.downTitle, "哈哈", "2 字以内的自定义文本照常显示")
        let wFace = faces.first { $0.title == "w" }
        XCTAssertEqual(wFace?.subTitle, "文本")
        XCTAssertEqual(wFace?.downTitle, "复制")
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

        // 7. 快速连打误触回归：按在键帽下半部、指尖只往上漂了一点（没出键帽顶边）不算上划
        //    位移已经超过旧的 0.38 键高阈值，但指尖仍在键内 —— 手指自然滚动不该把字母变成符号
        let d = center(of: .letter("d"))
        let dIndex = specs.firstIndex { $0.action == .letter("d") }!
        let dLow = CGPoint(x: d.x, y: frames[dIndex].frame.maxY - 6)
        _ = tracker.begin(id: 11, at: dLow)
        let drifted = tracker.move(id: 11, to: CGPoint(x: dLow.x, y: dLow.y - 26))
        XCTAssertNotEqual(drifted.preview?.action, .symbol(":"), "指尖没出键帽顶边，不该判成上划")
        XCTAssertEqual(tracker.end(id: 11).triggered, [.letter("d")])

        // 8. 斜着往斜上方滚去邻键（约 45°）不算上划：交回换键逻辑，不能吐出 d 的 ":"
        _ = tracker.begin(id: 12, at: d)
        let diagonal = tracker.move(id: 12, to: CGPoint(x: d.x + 26, y: d.y - 26))
        XCTAssertNotEqual(diagonal.preview?.action, .symbol(":"), "斜向滑动不该被判成上划")
        XCTAssertNotEqual(tracker.end(id: 12).triggered, [.symbol(":")])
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
        // 分离键盘设计性重复边界字母 g / v，方便左右手就近点击
        XCTAssertEqual(letters(split[1].right), "ghjkl")
        XCTAssertEqual(split[2].left.first?.action, .shift)
        XCTAssertEqual(letters(split[2].left), "zxcv")
        XCTAssertEqual(letters(split[2].right), "vbnm")
        XCTAssertEqual(split[2].right.last?.action, .backspace)

        // 底排左右各有一个空格键，方便左右拇指任意一侧直接上屏
        XCTAssertTrue(split[3].left.contains { $0.action == .space })
        XCTAssertTrue(split[3].right.contains { $0.action == .space })
        XCTAssertTrue(split[3].left.contains { $0.action == .globe })
        XCTAssertTrue(split[3].right.contains { $0.action == .toggleLanguage })
        XCTAssertEqual(split[3].right.last?.action, .returnKey)

        // 分离键盘覆盖全部 26 个字母，并按设计额外重复 g / v（左右手就近点击）
        let mergedLetters = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: true)
            .flatMap { $0 }
            .filter { if case .letter = $0.action { return true }; return false }
        let splitLetters = split
            .flatMap { $0.left + $0.right }
            .filter { if case .letter = $0.action { return true }; return false }
        XCTAssertEqual(splitLetters.count, mergedLetters.count + 2)
        for spec in splitLetters {
            XCTAssertTrue(mergedLetters.contains { $0.action == spec.action },
                          "分离布局不应出现整排键盘没有的字母：\(spec.action)")
            let merged = mergedLetters.first { $0.action == spec.action }
            XCTAssertEqual(spec.swipeUpAction, merged?.swipeUpAction,
                           "\(spec.action) 的上划符号应与整排一致")
        }
        XCTAssertEqual(splitLetters.filter { $0.action == .letter("g") }.count, 2)
        XCTAssertEqual(splitLetters.filter { $0.action == .letter("v") }.count, 2)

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

    func testSplitCenterColumnAllocatesMiddleColumnForToolbarAndCandidates() {
        // 横屏分离三栏：中间列放工具栏与竖排候选，两侧 bank 平分剩余宽度并保持字母键可点。
        let cases: [(width: CGFloat, leftSafe: CGFloat, rightSafe: CGFloat, minLetterKeyWidth: CGFloat)] = [
            (667, 0, 0, 36),
            (852, 59, 59, 38),
            (956, 59, 59, 43),
            (951, 0, 0, 50),
        ]
        for item in cases {
            let centerWidth = KeyboardGeometry.splitCenterColumnWidth(
                totalWidth: item.width, leftSafeInset: item.leftSafe, rightSafeInset: item.rightSafe)
            XCTAssertGreaterThan(centerWidth, 170, "\(item.width)pt 下中间列至少应能放下竖排候选")
            XCTAssertLessThanOrEqual(centerWidth, 320.5)

            var metrics = KeyboardGeometry.SplitMetrics()
            metrics.leftSafeInset = item.leftSafe
            metrics.rightSafeInset = item.rightSafe
            metrics.centerColumnWidth = centerWidth
            metrics.innerTouchSlop = 0
            let bounds = CGRect(x: 0, y: 0, width: item.width, height: 200)
            let rows = KeyboardLayout.splitRows(for: .letters, chineseMode: true, showsGlobe: true)
            let result = KeyboardGeometry.layoutSplit(rows: rows, in: bounds, metrics: metrics)
            let valley = result.rightBankFrame.minX - result.leftBankFrame.maxX

            XCTAssertGreaterThanOrEqual(valley, centerWidth - 1, "\(item.width)pt 中缝应容纳中间列")
            XCTAssertEqual(result.centerFrame.minX, result.leftBankFrame.maxX, accuracy: 0.01)
            XCTAssertEqual(result.centerFrame.maxX, result.rightBankFrame.minX, accuracy: 0.01)
            XCTAssertEqual(result.centerFrame.height, bounds.height, accuracy: 0.01)
            // 两侧半区不能越过中间列
            XCTAssertLessThanOrEqual(result.leftBankFrame.maxX, result.centerFrame.minX + 0.01)
            XCTAssertGreaterThanOrEqual(result.rightBankFrame.minX, result.centerFrame.maxX - 0.01)

            // 第一行 5 个字母键宽度：小屏也不能窄到不可用
            let firstRowLeft = Array(result.frames.filter { $0.row == 0 }.prefix(rows[0].left.count))
            XCTAssertEqual(firstRowLeft.count, rows[0].left.count)
            for f in firstRowLeft {
                XCTAssertGreaterThanOrEqual(f.frame.width, item.minLetterKeyWidth,
                                            "\(item.width)pt 下字母键宽 \(f.frame.width) 过窄")
            }
            // 键区触摸框不侵入中间控制列（innerTouchSlop = 0）
            let centerHit = result.centerFrame.insetBy(dx: 0.5, dy: 0)
            for f in result.frames {
                XCTAssertFalse(f.touchFrame.intersects(centerHit),
                               "第 \(f.row) 行第 \(f.index) 键的触摸区域不应伸入中间控制列")
            }
        }
    }

    func testSplitCenterColumnWidthKeepsSmallScreensUsable() {
        // 小屏 667pt 不能为了中间列把两侧压到 38pt 以下太多；目标宽度要受最大可让出宽度约束。
        let small = KeyboardGeometry.splitCenterColumnWidth(totalWidth: 667, leftSafeInset: 0, rightSafeInset: 0)
        let regular = KeyboardGeometry.splitCenterColumnWidth(totalWidth: 852, leftSafeInset: 59, rightSafeInset: 59)
        let large = KeyboardGeometry.splitCenterColumnWidth(totalWidth: 956, leftSafeInset: 59, rightSafeInset: 59)
        XCTAssertGreaterThan(regular, small)
        XCTAssertGreaterThan(large, regular)
        // 默认 metrics.centerColumnWidth = 0 仍走旧中缝算法，不改变折叠竖屏分离布局
        let bounds = CGRect(x: 0, y: 0, width: 669, height: 208)
        let rows = KeyboardLayout.splitRows(for: .letters, chineseMode: true, showsGlobe: false)
        let legacy = KeyboardGeometry.layoutSplit(rows: rows, in: bounds, metrics: .init())
        XCTAssertGreaterThanOrEqual(legacy.centerFrame.width, 72)
    }

    func testSplitLandscapeMatchesPortraitKeySizeAndWidensCenterColumn() {
        // 横屏三栏：键盘总高 = 4 × 竖屏 rowPitch；字母键宽 = 竖屏 unitWidth；底排行高相同；
        // 两侧 bank 包住 5 个字母键 + 半键错位空间，余量全部给中间列（比旧 32% 方案明显更宽）。
        let cases: [(landscape: CGFloat, portrait: CGFloat, leftSafe: CGFloat, rightSafe: CGFloat)] = [
            (667, 375, 0, 0),
            (852, 393, 59, 59),
            (956, 440, 62, 62),
        ]
        for item in cases {
            let portraitPitch = KeyboardRootView.rowPitch(landscape: false, unfolded: false, width: item.portrait)
            let height = KeyboardRootView.preferredHeight(
                landscape: true, width: item.landscape,
                splitCenterLayout: true, portraitWidth: item.portrait)
            XCTAssertEqual(height, 4 * portraitPitch, accuracy: 0.01,
                           "\(item.landscape)x\(height) 横屏分离键盘高度应等于四行竖屏行距")

            let portraitKeyWidth = KeyboardGeometry.unitWidth(totalWidth: item.portrait, metrics: .portrait)
            XCTAssertEqual(KeyboardGeometry.splitLetterKeyWidth(portraitWidth: item.portrait),
                           portraitKeyWidth, accuracy: 0.01)
            let portraitRowGap = max(4, (portraitPitch * 0.2).rounded())
            let portraitKeyHeight = portraitPitch - portraitRowGap

            var metrics = KeyboardGeometry.SplitMetrics()
            metrics.leftSafeInset = item.leftSafe
            metrics.rightSafeInset = item.rightSafe
            metrics.letterKeyWidth = KeyboardGeometry.splitLetterKeyWidth(portraitWidth: item.portrait)
            metrics.rowGap = max(4, (height / 4 * 0.2).rounded())
            metrics.innerTouchSlop = 0
            let bounds = CGRect(x: 0, y: 0, width: item.landscape, height: height)
            let rows = KeyboardLayout.splitRows(for: .letters, chineseMode: true, showsGlobe: true)
            let result = KeyboardGeometry.layoutSplit(rows: rows, in: bounds, metrics: metrics)

            let firstRowLeft = Array(result.frames.filter { $0.row == 0 }.prefix(rows[0].left.count))
            XCTAssertEqual(firstRowLeft.count, 5)
            for f in firstRowLeft {
                XCTAssertEqual(f.frame.width, portraitKeyWidth, accuracy: 0.5,
                               "横屏字母键应与竖屏键盘同宽")
                XCTAssertEqual(f.frame.height, portraitKeyHeight, accuracy: 0.5,
                               "横屏字母键应与竖屏键盘同高")
            }
            let secondRowLeft = Array(result.frames.filter { $0.row == 1 }.prefix(rows[1].left.count))
            for f in secondRowLeft {
                XCTAssertEqual(f.frame.width, portraitKeyWidth, accuracy: 0.5,
                               "第二行字母键也应是竖屏字母键宽")
            }
            // 错位排布：左侧第二行向内侧（右）错半键，右侧首行贴外侧、第二行相对首行错半键
            XCTAssertEqual(secondRowLeft[0].frame.minX - firstRowLeft[0].frame.minX,
                           portraitKeyWidth * 0.5, accuracy: 0.6,
                           "左侧第二行应向中缝方向错开半键")
            let rightRow0 = Array(result.frames.filter { $0.row == 0 }.suffix(rows[0].right.count))
            XCTAssertEqual(rightRow0[0].frame.maxX, result.rightBankFrame.maxX - metrics.bankPadding,
                           accuracy: 0.6, "右侧首行应贴外侧，内侧留半键")
            let firstRowRight = Array(result.frames.filter { $0.row == 1 }.suffix(rows[1].right.count))
            XCTAssertEqual(rows[1].right.count, 5, "右侧第二行应为 ghjkl 五键")
            XCTAssertEqual(firstRowRight.count, 5)
            XCTAssertEqual(firstRowRight[0].frame.minX,
                           result.rightBankFrame.minX + metrics.bankPadding, accuracy: 0.6,
                           "右侧第二行贴中缝侧，形成与首行的半键错位")
            XCTAssertEqual(rightRow0[0].frame.minX - firstRowRight[0].frame.minX,
                           portraitKeyWidth * 0.5, accuracy: 0.6,
                           "右侧首行相对第二行应向屏幕外侧错开半键")
            for f in firstRowRight {
                XCTAssertEqual(f.frame.width, portraitKeyWidth, accuracy: 0.5,
                               "右侧第二行字母键也应与竖屏同宽")
            }
            let secondRowRight = Array(result.frames.filter { $0.row == 2 }.suffix(rows[2].right.count))
            XCTAssertEqual(rows[2].right.count, 5, "右侧第三行应为 vbnm + 删除五键")
            XCTAssertEqual(secondRowRight[0].frame.minX,
                           result.rightBankFrame.minX + metrics.bankPadding, accuracy: 0.6,
                           "右侧第三行同样贴中缝侧")
            for f in secondRowRight.prefix(4) {
                XCTAssertEqual(f.frame.width, portraitKeyWidth, accuracy: 0.5,
                               "右侧第三行字母键也应为竖屏字母键宽")
            }
            let deleteKey = secondRowRight.last!
            XCTAssertEqual(deleteKey.frame.width, portraitKeyWidth * 1.5, accuracy: 0.6,
                           "删除键应为弹性宽 1.5u，吃满到外侧边缘，右边不留空白")
            XCTAssertEqual(deleteKey.frame.maxX,
                           result.rightBankFrame.maxX - metrics.bankPadding, accuracy: 0.6,
                           "删除键右缘应贴齐底板内边距")
            // 所有按键都必须落在各自半区底板内（错位后不能越界/压到中缝）
            for r in 0..<rows.count {
                let rowFrames = result.frames.filter { $0.row == r }
                let leftCount = rows[r].left.count
                for f in rowFrames.prefix(leftCount) {
                    XCTAssertGreaterThanOrEqual(f.frame.minX, result.leftBankFrame.minX + metrics.bankPadding - 0.6)
                    XCTAssertLessThanOrEqual(f.frame.maxX, result.leftBankFrame.maxX - metrics.bankPadding + 0.6)
                }
                for f in rowFrames.suffix(rows[r].right.count) {
                    XCTAssertGreaterThanOrEqual(f.frame.minX, result.rightBankFrame.minX + metrics.bankPadding - 0.6)
                    XCTAssertLessThanOrEqual(f.frame.maxX, result.rightBankFrame.maxX - metrics.bankPadding + 0.6)
                }
            }
            // 底排（123/空格/中英/确认）与字母键同高
            for f in result.frames.filter({ $0.row == 3 }) {
                XCTAssertEqual(f.frame.height, portraitKeyHeight, accuracy: 0.5,
                               "横屏底排按键应与字母键同高")
            }

            let oldCenter = KeyboardGeometry.splitCenterColumnWidth(
                totalWidth: item.landscape, leftSafeInset: item.leftSafe, rightSafeInset: item.rightSafe)
            XCTAssertGreaterThan(result.centerFrame.width, oldCenter + 20,
                                 "\(item.landscape)pt 横向三栏中间列应更宽")
            let expectedBankWidth = 5.5 * portraitKeyWidth + 2 * metrics.bankPadding + 4 * metrics.gap
            XCTAssertEqual(result.leftBankFrame.width, expectedBankWidth, accuracy: 0.5)
            XCTAssertEqual(result.leftBankFrame.width, result.rightBankFrame.width, accuracy: 0.01)
        }
    }

    func testSplitCenterKeyboardPassesCenterColumnTouchesThrough() {
        let bounds = CGRect(x: 0, y: 0, width: 852, height: 216)
        let view = KeyboardView(frame: bounds)
        var config = KeyboardView.Config()
        config.split = true
        config.splitCenterLayout = true
        config.portraitWidth = 393
        view.apply(config)
        view.layoutIfNeeded()

        XCTAssertNil(view.hitTest(CGPoint(x: bounds.midX, y: bounds.midY), with: nil),
                     "中间工具栏 / 候选列的触摸不能被铺满全宽的 KeyboardView 吞掉")
        XCTAssertNotNil(view.hitTest(CGPoint(x: 50, y: bounds.midY), with: nil),
                        "左右键区仍由 KeyboardView 接收触摸")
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

        // 3. 空格上左右快速滑动直接进入触控板（无需长按），首帧位移立刻换算成光标步数；
        //    竖向超过容错阈值才取消长按触控板
        _ = tracker.begin(id: "swipeRight", at: spaceCenter)
        let swipedRight = tracker.move(id: "swipeRight", to: CGPoint(x: spaceCenter.x + 25, y: spaceCenter.y))
        XCTAssertTrue(swipedRight.cancelSpaceTrackpad)
        XCTAssertTrue(swipedRight.trackpadActivated)
        XCTAssertTrue(tracker.isTrackpadActive)
        XCTAssertEqual(swipedRight.trackpadCursorDelta, 2)
        let endSwipeRight = tracker.end(id: "swipeRight")
        XCTAssertTrue(endSwipeRight.trackpadEnded)
        XCTAssertTrue(endSwipeRight.triggered.isEmpty)
        XCTAssertFalse(tracker.isTrackpadActive)

        // 向左快速滑动同样进入触控板并立即左移
        _ = tracker.begin(id: "swipeLeft", at: spaceCenter)
        let swipedLeft = tracker.move(id: "swipeLeft", to: CGPoint(x: spaceCenter.x - 16, y: spaceCenter.y))
        XCTAssertTrue(swipedLeft.trackpadActivated)
        XCTAssertEqual(swipedLeft.trackpadCursorDelta, -1)
        let endSwipeLeft = tracker.end(id: "swipeLeft")
        XCTAssertTrue(endSwipeLeft.trackpadEnded)
        XCTAssertTrue(endSwipeLeft.triggered.isEmpty)

        // 开启弧滑菜单时，纯横向滑动仍优先进入触控板，不会被判成弧滑
        tracker.arcFanEnabled = true
        _ = tracker.begin(id: "swipeWithFan", at: spaceCenter)
        let fanSwipe = tracker.move(id: "swipeWithFan", to: CGPoint(x: spaceCenter.x + 15, y: spaceCenter.y))
        XCTAssertTrue(fanSwipe.trackpadActivated)
        XCTAssertNil(fanSwipe.arcFanActivatedSide)
        _ = tracker.end(id: "swipeWithFan")
        tracker.arcFanEnabled = false

        _ = tracker.begin(id: "drift", at: spaceCenter)
        let drifted = tracker.move(id: "drift", to: CGPoint(x: spaceCenter.x, y: spaceCenter.y + 20))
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

    func testNineKeyGeometryAndTouchOnPortraitAndIPhoneDuo() {
        // 1) 直板机竖屏九宫格：5 列 × 4 行，右下角回车跨 2 行，无重叠且全部落在 bounds 内
        let portraitBounds = CGRect(x: 0, y: 0, width: 390, height: 216)
        for showsGlobe in [false, true] {
            for isComposing in [false, true] {
                let res = KeyboardGeometry.layoutNineKey(
                    page: .letters,
                    showsGlobe: showsGlobe,
                    isComposing: isComposing,
                    in: portraitBounds
                )
                XCTAssertEqual(res.specs.count, res.frames.count)
                XCTAssertGreaterThan(res.sideRailFrame.width, 40)
                XCTAssertGreaterThan(res.sideRailFrame.height, 120)
                XCTAssertTrue(portraitBounds.contains(res.sideRailFrame))

                // 3×3 九宫格含 1 个分词/@# 键 + 8 个数字字母键 (2–9)
                let t9Keys = res.specs.filter {
                    if case .t9Key = $0.action { return true }
                    return false
                }
                XCTAssertEqual(t9Keys.count, 8)
                XCTAssertEqual(res.specs.filter { $0.action == .t9Separator }.count, 1)
                XCTAssertEqual(res.specs.filter { $0.action == .t9Clear }.count, isComposing ? 1 : 0)
                XCTAssertEqual(res.specs.filter { $0.action == .literal("\n") }.count, isComposing ? 0 : 1)
                XCTAssertEqual(res.specs.filter { $0.action == .globe }.count, showsGlobe ? 1 : 0)

                // 右下角回车键高度应接近 2 倍普通键高
                let returnIdx = res.specs.firstIndex { $0.action == .returnKey }!
                let backIdx = res.specs.firstIndex { $0.action == .backspace }!
                XCTAssertGreaterThan(res.frames[returnIdx].frame.height, res.frames[backIdx].frame.height * 1.8)

                // 所有按键互不重叠且不与左侧竖栏重叠
                for i in 0..<res.frames.count {
                    XCTAssertTrue(portraitBounds.insetBy(dx: -0.5, dy: -0.5).contains(res.frames[i].frame))
                    XCTAssertFalse(res.frames[i].frame.intersects(res.sideRailFrame))
                    for j in (i + 1)..<res.frames.count {
                        XCTAssertFalse(res.frames[i].frame.intersects(res.frames[j].frame))
                    }
                }
            }
        }

        // 2) 九宫格触摸状态机：点击 ABC 触发 .t9Key("2", "ABC")，上划 ABC 触发数字 .literal("2")，多指连打不吞键
        let layoutRes = KeyboardGeometry.layoutNineKey(page: .letters, showsGlobe: false, isComposing: false, in: portraitBounds)
        var tracker = KeyboardTouchTracker(specs: layoutRes.specs, frames: layoutRes.frames)
        let abcIdx = layoutRes.specs.firstIndex { $0.action == .t9Key(digit: "2", letters: "ABC") }!
        let defIdx = layoutRes.specs.firstIndex { $0.action == .t9Key(digit: "3", letters: "DEF") }!
        let abcCenter = CGPoint(x: layoutRes.frames[abcIdx].frame.midX, y: layoutRes.frames[abcIdx].frame.midY)
        let defCenter = CGPoint(x: layoutRes.frames[defIdx].frame.midX, y: layoutRes.frames[defIdx].frame.midY)

        _ = tracker.begin(id: 1, at: abcCenter)
        XCTAssertEqual(tracker.end(id: 1).triggered, [.t9Key(digit: "2", letters: "ABC")])

        _ = tracker.begin(id: 2, at: abcCenter)
        let swiped = tracker.move(id: 2, to: CGPoint(x: abcCenter.x, y: abcCenter.y - 26))
        XCTAssertEqual(swiped.preview?.action, .literal("2"))
        XCTAssertEqual(tracker.end(id: 2).triggered, [.literal("2")])

        // 多指连打：第一指按住 ABC，第二指按下 DEF → 立即先提交 ABC
        _ = tracker.begin(id: 3, at: abcCenter)
        let second = tracker.begin(id: 4, at: defCenter)
        XCTAssertEqual(second.triggered, [.t9Key(digit: "2", letters: "ABC")])
        XCTAssertEqual(tracker.end(id: 4).triggered, [.t9Key(digit: "3", letters: "DEF")])
        _ = tracker.end(id: 3)

        // 3) 九宫格数字小键盘（123）含 0–9 十个数字与小数点
        let numRes = KeyboardGeometry.layoutNineKey(page: .numbers, showsGlobe: true, isComposing: false, in: portraitBounds)
        for d in ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "."] {
            XCTAssertTrue(numRes.specs.contains { $0.action == .literal(d) }, "数字小键盘缺少 \(d)")
        }

        // 4) iPhone Duo 展开态双区九宫格（书本态 951pt / 旋转态 669pt × 右手/左手镜像，均严格避开几何中线）
        for width in [CGFloat(951), CGFloat(669)] {
            let duoBounds = CGRect(x: 0, y: 0, width: width, height: 208)
            let midX = duoBounds.midX
            let rightHand = KeyboardGeometry.layoutUnfoldedNineKey(in: duoBounds, rightHanded: true)
            XCTAssertLessThan(rightHand.candidatePanelFrame.maxX, rightHand.keypadFrame.minX)
            XCTAssertLessThanOrEqual(rightHand.keypadFrame.width, 460)
            XCTAssertGreaterThanOrEqual(rightHand.candidatePanelFrame.width, 240)
            XCTAssertGreaterThan(rightHand.keypadFrame.minX, midX, "右手九宫格在 \(width)pt 下不应越过几何中线")
            XCTAssertLessThan(rightHand.candidatePanelFrame.maxX, midX)

            let leftHand = KeyboardGeometry.layoutUnfoldedNineKey(in: duoBounds, rightHanded: false)
            XCTAssertLessThan(leftHand.keypadFrame.maxX, leftHand.candidatePanelFrame.minX)
            XCTAssertEqual(leftHand.keypadFrame.width, rightHand.keypadFrame.width, accuracy: 0.5)
            XCTAssertLessThan(leftHand.keypadFrame.maxX, midX, "左手九宫格在 \(width)pt 下不应越过几何中线")
            XCTAssertGreaterThan(leftHand.candidatePanelFrame.minX, midX)
        }

        // 5) 上划后滑回取消上划：九宫格无普通键放大气泡，滑回必须明确 hidePreview
        _ = tracker.begin(id: 5, at: abcCenter)
        XCTAssertEqual(tracker.move(id: 5, to: CGPoint(x: abcCenter.x, y: abcCenter.y - 26)).preview?.action, .literal("2"))
        let cancelledSwipe = tracker.move(id: 5, to: abcCenter)
        XCTAssertNil(cancelledSwipe.preview)
        XCTAssertTrue(cancelledSwipe.hidePreview, "九宫格上划滑回时必须隐藏数字气泡")
        XCTAssertEqual(tracker.end(id: 5).triggered, [.t9Key(digit: "2", letters: "ABC")])
    }

    /// 在快捷设置面板当前分类的可见视图树里找一颗磁贴
    private func quickSettingsTile(_ label: String, in panel: QuickSettingsPanelView) -> UIControl? {
        func search(_ view: UIView) -> UIControl? {
            for sub in view.subviews where !sub.isHidden {
                if let tile = sub as? UIControl, tile.accessibilityLabel == label { return tile }
                if let found = search(sub) { return found }
            }
            return nil
        }
        return search(panel)
    }

    /// 快捷设置「输入方案」磁贴必须进九宫格选择页，而不是在两种方案之间轮换：
    /// 自签名安装没有 App Group 权限、主 App 的设置键盘读不到，键盘内这里是唯一能选全部双拼方案的地方。
    func testQuickSettingsInputSchemeSubpageSelectsAnyScheme() {
        final class SchemeSpy: QuickSettingsPanelDelegate {
            var picked: [IMESettings.ShuangpinScheme] = []
            func quickSettingsPanel(_ panel: QuickSettingsPanelView,
                                    didSelectShuangpin scheme: IMESettings.ShuangpinScheme) {
                picked.append(scheme)
            }
        }

        let panel = QuickSettingsPanelView(frame: CGRect(x: 0, y: 0, width: 390, height: 216))
        var state = QuickSettingsPanelView.State()
        state.settings.shuangpin = .none
        panel.apply(state)
        panel.layoutIfNeeded()
        let spy = SchemeSpy()
        panel.delegate = spy

        // 点磁贴 → 进选择页
        guard let tile = quickSettingsTile(IMESettings.ShuangpinScheme.none.title, in: panel) else {
            return XCTFail("快捷设置面板缺少输入方案磁贴")
        }
        tile.sendActions(for: .touchUpInside)
        panel.layoutIfNeeded()

        // 九格齐全（全拼 + 八种双拼）
        for scheme in IMESettings.ShuangpinScheme.pickerOrder {
            XCTAssertNotNil(quickSettingsTile(scheme.title, in: panel), "输入方案选择页缺少 \(scheme.title)")
        }

        // 点一格里没有的方案，必须回调该方案
        guard let gb = quickSettingsTile(IMESettings.ShuangpinScheme.gb.title, in: panel) else {
            return XCTFail("输入方案选择页缺少国标双拼")
        }
        gb.sendActions(for: .touchUpInside)
        XCTAssertEqual(spy.picked, [.gb])

        // 再点当前已选中的方案不重复回调（避免每次都重置组合）
        gb.sendActions(for: .touchUpInside)
        XCTAssertEqual(spy.picked, [.gb])
    }

    func testQuickSettingsPanelAndUnfoldedNineKeyRootViewLayout() {
        // 1) 快捷设置面板改为顶部分类胶囊 + 单页网格：切到对应分类后关键磁贴都能找到且点击回调正确
        for (size, isUnfolded, layoutMode) in [
            (CGSize(width: 390, height: 216), false, IMESettings.KeyboardLayoutMode.qwerty),
            (CGSize(width: 390, height: 216), false, IMESettings.KeyboardLayoutMode.nineKey),
            (CGSize(width: 951, height: 208), true, IMESettings.KeyboardLayoutMode.qwerty),
            (CGSize(width: 951, height: 208), true, IMESettings.KeyboardLayoutMode.nineKey),
            (CGSize(width: 669, height: 208), true, IMESettings.KeyboardLayoutMode.nineKey),
        ] {
            let panel = QuickSettingsPanelView(frame: CGRect(origin: .zero, size: size))
            var state = QuickSettingsPanelView.State()
            state.isUnfolded = isUnfolded
            state.settings.keyboardLayout = layoutMode
            state.settings.nineKeyRightHanded = true
            panel.apply(state)
            panel.layoutIfNeeded()

            // 默认「常用」分类含候选设置，切到「数据」「键盘」「候选」核对关键项
            XCTAssertNotNil(quickSettingsTile("候选设置", in: panel))
            panel.selectCategory(.data)
            panel.layoutIfNeeded()
            XCTAssertNotNil(quickSettingsTile("打开 App", in: panel))
            panel.selectCategory(.keyboard)
            panel.layoutIfNeeded()
            XCTAssertNotNil(quickSettingsTile(layoutMode.title, in: panel))
            panel.selectCategory(.candidate)
            panel.layoutIfNeeded()
            XCTAssertNotNil(quickSettingsTile("候选表情", in: panel))
            // 候选分类里的两个动态/排序开关：时间日期动态候选、词组第一页预留单字（默认关）
            XCTAssertNotNil(quickSettingsTile("时间日期", in: panel))
            XCTAssertNotNil(quickSettingsTile("单字提前", in: panel))
            XCTAssertNotNil(quickSettingsTile("快速重排", in: panel))

            if let typoTile = quickSettingsTile("拼写纠错", in: panel) {
                final class SpyDelegate: QuickSettingsPanelDelegate {
                    var toggled: [QuickSettingsToggle] = []
                    func quickSettingsPanel(_ panel: QuickSettingsPanelView, didSelectAIMode mode: IMESettings.AIMode) {}
                    func quickSettingsPanel(_ panel: QuickSettingsPanelView, didSelectKeyboardLayout layout: IMESettings.KeyboardLayoutMode) {}
                    func quickSettingsPanel(_ panel: QuickSettingsPanelView, didToggle item: QuickSettingsToggle) { toggled.append(item) }
                    func quickSettingsPanelDidTapOpenApp(_ panel: QuickSettingsPanelView) {}
                    func quickSettingsPanel(_ panel: QuickSettingsPanelView,
                                            didSelectShuangpin scheme: IMESettings.ShuangpinScheme) {}
                    func quickSettingsPanelDidTapClearMemory(_ panel: QuickSettingsPanelView) {}
                    func quickSettingsPanelDidTouchDownLink(_ panel: QuickSettingsPanelView) {}
                }
                let spy = SpyDelegate()
                panel.delegate = spy
                typoTile.sendActions(for: .touchUpInside)
                XCTAssertEqual(spy.toggled, [.typoCorrection])
            } else {
                XCTFail("快捷设置面板「候选」分类缺少拼写纠错磁贴")
            }
        }

        // 2) KeyboardRootView 在 iPhone Duo 展开态九宫格下的双区排布与左右手镜像
        let root = KeyboardRootView(frame: CGRect(x: 0, y: 0, width: 951, height: 258))
        root.unfolded = true
        root.unfoldedNineKey = true
        root.nineKeyRightHanded = true
        root.isComposing = false
        root.layoutIfNeeded()

        let panel = try? XCTUnwrap(root.t9CandidatePanelIfLoaded)
        XCTAssertNotNil(panel)
        if let panel {
            XCTAssertFalse(panel.isHidden)
            XCTAssertLessThan(panel.frame.maxX, root.keyboard.frame.minX)
            XCTAssertEqual(panel.frame.height, root.keyboard.frame.height - 6, accuracy: 0.5)
        }

        // 校验左侧竖栏内置滚动容器允许在按钮上拖拽滚动（防止标点/音节列表被 UIButton 吃掉拖拽手势）
        let rail = T9SideRailView(frame: CGRect(x: 0, y: 0, width: 56, height: 156))
        rail.apply(.punctuation(T9SideRailView.chinesePunctuation), landscape: false)
        rail.layoutIfNeeded()
        if let scroll = rail.subviews.first(where: { $0 is UIScrollView }) as? UIScrollView {
            XCTAssertTrue(scroll.touchesShouldCancel(in: UIButton()), "在标点/音节按钮上纵向滑动应能平滑滚动列表")
        } else {
            XCTFail("T9SideRailView 应包含滚动容器")
        }

        // 切到左手模式（按键区在左、候选面板在右）
        root.nineKeyRightHanded = false
        root.layoutIfNeeded()
        if let panel = root.t9CandidatePanelIfLoaded {
            XCTAssertLessThan(root.keyboard.frame.maxX, panel.frame.minX)
        }

        // 组合态隐藏单行 CandidateBar，顶栏完整让给拼音音节条
        root.isComposing = true
        root.layoutIfNeeded()
        XCTAssertEqual(root.stripIfLoaded?.frame.height, KeyboardRootView.topHeight(landscape: false))
        XCTAssertTrue(root.barIfLoaded?.isHidden ?? true)
    }

    /// P1 · 02 端到端集成回归：空闲起手双指重叠连打经由真实 `KeyboardView` + `InputController` + 同步 `apply(isComposing: true)` 刷新，
    /// 绝不吞掉第二键（覆盖两种松手顺序、连续快速输入 `64426` 与上划输入数字）。
    func testNineKeyIdleStartTwoFingerRolloverThroughRenderLoop() {
        final class Bridge: KeyboardViewDelegate {
            let controller: InputController
            let keyboardView: KeyboardView
            init(controller: InputController, keyboardView: KeyboardView) {
                self.controller = controller
                self.keyboardView = keyboardView
            }
            func keyboardView(_ keyboardView: KeyboardView, didTrigger action: KeyAction) {
                switch action {
                case .t9Key(let d, _): controller.typeT9Key(d)
                case .literal(let s): controller.typeLiteral(s)
                default: break
                }
            }
            func keyboardViewDidTouchDownKey(_ keyboardView: KeyboardView) {}
        }

        let engine = RecordingEngine()
        let output = RecordingTextOutput()
        let controller = InputController(makeEngine: { engine })
        controller.output = output
        var settings = IMESettings()
        settings.keyboardLayout = .nineKey
        controller.apply(settings)

        let bounds = CGRect(x: 0, y: 0, width: 390, height: 216)
        let keyboardView = KeyboardView(frame: bounds)
        let bridge = Bridge(controller: controller, keyboardView: keyboardView)
        keyboardView.delegate = bridge

        let syncView: () -> Void = {
            var cfg = KeyboardView.Config()
            cfg.page = .letters
            cfg.chineseMode = controller.isChineseMode
            cfg.nineKey = controller.isT9ModeActive
            cfg.isComposing = controller.isComposing
            cfg.t9SideRailMode = .punctuation(T9SideRailView.chinesePunctuation)
            keyboardView.apply(cfg)
            keyboardView.layoutIfNeeded()
        }
        controller.onChange = syncView
        syncView()

        let layout = KeyboardGeometry.layoutNineKey(page: .letters, showsGlobe: false, isComposing: false, in: bounds)
        func center(of digit: Character) -> CGPoint {
            let idx = layout.specs.firstIndex {
                if case .t9Key(let d, _) = $0.action { return d == digit }
                return false
            }!
            return CGPoint(x: layout.frames[idx].frame.midX, y: layout.frames[idx].frame.midY)
        }

        // 1) 空闲起手双指重叠（先松第一指 6，再松第二指 4）
        keyboardView.dispatchTouchBegin(id: "f1", at: center(of: "6"))
        keyboardView.dispatchTouchBegin(id: "f2", at: center(of: "4"))
        XCTAssertTrue(controller.isComposing, "第二指按下应已触发第一指 6 并进入组合态刷新")
        keyboardView.dispatchTouchEnd(id: "f1")
        keyboardView.dispatchTouchEnd(id: "f2")
        XCTAssertEqual(engine.buffer, "64", "首次刷新绝不能取消第二指 4 的在途触摸")

        // 2) 空闲起手双指重叠（反向松手：先松第二指 4，再松第一指 6）
        controller.resetComposition()
        keyboardView.dispatchTouchBegin(id: "g1", at: center(of: "6"))
        keyboardView.dispatchTouchBegin(id: "g2", at: center(of: "4"))
        keyboardView.dispatchTouchEnd(id: "g2")
        keyboardView.dispatchTouchEnd(id: "g1")
        XCTAssertEqual(engine.buffer, "64")

        // 3) 连续快速 5 键重叠连打 64426
        controller.resetComposition()
        let seq: [Character] = ["6", "4", "4", "2", "6"]
        for (i, d) in seq.enumerated() {
            keyboardView.dispatchTouchBegin(id: "s\(i)", at: center(of: d))
            if i > 0 {
                keyboardView.dispatchTouchEnd(id: "s\(i - 1)")
            }
        }
        keyboardView.dispatchTouchEnd(id: "s\(seq.count - 1)")
        XCTAssertEqual(engine.buffer, "64426")

        // 4) 空闲上划数字 2 正常直出 "2"
        controller.resetComposition()
        let p2 = center(of: "2")
        keyboardView.dispatchTouchBegin(id: "up2", at: p2)
        keyboardView.dispatchTouchMove(id: "up2", to: CGPoint(x: p2.x, y: p2.y - 26))
        keyboardView.dispatchTouchEnd(id: "up2")
        XCTAssertEqual(output.hostText, "2")
    }

    /// G 回归：iPhone Duo 展开态九宫格在对称及非对称安全区（如单侧 32pt/44pt 刘海/灵动岛）下，
    /// 不论左手还是右手模式，键区与候选面板均严格不越过屏幕几何中线 `bounds.midX`。
    func testUnfoldedNineKeyRespectsGeometricCenterWithAsymmetricSafeAreas() {
        let widths: [CGFloat] = [669, 951]
        let safePairs: [(CGFloat, CGFloat)] = [(0, 0), (32, 0), (0, 32), (44, 0), (0, 44)]
        for width in widths {
            let bounds = CGRect(x: 0, y: 0, width: width, height: 258)
            for (leftSafe, rightSafe) in safePairs {
                for rightHanded in [true, false] {
                    let frames = KeyboardGeometry.layoutUnfoldedNineKey(
                        in: bounds,
                        rightHanded: rightHanded,
                        leftSafeInset: leftSafe,
                        rightSafeInset: rightSafe
                    )
                    XCTAssertGreaterThan(frames.keypadFrame.width, 0)
                    XCTAssertGreaterThan(frames.candidatePanelFrame.width, 0)
                    if rightHanded {
                        XCTAssertGreaterThanOrEqual(
                            frames.keypadFrame.minX,
                            bounds.midX,
                            "w=\(width) safe=(\(leftSafe),\(rightSafe)) rightHanded 键区越过中线: \(frames.keypadFrame)"
                        )
                        XCTAssertLessThanOrEqual(
                            frames.candidatePanelFrame.maxX,
                            bounds.midX,
                            "w=\(width) safe=(\(leftSafe),\(rightSafe)) rightHanded 候选面板越过中线: \(frames.candidatePanelFrame)"
                        )
                        XCTAssertEqual(frames.keypadFrame.minX - frames.candidatePanelFrame.maxX, 10, accuracy: 0.5)
                        XCTAssertLessThanOrEqual(frames.keypadFrame.maxX, bounds.maxX - rightSafe - 8 + 0.5)
                        XCTAssertGreaterThanOrEqual(frames.candidatePanelFrame.minX, bounds.minX + leftSafe + 8 - 0.5)
                    } else {
                        XCTAssertLessThanOrEqual(
                            frames.keypadFrame.maxX,
                            bounds.midX,
                            "w=\(width) safe=(\(leftSafe),\(rightSafe)) leftHanded 键区越过中线: \(frames.keypadFrame)"
                        )
                        XCTAssertGreaterThanOrEqual(
                            frames.candidatePanelFrame.minX,
                            bounds.midX,
                            "w=\(width) safe=(\(leftSafe),\(rightSafe)) leftHanded 候选面板越过中线: \(frames.candidatePanelFrame)"
                        )
                        XCTAssertEqual(frames.candidatePanelFrame.minX - frames.keypadFrame.maxX, 10, accuracy: 0.5)
                        XCTAssertGreaterThanOrEqual(frames.keypadFrame.minX, bounds.minX + leftSafe + 8 - 0.5)
                        XCTAssertLessThanOrEqual(frames.candidatePanelFrame.maxX, bounds.maxX - rightSafe - 8 + 0.5)
                    }
                }
            }
        }
    }

    func testIdleToolbarPortraitPredictionsAndQuickSettingsIdleTile() {
        let toolbar = IdleToolbarView(frame: CGRect(x: 0, y: 0, width: 390, height: 50))
        toolbar.setStatus("中文 · AI 选词")
        toolbar.layoutIfNeeded()

        var picked: [String] = []
        toolbar.onSelectIdlePrediction = { picked.append($0) }
        toolbar.setIdlePredictions(["攻势", "权利", "记忆"])
        toolbar.layoutIfNeeded()

        let scroll = toolbar.subviews.first { $0.accessibilityIdentifier == "idlePredictionScroll" } as? UIScrollView
        XCTAssertNotNil(scroll)
        XCTAssertEqual(scroll?.isHidden, false)
        let firstBtn = scroll?.subviews.first { $0.accessibilityIdentifier == "idlePrediction-0" } as? UIButton
        XCTAssertEqual(firstBtn?.accessibilityLabel, "攻势")
        firstBtn?.sendActions(for: .touchUpInside)
        XCTAssertEqual(picked, ["攻势"])

        // 展开快捷设置面板时隐藏联想条；关闭后恢复
        toolbar.setPanelOpen(true)
        XCTAssertEqual(scroll?.isHidden, true)
        toolbar.setPanelOpen(false)
        XCTAssertEqual(scroll?.isHidden, false)

        // 清空联想后恢复状态文字
        toolbar.setIdlePredictions([])
        XCTAssertEqual(scroll?.isHidden, true)

        // 快捷设置面板「常用」分类里「空闲联想」磁贴始终存在，展开九宫格下压暗（左侧已常驻联想面板）
        let portraitPanel = QuickSettingsPanelView(frame: CGRect(x: 0, y: 0, width: 390, height: 216))
        var portraitState = QuickSettingsPanelView.State()
        portraitState.isUnfolded = false
        portraitState.settings.portraitIdleNextWordBar = false
        portraitPanel.apply(portraitState)
        portraitPanel.layoutIfNeeded()
        let idleTile = quickSettingsTile("空闲联想", in: portraitPanel)
        XCTAssertNotNil(idleTile)
        XCTAssertEqual(idleTile?.accessibilityValue, "已关闭")
        XCTAssertEqual(idleTile?.alpha, 1)

        let unfoldedT9Panel = QuickSettingsPanelView(frame: CGRect(x: 0, y: 0, width: 951, height: 208))
        var unfoldedT9State = QuickSettingsPanelView.State()
        unfoldedT9State.isUnfolded = true
        unfoldedT9State.settings.keyboardLayout = .nineKey
        unfoldedT9Panel.apply(unfoldedT9State)
        unfoldedT9Panel.layoutIfNeeded()
        let dimmedIdleTile = quickSettingsTile("空闲联想", in: unfoldedT9Panel)
        XCTAssertNotNil(dimmedIdleTile)
        XCTAssertEqual(dimmedIdleTile?.alpha, 0.5)
    }

    /// 工具栏左上角的「粘贴」键：默认不出现（剪贴板有内容时由控制器打开），
    /// 出现时靠左对齐在齿轮右边，点一下只报一次粘贴动作，展开快捷设置面板时一起藏掉。
    func testIdleToolbarPasteButtonSitsLeftAndReportsTap() {
        let toolbar = IdleToolbarView(frame: CGRect(x: 0, y: 0, width: 390, height: 50))
        toolbar.horizontalInset = 8
        toolbar.setStatus("中文 · AI 选词")
        toolbar.layoutIfNeeded()

        guard let paste = toolbar.subviews.first(where: { $0.accessibilityIdentifier == "toolbarPaste" }) as? UIButton else {
            return XCTFail("工具栏里没有粘贴键")
        }
        XCTAssertTrue(paste.isHidden, "剪贴板没内容时不该占位置")
        XCTAssertEqual(paste.accessibilityLabel, "粘贴")

        var pastes = 0
        toolbar.onPasteFromClipboard = { pastes += 1 }
        toolbar.setPasteControl(visible: true)
        toolbar.layoutIfNeeded()

        XCTAssertFalse(paste.isHidden)
        XCTAssertEqual(paste.frame.height, toolbar.bounds.height, accuracy: 0.5)
        // 靠左对齐：紧挨着左上角齿轮，且整颗键都在左半屏
        XCTAssertGreaterThanOrEqual(paste.frame.minX, 8)
        XCTAssertLessThan(paste.frame.minX, toolbar.bounds.midX)
        XCTAssertEqual(paste.frame.width, 42, accuracy: 0.5)

        paste.sendActions(for: .touchUpInside)
        XCTAssertEqual(pastes, 1)

        // 展开快捷设置面板：粘贴键和其他工具键一起藏掉（返回箭头才是唯一的左键）
        toolbar.setPanelOpen(true)
        XCTAssertTrue(paste.isHidden)
        toolbar.setPanelOpen(false)
        XCTAssertFalse(paste.isHidden)

        // 剪贴板被清空 / 读不到时收回
        toolbar.setPasteControl(visible: false)
        XCTAssertTrue(paste.isHidden)
    }

    func testIdleToolbarPasteButtonLeavesStatusAndPredictionsRoom() {
        let toolbar = IdleToolbarView(frame: CGRect(x: 0, y: 0, width: 390, height: 50))
        toolbar.setStatus("中文 · AI 选词")
        toolbar.setPasteControl(visible: true)
        toolbar.setIdlePredictions(["攻势", "权利"])
        toolbar.layoutIfNeeded()

        guard let paste = toolbar.subviews.first(where: { $0.accessibilityIdentifier == "toolbarPaste" }),
              let scroll = toolbar.subviews.first(where: { $0.accessibilityIdentifier == "idlePredictionScroll" })
        else {
            return XCTFail("工具栏里没有粘贴键或联想条")
        }
        XCTAssertFalse(scroll.isHidden)
        XCTAssertGreaterThanOrEqual(
            scroll.frame.minX, paste.frame.maxX,
            "联想条不能压在粘贴键上：paste=\(paste.frame) scroll=\(scroll.frame)")
    }

    func testIdleToolbarCompactFitsAllVisibleControlsInCenterColumn() {
        let width: CGFloat = 230
        let toolbar = IdleToolbarView(frame: CGRect(x: 0, y: 0, width: width, height: 40))
        toolbar.compact = true
        toolbar.setPasteControl(visible: true)
        toolbar.setClipboardControl(visible: true, active: false)
        toolbar.setPhraseControl(visible: true, active: false)
        toolbar.setVoiceControl(visible: true, active: false)
        toolbar.setSplitControl(visible: true, isSplit: true)
        toolbar.layoutIfNeeded()

        let buttons = toolbar.subviews.compactMap { $0 as? UIButton }.filter { !$0.isHidden }
        XCTAssertGreaterThanOrEqual(buttons.count, 6)
        let sorted = buttons.sorted { $0.frame.minX < $1.frame.minX }
        for button in sorted {
            XCTAssertGreaterThanOrEqual(button.frame.minX, -0.01)
            XCTAssertLessThanOrEqual(button.frame.maxX, width + 0.01)
            XCTAssertGreaterThanOrEqual(button.frame.width, 28)
        }
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            XCTAssertLessThanOrEqual(a.frame.maxX, b.frame.minX + 0.01,
                                     "紧凑工具栏按钮不应重叠：\(a.frame) / \(b.frame)")
        }

        // 中间列变宽后：设置/粘贴贴左、收起等贴右，与竖屏工具栏对齐，不再整组居中
        toolbar.frame = CGRect(x: 0, y: 0, width: 320, height: 40)
        toolbar.setNeedsLayout()
        toolbar.layoutIfNeeded()
        let wide = toolbar.subviews.compactMap { $0 as? UIButton }
            .filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(wide.first?.frame.minX ?? -1, 4, accuracy: 0.01,
                       "最左按钮应贴左侧 4pt 边距")
        XCTAssertEqual(wide.last?.frame.maxX ?? -1, 320, accuracy: 0.01,
                       "最右收起按钮应贴右侧")
    }

    /// 删除键下滑必须一路报到撤销入口，且一次手势只撤销一次；右滑途中下沉不能被误判成撤销。
    func testBackspaceSwipeDownRequestsUndoOnceThroughRenderLoop() {
        final class Bridge: KeyboardViewDelegate {
            var undoCount = 0
            var clearCount = 0
            var deleted = 0
            var touchDownCount = 0
            func keyboardViewDidRequestUndoAll(_ keyboardView: KeyboardView) { undoCount += 1 }
            func keyboardViewDidRequestClearAll(_ keyboardView: KeyboardView) { clearCount += 1 }
            func keyboardView(_ keyboardView: KeyboardView, didSlideDelete steps: Int) {
                if steps < 0 { deleted += -steps }
            }
            func keyboardView(_ keyboardView: KeyboardView, didTrigger action: KeyAction) {}
            func keyboardViewDidTouchDownKey(_ keyboardView: KeyboardView) { touchDownCount += 1 }
        }

        let bounds = CGRect(x: 0, y: 0, width: 402, height: 216)
        let rows = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: false)
        var metrics = KeyboardGeometry.Metrics.portrait
        metrics.rowGap = max(4, (bounds.height / CGFloat(rows.count) * 0.2).rounded())
        let frames = KeyboardGeometry.layout(rows: rows, in: bounds, metrics: metrics)
        let specs = rows.flatMap { $0 }
        let backIdx = specs.firstIndex { $0.action == .backspace }!
        let start = CGPoint(x: frames[backIdx].frame.midX, y: frames[backIdx].frame.midY)

        let keyboardView = KeyboardView(frame: bounds)
        let bridge = Bridge()
        keyboardView.delegate = bridge
        var cfg = KeyboardView.Config()
        cfg.page = .letters
        keyboardView.apply(cfg)
        keyboardView.layoutIfNeeded()

        // 下滑撤销：只触发一次，后续继续下滑 / 抬手都不再重复
        keyboardView.dispatchTouchBegin(id: "undo", at: start)
        keyboardView.dispatchTouchMove(id: "undo", to: CGPoint(x: start.x, y: start.y + 60))
        XCTAssertEqual(bridge.undoCount, 1)
        keyboardView.dispatchTouchMove(id: "undo", to: CGPoint(x: start.x, y: start.y + 90))
        keyboardView.dispatchTouchEnd(id: "undo")
        XCTAssertEqual(bridge.undoCount, 1, "一次手势只撤销一整批")

        // 横滑删除途中手指在键帽里往下漂：保持横向删除，不误触发撤销
        keyboardView.dispatchTouchBegin(id: "slide", at: start)
        keyboardView.dispatchTouchMove(id: "slide", to: CGPoint(x: start.x - 30, y: start.y))
        keyboardView.dispatchTouchMove(id: "slide", to: CGPoint(x: start.x - 40, y: start.y + 12))
        keyboardView.dispatchTouchEnd(id: "slide")
        XCTAssertEqual(bridge.undoCount, 1, "键帽里的小幅下沉不能被当成下滑撤销")

        // 斜着往下滑（真机手指不可能只走一个轴）：不能被横向滑动删除抢先，
        // 越过键帽底边后要撤销整批 —— 否则「想撤销」反而删掉一串字，且竖向被永久锁死
        let deletedBeforeDiag = bridge.deleted
        keyboardView.dispatchTouchBegin(id: "diag", at: start)
        keyboardView.dispatchTouchMove(id: "diag", to: CGPoint(x: start.x - 14, y: start.y + 11))
        XCTAssertEqual(bridge.deleted, deletedBeforeDiag, "斜向下滑在竖向判向前不该进入横向滑动删除")
        XCTAssertEqual(bridge.undoCount, 1)
        keyboardView.dispatchTouchMove(id: "diag", to: CGPoint(x: start.x - 16, y: start.y + 45))
        XCTAssertEqual(bridge.undoCount, 2, "斜向下滑越过键帽底边应触发撤销")
        keyboardView.dispatchTouchEnd(id: "diag")

        // 方向锁定：左滑删除开始后，本次触摸只认横向。真机左滑必然带十几点下沉，
        // 旧实现允许「左滑途中顺势下滑撤销」并拿累计 dy 比每帧 dx，指尖越过键帽底边就翻成撤销
        // —— 用户报的「左滑歪一点就变成下滑撤销」。
        let deletedBeforeSlideLock = bridge.deleted
        keyboardView.dispatchTouchBegin(id: "slideLock", at: start)
        keyboardView.dispatchTouchMove(id: "slideLock", to: CGPoint(x: start.x - 30, y: start.y + 4))
        XCTAssertGreaterThan(bridge.deleted, deletedBeforeSlideLock, "左滑先删字")
        XCTAssertEqual(bridge.undoCount, 2, "只横滑还不能撤销")
        let deletedAfterSlideLock = bridge.deleted
        keyboardView.dispatchTouchMove(id: "slideLock", to: CGPoint(x: start.x - 32, y: start.y + 60))
        XCTAssertEqual(bridge.undoCount, 2, "横向已锁定，左滑途中往下带不能再翻成撤销")
        XCTAssertEqual(bridge.deleted, deletedAfterSlideLock, "锁定横向后纵向位移不该产生删除 / 还原")
        keyboardView.dispatchTouchEnd(id: "slideLock")

        // 反向同理：右滑还原途中往上带不能被抢成「上滑清空」
        keyboardView.dispatchTouchBegin(id: "restoreLock", at: start)
        keyboardView.dispatchTouchMove(id: "restoreLock", to: CGPoint(x: start.x - 40, y: start.y))
        keyboardView.dispatchTouchMove(id: "restoreLock", to: CGPoint(x: start.x + 20, y: start.y))
        XCTAssertEqual(bridge.clearCount, 0, "只横滑不能清空")
        keyboardView.dispatchTouchMove(id: "restoreLock", to: CGPoint(x: start.x + 22, y: start.y - 60))
        XCTAssertEqual(bridge.clearCount, 0, "横向已锁定，右滑还原途中往上带不能被判成清空")
        XCTAssertEqual(bridge.undoCount, 2)
        keyboardView.dispatchTouchEnd(id: "restoreLock")
        XCTAssertEqual(bridge.touchDownCount, 0,
                       "删除键不能触发通用按键盘侧身小跑，否则点按/滑动时会闪一下走路画面")
    }

    /// 字母键下滑：指尖跨过键帽底边时不能被「换键」抢走（否则变成下一行键的字母）。
    /// 没配下滑动作的键，向下滑仍然是换键。
    func testLetterSwipeDownIsNotStolenByRowSwitch() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 216)
        let rows = KeyboardLayout.rows(for: .letters, chineseMode: true, showsGlobe: false)
        var metrics = KeyboardGeometry.Metrics.portrait
        metrics.rowGap = max(4, (bounds.height / CGFloat(rows.count) * 0.2).rounded())
        let frames = KeyboardGeometry.layout(rows: rows, in: bounds, metrics: metrics)
        var specs = rows.flatMap { $0 }
        let sIndex = specs.firstIndex { $0.action == .letter("s") }!
        specs[sIndex] = specs[sIndex].withSwipes(up: specs[sIndex].swipeUpAction, down: .literal("哈"))
        var tracker = KeyboardTouchTracker(specs: specs, frames: frames)

        let s = CGPoint(x: frames[sIndex].frame.midX, y: frames[sIndex].frame.midY)
        _ = tracker.begin(id: 1, at: s)
        // 逐帧往下走：第一帧只走 6pt，远不到半个键高，就已被换键逻辑判到下一行
        var sawDownPreview = false
        var step: CGFloat = 6
        while step <= frames[sIndex].frame.height + 12 {
            let out = tracker.move(id: 1, to: CGPoint(x: s.x, y: s.y + step))
            if out.preview?.action == .literal("哈") { sawDownPreview = true }
            step += 6
        }
        XCTAssertTrue(sawDownPreview, "指尖出了键帽底边就该判成下滑，先出下滑气泡")
        XCTAssertEqual(tracker.end(id: 1).triggered, [.literal("哈")], "下滑松手要提交下滑动作，不能吐出下一行字母")
    }
}
