import SwiftUI

/// 输入设置总览：四段八行，每一行进一个二级页。
///
/// 以前是十段直接平铺在这一页上 —— 模糊音的四组、按键、折叠屏、表情、语音全挤在一起，
/// 滑到底要翻好几屏，也看不出哪些其实是同一类东西。现在按「输入 / 键盘 / 语音 / 内容与词库」
/// 分四段，顶层只回答「去哪儿改」，具体开关都在二级页里；右边那列小字给一句现状，
/// 不用点进去也知道现在是什么样。
struct InputSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var voice: VoiceModelMonitor
    @EnvironmentObject private var lexicon: LexiconDownloadManager

    /// 常用语条数：在二级页里增删之后返回时要跟着变，所以用 `@State` + `onAppear` 重读，
    /// 不能直接在 body 里 `PhraseStore.load()`（那样返回时不会重新求值）
    @State private var phraseCount = PhraseStore.load().count

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    ShuangpinSchemePicker(selection: settings.binding(\.shuangpin))
                } label: {
                    row("输入方案", settings.settings.shuangpin.title)
                }
                .accessibilityIdentifier("link-inputScheme")

                NavigationLink {
                    FuzzySettingsView()
                } label: {
                    row("模糊音与拼写纠错", fuzzySummary)
                }
                .accessibilityIdentifier("link-fuzzy")
            } header: {
                Text("输入")
            } footer: {
                Text("决定打出来的字母怎么解释成拼音：用全拼还是双拼，哪些音算同一个音。")
            }

            Section {
                NavigationLink {
                    KeyAndGestureSettingsView()
                } label: {
                    row("按键与手势", keySummary)
                }
                .accessibilityIdentifier("link-keyGesture")

                NavigationLink {
                    CandidateBarSettingsView()
                } label: {
                    row("候选栏", candidateSummary)
                }
                .accessibilityIdentifier("link-candidateBar")

                NavigationLink {
                    ToolbarSettingsView()
                } label: {
                    row("工具栏", toolbarSummary)
                }
                .accessibilityIdentifier("link-toolbar")
            } header: {
                Text("键盘")
            } footer: {
                Text("键盘长什么样、按下去有什么反应。改完下次弹出键盘就生效。")
            }

            Section {
                NavigationLink {
                    VoiceSettingsView()
                } label: {
                    row("语音输入", voiceSummary)
                }
                .accessibilityIdentifier("link-voice")
            } header: {
                Text("语音")
            } footer: {
                Text("说话转文字，全程在这台 iPhone 上完成，录音不上传。")
            }

            Section {
                NavigationLink {
                    LexiconSettingsView()
                } label: {
                    row("词库", lexiconSummary)
                }
                .accessibilityIdentifier("link-lexicon")

                NavigationLink {
                    PhraseListView()
                } label: {
                    row("常用语", phraseCount == 0 ? "未设置" : "\(phraseCount) 条")
                }
                .accessibilityIdentifier("link-phrases")
            } header: {
                Text("内容与词库")
            } footer: {
                Text("打字时候选词从哪儿来：词库是内置的，常用语是你自己攒的短语。")
            }
        }
        .navigationTitle("输入设置")
        .onAppear { phraseCount = PhraseStore.load().count }
        .task { voice.refresh() }
    }

    // MARK: - 每行右边那句现状

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            Text(value)
                .foregroundStyle(.secondary)
        }
    }

    /// 九个模糊音开关里开了几个。数字比「开 / 关」有用：这九项很少有人全开或全关
    private var fuzzySummary: String {
        let f = settings.settings.fuzzy
        let on = [f.zZh, f.cCh, f.sSh, f.nL, f.fH, f.inIng, f.enEng, f.anAng, f.typoCorrection]
            .filter { $0 }.count
        return on == 0 ? "全部关闭" : "已开 \(on) 项"
    }

    private var keySummary: String {
        let s = settings.settings
        var parts: [String] = []
        if s.keyClickSound { parts.append("按键音") }
        if s.haptics { parts.append("触感") }
        if !s.keyPreview { parts.append("无气泡") }
        // 划动只在和默认（上划符号、下划不绑）不一样时才提，默认状态不用占这行
        if s.swipeUpAction != .numbersAndSymbols || s.swipeDownAction != .none {
            if s.swipeUpAction == .none, s.swipeDownAction == .none {
                parts.append("不划动")
            } else {
                if s.swipeUpAction != .none { parts.append("上划\(s.swipeUpAction.title)") }
                if s.swipeDownAction != .none { parts.append("下划\(s.swipeDownAction.title)") }
            }
        }
        return parts.isEmpty ? "全部关闭" : parts.joined(separator: "、")
    }

    private var candidateSummary: String {
        let s = settings.settings
        return "\(s.candidateFontScale.title) · \(s.emojiCandidates ? "含表情" : "无表情")"
    }

    private var toolbarSummary: String {
        let s = settings.settings
        let shown = [s.toolbarQuickSettings, s.voiceInput, s.toolbarClipboard, s.toolbarPhrase].filter { $0 }.count
        return shown == 0 ? "全部隐藏" : "\(shown) 个按钮"
    }

    private var voiceSummary: String {
        switch voice.modelStatus {
        case .installed: return "模型已就绪"
        case .downloading: return "模型下载中"
        case .supported: return "未下载模型"
        case .unsupported: return "本机不支持"
        case nil: return ""
        @unknown default: return ""
        }
    }

    private var lexiconSummary: String {
        guard let release = lexicon.catalog.first else { return "" }
        switch lexicon.state(of: release) {
        case .downloaded:
            return "已就绪"
        case .downloading(let received, let total):
            guard total > 0 else { return "下载中" }
            return "下载中 \(Int((Double(received) / Double(total) * 100).rounded()))%"
        case .paused:
            return "已暂停"
        case .finishing:
            return "校验中"
        case .failed:
            return "下载失败"
        case .notDownloaded:
            // 内置了一份完整词库，没下载也能用（见 AppModel.keyboardBundlesFullLexicon）
            return AppModel.keyboardBundlesFullLexicon ? "内置可用" : "未下载"
        }
    }
}

