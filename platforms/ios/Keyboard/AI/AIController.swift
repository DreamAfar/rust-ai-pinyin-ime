import Foundation

/// 按 IMESettings.aiMode 把 AI 选词接到引擎上：
/// - .apple：键盘每次出现时（apply）看一次 Apple 端侧模型能不能用。能用就由 AppleModelChooser 回答
///   engine.onChoiceRequest，并预热；用不了（设备或地区不支持、Apple 智能没开、模型没准备好）而设置里选了
///   本地模型时，改用本地模型，免得 AI 选词整个停掉；什么都没有才只按词频和规则。
///   键盘显示期间可用性变了，要到下次出现才换路线；状态文字按这次定下的路线写；
/// - .local：首帧之后按内存情况加载本地模型，引擎自己用它打分；
/// - .off：都不接。
/// 不是 .local 时，引擎里若还有本地模型（包括加载失败、过期的加载留下的）一律卸掉：引擎在两者都装上时只用本地模型。
@MainActor
final class AIController {
    let chooser: AppleModelChooser
    let localLoader: LocalModelLoader
    private weak var engine: IMEEngine?
    private(set) var settings = IMESettings()
    /// 状态变化（给空闲时的工具栏显示）
    var onStatusChange: ((String) -> Void)?
    /// 设置里选中的本地模型的位置（测试里换掉）
    private let localModelURL: (IMESettings) -> URL?

    /// Apple 模式下这次出现走哪条路
    private enum AppleRoute: Equatable {
        /// 后台正在探测 Apple 端侧模型是否可用（冷启动守护进程休眠时不阻塞主线程）
        case probing
        /// Apple 端侧模型回答选词请求
        case apple
        /// Apple 端侧模型用不了，改用设置里选中的本地模型
        case localFallback(URL)
        /// 都没有，只按词频和规则
        case rules
    }

    /// apply() 时定下的路线。接线和状态文字都按它，不在显示期间实时去读 Apple 端侧模型的可用性：
    /// 否则可用性中途变好后，本地模型一有状态变化（加载完、内存警告卸掉），状态就会说成在用 Apple 端侧模型，
    /// 而选词器其实没有接上
    private var appleRoute = AppleRoute.rules
    private var applyGeneration: UInt64 = 0
    private var probeTask: Task<Void, Never>?
    private var deferredLocalLoadWorkItem: DispatchWorkItem?
    /// Nova 加载状态（.nova 模式）：与实际引擎是否驻留模型同步。
    private enum NovaLoadState { case idle, loading, loaded, failed, missing, skippedLowMemory }
    private var novaState: NovaLoadState = .idle
    /// 当前引擎里驻留的 Nova 模型 id（设置里从 Lite 切到 GPT-2 v1 时据此判断要卸载重载）
    private var loadedNovaModelID: String?
    /// Nova 加载瞬间真正计入 phys_footprint 的匿名内存门槛按模型取（见 NovaModel.minimumAvailableMiB）。
    /// 不能沿用「residentMiB + 25」：权重与词表都是只读 mmap，不计入 phys_footprint
    /// （这正是从 std::fs::read 改 mmap 的意义）。真正要一次性分配的是 llama 上下文
    /// （KV 共享前缀 / logits / 计算缓冲）与词表 HashMap，Lite 在 beam=8 / slots=20 下
    /// 实测约 15–25MiB；键盘扩展上限因机型而异（iPhone 13 约 77MiB），已用 27–31MiB
    /// 时可用往往只有 40–50MiB——因此门槛只作「系统已接近 OOM」的最后防线，不再用它预测
    /// Nova 自身开销，否则会把本来能加载的情况误判成内存不足而拒绝加载。
    /// 每次判定都会把实测可用内存写进 trace.log，便于真机继续校准。
    /// `apply(..., deferColdLocalLoad: true)` 在引擎尚未创建前调用时暂存，等紧随其后的 `attach(_:)` 生效
    private var pendingDeferColdLocalLoad = false
    /// 冷启动或从后台重载本地模型时，等待键盘滑入动画与 InputUI 握手完成后再启动加载（秒）
    private let coldLocalLoadDelay: TimeInterval

