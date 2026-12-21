import SwiftUI
import UIKit

struct ProviderDetailPage: View {
    @ObservedObject var store: ChatStore
    let configurationID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var isShowingAPIKey = false
    @State private var isFetchingModels = false
    @State private var isRefreshingExistingModels = false
    @State private var modelFetchMessage: String?
    @State private var probedModels: [DiscoveredModel] = []
    @State private var isShowingModelSelection = false
    @State private var isShowingProtocolSelection = false
    @State private var isShowingMemoryModeSelection = false
    @State private var draftSaveMessage: String?
    @State private var isConfirmingDelete = false
    /// 第 276 条：进来时的原样，顶上"取消"照它退回。
    @State private var entrySnapshot: ConfigurationEditSnapshot?
    // 第 225 条"测试模型"：结果只在配置没再改过时显示（快照 + Key 对得上）。
    @State private var modelTestTask: Task<Void, Never>?
    @State private var modelTestGeneration = UUID()
    @State private var isTestingModel = false
    @State private var modelTestResult: (snapshot: APIConfiguration, apiKey: String, outcome: ModelTestOutcome)?
    @State private var isShowingModelTestDetails = false
    // Model discovery is deliberately owned by the detail view.  A request
    // may outlive the network round-trip after the user navigates away, so we
    // keep a cancellable handle and a generation token.  The token is the
    // final guard against a response that races cancellation and arrives on a
    // recycled detail view.
    @State private var modelFetchTask: Task<Void, Never>?
    @State private var modelFetchGeneration = UUID()

    private var isDraft: Bool {
        store.isConfigurationDraft(configurationID)
    }

    private var configuration: APIConfiguration {
        store.configurationDraft(for: configurationID)
            ?? store.settings.configurations.first { $0.id == configurationID }
            ?? store.activeConfiguration
    }

    private var draftMissingFields: [String] {
        store.configurationDraftMissingFields(for: configurationID)
    }

    private var providerName: String {
        ModelCatalog.providerName(for: configuration)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                if configuration.localStorageState == .missing {
                    MissingProviderConfigurationNotice()
                }

                // 第 225 条：顶上那张大卡片去掉；提示框两行（"未完成配置" / "还差：……"），填完就不显示。
                if isDraft, !draftMissingFields.isEmpty || draftSaveMessage != nil {
                    ConfigurationDraftNotice(
                        missingFields: draftMissingFields,
                        saveMessage: draftSaveMessage
                    )
                }

                ProviderSettingsSection(title: "基本信息") {
                    ProviderTextFieldRow(
                        title: "配置名称",
                        placeholder: "给这个配置起一个容易识别的名字",
                        text: configBinding(\.name)
                    )
                }

                // 第 225 条：卡片下面那段说明去掉（选格式那一页已经写了"不代表官方连接或合作关系"）；"配置用途"那行去掉。
                ProviderSettingsSection(title: "连接") {
                    VStack(spacing: 0) {
                        ProviderTextFieldRow(
                            title: "Base URL",
                            // 第 201 条（11-15 用户："这个url和模型示例都去掉 或者改成 请输入baseurl和请输入模型id"）：不放示例地址。
                            placeholder: "请输入 Base URL",
                            text: configBinding(\.baseURL),
                            keyboardType: .URL
                        )

                        ProviderCardDivider()

                        // 第 225 条：请求格式一行："请求格式 …… 未选择 >"。
                        Button {
                            isShowingProtocolSelection = true
                        } label: {
                            ProviderValueRow(
                                title: "请求格式",
                                value: configuration.hasSelectedRequestFormat
                                    ? configuration.protocolMode.officialTitle
                                    : "未选择"
                            )
                        }
                        .buttonStyle(.plain)

                        if configuration.hasSelectedRequestFormat,
                           configuration.protocolMode.category == .chat {
                            ProviderCardDivider()

                            if configuration.protocolMode == .responses {
                                Button {
                                    isShowingMemoryModeSelection = true
                                } label: {
                                    ProviderConfigurationInfoRow(
                                        label: "上下文",
                                        value: configuration.memoryMode.title,
                                        detail: configuration.memoryMode.detail,
                                        systemImage: configuration.memoryMode.systemImage,
                                        tint: configuration.memoryMode.tint,
                                        showsChevron: true
                                    )
                                }
                                .buttonStyle(.plain)
                                .popover(
                                    isPresented: $isShowingMemoryModeSelection,
                                    attachmentAnchor: .rect(.bounds),
                                    arrowEdge: .top
                                ) {
                                    ConversationMemoryModeMenu(
                                        selection: configBinding(\.memoryMode)
                                    )
                                    .presentationCompactAdaptation(.popover)
                                }
                            } else {
                                ProviderConfigurationInfoRow(
                                    label: "上下文",
                                    value: ConversationMemoryMode.manualTranscript.title,
                                    detail: ConversationMemoryMode.manualTranscript.detail,
                                    systemImage: ConversationMemoryMode.manualTranscript.systemImage,
                                    tint: ConversationMemoryMode.manualTranscript.tint
                                )
                            }
                        }
                    }
                }

                ProviderSettingsSection(
                    title: "API 密钥",
                    footer: "API Key 按模型配置独立保存到 Keychain。"
                ) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("API Key")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)

