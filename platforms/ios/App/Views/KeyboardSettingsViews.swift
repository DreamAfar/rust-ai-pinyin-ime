import SwiftUI

/// 按键与手势：按下去有什么反馈，划出去做什么，以及大屏上的键盘形态。
struct KeyAndGestureSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        Form {
            Section {
                Toggle("按键音", isOn: settings.binding(\.keyClickSound))
                    .accessibilityIdentifier("toggle-keyClickSound")
                Toggle("触感反馈", isOn: settings.binding(\.haptics))
                    .accessibilityIdentifier("toggle-haptics")
            } header: {
                Text("按键反馈")
            } footer: {
                Text("第三方键盘的按键音和触感反馈都需要打开「允许完全访问」才生效（设置 › 通用 › 键盘 › 键盘 › AI 拼音）。按键音还要看手机静音开关与系统「声音与触感」设置。改动立即保存，键盘下次出现时生效。")
            }

            Section {
                Picker("上划", selection: settings.binding(\.swipeUpAction)) {
                    ForEach(IMESettings.SwipeAction.pickerOrder, id: \.self) { action in
                        Text(action.title).tag(action)
                    }
                }
                .accessibilityIdentifier("picker-swipeUpAction")
                Picker("下划", selection: settings.binding(\.swipeDownAction)) {
                    ForEach(IMESettings.SwipeAction.pickerOrder, id: \.self) { action in
                        Text(action.title).tag(action)
                    }
                }
                .accessibilityIdentifier("picker-swipeDownAction")
            } header: {
                Text("字母键划动")
            } footer: {
                Text("「数字与符号」就是字母键上那套固定的符号映射：q 划出 1、a 划出 `、z 划出 @，一行一行对应下去（逗号划出句号、x 划出 . 也在这套里）。只有这一套，换个方向只是把它挪到上划或下划；两个方向都选「无」就整个关掉。\n\n下划默认「无」：向下划本来是「滑到下一行继续选键」，一旦绑了动作就换不了键了。上下都绑同一套也可以，只是键帽上只标一次。\n\n删除键的划动手势（左右连续删除、上滑清空、下滑撤销）不受这里影响。改完下次弹出键盘生效。")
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
                Text("屏幕")
            } footer: {
                Text("合盖使用外屏时保持常规单块键盘；展开内屏后也可直接在键盘顶部工具栏一键切换分离或合并。")
            }
        }
        .navigationTitle("按键与手势")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 候选栏：候选词长什么样。
struct CandidateBarSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        Form {
            Section {
                Picker("候选词大小", selection: settings.binding(\.candidateFontScale)) {
                    ForEach(IMESettings.CandidateFontScale.pickerOrder, id: \.self) { scale in
                        Text(scale.title).tag(scale)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("picker-candidateFontScale")
            } header: {
                Text("字号")
            } footer: {
                Text("「标准」是竖屏 20pt、横屏 17pt。候选栏高度是固定的，选「大」之后较长的词会更容易被挤到下一屏。")
            }

            Section {
                Toggle(isOn: settings.binding(\.emojiCandidates)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("候选里显示表情")
                        Text("打 mao，「猫」后面跟着 🐈 🐱")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("toggle-emojiCandidates")
            } footer: {
                Text("表情来自 Unicode CLDR 的中文表情注释，中文词和 ok、lol 这类英文词后面都有。选中表情只上屏表情，不记进个人词库。")
            }

            Section {
                Picker("音节栏显示", selection: settings.binding(\.syllableDisplay)) {
                    ForEach(IMESettings.SyllableDisplay.pickerOrder, id: \.self) { display in
                        Text(display.title).tag(display)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("picker-syllableDisplay")
            } header: {
                Text("音节栏")
            } footer: {
                Text("候选栏上面那条显示的就是它。\n\n双拼下「按键」是你敲的键（打「沙」是 ua），「拼音」是它对应的读音（sha）。全拼下两者一样。\n\n键盘里也能改：工具栏齿轮 ›「按键音节 / 拼音音节」。")
            }
        }
        .navigationTitle("候选栏")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 工具栏：键盘顶部那一排显示哪几颗按钮。
struct ToolbarSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        Form {
            Section {
                Toggle("语音键", isOn: settings.binding(\.voiceInput))
                    .accessibilityIdentifier("toggle-voiceInput")
                Toggle("剪贴板键", isOn: settings.binding(\.toolbarClipboard))
                    .accessibilityIdentifier("toggle-toolbarClipboard")
                Toggle("常用语键", isOn: settings.binding(\.toolbarPhrase))
                    .accessibilityIdentifier("toggle-toolbarPhrase")
            } header: {
                Text("显示哪些按钮")
            } footer: {
                Text("键盘顶部那一排：最左边是快捷设置（齿轮），最右边是收起键盘，中间的状态文字和这两颗始终都在。上面三个开关管的是排在收起键左边的那几颗。\n\n关掉之后键盘里就没有对应入口了，要用回来只能回到这一页重新打开。")
            }
        }
        .navigationTitle("工具栏")
        .navigationBarTitleDisplayMode(.inline)
    }
}
