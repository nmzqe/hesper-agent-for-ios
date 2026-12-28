import SwiftUI

struct ProviderListPage: View {
    @ObservedObject var store: ChatStore

    var body: some View {
        List {
            Section {
                // 第 62 条：原来自己画了一个箭头，加上系统的一共两个；渐变底的小方块也去掉。
                NavigationLink(value: SettingsRoute.providerTemplateCategories) {
                    // 第 225 条：没填完的留成草稿（原来"未完成不会留下配置"）。
                    SettingsPlainRow(title: "添加模型配置", subtitle: "没填完的会留成草稿，可以接着填", systemImage: "plus")
                }
            }

            Section("配置") {
                ForEach(store.settings.configurations) { configuration in
                    NavigationLink(value: SettingsRoute.providerDetail(configuration.id)) {
                        ProviderConfigRow(
                            configuration: configuration,
                            isActive: configuration.id == store.currentConversationConfiguration.id
                        )
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            store.deleteConfiguration(configuration)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            store.deleteConfiguration(configuration)
                        } label: {
                            Label("删除模型配置", systemImage: "trash")
                        }
                    }
                }
            }

            // 第 225 条：没填完的配置放在最下面的"草稿"组，点进去接着填。
            let drafts = store.keptConfigurationDrafts
            if !drafts.isEmpty {
                Section("草稿") {
                    ForEach(drafts, id: \.configuration.id) { draft in
                        NavigationLink(value: SettingsRoute.providerDetail(draft.configuration.id)) {
                            ProviderDraftRow(
                                configuration: draft.configuration,
                                missingFields: store.configurationDraftMissingFields(for: draft.configuration.id)
                            )
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.discardConfigurationDraft(draft.configuration.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                store.discardConfigurationDraft(draft.configuration.id)
                            } label: {
                                Label("删除草稿", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("模型配置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ProviderCreationPage: View {
    let onSelectCategory: (APIProtocolCategory) -> Void
    @State private var didSelectCategory = false

    var body: some View {
        // 第 62 条：普通列表（原来是带渐变的大卡片 + 两张方块卡片）。
        List {
            Section {
                ForEach(APIProtocolCategory.allCases) { category in
                    Button {
                        guard !didSelectCategory else { return }
                        didSelectCategory = true
                        onSelectCategory(category)
                    } label: {
                        HStack {
                            SettingsPlainRow(title: category.title, subtitle: "进入后填写并保存",
                                             systemImage: category == .chat ? "bubble.left.and.bubble.right" : "photo.on.rectangle")
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("选择配置用途")
            } footer: {
                Text("创建对话或图片生成配置，请求格式可在配置详情中选择。")
            }
        }
        .navigationTitle("添加模型配置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            didSelectCategory = false
        }
    }
}

private struct ProviderConfigRow: View {
    let configuration: APIConfiguration
    let isActive: Bool

    private var isMissing: Bool {
        configuration.localStorageState == .missing
    }

    /// 第 225 条：第二行只写模型名（原来是"请求格式 · 模型"）。
    private var configurationSummary: String {
        let model = ModelCatalog.displayTitle(
            for: configuration.model,
            configuration: configuration
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
        return model.isEmpty ? "未填模型" : model
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(
                systemName: isMissing
                    ? "exclamationmark.triangle.fill"
                    : configuration.protocolMode.category.configurationListIcon
            )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isMissing ? Color.orange : (isActive ? Color.accentColor : Color.secondary))
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 4) {
                Text(isMissing ? "供应商配置已丢失" : (configuration.name.isEmpty ? "未命名配置" : configuration.name))
                    .font(.body.weight(.medium))
                    .foregroundStyle(isMissing ? Color.orange : Color.primary)
                    .lineLimit(1)

                Text(
                    isMissing
                        ? "本地配置无法读取，请重新设置"
                        : configurationSummary
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if isMissing {
                Text("重新设置")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.orange)
            } else if isActive {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }
}

/// 第 225 条：草稿组里的一行："未命名 / 还差 ……"，右边"未完成"。
private struct ProviderDraftRow: View {
    let configuration: APIConfiguration
    let missingFields: [String]

    private var title: String {
        let name = configuration.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "未命名" : name
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: configuration.protocolMode.category.configurationListIcon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.secondary)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)

                Text(missingFields.isEmpty ? "已填完，点进去保存" : "还差 \(missingFields.joined(separator: "、"))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if !missingFields.isEmpty {
                Text("未完成")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
            }
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }
}

private extension APIProtocolCategory {
    /// 第 225 条：列表里统一用一种图标，对话是气泡，生图是照片（原来按厂商猜图标）。
    var configurationListIcon: String {
        switch self {
        case .chat: "text.bubble"
        case .imageGeneration: "photo"
        }
    }
}
