import XCTest
import UIKit

/// 单手打字模式：设置默认值 / 容错解码 / 宽度吸附、键盘贴靠几何、根视图收窄布局与拇指托盘、
/// 快捷设置「单手模式」子页面。
final class OneHandModeTests: XCTestCase {
    private func decode(_ json: String) throws -> IMESettings {
        try JSONDecoder().decode(IMESettings.self, from: Data(json.utf8))
    }

    private func findControl(_ label: String, in root: UIView) -> UIControl? {
        func search(_ view: UIView) -> UIControl? {
            for sub in view.subviews where !sub.isHidden {
                if let control = sub as? UIControl, control.accessibilityLabel == label { return control }
                if let found = search(sub) { return found }
            }
            return nil
        }
        return search(root)
    }

    // MARK: - 设置

    func testDefaultsLegacyDecodingAndClamping() throws {
        let defaults = IMESettings()
        XCTAssertEqual(defaults.oneHandMode, .off)
        XCTAssertEqual(defaults.oneHandWidthPercent, 78)

        let legacy = try decode("{}")
        XCTAssertEqual(legacy.oneHandMode, .off)
        XCTAssertEqual(legacy.oneHandWidthPercent, 78)

        let custom = try decode("{\"oneHandMode\":\"right\",\"oneHandWidthPercent\":70}")
        XCTAssertEqual(custom.oneHandMode, .right)
        XCTAssertEqual(custom.oneHandWidthPercent, 70)

        // 越界宽度夹到 65–85，读不懂的枚举 / 类型只回退这一项
        let high = try decode("{\"oneHandMode\":\"left\",\"oneHandWidthPercent\":200}")
        XCTAssertEqual(high.oneHandMode, .left)
        XCTAssertEqual(high.oneHandWidthPercent, IMESettings.oneHandWidthRange.upperBound)
        let low = try decode("{\"oneHandWidthPercent\":3}")
        XCTAssertEqual(low.oneHandWidthPercent, IMESettings.oneHandWidthRange.lowerBound)
        let broken = try decode("{\"oneHandMode\":\"both\",\"oneHandWidthPercent\":\"wide\"}")
        XCTAssertEqual(broken.oneHandMode, .off)
        XCTAssertEqual(broken.oneHandWidthPercent, 78)

        // 往返编码保留字段
        var saved = IMESettings()
        saved.oneHandMode = .left
        saved.oneHandWidthPercent = 65
        let roundTrip = try JSONDecoder().decode(IMESettings.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(roundTrip.oneHandMode, .left)
        XCTAssertEqual(roundTrip.oneHandWidthPercent, 65)
    }

    func testWidthSnappingAndActivationRules() {
        XCTAssertEqual(IMESettings.snappedOneHandWidthPercent(78), 80)
        XCTAssertEqual(IMESettings.snappedOneHandWidthPercent(83), 85)
        XCTAssertEqual(IMESettings.snappedOneHandWidthPercent(70), 70)
        XCTAssertEqual(IMESettings.snappedOneHandWidthPercent(63), 65)
        XCTAssertEqual(IMESettings.snappedOneHandWidthPercent(99), 85)

        var settings = IMESettings()
        // 默认关闭：任何姿态都不启用
        XCTAssertFalse(settings.oneHandActive(unfolded: false, landscape: false, nineKey: false))
        settings.oneHandMode = .right
        XCTAssertTrue(settings.oneHandActive(unfolded: false, landscape: false, nineKey: false))
        // 横屏 / 折叠屏展开 / 九宫格：自动暂时关闭
        XCTAssertFalse(settings.oneHandActive(unfolded: false, landscape: true, nineKey: false))
        XCTAssertFalse(settings.oneHandActive(unfolded: true, landscape: false, nineKey: false))
        XCTAssertFalse(settings.oneHandActive(unfolded: false, landscape: false, nineKey: true))
        // 设置本身保留，回到竖屏全键盘自动恢复
        XCTAssertEqual(settings.oneHandMode, .right)
        XCTAssertEqual(IMESettings.OneHandMode.pickerOrder, [.off, .right, .left])
    }

    // MARK: - 几何

    func testOneHandFrameDocksToThumbSide() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 210)
        let right = KeyboardGeometry.oneHandFrame(in: bounds, rightHanded: true, widthFraction: 0.78)
        XCTAssertEqual(right.width, 304, accuracy: 0.5)
        XCTAssertEqual(right.maxX, bounds.maxX, accuracy: 0.5)
        XCTAssertEqual(right.minX, 86, accuracy: 0.5)
        XCTAssertEqual(right.height, bounds.height)

