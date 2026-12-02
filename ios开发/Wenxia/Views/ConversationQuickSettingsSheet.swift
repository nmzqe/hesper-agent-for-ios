import SwiftUI

private enum WebSearchSetupMode: String, CaseIterable, Identifiable {
    case detect
    case detectAll
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .detect: return "检测"
        case .detectAll: return "全部检测"
        case .manual: return "手动选择"
        }
    }

    var actionTitle: String {
        switch self {
        case .detect: return "开始检测"
        case .detectAll: return "开始全部检测"
        case .manual: return "使用此格式"
        }
    }

    var systemImage: String {
        switch self {
        case .detect: return "scope"
        case .detectAll: return "checklist"
        case .manual: return "hand.tap"
        }
    }

    var helpText: String {
        switch self {
        case .detect:
            return "优先使用内置表和名称推测，确认可用后立即停止，消耗较少。"
        case .detectAll:
            return "测试当前请求格式适用的全部联网字段，并自动选择结果最好的一个，可能产生少量 Token 消耗。"
        case .manual:
            return "不发送检测请求，直接按你选择的联网格式发送。"
        }
    }
}

struct ConversationQuickSettingsSheet: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var parameterProbeMessage: String?
    @State private var isShowingProtocolSelection = false
    @State private var webSearchSetupMode: WebSearchSetupMode = .detect
    @State private var manualWebSearchStrategy: NativeWebSearchStrategy = .responsesWebSearch
    @State private var webSearchDetectionMessage: String?
    @State private var imageInputProbeMessage: String?
    @State private var isParameterSettingsExpanded = false
    @State private var isImageInputSettingsExpanded = false
    @State private var isWebSearchSettingsExpanded = false
    @State private var awaitsParameterProbeCompletion = false
    @State private var awaitsImageInputProbeCompletion = false
    @State private var awaitsNativeWebSearchProbeCompletion = false
    /// 第 171 条：发布版没买时点 Agent 开关先弹说明（`AgentUnlockSheet`）。
    @State private var isShowingAgentUnlock = false
    @ObservedObject private var agentPurchase = AgentPurchase.shared

    /// 平时只传 store。另两个参数给回归截图用（第 62 条）：测试里点不开折叠，直接从展开的样子开始画。
    init(store: ChatStore, expandsCapabilityGroups: Bool = false, startsWithManualWebSearch: Bool = false) {
        self.store = store
        _isParameterSettingsExpanded = State(initialValue: expandsCapabilityGroups)
        _isImageInputSettingsExpanded = State(initialValue: expandsCapabilityGroups)
        _isWebSearchSettingsExpanded = State(initialValue: expandsCapabilityGroups)
        _webSearchSetupMode = State(initialValue: startsWithManualWebSearch ? .manual : .detect)
    }

    var body: some View {
        NavigationStack {
            Form {
                // 第 69 条（10-23 用户："不要吧所有的东西都放到对话框的加号里面 多一个对话设置栏目"）：
                // 原来在"+"里的联网搜索、Agent 模式搬到这里最上面；长期记忆、上下文压缩在下面，只管这个对话。
                if store.currentConversationConfiguration.hasSelectedRequestFormat,
                   store.currentConversationConfiguration.protocolMode.category == .chat {
                    Section {
                        // 第 111 条：高级设置"联网"选了"不传入"，这里不出现。
                        if store.settings.webSearchProbeMode != .omitted {
                            Toggle("联网搜索", isOn: configBinding(\.nativeWebSearchEnabled))
                                .disabled(!store.currentConversationConfiguration.supportsNativeWebSearch)
                        }
                        Toggle(isOn: Binding {
                            store.selectedSession?.conversationSettings?.advancedToolsEnabled == true
                        } set: { enabled in
                            if enabled && !agentPurchase.isUnlocked {
                                isShowingAgentUnlock = true
                            } else {
                                _ = store.updateSelectedConversationAdvancedToolsEnabled(enabled)
                            }
                        }) {
                            HStack(spacing: 6) {
                                Text(AdvancedTools.displayName)
                                if !agentPurchase.isUnlocked {
                                    Image(systemName: "lock.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .accessibilityLabel("未解锁")
                                }
                            }
                        }
                        .disabled(!store.currentConversationConfiguration.protocolMode.supportsLocalTools)
                        // 第 81 条⑥：这个对话的文件夹（看、预览、删、加）。
                        if let sessionID = store.selectedSession?.id {
                            NavigationLink {
                                ConversationFolderPage(sessionID: sessionID)
                            } label: {
                                LabeledContent("文件夹", value: "\(ConversationFiles.fileCount(sessionID: sessionID)) 个文件")
                            }
                        }
                    } header: {
                        Text("这个对话")
                    } footer: {
                        Text(thisConversationFooter)
                    }
                }

                // 第 62 条：顶上那张带渐变的大卡片去掉；对话名、模型在聊天页标题栏里已经有。
                if store.currentConversationConfiguration.hasSelectedRequestFormat,
                   store.currentConversationConfiguration.protocolMode.category == .chat {
                    SystemPromptEditorSections(
                        store: store,
                        text: configBinding(\.instructions),
                        editorMinHeight: 140
                    )

                    // 第 62 条：生成参数、图片输入、联网搜索原来各占一张卡片、中间空很大，合成一组。
                    Section("模型能力") {
                        DisclosureGroup(isExpanded: $isParameterSettingsExpanded) {
                            ParameterControlGroup(
                                configuration: conversationConfigurationBinding,
                                parameterSupport: store.parameterSupport,
                                probeMode: parameterProbeMode
                            ) { configuration, parameter, override in
                                store.setParameterOverride(override, for: configuration, parameter: parameter)
                            }

                            if parameterProbeMode == .manual {
                                Label("设成“手动”的参数会照样发出去，服务不支持时请求会报错。", systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            ProbeActionButton(
                                title: parameterProbeMode == .automatic ? "重新探测生成参数" : "重新探测推理档位",
                                systemImage: "arrow.clockwise.circle",
                                isRunning: isParameterProbeActive,
                                action: reprobeParameterSupport
                            )
                            .disabled(store.isSending || isParameterProbeActive)

                            Text(parameterProbeMode == .automatic
                                 ? "检测生成参数和推理档位。会发送少量测试请求，可能产生少量 Token 消耗。"
                                 : "只检测推理档位：温度这类参数在高级设置里是“\(parameterProbeMode.title)”，不探测。会发送少量测试请求，可能产生少量 Token 消耗。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            if let parameterProbeMessage {
                                SimpleProbeStatusView(
                                    isRunning: isParameterProbeActive,
                                    message: parameterProbeMessage
                                )
                            }

                            // 第 171 条：发布版不出探测历史（也不存，见 `ModelParameterSupport.recordProbeHistory`）。
                            if !AppEdition.isRelease {
                            NavigationLink {
                                ParameterProbeHistoryPage(store: store)
                            } label: {
                                Label {
                                    HStack {
                                        Text("探测历史")
                                        Spacer()
                                        Text("\(store.parameterProbeHistory.count) 条")
                                            .foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: "clock.arrow.circlepath")
                                }
                            }
                            }
                        } label: {
                            ProbeDisclosureLabel(
                                title: "生成参数",
                                systemImage: "slider.horizontal.3",
                                status: parameterProbeStatusTitle
                            )
                        }

                        // 第 111 条：高级设置"图片"选了"不传入"，这一组不出现；"手动指定"在这里直接选，不探测。
                        if store.settings.imageInputProbeMode != .omitted {
                        DisclosureGroup(isExpanded: $isImageInputSettingsExpanded) {
                            if store.settings.imageInputProbeMode == .manual {
                                Picker("图片上传", selection: manualImageInputBinding) {
                                    Text("支持").tag(true)
                                    Text("不支持").tag(false)
                                }

                                Label("不探测，按这里选的发。选了“支持”而模型看不了图，请求会报错。", systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if store.settings.imageInputProbeMode == .forced {
                                // 第 173 条：高级设置"图片"选了"强制发送"。
                                Label("高级设置里“图片”选了“强制发送”：不探测，图片一律发。模型看不了图，请求会报错。", systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                            // 第 173 条（11-11 用户："图片其实加入一个 强制就行"）：自动探测时也能给这个模型单独选。
                            Picker("发送图片", selection: imageSendChoiceBinding) {
                                Text("按探测结果").tag(Bool?.none)
                                Text("强制发送").tag(Bool?.some(true))
                                Text("不发").tag(Bool?.some(false))
                            }

                            if store.manualImageInput(for: store.currentConversationConfiguration) != nil {
                                Label("不探测，按这里选的发。选了“强制发送”而模型看不了图，请求会报错。", systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                            ModelCapabilityRow(
                                title: "图片上传",
                                systemImage: "photo",
                                state: featureCapability.imageInput,
                                acceptedTitle: "待确认"
                            )

                            ProbeActionButton(
                                title: "重新探测图片输入",
                                systemImage: "viewfinder",
                                isRunning: isImageInputProbeActive,
                                action: reprobeImageInput
                            )
                            .disabled(store.isSending || isImageInputProbeActive)

                            Text("检测当前模型是否接受图片输入。会发送一张小型测试图片，可能产生少量 Token 消耗。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            if let imageInputProbeMessage {
                                SimpleProbeStatusView(
                                    isRunning: isImageInputProbeActive,
                                    message: imageInputProbeMessage
                                )
                            }
                            }
                            }
                        } label: {
                            ProbeDisclosureLabel(
                                title: "图片输入",
                                systemImage: "photo",
                                status: imageInputStatusTitle
                            )
                        }
                        }

                        // 第 62 条（用户 10-23："网络请求格式检测和手动选择 这个ui显示有点问题"）：
                        // 原来先是"处理方式"、按钮，"联网搜索 请先检测或手动选择"夹在中间，说明落在最底下，
                        // 手动选择没有可选格式时还摆一个灰掉的按钮。现在按"能不能用 → 怎么确定格式 → 结果"排。
                        // 第 111 条：高级设置"联网"选了"不传入"，这一组不出现；"手动指定"在这里直接选格式，不探测。
                        if store.settings.webSearchProbeMode != .omitted {
                        DisclosureGroup(isExpanded: $isWebSearchSettingsExpanded) {
                            if store.settings.webSearchProbeMode == .manual {
                                Picker("联网格式", selection: forcedWebSearchStrategyBinding) {
                                    Text(builtInWebSearchTitle).tag(NativeWebSearchStrategy?.none)
                                    ForEach(applicableWebSearchStrategies) { strategy in
                                        Text(strategy.title).tag(Optional(strategy))
                                    }
                                }

                                Label("不探测，按这里选的格式发。服务不支持这个格式时请求会报错。", systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                            // 第 69 条：开关挪到最上面"这个对话"里（原来这里有一个"使用联网搜索"，两个开关重复），
                            // 这里只管能不能用、用哪种格式。
                            if !store.currentConversationConfiguration.supportsNativeWebSearch {
                                Text(hasAcceptedNativeWebSearchCandidate
                                     ? "接口收下了联网字段，但还没确认真的联网了。"
                                     : "还不能用：先检测，或手动选一个已确认的格式。")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            if let strategy = currentWebSearchStrategy, strategy.isAvailable {
                                LabeledContent("使用格式") {
                                    Text(strategy.title)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.trailing)
                                }
                            }
                            }

                            if currentWebSearchStrategy == .responsesWebSearch
                                || currentWebSearchStrategy == .responsesWebSearchPreview {
                                DisclosureGroup("搜索选项") {
                                    Picker(
                                        "搜索范围",
                                        selection: configBinding(\.nativeWebSearchOptions.searchContextSize)
                                    ) {
                                        Text("较少").tag("low")
                                        Text("标准").tag("medium")
                                        Text("较多").tag("high")
                                    }

                                    Picker(
                                        "调用方式",
                                        selection: configBinding(\.nativeWebSearchOptions.toolChoice)
                                    ) {
                                        Text("自动判断").tag("auto")
                                        Text("强制搜索").tag("required")
                                    }

                                    if currentWebSearchStrategy == .responsesWebSearch {
                                        Toggle(
                                            "实时联网",
                                            isOn: configBinding(\.nativeWebSearchOptions.externalWebAccess)
                                        )
                                    }
                                }
                            }

                            if store.currentConversationConfiguration.needsResponsesForOpenAIWebSearch {
                                Label(
                                    "当前 OpenAI 模型的官方联网需要 Responses API。",
                                    systemImage: "arrow.triangle.2.circlepath"
                                )
                                .font(.caption)
                                .foregroundStyle(.orange)

                                Button("切换为 Responses API") {
                                    switchConversationToResponses()
                                }
                            }

                            if store.settings.webSearchProbeMode == .automatic {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("联网格式怎么定")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Picker("联网格式怎么定", selection: $webSearchSetupMode) {
                                    ForEach(WebSearchSetupMode.allCases) { mode in
                                        Text(mode.title).tag(mode)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                Text(webSearchSetupMode.helpText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 4)

                            if webSearchSetupMode == .manual, manualWebSearchStrategies.isEmpty {
                                Text("还没有确认能用的格式。先用“检测”或“全部检测”找一个。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                if webSearchSetupMode == .manual {
                                    Picker("联网格式", selection: manualWebSearchStrategyBinding) {
                                        ForEach(manualWebSearchStrategies) { strategy in
                                            Text(strategy.title).tag(strategy)
                                        }
                                    }
                                }

                                ProbeActionButton(
                                    title: webSearchSetupMode.actionTitle,
                                    systemImage: webSearchSetupMode.systemImage,
                                    isRunning: isNativeWebSearchProbeActive,
                                    action: applyWebSearchSetupMode
                                )
                                .disabled(isNativeWebSearchProbeActive || store.isSending || webSearchActionUnavailable)
                            }

                            if let webSearchDetectionMessage {
                                SimpleProbeStatusView(
                                    isRunning: isNativeWebSearchProbeActive,
                                    message: webSearchDetectionMessage
                                )
                            }
                            }

                            if !nativeWebSearchProbeResults.isEmpty {
                                DisclosureGroup("各格式检测结果") {
                                    ForEach(nativeWebSearchProbeResults) { strategy in
                                        LabeledContent(strategy.title) {
                                            let presentation = nativeWebSearchRecord
                                                .state(strategy)
                                                .presentation(acceptedTitle: "接口接受，未确认联网")
                                            Label(presentation.title, systemImage: presentation.systemImage)
                                                .font(.caption)
                                                .foregroundStyle(presentation.tint)
                                        }
                                    }
                                }
                            }
                        } label: {
                            ProbeDisclosureLabel(
                                title: "联网搜索",
                                systemImage: "globe",
                                status: webSearchStatusTitle
                            )
                        }
                        }
                    }
                }

                Section("请求") {
                    RequestPurposeSummaryRow(
                        category: store.currentConversationConfiguration.protocolMode.category
                    )

                    Button {
                        isShowingProtocolSelection = true
                    } label: {
                        RequestFormatSummaryRow(
                            mode: store.currentConversationConfiguration.protocolMode,
                            isSelectionSet: store.currentConversationConfiguration.hasSelectedRequestFormat
                        )
                    }
                    .buttonStyle(.plain)
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }

                    if !store.currentConversationConfiguration.hasSelectedRequestFormat {
                        Label("请先选择请求格式。", systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if store.currentConversationConfiguration.protocolMode.category == .chat {
                        Picker("上下文", selection: configBinding(\.memoryMode)) {
                            ForEach(ConversationMemoryMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }

                        if store.currentConversationConfiguration.protocolMode.supportsStreaming {
                            Toggle("流式输出", isOn: configBinding(\.streamResponses))
                        } else {
                            LabeledContent("流式输出") {
                                Text("当前请求格式不支持")
                                    .foregroundStyle(.secondary)
                            }
                        }

                        ContextWindowLimitControl(
                            configuration: store.currentConversationConfiguration,
                            value: conversationContextWindowBinding,
                            compactionPercentage: configBinding(\.automaticCompactionUsagePercentage),
                            compactionTokenLimit: configBinding(\.automaticCompactionTokenLimit)
                        )
                    } else {
                        Label("当前为图片生成配置，对话上下文、流式输出和联网参数不适用。", systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                }

                if store.currentConversationConfiguration.hasSelectedRequestFormat,
                   store.currentConversationConfiguration.protocolMode.category == .chat {
                    Section {
                    Picker("模式", selection: compactionModeBinding) {
                        ForEach(ContextCompactionMode.selectionOrder) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    LabeledContent("自动阈值") {
                        Text(store.currentConversationConfiguration.automaticCompactionThresholdSummary)
                            .foregroundStyle(.secondary)
                    }

                    // 第 148 条：改的是这个对话正在用的模型的配置。
                    ContextTokenSourcePicker(selection: Binding {
                        store.currentConversationConfiguration.contextTokenSource
                    } set: { source in
                        store.updateContextTokenSource(source, for: store.currentConversationConfiguration)
                    })

                    if let compactState = store.selectedSession?.activeCompactState {
                        LabeledContent("状态") {
                            Text("已压缩")
                                .foregroundStyle(.secondary)
                        }
                        LabeledContent("摘要模型") {
                            Text(compactState.summaryModel)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        LabeledContent("覆盖消息") {
                            Text("\(compactState.sourceMessageCount) 条")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        LabeledContent("状态") {
                            Text("未压缩")
                            .foregroundStyle(.secondary)
                        }
                    }

                    if store.contextCompactionMode(in: store.selectedSession) == .manual {
                        Button {
                            store.compactSelectedSession()
                        } label: {
                            Label(store.isCompacting ? "正在压缩" : "压缩上下文", systemImage: "arrow.down.doc")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .disabled(store.isSending || store.isCompacting)
                    }

                    if store.selectedSession?.activeCompactState != nil {
                        Button(role: .destructive) {
                            store.clearSelectedSessionCompaction()
                        } label: {
                            Label("清除压缩摘要", systemImage: "trash")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .disabled(store.isSending || store.isCompacting)
                    }
                    if store.selectedSession?.conversationSettings?.contextCompactionMode != nil {
                        Button("改回跟着设置") { store.updateSelectedConversationCompactionMode(nil) }
                    }
                    } header: {
                        Text("上下文压缩")
                    } footer: {
                        Text(followsSettingsNote(overridden: store.selectedSession?.conversationSettings?.contextCompactionMode != nil,
                                                 defaultValue: store.settings.contextCompactionMode.title))
                    }

                    // 第 69 条：原来"关闭 / 手动 / 自动"，"手动""自动"实际一样，合成一个开关；开着时"立即整理"随时能点。
                    Section {
                    Toggle("长期记忆", isOn: Binding {
                        store.longTermMemoryEnabled(in: store.selectedSession)
                    } set: { isOn in
                        store.updateSelectedConversationLongTermMemory(isOn)
                    })

                    NavigationLink {
                        MemoryManagementPage(store: store)
                    } label: {
                        MemoryManagementLinkLabel(count: store.persistentMemories.count)
                    }

                    if store.longTermMemoryEnabled(in: store.selectedSession) {
                        Button {
                            store.refreshMemoryNow()
                        } label: {
                            Label(store.isUpdatingMemory ? "正在整理" : "立即整理这段对话", systemImage: "arrow.triangle.2.circlepath")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .disabled(store.isSending || store.isUpdatingMemory)
                    }
                    if store.selectedSession?.conversationSettings?.longTermMemoryEnabled != nil {
                        Button("改回跟着设置") { store.updateSelectedConversationLongTermMemory(nil) }
                    }
                    } header: {
                        Text("长期记忆")
                    } footer: {
                        Text(followsSettingsNote(overridden: store.selectedSession?.conversationSettings?.longTermMemoryEnabled != nil,
                                                 defaultValue: store.settings.persistentMemoryMode.isOn ? "开" : "关"))
                    }

                    // 第 69 条：原来写"随“上下文与记忆”启用"，其实有工具记录就能查，和那两个开关无关。
                    Section("工具记录") {
                    LabeledContent("查询能力") {
                        Text("有记录时 AI 能查")
                            .foregroundStyle(.secondary)
                    }

                    LabeledContent("当前分支") {
                        Text("\(store.selectedSession?.activeBranchToolInteractions.count ?? 0) 条")
                            .foregroundStyle(.secondary)
                    }
                    }

                }
            }
            .navigationTitle("对话设置")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                store.reloadPersistentMemories()
                store.ensureParameterProbe(for: store.currentConversationConfiguration)
                store.ensureImageInputProbe(for: store.currentConversationConfiguration)
                store.ensureNativeWebSearchProbe(for: store.currentConversationConfiguration)
                if isParameterProbeActive {
                    awaitsParameterProbeCompletion = true
                    parameterProbeMessage = "正在请求探测……"
                }
                if isImageInputProbeActive {
                    awaitsImageInputProbeCompletion = true
                    imageInputProbeMessage = "正在请求探测……"
                }
                if isNativeWebSearchProbeActive {
                    awaitsNativeWebSearchProbeCompletion = true
                    webSearchDetectionMessage = "正在请求探测……"
                }
                if nativeWebSearchRecord.selectionMode == .manual,
                   let savedStrategy = nativeWebSearchRecord.manualStrategy {
                    manualWebSearchStrategy = savedStrategy
                    webSearchSetupMode = .manual
                }
            }
            .onChange(of: webSearchSetupMode) { previousMode, currentMode in
                guard previousMode == .manual, currentMode != .manual else {
                    return
                }
                store.useAutomaticNativeWebSearch(for: store.currentConversationConfiguration)
                webSearchDetectionMessage = nativeWebSearchRecord.detectedStrategy == nil
                    ? "已切换为自动模式，将使用内置匹配结果。"
                    : "已恢复上次自动检测结果。"
            }
            .onChange(of: isParameterProbeActive) { _, isActive in
                if isActive {
                    awaitsParameterProbeCompletion = true
                    parameterProbeMessage = "正在请求探测……"
                } else if awaitsParameterProbeCompletion {
                    awaitsParameterProbeCompletion = false
                    parameterProbeMessage = parameterProbeCompletionMessage
                }
            }
            .onChange(of: isImageInputProbeActive) { _, isActive in
                if isActive {
                    awaitsImageInputProbeCompletion = true
                    imageInputProbeMessage = "正在请求探测……"
                } else if awaitsImageInputProbeCompletion {
                    awaitsImageInputProbeCompletion = false
                    imageInputProbeMessage = "探测完成"
                }
            }
            .onChange(of: isNativeWebSearchProbeActive) { _, isActive in
                if isActive {
                    awaitsNativeWebSearchProbeCompletion = true
                    webSearchDetectionMessage = "正在请求探测……"
                } else if awaitsNativeWebSearchProbeCompletion {
                    awaitsNativeWebSearchProbeCompletion = false
                    webSearchDetectionMessage = savedWebSearchDetectionSummary
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        store.saveSettings()
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $isShowingAgentUnlock) {
                AgentUnlockSheet {
                    _ = store.updateSelectedConversationAdvancedToolsEnabled(true)
                }
            }
            .sheet(isPresented: $isShowingProtocolSelection) {
                RequestFormatSelectionSheet(
                    selection: protocolModeBinding,
                    category: store.currentConversationConfiguration.protocolMode.category,
                    usesOfficialNames: true,
                    isSelectionSet: store.currentConversationConfiguration.hasSelectedRequestFormat
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
    }

    private var featureCapability: ModelFeatureCapability {
        store.featureCapability(for: store.currentConversationConfiguration)
    }

    private var parameterProbeMode: CapabilityProbeMode {
        store.settings.parameterProbeMode
    }

    /// 第 111 条：图片"手动指定"时的选择；没选过时显示现在按什么发（内置表或以前探到的，都没有就是不支持）。
    private var manualImageInputBinding: Binding<Bool> {
        Binding {
            featureCapability.imageInput == .supported
        } set: { supported in
            store.setManualImageInput(supported, for: store.currentConversationConfiguration)
        }
    }

    /// 第 173 条：图片"自动探测"时给这个模型单独选：nil = 按探测结果、true = 强制发送、false = 不发。
    private var imageSendChoiceBinding: Binding<Bool?> {
        Binding {
            store.manualImageInput(for: store.currentConversationConfiguration)
        } set: { choice in
            store.setManualImageInput(choice, for: store.currentConversationConfiguration)
        }
    }

    /// 第 111 条：联网"手动指定"时直接选的格式；nil = 按内置表。
    private var forcedWebSearchStrategyBinding: Binding<NativeWebSearchStrategy?> {
        Binding {
            nativeWebSearchRecord.forcedStrategy
        } set: { strategy in
            store.setForcedNativeWebSearchStrategy(strategy, for: store.currentConversationConfiguration)
        }
    }

    private var builtInWebSearchTitle: String {
        var configuration = store.currentConversationConfiguration
        configuration.nativeWebSearchStrategyOverride = nil
        if let strategy = configuration.nativeWebSearchStrategy, strategy.isAvailable {
            return "按内置表（\(strategy.title)）"
        }
        return "不联网"
    }

    private var isParameterProbeActive: Bool {
        store.isParameterProbeActive(for: store.currentConversationConfiguration)
    }

    private var parameterProbeStatusTitle: String {
        if isParameterProbeActive {
            return "探测中"
        }
        if parameterProbeMode != .automatic {
            return parameterProbeMode.title
        }
        if store.hasCompletedParameterProbe(for: store.currentConversationConfiguration) {
            return "已探测"
        }
        if store.hasParameterProbeResult(for: store.currentConversationConfiguration)
            || store.parameterProbeHistory(for: store.currentConversationConfiguration)
                .contains(where: { $0.outcome == .failed }) {
            return "未完成"
        }
        return "待探测"
    }

    private var parameterProbeCompletionMessage: String {
        if store.hasCompletedParameterProbe(for: store.currentConversationConfiguration) {
            return "探测完成：已获得生成参数结果。"
        }
        if let failure = store.parameterProbeHistory(for: store.currentConversationConfiguration)
            .first(where: { $0.outcome == .failed }) {
            let status = failure.httpStatusCode.map { "HTTP \($0) · " } ?? ""
            return "\(failure.stage)未完成：\(status)\(failure.detail)"
        }
        if store.hasParameterProbeResult(for: store.currentConversationConfiguration) {
            return "探测未完成：已保存部分结果，未知参数会在下次进入时继续检测。"
        }
        return "探测失败：基础请求未成功，未获得参数结果。"
    }

    private var isImageInputProbeActive: Bool {
        store.isImageInputProbeActive(for: store.currentConversationConfiguration)
    }

    private var imageInputStatusTitle: String {
        isImageInputProbeActive ? "探测中" : featureCapability.imageInput.shortTitle
    }

    private var isNativeWebSearchProbeActive: Bool {
        store.isNativeWebSearchProbeActive(for: store.currentConversationConfiguration)
    }

    private var nativeWebSearchRecord: NativeWebSearchFormatRecord {
        store.nativeWebSearchRecord(for: store.currentConversationConfiguration)
    }

    private var nativeWebSearchProbeResults: [NativeWebSearchStrategy] {
        applicableWebSearchStrategies.filter {
            nativeWebSearchRecord.state($0) != .unknown
        }
    }

    private var hasAcceptedNativeWebSearchCandidate: Bool {
        nativeWebSearchRecord.probeStates.values.contains(.accepted)
    }

    private var applicableWebSearchStrategies: [NativeWebSearchStrategy] {
        NativeWebSearchStrategy.applicableStrategies(
            for: store.currentConversationConfiguration.protocolMode
        )
    }

    private var manualWebSearchStrategies: [NativeWebSearchStrategy] {
        applicableWebSearchStrategies.filter {
            nativeWebSearchRecord.state($0) == .supported
        }
    }

    private var webSearchActionUnavailable: Bool {
        switch webSearchSetupMode {
        case .manual:
            return manualWebSearchStrategies.isEmpty
        case .detect, .detectAll:
            return applicableWebSearchStrategies.isEmpty
        }
    }

    private var manualWebSearchStrategyBinding: Binding<NativeWebSearchStrategy> {
        Binding {
            if manualWebSearchStrategies.contains(manualWebSearchStrategy) {
                return manualWebSearchStrategy
            }
            return currentWebSearchStrategy.flatMap { strategy in
                manualWebSearchStrategies.contains(strategy) ? strategy : nil
            } ?? manualWebSearchStrategies.first ?? .responsesWebSearch
        } set: { strategy in
            manualWebSearchStrategy = strategy
        }
    }

    private var currentWebSearchStrategy: NativeWebSearchStrategy? {
        if store.settings.webSearchProbeMode != .automatic {
            return store.currentConversationConfiguration.nativeWebSearchStrategy
        }
        return nativeWebSearchRecord.selectedStrategy
            ?? store.currentConversationConfiguration.nativeWebSearchStrategy
    }

    private var webSearchStatusTitle: String {
        if isNativeWebSearchProbeActive {
            return "探测中"
        }
        if store.currentConversationConfiguration.nativeWebSearchEnabled {
            return "已开启"
        }
        if store.settings.webSearchProbeMode == .manual {
            return store.currentConversationConfiguration.supportsNativeWebSearch ? "手动指定" : "未选格式"
        }
        if nativeWebSearchRecord.lastProbedAt != nil,
           nativeWebSearchRecord.selectedStrategy == nil {
            if hasAcceptedNativeWebSearchCandidate {
                return "待确认"
            }
            if nativeWebSearchRecord.probeStates.values.contains(.failed) {
                return "探测失败"
            }
            return "不支持"
        }
        if nativeWebSearchRecord.selectionMode == .automatic,
           nativeWebSearchRecord.detectedStrategy == nil,
           store.currentConversationConfiguration.nativeWebSearchCatalogEntry?.strategy.isAvailable == true {
            return "内置匹配"
        }
        return nativeWebSearchRecord.selectedState.shortTitle
    }

    private func configBinding<Value>(_ keyPath: WritableKeyPath<APIConfiguration, Value>) -> Binding<Value> {
        Binding {
            store.currentConversationConfiguration[keyPath: keyPath]
        } set: { newValue in
            var updated = store.currentConversationConfiguration
            updated[keyPath: keyPath] = newValue
            let didUpdate = store.updateSelectedConversationConfiguration(updated)
            if didUpdate, keyPath == \.protocolMode || keyPath == \.model {
                store.resetParameterProbeAndReprobe(for: store.currentConversationConfiguration)
            }
        }
    }

    private var protocolModeBinding: Binding<APIProtocolMode> {
        Binding {
            store.currentConversationConfiguration.protocolMode
        } set: { newValue in
            let current = store.currentConversationConfiguration
            guard store.updateModelProtocolMode(newValue, for: current) else {
                return
            }
            store.resetParameterProbeAndReprobe(
                for: store.currentConversationConfiguration,
                resetNativeWebSearch: true
            )
        }
    }

    private var conversationConfigurationBinding: Binding<APIConfiguration> {
        Binding {
            store.currentConversationConfiguration
        } set: { updated in
            store.updateSelectedConversationConfiguration(updated)
        }
    }

    private var conversationContextWindowBinding: Binding<Int> {
        Binding {
            store.currentConversationConfiguration.contextWindowTokens
        } set: { newValue in
            var updated = store.currentConversationConfiguration
            updated.contextWindowTokens = newValue <= 0 ? 0 : updated.clampedManualContextWindow(newValue)
            store.updateSelectedConversationConfiguration(updated)
        }
    }

    private func reprobeParameterSupport() {
        let configuration = store.currentConversationConfiguration

        guard !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            parameterProbeMessage = "请先选择模型。"
            return
        }

        guard !configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            parameterProbeMessage = "请先填写接口地址。"
            return
        }

        guard !store.apiKey(for: configuration).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            parameterProbeMessage = "请先填写 API Key。"
            return
        }

        store.resetParameterProbeAndReprobe(
            for: configuration,
            resetImageInput: false
        )
        awaitsParameterProbeCompletion = true
        parameterProbeMessage = "正在请求探测……"
    }

    private func reprobeImageInput() {
        let configuration = store.currentConversationConfiguration

        guard !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            imageInputProbeMessage = "请先选择模型。"
            return
        }
        guard !configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            imageInputProbeMessage = "请先填写接口地址。"
            return
        }
        guard !store.apiKey(for: configuration).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            imageInputProbeMessage = "请先填写 API Key。"
            return
        }

        store.resetImageInputProbeAndReprobe(for: configuration)
        awaitsImageInputProbeCompletion = true
        imageInputProbeMessage = "正在请求探测……"
    }

    private func applyWebSearchSetupMode() {
        let configuration = store.currentConversationConfiguration

        guard !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            webSearchDetectionMessage = "请先选择模型。"
            return
        }
        guard !configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            webSearchDetectionMessage = "请先填写接口地址。"
            return
        }
        switch webSearchSetupMode {
        case .manual:
            guard !manualWebSearchStrategies.isEmpty else {
                webSearchDetectionMessage = "还没有确认能用的格式。先用“检测”或“全部检测”找一个。"
                return
            }
            let strategy = manualWebSearchStrategyBinding.wrappedValue
            if store.selectNativeWebSearchStrategy(strategy, for: configuration) {
                webSearchDetectionMessage = "已手动选择已确认支持的格式：\(strategy.title)。"
            } else {
                webSearchDetectionMessage = "该格式尚未被确认支持，请重新检测。"
            }
        case .detect, .detectAll:
            guard !store.apiKey(for: configuration).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                webSearchDetectionMessage = "请先填写 API Key。"
                return
            }
            awaitsNativeWebSearchProbeCompletion = true
            webSearchDetectionMessage = "正在请求探测……"
            let scope: NativeWebSearchProbeScope = webSearchSetupMode == .detect ? .quick : .all
            Task {
                let result = await store.detectNativeWebSearch(for: configuration, scope: scope)
                awaitsNativeWebSearchProbeCompletion = false
                webSearchDetectionMessage = webSearchDetectionSummary(
                    selectedStrategy: result.selectedStrategy,
                    states: result.states
                )
            }
        }
    }

    private var savedWebSearchDetectionSummary: String {
        let states = nativeWebSearchRecord.probeStates.reduce(
            into: [NativeWebSearchStrategy: ModelCapabilityProbeState]()
        ) { result, item in
            guard let strategy = NativeWebSearchStrategy(rawValue: item.key) else {
                return
            }
            result[strategy] = item.value
        }
        return webSearchDetectionSummary(
            selectedStrategy: nativeWebSearchRecord.selectedStrategy,
            states: states
        )
    }

    private func webSearchDetectionSummary(
        selectedStrategy: NativeWebSearchStrategy?,
        states: [NativeWebSearchStrategy: ModelCapabilityProbeState]
    ) -> String {
        if let selectedStrategy,
           states[selectedStrategy] == .supported {
            return "检测成功：已确认 \(selectedStrategy.title) 可以实际联网。"
        }

        let acceptedCount = states.values.filter { $0 == .accepted }.count
        if acceptedCount > 0 {
            return "检测完成但未确认联网：有 \(acceptedCount) 种格式被接口接受，但响应没有联网证据，暂不自动开启。"
        }

        if !states.isEmpty,
           states.values.allSatisfy({ $0 == .unsupported }) {
            return "检测完成：当前请求格式不支持已知联网字段。"
        }

        if states.values.contains(.failed) {
            return "检测失败：没有确认可用的联网格式，请检查请求格式或接口协议。"
        }

        return "没有获得可用的联网检测结果。"
    }

    private func switchConversationToResponses() {
        var updated = store.currentConversationConfiguration
        updated.protocolMode = .responses
        guard store.updateSelectedConversationConfiguration(updated) else {
            return
        }
        store.resetParameterProbeAndReprobe(for: store.currentConversationConfiguration)
        manualWebSearchStrategy = .responsesWebSearch
        webSearchSetupMode = .detect
        webSearchDetectionMessage = "已切换为 Responses API，请开始检测。"
    }

    /// 这个对话的上下文压缩（第 69 条）：改了只管这个对话；设置里的是全部对话的默认。
    private var compactionModeBinding: Binding<ContextCompactionMode> {
        Binding {
            store.contextCompactionMode(in: store.selectedSession)
        } set: { mode in
            store.updateSelectedConversationCompactionMode(mode)
        }
    }

    /// 长期记忆、上下文压缩下面那句：只管这个对话；没改过就跟着设置。
    private func followsSettingsNote(overridden: Bool, defaultValue: String) -> String {
        overridden
            ? "只管这个对话，已经和设置里的默认（\(defaultValue)）分开。"
            : "跟着设置里的默认（\(defaultValue)）；在这里改了就只管这个对话。"
    }

    private var thisConversationFooter: String {
        var lines: [String] = []
        if !store.currentConversationConfiguration.supportsNativeWebSearch {
            switch store.settings.webSearchProbeMode {
            case .automatic:
                lines.append("联网搜索还不能用：先在下面“模型能力 → 联网搜索”里检测。")
            case .manual, .forced:   // "强制发送"只给图片用
                lines.append("联网搜索还不能用：先在下面“模型能力 → 联网搜索”里选一种格式。")
            case .omitted:
                break
            }
        }
        lines.append(store.currentConversationConfiguration.protocolMode.supportsLocalTools
                     ? AdvancedTools.panelSummary
                     : "当前请求格式用不了\(AdvancedTools.displayName)。")
        return lines.joined(separator: "\n")
    }

}