// MARK: - 模糊音与拼写纠错

/// 九项模糊音。分四组是为了对齐 Windows 版的叫法，也方便按「哪类口音」找。
struct FuzzySettingsView: View {
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        Form {
            Section {
                fuzzyToggle("z / zh", example: "打 zi 也能出「知」（zhi）", \.fuzzy.zZh)
                fuzzyToggle("c / ch", example: "打 ci 也能出「吃」（chi）", \.fuzzy.cCh)
                fuzzyToggle("s / sh", example: "打 si 也能出「是」（shi）", \.fuzzy.sSh)
            } header: {
                Text("平舌 / 翘舌")
            } footer: {
                Text("打开后，两边的读音互相算数，反过来也一样。")
            }

            Section("前后鼻音") {
                fuzzyToggle("in / ing", example: "打 xin 也能出「星」（xing）", \.fuzzy.inIng)
                fuzzyToggle("en / eng", example: "打 fen 也能出「风」（feng）", \.fuzzy.enEng)
                fuzzyToggle("an / ang", example: "打 fan 也能出「房」（fang）", \.fuzzy.anAng)
            }

            Section("方言") {
                fuzzyToggle("n / l", example: "打 lan 也能出「难」（nan）", \.fuzzy.nL)
                fuzzyToggle("f / h", example: "打 hu 也能出「福」（fu）", \.fuzzy.fH)
            }

            Section("拼写纠错") {
                fuzzyToggle("韵母字母打反", example: "打 xign 也当作 xing", \.fuzzy.typoCorrection)
            }
        }
        .navigationTitle("模糊音与拼写纠错")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func fuzzyToggle(
        _ title: String, example: String, _ keyPath: WritableKeyPath<IMESettings, Bool>
    ) -> some View {
        Toggle(isOn: settings.binding(keyPath)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(example)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("toggle-\(title)")
    }
}

// MARK: - 输入方案

/// 双拼方案列表：每一项一行键位说明，选中的打勾。
/// 全拼在最上面，其余七个方案与 Windows 版一一对应。
struct ShuangpinSchemePicker: View {
    @Binding var selection: IMESettings.ShuangpinScheme

    var body: some View {
        List {
            Section {
                ForEach(IMESettings.ShuangpinScheme.pickerOrder, id: \.self) { scheme in
                    Button {
                        selection = scheme
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(scheme.title)
                                    .foregroundStyle(.primary)
                                if let detail = scheme.detail {
                                    Text(detail)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            if scheme == selection {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("shuangpin-\(scheme.rawValue)")
                }
            } footer: {
                Text("双拼每个音节固定两个键，打同样多的字按键更少。换方案后键盘按对应键位解释输入的字母；候选、个人词库与 AI 选词照常工作。")
            }
        }
        .navigationTitle("输入方案")
        .navigationBarTitleDisplayMode(.inline)
    }
}
