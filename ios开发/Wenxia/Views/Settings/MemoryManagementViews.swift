import SwiftUI

struct MemoryManagementLinkLabel: View {
    let count: Int

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "brain.head.profile")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.indigo)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 3) {
                Text("管理记忆")
                    .foregroundStyle(.primary)
                Text(count == 0 ? "查看、新增和编辑长期记忆" : "已保存 \(count) 条长期记忆")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct MemoryManagementPage: View {
    @ObservedObject var store: ChatStore
    @State private var editorTarget: MemoryEditorTarget?
    @State private var deletionTarget: PersistentMemoryItem?
    @State private var errorMessage: String?

    var body: some View {
        List {
            if store.persistentMemories.isEmpty {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 34, weight: .medium))
                            .foregroundStyle(Color.indigo)
                            .frame(width: 64, height: 64)

                        Text("还没有长期记忆")
                            .font(.headline)

                        Text("可以手动添加，也可以在对话中让模型按规则整理。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)

                        Button {
                            editorTarget = .create
                        } label: {
                            Label("添加记忆", systemImage: "plus")
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                }
            } else {
                Section {
                    ForEach(store.persistentMemories) { item in
                        Button {
                            editorTarget = .edit(item)
                        } label: {
                            MemoryManagementRow(item: item)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                deletionTarget = item
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text("长期记忆")
                } footer: {
                    Text("点按任意一条即可查看和编辑；向左轻扫可以删除。")
                }
            }
        }
        .navigationTitle("记忆管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editorTarget = .create
                } label: {
                    Label("添加记忆", systemImage: "plus")
                }
            }
        }
        .onAppear {
            store.reloadPersistentMemories()
            if let message = store.memoryManagementErrorMessage {
                errorMessage = message
            }
        }
        .sheet(item: $editorTarget, onDismiss: {
            store.reloadPersistentMemories()
        }) { target in
            MemoryEditorSheet(store: store, item: target.item)
        }
        .confirmationDialog(
            "删除这条记忆？",
            isPresented: Binding(
                get: { deletionTarget != nil },
                set: { if !$0 { deletionTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                guard let deletionTarget else { return }
                if !store.deletePersistentMemory(id: deletionTarget.id) {
                    errorMessage = store.memoryManagementErrorMessage
                }
                self.deletionTarget = nil
            }
            Button("取消", role: .cancel) {
                deletionTarget = nil
            }
        } message: {
            Text(deletionTarget?.content ?? "")
        }
        .alert(
            "无法完成操作",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) {
                errorMessage = nil
            }
        } message: {
            Text(errorMessage ?? "未知错误")
        }
    }
}

private struct MemoryManagementRow: View {
    let item: PersistentMemoryItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "text.quote")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.indigo)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 6) {
                Text(item.content)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)

                Text(timestampText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.tertiary)
                .padding(.top, 10)
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var timestampText: String {
        guard let date = item.updatedAt ?? item.createdAt else {
            return ""
        }
        return "更新于 \(chineseMemoryTimestamp(date))"
    }
}

private enum MemoryEditorTarget: Identifiable {
    case create
    case edit(PersistentMemoryItem)

    var id: String {
        switch self {
        case .create:
            return "create"
        case .edit(let item):
            return item.id.uuidString
        }
    }

    var item: PersistentMemoryItem? {
        switch self {
        case .create:
            return nil
        case .edit(let item):
            return item
        }
    }
}

private struct MemoryEditorSheet: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    let item: PersistentMemoryItem?
    @State private var content: String
    @State private var isConfirmingDeletion = false
    @State private var errorMessage: String?

    init(store: ChatStore, item: PersistentMemoryItem?) {
        self.store = store
        self.item = item
        _content = State(initialValue: item?.content ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $content)
                        .frame(minHeight: 150)
                } header: {
                    Text("记忆内容")
                } footer: {
                    HStack {
                        Text("使用简短、明确、对未来对话有帮助的陈述。")
                        Spacer()
                        Text("\(content.count)/300")
                            .foregroundStyle(content.count > 300 ? Color.red : Color.secondary)
                    }
                }

                if let item {
                    Section("记录信息") {
                        if let createdAt = item.createdAt {
                            LabeledContent("创建时间") {
                                Text(chineseMemoryTimestamp(createdAt))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let updatedAt = item.updatedAt {
                            LabeledContent("更新时间") {
                                Text(chineseMemoryTimestamp(updatedAt))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Section {
                        Button("删除这条记忆", role: .destructive) {
                            isConfirmingDeletion = true
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            }
            .navigationTitle(item == nil ? "添加记忆" : "编辑记忆")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        save()
                    }
                    .disabled(trimmedContent.isEmpty || content.count > 300)
                }
            }
            .confirmationDialog("删除这条记忆？", isPresented: $isConfirmingDeletion, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    delete()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(item?.content ?? "")
            }
            .alert(
                "无法保存",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("好", role: .cancel) {
                    errorMessage = nil
                }
            } message: {
                Text(errorMessage ?? "未知错误")
            }
        }
    }

    private var trimmedContent: String {
        content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        let succeeded: Bool
        if let item {
            succeeded = store.updatePersistentMemory(id: item.id, content: trimmedContent)
        } else {
            succeeded = store.addPersistentMemory(trimmedContent)
        }

        if succeeded {
            dismiss()
        } else {
            errorMessage = store.memoryManagementErrorMessage
        }
    }

    private func delete() {
        guard let item else { return }
        if store.deletePersistentMemory(id: item.id) {
            dismiss()
        } else {
            errorMessage = store.memoryManagementErrorMessage
        }
    }
}

private func chineseMemoryTimestamp(_ date: Date) -> String {
    let components = Calendar.autoupdatingCurrent.dateComponents(
        [.year, .month, .day, .hour, .minute],
        from: date
    )
    guard let year = components.year,
          let month = components.month,
          let day = components.day,
          let hour = components.hour,
          let minute = components.minute else {
        return "时间未知"
    }
    return String(format: "%04d年%d月%d日 %02d:%02d", year, month, day, hour, minute)
}