        let left = KeyboardGeometry.oneHandFrame(in: bounds, rightHanded: false, widthFraction: 0.78)
        XCTAssertEqual(left.minX, 0, accuracy: 0.5)
        XCTAssertEqual(left.width, 304, accuracy: 0.5)

        let narrow = KeyboardGeometry.oneHandFrame(in: bounds, rightHanded: false, widthFraction: 0.65)
        XCTAssertEqual(narrow.width, 254, accuracy: 0.5)

        // 比例限制在 0.3–0.95，空 bounds 返回 zero
        let tiny = KeyboardGeometry.oneHandFrame(in: bounds, rightHanded: true, widthFraction: 0.1)
        XCTAssertEqual(tiny.width, 117, accuracy: 0.5)
        let huge = KeyboardGeometry.oneHandFrame(in: bounds, rightHanded: true, widthFraction: 2)
        XCTAssertFalse(huge.isEmpty)
        XCTAssertEqual(KeyboardGeometry.oneHandFrame(in: .zero, rightHanded: true, widthFraction: 0.78), .zero)
    }

    // MARK: - 根视图布局

    func testRootViewDocksKeyboardAndShowsTrayOnFreeSide() {
        let root = KeyboardRootView(frame: CGRect(x: 0, y: 0, width: 390, height: 266))
        root.setOneHand(mode: .right, widthPercent: 78)
        root.layoutIfNeeded()

        // 右手：键盘缩到 78% 贴右，左侧空出 86pt 给拇指托盘
        XCTAssertEqual(root.keyboard.frame.width, 304, accuracy: 0.5)
        XCTAssertEqual(root.keyboard.frame.minX, 86, accuracy: 0.5)
        guard let tray = root.oneHandTrayIfLoaded else {
            return XCTFail("开启单手模式后应创建拇指托盘")
        }
        XCTAssertFalse(tray.isHidden)
        XCTAssertEqual(tray.frame.minX, 0, accuracy: 0.5)
        XCTAssertEqual(tray.frame.width, 86, accuracy: 0.5)
        XCTAssertEqual(tray.frame.minY, root.keyboard.frame.minY, accuracy: 0.5)
        XCTAssertEqual(tray.frame.maxY, 266, accuracy: 0.5)
        XCTAssertEqual(tray.rightHanded, true)
        XCTAssertEqual(tray.widthPercent, 78)
        XCTAssertEqual(findControl("切换左手", in: tray)?.accessibilityLabel, "切换左手")

        // 左手 65%：键盘贴左变窄到 254pt，托盘镜像到右侧且变宽到 136pt
        root.setOneHand(mode: .left, widthPercent: 65)
        root.layoutIfNeeded()
        XCTAssertEqual(root.keyboard.frame.minX, 0, accuracy: 0.5)
        XCTAssertEqual(root.keyboard.frame.width, 254, accuracy: 0.5)
        XCTAssertEqual(tray.frame.minX, 254, accuracy: 0.5)
        XCTAssertEqual(tray.frame.width, 136, accuracy: 0.5)
        XCTAssertEqual(tray.rightHanded, false)
        XCTAssertEqual(findControl("切换右手", in: tray)?.accessibilityLabel, "切换右手")

        // 拖动过程只改宽度：键盘和托盘联动，仍在范围内
        root.setOneHand(mode: .right, widthPercent: 70)
        root.layoutIfNeeded()
        XCTAssertEqual(root.keyboard.frame.width, 273, accuracy: 0.5)
        XCTAssertEqual(tray.frame.width, 117, accuracy: 0.5)

        // 横屏自动暂时关闭：回到整宽键盘、托盘收起
        root.landscape = true
        root.layoutIfNeeded()
        XCTAssertEqual(root.keyboard.frame.width, 390, accuracy: 0.5)
        XCTAssertTrue(root.oneHandTrayIfLoaded?.isHidden ?? true)

        // 转回竖屏且关闭单手模式：整宽键盘、托盘隐藏
        root.landscape = false
        root.setOneHand(mode: .off, widthPercent: 78)
        root.layoutIfNeeded()
        XCTAssertEqual(root.keyboard.frame.width, 390, accuracy: 0.5)
        XCTAssertEqual(root.keyboard.frame.minX, 0, accuracy: 0.5)
        XCTAssertTrue(root.oneHandTrayIfLoaded?.isHidden ?? true)
    }

    func testTrayButtonsFireCallbacksAndOrderTopToBottom() {
        let tray = OneHandTrayView(frame: CGRect(x: 0, y: 0, width: 96, height: 207))
        tray.apply(rightHanded: true, widthPercent: 78)
        tray.setNeedsLayout()
        tray.layoutIfNeeded()

        var counts = [0, 0, 0, 0]
        tray.onToggleHand = { counts[0] += 1 }
        tray.onVoice = { counts[1] += 1 }
        tray.onClipboard = { counts[2] += 1 }
        tray.onTurnOff = { counts[3] += 1 }
        for label in ["切换左手", "语音输入", "剪贴板", "全尺寸"] {
            findControl(label, in: tray)?.sendActions(for: .touchUpInside)
        }
        // 底部不再是收起键盘（和工具栏重复），而是退出单手模式的「全尺寸」按钮
        XCTAssertNil(findControl("收起键盘", in: tray))
        XCTAssertEqual(counts, [1, 1, 1, 1])

        // 四颗按钮竖排在托盘内：切换左右手 → 语音 → 剪贴板 → 全尺寸；全部无底框
        let hand = findControl("切换左手", in: tray)
        let mic = findControl("语音输入", in: tray)
        let clipboard = findControl("剪贴板", in: tray)
        let fullSize = findControl("全尺寸", in: tray)
        XCTAssertNotNil(hand)
        XCTAssertNotNil(mic)
        XCTAssertNotNil(clipboard)
        XCTAssertNotNil(fullSize)
        if let hand, let mic, let clipboard, let fullSize {
            XCTAssertLessThan(hand.frame.midY, mic.frame.midY)
            XCTAssertLessThan(mic.frame.midY, clipboard.frame.midY)
            XCTAssertLessThan(clipboard.frame.midY, fullSize.frame.midY)
            for button in [hand, mic, clipboard, fullSize] {
                XCTAssertLessThanOrEqual(button.frame.height, 54.5)
                XCTAssertGreaterThanOrEqual(button.frame.minX, 0)
                XCTAssertLessThanOrEqual(button.frame.maxX, tray.bounds.width)
                // 去掉圆形 / 胶囊底框：透明底、无圆角
                XCTAssertTrue(button.backgroundColor == nil || button.backgroundColor == .clear)
                XCTAssertEqual(button.layer.cornerRadius, 0, accuracy: 0.01)
            }
            XCTAssertLessThanOrEqual(fullSize.frame.maxY, tray.bounds.height)
        }

        // 切到左手：手形切换按钮的读屏标签改为「切换右手」
        tray.apply(rightHanded: false, widthPercent: 70)
        tray.setNeedsLayout()
        tray.layoutIfNeeded()
        XCTAssertNotNil(findControl("切换右手", in: tray))
    }

    // MARK: - 工具栏横扫手势

    func testToolbarSwipeGestureOpensOneHandModeByDirection() {
        let bar = IdleToolbarView(frame: CGRect(x: 0, y: 0, width: 390, height: 44))
        var modes: [IMESettings.OneHandMode] = []
        bar.onSwipeOneHand = { modes.append($0) }
        bar.layoutIfNeeded()

        // 工具栏不再有单手模式按钮，但挂上了横扫手势
        XCTAssertNil(findControl("开启单手模式", in: bar))
        XCTAssertNil(findControl("关闭单手模式", in: bar))
        XCTAssertTrue(bar.gestureRecognizers?.contains { $0 is UIPanGestureRecognizer } ?? false)

        // 位移需达到工具栏宽度约 2/3（390 × 2/3 = 260）：向右 → 右手，向左 → 左手
        XCTAssertNil(IdleToolbarView.oneHandSwipeMode(translationX: 259, toolbarWidth: 390))
        XCTAssertNil(IdleToolbarView.oneHandSwipeMode(translationX: -259, toolbarWidth: 390))
        XCTAssertEqual(IdleToolbarView.oneHandSwipeMode(translationX: 260, toolbarWidth: 390), .right)
        XCTAssertEqual(IdleToolbarView.oneHandSwipeMode(translationX: -270, toolbarWidth: 390), .left)
        XCTAssertNil(IdleToolbarView.oneHandSwipeMode(translationX: 300, toolbarWidth: 0))

        // 允许状态下：不到 2/3 不触发；以竖向为主不触发；一次手势只触发一次
        bar.setOneHandSwipeEnabled(true)
        XCTAssertNil(bar.evaluateOneHandSwipe(translationX: 200))
        XCTAssertNil(bar.evaluateOneHandSwipe(translationX: 270, translationY: 300))
        XCTAssertEqual(bar.evaluateOneHandSwipe(translationX: 270), .right)
        XCTAssertNil(bar.evaluateOneHandSwipe(translationX: 300))
        bar.resetOneHandSwipeState()
        XCTAssertEqual(bar.evaluateOneHandSwipe(translationX: -270), .left)
        XCTAssertEqual(modes, [.right, .left])

        // 横屏 / 组字等不允许的状态下不触发
        bar.resetOneHandSwipeState()
        bar.setOneHandSwipeEnabled(false)
        XCTAssertNil(bar.evaluateOneHandSwipe(translationX: 390))
        XCTAssertNil(bar.evaluateOneHandSwipe(translationX: -390))
        XCTAssertEqual(modes, [.right, .left])
    }

    // MARK: - 快捷设置子页面

    func testQuickSettingsOneHandTileOpensSubpageAndSelectsMode() {
        final class Spy: QuickSettingsPanelDelegate {
            var modes: [IMESettings.OneHandMode] = []
            func quickSettingsPanel(_ panel: QuickSettingsPanelView, didSelectAIMode mode: IMESettings.AIMode) {}
            func quickSettingsPanel(_ panel: QuickSettingsPanelView, didSelectKeyboardLayout layout: IMESettings.KeyboardLayoutMode) {}
            func quickSettingsPanel(_ panel: QuickSettingsPanelView, didToggle item: QuickSettingsToggle) {}
            func quickSettingsPanelDidTapOpenApp(_ panel: QuickSettingsPanelView) {}
            func quickSettingsPanel(_ panel: QuickSettingsPanelView,
                                    didSelectShuangpin scheme: IMESettings.ShuangpinScheme) {}
            func quickSettingsPanelDidTapClearMemory(_ panel: QuickSettingsPanelView) {}
            func quickSettingsPanelDidTouchDownLink(_ panel: QuickSettingsPanelView) {}
            func quickSettingsPanel(_ panel: QuickSettingsPanelView,
                                    didSelectOneHand mode: IMESettings.OneHandMode) {
                modes.append(mode)
            }
        }

        let panel = QuickSettingsPanelView(frame: CGRect(x: 0, y: 0, width: 390, height: 207))
        var state = QuickSettingsPanelView.State()
        state.settings.oneHandMode = .right
        panel.apply(state)
        panel.layoutIfNeeded()
        let spy = Spy()
        panel.delegate = spy

        // 「键盘」分类里的磁贴标题直接写当前手位
        panel.selectCategory(.keyboard)
        panel.layoutIfNeeded()
        guard let tile = findControl("右手单手", in: panel) else {
            return XCTFail("快捷设置「键盘」分类缺少单手模式磁贴")
        }
        tile.sendActions(for: .touchUpInside)
        panel.layoutIfNeeded()

        // 子页三选一：当前选中的「右手」带 ✓，点「左手」回调并切换选中
        guard let rightCell = findControl("单手模式右手", in: panel),
              let leftCell = findControl("单手模式左手", in: panel),
              let offCell = findControl("单手模式关闭", in: panel) else {
            return XCTFail("单手模式子页面缺少关闭 / 右手 / 左手三格")
        }
        XCTAssertTrue(rightCell.accessibilityTraits.contains(.selected))
        leftCell.sendActions(for: .touchUpInside)
        XCTAssertEqual(spy.modes, [.left])
        XCTAssertTrue(leftCell.accessibilityTraits.contains(.selected))
        offCell.sendActions(for: .touchUpInside)
        XCTAssertEqual(spy.modes, [.left, .off])
    }
}