    init(chooser: AppleModelChooser, localLoader: LocalModelLoader = LocalModelLoader(),
         localModelURL: @escaping (IMESettings) -> URL? = { ModelCatalog.find($0.localModelID)?.localURL },
         coldLocalLoadDelay: TimeInterval = 0.35) {
        self.chooser = chooser
        self.localLoader = localLoader
        self.localModelURL = localModelURL
        self.coldLocalLoadDelay = coldLocalLoadDelay
        localLoader.onStateChange = { [weak self] _ in self?.statusChanged() }
    }

    /// 当用户在 `.local` / `.off` 模式下打开快捷设置面板时，若尚未探测过 Apple 智能可用性，
    /// 在后台异步探测并在完成后通知刷新，绝不在主线程同步读取 `isAvailable`
    func probeAppleAvailabilityIfNeeded(onUpdate: (() -> Void)? = nil) {
        guard chooser.knownAvailability == nil else { return }
        let chooser = self.chooser
        Task { @MainActor in
            _ = await chooser.refreshAvailability()
            onUpdate?()
        }
    }

    /// 根据给定的可用性结果定下 Apple 模式的路线
    private func resolveAppleRoute(_ settings: IMESettings, available: Bool) -> AppleRoute {
        if available { return .apple }
        if settings.localModelID != nil, let url = localModelURL(settings) { return .localFallback(url) }
        return .rules
    }

    convenience init() {
        self.init(chooser: AppleModelChooser(model: AppleChoiceModel(), debounce: AppleModelChooser.keyboardDebounce),
                  localLoader: LocalModelLoader(coordinator: .shared))
    }

    /// 引擎建好后接上
    func attach(_ engine: IMEEngine) {
        self.engine = engine
        chooser.deliver = { [weak engine] id, text in
            engine?.deliverChoice(id: id, text: text)
        }
        // 引擎作废了请求（输入结束等）：中止那次推理，不再交回结果
        engine.onChoiceCancel = { [weak self] id in self?.chooser.cancel(id: id) }
        let deferLoad = pendingDeferColdLocalLoad
        pendingDeferColdLocalLoad = false
        apply(settings, deferColdLocalLoad: deferLoad)
    }

    /// 引擎被丢掉（词库换了）：停掉进行中的请求，清掉选词器为旧引擎记下的状态（新引擎的请求编号从头算）；
    /// 先把本地模型从旧引擎上卸掉，加载记录作废，新引擎 attach 时按设置重新加载
    func detachEngine() {
        pendingDeferColdLocalLoad = false
        deferredLocalLoadWorkItem?.cancel()
        deferredLocalLoadWorkItem = nil
        chooser.reset()
        if let engine, engine.isNovaLoaded {
            engine.unloadNovaModel()
        }
        loadedNovaModelID = nil
        novaState = .idle
        localLoader.engineReplaced(old: engine)
        engine = nil
    }

