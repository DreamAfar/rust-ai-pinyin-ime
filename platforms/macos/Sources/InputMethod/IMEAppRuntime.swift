import AppKit
import Foundation

/// 进程级单例运行时：所有 IMKInputController 会话共享同一份 mmap 词库引擎、下载管理器、AI 控制器与悬浮窗。
@MainActor
final class IMEAppRuntime: ObservableObject {
    static let shared = IMEAppRuntime()

    let paths: AppPaths
    let settingsStore: MacSettingsStore
    let downloader: AssetDownloader
    let aiController: MacAIController
    let candidatePanel: CandidatePanelController
    let modeHUD: ModeHUDPanel

    @Published private(set) var lexiconSource: MacLexiconCatalog.LexiconSource?
    @Published private(set) var engineError: String?
    @Published private(set) var userDictCount: Int = 0
    @Published private(set) var isEnglishMode: Bool = false

    private(set) var engine: MacRustEngine?
    weak var activeController: AIPinyinInputController?

    /// 记住每个宿主应用上次的中/英状态（Bundle ID -> isEnglish）
    private var perAppEnglishState: [String: Bool] = [:]
    private var currentScene: MacAppScene = .general
    private var preferencesController: PreferencesWindowController?

    init(paths: AppPaths = .shared) {
        self.paths = paths
        paths.ensureDirectoriesExist()
        self.settingsStore = MacSettingsStore(url: paths.settingsURL)
        self.downloader = AssetDownloader(paths: paths)
        self.aiController = MacAIController(paths: paths)
        self.candidatePanel = CandidatePanelController()
        self.modeHUD = ModeHUDPanel()

        wireCallbacks()
        loadBestEngine()
        downloader.ensureLatestLexiconIfNeeded()
    }

    var settings: MacSettings { settingsStore.settings }

    func showPreferences() {
        if preferencesController == nil {
            preferencesController = PreferencesWindowController(runtime: self)
        }
        preferencesController?.showAndFocus()
    }

    func refreshStats() {
        userDictCount = engine?.userDictCount ?? 0
        isEnglishMode = engine?.isEnglish ?? false
    }

    func resolveEnglishModeForClient(bundleIdentifier: String?) -> Bool {
        guard let bundleID = bundleIdentifier, !bundleID.isEmpty else {
            return engine?.isEnglish ?? false
        }
        if settings.input.perAppEnglishMemory, let remembered = perAppEnglishState[bundleID] {
            return remembered
        }
        return SceneDetector.shouldAutoEnglish(
            bundleIdentifier: bundleID,
            configuredIDs: settings.input.autoEnglishBundleIDs
        )
    }

    func recordEnglishMode(_ english: Bool, for bundleIdentifier: String?) {
        isEnglishMode = english
        guard settings.input.perAppEnglishMemory,
              let bundleID = bundleIdentifier,
              !bundleID.isEmpty else { return }
        perAppEnglishState[bundleID] = english
    }

    func updateScene(for bundleIdentifier: String?) {
        let next = SceneDetector.scene(for: bundleIdentifier)
        if next != currentScene {
            currentScene = next
            engine?.setScene(next)
        }
    }

    var downloadBannerText: String? {
        switch downloader.lexiconState {
        case .downloading(let received, let total) where total > 0:
            let pct = Int(round(Double(received) * 100.0 / Double(total)))
            return "词库下载 \(pct)%"
        case .verifying(let msg):
            return msg
        default:
            return nil
        }
    }

    func reloadEngineWithBestLexicon() {
        loadBestEngine()
    }

    func clearUserDictionary() {
        let fm = FileManager.default
        try? fm.removeItem(at: paths.userDictURL)
        _ = engine?.reloadUserDict()
        refreshStats()
    }

    private func wireCallbacks() {
        settingsStore.onChange = { [weak self] newSettings in
            guard let self else { return }
            self.engine?.apply(settings: newSettings, scene: self.currentScene)
            self.aiController.apply(settings: newSettings)
            self.activeController?.refreshUIFromCurrentEngine()
        }

        downloader.onLexiconInstalled = { [weak self] _ in
            guard let self else { return }
            // 新版完整词库校验并落盘完成后热切换引擎，无需重启输入法
            self.loadBestEngine()
        }

        downloader.onModelInstalled = { [weak self] model, _ in
            guard let self else { return }
            if self.settings.aiMode == .local && (self.settings.localModelID == nil || self.settings.localModelID == model.id) {
                self.aiController.apply(settings: self.settings)
            }
        }

        downloader.onModelRemoved = { [weak self] model in
            self?.aiController.handleLocalModelRemoved(model)
        }

        candidatePanel.callbacks.onSelectCandidate = { [weak self] globalIndex in
            self?.activeController?.handlePanelCandidateClick(globalIndex: globalIndex)
        }
        candidatePanel.callbacks.onTapSyllable = { [weak self] index in
            self?.activeController?.handlePanelSyllableTap(index: index)
        }
        candidatePanel.callbacks.onCommitFullSentence = { [weak self] in
            self?.activeController?.handlePanelCommitFullSentence()
        }
        candidatePanel.callbacks.onPageUp = { [weak self] in
            self?.activeController?.handlePanelPageUp()
        }
        candidatePanel.callbacks.onPageDown = { [weak self] in
            self?.activeController?.handlePanelPageDown()
        }
    }

    private func loadBestEngine() {
        guard let resolved = MacLexiconCatalog.resolveBestLexicon(in: paths.lexiconDirectory) else {
            engineError = "未找到可用词库文件（fallback_lexicon.bin 缺失）"
            return
        }
        if lexiconSource == resolved, engine != nil {
            return
        }
        let wasEnglish = engine?.isEnglish ?? false
        do {
            let newEngine = try MacRustEngine(lexiconURL: resolved.url, userDictionaryURL: paths.userDictURL)
            newEngine.apply(settings: settings, scene: currentScene)
            if wasEnglish {
                _ = newEngine.setEnglish(true)
            }
            newEngine.onAINotify = { [weak self] in
                Task { @MainActor [weak self] in
                    self?.activeController?.handleAsyncAIRefresh()
                }
            }
            self.engine = newEngine
            self.lexiconSource = resolved
            self.engineError = nil
            self.aiController.attach(engine: newEngine, settings: settings)
            self.refreshStats()
        } catch {
            self.engineError = error.localizedDescription
        }
    }
}
