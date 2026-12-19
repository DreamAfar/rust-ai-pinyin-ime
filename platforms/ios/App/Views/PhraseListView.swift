import SwiftUI

/// 常用语：自定义短语 + 可选的隐私别名。
///
/// 键盘里只读（键盘扩展对 App Group 只读），所以增删改都在这里做。
/// 设了别名的短语在键盘面板里只显示别名，正文不上屏 —— 旁边有人看着也读不出来。
struct PhraseListView: View {
    @State private var phrases: [Phrase] = PhraseStore.load()
    @State private var draft: Draft?
    @State private var saveError: String?

    var body: some View {
        List {
            Section {
                if phrases.isEmpty {
                    Text("还没有常用语。点右上角「新增」加一条，比如邮箱、地址、收货信息。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(phrases) { phrase in
                    // 不用 Button 包一层：List 里整行 Button 会把「滑动删除」和拖动排序的手势抢掉
                    row(for: phrase)
                        .contentShape(Rectangle())
                        .onTapGesture { draft = Draft(phrase) }
                }
                .onDelete(perform: delete)
                .onMove(perform: move)
            } footer: {
                Text("设了「别名」的常用语，键盘里只显示别名，正文不会出现在屏幕上；点它照样输入正文。别名留空就显示正文本身。")
            }
        }
        .navigationTitle("常用语")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    draft = Draft()
                } label: {
                    Label("新增", systemImage: "plus")
                }
                .accessibilityIdentifier("add-phrase")
            }
        }
        .sheet(item: $draft) { draft in
            PhraseEditorSheet(draft: draft) { saved in
                upsert(saved)
            }
        }
        .alert("常用语没有保存", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } })
        ) {
            Button("好") { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private func row(for phrase: Phrase) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if phrase.hasAlias {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(phrase.displayTitle)
                    .foregroundStyle(.primary)
            }
            if phrase.hasAlias {
                // 有别名时这里也不显示正文：这一页可能被别人看到，隐私要在每一处守住
                Text("正文已隐藏")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 增删改

    private func upsert(_ phrase: Phrase) {
        if let index = phrases.firstIndex(where: { $0.id == phrase.id }) {
            phrases[index] = phrase
        } else {
            phrases.append(phrase)
        }
        persist()
    }

    private func delete(at offsets: IndexSet) {
        phrases.remove(atOffsets: offsets)
        persist()
    }

    private func move(from source: IndexSet, to destination: Int) {
        phrases.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    private func persist() {
        do {
            try PhraseStore.save(phrases)
            // 存盘时会被清洗（去空白、丢空正文、截断到上限），读回来才是真正生效的内容
            phrases = PhraseStore.load()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

// MARK: - 编辑草稿

/// 编辑中的一条。`id` 保留原短语的 id，新增时是新的 UUID
private struct Draft: Identifiable {
    let id: UUID
    var text: String
    var alias: String

    init() {
        id = UUID()
        text = ""
        alias = ""
    }

    init(_ phrase: Phrase) {
        id = phrase.id
        text = phrase.text
        alias = phrase.alias ?? ""
    }

    var phrase: Phrase {
        Phrase(id: id, text: text, alias: alias)
    }

    var isValid: Bool { phrase.isValid }
}

private struct PhraseEditorSheet: View {
    @State var draft: Draft
    let onSave: (Phrase) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?

    private enum Field { case text, alias }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("要输入的文字", text: $draft.text, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($focus, equals: .text)
                        .accessibilityIdentifier("phrase-text")
                } header: {
                    Text("正文")
                } footer: {
                    Text("点常用语时实际输入的内容。")
                }

                Section {
                    TextField("留空则不设别名", text: $draft.alias)
                        .focused($focus, equals: .alias)
                        .accessibilityIdentifier("phrase-alias")
                } header: {
                    Text("别名（可选）")
                } footer: {
                    Text("填了别名之后，键盘里只显示别名，正文不显示。适合不想让人看到的地址、验证信息之类。")
                }
            }
            .navigationTitle(draft.text.isEmpty ? "新增常用语" : "编辑常用语")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(draft.phrase)
                        dismiss()
                    }
                    .disabled(!draft.isValid)
                    .accessibilityIdentifier("save-phrase")
                }
            }
            .onAppear { focus = .text }
        }
    }
}
