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
                Toggle("按键气泡", isOn: settings.binding(\.keyPreview))
                    .accessibilityIdentifier("toggle-keyPreview")
            } header: {
                Text("按键反馈")
            } footer: {
                Text("第三方键盘的按键音和触感反馈都需要打开「允许完全访问」才生效（设置 › 通用 › 键盘 › 键盘 › AI 拼音）。按键音还要看手机静音开关与系统「声音与触感」设置。「按键气泡」是按住按键时键上方弹出的放大提示，关掉后只保留键帽高亮，打字时少一层重绘。改动立即保存，键盘下次出现时生效。")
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
                Text("两种动作：\n\n**跟着键走的**只有一个 ——「数字与符号」：q 划出 1、a 划出 `、z 划出 @，一行一行对应下去（逗号划出句号、x 划出 . 也在这套里）。换个方向只是把它挪到上划或下划。\n\n**其余都是全局动作**：选了「退格」，这一页任意键划下去都是退格；选了「剪贴板」，划一下直接开剪贴板面板。\n\n「换行」和「回车」不一样：换行只往输入框写一个换行符，回车等于按回车键 —— 有些聊天软件会把回车当「发送」，想真换行就用换行。\n\n「全选」尽量选中输入框里的全文：先看宿主能不能直接设选区，不行就试宿主的「全选」编辑动作，再不行对短文本做组字高亮；都不行时把全文记下来，紧接着划「复制」「剪切」仍然有效。「复制」「剪切」默认作用于输入框里**已经选中**的文字（键盘没法自己选中一段），配合「全选」用；这两个动作和「粘贴」都需要「允许完全访问」。\n\n下划默认「无」：向下划本来是「滑到下一行继续选键」，一旦绑了动作就换不了键了。上下都绑同一个动作也可以，键帽上只标一次。\n\n删除键的划动手势（左右连续删除、上滑清空、下滑撤销）和地球键不受这里影响。改完下次弹出键盘生效。")
            }

            Section {
                Toggle("空格弧滑扇形菜单", isOn: settings.binding(\.spaceArcFanEnabled))
                    .accessibilityIdentifier("toggle-spaceArcFanEnabled")
                if settings.settings.spaceArcFanEnabled {
                    ForEach(0..<IMESettings.SwipeAction.defaultFanActions.count, id: \.self) { slot in
                        let ring = slot < 5 ? "内圈" : "外圈"
                        let index = slot % 5 + 1
                        Picker("\(ring)第 \(index) 格", selection: fanBinding(slot)) {
                            ForEach(IMESettings.SwipeAction.fanOptions, id: \.self) { action in
                                Text(action.title).tag(action)
                            }
                        }
                    }
                    Picker("格子不透明度", selection: settings.binding(\.spaceArcFanBackgroundPercent)) {
                        ForEach(Array(stride(from: 30, through: 100, by: 5)), id: \.self) { percent in
                            Text("\(percent)%").tag(percent)
                        }
                    }
                }
            } header: {
                Text("扇形菜单")
            } footer: {
                Text("按住空格键向上带弧度滑，弹出左右手镜像的两层五格菜单，松手落在哪一格就执行哪一格。内圈靠空格、外圈靠键盘顶部；右手向右偏、左手向左偏，纯竖直上滑不会弹。扇形菜单和上下滑共用同一套动作清单。改完下次弹出键盘生效。")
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
                Toggle(isOn: settings.binding(\.splitLandscapeKeyboard)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("横屏使用分离键盘")
                        Text("直板机横屏时按键分列左右两侧，底排配双空格；也可在横屏工具栏一键切换")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("toggle-splitLandscapeKeyboard")
            } header: {
                Text("屏幕")
            } footer: {
                Text("合盖使用外屏竖屏时保持常规单块键盘；展开内屏与横屏都可在键盘顶部工具栏一键切换分离或合并。")
            }
        }
        .navigationTitle("按键与手势")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 扇形菜单某一格的绑定：改一格就把整份动作表写回（保持十格）
    private func fanBinding(_ slot: Int) -> Binding<IMESettings.SwipeAction> {
        Binding(
            get: { settings.settings.spaceArcFanActions[slot] },
            set: { newValue in
                settings.update { config in
                    guard slot < config.spaceArcFanActions.count else { return }
                    config.spaceArcFanActions[slot] = newValue
                }
            })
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
                Toggle("快捷设置键", isOn: settings.binding(\.toolbarQuickSettings))
                    .accessibilityIdentifier("toggle-toolbarQuickSettings")
                Toggle("语音键", isOn: settings.binding(\.voiceInput))
                    .accessibilityIdentifier("toggle-voiceInput")
                Toggle("剪贴板键", isOn: settings.binding(\.toolbarClipboard))
                    .accessibilityIdentifier("toggle-toolbarClipboard")
                Toggle("常用语键", isOn: settings.binding(\.toolbarPhrase))
                    .accessibilityIdentifier("toggle-toolbarPhrase")
            } header: {
                Text("显示哪些按钮")
            } footer: {
                Text("键盘顶部那一排：最左边是快捷设置（齿轮），最右边是收起键盘，中间是状态文字；上面四个开关分别控制齿轮和排在收起键左边的三颗按钮。\n\n这些开关在键盘的快捷设置面板里也能改。关掉之后键盘里就没有对应入口了，尤其是关掉齿轮之后只能用这一页重新打开。")
            }
        }
        .navigationTitle("工具栏")
        .navigationBarTitleDisplayMode(.inline)
    }
}
