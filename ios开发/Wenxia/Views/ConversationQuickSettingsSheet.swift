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
            // 第 246 条（11-22 用户："联网应该不用强制 直接手动选择就行"）：没检测过的格式也能选。
            return "不发送检测请求，直接按你选的格式发送。没检测过的格式，服务不支持时请求会报错。"
        }
    }
}

/// 对话设置点进去的二级页（第 213 条，11-17 用户选了"开关磁贴"那版："第一个有点意思 就先做这两个"）。
/// 首屏只放开关和入口，细项（探测、说明、改回跟着设置）都在这里，不再折叠套折叠。
enum ConversationSettingsPage: Hashable {
    case systemPrompt
    case context
    case memory
    case parameters
    /// 第 245 条：思考强度从"生成参数"里拿出来单独一页，首屏第四块磁贴点进来。
    case reasoning
    case imageInput
    case webSearch
}

struct ConversationQuickSettingsSheet: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var parameterProbeMessage: String?
    @State private var isShowingProtocolSelection = false
    @State private var webSearchSetupMode: WebSearchSetupMode = .detect
    /// 第 245、246 条：点"思考强度"磁贴、没设置好的"联网搜索"磁贴，进对应的二级页。
    @State private var tilePage: ConversationSettingsPage?
    @State private var webSearchDetectionMessage: String?
    @State private var imageInputProbeMessage: String?
    @State private var awaitsParameterProbeCompletion = false
    @State private var awaitsImageInputProbeCompletion = false
    @State private var awaitsNativeWebSearchProbeCompletion = false
    @State private var didAppear = false
    /// 第 171 条：发布版没买时点 Agent 开关先弹说明（`AgentUnlockSheet`）。
    @State private var isShowingAgentUnlock = false
    @ObservedObject private var agentPurchase = AgentPurchase.shared
    private let startPage: ConversationSettingsPage?

    /// 平时只传 store。另两个参数给回归截图用：`startPage` 直接从某个二级页开始画；`startsWithManualWebSearch` 让联网页从"手动选择"开始。
    init(store: ChatStore, startPage: ConversationSettingsPage? = nil, startsWithManualWebSearch: Bool = false) {
        self.store = store
        self.startPage = startPage
        _webSearchSetupMode = State(initialValue: startsWithManualWebSearch ? .manual : .detect)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let startPage {
                    page(startPage)
                } else {
                    rootForm
                }
            }
            .onAppear {
                // 第 213 条：从二级页返回首屏时 onAppear 会再来一次；这些只在打开对话设置时做一次（和原来一样）。
                guard !didAppear else { return }
                didAppear = true
                StallRecorder.mark("打开对话设置")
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
                   nativeWebSearchRecord.manualStrategy != nil {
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

    private var doneButton: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("完成") {
                store.saveSettings()
                dismiss()
            }
        }
    }

    /// 只有对话类配置、选好了请求格式，才有开关和这个对话的几项（图片生成配置只看请求格式）。
    private var isChatConversation: Bool {
        store.currentConversationConfiguration.hasSelectedRequestFormat
            && store.currentConversationConfiguration.protocolMode.category == .chat
    }

    // MARK: 首屏

    private var rootForm: some View {
        Form {
            // 第 69 条（10-23 用户："不要吧所有的东西都放到对话框的加号里面 多一个对话设置栏目"）：联网搜索、Agent 模式放最上面。
            // 第 213 条：四个开关做成磁贴，开着的一块是主题色。
            // 第 245 条（11-22 用户："把sse改成思考强度"）：第四块从流式输出换成思考强度（点了进它那页），流式输出挪到下面"模型"组。
            if isChatConversation {
                Section {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        // 第 111 条：高级设置"联网"选了"不传入"，这里不出现。
                        // 第 246 条（11-22 用户："这个联网不应该点不动""联网的小字说明是api自带的联网"）：
                        // 小字写明是接口自带的；还没设置好时不再灰着点不动，点了进联网格式页去选。
                        if store.settings.webSearchProbeMode != .omitted {
                            let isWebSearchReady = store.currentConversationConfiguration.supportsNativeWebSearch
                            Toggle("联网搜索", isOn: webSearchTileBinding)
                                .toggleStyle(ConversationTileToggleStyle(
                                    systemImage: "globe",
                                    status: "接口自带 · " + (isNativeWebSearchProbeActive
                                        ? "检测中"
                                        : (isWebSearchReady
                                            ? onOffTitle(store.currentConversationConfiguration.nativeWebSearchEnabled)
                                            : "未设置")),
                                    opensPage: !isWebSearchReady
                                ))
                        }
                        Toggle(AdvancedTools.displayName, isOn: agentBinding)
                            .toggleStyle(ConversationTileToggleStyle(
                                systemImage: AdvancedTools.composerSystemImage,
                                status: !store.currentConversationConfiguration.protocolMode.supportsLocalTools
                                    ? "这个格式用不了"
                                    : (agentPurchase.isUnlocked ? onOffTitle(agentBinding.wrappedValue) : "未解锁"),
                                showsLock: !agentPurchase.isUnlocked
                            ))
                            .disabled(!store.currentConversationConfiguration.protocolMode.supportsLocalTools)
                        Toggle("长期记忆", isOn: longTermMemoryBinding)
                            .toggleStyle(ConversationTileToggleStyle(
                                systemImage: "brain.head.profile",
                                status: onOffTitle(longTermMemoryBinding.wrappedValue)
                            ))
                        Toggle("思考强度", isOn: reasoningTileBinding)
                            .toggleStyle(ConversationTileToggleStyle(
                                systemImage: "lightbulb",
                                status: isParameterProbeActive ? "检测中" : reasoningSummary.title,
                                opensPage: true
                            ))
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } footer: {
                    if let tilesFooter {
                        Text(tilesFooter)
                    }
                }

                Section {
                    NavigationLink {
                        page(.systemPrompt)
                    } label: {
                        pageRow("系统提示词", systemImage: "text.quote",
                                value: store.currentConversationConfiguration.instructions
                                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未设置" : "已设置")
                    }
                    NavigationLink {
                        page(.context)
                    } label: {
                        pageRow("上下文", systemImage: "square.stack.3d.up", value: contextSummary)
                    }
                    NavigationLink {
                        page(.memory)
                    } label: {
                        pageRow("记忆", systemImage: "brain.head.profile", value: "\(store.persistentMemories.count) 条")
                    }
                    // 第 81 条⑥：这个对话的文件夹（看、预览、删、加）。
                    if let sessionID = store.selectedSession?.id {
                        NavigationLink {
                            ConversationFolderPage(sessionID: sessionID)
                        } label: {
                            pageRow("文件夹", systemImage: "folder", value: "\(ConversationFiles.fileCount(sessionID: sessionID)) 个文件")
                        }
                    }
                    // 第 259 条（11-24 用户："34我的意思直接去掉吧"）：原来这里最后一行"工具记录 N 条"（只显示条数、点不进去），去掉了。
                } header: {
                    // 第 252 条（11-23 用户："不用单独解释模型配置ai工具记录啥的啥的 把那行小字去掉"）：下面原来那行
                    // "这里改的只管这个对话，没改的跟着设置走。有工具记录时 AI 能查。"去掉了。
                    Text("这个对话")
                }
            }

            Section {
                Button {
                    isShowingProtocolSelection = true
                } label: {
                    HStack(spacing: 8) {
                        pageRow("请求格式", systemImage: "arrow.left.arrow.right",
                                value: store.currentConversationConfiguration.hasSelectedRequestFormat
                                    ? store.currentConversationConfiguration.protocolMode.compactTitle
                                        .replacingOccurrences(of: " 兼容格式", with: "")
                                    : "未选择")
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !store.currentConversationConfiguration.hasSelectedRequestFormat {
                    Label("请先选择请求格式。", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if store.currentConversationConfiguration.protocolMode.category == .chat {
                    NavigationLink {
                        page(.parameters)
                    } label: {
                        pageRow("生成参数", systemImage: "slider.horizontal.3", value: parameterProbeStatusTitle)
                    }
                    // 第 111 条：高级设置"图片"选了"不传入"，这一项不出现。
                    if store.settings.imageInputProbeMode != .omitted {
                        NavigationLink {
                            page(.imageInput)
                        } label: {
                            pageRow("图片输入", systemImage: "photo", value: imageInputStatusTitle)
                        }
                    }
                    // 第 111 条：高级设置"联网"选了"不传入"，这一项不出现。
                    if store.settings.webSearchProbeMode != .omitted {
                        NavigationLink {
                            page(.webSearch)
                        } label: {
                            pageRow("联网格式", systemImage: "globe", value: webSearchStatusTitle)
                        }
                    }
                    // 第 245 条：流式输出原来是首屏第四块磁贴，那块换成思考强度后挪到这里，做普通开关行（有的中转不支持流式，得能关）。
                    if store.currentConversationConfiguration.protocolMode.supportsStreaming {
                        Toggle(isOn: configBinding(\.streamResponses)) {
                            rowLabel("流式输出", systemImage: "text.bubble")
                        }
                    } else {
                        pageRow("流式输出", systemImage: "text.bubble", value: "这个格式不支持")
                    }
                } else {
                    Label("当前为图片生成配置，对话上下文、流式输出和联网参数不适用。", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("模型")
            }
        }
        .listSectionSpacing(.compact)
        .navigationTitle("对话设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { doneButton }
        .navigationDestination(item: $tilePage) { page($0) }
    }

    /// 首屏一行：主题色图标、名字，右边写现在是什么。
    private func pageRow(_ title: String, systemImage: String, value: String) -> some View {
        HStack(spacing: 12) {
            rowLabel(title, systemImage: systemImage)
            Spacer(minLength: 8)
            Text(value)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    /// 首屏一行左边：主题色图标 + 名字（开关行也用，和别的行对齐）。
    private func rowLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(.tint)
                .frame(width: 24)
            Text(title)
        }
    }

    /// 第 246 条：联网磁贴。设置好了照常开关；还没设置好时点它进联网格式页（原来灰着点不动）。
    private var webSearchTileBinding: Binding<Bool> {
        Binding {
            store.currentConversationConfiguration.supportsNativeWebSearch
                && store.currentConversationConfiguration.nativeWebSearchEnabled
        } set: { newValue in
            if store.currentConversationConfiguration.supportsNativeWebSearch {
                configBinding(\.nativeWebSearchEnabled).wrappedValue = newValue
            } else {
                tilePage = .webSearch
            }
        }
    }

    /// 第 245 条：思考强度磁贴亮不亮跟着现在开没开思考；点它只是进思考强度页，不在首屏直接改档位。
    private var reasoningTileBinding: Binding<Bool> {
        Binding {
            reasoningSummary.isOn
        } set: { _ in
            tilePage = .reasoning
        }
    }

    private var reasoningSummary: (title: String, isOn: Bool) {
        ParameterControlGroup.reasoningSummary(
            configuration: store.currentConversationConfiguration,
            parameterSupport: store.parameterSupport
        )
    }

    private func onOffTitle(_ isOn: Bool) -> String {
        isOn ? "已开" : "已关"
    }

    /// 磁贴下面那句：联网是接口自带的（第 246 条），再说哪块为什么用不了（原来这里还有一大段 Agent 说明，输入栏的 Agent 面板里有同一段）。
    private var tilesFooter: String? {
        var lines: [String] = []
        if store.settings.webSearchProbeMode != .omitted {
            lines.append("联网搜索是接口自带的联网；\(AdvancedTools.displayName)用 App 自己的浏览器，不需要接口支持联网。")
            if !store.currentConversationConfiguration.supportsNativeWebSearch {
                lines.append("联网搜索还没设置好：点它选一种联网格式。")
            }
        }
        if !store.currentConversationConfiguration.protocolMode.supportsLocalTools {
            lines.append("当前请求格式用不了\(AdvancedTools.displayName)。")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// 首屏"上下文"那行右边：压缩方式和现在压没压。
    private var contextSummary: String {
        let mode = store.contextCompactionMode(in: store.selectedSession)
        let modeTitle = mode == .off ? "不压缩" : "\(mode.title)压缩"
        return store.selectedSession?.activeCompactState == nil ? modeTitle : "\(modeTitle) · 已压缩"
    }

    private var agentBinding: Binding<Bool> {
        Binding {
            store.selectedSession?.conversationSettings?.advancedToolsEnabled == true
        } set: { enabled in
            if enabled && !agentPurchase.isUnlocked {
                isShowingAgentUnlock = true
            } else {
                _ = store.updateSelectedConversationAdvancedToolsEnabled(enabled)
            }
        }
    }

    private var longTermMemoryBinding: Binding<Bool> {
        Binding {
            store.longTermMemoryEnabled(in: store.selectedSession)
        } set: { isOn in
            store.updateSelectedConversationLongTermMemory(isOn)
        }
    }

    // MARK: 二级页

    @ViewBuilder
    private func page(_ page: ConversationSettingsPage) -> some View {
        Group {
            switch page {
            case .systemPrompt: systemPromptPage
            case .context: contextPage
            case .memory: memoryPage
            case .parameters: parametersPage
            case .reasoning: reasoningPage
            case .imageInput: imageInputPage
            case .webSearch: webSearchPage
            }
        }
        .listSectionSpacing(.compact)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { doneButton }
    }

    private var systemPromptPage: some View {
        Form {
            SystemPromptEditorSections(
                store: store,
                text: configBinding(\.instructions),
                editorMinHeight: 220
            )
        }
        .navigationTitle("系统提示词")
    }

    /// 第 213 条：原来"请求"里的上下文上限、自动压缩阈值和"上下文压缩"一组合到这一页；阈值只出现一次（原来两组各一次）。
    private var contextPage: some View {
        Form {
            Section {
                Picker("历史消息", selection: configBinding(\.memoryMode)) {
                    ForEach(ConversationMemoryMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }

            Section("上限") {
                ContextWindowLimitControl(
                    configuration: store.currentConversationConfiguration,
                    value: conversationContextWindowBinding,
                    compactionPercentage: configBinding(\.automaticCompactionUsagePercentage),
                    compactionTokenLimit: configBinding(\.automaticCompactionTokenLimit)
                )
            }

            Section {
                Picker("模式", selection: compactionModeBinding) {
                    ForEach(ContextCompactionMode.selectionOrder) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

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
                Text("压缩")
            } footer: {
                Text(followsSettingsNote(overridden: store.selectedSession?.conversationSettings?.contextCompactionMode != nil,
                                         defaultValue: store.settings.contextCompactionMode.title))
            }
        }
        .navigationTitle("上下文")
    }

    // 第 69 条：原来"关闭 / 手动 / 自动"，"手动""自动"实际一样，合成一个开关；开着时"立即整理"随时能点。
    private var memoryPage: some View {
        Form {
            Section {
                Toggle("长期记忆", isOn: longTermMemoryBinding)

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
            } footer: {
                Text(followsSettingsNote(overridden: store.selectedSession?.conversationSettings?.longTermMemoryEnabled != nil,
                                         defaultValue: store.settings.persistentMemoryMode.isOn ? "开" : "关"))
            }
        }
        .navigationTitle("长期记忆")
    }

    // 第 245 条：思考强度挪到自己那页；这页只管温度、Top P、最大输出长度这类，跟着高级设置"参数"走。
    private var parametersPage: some View {
        Form {
            Section {
                ParameterControlGroup(
                    configuration: conversationConfigurationBinding,
                    parameterSupport: store.parameterSupport,
                    probeMode: parameterProbeMode,
                    scope: .generation
                ) { configuration, parameter, override in
                    store.setParameterOverride(override, for: configuration, parameter: parameter)
                }

                switch parameterProbeMode {
                case .manual, .forced:   // "强制发送"只给图片用，参数这里当手动指定
                    Label("设成“手动”的参数会照样发出去，服务不支持时请求会报错。", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                case .omitted:
                    Text("高级设置里“参数”选了“不传入”：温度这类参数都不发，这里没有可调的。思考强度在对话设置首屏的“思考强度”里单独设。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                case .automatic:
                    ProbeActionButton(
                        title: "重新探测生成参数",
                        systemImage: "arrow.clockwise.circle",
                        isRunning: isParameterProbeActive,
                        action: reprobeParameterSupport
                    )
                    .disabled(store.isSending || isParameterProbeActive)

                    Text("检测这个模型支持哪些生成参数，会顺带检测思考档位。会发送少量测试请求，可能产生少量 Token 消耗。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let parameterProbeMessage {
                        SimpleProbeStatusView(
                            isRunning: isParameterProbeActive,
                            message: parameterProbeMessage
                        )
                    }
                }

                // 第 260 条（11-24 用户："34我的意思直接去掉吧"）：原来开发版这里有"探测历史"一页（第 171 条，发布版本来就不出），去掉了。
                // 记录还照存（只开发版），探测没成功时上面那行提示要用它说哪一步、什么错。
            }
        }
        .navigationTitle("生成参数")
    }

    /// 第 245 条（11-22 用户："思考强度不应该放到这个啥里面"）：思考强度单独一页。档位选择、"未确认"的说明照旧用 `ParameterControl`；
    /// 检测按钮和生成参数页是同一个探测（高级设置"参数"不是自动探测时只检测思考档位）。
    private var reasoningPage: some View {
        Form {
            Section {
                ParameterControlGroup(
                    configuration: conversationConfigurationBinding,
                    parameterSupport: store.parameterSupport,
                    probeMode: parameterProbeMode,
                    scope: .reasoning,
                    onForcedSwitchChange: { configuration, strategy in
                        store.setForcedReasoningSwitch(strategy, for: configuration)
                    }
                ) { configuration, parameter, override in
                    store.setParameterOverride(override, for: configuration, parameter: parameter)
                }

                ProbeActionButton(
                    title: "重新探测思考档位",
                    systemImage: "arrow.clockwise.circle",
                    isRunning: isParameterProbeActive,
                    action: reprobeParameterSupport
                )
                .disabled(store.isSending || isParameterProbeActive)

                Text(parameterProbeMode == .automatic
                     ? "检测这个模型支持哪些思考档位，会和生成参数一起检测。会发送少量测试请求，可能产生少量 Token 消耗。"
                     : "检测这个模型支持哪些思考档位。会发送少量测试请求，可能产生少量 Token 消耗。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let parameterProbeMessage {
                    SimpleProbeStatusView(
                        isRunning: isParameterProbeActive,
                        message: parameterProbeMessage
                    )
                }
            } footer: {
                Text("思考强度不受高级设置里“参数”的影响。")
            }
        }
        .navigationTitle("思考强度")
    }

    private var imageInputPage: some View {
        Form {
            Section {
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
            }
        }
        .navigationTitle("图片输入")
    }

    // 第 62 条（用户 10-23："网络请求格式检测和手动选择 这个ui显示有点问题"）：按"能不能用 → 怎么确定格式 → 结果"排。
    // 第 213 条：原来的折叠（搜索选项、各格式检测结果）改成这一页里的分组。
    private var webSearchPage: some View {
        Form {
            Section {
                if store.settings.webSearchProbeMode == .manual {
                    // 第 244 条：原来是挤在一行里的下拉菜单，格式名长了会把左边的字挤变形；改成一行一个格式、选中打勾。
                    webSearchFormatRow(builtInWebSearchTitle, isSelected: nativeWebSearchRecord.forcedStrategy == nil) {
                        store.setForcedNativeWebSearchStrategy(nil, for: store.currentConversationConfiguration)
                    }
                    ForEach(applicableWebSearchStrategies) { strategy in
                        webSearchFormatRow(strategy.title, isSelected: nativeWebSearchRecord.forcedStrategy == strategy) {
                            store.setForcedNativeWebSearchStrategy(strategy, for: store.currentConversationConfiguration)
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
                         : "还不能用：先检测，或在“手动选择”里直接选一种格式。")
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

                if store.currentConversationConfiguration.needsResponsesForOpenAIWebSearch {
                    Label(
                        // 第 264 条（11-25 用户："哪来的去掉吧"）：不点名服务商，原来写"当前 OpenAI 模型的……"。
                        "当前模型的官方联网需要 Responses 请求格式。",
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)

                    Button("切换为 Responses API") {
                        switchConversationToResponses()
                    }
                }
            }

            if currentWebSearchStrategy == .responsesWebSearch
                || currentWebSearchStrategy == .responsesWebSearchPreview {
                Section("搜索选项") {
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

            if store.settings.webSearchProbeMode == .automatic {
                Section {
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

                    if webSearchSetupMode != .manual {
                        ProbeActionButton(
                            title: webSearchSetupMode.actionTitle,
                            systemImage: webSearchSetupMode.systemImage,
                            isRunning: isNativeWebSearchProbeActive,
                            action: applyWebSearchSetupMode
                        )
                        .disabled(isNativeWebSearchProbeActive || store.isSending || applicableWebSearchStrategies.isEmpty)
                    }

                    if let webSearchDetectionMessage {
                        SimpleProbeStatusView(
                            isRunning: isNativeWebSearchProbeActive,
                            message: webSearchDetectionMessage
                        )
                    }
                }
            }

            // 第 244、246 条（11-22 用户："联网应该不用强制 直接手动选择就行"）：手动选择列出这个请求格式能用的全部格式，
            // 检测通过的标"已确认"；点一下就用这个格式，不用再点"使用此格式"。原来只列检测通过的，一个没通过就什么都选不了。
            if store.settings.webSearchProbeMode == .automatic, webSearchSetupMode == .manual {
                Section {
                    if applicableWebSearchStrategies.isEmpty {
                        Text("这个请求格式没有可选的联网格式。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(applicableWebSearchStrategies) { strategy in
                        webSearchFormatRow(
                            strategy.title,
                            detail: nativeWebSearchRecord.state(strategy) == .supported ? "已确认" : nil,
                            isSelected: nativeWebSearchRecord.selectionMode == .manual
                                && nativeWebSearchRecord.manualStrategy == strategy
                        ) {
                            selectManualWebSearchStrategy(strategy)
                        }
                    }
                } header: {
                    Text("选一种格式")
                }
            }

            if !nativeWebSearchProbeResults.isEmpty {
                Section("各格式检测结果") {
                    ForEach(nativeWebSearchProbeResults) { strategy in
                        let presentation = nativeWebSearchRecord
                            .state(strategy)
                            .presentation(acceptedTitle: "接口接受，未确认联网")
                        // 第 258 条（11-24 用户截图"每行很高、大片空白"，11-27 模拟器复现）：原来是 LabeledContent 里放 Label，
                        // 每行被撑得很高、状态前的图标也不显示（图标名写错，见 ChatProbeStatusViews）。
                        // 11-28 第二次改：第一次改成"名字在左、Label 在右（fixedSize）"，行照样很高、状态字还不见了。单独写小程序
                        // 照这页结构试了五种（tests/results/20261127-1.7-256-258/258-exp-*.png）：毛病出在表单行右边放系统 Label，
                        // 不用 Label、图标和字自己摆就正常。现在和上面"选一种格式"一个样子：名字一行（长了折行），下面一行小字写状态。
                        VStack(alignment: .leading, spacing: 2) {
                            Text(strategy.title)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 4) {
                                Image(systemName: presentation.systemImage)
                                Text(presentation.title)
                            }
                            .font(.caption)
                            .foregroundStyle(presentation.tint)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle("联网搜索")
    }

    /// 联网格式一行：名字（长了就折行）、下面一行小字（如"已确认"），选中的打勾。
    private func webSearchFormatRow(
        _ title: String,
        detail: String? = nil,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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

    /// 第 246 条：手动选一种联网格式，没检测过的也能选（服务不支持时请求会报错）。
    private func selectManualWebSearchStrategy(_ strategy: NativeWebSearchStrategy) {
        guard store.selectNativeWebSearchStrategy(strategy, for: store.currentConversationConfiguration) else {
            webSearchDetectionMessage = "这个配置还没保存，先保存再选格式。"
            return
        }
        webSearchDetectionMessage = nativeWebSearchRecord.state(strategy) == .supported
            ? "已选：\(strategy.title)（已确认）。"
            : "已选：\(strategy.title)。这个格式没检测过，服务不支持时请求会报错。"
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
            // 手动选择没有这个按钮：点格式那一行就选上（`selectManualWebSearchStrategy`）。
            return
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
}

/// 对话设置顶上的开关磁贴（第 213 条，11-17 用户选的"开关磁贴"）：开着的一块主题色淡底、主题色图标。
/// 读屏和回归照常当一个开关（`accessibilityRepresentation`，值是 0 / 1）。
/// `opensPage`（第 245、246 条）：点了是进二级页（思考强度、还没设置好的联网），读屏当按钮读，值是那行小字。
private struct ConversationTileToggleStyle: ToggleStyle {
    let systemImage: String
    let status: String
    var showsLock = false
    var opensPage = false

    func makeBody(configuration: Configuration) -> some View {
        ConversationTile(configuration: configuration, systemImage: systemImage, status: status, showsLock: showsLock, opensPage: opensPage)
    }
}

private struct ConversationTile: View {
    let configuration: ToggleStyleConfiguration
    let systemImage: String
    let status: String
    let showsLock: Bool
    let opensPage: Bool
    @Environment(\.isEnabled) private var isEnabled

    @ViewBuilder
    var body: some View {
        if opensPage {
            tile
                .accessibilityRepresentation {
                    Button {
                        configuration.isOn.toggle()
                    } label: {
                        configuration.label
                    }
                    .accessibilityValue(status)
                }
        } else {
            tile
                .accessibilityRepresentation {
                    Toggle(isOn: configuration.$isOn) {
                        configuration.label
                    }
                }
        }
    }

    private var tile: some View {
        let isOn = configuration.isOn && isEnabled
        return Button {
            configuration.isOn.toggle()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: systemImage)
                        .font(.title3)
                    Spacer(minLength: 4)
                    if showsLock {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                    }
                }
                .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                configuration.label
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isOn ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(Color(uiColor: .secondarySystemGroupedBackground)))
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(isEnabled ? 1 : 0.55)
        }
        .buttonStyle(.plain)
    }
}
