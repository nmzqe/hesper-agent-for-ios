import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import Combine

struct ChatView: View {
    @ObservedObject var store: ChatStore
    /// Expensive chat rendering is disabled while a sibling page is visible.
    var isPresentationActive: Bool = true
    var onOpenMenu: (() -> Void)?
    /// 第 332 条：当前对话显示出来（"加载对话中"没了，或者是空对话）时告诉外面，开屏据此淡出。
    var onContentShown: (() -> Void)? = nil
    /// Optional injection point for the durable recovery coordinator.
    var interruptedToolRecovery: ((UUID) -> InterruptedToolRecovery?)? = nil
    var onRetryInterruptedTool: ((InterruptedToolRecovery) -> Bool)? = nil
    var onContinueAfterInterruptedTool: ((InterruptedToolRecovery) -> Bool)? = nil
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.legibilityWeight) private var legibility
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isComposerFocused: Bool
    /// 第 141 条：屏幕底部安全区多高（有 Home 条的机型 34 点），输入框下那行小字只画在这块空地上。
    /// 用几何变化回调记下来，不在界面计算里直接读窗口（那样会让 SwiftUI 刷新出现循环，整页不再更新）。
    @State private var bottomSafeInset: CGFloat = 0
    @State private var showingModelPicker = false
    @State private var showingConversationSettings = false
    /// 第 138 条：被系统停掉那行红字后面的叹号里点"去看后台与提醒"，弹出那页（11-11 前叫定位保活）。
    @State private var showingKeepAliveSettings = false
    /// 第 80 条：相册一次能选多张，按勾选顺序加进来。
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showingPhotoPicker = false
    @State private var showingCameraEditor = false
    @State private var showingFileImporter = false
    /// 输入栏"+"菜单里点了"Agent 模式"弹的页（10-23 第三轮）。
    @State private var showingAdvancedToolsSheet = false
    /// 第 313 条：没买时点输入框下面灰的 Agent / 文件夹，弹解锁说明。
    @State private var showingAgentUnlock = false
    /// 第 313 条：输入框下面的文件夹按钮，弹这个对话的文件夹。
    @State private var showingConversationFolder = false
    /// 第 255 条：Agent 面板里点"完全权限已打开"，面板收起后弹 Agent 模式设置页。
    @State private var openAgentSettingsAfterPanel = false
    @State private var showingAgentSettings = false
    /// 回答里的文件链接点了要去哪（第 86 条）。
    @ObservedObject private var fileLink = ConversationFileLink.shared
    @State private var editingMessageID: UUID?
    private var shouldAutoScrollToBottom: Bool {
        get { scrollController.shouldAutoScrollToBottom }
        nonmutating set { scrollController.shouldAutoScrollToBottom = newValue }
    }
    private var isUserScrollingMessages: Bool {
        get { scrollController.isUserScrollingMessages }
        nonmutating set { scrollController.isUserScrollingMessages = newValue }
    }
    /// Publishing the distance only tells the bottom button to appear or hide,
    /// so it goes through the controller's narrow observable object. Assigning
    /// it on the controller itself would invalidate this whole view — and the
    /// message list inside it — on every display-link tick of a scroll.
    private func setDistanceFromBottom(_ value: CGFloat) {
        scrollController.updateDistanceFromBottom(value)
    }
    @State private var expandedReasoningMessageIDs: Set<UUID> = []
    /// 分轮显示时前几轮思考框各自的展开状态（键是那一轮第一段工具记录的 ID）。
    @State private var reasoningRoundExpansion: [UUID: Bool] = [:]
    @State private var corruptionDetails: [ConversationCorruptionRecord] = []
    @State private var isCorruptionDetailsPresented = false
    /// 第 41 条：每个对话一层列表（各自的准备状态、跟随底部状态），见 `ConversationLayers`。
    @StateObject private var layers = ConversationLayers()
    @State private var messageViewportWidth: CGFloat = 0
    @State private var presentedSessionID: UUID?
    /// 第 329 条：进子代理页从右往左推进来、退出时主对话从左边稍稍滑回（12-13 用户："点击去就从右往左进入 全覆盖就行"）。
    @State private var subagentSlide: CGFloat = 0

    /// 当前对话那一层（没有对话时是一份空的）。
    private var currentLayer: ConversationLayer {
        layers.layer(for: store.selectedSession?.id ?? ConversationLayers.noSessionID)
    }
    private var scrollController: ChatScrollController { currentLayer.scroll }
    private var conversationPresentation: PreparedConversationPresentation { currentLayer.presentation }

    private var isEmptyConversation: Bool {
        guard let session = store.selectedSession else { return false }
        return session.messages.isEmpty && session.corruptionRecords.isEmpty
    }

    private var isLoadingConversation: Bool {
        guard let id = store.selectedSessionID, !isEmptyConversation else { return false }
        return presentedSessionID != id && !isKeptLayerReady(id)
    }

    /// 这一层现在显示：是当前对话，并且已经显示过，或者是留着、显示过的那一层（切回来直接换过去，不加载、不淡入）。
    private func isShowingLayer(_ id: UUID) -> Bool {
        id == store.selectedSession?.id && !isEmptyConversation
            && (presentedSessionID == id || isKeptLayerReady(id))
    }

    /// 留着、显示过、排版环境（宽度、字号、深浅色等）也没变的那一层：切回来直接换过去。环境变了照旧重新准备。
    private func isKeptLayerReady(_ id: UUID) -> Bool {
        layers.isReadyToShow(id, key: PreparationKey(sessionID: id, environment: preparationEnvironment))
    }

    private var shouldRenderConversationContent: Bool {
        isPresentationActive && !showingCameraEditor
    }

    private let bottomFollowThreshold: CGFloat = 24
    private let bottomRearmThreshold = ChatScrollController.physicalBottomRearmDistance
    /// 恢复自动跟随只认“真正回到底部”。2026-09-18 用户明确要求：
    /// 原先“离底 24pt 以内就算回到底部”太松——流式输出时页面一直在长，
    /// 用户往上滑看历史、手停在离底十几点的位置，就会被判成“想回到底”而
    /// 被拽下去。现在只有距离不超过 `physicalBottomThreshold`（0.75pt）
    /// 才恢复跟随；点“回到底部”按钮走它自己的独立路径，不受此限制。
    private static let trueBottomThreshold = ChatScrollController.physicalBottomThreshold
    /// While following the bottom, do not correct until the visible distance
    /// exceeds this many points. Small increments accumulate silently, so the
    /// list does not micro-adjust every frame.
    private let bottomVisibleCorrectionThreshold: CGFloat = 12

    var body: some View {
        let _ = PresentationDiagnostics.event("ChatView.body")
        VStack(spacing: 0) {
            header

            GeometryReader { _ in
                ZStack {
                    // 第 41 条（2026-10-10，用户："切换到别的对话 这个对话照旧接受计算排列"）：每个对话一层列表，各干各的。
                    // 当前对话那一层显示；正在输出的、最近看过的留在后面（看不见、点不到、读屏读不到），正在输出的照常接收、
                    // 出字、排版。每层在 ForEach 里按对话 id 认身份，显示哪一层只改透明度，列表不拆不建：一行挂进别的列表
                    // 会被系统整个重建（tests/results/20261010-offscreen-progress/RESULTS.md §4）。留哪些见 `ConversationLayers`。
                    ForEach(layers.mounted, id: \.self) { sessionID in
                        // 空对话没有列表（下面是空白页），等第一条消息来了再建，和原来一样。
                        if let session = store.sessions.first(where: { $0.id == sessionID }),
                           !session.messages.isEmpty || !session.corruptionRecords.isEmpty {
                            conversationLayer(session, layer: layers.layer(for: sessionID))
                        }
                    }
                    if isEmptyConversation {
                        EmptyChatView(store: store)
                            .background(theme.screenBackground)
                    }
                    if isLoadingConversation {
                        VStack(spacing: 10) {
                            DotMatrixSpinner(color: theme.primaryText, dotSize: 4, gap: 2.4)
                            Text("加载对话中")
                                .font(.subheadline)
                                .foregroundStyle(theme.secondaryText)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(theme.screenBackground)
                        .transition(.opacity)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                // 第 296 条：小部件卡片按聊天区实际宽度算（`JavaScriptSandbox.chatCardWidth`），先记下再触发重画。
                JavaScriptSandbox.measuredChatWidth = width
                messageViewportWidth = width
            }
            .task(id: preparationKey) { await prepareSelectedConversation() }
            .task(id: versionCacheKey) { await prepareVersionCache() }
            .onChange(of: isLoadingConversation, initial: true) { _, loading in
                if !loading { onContentShown?() }
            }
            .onChange(of: shouldRenderConversationContent, initial: true) { _, active in
                conversationPresentation.activity.setActive(active)
                if !active {
                    scrollController.cancelFollowUpScrolls()
                    if conversationPresentation.sessionID == store.selectedSessionID,
                       let position = conversationPresentation.capturePosition?() {
                        conversationPresentation.initialPosition = position
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !isLoadingConversation {
                    ChatScrollToBottomButton(
                        state: scrollController.buttonState,
                        foreground: primaryActionTextColor,
                        background: primaryActionColor,
                        shadow: theme.shadow
                    ) {
                        scrollController.scrollToBottomFromButton()
                    }
                }
            }
            .overlay(alignment: .top) {
                statusBanners
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
            }
            // 浏览器小窗（第 52 条）：只显示当前对话自己的；它自己订阅 BrowserLiveWindow，这里不跟着每步截图重算。
            .overlay {
                BrowserFloatingWindow(sessionID: store.selectedSessionID, isAnswering: store.isSending) {
                    store.closeBrowserWindow()
                }
            }
            .onChange(of: store.selectedSession?.id) { _, new in
                // 第 41 条：留着的那一层原样换回来（阅读位置、跟随底部都不动）；新的一层从底部开始。
                // 思考框的展开状态按消息记，留着的那几层要原样保留，挤掉一层时再清（`trimLayers`）。
                if let new, !isKeptLayerReady(new) { resumeAutoScrollToBottom() }
                // 换过去的这个算一层：超过 3 层的这时就挤，不等它加载完（加载期间不多占一层）。
                trimLayers()
                corruptionDetails = []
                isCorruptionDetailsPresented = false
            }
            .onChange(of: store.sendingSessionIDs) { _, _ in
                // 一个对话写完了：它不再必留，超过 3 层时可以挤掉。
                trimLayers()
            }
            .onChange(of: store.sessions.count) { _, _ in
                // 删了对话：那一层一并拆掉。
                trimLayers()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                trimLayers(memoryPressure: true)
            }
            .onChange(of: store.selectedSession?.messages.count ?? 0) { oldCount, newCount in
                guard shouldRenderConversationContent, !isLoadingConversation, newCount > oldCount, canAutoScrollToBottom else {
                    return
                }
                // Message insertion runs inside SwiftUI's update transaction.
                // Defer the first layout/offset correction to the controller's
                // post-attach queue so `layoutIfNeeded()` cannot re-enter the
                // AttributeGraph transaction that is still rendering the row.
                scrollToBottomAfterLayout()
            }
            .onChange(of: streamingContentRevision) { _, _ in
                // 流式输出只在“跟随底部”模式下滚动；用户手动滚动会立即退出该模式。
                guard shouldRenderConversationContent, !isLoadingConversation, canAutoScrollToBottom else {
                    return
                }
                // The UIKit observer reacts to real content-height changes and
                // is the single offset writer while following. This revision
                // entry only keeps the state machine warm; it must not call
                // scrollToBottom itself or the same frame would issue two
                // corrections and micro-shake the list.
                scrollController.resumeAutomaticFollowing()
            }

            // 第 329 条：子代理交回以后页面只读，输入框换成一行说明。
            if store.selectedSubagentAcceptsInput {
                composer
                    .disabled(isLoadingConversation)
            } else if let info = store.selectedSession?.subagent {
                subagentReadOnlyBar(info)
            }
        }
        .offset(x: subagentSlide)
        .clipped()
        .onChange(of: store.selectedSession?.id) { old, new in
            slideForSubagentPage(from: old, to: new)
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomSafeInset = $0 }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showingModelPicker) {
            ModelPickerSheet(store: store) {
                showingModelPicker = false
            }
            .presentationDetents([.fraction(0.76), .large])
            .presentationDragIndicator(.visible)
            .presentationContentInteraction(.scrolls)
        }
        .sheet(isPresented: $showingAdvancedToolsSheet, onDismiss: {
            if openAgentSettingsAfterPanel {
                openAgentSettingsAfterPanel = false
                showingAgentSettings = true
            }
        }) {
            AdvancedToolsSheet(isEnabled: advancedToolsEnabled,
                               fullPermission: store.settings.fullAgentPermission,
                               unavailableReason: supportsAdvancedTools
                                   ? nil
                                   : "当前请求格式用不了\(AdvancedTools.displayName)，可以在对话设置里换请求格式。",
                               onOpenSettings: { openAgentSettingsAfterPanel = true }) { setAdvancedTools($0) }
                .environment(\.appThemeStyle, theme)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        // 第 313 条：和对话设置里的 Agent 开关一样，没买先弹解锁说明，买了就打开。
        .sheet(isPresented: $showingAgentUnlock) {
            AgentUnlockSheet {
                _ = store.updateSelectedConversationAdvancedToolsEnabled(true)
            }
        }
        // 第 313 条：这个对话的文件夹，和对话设置里"文件夹"那行进去的是同一页。
        .sheet(isPresented: $showingConversationFolder) {
            if let sessionID = store.selectedSession?.id {
                NavigationStack {
                    ConversationFolderPage(sessionID: sessionID)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { showingConversationFolder = false }
                            }
                        }
                }
                .environment(\.appThemeStyle, theme)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: $showingAgentSettings) {
            NavigationStack {
                AgentSettingsPage(store: store)
                    .navigationDestination(for: SettingsRoute.self) { route in
                        switch route {
                        case .browser:
                            BrowserSettingsPage(store: store)
                        case .alarms:
                            if #available(iOS 26.0, *) {
                                AppAlarmsPage()
                            }
                        case .subagents:
                            SubagentSettingsPage(store: store)
                        case .toolPermissions:
                            ToolPermissionsPage(store: store)
                        case .ssh:
                            SSHSettingsPage(store: store)
                        case let .sshServer(id):
                            SSHServerEditPage(store: store, serverID: id)
                        default:
                            EmptyView()
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showingAgentSettings = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showingConversationSettings) {
            ConversationQuickSettingsSheet(store: store)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingKeepAliveSettings) {
            NavigationStack {
                BackgroundKeepAlivePage(store: store)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showingKeepAliveSettings = false }
                        }
                    }
            }
        }
        // 第 103 条：网页链接按设置打开（Safari / App 内），链接在 `ConversationFileLink` 里接。
        .onChange(of: store.settings.linkOpenMode, initial: true) { _, mode in
            fileLink.linkOpenMode = mode
        }
        // 第 266 条：回答里的图片链接没写文件夹编号时，在这个对话的文件夹里找。
        .onChange(of: store.selectedSessionID, initial: true) { _, id in
            fileLink.currentSessionID = id
        }
        // 第 86 条：回答里的文件链接点了打开那个文件夹、闪一下那个文件（链接在每一行里接，见 `messageRow`）。
        .sheet(item: $fileLink.target) { target in
            ConversationFileLinkSheet(sessionID: store.selectedSessionID, path: target.path)
                .environment(\.appThemeStyle, theme)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: isConfirmingMemoryUndo) {
            if let pending = store.pendingMemoryUndo {
                MemoryUndoConfirmationSheet(entryCount: pending.entryCount, round: pending.round) {
                    store.cancelPendingMemoryUndo()
                } onConfirm: { dontAskAgain in
                    store.confirmPendingMemoryUndo(dontAskAgain: dontAskAgain)
                }
                .presentationDetents([.height(300), .medium])
            }
        }
        .fullScreenCover(isPresented: $showingCameraEditor) {
            CameraImageEditorFlow(
                onUse: { image in
                    addCameraAttachment(image)
                    showingCameraEditor = false
                },
                onCancel: {
                    showingCameraEditor = false
                }
            )
        }
        .sheet(isPresented: isEditingMessage) {
            if let editingMessageID,
               let message = store.message(id: editingMessageID) {
                MessageEditorSheet(
                    message: message,
                    initialText: message.text,
                    onCancel: {
                        self.editingMessageID = nil
                    },
                    onSave: { text in
                        store.updateMessageText(id: editingMessageID, text: text)
                        self.editingMessageID = nil
                    },
                    onSend: message.role == .user ? { text in
                        store.updateMessageTextAndResend(id: editingMessageID, text: text)
                        self.editingMessageID = nil
                    } : nil
                )
                .id(editingMessageID)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            } else {
                NavigationStack {
                    ContentUnavailableView("消息不存在", systemImage: "exclamationmark.circle")
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("关闭") {
                                    editingMessageID = nil
                                }
                            }
                        }
                }
            }
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true,
            onCompletion: handleFileImport
        )
        .photosPicker(
            isPresented: $showingPhotoPicker,
            selection: $selectedPhotoItems,
            selectionBehavior: .ordered,
            matching: .images
        )
        .onChange(of: selectedPhotoItems) {
            let items = selectedPhotoItems
            guard !items.isEmpty else {
                return
            }
            selectedPhotoItems = []
            Task {
                await addPhotoAttachments(items)
            }
        }
        .sheet(item: $store.attachmentLimitSheet) { content in
            AttachmentLimitSheet(
                content: content,
                onSendAnyway: { store.sendAttachmentsAnyway() },
                onClose: { store.attachmentLimitSheet = nil }
            )
            .environment(\.appThemeStyle, theme)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        // 第 79 条：换了服务商（比如换到百炼，单张图上限 2MB）就把超了的图再压一遍。
        .onChange(of: pendingImageByteLimit) {
            store.refitPendingImagesIfNeeded()
        }
        .alert(
            "操作无法完成",
            isPresented: Binding(
                get: { store.attachmentErrorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        store.clearAttachmentError()
                    }
                }
            )
        ) {
            Button("好", role: .cancel) {
                store.clearAttachmentError()
            }
        } message: {
            Text(store.attachmentErrorMessage ?? "")
        }
        // 高级工具权限"询问"、浏览器的问询（第 52 条）不再用系统弹框：输入框上面出一条（ToolPermissionBar，见 composer）。
        .sheet(isPresented: $isCorruptionDetailsPresented) {
            CorruptionDetailsSheet(records: corruptionDetails)
        }
        .background(theme.screenBackground.ignoresSafeArea())
    }

    private struct PreparationKey: Hashable {
        let sessionID: UUID?
        let environment: String
    }

    private var preparationKey: PreparationKey {
        PreparationKey(sessionID: store.selectedSessionID, environment: preparationEnvironment)
    }

    /// 第 305 条：版本缓存跟着这几样重新准备：哪个对话、它显示出来没有、要准备哪几个版本、排版环境。
    private struct VersionCacheKey: Hashable {
        let sessionID: UUID?
        let presented: Bool
        let versions: [UUID]
        let environment: String
    }

    private var versionCacheKey: VersionCacheKey {
        let session = store.selectedSession
        return VersionCacheKey(sessionID: session?.id, presented: session != nil && presentedSessionID == session?.id,
                               versions: session.map(RichTextPresentationPreparation.neighborVersionIDs) ?? [],
                               environment: preparationEnvironment)
    }

    /// 第 305 条：版本缓存。对话显示出来以后（加载画面后面的事不抢），手没在滑的时候，
    /// 把最后一条回答左右两个版本整篇解析好、块高量好，切过去直接用。
    private func prepareVersionCache() async {
        guard let session = store.selectedSession, presentedSessionID == session.id else { return }
        let presentation = conversationPresentation
        let width = max(1, min(860, messageViewportWidth - MessageBubble.rowSideMargin * 2))
        await RichTextPresentationPreparation.prepareNeighborVersions(session,
            width: MessageBubble.assistantBodyWidth(rowWidth: width, showsAvatar: theme.showsAssistantAvatar),
            typeSize: typeSize, direction: layoutDirection, legibility: legibility,
            locale: locale, colorScheme: colorScheme, scale: displayScale,
            waitForIdle: { await presentation.waitForIdle() })
    }

    private var preparationEnvironment: String {
        "\(messageViewportWidth)-\(theme.showsAssistantAvatar)-\(typeSize)-\(layoutDirection)-\(String(describing: legibility))-\(locale.identifier)-\(colorScheme)-\(displayScale)"
    }

    private func rowPresentationRevision(for session: ChatSession) -> String {
        "\(preparationEnvironment)-\(store.settings.showMessageStats)-\(store.settings.messageStatItems)-\(reasoningExpansionRevision(for: session))-\(session.messages.lazy.reduce(0) { $0 + ($1.tokenCount ?? 0) })-\(interruptedToolRevision(for: session))-\(store.answerRoundRetryRevision(for: session))-\(session.compactionMarks.count)"
    }

    /// 这个对话里思考框的展开状态。第 41 条以后几层同时留着：别的对话里展开、收起，不能让这一层的列表跟着重配。
    private func reasoningExpansionRevision(for session: ChatSession) -> String {
        guard !expandedReasoningMessageIDs.isEmpty || !reasoningRoundExpansion.isEmpty else { return "" }
        var parts: [String] = []
        for message in session.messages {
            if expandedReasoningMessageIDs.contains(message.id) { parts.append("\(message.id.uuidString.prefix(8))e") }
            // 第 106 条：写完的回答收起的那一行也记在这张表里。
            if let expanded = reasoningRoundExpansion[message.processFoldKey] {
                parts.append("\(message.processFoldKey.uuidString.prefix(8))\(expanded)")
            }
            for key in message.processSegments.lazy.map(\.id) {
                if let expanded = reasoningRoundExpansion[key] {
                    parts.append("\(key.uuidString.prefix(8))\(expanded)")
                }
            }
        }
        return parts.joined(separator: ",")
    }

    /// 工具中断卡片不记在消息里：它出现、消失或状态变化时，消息本身没变，列表不会重画那一行。
    /// 把卡片状态算进行的输入，停止后卡片才能马上出来。
    private func interruptedToolRevision(for session: ChatSession) -> String {
        guard !store.interruptedToolAssistantIDs.isEmpty else {
            return ""
        }
        return session.messages.lazy
            .filter { store.interruptedToolAssistantIDs.contains($0.id) }
            .compactMap { message in
                store.interruptedToolRecovery(for: message).map {
                    "\($0.id.uuidString):\($0.toolsFinished):\($0.isRetrying):\($0.canAct)"
                }
            }
            .joined(separator: ",")
    }

    private func hasConversationFooter(_ session: ChatSession) -> Bool {
        store.compactionNotices[session.id] != nil
            || session.corruptionRecords.contains { $0.table != .messages || $0.displayIndex >= session.messages.count }
    }

    /// 最底下：损坏记录的提示；第 109 条手动压缩那一行（"正在压缩对话…"，失败、中断等下次发消息收掉；
    /// 第 206 条起压成了就收掉这一行，改在那条消息下面一直留着"上下文已压缩"，见 `messageRow`）。
    private func conversationFooter(_ session: ChatSession) -> some View {
        VStack(spacing: 10) {
            corruptionPlaceholder(records: session.corruptionRecords.filter {
                $0.table != .messages || $0.displayIndex >= session.messages.count
            })
            if let notice = store.compactionNotices[session.id] {
                CompactionMarkerRow(text: notice.text, status: notice.status, appearedAt: notice.createdAt)
            }
        }
        .environment(\.appThemeStyle, theme)
    }

    /// 一个对话那一层的列表。`isPresentationActive`：当前对话那层（显示中，或者正在准备、挂上去等着显示）和正在输出的
    /// 那几层照常干活；留在后面、没在输出的那几层像聊天被盖住时一样停着。
    private func conversationLayer(_ session: ChatSession, layer: ConversationLayer) -> some View {
        let shown = isShowingLayer(session.id)
        return PreparedConversationList(
            session: session, presentation: layer.presentation,
            scrollController: layer.scroll,
            isPresentationActive: shouldRenderConversationContent
                && (session.id == store.selectedSession?.id || store.isSending(sessionID: session.id)),
            isShownLayer: shown,
            row: { index, message in
                AnyView(messageRow(session: session, index: index, message: message, layer: layer))
            },
            footer: AnyView(conversationFooter(session)),
            hasFooter: hasConversationFooter(session),
            rowRevision: rowPresentationRevision(for: session),
            rowShapeRevision: reasoningExpansionRevision(for: session),
            onMetrics: { updateAutoScrollState($0, scroll: layer.scroll) },
            onTap: { isComposerFocused = false },
            messageMenu: { id in messageMenu(for: id) },
            isGeneratingAnswer: { [weak store] id in store?.isGeneratingAnswer(id) == true }
        )
        .background(theme.screenBackground)
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
    }

    /// 第 157 条（11-03 用户："长安消息应该出现选择 然后可以正常选择啥的 不要出现复制和分享 都放到选择里面"）：长按一条消息出的菜单。
    /// "选择"打开选择文本页（回答是正文，不含思考和工具；自己的消息原样），复制、分享在那页里。
    /// 自己的消息另有编辑、重试（和下面那排图标一样，生成中不能点）。
    private func messageMenu(for id: UUID) -> [UIMenuElement] {
        // 第 337 条：子代理汇报那一行小字没有菜单（原文不给用户看）。
        guard let message = store.message(id: id), message.subagentReport?.isReportOnly != true else { return [] }
        let isUser = message.role == .user
        let text = isUser ? message.text : MessageBubble.selectableText(of: message)
        var items: [UIMenuElement] = []
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(UIAction(title: "选择", image: UIImage(systemName: "character.cursor.ibeam")) { _ in
                // 在文字框里长按时选中的那个词收掉（放下第一响应者，选区就没了）。
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                SelectTextPage.present(text, isMarkdown: !isUser)
            })
        }
        guard isUser else { return items }
        let attributes: UIMenuElement.Attributes = !message.isStreaming && message.statusText.isEmpty ? [] : .disabled
        items.append(UIAction(title: "编辑", image: UIImage(systemName: "pencil"), attributes: attributes) { _ in
            beginEditing(message)
        })
        items.append(UIAction(title: "重试", image: UIImage(systemName: "arrow.clockwise"), attributes: attributes) { _ in
            store.retryMessage(message)
        })
        return items
    }

    /// 第 151 条（11-02 用户："每次对话下方都保留信息"）：每条回答下面都显示统计（原来只有最后一条）。
    private static func showsStats(for message: ChatMessage, settings: AppSettings) -> Bool {
        settings.showMessageStats && message.role == .assistant
    }

    /// "会话"那项：从对话开头算到这条回答为止。
    private static func conversationTokenCount(upTo message: ChatMessage, in session: ChatSession) -> Int {
        var total = 0
        for item in session.messages {
            total += item.tokenCount ?? 0
            if item.id == message.id { break }
        }
        return total
    }

    private func messageRow(session: ChatSession, index: Int, message: ChatMessage, measuring: Bool = false,
                            layer: ConversationLayer? = nil) -> some View {
        let showsStats = Self.showsStats(for: message, settings: store.settings)
        return VStack(spacing: 16) {
            corruptionPlaceholder(records: session.corruptionRecords.filter {
                $0.table == .messages && $0.displayIndex == index
            })
            LiveMessageRow(
                message: message,
                presentation: store.streamingMessagePresentation(for: message.id)
            ) { renderedMessage in
                MessageBubble(
                    message: renderedMessage,
                    sessionID: session.id,
                    showStats: showsStats,
                    statItems: store.settings.messageStatItems,
                    conversationTokenCount: showsStats ? Self.conversationTokenCount(upTo: message, in: session) : 0,
                    interruptedToolRecovery: interruptedToolRecovery?(message.id)
                        ?? defaultInterruptedToolRecovery(for: message),
                    isReasoningExpanded: reasoningExpandedBinding(for: message.id, in: session),
                    reasoningRoundExpansion: reasoningRoundExpansion(for: message),
                    roundControls: store.answerRoundControls(for: message, in: session)
                ) { failedMessage in
                    store.retryMessage(failedMessage)
                } onRetryInterruptedTool: { recovery in
                    if let onRetryInterruptedTool {
                        return onRetryInterruptedTool(recovery)
                    } else if let message = store.message(id: recovery.assistantMessageID) {
                        return store.retryInterruptedTools(for: message)
                    }
                    return false
                } onContinueAfterInterruptedTool: { recovery in
                    if let onContinueAfterInterruptedTool {
                        return onContinueAfterInterruptedTool(recovery)
                    } else if let message = store.message(id: recovery.assistantMessageID) {
                        return store.continueAfterInterruptedTools(for: message)
                    }
                    return false
                } onEdit: { message in
                    beginEditing(message)
                } onCopy: { message in
                    AppClipboard.copy(copyText(for: message))
                } onPreviousVariant: { message in
                    store.selectPreviousMessageVariant(message)
                } onNextVariant: { message in
                    store.selectNextMessageVariant(message)
                } onReasoningRoundExpansion: { key, expanded in
                    reasoningRoundExpansion[key] = expanded
                } onRetryRound: { message, round in
                    store.retryAnswerRound(message, round: round)
                } onSelectRoundVariant: { message, round, offset in
                    store.selectAnswerRoundVariant(message, round: round, offset: offset)
                }
                .equatable()
            }
            // 第 206 条：手动压缩成功的那一行压在当时最后一条消息下面，一直留着（`ChatSession.compactionMarks`）。
            if session.compactionMarks.contains(message.id) {
                CompactionMarkerRow(text: ChatStore.compactionDoneText, status: .completed)
            }
        }
        .environment(\.appThemeStyle, theme)
        // 第 86 条：每一行在自己的宿主里，环境不从聊天页传进来，文件链接（`wenxia-file:`）在这里接；别的链接照旧交给系统。
        .environment(\.openURL, ConversationFileLink.openURLAction)
        .dynamicTypeSize(typeSize)
        .environment(\.layoutDirection, layoutDirection)
        .environment(\.legibilityWeight, legibility)
        .environment(\.locale, locale)
        .environment(\.colorScheme, colorScheme)
        .environment(\.displayScale, displayScale)
        .environment(\.chatScrollController, measuring ? nil : (layer ?? currentLayer).scroll)
        // 浏览器那一行的面板要看工具记录（第 52 条）：点开时才查，离屏测高的宿主里不给。
        .environment(\.browserStepRecords, measuring ? nil : browserStepRecordsLookup)
        .environment(\.openKeepAliveSettings, measuring ? nil : openKeepAliveSettingsAction)
        // 第 41 条：正在生成的回答离开聊天（设置盖住、相机编辑）时也照常算，不跟着聊天暂停。问 store，不看这里拿到的
        // 消息：普通发送时它一直是"等待"占位（出字不通知列表）。
        .environment(\.chatPresentationActivity, measuring
            || (message.role == .assistant && store.isGeneratingAnswer(message.id))
            ? nil : (layer ?? currentLayer).presentation.activity)
    }

    @MainActor
    private func prepareSelectedConversation() async {
        guard messageViewportWidth > 0, let selected = store.selectedSession else { return }
        let key = preparationKey
        // 第 41 条：这次准备只管选中的这一层。换了对话这个任务会被取消，之后不能再碰别的层，所以先把这一层拿稳。
        let layer = layers.layer(for: selected.id)
        let presentation = layer.presentation, scroll = layer.scroll
        presentation.activity.setActive(shouldRenderConversationContent)
        guard await presentation.activity.waitUntilActive(), preparationKey == key,
              let session = store.selectedSession, session.id == layer.sessionID else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        // 第 41 条：留着的那一层一直挂在后面（正在输出的照常接收、排版），切回来直接换过去，不加载、不淡入（用户回"好"）。
        // 离开时还没准备完的那部分，接着往下准备。
        if presentedSessionID != session.id, isKeptLayerReady(session.id) {
            withTransaction(transaction) { presentedSessionID = session.id }
            didPresent(session, layer: layer)
            if !presentation.isPreparing { return }
        }
        // A full-screen cover can restart .task on appearance even when its id
        // is unchanged. A finished preparation has nothing to do on re-entry.
        if layer.preparedKey == AnyHashable(key), !presentation.isPreparing,
           presentedSessionID == session.id { return }
        SessionSwitchDiagnostics.preparing(sessionID: session.id, messages: session.messages.count,
                                           width: messageViewportWidth)
        let position = presentation.sessionID == store.selectedSessionID
            && scroll.isAutomaticFollowingSuspended
            ? presentation.capturePosition?() ?? presentation.initialPosition : nil
        if layer.preparedKey != AnyHashable(key) {
            withTransaction(transaction) {
                presentedSessionID = nil
                layers.unmount(session.id)
            }
            scroll.beginSessionPresentation()
            presentation.reset(session: session, position: position)
            layer.preparedKey = key
            if position != nil { scroll.suspendAutomaticFollowing() }
        }
        let generation = presentation.generation
        if session.messages.isEmpty && session.corruptionRecords.isEmpty {
            presentation.isPreparing = false
            withTransaction(transaction) {
                presentedSessionID = session.id
                layers.mount(session.id)
            }
            layer.hasPresented = true
            layers.noteShown(session.id)
            SessionSwitchDiagnostics.visible(sessionID: session.id)
            trimLayers()
            return
        }
        let trace = PresentationDiagnostics.begin("session.presentation.prepare")
        defer { PresentationDiagnostics.end("session.presentation.prepare", id: trace) }
        let initialYield = SessionSwitchDiagnostics.stamp(session.id)
        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
        SessionSwitchDiagnostics.end(.initialYieldWait, initialYield)
        let planProbe = SessionSwitchDiagnostics.stamp(session.id)
        let plan = await ConversationLoadingPlan.make(session)
        SessionSwitchDiagnostics.end(.planWait, planProbe)
        guard !Task.isCancelled, preparationKey == key else { return }
        PresentationDiagnostics.event(plan.preparesWholeConversation ? "session.prepare.full" : "session.prepare.batched")

        let initial = plan.preparesWholeConversation ? session.messages
            : Array(session.messages.suffix(ConversationLoadingPlan.initialMessageCount))
        // 第 166 条：最底下两屏的画图卡片，加载画面结束前先把截图读进来（那里的图一直留着），打开后不再一张张淡入。
        let preloadHeight = 2 * ((UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds.height ?? 900)
        var preparedHeight: CGFloat = 0
        for message in initial.reversed() where !presentation.isReady(message.id) {
            let height = await prepareConversationRow(message, session: session, plan: plan, generation: generation,
                                                      presentation: presentation)
            guard !Task.isCancelled, preparationKey == key else { return }
            if preparedHeight < preloadHeight, !message.widgetCallIDs.isEmpty {
                await JSWidgetStore.shared.preloadSnapshots(sessionID: session.id, callIDs: message.widgetCallIDs,
                                                            darkMode: colorScheme == .dark)
                guard !Task.isCancelled, preparationKey == key else { return }
            }
            preparedHeight += height
        }
        guard await presentation.waitForIdle(), preparationKey == key else { return }
        presentation.publish()
        SessionSwitchDiagnostics.mounting(sessionID: session.id)
        withTransaction(transaction) { layers.mount(session.id) }
        if presentedSessionID != session.id {
            let mountProbe = SessionSwitchDiagnostics.stamp(session.id)
            await presentation.waitUntilMounted()
            SessionSwitchDiagnostics.end(.mountWait, mountProbe)
            guard await presentation.activity.waitUntilActive(), preparationKey == key else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                presentedSessionID = session.id
            }
            didPresent(session, layer: layer)
        }

        var remaining = Set(session.messages.filter {
            !$0.isStreaming && presentation.entries[$0.id]?.ready != true
        }.map(\.id)).subtracting(initial.map(\.id))
        var batchCount = 0
        while !remaining.isEmpty {
            guard await presentation.waitForIdle(), preparationKey == key else { return }
            let id = presentation.priorityIDs.first(where: { remaining.contains($0) })
                ?? session.messages.reversed().first(where: { remaining.contains($0.id) })!.id
            guard let message = session.messages.first(where: { $0.id == id }) else { break }
            await prepareConversationRow(message, session: session, plan: plan, generation: generation,
                                         presentation: presentation)
            guard !Task.isCancelled, preparationKey == key else { return }
            remaining.remove(id); batchCount += 1
            let isVisiblePriority = presentation.priorityIDs.contains(id)
            if batchCount >= 3 || remaining.isEmpty || isVisiblePriority {
                guard await presentation.waitForIdle() else { return }
                presentation.publish()
                batchCount = 0
                PresentationDiagnostics.event("session.prepare.batch")
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
            }
        }
        presentation.isPreparing = false
    }

    /// 这一层显示出来了：记下"显示过"和先后，再按规则挤掉多余的层。
    private func didPresent(_ session: ChatSession, layer: ConversationLayer) {
        layer.hasPresented = true
        layers.noteShown(session.id)
        PresentationDiagnostics.event("session.presentation.visible")
        SessionSwitchDiagnostics.visible(sessionID: session.id)
        trimLayers()
    }

    /// 第 41 条：留当前的、所有正在输出的、最近看过的；超过 3 层时从没在输出的里挤掉最久没看的（正在输出的不挤）。
    /// 手机内存紧张时只留当前的和正在输出的。挤掉的那几层，列表随之拆掉。
    private func trimLayers(memoryPressure: Bool = false) {
        // 空对话没有列表，不占名额（当前的照样留着）。
        // 第 329 条：子代理页只在正在看时留着，退出就拆（12-13 用户："默认退出了就清楚所有缓存 不做保留"），在干活也拆。
        let selectedID = store.selectedSessionID
        let nonEmpty = Set(store.sessions.filter {
            (!$0.messages.isEmpty || !$0.corruptionRecords.isEmpty) && (!$0.isSubagent || $0.id == selectedID)
        }.map(\.id))
        var transaction = Transaction()
        transaction.disablesAnimations = true
        let dropped = withTransaction(transaction) {
            layers.trim(current: store.selectedSession?.id, keepable: nonEmpty.contains,
                        isGenerating: { store.isSending(sessionID: $0) }, memoryPressure: memoryPressure)
        }
        guard !dropped.isEmpty else { return }
        // 思考框的展开状态按消息记：只留还在内存里的那几层对话的（原来换对话就全清）。
        let kept = Set(store.sessions.filter { layers.isKept($0.id) }.flatMap { session in
            session.messages.flatMap { [$0.id, $0.processFoldKey] + $0.processSegments.map(\.id) }
        })
        expandedReasoningMessageIDs = expandedReasoningMessageIDs.filter(kept.contains)
        reasoningRoundExpansion = reasoningRoundExpansion.filter { kept.contains($0.key) }
    }

    /// 返回量到（或缓存里）的行高；没量就是 0。
    @MainActor @discardableResult
    private func prepareConversationRow(_ message: ChatMessage, session: ChatSession,
                                        plan: ConversationLoadingPlan, generation: UInt64,
                                        presentation: PreparedConversationPresentation) async -> CGFloat {
        guard !message.isStreaming, presentation.generation == generation else { return 0 }
        let width = max(1, min(860, messageViewportWidth - MessageBubble.rowSideMargin * 2))
        var single = session
        single.messages = [message]
        let richProbe = SessionSwitchDiagnostics.stamp(session.id)
        await RichTextPresentationPreparation.prepare(single,
            width: MessageBubble.assistantBodyWidth(rowWidth: width, showsAvatar: theme.showsAssistantAvatar),
            typeSize: typeSize, direction: layoutDirection, legibility: legibility,
            locale: locale, colorScheme: colorScheme, scale: displayScale,
            waitForIdle: { await presentation.waitForIdle() })
        SessionSwitchDiagnostics.end(.rowRichPreparationWait, richProbe)
        guard !Task.isCancelled, presentation.generation == generation,
              store.selectedSession?.messages.first(where: { $0.id == message.id }) == message,
              let index = session.messages.firstIndex(where: { $0.id == message.id }) else { return 0 }
        let statsKey = Self.showsStats(for: message, settings: store.settings)
            ? "\(store.settings.messageStatItems.map(\.rawValue).sorted())-\(Self.conversationTokenCount(upTo: message, in: session))"
            : "no-stats"
        let roundExpansion = reasoningRoundExpansion(for: message)
            .sorted { $0.key.uuidString < $1.key.uuidString }
            .map { "\($0.key.uuidString.prefix(8))\($0.value)" }
            .joined()
        // 第 66 条：哪几轮下面有重试、有版本切换会改变行高，而它还看配置和工具记录，不全在消息里。
        let roundBars = store.answerRoundControls(for: message, in: session).map {
            "r\($0.retryableRounds.sorted())c\($0.choices.keys.sorted())"
        } ?? ""
        // 第 166 条：画图卡片的大小、出不出（被新版本换掉的不出）也改行高，不在消息里，另外算进来；没卡片的行键不变。
        // 第 320 条：给过引用的图写完才接到回答最后（没引用到的），写完前后行高不一样，带上写完没有。
        let widgetCards = message.widgetCallIDs.map { callID in
            JSWidgetStore.shared.cardWidget(sessionID: session.id, callID: callID).map {
                "\(Int($0.width))x\(Int($0.height))" + ($0.answerRef == true ? ($0.answerFinished == true ? "r" : "q") : "")
            } ?? "-"
        }
        let cardKey = widgetCards.isEmpty ? "" : "-w\(widgetCards.joined(separator: ","))"
        let cacheKey = "\(session.id)-\(plan.rowKeys[message.id] ?? "")-\(preparationKey.environment)-\(statsKey)-\(expandedReasoningMessageIDs.contains(message.id))\(roundExpansion)\(roundBars)-\(MessageBubble.chromeRevision)\(cardKey)"
        let heightProbe = SessionSwitchDiagnostics.stamp(session.id)
        let cached = await ConversationRowHeightCache.restore(cacheKey)
        SessionSwitchDiagnostics.end(.rowHeightLookupWait, heightProbe)
        guard await presentation.waitForIdle(), presentation.generation == generation else { return 0 }
        let height: CGFloat
        if let cached {
            SessionSwitchDiagnostics.count(.rowHeightHit, sessionID: session.id)
            height = cached
        }
        else {
            SessionSwitchDiagnostics.count(.rowHeightMiss, sessionID: session.id)
            let rowProbe = SessionSwitchDiagnostics.stamp(session.id)
            let trace = PresentationDiagnostics.begin("session.row.measure")
            let host = UIHostingController(rootView: messageRow(session: session, index: index, message: message, measuring: true))
            host.safeAreaRegions = []
            host.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
            height = max(1, ceil(host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height))
            ConversationRowHeightCache.insert(height, key: cacheKey)
            PresentationDiagnostics.end("session.row.measure", id: trace)
            SessionSwitchDiagnostics.end(.rowMeasure, rowProbe)
        }
        presentation.stage(message.id, height: height)
        SessionSwitchDiagnostics.count(.rowPrepared, sessionID: session.id)
        // 每准备完一条停一下，让画面在两条之间刷新：再次打开时全命中缓存，中途没有别的停顿，
        // 不停的话抽屉收起和转圈会顿住。10-06 试过去掉又退回（用户：加载慢一点没事，别卡顿）。
        let yieldProbe = SessionSwitchDiagnostics.stamp(session.id)
        try? await Task.sleep(for: .milliseconds(2))
        SessionSwitchDiagnostics.end(.rowYieldWait, yieldProbe)
        return height
    }

    /// 标题栏（10-23 第三轮）：第二轮是两个圆底按钮夹着居中的标题、模型名（用户：不要照抄 Claude，还是一般般），
    /// 改成标题和模型名靠左、紧跟在菜单按钮后面，按钮不带底。模型名用等宽字，点了换模型。
    /// 用量是一个百分比数字（`ContextUsageRing`，第二轮起）。
    /// 第 329 条：进出子代理页的滑动。进去：整页从右边推进来；退出回主对话：从左边稍稍滑回。开了"减弱动态效果"不滑。
    private func slideForSubagentPage(from old: UUID?, to new: UUID?) {
        guard !UIAccessibility.isReduceMotionEnabled, old != new else { return }
        let wasSubagent = old.flatMap { id in store.sessions.first { $0.id == id } }?.isSubagent == true
        let isSubagent = new.flatMap { id in store.sessions.first { $0.id == id } }?.isSubagent == true
        guard wasSubagent != isSubagent else { return }
        let width = max(messageViewportWidth, 320)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { subagentSlide = isSubagent ? width : -width * 0.3 }
        withAnimation(.easeOut(duration: 0.3)) { subagentSlide = 0 }
    }

    @ViewBuilder
    private var header: some View {
        if let info = store.selectedSession?.subagent {
            subagentHeader(info)
        } else {
            mainHeader
        }
    }

    /// 第 329 条：子代理页的标题栏。左上角"退出"回主对话；标题是子代理名字，下面一行是它用的模型和状态（换不了模型）；
    /// 右边是浏览器、上下文用量，没有新会话、子代理列表。
    private func subagentHeader(_ info: SubagentInfo) -> some View {
        HStack(spacing: 0) {
            Button {
                store.exitSubagentPage()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                    Text("退出")
                        .font(.body)
                }
                .foregroundStyle(theme.primaryText)
                .padding(.horizontal, 8)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("退出子代理")

            VStack(alignment: .leading, spacing: 1) {
                Text(info.title)
                    .font(.headline)
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)
                Text("\(headerModelSubtitle) · \(info.closed && info.status.isFinished ? "已关闭" : info.status.title)")
                    .font(.caption.monospaced())
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.leading, 2)

            Spacer(minLength: 8)

            BrowserHeaderButton(session: store.selectedSession)

            ContextUsageRing(store: store)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(theme.surface)
    }

    private var mainHeader: some View {
        HStack(spacing: 0) {
            headerButton(systemImage: "line.3.horizontal", label: "打开会话菜单") {
                onOpenMenu?()
            }
            .opacity(onOpenMenu == nil ? 0 : 1)
            .disabled(onOpenMenu == nil)

            VStack(alignment: .leading, spacing: 1) {
                Text(
                    store.selectedSession.map { store.displayTitle(for: $0) }
                        ?? "新对话"
                )
                    .font(.headline)
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)

                Button {
                    StallRecorder.mark("打开选择模型")
                    isComposerFocused = false
                    showingModelPicker = true
                } label: {
                    HStack(spacing: 3) {
                        Text(headerModelSubtitle)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(theme.secondaryText)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选择模型")
                .accessibilityValue(headerModelSubtitle)
            }
            .padding(.leading, 2)

            Spacer(minLength: 8)

            // 第 329 条：这个对话派过子代理才有，点开看全部子代理。
            if let id = store.selectedSessionID {
                SubagentListButton(parentID: id)
            }

            BrowserHeaderButton(session: store.selectedSession)

            ContextUsageRing(store: store)

            headerButton(systemImage: "square.and.pencil", label: "新会话") {
                store.createSession()
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(theme.surface)
    }

    private func headerButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(theme.primaryText)
                .frame(width: 44, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func corruptionPlaceholder(
        records: [ConversationCorruptionRecord]
    ) -> some View {
        if !records.isEmpty {
            CorruptConversationMessageCard(
                records: records,
                onDetails: {
                    corruptionDetails = records
                    isCorruptionDetailsPresented = true
                }
            )
        }
    }

    private func defaultInterruptedToolRecovery(for message: ChatMessage) -> InterruptedToolRecovery? {
        store.interruptedToolRecovery(for: message)
    }

    private var headerModelSubtitle: String {
        let configuration = store.currentConversationConfiguration
        let provider = configuration.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)

        // 10-23 第二轮：标题下面地方小，只写模型名（服务商在换模型的面板里看得到），原来"服务商 · 模型"会被从中间截断。
        if provider.isEmpty && model.isEmpty {
            return "尚未配置模型"
        }
        if model.isEmpty {
            return provider
        }
        return ModelCatalog.displayTitle(for: model, configuration: configuration)
    }

    /// 第 141 条方案一（11-01 用户："还是有点高 这样最下面的空间减少80%"，看了示意图选"方案1"）：键盘没弹、
    /// 屏幕底下有安全区（有 Home 条）时，输入区往下挪 14 点、伸进底部安全区。小字开不开都一样，开关前后输入框不跳；
    /// 键盘弹起、没有 Home 条时照旧。
    private var composerSitsLow: Bool {
        !isComposerFocused && bottomSafeInset >= 20
    }

    /// 第 141 条：输入框下那行小字画不画——设置里开着、输入区挪低了（键盘没弹出、有 Home 条；用户："就静止状态下显示出来就行"）、
    /// 输入栏没被询问条 / 问答卡顶掉。
    private var showsComposerNote: Bool {
        guard store.settings.showsComposerNote, composerSitsLow else { return false }
        if let pending = store.pendingToolPermission, store.showsPendingCard(forSessionID: pending.sessionID) { return false }
        if let questions = store.pendingUserQuestions, store.showsPendingCard(forSessionID: questions.sessionID) { return false }
        if !store.selectedSubagentAcceptsInput { return false }
        return true
    }

    private var composer: some View {
        VStack(spacing: 8) {
            // 询问条（第 52 条，10-22 用户："像 codex 那样对话框上 三个选项"）：只给当前对话的；回答在这里等着，点停止商店会收掉。
            // 10-22 晚改成 Claude 问答卡的样子（用户："就类似这种"），多了"其他"：写一句话给 AI，这一步不做。
            // 第 62 条（10-22 用户："这个界面建议直接顶掉输入栏 不要他了"）：卡片出来时输入栏整个让出来，停止放进卡片里。
            // 第 329 条：子代理问的卡片在主对话页也出（卡片上写是哪个子代理）；主 AI 替子代理问你的，在子代理页也出。
            if let pending = store.pendingToolPermission, store.showsPendingCard(forSessionID: pending.sessionID) {
                ToolPermissionBar(pending: pending, onStop: { store.cancelSend() }) { choice in
                    switch choice {
                    case .allow: store.resolvePendingToolPermission(allowed: true)
                    case .allowAlways: store.resolvePendingToolPermission(allowed: true, skipFuture: true)
                    case .allowEverywhere: store.resolvePendingToolPermission(allowed: true, everywhere: true)
                    case .deny: store.resolvePendingToolPermission(allowed: false)
                    case let .other(text): store.resolvePendingToolPermission(allowed: false, note: text)
                    }
                }
                .id(pending.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let questions = store.pendingUserQuestions, store.showsPendingCard(forSessionID: questions.sessionID) {
                // AI 问你问题（10-22 晚）：选完交回去；× = 跳过，AI 自己定。
                UserQuestionSheet(pending: questions, onStop: { store.cancelSend() }) { answers in
                    store.resolvePendingUserQuestions(answers)
                }
                .id(questions.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                if !store.pendingAttachments.isEmpty {
                    let limitReport = store.attachmentLimitReport()
                    PendingAttachmentStrip(
                        attachments: store.pendingAttachments,
                        parsingState: { attachment in
                            store.pendingAttachmentParsingState(for: attachment)
                        },
                        limitIssue: { attachment in
                            limitReport.issue(for: attachment.id)
                        },
                        onShowLimit: { issue in
                            isComposerFocused = false
                            store.showAttachmentLimitDetails(for: issue)
                        },
                        onRemove: { attachment in
                            store.removePendingAttachment(attachment)
                        }
                    )
                }

                VStack(spacing: 4) {
                    messageEditor
                    composerBottomRow
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 6)
                .background {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(theme.composerSurface)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(theme.border, lineWidth: 0.5)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        // 第 141 条方案一：挪低时下边距 12 → −2，输入框底边比原来低 14 点（伸进底部安全区 2 点）。
        .padding(.bottom, composerSitsLow ? -2 : 12)
        .background(theme.surface)
        // 输入框下面一行说明（10-31 用户："在输入框最下方 塞入一个说明 我记得是 内容由ai生成 ai也会犯错"）。
        // 第 141 条（用户："对话框下面的留白太大了 我觉得就按照之前的大小 塞入一行字就行 然后设置里面可以关闭"、
        // "这个看不到就看不到了"）：不占高度（输入区回到加字之前），画在输入框和屏幕底部 Home 条之间本来空着的地方——
        // 字的底边和输入区底边对齐、再往下挪 18 点（只挪画的位置，不占布局）：字离输入框约 6 点、离 Home 条约 5 点，
        // 整个在底部安全区里（方案一，示意图用户看过）。输入框有焦点（键盘弹出）时不画，不然字会露半截在键盘上沿；
        // 底下没有安全区的机型（没有 Home 条）不画。
        .overlay(alignment: .bottom) {
            if showsComposerNote {
                Text("内容由 AI 生成，AI 也会犯错")
                    .font(.caption2)
                    .foregroundStyle(theme.secondaryText)
                    .offset(y: 18)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.pendingToolPermission?.id)
        .animation(.easeInOut(duration: 0.2), value: store.pendingUserQuestions?.id)
        // 点进输入框时那 14 点跟着键盘一起滑上去，不是先跳一下。
        .animation(.easeOut(duration: 0.25), value: composerSitsLow)
    }

    private var messageEditor: some View {
        ZStack(alignment: .topLeading) {
            if store.draftText.isEmpty {
                Text("输入消息")
                    .foregroundStyle(theme.secondaryText.opacity(0.64))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 9)
                    .allowsHitTesting(false)
            }

            TextEditor(text: $store.draftText)
                .focused($isComposerFocused)
                // 第 325 条：点进输入框（键盘第一次弹出最容易卡）记一下，之后的卡顿带上它。
                .onChange(of: isComposerFocused) { _, focused in
                    if focused { StallRecorder.mark("点输入框") }
                }
                .frame(height: composerTextHeight)
                .font(.body)
                .foregroundStyle(theme.primaryText)
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                .padding(.horizontal, 0)
                .padding(.vertical, 0)
                .textInputAutocapitalization(.sentences)
                .autocorrectionDisabled(false)
        }
        .frame(maxWidth: .infinity)
    }

    /// 输入框下面一行：左边"+"（10-23 第三轮改成系统小菜单，`ComposerPlusMenu`；第 69 条起只放附件和常用提示词），
    /// 旁边"对话设置"按钮（联网、Agent、这个对话的记忆和压缩都在里面），再是文件夹和"Agent"标签，右边发送。
    /// 第 313 条（12-02 用户："这两个常驻得了 不开启agent两个都灰色 没有买的给个提示啥的"）：文件夹和 Agent 一直在，
    /// Agent 没开（或请求格式用不了）时两个都灰，点了看 `performComposerAction`；
    /// 原来开着才出现的"联网"标签去掉了（用户："这个联网标志 就是api自带的 不用显示了"），联网开关在对话设置里。
    /// 第 312 条：回答时"+"、对话设置、文件夹、Agent 都能点。
    /// 第 321 条（12-10 用户："就放到输入栏和那几个并列着 键盘收起的时候就不显示"、"对于很窄的 稍微缩一缩"）：
    /// 键盘弹出（输入框有焦点）时发送键左边多一个"⌨ 收起"，和 Agent 一个样子；回车照旧换行。
    /// 375 宽的小屏一排放不下时，按钮之间的空隙从 6 收到 2，"收起"两个字照样留着（用户：只留图标"意义不明"）。
    private var composerBottomRow: some View {
        ViewThatFits(in: .horizontal) {
            composerBottomRow(spacing: 6)
            composerBottomRow(spacing: 2)
        }
    }

    private func composerBottomRow(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            // 第 329 条：子代理页只能打字插话：没有附件、对话设置、文件夹、Agent 这几个（设置跟着主对话）。
            if store.selectedSession?.isSubagent != true {
                ComposerPlusMenu(
                    canAttachImage: canAttachImage,
                    canAttachFile: canAttachFile,
                    onAction: performComposerAction
                )
                ConversationSettingsButton {
                    performComposerAction(.conversationSettings)
                }
                ConversationFolderButton(isActive: isAgentActive) {
                    performComposerAction(.folder)
                }
                Button {
                    performComposerAction(.advancedTools)
                } label: {
                    composerChipLabel("Agent", systemImage: AdvancedTools.composerSystemImage, isActive: isAgentActive)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Agent")
                .accessibilityValue(isAgentActive ? "已打开" : (supportsAdvancedTools ? "已关闭" : "当前请求格式用不了"))
                .accessibilityHint(isAgentActive ? "看说明、关闭" : "看说明")
            } else {
                Text("给子代理插话")
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
                    .padding(.leading, 8)
            }

            Spacer(minLength: 0)

            if isComposerFocused {
                KeyboardHideButton { isComposerFocused = false }
            }

            sendButton
        }
    }

    private func composerChipLabel(_ title: String, systemImage: String, isActive: Bool) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.titleAndIcon)
            .font(.caption.weight(.medium))
            .foregroundStyle(isActive ? theme.accent : theme.secondaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isActive ? theme.accent.opacity(0.12) : theme.controlSurface, in: Capsule())
            .frame(height: 44)
            .contentShape(Rectangle())
    }

    private func performComposerAction(_ action: ComposerMenuAction) {
        isComposerFocused = false
        switch action {
        case .camera:
            StallRecorder.mark("打开相机")
            showingCameraEditor = true
        // 菜单收起和相册弹出挤在同一刻时相册偶尔出不来（原来附件菜单就这样处理）。
        case .photo: DispatchQueue.main.async { showingPhotoPicker = true }
        case .file: showingFileImporter = true
        case .advancedTools: openAgentEntry()
        case .conversationSettings: showingConversationSettings = true
        case .folder:
            if isAgentActive, store.selectedSession != nil {
                showingConversationFolder = true
            } else {
                // 第 313 条（12-02 用户定）：Agent 没开时文件夹是灰的，点了和点灰的 Agent 一样。
                openAgentEntry()
            }
        }
    }

    /// 第 313 条：点 Agent 标签（开着、灰着都走这里）。没开、请求格式能用、还没买 → 解锁说明（和对话设置里的 Agent 开关一样）；
    /// 其余弹 Agent 说明：开着的能关，没开的能开，请求格式用不了的写一句用不了。
    private func openAgentEntry() {
        if supportsAdvancedTools, !advancedToolsEnabled, !AgentPurchase.shared.isUnlocked {
            showingAgentUnlock = true
        } else {
            showingAdvancedToolsSheet = true
        }
    }

    /// 第 329 条：子代理页在它还在干活时：输入框有字就是发送（先停下这一次、再接着发你的话），没字就是暂停（只停这一个）。
    private var subagentSteerMode: Bool {
        store.selectedSession?.isSubagent == true && store.isSending
            && !store.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 第 329 条：子代理交回以后（或者还在排队）的底部：一行说明；排队中的可以不让它做了。
    private func subagentReadOnlyBar(_ info: SubagentInfo) -> some View {
        HStack(spacing: 12) {
            Text(subagentReadOnlyText(info))
                .font(.footnote)
                .foregroundStyle(theme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            if info.status == .queued, let id = store.selectedSessionID {
                Button("不做了") { store.stopSubagent(id) }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(theme.primaryText)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .padding(.bottom, composerSitsLow ? 0 : 4)
        .background(theme.surface)
    }

    private func subagentReadOnlyText(_ info: SubagentInfo) -> String {
        switch info.status {
        case .queued: return "排队中，前面的做完就轮到它。"
        case .running: return ""
        // 第 337 条：做完以后主 AI 可能正忙，等它这一轮答完才交。
        case .done:
            if info.closed { return "已交回，已关闭。这里只能看。" }
            return info.hasPendingReport ? "做完了，主 AI 这一轮答完就交给它。这里只能看。" : "已交回主 AI。这里只能看。"
        case .failed:
            return info.hasPendingReport ? "出错了，主 AI 这一轮答完就告诉它。这里只能看。" : "出错了，已告诉主 AI。这里只能看。"
        case .stopped: return "已停下。这里只能看。"
        }
    }

    private var sendButton: some View {
        Button {
            if subagentSteerMode {
                // 第 329 条：子代理干活时插话。
                isComposerFocused = false
                _ = store.steerSelectedSubagent()
            } else if store.isSending, store.selectedSession?.isSubagent == true, let id = store.selectedSessionID {
                // 第 329 条：子代理页的暂停只停这一个，主 AI 会被告知"用户停了这个"。
                store.stopSubagent(id)
            } else if store.isSending {
                store.cancelSend()
            } else if store.isCompacting {
                store.stopCompaction()
            } else {
                resumeAutoScrollToBottom()
                // 第 198 条（2026-11-15，用户："输入了agent 没有选择 直接点击发送就会出现发送一次 对话框还保留一次"）：
                // 拼音还在组字时，以前是先发送、清空，失去焦点时键盘才确认组字，又把整段字写回输入框。
                // 现在先让输入框失去焦点、等键盘把字确认好（和键盘自己收尾一样，"a gent" 确认成 "agent"），再发送、清空。
                // 平常不在组字的发送照旧，不多等。
                guard !ComposerMarkedText.isEnding else { return }
                if ComposerMarkedText.isComposing() {
                    Task { @MainActor in
                        if let committed = await ComposerMarkedText.endComposition() {
                            store.draftText = committed
                        }
                        isComposerFocused = false
                        store.sendDraft()
                    }
                } else {
                    isComposerFocused = false
                    store.sendDraft()
                }
            }
        } label: {
            // 第 156 条：手动压缩时也是暂停键，点了停掉压缩；压完或停了才能发。
            Image(systemName: (store.isSending && !subagentSteerMode) || store.isCompacting ? "pause.fill" : "arrow.up")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 34, height: 34)
                .foregroundStyle(sendDisabled ? theme.secondaryText : primaryActionTextColor)
                .background(sendDisabled ? theme.controlSurface : primaryActionColor, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(sendDisabled)
        .accessibilityLabel(subagentSteerMode ? "插话" : store.isSending ? "暂停输出" : store.isCompacting ? "停止压缩" : "发送")
    }

    private var advancedToolsEnabled: Bool {
        store.selectedSession?.conversationSettings?.advancedToolsEnabled == true
    }

    private var supportsAdvancedTools: Bool {
        store.currentConversationConfiguration.protocolMode.supportsLocalTools
    }

    /// 第 313 条：输入框下面的文件夹和 Agent 亮着（开着且请求格式能用）还是灰着。
    private var isAgentActive: Bool {
        supportsAdvancedTools && advancedToolsEnabled
    }

    private func setAdvancedTools(_ enabled: Bool) {
        guard supportsAdvancedTools else {
            return
        }
        if enabled != advancedToolsEnabled {
            _ = store.updateSelectedConversationAdvancedToolsEnabled(enabled)
        }
    }

    private var canAutoScrollToBottom: Bool {
        shouldAutoScrollToBottom && !isUserScrollingMessages
    }

    /// 流式输出内容变化信号。ChatStore 在正文、思考文本和状态文本发生
    /// 变化时都会递增这个单调版本号，因此这里不再为了构造信号重新扫描
    /// 最后一条消息的完整正文。
    private var streamingContentRevision: Int {
        guard let last = store.selectedSession?.messages.last else {
            return 0
        }
        return last.streamRevision
    }

    /// 每一层的列表各报各的（第 41 条：后面正在输出的那层也要接着跟随底部），所以跟随状态按层改。
    private func updateAutoScrollState(_ metrics: ChatScrollMetrics, scroll: ChatScrollController) {
        let wasFollowingBottom = scroll.shouldAutoScrollToBottom && !scroll.isUserScrollingMessages
        scroll.updateDistanceFromBottom(metrics.distanceFromBottom)
        let isNearBottom = metrics.distanceFromBottom <= bottomFollowThreshold
            || metrics.isPastContentBottom
        let isActuallyAtBottom = metrics.distanceFromBottom <= bottomRearmThreshold
            || metrics.isPastContentBottom
        // “真正到底”比 isActuallyAtBottom 严格得多：后者是 24pt 的宽松带，
        // 只用于判断要不要把位置当成底部来维护；恢复自动跟随必须用这个。
        // 流式输出时页面持续增长，用户往上滑一屏后停在十几点的位置非常常见，
        // 用 24pt 判定就会在手指离开后把他拽回底部。
        let isTrulyAtBottom = metrics.distanceFromBottom <= Self.trueBottomThreshold
            || metrics.isPastContentBottom

        // A completed gesture can deliver both flags in one metrics packet:
        // the direction latch still says that the gesture moved toward older
        // messages, while the same gesture has already returned to the
        // physical bottom. The explicit rearm signal is authoritative and
        // must be handled before the older-content suspension branch, or the
        // suspension would be left latched after the coordinator clears its
        // one-frame direction marker.
        if metrics.didUserRearmAtBottom,
           !metrics.isUserInteracting,
           isTrulyAtBottom {
            resumeAutoScrollToBottom(scroll)
            if metrics.isPastContentBottom {
                scrollToBottom(animated: false, force: true, followUp: false, scroll: scroll)
            }
            return
        }

        // 2026-09-26（取代 09-25 那版"松手瞬间快照 + 松手后偏移不许动"）：交互**真正
        // 结束**的那一刻在真底就恢复跟随。判定由 `scrollViewDidEndDragging(willDecelerate:
        // false)` / `scrollViewDidEndDecelerating` 事件当场用 0.75pt 严格带做出，所以这里
        // **不再叠 `isTrulyAtBottom`**：叠上去等于又拿 8Hz 采样时的几何去否决一个已经在
        // 事件时刻精确判定过的结论，流式一长就必然否决掉——那正是上一批装机后仍然
        // 不恢复跟随的原因。
        // 仍守 09-18 定调："真正回到底部再跟随"。0.75pt 严格带 ⇒ 上滑看历史、停在离底
        // 十几点松手的人不会被拽下去；被动钳制到底不触发那两个回调 ⇒ 布局收缩不会误恢复。
        // 放在方向闩之前：同一次手势可能既碰过旧内容方向、又停在了底上。
        if metrics.didUserEndInteractionAtTrueBottom,
           !metrics.isUserInteracting {
            resumeAutoScrollToBottom(scroll)
            if metrics.isPastContentBottom {
                scrollToBottom(animated: false, force: true, followUp: false, scroll: scroll)
            }
            return
        }

        // Only UIKit's pan recognizer may permanently hand scroll ownership
        // to the user.  Raw offset/distance changes are also produced by
        // Markdown, LaTeX and reasoning layout updates while a finger merely
        // rests on the list, so treating those as a user pan can incorrectly
        // disable following at completion.
        if metrics.isDraggingTowardOlderMessages {
            scroll.suspendAutomaticFollowing()
            scroll.isUserScrollingMessages = metrics.isUserInteracting
            scroll.shouldAutoScrollToBottom = false
            return
        }

        if metrics.isUserInteracting {
            scroll.isUserScrollingMessages = !isActuallyAtBottom
            return
        }

        // 位置判定本身就是“真正到底”，不再额外要求手势朝下移动过：
        // 用户自己慢慢拖到底、或者惯性滑到底，都算回到底部；反之只要没到
        // 真正底部，`isMovingTowardNewerMessages` 也不再能把它拽下去。
        // 从未交给用户的手势无需这个证据，回到底部按钮走它自己的路径。
        let mayResumeFollowing = !metrics.isAutomaticFollowingSuspended
            || metrics.isMovingTowardNewerMessages
            || metrics.didUserRearmAtBottom
        if isTrulyAtBottom, mayResumeFollowing {
            resumeAutoScrollToBottom(scroll)
            if metrics.isPastContentBottom {
                scrollToBottom(animated: false, force: true, followUp: false, scroll: scroll)
            }
            return
        }

        if metrics.isAutomaticFollowingSuspended || !scroll.shouldAutoScrollToBottom {
            scroll.isUserScrollingMessages = false
            scroll.shouldAutoScrollToBottom = false
            return
        }

        scroll.isUserScrollingMessages = false

        if wasFollowingBottom,
           metrics.distanceFromBottom > bottomVisibleCorrectionThreshold {
            // While following, only correct when the content has visibly grown
            // past a small band (bottomVisibleCorrectionThreshold). Sub-band
            // increments are left untouched so the view does not continuously
            // micro-adjust: repeatedly setting the offset for every 1pt of new
            // content is what produced the constant screen tremor.
            // 2026-09-20：校正走滑行而不是 teleport，否则一次提交几百点时
            // 视口一帧打回真底，读起来就是"往下挤"。
            scrollToBottom(animated: false, force: true, followUp: false, glide: true, scroll: scroll)
            return
        }

        if isNearBottom {
            scroll.shouldAutoScrollToBottom = true
        }
    }

    private func scrollToBottom(
        animated: Bool,
        force: Bool = false,
        followUp: Bool = true,
        ensureLayout: Bool = false,
        glide: Bool = false,
        scroll: ChatScrollController? = nil
    ) {
        let scroll = scroll ?? scrollController
        guard scroll.scrollToBottom(
            animated: animated,
            force: force,
            followUp: followUp,
            ensureLayout: ensureLayout,
            glide: glide
        ) else {
            return
        }
        scroll.shouldAutoScrollToBottom = true
        scroll.isUserScrollingMessages = false
        scroll.updateDistanceFromBottom(bottomFollowThreshold)
    }

    private func scrollToBottomAfterLayout() {
        resumeAutoScrollToBottom()
        setDistanceFromBottom(bottomFollowThreshold)
        // The controller owns the deferred request and ties retries to the
        // currently attached UIScrollView. A view rebuilt by a session switch
        // cannot receive a late callback from the previous list instance.
        scrollController.requestScrollToBottomAfterLayout()
    }

    private func resumeAutoScrollToBottom(_ scroll: ChatScrollController? = nil) {
        let scroll = scroll ?? scrollController
        scroll.resumeAutomaticFollowing()
        scroll.isUserScrollingMessages = false
        scroll.shouldAutoScrollToBottom = true
    }

    /// 只挑这条消息自己那几轮思考的展开状态，避免别的消息一变它也跟着重算。
    private func reasoningRoundExpansion(for message: ChatMessage) -> [UUID: Bool] {
        guard !reasoningRoundExpansion.isEmpty else { return [:] }
        var result: [UUID: Bool] = [:]
        // 第 106 条：写完的回答收起的那一行。
        if let expanded = reasoningRoundExpansion[message.processFoldKey] { result[message.processFoldKey] = expanded }
        for key in message.processSegments.lazy.map(\.id) {
            if let expanded = reasoningRoundExpansion[key] { result[key] = expanded }
        }
        return result
    }

    private func reasoningExpandedBinding(for messageID: UUID, in session: ChatSession) -> Binding<Bool> {
        Binding {
            expandedReasoningMessageIDs.contains(messageID)
        } set: { isExpanded in
            if isExpanded {
                // 第 62 条（10-23 用户："自动折叠非最后一个的思考"）：正在生成的这条刚展开（出思考时自动展开），
                // 同一对话里别的回答的思考都收起来，只留最后一个。问 store 判断是不是正在生成（技术原则第 69 条）。
                if !expandedReasoningMessageIDs.contains(messageID), store.isGeneratingAnswer(messageID) {
                    let others = session.messages.filter { $0.id != messageID }
                    let otherIDs = Set(others.map(\.id))
                    if !expandedReasoningMessageIDs.isDisjoint(with: otherIDs) {
                        expandedReasoningMessageIDs.subtract(otherIDs)
                    }
                    if !reasoningRoundExpansion.isEmpty {
                        let otherSegments = Set(others.flatMap { $0.processSegments.map(\.id) })
                        if reasoningRoundExpansion.keys.contains(where: otherSegments.contains) {
                            reasoningRoundExpansion = reasoningRoundExpansion.filter { !otherSegments.contains($0.key) }
                        }
                    }
                }
                expandedReasoningMessageIDs.insert(messageID)
            } else {
                expandedReasoningMessageIDs.remove(messageID)
            }
            // 第 177 条：最新那条回答的思考框开合记下来，下一条回答开始思考时照着来。
            // 自动展开只在记的是"开"时才发生，写进来的也是"开"，不会改掉记录；点老回答的不算。
            if session.messages.last(where: { $0.role == .assistant })?.id == messageID {
                ReasoningExpansionPreference.record(isExpanded)
            }
        }
    }

    private func beginEditing(_ message: ChatMessage) {
        editingMessageID = message.id
    }

    private var openKeepAliveSettingsAction: @MainActor @Sendable () -> Void {
        let showing = $showingKeepAliveSettings
        return { showing.wrappedValue = true }
    }

    /// 浏览器那一行的面板点开时查工具记录（参数、结果）；单独一个属性，免得消息行那段表达式让编译器算不过来。
    private var browserStepRecordsLookup: @MainActor @Sendable (UUID, [String]) -> [ToolInteractionRecord] {
        let store = self.store
        return { sessionID, callIDs in store.toolRecords(sessionID: sessionID, callIDs: callIDs) }
    }

    private var isConfirmingMemoryUndo: Binding<Bool> {
        Binding {
            store.pendingMemoryUndo != nil
        } set: { isPresented in
            if !isPresented {
                store.cancelPendingMemoryUndo()
            }
        }
    }

    private var isEditingMessage: Binding<Bool> {
        Binding {
            editingMessageID != nil
        } set: { isPresented in
            if !isPresented {
                editingMessageID = nil
            }
        }
    }

    private func copyText(for message: ChatMessage) -> String {
        // 第 320 条：画图引用换成"[图：标题]"。
        var parts = message.processSegments
            .map(\.copyText)
            .map(WidgetReference.plainText)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(WidgetReference.plainText(message.text))
        }

        if let imageURL = message.imageURL {
            parts.append(imageURL)
        }
        if let imageDataURL = message.imageDataURL {
            parts.append(imageDataURL)
        }
        if !message.attachments.isEmpty {
            parts.append(
                message.attachments
                    .map { "[附件: \($0.displayName), \($0.mimeType), \($0.formattedByteCount)]" }
                    .joined(separator: "\n")
            )
        }

        return parts.joined(separator: "\n\n")
    }

    private var canAttachImage: Bool {
        let configuration = store.currentConversationConfiguration
        return configuration.providerCompatibleConfiguration.protocolMode.supportsChatAttachments
            && store.featureCapability(for: configuration).imageInput == .supported
    }

    private var canAttachFile: Bool {
        let protocolMode = store.currentConversationConfiguration
            .providerCompatibleConfiguration
            .protocolMode
        // A PDF can always be selected in a chat protocol because its bytes
        // stay local and the request receives only parsed text/visuals. Other
        // unsupported file types are still rejected by ChatStore.
        return protocolMode.category == .chat
    }

    private var canAttachAnything: Bool {
        canAttachImage || canAttachFile
    }

    private var sendDisabled: Bool {
        if store.isSending || store.isCompacting {
            return false
        }

        if store.hasPendingAttachmentParsingBlockers {
            return true
        }

        return store.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && store.pendingAttachments.isEmpty
    }

    private var primaryActionColor: Color {
        theme.accent
    }

    private var primaryActionTextColor: Color {
        Color.white
    }

    private var statusBanners: some View {
        VStack(spacing: 8) {
            if let message = store.sendStorageErrorMessage {
                statusBanner(
                    message: message,
                    systemImage: "externaldrive.badge.exclamationmark",
                    tint: .red,
                    isError: true
                ) {
                    store.clearSendStorageError()
                }
            }

            if let message = store.compactionStatusMessage {
                statusBanner(message: message, systemImage: "arrow.down.doc") {
                    store.clearCompactionStatus()
                }
            }

            if let message = store.memoryStatusMessage {
                statusBanner(message: message, systemImage: "brain.head.profile") {
                    store.clearMemoryStatus()
                }
            }
        }
    }

    private func statusBanner(
        message: String,
        systemImage: String,
        tint: Color = .accentColor,
        isError: Bool = false,
        onDismiss: @escaping () -> Void
    ) -> some View {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 16)

                Text(message)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isError ? tint : theme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .frame(width: 32, height: 32)
                        .foregroundStyle(isError ? tint.opacity(0.8) : theme.secondaryText)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            // 第 62 条：实心底（原来半透明，下面的字透上来叠在一起），细边分开，不加阴影。
            .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(isError ? tint.opacity(0.45) : theme.border, lineWidth: 0.5)
            }
    }

    private var composerTextHeight: CGFloat {
        let lineCount = max(
            1,
            store.draftText
                .split(separator: "\n", omittingEmptySubsequences: false)
                .count
        )
        return min(148, max(42, CGFloat(lineCount) * 22 + 20))
    }

    /// 现在这家服务商的单张图上限（第 79 条），变了就把已经加进来的图再压一遍。
    private var pendingImageByteLimit: Int {
        AttachmentLimits.limits(for: store.currentConversationConfiguration.providerCompatibleConfiguration).imageBytes
    }

    @MainActor
    private func addCameraAttachment(_ image: UIImage) {
        // 第 79 条（10-24 用户定）：相机拍的存原尺寸 JPEG 95，超了上限再由加附件那里压。
        guard let data = image.jpegData(compressionQuality: 0.95) else {
            store.attachmentErrorMessage = "无法生成拍照图片。"
            return
        }

        let filename = "camera-\(Date().timeIntervalSince1970).jpg"
        store.addPendingAttachment(data: data, filename: filename, mimeType: "image/jpeg", kind: .image)
    }

    /// 一张张按勾选顺序读出来加进去；读不出来的合在一个提示里说（第 80 条）。
    @MainActor
    private func addPhotoAttachments(_ items: [PhotosPickerItem]) async {
        let stamp = Int(Date().timeIntervalSince1970)
        for (index, item) in items.enumerated() {
            let number = items.count > 1 ? "第 \(index + 1) 张图" : "这张图"
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    store.reportAttachmentProblem("\(number)读不出来，没有加进来。")
                    continue
                }

                let contentType = item.supportedContentTypes.first { $0.conforms(to: .image) }
                let mimeType = contentType?.preferredMIMEType ?? "image/jpeg"
                let fileExtension = contentType?.preferredFilenameExtension ?? "jpg"
                let suffix = items.count > 1 ? "-\(index + 1)" : ""
                let filename = "photo-\(stamp)\(suffix).\(fileExtension)"
                store.addPendingAttachment(data: data, filename: filename, mimeType: mimeType, kind: .image)
            } catch {
                store.reportAttachmentProblem("\(number)读不出来，没有加进来（\(error.localizedDescription)）。")
            }
        }
    }

    @MainActor
    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            for url in urls {
                addFileAttachment(from: url)
            }
        case let .failure(error):
            store.attachmentErrorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func addFileAttachment(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        // 第 83 条：开着 Agent 时图片以外的文件不读进来，原文件放进对话文件夹（不限大小）；
        // 图片照旧直接发给模型，超了附件上限（10 MB）的也放进文件夹，不拒掉。
        if store.attachmentsGoToFolder {
            let isImage = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if !isImage || size > ChatAttachment.maxAttachmentByteCount {
                store.addFolderAttachment(from: url)
                return
            }
        }

        do {
            let data = try loadAttachmentData(from: url)
            let mimeType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let kind: ChatAttachmentKind = mimeType.hasPrefix("image/") ? .image : .file
            store.addPendingAttachment(data: data, filename: url.lastPathComponent, mimeType: mimeType, kind: kind)
        } catch {
            // 一次选了好几个文件时，读不出来的合在一个提示里（第 80 条）。
            store.reportAttachmentProblem("“\(url.lastPathComponent)”读不出来，没有加进来（\(error.localizedDescription)）。")
        }
    }

    private func loadAttachmentData(from url: URL) throws -> Data {
        var coordinationError: NSError?
        var result: Result<Data, Error>?

        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
            do {
                result = .success(try Data(contentsOf: coordinatedURL))
            } catch {
                result = .failure(error)
            }
        }

        if let result {
            return try result.get()
        }

        if let coordinationError {
            throw coordinationError
        }

        return try Data(contentsOf: url)
    }
}

/// 第 41 条：一个对话那一层列表用的东西（准备状态、跟随底部状态），以及它显示过没有、什么时候看的。
@MainActor
final class ConversationLayer {
    let sessionID: UUID
    let presentation = PreparedConversationPresentation()
    let scroll = ChatScrollController()
    /// 按哪个排版环境准备的（`ChatView.PreparationKey`）。环境变了，留着的这一层切回来也要重新准备。
    var preparedKey: AnyHashable?
    /// 挂上以后显示过（淡入完，或者直接换过去）。列表拆掉就清。
    var hasPresented = false
    /// 最近一次显示的先后，越大越近，挤的时候按它。
    var lastShown = 0

    init(sessionID: UUID) { self.sessionID = sessionID }
}

/// 第 41 条（2026-10-10，用户："正在干的全留着 超过三个就把没在输出的挤掉"）：每个对话一层列表，留哪些。
/// 留当前的、所有正在输出的、最近看过的。总数超过 3 层时，从没在输出的里挤掉最久没看的；正在输出的一个都不挤，
/// 同时输出的超过 3 个时总数可以超过 3。写完的按它最近一次被看的先后排。手机内存紧张时只留当前的和正在输出的。
/// 空对话没有列表，不占名额。
@MainActor
final class ConversationLayers: ObservableObject {
    /// 没选对话时用的那一份，不挂列表。
    static let noSessionID = UUID()
    static let keptLimit = 3
    /// 挂着列表的对话，按挂上的先后。只增删、不重排：每层在 ForEach 里按对话 id 认身份。
    @Published private(set) var mounted: [UUID] = []
    private var layers: [UUID: ConversationLayer] = [:]
    private var showCount = 0

    func layer(for id: UUID) -> ConversationLayer {
        if let layer = layers[id] { return layer }
        let layer = ConversationLayer(sessionID: id)
        layers[id] = layer
        return layer
    }

    func isKept(_ id: UUID) -> Bool { layers[id] != nil }

    func mount(_ id: UUID) {
        if !mounted.contains(id) { mounted.append(id) }
    }

    /// 拆掉这一层的列表（要重新准备）。拆了就得重新显示一遍。
    func unmount(_ id: UUID) {
        layers[id]?.hasPresented = false
        if mounted.contains(id) { mounted.removeAll { $0 == id } }
    }

    /// 留着、挂着、显示过，并且是按 `key` 这个排版环境准备的。
    func isReadyToShow(_ id: UUID, key: AnyHashable) -> Bool {
        guard let layer = layers[id], layer.hasPresented, layer.preparedKey == key else { return false }
        return mounted.contains(id)
    }

    func noteShown(_ id: UUID) {
        showCount += 1
        layers[id]?.lastShown = showCount
        MarkdownDrawBudget.noteShown(id)
    }

    /// 按上面的规则挤，返回挤掉的。挤掉的那层从 `mounted` 里拿掉，列表随之拆掉。
    /// `keepable`：对话还在、而且有内容（空对话没有列表，不占名额）。
    func trim(current: UUID?, keepable: (UUID) -> Bool, isGenerating: (UUID) -> Bool,
              memoryPressure: Bool) -> [UUID] {
        let candidates = layers.values.filter { $0.sessionID != Self.noSessionID }
        var kept = Set(candidates.map(\.sessionID).filter { $0 == current || (keepable($0) && isGenerating($0)) })
        if !memoryPressure {
            let recent = candidates
                .filter { !kept.contains($0.sessionID) && $0.hasPresented && keepable($0.sessionID) }
                .sorted { $0.lastShown > $1.lastShown }
            for layer in recent where kept.count < Self.keptLimit { kept.insert(layer.sessionID) }
        }
        let dropped = candidates.map(\.sessionID).filter { !kept.contains($0) }
        guard !dropped.isEmpty else { return [] }
        for id in dropped { layers[id] = nil }
        let gone = Set(dropped)
        if mounted.contains(where: gone.contains) { mounted.removeAll(where: gone.contains) }
        return dropped
    }
}

/// A streaming row observes only its own message channel. The surrounding
/// ChatStore can continue receiving network and persistence state changes
/// without rebuilding unrelated settings or session-list views.
private struct LiveMessageRow<Content: View>: View {
    let message: ChatMessage
    let presentation: StreamingMessagePresentation
    let content: (ChatMessage) -> Content
    @Environment(\.chatPresentationActivity) private var activity
    @State private var liveMessage: ChatMessage?

    var body: some View {
        content(renderedMessage)
            .onReceive(presentation.$message.combineLatest(
                activity?.changes.eraseToAnyPublisher() ?? Just(true).eraseToAnyPublisher()
            )) { latest, active in
                // Keep receiving the newest snapshot while hidden, without
                // invalidating SwiftUI. combineLatest delivers it once on resume.
                guard active, liveMessage != latest else { return }
                liveMessage = latest
            }
    }

    private var renderedMessage: ChatMessage {
        // The ordinary send starts as a non-streaming waiting placeholder.
        // Its first delta is published only to this channel, so the old row's
        // isStreaming flag cannot gate adoption of the newer snapshot.
        if let live = liveMessage,
           live.activeAssistantVariantID == message.activeAssistantVariantID,
           live.streamRevision > message.streamRevision {
            return live
        }
        return message
    }
}

private struct ChatInitialBottomAnchor: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.defaultScrollAnchor(.bottom, for: .initialOffset)
        } else {
            content.defaultScrollAnchor(.bottom)
        }
    }
}

/// A few very tall rich-message rows expose LazyVStack's changing total-height
/// estimates on keyboard resizing and insertion. Ordinary conversations use a
/// bounded natural stack; large histories keep viewport virtualization.
struct ChatMessageStack<Content: View>: View {
    let messages: [ChatMessage]
    @ViewBuilder var content: () -> Content

    private var usesNaturalLayout: Bool {
        guard messages.count <= 32 else { return false }
        var bytes = 0
        for message in messages {
            bytes += message.text.utf8.count + message.reasoningText.utf8.count
            for segment in message.processSegments { bytes += segment.text.utf8.count }
            if bytes > 128_000 { return false }
        }
        return true
    }

    var body: some View {
        if usesNaturalLayout {
            VStack(spacing: 16, content: content)
        } else {
            LazyVStack(spacing: 16, pinnedViews: [], content: content)
        }
    }
}

/// 整轮重来前撤销记忆的确认框（2026-10-04，文案是用户定的）。往下拖关掉等于取消。
struct MemoryUndoConfirmationSheet: View {
    let entryCount: Int
    /// 从第几轮重来（第 66 条）：1 是整轮重来。
    var round: Int = 1
    let onCancel: () -> Void
    let onConfirm: (_ dontAskAgain: Bool) -> Void
    @State private var dontAskAgain = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("重新回答这一轮？")
                .font(.headline)
            Text(round > 1
                 ? "重新回答会先撤销第 \(round) 轮及以后改过的 \(entryCount) 条长期记忆，再从这一轮重新生成。手动修改的记忆不予撤销。"
                 : "重新回答会先撤销本次回答改过的 \(entryCount) 条长期记忆，再从头生成。手动修改的记忆不予撤销。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // 第 67 条：告诉用户可以不撤（上面那段是 10-04 用户定的，原样不动）。
            Text("不想撤销，可以在 设置 → 高级设置 里关掉。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                dontAskAgain.toggle()
            } label: {
                Label("不再提示", systemImage: dontAskAgain ? "checkmark.square.fill" : "square")
                    .font(.subheadline)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(dontAskAgain ? .isSelected : [])
            HStack(spacing: 12) {
                Button(role: .cancel, action: onCancel) {
                    Text("取消").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button {
                    onConfirm(dontAskAgain)
                } label: {
                    Text("重新回答").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 浏览器小窗（2026-10-21 第 52 条，用户："类似于 codex 那样的 在屏幕上有个小的缩略图"）

/// 浮在消息列表上的小窗：网页画面（每做一步换一张）+ 模型正在做什么；能拖；点画面全屏；"－"缩成标题栏里的地球按钮；× 先确认。
/// 状态在 `BrowserLiveWindow.shared`，只有这个视图订阅它。
struct BrowserFloatingWindow: View {
    let sessionID: UUID?
    let isAnswering: Bool
    let onClose: () -> Void
    @ObservedObject private var live = BrowserLiveWindow.shared
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 用户拖过的位移（相对右上角的默认位置），这个视图活着就记着。
    @State private var dragged: CGSize = .zero
    @State private var dragging: CGSize = .zero
    @State private var isConfirmingClose = false

    static let thumbnailSize = CGSize(width: 136, height: 196)
    private static let margin: CGFloat = 10
    private static let topInset: CGFloat = 56

    var body: some View {
        GeometryReader { proxy in
            if let state = live.state, state.sessionID == sessionID {
                // 用 offset 摆位置（不用 position）：只有小窗本身能点到，列表照常收手势。
                let area = proxy.size
                let point = Self.clamped(Self.center(in: area, size: Self.thumbnailSize, offset: dragged + dragging), in: area, size: Self.thumbnailSize)
                switch state.mode {
                case .thumbnail:
                    thumbnail(state)
                        .gesture(drag(in: area, size: Self.thumbnailSize))
                        .offset(x: point.x - Self.thumbnailSize.width / 2, y: point.y - Self.thumbnailSize.height / 2)
                        .transition(reduceMotion ? .opacity : .scale(
                            scale: 0.12,
                            anchor: Self.globeAnchor(globe: live.globeFrame, area: proxy.frame(in: .global), size: Self.thumbnailSize)
                        ).combined(with: .opacity))
                case .dot:
                    // 第 62 条：缩小后不再浮在列表右边（会盖住用户气泡和行尾的箭头），改成标题栏里的地球按钮（`BrowserHeaderButton`）。
                    EmptyView()
                }
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: live.state?.mode)
        .alert(isAnswering ? "关掉浏览器会让 AI 停下这次回答，确定吗？" : "关掉浏览器？", isPresented: $isConfirmingClose) {
            Button("关掉", role: .destructive) { onClose() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(isAnswering ? "页面会关掉，这次回答到此为止；登录状态保留。" : "页面会关掉；登录状态保留。")
        }
    }

    // MARK: 位置（纯函数，回归直接测）

    /// 默认在右上角，加上拖过的位移。
    static func center(in area: CGSize, size: CGSize, offset: CGSize) -> CGPoint {
        CGPoint(x: area.width - margin - size.width / 2 + offset.width, y: topInset + size.height / 2 + offset.height)
    }

    static func clamped(_ point: CGPoint, in area: CGSize, size: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x, size.width / 2 + margin), max(size.width / 2 + margin, area.width - size.width / 2 - margin)),
                y: min(max(point.y, size.height / 2 + margin), max(size.height / 2 + margin, area.height - size.height / 2 - margin)))
    }

    /// 第 274 条：小窗收起 / 展开时的缩放中心。缩放按小窗"没挪之前"的那块地方算（GeometryReader 左上角 136×196，
    /// 小窗是用 offset 挪到右上角的），原来写 `.trailing` 就是那块地方的右边中点，所以收起时整个往左飘（iPad 上飘了一百多点）。
    /// 这里把标题栏地球按钮的中心换算到那块地方里，小窗就朝地球缩进去、从地球长出来；没量到地球（还没排版）就用右上角标题栏那一带。
    static func globeAnchor(globe: CGRect, area: CGRect, size: CGSize) -> UnitPoint {
        let target = globe.width > 0 && globe.height > 0
            ? CGPoint(x: globe.midX - area.minX, y: globe.midY - area.minY)
            : CGPoint(x: area.width - 40, y: -24)
        return UnitPoint(x: target.x / size.width, y: target.y / size.height)
    }

    /// 松手后要记住的位移：先把位置收进屏幕里，再反算成相对默认位置的位移，下次不会从屏幕外开始。
    static func settledOffset(in area: CGSize, size: CGSize, offset: CGSize) -> CGSize {
        let inside = clamped(center(in: area, size: size, offset: offset), in: area, size: size)
        let wanted = center(in: area, size: size, offset: .zero)
        return CGSize(width: inside.x - wanted.x, height: inside.y - wanted.y)
    }

    /// 拖动用全局坐标（10-22 用户真机："拖动的时候会疯狂闪"）：手势挂在 offset 之前的视图上，用默认的局部坐标时小窗一动、
    /// 它自己的坐标系也跟着动，算出的位移在手指和原位之间来回跳。全局坐标不随小窗移动，位移就是手指走过的距离。
    private func drag(in area: CGSize, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { dragging = $0.translation }
            .onEnded { value in
                dragging = .zero
                dragged = Self.settledOffset(in: area, size: size, offset: dragged + value.translation)
                live.noteUserActivity()
            }
    }

    // MARK: 小窗

    private func thumbnail(_ state: BrowserLiveWindow.State) -> some View {
        let size = Self.thumbnailSize
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: "globe")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(state.isWorking ? Color.accentColor : theme.secondaryText)
                    .symbolEffect(.pulse, options: .repeating, isActive: state.isWorking && !reduceMotion)
                Text(Self.hostText(state.url))
                    .font(.caption2)
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Button {
                    live.setMode(.dot)
                } label: {
                    Image(systemName: "minus")
                        .font(.caption2.weight(.bold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("缩小到标题栏")
                Button {
                    isConfirmingClose = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关掉浏览器")
            }
            .foregroundStyle(theme.primaryText)
            .padding(.leading, 8)
            .padding(.trailing, 2)
            .frame(height: 26)

            ZStack(alignment: .top) {
                if let image = state.snapshot {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size.width, height: size.height - 26 - 40, alignment: .top)
                        .clipped()
                } else {
                    Rectangle()
                        .fill(theme.controlSurface)
                        .overlay {
                            Text(state.hasPage ? "网页加载中" : "页面已关")
                                .font(.caption2)
                                .foregroundStyle(theme.secondaryText)
                        }
                }
            }
            .frame(width: size.width, height: size.height - 26 - 40)
            // 10-22 下午用户定：标"互联网 / 局域网"；开着不止一个网页时带编号。放在截图左上角，不挤顶上那行的网址（10-22 用户：网址被挤成"lo…"）。
            .overlay(alignment: .topLeading) {
                if !state.sandboxTitle.isEmpty {
                    Text(state.pageCount > 1 ? "\(state.pageLabel) \(state.sandboxTitle)" : state.sandboxTitle)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(state.sandboxTitle == WebBrowserPolicy.BrowserSandbox.local.title ? Color.orange : theme.secondaryText)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(.regularMaterial))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(4)
                        .accessibilityLabel("\(state.sandboxTitle)沙箱")
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { WebBrowserTool.shared.presentLiveWindow(accent: UIColor(theme.accent)) }
            .accessibilityLabel("打开浏览器全屏")
            .accessibilityAddTraits(.isButton)

            HStack(alignment: .top, spacing: 4) {
                if state.isWorking {
                    DotMatrixSpinner(color: theme.primaryText, dotSize: 2.5, gap: 1.5)
                        .padding(.top, 2)
                }
                Text(!state.notice.isEmpty ? state.notice : state.stepText.isEmpty ? (state.hasPage ? "AI 打开了网页" : "回答结束") : state.stepText)
                    .font(.caption2)
                    .foregroundStyle(!state.notice.isEmpty ? Color.orange : theme.secondaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(width: size.width, height: 40, alignment: .topLeading)
        }
        .frame(width: size.width, height: size.height)
        // 第 62 条：不透明的底，下面的字不再透上来叠在一起。
        .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.border.opacity(0.7), lineWidth: 0.5)
        }
        .shadow(color: theme.shadow.opacity(0.22), radius: 12, x: 0, y: 6)
        .accessibilityElement(children: .contain)
    }

    static func hostText(_ url: String) -> String {
        guard let host = URL(string: url)?.host, !host.isEmpty else { return "浏览器" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// 浏览器小窗缩小后的样子（第 62 条，原来是浮在列表右边的小圆点）：标题栏里一个地球按钮，AI 正在用浏览器时一闪一闪，点一下展开小窗。
/// 只有当前对话自己的浏览器才显示；它自己订阅 `BrowserLiveWindow`，标题栏不跟着每步截图重算。
/// 第 149 条（11-02 用户："这个只要是调用browser 左上角的浏览器就一定要显示出来"）：这个对话用过浏览器就一直在，小窗开着也在，
/// 点一下开 / 收小窗；没有小窗（App 重开过、别的对话后来用了浏览器）就挂回一个，网页没了写最后那一页的地址。
struct BrowserHeaderButton: View {
    let session: ChatSession?
    @ObservedObject private var live = BrowserLiveWindow.shared
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let state = live.state.flatMap { $0.sessionID == session?.id ? $0 : nil }
        if let session, state != nil || session.hasUsedBrowser {
            let isWorking = state?.isWorking ?? false
            Button {
                if let state {
                    live.setMode(state.mode == .dot ? .thumbnail : .dot)
                } else {
                    WebBrowserTool.shared.restoreLiveWindow(sessionID: session.id, lastURL: session.lastBrowserURL)
                }
            } label: {
                Image(systemName: "globe")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(isWorking ? Color.accentColor : theme.secondaryText)
                    .symbolEffect(.pulse, options: .repeating, isActive: isWorking && !reduceMotion)
                    .frame(width: 34, height: 42)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // 第 274 条：记下自己在屏幕上的位置，小窗朝这里收、从这里长出来。
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { live.globeFrame = $0 }
            .accessibilityLabel(state?.mode == .thumbnail ? "收起浏览器小窗" : "展开浏览器小窗")
        }
    }
}

private extension CGSize {
    static func + (lhs: CGSize, rhs: CGSize) -> CGSize {
        CGSize(width: lhs.width + rhs.width, height: lhs.height + rhs.height)
    }
}

/// 第 198 条：输入框正在组字（拼音还没选字，字下面带下划线）时点发送用。
/// `isComposing`：当前有焦点的输入框是不是在组字。`endComposition`：让它失去焦点，键盘照自己的规矩把组字确认下来
/// （"a gent" 确认成 "agent"，和用户手机上看到的一样），最多等 0.3 秒，交回确认后的整段字；
/// 等不到就当场按原样确认。等的这一下 `isEnding` 为真，发送键不接第二下，免得发两条。
@MainActor
enum ComposerMarkedText {
    private static weak var foundResponder: UIResponder?
    private(set) static var isEnding = false

    private static func composingTextView() -> UITextView? {
        foundResponder = nil
        UIApplication.shared.sendAction(#selector(UIResponder.wenxiaCaptureFirstResponder(_:)), to: nil, from: nil, for: nil)
        defer { foundResponder = nil }
        guard let textView = foundResponder as? UITextView,
              textView.markedTextRange != nil else {
            return nil
        }
        return textView
    }

    static func isComposing() -> Bool {
        composingTextView() != nil
    }

    static func endComposition() async -> String? {
        guard let textView = composingTextView() else { return nil }
        isEnding = true
        defer { isEnding = false }
        textView.resignFirstResponder()
        for _ in 0..<30 where textView.markedTextRange != nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        if textView.markedTextRange != nil {
            textView.unmarkText()
        }
        return textView.text
    }

    fileprivate static func capture(_ responder: UIResponder) {
        foundResponder = responder
    }
}

extension UIResponder {
    @objc fileprivate func wenxiaCaptureFirstResponder(_ sender: Any?) {
        ComposerMarkedText.capture(self)
    }
}