                            Group {
                                if isShowingAPIKey {
                                    TextField("输入 API Key", text: apiKeyBinding)
                                } else {
                                    SecureField("输入 API Key", text: apiKeyBinding)
                                }
                            }
                            .font(.body)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            // 第 243 条（11-20 用户："点击别的地方就会跳出来是否保存密码 点击不又会跳出来键盘"）：
                            // 告诉系统这一栏不是登录密码，别再问要不要存进系统密码。Key 本身照旧只存在 App 自己的 Keychain 里。
                            .textContentType(.oneTimeCode)
                            .onSubmit {
                                store.ensureParameterProbe(for: configuration)
                            }
                        }

                        Button {
                            isShowingAPIKey.toggle()
                        } label: {
                            Image(systemName: isShowingAPIKey ? "eye.slash" : "eye")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 44, height: 44)
                                .background(Color.accentColor.opacity(0.10), in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isShowingAPIKey ? "隐藏 API Key" : "显示 API Key")
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
                }

                ProviderSettingsSection(title: "模型") {
                    VStack(spacing: 0) {
                        ProviderTextFieldRow(
                            title: "模型名称",
                            // 第 201 条：原来"例如 qwen-plus"带了一家厂商的模型名，改成不举例。
                            placeholder: "请输入模型 ID",
                            text: configBinding(\.model)
                        )
                        .onSubmit {
                            store.ensureParameterProbe(for: configuration)
                        }

                        ProviderCardDivider()

                        Button {
                            fetchModels()
                        } label: {
                            ProviderActionRow(
                                title: isFetchingModels ? "正在获取模型" : "获取模型",
                                systemImage: "arrow.down.circle",
                                isWorking: isFetchingModels
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isFetchingModels)

                        // 第 225 条：测试模型（生图配置不测：测一次就要真的出一张图）。
                        if !configuration.protocolMode.isImageGeneration {
                            ProviderCardDivider()
                            modelTestRow
                        }

                        // 第 225 条：没有已添加的模型时这行不显示（原来是灰着）。
                        if !ModelCatalog.models(for: configuration).isEmpty {
                            ProviderCardDivider()

                            Button {
                                refreshExistingModels()
                            } label: {
                                ProviderActionRow(
                                    title: isRefreshingExistingModels ? "正在重新探测已有模型" : "重新探测已有模型",
                                    systemImage: "arrow.clockwise.circle",
                                    isWorking: isRefreshingExistingModels
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isFetchingModels || isRefreshingExistingModels)
                        }

                        if let modelFetchMessage {
                            ProviderCardDivider()
                            Text(modelFetchMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                        }

                        ForEach(ModelCatalog.models(for: configuration)) { option in
                            ProviderCardDivider()

                            HStack(spacing: 0) {
                                Button {
                                    select(option)
                                } label: {
                                    ModelOptionRow(
                                        option: option,
                                        isSelected: configuration.model == option.value
                                    )
                                    .padding(.leading, 16)
                                    .padding(.vertical, 8)
                                }
                                .buttonStyle(.plain)

                                Menu {
                                    Button(role: .destructive) {
                                        removeModel(option.value)
                                    } label: {
                                        Label("删除模型", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 52, height: 60)
                                        .contentShape(Rectangle())
                                }
                            }
                            .contentShape(Rectangle())
                            .contextMenu {
                                Button(role: .destructive) {
                                    removeModel(option.value)
                                } label: {
                                    Label("删除模型", systemImage: "trash")
                                }
                            }
                            // 第 303 条：选中的模型整行浅底。
                            .background(configuration.model == option.value ? Color.accentColor.opacity(0.1) : Color.clear)
                        }
                    }
                }

                if configuration.hasSelectedRequestFormat,
                   configuration.protocolMode.category == .chat {
                    ProviderSettingsSection(
                        title: "上下文限制",
                        footer: "手动上限始终优先。中转站、本地模型或私有改名模型建议手动设置，避免上下文压缩过早或过晚触发。"
                    ) {
                        VStack(spacing: 0) {
                            ContextWindowLimitControl(
                                configuration: configuration,
                                value: contextWindowBinding,
                                compactionPercentage: configBinding(\.automaticCompactionUsagePercentage),
                                compactionTokenLimit: configBinding(\.automaticCompactionTokenLimit)
                            )
                            .padding(16)
                            ProviderCardDivider()
                            // 第 159 条：这个模型的最大输出，自动识别 / 手动填写。
                            MaxOutputTokensControl(
                                configuration: configuration,
                                value: configBinding(\.manualMaxOutputTokens)
                            )
                            .padding(16)
                            ProviderCardDivider()
                            // 第 148 条：上下文用量按服务商返回还是本机估算（这个模型自己的）。
                            ContextTokenSourcePicker(selection: Binding {
                                configuration.contextTokenSource
                            } set: { source in
                                store.updateContextTokenSource(source, for: configuration)
                            })
                            .padding(16)
                        }
                    }
                }

                if configuration.hasSelectedRequestFormat,
                   configuration.protocolMode.isImageGeneration {
                    ProviderSettingsSection(title: "生图") {
                        VStack(spacing: 0) {
                            ProviderTextFieldRow(
                                title: "尺寸",
                                placeholder: "例如 1024x1024",
                                text: imageBinding(\.size)
                            )

                            if configuration.protocolMode == .imageGenerations {
                                ProviderCardDivider()
                                ProviderTextFieldRow(title: "质量", placeholder: "例如 high", text: imageBinding(\.quality))
                                ProviderCardDivider()
                                ProviderTextFieldRow(title: "背景", placeholder: "例如 auto", text: imageBinding(\.background))
                                ProviderCardDivider()
                                ProviderTextFieldRow(title: "输出格式", placeholder: "例如 png", text: imageBinding(\.outputFormat))
                            }

                            ProviderCardDivider()

                            if configuration.protocolMode == .geminiImageGeneration
                                || (configuration.protocolMode == .dashScopeQwenImage
                                    && !configuration.model.lowercased().contains("qwen-image-2.0")) {
                                ProviderConfigurationInfoRow(
                                    label: "数量",
                                    value: configuration.protocolMode == .geminiImageGeneration ? "由模型决定" : "固定 1 张",
                                    detail: "当前请求格式不支持手动修改数量",
                                    systemImage: "photo.stack",
                                    tint: .purple
                                )
                            } else {
                                Stepper(
                                    value: imageCountBinding,
                                    in: configuration.protocolMode == .dashScopeQwenImage ? 1...6 : 1...4
                                ) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("生成数量")
                                            .font(.body.weight(.medium))
                                        Text("每次生成 \(configuration.imageSettings.count) 张")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(16)
                            }
                        }
                    }
                }

                // 第 225 条：最下面的"管理 / 删除模型配置"改成两个按钮：删除（先确认）| 保存。
                // 第 276 条（11-28 用户："也是吧保存 取消放到最顶上 就相当于一个栏了"）："保存"挪到顶上一栏，最下面只留"删除"。
                Button {
                    isConfirmingDelete = true
                } label: {
                    Text("删除")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 30)
        }
        // 第 243 条：往下拖页面、点键盘上方"完成"都能收键盘，不用点别处。
        .scrollDismissesKeyboard(.interactively)
        // 11-30 用户："部分页面右滑退不出来只能点击按钮"：返回箭头换成"取消 / 保存"以后系统右滑没了，右滑当"保存"
        // （改的本来就随手存了，"保存"只是回到列表；没填完的留成草稿），不当"取消"，免得一滑把改的全退回。
        .edgeSwipeBack(enabled: !(isFetchingModels || isRefreshingExistingModels)) { saveAndLeave() }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(isDraft ? "新建配置" : "编辑配置")
        .navigationBarTitleDisplayMode(.inline)
        // 第 276 条：顶上一栏左"取消"（这次改的全部退回，含 API Key）、右"保存"（没填完叫"保存草稿"），返回箭头去掉。
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { cancelAndLeave() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(saveButtonTitle) { saveAndLeave() }
                    .disabled(isFetchingModels || isRefreshingExistingModels)
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
        .confirmationDialog(
            isDraft ? "删除这个草稿？" : "删除这个模型配置？",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                deleteProvider()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后不能恢复。")
        }
        .alert("测试失败", isPresented: $isShowingModelTestDetails) {
            Button("好", role: .cancel) {}
        } message: {
            Text(modelTestFailureDetails)
        }
        .onAppear {
            // 第 276 条：只在第一次进来记（弹出选格式、选模型再回来不重记）。
            if entrySnapshot == nil {
                entrySnapshot = store.configurationEditSnapshot(for: configurationID)
            }
        }
        .onDisappear {
            // A dismissed detail page must never receive a late model-list
            // result.  Do this before deciding whether the draft is committed
            // so both an explicit save and a destructive delete invalidate the
            // in-flight task.
            cancelModelFetch()
            cancelModelTest()

            if isDraft {
                // Presenting a sheet/popover can temporarily hide the detail
                // view. Keep the draft for those transient presentations.
                guard !isShowingModelSelection,
                      !isShowingProtocolSelection,
                      !isShowingMemoryModeSelection else {
                    return
                }
                // 第 225 条：离开就保存。填完的直接存成配置；没填完的，动过就留成草稿
                // （已经存在本机了），一个字都没填的丢掉。
                if store.isConfigurationDraftComplete(configurationID) {
                    _ = store.commitConfigurationDraft(configurationID)
                } else if store.configurationDrafts[configurationID]?.isKept != true {
                    store.discardConfigurationDraft(configurationID)
                }
            } else {
                // `deleteProvider()` and `commitConfigurationDraft()` remove
                // the draft before calling dismiss().  In those cases the
                // computed `configuration` can fall back to the active
                // provider; probing that unrelated provider here would be a
                // surprising side effect.  Only probe a configuration that is
                // actually present in the persisted list.
                guard let persisted = store.settings.configurations.first(where: { $0.id == configurationID }) else {
                    return
                }
                store.ensureParameterProbe(for: persisted)
            }
        }
        .sheet(isPresented: $isShowingModelSelection) {
            ModelSelectionSheet(
                providerName: providerName,
                models: probedModels,
                existing: Set(configuration.discoveredModels)
            ) { selected in
                store.applySelectedModels(selected, for: configuration)
                modelFetchMessage = "已添加 \(selected.count) 个模型。"
            }
        }
        .sheet(isPresented: $isShowingProtocolSelection) {
            RequestFormatSelectionSheet(
                selection: protocolModeBinding,
                category: configuration.protocolMode.category,
                usesOfficialNames: true,
                isSelectionSet: configuration.hasSelectedRequestFormat
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var apiKeyBinding: Binding<String> {
        Binding {
            store.apiKey(for: configuration)
        } set: { newValue in
            store.updateAPIKey(newValue, for: configuration)
        }
    }

    private var protocolModeBinding: Binding<APIProtocolMode> {
        Binding {
            configuration.protocolMode
        } set: { newValue in
            guard store.updateModelProtocolMode(newValue, for: configuration) else {
                return
            }
            store.resetParameterProbeAndReprobe(
                for: configuration,
                resetNativeWebSearch: true
            )
        }
    }

    private func select(_ option: ProviderModelOption) {
        let updated = store.configurationSelectingModel(option.value, in: configuration)
        guard store.updateConfiguration(updated) else {
            return
        }
        store.ensureParameterProbe(for: updated)
    }

    private func removeModel(_ modelValue: String) {
        store.deleteModel(modelValue, for: configuration)
    }

    private func fetchModels() {
        guard !isFetchingModels, !isRefreshingExistingModels else {
            return
        }

        let snapshot = configuration
        let keySnapshot = store.apiKey(for: snapshot)
        let generation = UUID()
        modelFetchGeneration = generation
        modelFetchTask?.cancel()
        isFetchingModels = true
        modelFetchMessage = nil

        modelFetchTask = Task { @MainActor in
            defer {
                if modelFetchGeneration == generation {
                    modelFetchTask = nil
                    isFetchingModels = false
                }
            }

            do {
                let models = try await store.probeModels(
                    for: snapshot,
                    apiKey: keySnapshot
                )
                guard !Task.isCancelled,
                      modelFetchGeneration == generation,
                      store.isConfigurationSnapshotCurrent(snapshot, apiKey: keySnapshot) else {
                    return
                }
                probedModels = models
                isShowingModelSelection = true
                modelFetchMessage = "探测到 \(models.count) 个模型，请勾选要添加的。"
            } catch {
                guard !Task.isCancelled,
                      modelFetchGeneration == generation,
                      store.isConfigurationSnapshotCurrent(snapshot, apiKey: keySnapshot) else {
                    return
                }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                modelFetchMessage = "获取失败：\(message)"
            }
        }
    }

    private func refreshExistingModels() {
        guard !isFetchingModels, !isRefreshingExistingModels else {
            return
        }

        let snapshot = configuration
        let keySnapshot = store.apiKey(for: snapshot)
        let generation = UUID()
        modelFetchGeneration = generation
        modelFetchTask?.cancel()
        isRefreshingExistingModels = true
        modelFetchMessage = nil

        modelFetchTask = Task { @MainActor in
            defer {
                if modelFetchGeneration == generation {
                    modelFetchTask = nil
                    isRefreshingExistingModels = false
                }
            }

            do {
                let result = try await store.refreshExistingModelMetadata(for: snapshot)
                guard !Task.isCancelled,
                      modelFetchGeneration == generation,
                      store.isConfigurationSnapshotCurrent(snapshot, apiKey: keySnapshot) else {
                    return
                }
                modelFetchMessage = "已重新探测 \(result.matchedCount) 个已有模型，更新 \(result.metadataCount) 个模型信息。"
            } catch {
                guard !Task.isCancelled,
                      modelFetchGeneration == generation,
                      store.isConfigurationSnapshotCurrent(snapshot, apiKey: keySnapshot) else {
                    return
                }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                modelFetchMessage = "重新探测失败：\(message)"
            }
        }
    }

    private func deleteProvider() {
        cancelModelFetch()
        cancelModelTest()
        if isDraft {
            store.discardConfigurationDraft(configurationID)
            dismiss()
            return
        }
        if store.deleteConfiguration(configuration) {
            dismiss()
        }
    }

    private var saveButtonTitle: String {
        isDraft && !store.isConfigurationDraftComplete(configurationID) ? "保存草稿" : "保存"
    }

    /// 第 276 条：顶上"取消"：这次进来以后改的全部退回（含 API Key），新建的不留，再回到列表。
    private func cancelAndLeave() {
        cancelModelFetch()
        cancelModelTest()
        if let entrySnapshot {
            store.revertConfigurationEdits(to: entrySnapshot)
        }
        dismiss()
    }

    /// 第 225 条：底部"保存 / 保存草稿"（第 276 条挪到顶上一栏）。正式配置改了就已经存好了，这里只是回到列表。
    private func saveAndLeave() {
        cancelModelFetch()
        cancelModelTest()
        guard isDraft else {
            dismiss()
            return
        }
        guard store.isConfigurationDraftComplete(configurationID) else {
            store.keepConfigurationDraft(configurationID)
            draftSaveMessage = nil
            dismiss()
            return
        }
        switch store.commitConfigurationDraft(configurationID) {
        case .saved:
            draftSaveMessage = nil
            dismiss()
        case .incomplete:
            store.keepConfigurationDraft(configurationID)
            dismiss()
        case let .failed(message):
            draftSaveMessage = message
        }
    }

    // MARK: 测试模型（第 225 条）

    private var canTestModel: Bool {
        if isDraft {
            return draftMissingFields.isEmpty
        }
        return configuration.hasSelectedRequestFormat
            && !configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !store.apiKey(for: configuration).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 只有配置和 Key 都没再改过，上次测的结果才算数。
    private var currentModelTestOutcome: ModelTestOutcome? {
        guard let modelTestResult,
              store.isConfigurationSnapshotCurrent(modelTestResult.snapshot, apiKey: modelTestResult.apiKey) else {
            return nil
        }
        return modelTestResult.outcome
    }

    private var modelTestFailureDetails: String {
        guard let outcome = currentModelTestOutcome, !outcome.succeeded else {
            return ""
        }
        let details = outcome.details?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let code = outcome.statusCode.map { "HTTP \($0)" } ?? ""
        let text = [code, details].filter { !$0.isEmpty }.joined(separator: "\n")
        return text.isEmpty ? "服务没有返回具体原因。" : text
    }

    private var modelTestRow: some View {
        HStack(spacing: 0) {
            Button {
                testModel()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "play.circle")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 26)

                    Text("测试模型")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 8)

                    if isTestingModel {
                        ProgressView()
                    } else if !canTestModel {
                        Text("填完才能测")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if let outcome = currentModelTestOutcome {
                        HStack(spacing: 6) {
                            Image(systemName: outcome.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                            Text(
                                outcome.succeeded
                                    ? "成功"
                                    : (outcome.statusCode.map { "失败 \($0)" } ?? "失败")
                            )
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(outcome.succeeded ? Color.green : Color.red)
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, currentModelTestOutcome?.succeeded == false && !isTestingModel ? 6 : 16)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canTestModel || isTestingModel)

            if !isTestingModel, canTestModel, currentModelTestOutcome?.succeeded == false {
                Button {
                    isShowingModelTestDetails = true
                } label: {
                    Image(systemName: "info.circle")
                        .font(.body)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 44, height: 60)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看报错")
                .padding(.trailing, 4)
            }
        }
    }

    private func testModel() {
        guard canTestModel, !isTestingModel else {
            return
        }
        let snapshot = configuration
        let keySnapshot = store.apiKey(for: snapshot)
        let generation = UUID()
        modelTestGeneration = generation
        modelTestTask?.cancel()
        isTestingModel = true
        modelTestResult = nil

        modelTestTask = Task { @MainActor in
            let outcome = await store.testModel(snapshot)
            guard !Task.isCancelled, modelTestGeneration == generation else {
                return
            }
            modelTestTask = nil
            isTestingModel = false
            modelTestResult = (snapshot, keySnapshot, outcome)
        }
    }

    private func cancelModelTest() {
        modelTestGeneration = UUID()
        modelTestTask?.cancel()
        modelTestTask = nil
        isTestingModel = false
    }

    private func cancelModelFetch() {
        modelFetchGeneration = UUID()
        modelFetchTask?.cancel()
        modelFetchTask = nil
        isFetchingModels = false
        isRefreshingExistingModels = false
    }

    private func configBinding<Value>(_ keyPath: WritableKeyPath<APIConfiguration, Value>) -> Binding<Value> {
        Binding {
            configuration[keyPath: keyPath]
        } set: { newValue in
            var updated = configuration
            updated[keyPath: keyPath] = newValue
            if keyPath == \.model {
                updated = store.configurationSelectingModel(updated.model, in: configuration)
            }
            // 第 310 条：输入框一获得焦点 SwiftUI 就把同样的值写回来。值没变就什么都不做：
            // 不写盘、不刷新聊天页，网址没变也不清掉探测结果重新探测。
            guard updated != configuration else {
                return
            }
            let didUpdate = store.updateConfiguration(updated)
            if didUpdate, keyPath == \.baseURL || keyPath == \.protocolMode || keyPath == \.model {
                let committed = store.configurationSelectingModel(updated.model, in: updated)
                store.resetParameterProbeAndReprobe(
                    for: committed,
                    resetNativeWebSearch: keyPath == \.baseURL
                )
            }
        }
    }

    private var contextWindowBinding: Binding<Int> {
        Binding {
            configuration.contextWindowTokens
        } set: { newValue in
            var updated = configuration
            updated.contextWindowTokens = newValue <= 0 ? 0 : updated.clampedManualContextWindow(newValue)
            guard updated != configuration else {
                return
            }
            _ = store.updateConfiguration(updated)
        }
    }

    private func imageBinding<Value>(_ keyPath: WritableKeyPath<ImageGenerationSettings, Value>) -> Binding<Value> {
        Binding {
            configuration.imageSettings[keyPath: keyPath]
        } set: { newValue in
            var updated = configuration
            updated.imageSettings[keyPath: keyPath] = newValue
            guard updated != configuration else {
                return
            }
            _ = store.updateConfiguration(updated)
        }
    }

    private var imageCountBinding: Binding<Int> {
        Binding {
            configuration.imageSettings.count
        } set: { newValue in
            var updated = configuration
            updated.imageSettings.count = newValue
            guard updated != configuration else {
                return
            }
            _ = store.updateConfiguration(updated)
        }
    }
}

/// 第 225 条：两行，"未完成配置" / "还差：名称、Base URL、请求格式、模型、API Key"。
/// 填完了只有保存失败时才出现（第二行是失败原因）。
private struct ConfigurationDraftNotice: View {
    let missingFields: [String]
    let saveMessage: String?

    private var title: String {
        missingFields.isEmpty ? "没有保存成功" : "未完成配置"
    }

    private var detail: String {
        if let saveMessage, !saveMessage.isEmpty {
            return saveMessage
        }
        return "还差：\(missingFields.joined(separator: "、"))"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "info.circle.fill")
                .font(.headline)
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.accentColor.opacity(0.09),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.accentColor.opacity(0.18), lineWidth: 1)
        }
    }
}

private struct MissingProviderConfigurationNotice: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(Color.orange)

            VStack(alignment: .leading, spacing: 5) {
                Text("供应商配置已丢失")
                    .font(.body.weight(.semibold))
                Text("本地配置无法读取，请重新设置。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.orange.opacity(0.22), lineWidth: 1)
        }
    }
}

private struct ProviderSettingsSection<Content: View>: View {
    let title: String
    let footer: String?
    private let content: Content

    init(
        title: String,
        footer: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.primary.opacity(0.05), lineWidth: 1)
                }

            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

private struct ProviderTextFieldRow: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var keyboardType: UIKeyboardType = .default

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField(placeholder, text: $text)
                .font(.body)
                .textInputAutocapitalization(.never)
                .keyboardType(keyboardType)
                .autocorrectionDisabled()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
    }
}