    /// 键盘每次出现（首帧之后）调用。
    /// `deferColdLocalLoad == true` 时，若本地模型尚未常驻进程（需冷加载），等待键盘弹出动画完成（~300ms）后再启动后台加载，
    /// 避免刚呼出键盘瞬间抢占 CPU/I/O 与内存余量导致系统切回自带输入法
    func apply(_ newSettings: IMESettings, deferColdLocalLoad: Bool = false) {
        settings = newSettings
        applyGeneration &+= 1
        probeTask?.cancel()
        probeTask = nil
        deferredLocalLoadWorkItem?.cancel()
        deferredLocalLoadWorkItem = nil

        if newSettings.aiMode == .apple {
            if let known = chooser.knownAvailability {
                appleRoute = resolveAppleRoute(newSettings, available: known)
                // 顺便在后台静默刷新一次缓存，供下一次键盘出现使用（绝不改变本次已锁定的 appleRoute）
                let chooser = self.chooser
                Task { _ = await chooser.refreshAvailability() }
            } else {
                // 冷启动首次尚无可用性缓存：先走非阻塞 probing，等后台探测返回后再锁定本次路线
                appleRoute = .probing
                let generation = applyGeneration
                probeTask = Task { [weak self] in
                    guard let self else { return }
                    let available = await self.chooser.refreshAvailability()
                    guard !Task.isCancelled,
                          self.applyGeneration == generation,
                          self.settings.aiMode == .apple else { return }
                    self.appleRoute = self.resolveAppleRoute(self.settings, available: available)
                    if let engine = self.engine {
                        self.wireAppleRoute(into: engine, deferColdLocalLoad: deferColdLocalLoad)
                    }
                    self.statusChanged()
                }
            }
        } else {
            appleRoute = .rules
        }

        defer { statusChanged() }
        guard let engine else {
            pendingDeferColdLocalLoad = deferColdLocalLoad
            return
        }
        pendingDeferColdLocalLoad = false
        switch newSettings.aiMode {
        case .apple:
            unloadNova(into: engine)
            wireAppleRoute(into: engine, deferColdLocalLoad: deferColdLocalLoad)
        case .local:
            unloadNova(into: engine)
            engine.onChoiceRequest = nil
            chooser.cancel()
            localLoader.keyboardWillAppear()
            scheduleLocalLoad(localModelURL(newSettings), into: engine, deferIfCold: deferColdLocalLoad)
        case .nova:
            // Nova 与 Apple 宿主选词器互斥；整句生成走的逐字 beam 不用候选重排回调。
            engine.onChoiceRequest = nil
            chooser.cancel()
            localLoader.unload(into: engine)
            scheduleNovaLoad(into: engine, deferIfCold: deferColdLocalLoad)
        case .off:
            unloadNova(into: engine)
            engine.onChoiceRequest = nil
            chooser.cancel()
            localLoader.unload(into: engine)
        }
    }

