import SwiftUI

// 第 69 条（10-23）：原来这里还有一页"默认模型"（`DefaultModelPage`），设置里早就没有入口、和聊天标题上点模型名弹出来的
// 是同一个列表，删掉了。

struct ModelListContent: View {
    @ObservedObject var store: ChatStore
    let currentProviderOnly: Bool
    let searchText: String
    let dismissOnSelect: (() -> Void)?
    let initialScrollTargetID: UUID?
    @AppStorage("modelPickerCollapsedProviderIDs") private var collapsedProviderIDList = ""
    @State private var collapsedProviders: Set<UUID> = []
    @State private var didScrollInitialTarget = false

    private var groups: [ProviderModelGroup] {
        let currentConfigurationID = store.currentConversationConfiguration.id
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        return ModelCatalog.groupedConfigurations(store.settings.configurations).compactMap { group in
            guard !currentProviderOnly || group.configurationID == currentConfigurationID else {
                return nil
            }

            let models = group.models.filter { option in
                query.isEmpty
                    || group.providerName.localizedCaseInsensitiveContains(query)
                    || option.title.localizedCaseInsensitiveContains(query)
                    || option.value.localizedCaseInsensitiveContains(query)
            }

            guard !models.isEmpty else {
                return nil
            }

            return ProviderModelGroup(
                configurationID: group.configurationID,
                providerName: group.providerName,
                systemImage: group.systemImage,
                configurations: group.configurations,
                models: models
            )
        }
    }

    private var providerIDs: [UUID] {
        ModelCatalog.groupedConfigurations(store.settings.configurations).map(\.configurationID)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12, pinnedViews: []) {
                    if groups.isEmpty {
                        ContentUnavailableView(
                            "没有找到模型",
                            systemImage: "magnifyingglass",
                            description: Text("请更换搜索词，或先在模型配置中添加模型。")
                        )
                        .padding(.top, 48)
                    } else {
                        ForEach(groups) { group in
                            VStack(spacing: 0) {
                                providerHeader(group)

                                if !collapsedProviders.contains(group.configurationID) {
                                    ForEach(group.models) { option in
                                        Button {
                                            select(group: group, option: option)
                                        } label: {
                                            ModelPickerRow(
                                                provider: group,
                                                option: option,
                                                isSelected: isSelected(group: group, option: option)
                                            )
                                        }
                                        .buttonStyle(.plain)

                                        if option.id != group.models.last?.id {
                                            Divider()
                                                .padding(.leading, 64)
                                        }
                                    }
                                }
                            }
                            .id(group.configurationID)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .stroke(Color.primary.opacity(0.05), lineWidth: 1)
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
                .padding(.vertical, 16)
            }
            .onAppear {
                scrollInitialTargetIfNeeded(proxy)
            }
            .onChange(of: groups.map(\.configurationID)) { _, _ in
                scrollInitialTargetIfNeeded(proxy)
            }
        }
        .onAppear(perform: loadCollapsedProviders)
        .onChange(of: providerIDs) { _, _ in
            loadCollapsedProviders()
        }
    }

    private func providerHeader(_ group: ProviderModelGroup) -> some View {
        Button {
            if collapsedProviders.contains(group.configurationID) {
                collapsedProviders.remove(group.configurationID)
            } else {
                collapsedProviders.insert(group.configurationID)
            }
            saveCollapsedProviders(collapsedProviders)
        } label: {
            let isSelectedProvider = group.configurationID == store.currentConversationConfiguration.id

            HStack(spacing: 10) {
                Image(systemName: collapsedProviders.contains(group.configurationID) ? "chevron.right" : "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)

                Circle()
                    .fill(isSelectedProvider ? Color.accentColor : Color.clear)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)

                Image(systemName: group.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 26)

                Text(group.providerName)
                    .font(.headline)
                    .foregroundStyle(.primary)

                Spacer()

                Text("\(group.models.count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func scrollInitialTargetIfNeeded(_ proxy: ScrollViewProxy) {
        guard !didScrollInitialTarget,
              let initialScrollTargetID,
              groups.contains(where: { $0.configurationID == initialScrollTargetID }) else {
            return
        }

        didScrollInitialTarget = true
        DispatchQueue.main.async {
            proxy.scrollTo(initialScrollTargetID, anchor: .top)
        }
    }

    private func loadCollapsedProviders() {
        let validProviderIDs = Set(providerIDs)
        let stored = Self.providerIDSet(from: collapsedProviderIDList)
        let validCollapsedProviders = stored.intersection(validProviderIDs)
        collapsedProviders = validCollapsedProviders

        if validCollapsedProviders != stored {
            saveCollapsedProviders(validCollapsedProviders)
        }
    }

    private func saveCollapsedProviders(_ providers: Set<UUID>) {
        collapsedProviderIDList = providers
            .map(\.uuidString)
            .sorted()
            .joined(separator: "\n")
    }

    private static func providerIDSet(from value: String) -> Set<UUID> {
        Set(
            value
                .split { character in
                    character == "\n" || character == ","
                }
                .compactMap { UUID(uuidString: String($0)) }
        )
    }

    private func isSelected(group: ProviderModelGroup, option: ProviderModelOption) -> Bool {
        store.currentConversationConfiguration.id == group.configurationID
            && store.currentConversationConfiguration.model == option.value
    }

    private func select(group: ProviderModelGroup, option: ProviderModelOption) {
        if let existing = group.configurations.first(where: { $0.model == option.value }) {
            guard store.selectConfiguration(existing) else {
                return
            }
            store.ensureParameterProbe(for: existing)
            dismissOnSelect?()
            return
        }

        guard let representative = group.configurations.first else {
            return
        }

        let selected = store.configurationSelectingModel(option.value, in: representative)
        guard store.selectConfiguration(selected) else {
            return
        }
        store.ensureParameterProbe(for: selected)
        dismissOnSelect?()
    }
}

private struct ModelPickerRow: View {
    let provider: ProviderModelGroup
    let option: ProviderModelOption
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: provider.systemImage)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .frame(width: 34, height: 34)
                .background(
                    (isSelected ? Color.accentColor : Color.secondary).opacity(0.09),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )

            ModelOptionBody(option: option)

            Spacer()

            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isSelected ? Color.accentColor : Color(.tertiaryLabel))
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 64)
        .contentShape(Rectangle())
        .background(isSelected ? Color.accentColor.opacity(0.055) : Color.clear)
    }
}

/// 编辑配置里的一个模型。第 303 条（11-30 照原型）：选中的那个名字加粗、右边打勾，整行浅底由外面那一行画（连"…"一起）。
struct ModelOptionRow: View {
    let option: ProviderModelOption
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            ModelOptionBody(option: option, emphasized: isSelected)
            Spacer()
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("已选")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct ModelOptionBody: View {
    let option: ProviderModelOption
    var emphasized = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(option.title)
                .font(.body.weight(emphasized ? .semibold : .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            HStack(spacing: 8) {
                if option.supportsReasoning {
                    Label("推理", systemImage: "lightbulb")
                }
                if option.supportsVision {
                    Label("视觉", systemImage: "eye")
                }
                if option.supportsTools {
                    Label("工具", systemImage: "wrench")
                }
                if option.supportsWebSearch {
                    Label("联网", systemImage: "network")
                }
                if let contextLimit = option.contextLimit {
                    Label(contextLimit, systemImage: "rectangle.stack")
                }
                if let outputLimit = option.outputLimit {
                    Label(outputLimit, systemImage: "arrowshape.turn.up.right")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}
