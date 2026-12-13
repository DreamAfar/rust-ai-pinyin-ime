import AVFAudio
import Speech
import SwiftUI
import UIKit

/// 输入设置：语音输入、模糊音、按键音、触感。
struct InputSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var voice: VoiceModelMonitor
    @EnvironmentObject private var apple: AppleModelMonitor
    @Environment(\.openURL) private var openURL

    /// 常用语条数：在子页面里增删之后返回时要跟着变，所以用 `@State` + `onAppear` 重读，
    /// 不能直接在 body 里 `PhraseStore.load()`（那样返回时不会重新求值）
    @State private var phraseCount = PhraseStore.load().count

    private var phraseSummary: String {
        phraseCount == 0 ? "未设置" : "\(phraseCount) 条"
    }

    var body: some View {
        Form {
            Section {
                Toggle("键盘显示语音键", isOn: settings.binding(\.voiceInput))
                    .accessibilityIdentifier("toggle-voiceInput")

                Toggle(isOn: settings.binding(\.voicePolish)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AI 整理语音结果")
                        Text(
                            apple.status.isAvailable
                                ? "用 Apple 端侧模型去掉口头禅、按改口保留最终说法，约多等 1 秒；改动过大时自动保留原文"
                                : "需要 Apple 智能，这台设备当前不可用，打开后不会生效（国行机型目前不支持）"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("toggle-voicePolish")

                HStack {
                    Text("离线语音模型（普通话）")
                    Spacer()
                    voiceModelAccessory
                }

                if let error = voice.downloadError, !error.isEmpty {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                HStack {
                    Text("麦克风权限")
                    Spacer()
                    microphoneAccessory
                }
            } header: {
                Text("语音输入")
            } footer: {
                Text("点键盘顶部的麦克风即可直接说话，不用跳出当前 App。语音全部在这台 iPhone 上用 Apple 端侧语音模型识别，录音不会上传；需要为 AI 拼音打开「允许完全访问」。还会参考你的个人词库（常打的人名、专有名词）提高识别准确率，并纠正同音字。")
            }

            Section {
                NavigationLink {
                    PhraseListView()
                } label: {
                    HStack {
                        Text("常用语")
                        Spacer()
                        Text(phraseSummary)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("link-phrases")
            } header: {
                Text("常用语")
            } footer: {
                Text("在键盘顶部点「常用语」就能一键输入。可以给每条设一个别名：设了之后键盘里只显示别名，正文不显示。")
            }

            Section {
                // 八个方案放不进分段控件，改成二级列表，每一项带一行键位说明
                NavigationLink {
                    ShuangpinSchemePicker(selection: settings.binding(\.shuangpin))
                } label: {
                    HStack {
                        Text("输入方案")
                        Spacer()
                        Text(settings.settings.shuangpin.title)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("picker-shuangpin")

                if let detail = settings.settings.shuangpin.detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("输入方案")
            } footer: {
                Text("双拼每个音节固定两个键，打同样多的字按键更少。换方案后键盘按对应键位解释输入的字母；候选、个人词库与 AI 选词照常工作。")
            }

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

            Section {
                Toggle(isOn: settings.binding(\.emojiCandidates)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("候选里显示表情")
                        Text("打 mao，「猫」后面跟着 🐈 🐱").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("toggle-emojiCandidates")
            } footer: {
                Text("表情来自 Unicode CLDR 的中文表情注释，中文词和 ok、lol 这类英文词后面都有。选中表情只上屏表情，不记进个人词库。")
            }

            Section {
                Toggle(isOn: settings.binding(\.splitUnfoldedKeyboard)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("展开屏幕使用分离键盘")
                        Text("iPhone Duo 展开内屏时按键自动分列两侧，配双空格方便双手拇指打字")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("toggle-splitUnfoldedKeyboard")
            } header: {
                Text("折叠屏与大屏")
            } footer: {
                Text("合盖使用外屏时保持常规单块键盘；展开内屏后也可直接在键盘顶部工具栏一键切换分离或合并。")
            }

            Section {
                Toggle("按键音", isOn: settings.binding(\.keyClickSound))
                    .accessibilityIdentifier("toggle-keyClickSound")
                Toggle("触感反馈", isOn: settings.binding(\.haptics))
                    .accessibilityIdentifier("toggle-haptics")
            } header: {
                Text("按键")
            } footer: {
                Text("第三方键盘的按键音和触感反馈都需要打开「允许完全访问」才生效（设置 › 通用 › 键盘 › 键盘 › AI 拼音）。按键音还要看手机静音开关与系统「声音与触感」设置。改动立即保存，键盘下次出现时生效。")
            }
        }
        .navigationTitle("输入设置")
        .onAppear { phraseCount = PhraseStore.load().count }
        .task { voice.refresh() }
    }

    @ViewBuilder
    private var voiceModelAccessory: some View {
        if let progress = voice.downloadProgress {
            HStack(spacing: 8) {
                ProgressView(value: progress)
                    .frame(width: 72)
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } else {
            switch voice.modelStatus {
            case .installed:
                Label("已就绪", systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.green)
            case .downloading:
                HStack(spacing: 6) {
                    ProgressView()
                    Text("下载中")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            case .supported:
                Button("下载") {
                    voice.download()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            case .unsupported:
                Text("这台设备不支持")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case nil:
                ProgressView()
            @unknown default:
                Text("状态未知")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var microphoneAccessory: some View {
        switch voice.micPermission {
        case .granted:
            Text("已允许")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .undetermined:
            Button("允许麦克风") {
                voice.requestMicrophone()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        case .denied:
            Button("去设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        @unknown default:
            Text("未允许")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func fuzzyToggle(_ title: String, example: String, _ keyPath: WritableKeyPath<IMESettings, Bool>) -> some View {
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

/// 双拼方案列表：每一项一行键位说明，选中的打勾。
/// 全拼在最上面，其余七个方案与 Windows 版一一对应。
private struct ShuangpinSchemePicker: View {
    @Binding var selection: IMESettings.ShuangpinScheme

    var body: some View {
        List {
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
        }
        .navigationTitle("输入方案")
        .navigationBarTitleDisplayMode(.inline)
    }
}