    private func scheduleLocalLoad(_ url: URL?, into engine: IMEEngine, deferIfCold: Bool) {
        deferredLocalLoadWorkItem?.cancel()
        deferredLocalLoadWorkItem = nil
        guard deferIfCold,
              coldLocalLoadDelay > 0,
              let url,
              localLoader.hasModelFile(at: url),
              !localLoader.hasResidentModel(at: url, engine: engine) else {
            localLoader.load(url, into: engine)
            return
        }
        let generation = applyGeneration
        let item = DispatchWorkItem { [weak self, weak engine] in
            guard let self, let engine, self.applyGeneration == generation else { return }
            self.deferredLocalLoadWorkItem = nil
            self.localLoader.load(url, into: engine)
        }
        deferredLocalLoadWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + coldLocalLoadDelay, execute: item)
    }

    // MARK: - 星语 Nova Lite（进程内逐字 beam）

    private func scheduleNovaLoad(into engine: IMEEngine, deferIfCold: Bool) {
        let model = NovaModel.resolved(preferenceID: settings.novaModelID)
        guard let modelURL = model.resolvedModelURL(),
              let charmap = model.resolvedCharmapURL(),
              FileManager.default.fileExists(atPath: modelURL.path),
              FileManager.default.fileExists(atPath: charmap.path) else {
            novaState = .missing
            statusChanged()
            return
        }
        if engine.isNovaLoaded, loadedNovaModelID == model.id {
            novaState = .loaded
            statusChanged()
            return
        }
        if engine.isNovaLoaded {
            // 设置里换了模型（Lite ↔ GPT-2 v1）：先卸掉旧的，再按新文件加载
            engine.unloadNovaModel()
            loadedNovaModelID = nil
            novaState = .idle
            KeyboardTrace.event("nova.modelSwitch", "-> \(model.id)")
        }
        // 历史上这里直接 load：66MB 词表读进匿名堆 + 48 条序列的 KV / logits，在切换瞬间
        // 顶破 Jetsam 上限，键盘扩展被系统杀掉，表现为「一切换就被切到别的输入法」。
        // 现在词表改 mmap、beam 收到 8，并在这里加内存闸门：低于门槛就不硬加载，
        // 宁可提示「内存不足」也不让键盘崩溃。
        novaState = .loading
        statusChanged()
        let needBytes = UInt64(model.minimumAvailableMiB) * 1024 * 1024
        KeyboardTrace.event("nova.loadQueued",
                            "model=\(model.id) need=\(model.minimumAvailableMiB)MiB")
        let generation = applyGeneration
        // 加载可能耗时数百毫秒：延迟一拍再做，避免刚呼出键盘就抢占主线程 / 内存余量，
        // 同时给 .local 的异步卸载留出释放时间（切走 Nova 时 apply 的 .nova 分支已调 unload）。
        let delay = deferIfCold ? coldLocalLoadDelay : 0

        // 后台检查可用内存，不够就短暂重试几次（等旧模型释放），仍不够才放弃加载。
        // 重试在 global 队列上做，不占主线程；每次都核对 generation，切走后立即停。
        func checkMemoryAndLoad(_ attempt: Int) {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay + Double(attempt) * 0.3) {
                [weak self, weak engine] in
                guard let self, let engine else { return }
                guard self.applyGeneration == generation, self.settings.aiMode == .nova else { return }
                // 等待期间设置里换了模型：这次加载作废，新的 apply 会按新选择重新调度
                guard NovaModel.resolved(preferenceID: self.settings.novaModelID).id == model.id else { return }
                let available = LocalModelLoader.systemAvailableMemory()
                if available < needBytes {
                    KeyboardTrace.event("nova.lowMemory",
                                        "model=\(model.id) attempt=\(attempt) avail=\(available >> 20)MiB need=\(model.minimumAvailableMiB)MiB")
                    if attempt < 3 {
                        checkMemoryAndLoad(attempt + 1)
                    } else {
                        DispatchQueue.main.async {
                            guard self.applyGeneration == generation else { return }
                            self.novaState = .skippedLowMemory
                            self.statusChanged()
                        }
                    }
                    return
                }
                KeyboardTrace.event("nova.loadStart",
                                    "model=\(model.id) attempt=\(attempt) avail=\(available >> 20)MiB")
                do {
                    // beamWidth 传 0：由 Rust 按平台取默认（iOS 8 / 桌面 20）。
                    let start = KeyboardTrace.now
                    try engine.loadNovaModel(model: modelURL, charmap: charmap, beamWidth: 0)
                    let ok = engine.isNovaLoaded
                    KeyboardTrace.event("nova.loadFinished",
                                        "model=\(model.id) loaded=\(ok) \(KeyboardTrace.ms(since: start))ms")
                    DispatchQueue.main.async {
                        guard self.applyGeneration == generation, self.settings.aiMode == .nova,
                              NovaModel.resolved(preferenceID: self.settings.novaModelID).id == model.id else {
                            // 期间用户切了模式或换了模型：不要留下多余 backend
                            if ok { engine.unloadNovaModel() }
                            return
                        }
                        if ok { self.loadedNovaModelID = model.id }
                        self.novaState = ok ? .loaded : .failed
                        self.statusChanged()
                    }
                } catch {
                    KeyboardTrace.event("nova.loadFailed", "model=\(model.id) \(error.localizedDescription)")
                    DispatchQueue.main.async {
                        guard self.applyGeneration == generation else { return }
                        self.novaState = .failed
                        self.statusChanged()
                    }
                }
            }
        }
        checkMemoryAndLoad(0)
    }

    private func unloadNova(into engine: IMEEngine) {
        if novaState != .idle || engine.isNovaLoaded {
            engine.unloadNovaModel()
            loadedNovaModelID = nil
            novaState = .idle
        }
    }

    private func wireAppleRoute(into engine: IMEEngine, deferColdLocalLoad: Bool) {
        switch appleRoute {
        case .probing:
            engine.onChoiceRequest = nil
        case .apple:
            localLoader.unload(into: engine)
            engine.onChoiceRequest = { [weak self] request in self?.chooser.request(request) }
            chooser.prewarm()
        case .localFallback(let url):
            engine.onChoiceRequest = nil
            chooser.cancel()
            localLoader.keyboardWillAppear()
            scheduleLocalLoad(url, into: engine, deferIfCold: deferColdLocalLoad)
        case .rules:
            localLoader.unload(into: engine)
            engine.onChoiceRequest = nil
        }
    }

    /// 键盘一直可见时，若同进程里的另一个键盘控制器（如弹出的系统搜索层）曾借走本地模型使本控制器回到 .idle，按需重新接回
    func restoreLocalModelIfYielded() {
        guard let engine, localLoader.state == .idle, deferredLocalLoadWorkItem == nil else { return }
        switch settings.aiMode {
        case .local:
            localLoader.load(localModelURL(settings), into: engine)
        case .apple:
            if case .localFallback(let url) = appleRoute {
                localLoader.load(url, into: engine)
            }
        case .nova:
            scheduleNovaLoad(into: engine, deferIfCold: false)
        case .off:
            break
        }
    }

    func keyboardWillHide() {
        applyGeneration &+= 1
        pendingDeferColdLocalLoad = false
        deferredLocalLoadWorkItem?.cancel()
        deferredLocalLoadWorkItem = nil
        chooser.cancel()
        if let engine, engine.isNovaLoaded {
            // 键盘收起时释放 Nova 的 KV / 计算缓冲（模型权重仍 mmap 保留，进程级缓存复用）。
            engine.unloadNovaModel()
        }
        loadedNovaModelID = nil
        // loading / skippedLowMemory / failed 等状态在收起时一并归零，下次呼出按当前内存重新判定。
        novaState = .idle
    }

    func didReceiveMemoryWarning() {
        pendingDeferColdLocalLoad = false
        deferredLocalLoadWorkItem?.cancel()
        deferredLocalLoadWorkItem = nil
        localLoader.didReceiveMemoryWarning(engine: engine)
        if let engine, engine.isNovaLoaded {
            engine.unloadNovaModel()
            loadedNovaModelID = nil
            novaState = .idle
            statusChanged()
        }
    }

    /// 给用户看的一句话状态。Apple 模式按 apply() 时定下的路线写，不实时读 Apple 端侧模型的可用性
    var statusText: String {
        switch settings.aiMode {
        case .off:
            return "AI 选词已关闭"
        case .apple:
            switch appleRoute {
            case .probing:
                return "AI 选词准备中…"
            case .apple:
                return "AI 选词 · Apple 端侧模型"
            case .localFallback:
                switch localLoader.state {
                case .loaded: return "AI 选词 · 本地模型（Apple 端侧模型不可用）"
                case .loading: return "Apple 端侧模型不可用，正在加载本地模型…"
                case .idle where deferredLocalLoadWorkItem != nil:
                    return "Apple 端侧模型不可用，正在加载本地模型…"
                // 没下载、加载失败、内存不够没加载或被内存警告卸掉：实际只按词频和规则
                default: return "Apple 端侧模型不可用，按词频选词"
                }
            case .rules:
                return "Apple 端侧模型不可用，按词频选词"
            }
        case .local:
            switch localLoader.state {
            case .loaded: return "AI 选词 · 本地模型"
            case .loading: return "正在加载本地模型…"
            case .missing: return "本地模型还没下载，请在 App 里下载"
            case .failed: return "本地模型加载失败"
            case .skippedLowMemory: return "内存不足，本地模型没有加载"
            case .unloadedForMemory: return "内存紧张，本地模型已卸载"
            case .idle:
                return deferredLocalLoadWorkItem != nil ? "正在加载本地模型…" : "本地模型未加载"
            }
        case .nova:
            let model = NovaModel.resolved(preferenceID: settings.novaModelID)
            switch novaState {
            case .loaded: return "AI 选词 · \(model.shortTitle)（进程内）"
            case .loading: return "正在加载 \(model.shortTitle)…"
            case .missing: return "\(model.shortTitle) 模型未内置"
            case .failed: return "\(model.shortTitle) 加载失败"
            case .skippedLowMemory: return "内存不足，暂不加载 \(model.shortTitle)"
            case .idle: return "\(model.shortTitle) 未加载"
            }
        }
    }

    private func statusChanged() {
        onStatusChange?(statusText)
    }
}
