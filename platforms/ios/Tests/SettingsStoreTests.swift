import XCTest

@MainActor
final class SettingsStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var fileURL: URL { directory.appendingPathComponent("AIPinyin/settings.json") }

    func testRoundTripThroughTemporaryDirectory() throws {
        var settings = IMESettings()
        settings.aiMode = .local
        settings.localModelID = "qwen2.5-0.5b-q4km"
        settings.fuzzy.zZh = false
        settings.fuzzy.nL = true
        settings.fuzzy.typoCorrection = false
        settings.keyClickSound = false
        settings.haptics = false
        settings.splitUnfoldedKeyboard = false
        try settings.save(to: fileURL)   // 目录不存在，要自己建
        XCTAssertEqual(IMESettings.load(from: fileURL), settings)
    }

    func testSplitUnfoldedKeyboardDefaultsToTrueAndResetsIndependentlyWhenMissing() throws {
        XCTAssertTrue(IMESettings().splitUnfoldedKeyboard, "折叠屏展开态默认启用两侧分离键盘")
        let loaded = try loadAfterEditing { $0["splitUnfoldedKeyboard"] = nil }
        XCTAssertTrue(loaded.splitUnfoldedKeyboard)
        XCTAssertEqual(loaded.aiMode, .local)
    }

    func testSplitLandscapeKeyboardDefaultsToFalseAndResetsIndependentlyWhenMissing() throws {
        XCTAssertFalse(IMESettings().splitLandscapeKeyboard, "直板机横屏默认整排键盘，点工具栏分离按钮再切")
        let loaded = try loadAfterEditing { $0["splitLandscapeKeyboard"] = nil }
        XCTAssertFalse(loaded.splitLandscapeKeyboard)
        XCTAssertEqual(loaded.aiMode, .local)

        // 只有展开内屏或横屏才启用分离键盘；竖屏永远整排
        var settings = IMESettings()
        XCTAssertTrue(settings.splitKeyboardActive(unfolded: true, landscape: false))
        XCTAssertFalse(settings.splitKeyboardActive(unfolded: false, landscape: true))
        XCTAssertFalse(settings.splitKeyboardActive(unfolded: false, landscape: false))
        settings.splitLandscapeKeyboard = true
        XCTAssertTrue(settings.splitKeyboardActive(unfolded: false, landscape: true))
        XCTAssertFalse(settings.splitKeyboardActive(unfolded: false, landscape: false))
        settings.splitUnfoldedKeyboard = false
        XCTAssertFalse(settings.splitKeyboardActive(unfolded: true, landscape: false))
    }

    func testVoiceInputDefaultsToTrueWhenDecodingEmptyObject() throws {
        let decoded = try JSONDecoder().decode(IMESettings.self, from: Data("{}".utf8))
        XCTAssertTrue(decoded.voiceInput)
        XCTAssertFalse(decoded.voicePolish)
    }

    /// 老版本写下的 settings.json 里没有这几个键：默认几个按钮都显示。
    /// 缺字段时要是读成 false，升级一次键盘上就少了几个入口，用户还得自己找回来
    func testToolbarButtonsDefaultToVisibleWhenMissing() throws {
        let decoded = try JSONDecoder().decode(IMESettings.self, from: Data("{}".utf8))
        XCTAssertTrue(decoded.toolbarQuickSettings)
        XCTAssertTrue(decoded.toolbarClipboard)
        XCTAssertTrue(decoded.toolbarPhrase)
    }

    /// 按键气泡默认开启；老设置文件里没有这个键时也要默认开启，关掉后要能写回读回
    func testKeyPreviewDefaultsToTrueAndRoundTrips() throws {
        let decoded = try JSONDecoder().decode(IMESettings.self, from: Data("{}".utf8))
        XCTAssertTrue(decoded.keyPreview)
        let loaded = try loadAfterEditing { $0["keyPreview"] = nil }
        XCTAssertTrue(loaded.keyPreview, "缺的字段取默认值")
        var settings = IMESettings()
        settings.keyPreview = false
        let data = try JSONEncoder().encode(settings)
        XCTAssertFalse(try JSONDecoder().decode(IMESettings.self, from: data).keyPreview)
    }

    /// 候选字号默认「标准」= 倍率 1，三档必须严格递增（键盘按倍率乘基准字号）
    func testCandidateFontScaleDefaultsToMediumAndIncreases() throws {
        let decoded = try JSONDecoder().decode(IMESettings.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded.candidateFontScale, .medium)
        XCTAssertEqual(decoded.candidateFontScale.multiplier, 1, accuracy: 0.0001)

        let scales = IMESettings.CandidateFontScale.pickerOrder
        XCTAssertEqual(scales, [.small, .medium, .large], "设置页按这个顺序排")
        XCTAssertLessThan(scales[0].multiplier, scales[1].multiplier)
        XCTAssertLessThan(scales[1].multiplier, scales[2].multiplier)
    }

    /// 候选样式默认经典；快捷设置切到星语整句后要能写进 settings.json 再读回来
    func testCandidateStyleDefaultsToClassicAndRoundTrips() throws {
        let decoded = try JSONDecoder().decode(IMESettings.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded.candidateStyle, .classic)

        var settings = IMESettings()
        settings.candidateStyle = .nova
        let data = try JSONEncoder().encode(settings)
        let roundTrip = try JSONDecoder().decode(IMESettings.self, from: data)
        XCTAssertEqual(roundTrip.candidateStyle, .nova)
    }

    /// 音节栏默认显示按键（双拼下 `ua` 就是手指刚按下去的那个键），可切到拼音
    func testSyllableDisplayDefaultsToKeys() throws {
        let decoded = try JSONDecoder().decode(IMESettings.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded.syllableDisplay, .keys)
        XCTAssertEqual(IMESettings.SyllableDisplay.pickerOrder, [.keys, .pinyin])
        XCTAssertEqual(
            IMESettings.SyllableDisplay.allCases.map(\.title), ["按键", "拼音"])
    }

    /// 划动默认：上划「数字与符号」（沿用老键盘的固定映射）、下划「无」（向下滑是换到下一行的键）
    func testSwipeActionsDefaultToUpSymbolsAndDownNone() throws {
        let decoded = try JSONDecoder().decode(IMESettings.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded.swipeUpAction, .numbersAndSymbols)
        XCTAssertEqual(decoded.swipeDownAction, .none)

        let actions = IMESettings.SwipeAction.pickerOrder
        XCTAssertEqual(actions.first, .none, "设置页第一项是「无」")
        XCTAssertEqual(actions[1], .numbersAndSymbols, "第二项是沿用老映射的「数字与符号」")
        // 新增的动作不能漏进列表：`allCases` 里每一个都得能在设置页里选到
        XCTAssertEqual(Set(actions), Set(IMESettings.SwipeAction.allCases))
        XCTAssertEqual(actions.count, Set(actions).count, "列表里不能有重复项")
    }

    func testMissingOrBrokenFileGivesDefaults() throws {
        XCTAssertEqual(IMESettings.load(from: fileURL), IMESettings())
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("不是 JSON".utf8).write(to: fileURL)
        XCTAssertEqual(IMESettings.load(from: fileURL), IMESettings())
    }

    /// 写进去一份非默认设置，再把 JSON 改坏一处读回来
    private func loadAfterEditing(_ edit: (inout [String: Any]) -> Void) throws -> IMESettings {
        var settings = IMESettings()
        settings.aiMode = .local
        settings.localModelID = "qwen3-0.6b-q4km"
        settings.fuzzy.nL = true
        settings.fuzzy.zZh = false
        settings.keyClickSound = false
        try settings.save(to: fileURL)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        edit(&object)
        try JSONSerialization.data(withJSONObject: object).write(to: fileURL)
        return IMESettings.load(from: fileURL)
    }

    /// 缺一个键（以后的版本加了字段、旧文件里没有）只让那一个字段回到默认值（SW-4）
    func testMissingKeyResetsOnlyThatField() throws {
        let loaded = try loadAfterEditing { $0["haptics"] = nil }
        XCTAssertEqual(loaded.aiMode, .local)
        XCTAssertEqual(loaded.localModelID, "qwen3-0.6b-q4km")
        XCTAssertTrue(loaded.fuzzy.nL)
        XCTAssertFalse(loaded.keyClickSound)
        XCTAssertTrue(loaded.haptics, "缺的字段取默认值")
    }

    func testMissingFuzzyKeyResetsOnlyThatSwitch() throws {
        let loaded = try loadAfterEditing { object in
            var fuzzy = object["fuzzy"] as? [String: Any] ?? [:]
            fuzzy["typoCorrection"] = nil
            object["fuzzy"] = fuzzy
        }
        XCTAssertTrue(loaded.fuzzy.nL)
        XCTAssertFalse(loaded.fuzzy.zZh)
        XCTAssertTrue(loaded.fuzzy.typoCorrection)
        XCTAssertEqual(loaded.aiMode, .local)
    }

    func testUnknownEnumValueOrWrongTypeResetsOnlyThatField() throws {
        let loaded = try loadAfterEditing { object in
            object["aiMode"] = "cloud"
            object["keyClickSound"] = "yes"
            object["fuzzy"] = 42
        }
        XCTAssertEqual(loaded.aiMode, IMESettings().aiMode)
        XCTAssertTrue(loaded.keyClickSound)
        XCTAssertEqual(loaded.fuzzy, IMESettings.Fuzzy())
        XCTAssertEqual(loaded.localModelID, "qwen3-0.6b-q4km", "别的字段保留")
    }

    func testExtraKeysAndEmptyObjectAreFine() throws {
        let loaded = try loadAfterEditing { $0["somethingNew"] = [1, 2] }
        XCTAssertEqual(loaded.aiMode, .local)
        try Data("{}".utf8).write(to: fileURL)
        XCTAssertEqual(IMESettings.load(from: fileURL), IMESettings())
    }

    func testJSONUsesFieldNamesTheKeyboardReads() throws {
        var settings = IMESettings()
        settings.aiMode = .off
        try settings.save(to: fileURL)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        XCTAssertEqual(object["aiMode"] as? String, "off")
        XCTAssertNotNil(object["fuzzy"] as? [String: Any])
        XCTAssertEqual(object["keyClickSound"] as? Bool, true)
    }

    func testEveryChangeIsWrittenImmediately() throws {
        let store = SettingsStore(initial: IMESettings(), persist: { try $0.save(to: self.fileURL) })
        store.update { $0.aiMode = .local }
        XCTAssertEqual(IMESettings.load(from: fileURL).aiMode, .local)
        store.update { $0.fuzzy.inIng = false }
        XCTAssertFalse(IMESettings.load(from: fileURL).fuzzy.inIng)
        store.update { $0.haptics = false }
        let loaded = IMESettings.load(from: fileURL)
        XCTAssertFalse(loaded.haptics)
        XCTAssertEqual(loaded, store.settings)
    }

    func testUnchangedValueDoesNotWrite() {
        var writes = 0
        let store = SettingsStore(initial: IMESettings(), persist: { _ in writes += 1 })
        store.update { $0.aiMode = IMESettings().aiMode }
        XCTAssertEqual(writes, 0)
        store.update { $0.aiMode = .off }
        XCTAssertEqual(writes, 1)
    }

    func testSaveFailureIsReported() {
        let store = SettingsStore(initial: IMESettings(), persist: { _ in throw CocoaError(.fileWriteNoPermission) })
        store.update { $0.keyClickSound = false }
        XCTAssertNotNil(store.saveError)
        // 界面上的值仍然是用户刚改的，不回滚
        XCTAssertFalse(store.settings.keyClickSound)
    }

    func testSuccessfulSaveClearsEarlierError() {
        var fail = true
        let store = SettingsStore(initial: IMESettings(), persist: { _ in if fail { throw CocoaError(.fileWriteNoPermission) } })
        store.update { $0.haptics = false }
        XCTAssertNotNil(store.saveError)
        fail = false
        store.update { $0.haptics = true }
        XCTAssertNil(store.saveError)
    }

    func testKeyboardSaveAndLoadPrefersSharedWhenWritableAndCleansOverride() throws {
        let overrideURL = directory.appendingPathComponent("KeyboardContainer/settings_override.json")
        var stale = IMESettings()
        stale.emojiCandidates = false
        try stale.save(to: overrideURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: overrideURL.path))

        var updated = IMESettings()
        updated.aiMode = .off
        updated.emojiCandidates = true
        updated.saveFromKeyboard(sharedURL: fileURL, overrideURL: overrideURL)

        XCTAssertFalse(FileManager.default.fileExists(atPath: overrideURL.path), "写进共享文件成功后应清理旧覆盖文件")
        XCTAssertEqual(IMESettings.loadForKeyboard(sharedURL: fileURL, overrideURL: overrideURL), updated)
    }

    func testKeyboardSaveFallsBackToOverrideAndNewerSharedWins() throws {
        let fm = FileManager.default
        let roDir = directory.appendingPathComponent("ReadOnlyGroup", isDirectory: true)
        try fm.createDirectory(at: roDir, withIntermediateDirectories: true)
        let roSharedURL = roDir.appendingPathComponent("settings.json")
        let overrideURL = directory.appendingPathComponent("KeyboardContainer/settings_override.json")
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDir.path) }

        let initial = IMESettings()
        try initial.save(to: roSharedURL)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -20)], ofItemAtPath: roSharedURL.path)
        // 模拟未开启完全访问：共享目录不可写
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir.path)

        var fromKeyboard = IMESettings()
        fromKeyboard.aiMode = .off
        fromKeyboard.emojiCandidates = false
        fromKeyboard.fuzzy.typoCorrection = false
        fromKeyboard.saveFromKeyboard(sharedURL: roSharedURL, overrideURL: overrideURL)

        XCTAssertTrue(fm.fileExists(atPath: overrideURL.path), "共享目录不可写时应回退写入键盘容器")
        XCTAssertEqual(IMESettings.loadForKeyboard(sharedURL: roSharedURL, overrideURL: overrideURL), fromKeyboard)

        // 随后用户在宿主 App 里修改了设置：共享文件更新时间更晚，应以共享文件为准并清理旧覆盖文件
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDir.path)
        var fromApp = IMESettings()
        fromApp.aiMode = .local
        fromApp.localModelID = "qwen2.5-0.5b-q4km"
        fromApp.emojiCandidates = true
        try fromApp.save(to: roSharedURL)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 20)], ofItemAtPath: roSharedURL.path)

        XCTAssertEqual(IMESettings.loadForKeyboard(sharedURL: roSharedURL, overrideURL: overrideURL), fromApp)
        XCTAssertFalse(fm.fileExists(atPath: overrideURL.path), "共享文件更新后应清理过期的本地覆盖文件")
    }

    func testSettingsStoreReloadPicksUpExternalKeyboardChanges() throws {
        let store = SettingsStore(initial: IMESettings(), persist: { try $0.save(to: self.fileURL) })
        var external = IMESettings()
        external.aiMode = .off
        external.emojiCandidates = false
        try external.save(to: fileURL)

        store.reload(using: { IMESettings.load(from: self.fileURL) })
        XCTAssertEqual(store.settings, external)
    }
}