private struct ProviderCardDivider: View {
    var body: some View {
        Divider()
            .padding(.horizontal, 16)
    }
}

private struct ProviderConfigurationInfoRow: View {
    let label: String
    let value: String
    let detail: String
    let systemImage: String
    let tint: Color
    var showsChevron = false

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Text(value)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// 一行："标题 …… 值 >"（第 225 条的请求格式）。
private struct ProviderValueRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            Text(value)
                .font(.body)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct ProviderActionRow: View {
    let title: String
    let systemImage: String
    let isWorking: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)

            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            if isWorking {
                ProgressView()
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct ConversationMemoryModeMenu: View {
    @Binding var selection: ConversationMemoryMode
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("上下文方式")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.bottom, 2)

            ForEach(ConversationMemoryMode.allCases) { mode in
                Button {
                    selection = mode
                    dismiss()
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: mode.systemImage)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(mode.tint)
                            .frame(width: 26)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(mode.menuTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.88)

                            Text(mode.menuSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 6)

                        Image(systemName: selection == mode ? "checkmark.circle.fill" : "circle")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(
                                selection == mode ? Color.accentColor : Color.secondary.opacity(0.28)
                            )
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                    .background(
                        selection == mode ? Color.accentColor.opacity(0.08) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(width: 300)
        .fixedSize(horizontal: true, vertical: false)
        .background(Color(.secondarySystemBackground))
    }
}

private extension ConversationMemoryMode {
    var detail: String {
        switch self {
        case .automatic:
            return "默认携带本地历史，不使用 previous_response_id。"
        case .manualTranscript:
            return "每次请求都明确附带整理后的本地历史。"
        case .previousResponseID:
            return "只发送 previous_response_id，由服务端响应链衔接上下文。"
        }
    }

    var systemImage: String {
        switch self {
        case .automatic:
            return "arrow.triangle.branch"
        case .manualTranscript:
            return "text.bubble.fill"
        case .previousResponseID:
            return "link.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .automatic:
            return .blue
        case .manualTranscript:
            return .teal
        case .previousResponseID:
            return .purple
        }
    }

    var menuTitle: String {
        switch self {
        case .automatic:
            return "自动"
        case .manualTranscript:
            return "携带上下文"
        case .previousResponseID:
            return "previous_response_id"
        }
    }

    var menuSubtitle: String {
        switch self {
        case .automatic:
            return "默认携带本地历史"
        case .manualTranscript:
            return "始终发送本地历史"
        case .previousResponseID:
            return "只使用服务端响应链"
        }
    }
}

private struct ModelSelectionSheet: View {
    let providerName: String
    let models: [DiscoveredModel]
    let existing: Set<String>
    let onConfirm: ([DiscoveredModel]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var searchText = ""

    private var filteredModels: [DiscoveredModel] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return models
        }
        return models.filter { $0.model.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Button {
                            selected.formUnion(filteredModels.map(\.model))
                        } label: {
                            Label("全选", systemImage: "checkmark.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button {
                            selected.subtract(filteredModels.map(\.model))
                        } label: {
                            Label("取消全选", systemImage: "circle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()
                    }
                    .buttonStyle(.bordered)
                } footer: {
                    Text(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? "对全部模型操作"
                         : "只对当前搜索结果（\(filteredModels.count) 个）操作")
                }

                Section {
                    ForEach(filteredModels) { model in
                        Button {
                            toggle(model.model)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(model.model)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)

                                    if let summary = metadataSummary(for: model.metadata) {
                                        Text(summary)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Image(systemName: selected.contains(model.model) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(model.model) ? Color.accentColor : Color(.tertiaryLabel))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("共 \(models.count) 个，已选 \(selected.count) 个")
                }
            }
            .searchable(text: $searchText, prompt: "搜索模型")
            .modelSearchKeepsToolbar()
            .navigationTitle("\(providerName) 模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        let ordered = models.filter { selected.contains($0.model) }
                        onConfirm(ordered)
                        dismiss()
                    }
                    .disabled(selected.isEmpty)
                }
            }
            .onAppear {
                // 默认全不选；若之前已添加过，则预勾选已有项，方便增删。
                selected = existing.intersection(models.map(\.model))
            }
        }
    }

    private func metadataSummary(for metadata: DiscoveredModelMetadata) -> String? {
        var parts: [String] = []
        if let context = metadata.contextWindowTokens {
            parts.append("上下文 \(APIConfiguration.formattedTokenLimit(context))")
        }
        if let output = metadata.outputTokenLimit {
            parts.append("输出 \(APIConfiguration.formattedTokenLimit(output))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func toggle(_ model: String) {
        if selected.contains(model) {
            selected.remove(model)
        } else {
            selected.insert(model)
        }
    }
}

private extension View {
    /// 第 242 条（11-20 用户："在请求模型得到的列表里面搜索时 我选中模型没有保存案件 需要清楚搜索框的东西才会出现"）：
    /// 搜索框激活时 iOS 默认把顶栏按钮藏起来，右上角"添加"跟着没了；这里让顶栏按钮留着。iOS 17.1 起才有这个设置。
    @ViewBuilder
    func modelSearchKeepsToolbar() -> some View {
        if #available(iOS 17.1, *) {
            searchPresentationToolbarBehavior(.avoidHidingContent)
        } else {
            self
        }
    }
}
