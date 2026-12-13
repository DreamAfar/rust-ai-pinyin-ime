import SwiftUI
import UIKit

/// 首页：键盘有没有添加、怎么添加、完全访问是什么、试打字。
struct HomeView: View {
    @EnvironmentObject private var keyboard: KeyboardInstallMonitor
    @State private var sample = ""
    @FocusState private var sampleFocused: Bool

    var body: some View {
        Form {
            Section {
                statusRow
            } footer: {
                Text("检测方式：读取系统「已添加键盘」的列表。iOS 只告诉 App 键盘有没有被添加，看不出你此刻用的是哪个键盘。")
            }

            Section("三步添加键盘") {
                step(1, "点下面的按钮，打开 AI 拼音的设置页，点进「键盘」。")
                step(2, "打开「AI 拼音」右边的开关。")
                step(3, "回到任意输入框，长按键盘左下角的地球键，选「AI 拼音」。")
                Button {
                    openSettings()
                } label: {
                    Label("打开设置", systemImage: "gearshape")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("openSettingsButton")
            }

            Section {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $sample)
                        .focused($sampleFocused)
                        .frame(minHeight: 120)
                        .scrollContentBackground(.hidden)
                        .accessibilityIdentifier("tryTextField")
                    if sample.isEmpty {
                        Text("点这里，试试 AI 拼音。打 nihao，点「你好」。")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
                if !sample.isEmpty {
                    Button("清空", role: .destructive) { sample = "" }
                }
            } header: {
                Text("试一试")
            } footer: {
                Text("键盘没有出现 AI 拼音时，长按地球键切换。")
            }
            Section {
                Text("中英文输入、完整词库和端侧 AI 选词都在本机运行，无需开启「允许完全访问」即可正常使用。")
                Text("开启后额外支持按键音、按键触感反馈，以及从键盘快捷面板跳转回本应用和同步面板开关。键盘不联网，无论是否开启，输入内容都只在本机处理。")
            } header: {
                Text("完全访问")
            } footer: {
                Text("设置路径：设置 › 通用 › 键盘 › 键盘 › AI 拼音 › 允许完全访问")
            }

        }
        .navigationTitle("AI 拼音")
        .scrollDismissesKeyboard(.interactively)
    }

    private var statusRow: some View {
        HStack(spacing: 12) {
            Image(systemName: keyboard.isAdded ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.title2)
                .foregroundStyle(keyboard.isAdded ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(keyboard.isAdded ? "键盘已添加" : "键盘还没有添加")
                    .font(.headline)
                Text(keyboard.isAdded ? "在任意输入框里切到 AI 拼音就能用。" : "按下面的三步添加。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("keyboardStatus")
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.accentColor))
            Text(text)
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
