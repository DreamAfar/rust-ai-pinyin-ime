# iOS 整句输入样式实现清单

目标：iOS 键盘提供与 Windows 端同源的星语式整句候选表现（词块语义色 + 置信度 + 焦点块备选），并能在键盘快捷设置里与经典候选栏切换。交互遵循方案 A：字母/拼音行 → 词块行常驻，备选轨按需浮出，键盘高度不变。

## 0. 现状核对（已读源码）

- `CandidateWindowViewModel.candidate_blocks` 已带 `CandidateBlockView { text,start,end,confidence,alternatives[{text,confidence,from}],pinned,focused,corrected,uncertain }`，但 FFI 的 `ViewOut` 精简时没有输出，Swift 的 `IMEView` 也无从解码。
- 引擎已有 `KeySession::pick_nova_choice(visible_idx,start,end,from,alt_text)`：覆盖整段则直接上屏，否则锁段重算；FFI 尚未导出。
- iOS 顶部条固定高度：竖屏 56pt（音节行 18 + 候选行 37），横屏 46pt（15 + 30）；`KeyboardRootView.layoutSubviews()` 统一布局，所有子视图 frame 在 bounds 内。
- 快捷设置是 4 列磁贴网格（`QuickSettingsPanelView`），新样式做成一格循环切换（经典候选 ↔ 整句星语），无需新增页面。

## 1. FFI 数据通路（Rust）

- [ ] `crates/ime-ffi/src/view.rs`：新增 `CandidateBlockOut` / `BlockAlternativeOut`，`ViewOut` 增 `candidate_blocks`（按可见候选一一对应，字段 `text,start,end,confidence,alternatives,pinned,focused,corrected,uncertain`）。
- [ ] `crates/ime-ffi/src/lib.rs`：导出 `ime_engine_pick_nova_choice(engine, visible_idx, start, end, from, alt_text)`，内部以 CStr 取备选文字，调 `session.pick_nova_choice`，走 `finish()` 返回动作信封；参数越界返回当前视图不 panic。
- [ ] ABI 版本 5 → 6（新增函数，不删旧函数），同步 `crates/ime-ffi/include/ime_ffi.h` 注释与声明。
- [ ] Rust 单测：词块 JSON 含备选与 `from`；pick FFI 锁段后视图更新。

## 2. Swift 数据层

- [ ] `Keyboard/Engine/IMEEngine.swift`：新增 `IMECandidateBlock` / `IMECandidateAlternative`（`Decodable, Equatable`），`IMEView.candidateBlocks`；`IMEEngine` 协议加 `pickNovaChoice(...)`。
- [ ] `RustEngine.swift` 实现新接口；`MockEngine.swift` 补同签名占位（返回当前视图）。
- [ ] `Shared/IMESettings.swift`：新增 `CandidateStyle { case classic, nova }`，字段 `candidateStyle`（默认 classic），`init(from:)` 逐字段容错解码。

## 3. UI 与交互

- [ ] 新增 `Keyboard/UI/NovaCandidatePanelView.swift`：
  - 词块行复用现有候选行高度，横向滚动；按 `pinned/corrected/uncertain/focused` 上语义色，候选文字下方小号等宽数字显示置信度百分比。
  - 点词块展开该块备选浮层（覆盖音节行+候选行，不增加键盘高度）；浮层内每格显示备选词 + 置信度，点格回调 `pickNovaChoice`。
  - 点面板外/再次点同一块收起浮层；焦点块备选为空时不弹。
- [ ] `Keyboard/UI/KeyboardTheme.swift`：加词块语义色与备选浮层底色（浅/深两套，与 Windows 主题同源色值）。
- [ ] `KeyboardRootView.swift`：懒加载 `novaBar` 与备选浮层，frame 与候选行对齐；`isNovaStyle` 切换时决定显示 `bar` 还是 `novaBar`，两者不同时可见。
- [ ] `KeyboardViewController.swift`：`render()` 按 `settings.candidateStyle` 给面板喂 `view.candidateBlocks`；实现面板 delegate（点块、点备选、收起）；切换样式后立即重排顶部条。
- [ ] `QuickSettingsPanelView.swift`：新增 `.candidateStyle` 磁贴（标题随当前样式显示「经典候选 / 整句星语」，图标区分），`didToggle` 里循环切换并保存。
- [ ] `platforms/ios/project.yml`：把新 Swift 文件加入键盘 target sources（测试 target 只需在引用到时加入）。

## 4. 验收标准

1. 快捷设置点「候选样式」可在两态间循环；切到「整句星语」后候选行变为词块样式，再切回恢复经典候选栏。
2. Nova 模式下打字能看到按语义上色的词块与百分比；焦点块点开后备选浮层出现，点备选后该段被锁定并整句重算。
3. 展开/收起备选不改变键盘总高度，不出现负坐标 frame；横屏、分离键盘同样成立。
4. 经典样式下行为与改动前逐项一致（含长按删词、展开网格、AI 后到刷新）。
5. `cargo test -p ime-ffi` 与 `cargo check -p ime-ffi -p ime-tsf-win --all-targets` 通过；iOS 工程在 Xcode 下生成并编译通过（本机 Windows 没有 Swift / Xcode 工具链，需在 macOS 执行）：
   ```bash
   cd platforms/ios
   ./scripts/build-rust.sh        # FFI 改了必须重建 ImeFFI.xcframework 和头文件
   xcodegen generate
   xcodebuild -project AIPinyin.xcodeproj -scheme AIPinyin \
     -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
   xcodebuild test -project AIPinyin.xcodeproj -scheme AIPinyin \
     -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 16' \
     -only-testing:AIPinyinTests
   ```

## 5. 风险与边界

- 备选浮层与空格弧滑扇形菜单同属顶部浮层：两者不能同时出现，扇形弹出时先收起备选。
- 无 Nova 模型/非 Nova 模式时 `candidate_blocks` 为空：整句样式退化为只显示首选整句文本，不显示空词块。
- `from` 是句内字符下标，交给 FFI 前要夹到 `[block.start, block.end)`，否则引擎会忽略并回退到块首。
- FFI 是新增函数，旧版 xcframework 替换后必须重新 `scripts/build-rust.sh` 生成头文件与 framework，否则 Swift 链接不过。

## 6. 扇形菜单改焦点块备选（已实现）

- `KeyboardView.Config.arcFanTitles`：非空时十格显示焦点块备选而非动作表；新增三个 delegate（高亮格、选中格、取消）带 slot，默认空实现不破坏测试。
- `applyArcFan` 按 `choiceMode` 分流：候选态高亮 → 预览回调，抬手落格 → 替换回调，落空 → 取消回调；状态胶囊显示备选文字。
- 控制器 `render()` 只在「整句样式 + 组合中 + 焦点块有备选」时填 `arcFanTitles`（补足 10 格），并建立 `arcFanChoices` 的 slot→(块,备选) 映射；无焦点块 / 经典样式时保持原动作菜单。
- 滑格预览走 `NovaCandidatePanelView.preview(block:text:)`，只改显示；松手才调 `input.pickNovaChoice` 落库，取消则还原。空格手势与触控板由 `arcFanResolver` 判向互斥。
- **边界**：iOS 仍是 `Traditional` 候选模式（焦点 = `active_syllable_index`），星语整句语义（光标左侧、句尾无焦点）需给 FFI 加 `candidate_mode` 配置，未做。

## 7. 后续（本次不做）

- 快捷设置里编辑主题样式参数（Windows 已做，iOS 另排）。
- `candidate_mode` 切到星语整句语义。
