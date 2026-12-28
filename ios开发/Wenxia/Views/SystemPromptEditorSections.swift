import SwiftUI

struct SystemPromptEditorSections: View {
    @ObservedObject var store: ChatStore
    @Binding var text: String
    let editorMinHeight: CGFloat

    @State private var isTemplatePickerExpanded = false
    @State private var editingTemplate: PromptTemplate?
    @State private var isEditingSystemTemplate = false
    @State private var templateTitle = ""
    @State private var templateContent = ""
    @State private var shouldRestoreTemplatePickerExpansion = false

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedTemplateTitle: String {
        templateTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedTemplateContent: String {
        templateContent.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSaveTemplate: Bool {
        guard !trimmedTemplateTitle.isEmpty else {
            return false
        }

        if editingTemplate == nil {
            return !trimmedTemplateContent.isEmpty
        }

        if isEditingSystemTemplate {
            return true
        }

        return !trimmedTemplateContent.isEmpty
    }

    var body: some View {
        Group {
            Section("系统提示词") {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemGroupedBackground))

                    if text.isEmpty {
                        Text("输入当前对话的系统提示词…")
                            .font(.body)
                            .foregroundStyle(.secondary.opacity(0.72))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 13)
                            .allowsHitTesting(false)
                    }

                    TextEditor(text: $text)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(Color.clear)
                }
                .frame(minHeight: editorMinHeight)
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color(uiColor: .separator).opacity(0.28), lineWidth: 0.5)
                }

                Button {
                    beginCreating()
                } label: {
                    Label("保存提示词", systemImage: "tray.and.arrow.down")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(trimmedText.isEmpty)

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isTemplatePickerExpanded.toggle()
                    }
                } label: {
                    HStack {
                        Label("调用提示词", systemImage: "text.badge.plus")

                        Spacer()

                        Image(systemName: isTemplatePickerExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
            }

            if isEditingTemplateFormActive {
                Section(editingTemplate == nil ? "保存提示词" : "修改提示词") {
                    PromptTemplateInlineEditor(
                        title: $templateTitle,
                        content: $templateContent,
                        canSave: canSaveTemplate,
                        primaryButtonTitle: editingTemplate == nil ? "保存" : "更新",
                        onCancel: resetTemplateEditor,
                        onSave: commitTemplate
                    )
                }
                .transition(.opacity)
            }

            if isTemplatePickerExpanded {
                Section("调用提示词") {
                    ForEach(store.settings.systemPromptTemplates) { template in
                        PromptTemplatePickerRow(
                            title: template.title,
                            subtitle: template.content.isEmpty ? "清空当前系统提示词" : template.content,
                            systemImage: template.content.isEmpty ? "text.badge.xmark" : "text.quote"
                        )
                        .onTapGesture {
                            selectPromptText(template.content)
                        }
                        .contextMenu {
                            promptTemplateActions(for: template, isSystemTemplate: true)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            promptTemplateSwipeActions(for: template, isSystemTemplate: true)
                        }
                    }

                    ForEach(store.settings.promptTemplates) { template in
                        PromptTemplatePickerRow(
                            title: template.title,
                            subtitle: template.content,
                            systemImage: "text.quote"
                        )
                        .onTapGesture {
                            selectPromptText(template.content)
                        }
                        .contextMenu {
                            promptTemplateActions(for: template, isSystemTemplate: false)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            promptTemplateSwipeActions(for: template, isSystemTemplate: false)
                        }
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private var isEditingTemplateFormActive: Bool {
        editingTemplate != nil || !templateTitle.isEmpty || !templateContent.isEmpty
    }

    private func selectPromptText(_ promptText: String) {
        text = promptText
        withAnimation(.easeInOut(duration: 0.18)) {
            isTemplatePickerExpanded = false
        }
    }

    private func beginCreating() {
        shouldRestoreTemplatePickerExpansion = isTemplatePickerExpanded
        editingTemplate = nil
        isEditingSystemTemplate = false
        templateTitle = ""
        templateContent = text
        withAnimation(.easeInOut(duration: 0.18)) {
            isTemplatePickerExpanded = false
        }
    }

    private func beginEditing(_ template: PromptTemplate, isSystemTemplate: Bool) {
        shouldRestoreTemplatePickerExpansion = isTemplatePickerExpanded
        editingTemplate = template
        isEditingSystemTemplate = isSystemTemplate
        templateTitle = template.title
        templateContent = template.content
        withAnimation(.easeInOut(duration: 0.18)) {
            isTemplatePickerExpanded = false
        }
    }

    private func commitTemplate() {
        guard canSaveTemplate else {
            return
        }

        if let editingTemplate {
            if isEditingSystemTemplate {
                store.updateSystemPromptTemplate(editingTemplate, title: templateTitle, content: templateContent)
            } else {
                store.updatePromptTemplate(editingTemplate, title: templateTitle, content: templateContent)
            }
        } else {
            store.savePromptTemplate(title: templateTitle, content: templateContent)
        }

        resetTemplateEditor()
    }

    private func resetTemplateEditor() {
        editingTemplate = nil
        isEditingSystemTemplate = false
        templateTitle = ""
        templateContent = ""
        let shouldRestore = shouldRestoreTemplatePickerExpansion
        shouldRestoreTemplatePickerExpansion = false
        if shouldRestore {
            withAnimation(.easeInOut(duration: 0.18)) {
                isTemplatePickerExpanded = true
            }
        }
    }

    @ViewBuilder
    private func promptTemplateActions(for template: PromptTemplate, isSystemTemplate: Bool) -> some View {
        Button {
            beginEditing(template, isSystemTemplate: isSystemTemplate)
        } label: {
            Label("修改", systemImage: "pencil")
        }

        Button(role: .destructive) {
            deleteTemplate(template, isSystemTemplate: isSystemTemplate)
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    @ViewBuilder
    private func promptTemplateSwipeActions(for template: PromptTemplate, isSystemTemplate: Bool) -> some View {
        Button(role: .destructive) {
            deleteTemplate(template, isSystemTemplate: isSystemTemplate)
        } label: {
            Label("删除", systemImage: "trash")
        }

        Button {
            beginEditing(template, isSystemTemplate: isSystemTemplate)
        } label: {
            Label("修改", systemImage: "pencil")
        }
        .tint(.blue)
    }

    private func deleteTemplate(_ template: PromptTemplate, isSystemTemplate: Bool) {
        if isSystemTemplate {
            store.deleteSystemPromptTemplate(template)
        } else {
            store.deletePromptTemplate(template)
        }
    }
}

private struct PromptTemplatePickerRow: View {
    let title: String
    let subtitle: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

private struct PromptTemplateInlineEditor: View {
    @Binding var title: String
    @Binding var content: String
    let canSave: Bool
    let primaryButtonTitle: String
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("名称")
                    .font(.subheadline.weight(.semibold))

                TextField("请输入名称", text: $title)
                    .textInputAutocapitalization(.sentences)
                    .autocorrectionDisabled(false)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("内容")
                    .font(.subheadline.weight(.semibold))

                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemGroupedBackground))

                    if content.isEmpty {
                        Text("请输入提示词内容")
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .allowsHitTesting(false)
                    }

                    TextEditor(text: $content)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(Color.clear)
                }
                .frame(minHeight: 260)
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5)
                }
            }

            HStack(spacing: 12) {
                Button("取消", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)

                Button(primaryButtonTitle, action: onSave)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
                    .frame(maxWidth: .infinity)
            }

            Text("提示词会保存到本机，之后可在对话设置中调用。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }
}
