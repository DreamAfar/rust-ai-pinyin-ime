import AVFAudio
import Speech
import SwiftUI
import UIKit

/// 语音输入：麦克风键、AI 整理、离线模型、麦克风权限。
struct VoiceSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var voice: VoiceModelMonitor
    @EnvironmentObject private var apple: AppleModelMonitor
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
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
            } header: {
                Text("识别")
            } footer: {
                Text("键盘顶部那颗麦克风在「键盘 › 工具栏」里开关。\n\n点它就能直接说话，不用跳出当前 App。语音全部在这台 iPhone 上用 Apple 端侧语音模型识别，录音不会上传；需要为 AI 拼音打开「允许完全访问」。还会参考你的个人词库（常打的人名、专有名词）提高识别准确率，并纠正同音字。")
            }

            Section {
                HStack {
                    Text("离线语音模型（普通话）")
                    Spacer()
                    modelAccessory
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
                Text("模型与权限")
            }
        }
        .navigationTitle("语音输入")
        .navigationBarTitleDisplayMode(.inline)
        .task { voice.refresh() }
    }

    @ViewBuilder
    private var modelAccessory: some View {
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
}
