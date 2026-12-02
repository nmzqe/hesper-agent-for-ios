import Foundation
import ImageIO
import OSLog
import UIKit
import UniformTypeIdentifiers

@MainActor
final class ChatStore: ObservableObject {
    enum ConversationDatabaseState: Equatable {
        case preparing
        case retrying
        case ready
        case unavailable(String)
    }

    /// Completed conversation changes publish through the normal observable
    /// state. Streaming text is delivered through per-message presentation
    /// objects instead, so an SSE token cannot invalidate settings, the
    /// session list, and every visible row at once.
    var sessions: [ChatSession] {
        willSet {
            guard !isApplyingStreamingSnapshot else { return }
            objectWillChange.send()
        }
    }
    @Published var favoriteFolders: [FavoriteFolder]
    @Published private(set) var selectedSessionID: UUID? {
        // 换了对话，输入框换成那个对话记着的字（第 73 条）；可交互小部件只在正在看的对话里自己跑（第 74 条）。
        didSet {
            guard selectedSessionID != oldValue else { return }
            draftText = selectedSessionID.flatMap { composerDrafts[$0] } ?? ""
            JSWidgetStore.shared.activeSessionID = selectedSessionID
            // 第 166 条：截图超了 150MB 时按卡片在对话里的先后算谁离屏幕最远。
            JSWidgetStore.shared.cardOrder = { [weak self] sessionID in
                self?.sessions.first { $0.id == sessionID }?.messages.flatMap(\.widgetCallIDs) ?? []
            }
        }
    }
    @Published private(set) var conversationDatabaseState: ConversationDatabaseState = .preparing
    @Published var settings: AppSettings
    @Published var apiKey: String
    // 新建配置在用户明确提交前只存在于内存。草稿不能出现在
    // settings.json、供应商目录或 Keychain 中，也不会改变当前配置。
    @Published var configurationDrafts: [UUID: ConfigurationDraft] = [:]
    /// 整轮重来前要撤销这条回答改过的长期记忆、且设置要求先问一声时，界面据此弹确认框（2026-10-04）。
    struct PendingMemoryUndo: Equatable {
        let assistantID: UUID
        /// 可撤销的长期记忆条数。
        let entryCount: Int
        /// 从第几轮重来（第 66 条）：1 是整轮重来。
        var round: Int = 1
    }
    @Published private(set) var pendingMemoryUndo: PendingMemoryUndo?
    /// 高级工具权限是"询问"时，模型要用工具前先弹框问一声（2026-10-21 第 52 条）。
    /// 界面按它弹框；点"允许 / 不允许"调 `resolvePendingToolPermission`，点停止由 `cancelSend` 按"没同意"收掉。
    /// 输入框上面那条询问（10-22 用户："不要变成消息的样子 改成像 codex 那样对话框上 三个选项"）：
    /// 三个按钮"允许 / 始终允许 / 不允许"；强制问的只有"允许 / 不允许"。
    struct PendingToolPermission: Identifiable, Equatable {
        enum Kind: Equatable {
            /// 工具权限"询问"："始终允许"＝这次对话里这一组工具不再问（全局设置不动）。
            case toolPermission(AdvancedTools.PermissionGroup)
            /// 浏览器危险动作（第 52 条）："始终允许"＝这一类以后不再问（设置里能改回）；`mustAsk`（发给没发过的地址）时没有"始终"。
            case browserAction(BrowserActionCategory, mustAsk: Bool)
            /// 网页想唤起别的 App：每次都问。
            case openApp
            /// 第一次打开纯数字地址或 .local 这类本地名字（10-22 用户定）：每次对话强制问一次，没有"始终"。
            case numericHost
        }
        let id: UUID
        let sessionID: UUID
        let toolCallID: String
        let toolName: String
        var kind: Kind
        /// 条上的第一行，例如"AI 想打开：https://…"。
        let title: String
        /// 下面的说明：模型给用户的话 / 收件地址 / 这条规则的提示；可以为空。
        let message: String
        /// 醒目提示（10-22 下午用户定）：这次对话用过局域网沙箱之后，在互联网网页上的询问都加一行"AI 打开过局域网页面，请核实"。
        var warning: String? = nil
        /// 询问卡的大标题，一句问话（10-22 晚改成 Claude 问答卡的样子）；空着就用 title。
        var question: String = ""
        /// 询问卡灰框里的内容：网址、要点的按钮、代码开头；可以为空。
        var detail: String = ""

        /// "始终允许"按钮下面的小字；nil 表示这次没有"始终允许"（强制问的）。
        var alwaysAllowNote: String? {
            switch kind {
            case let .toolPermission(group): return group.allowCoversConversation ? nil : "这次对话里不再问“\(group.title)”"
            case let .browserAction(category, mustAsk): return mustAsk ? nil : "“\(category.title)”这一类以后不再问"
            case .openApp, .numericHost: return nil
            }
        }

        /// "所有对话始终允许"下面的小字（第 68 条，10-23 用户选"两种都给"）；只有工具权限的询问有。
        var everywhereNote: String? {
            if case let .toolPermission(group) = kind { return "以后所有对话都不再问“\(group.title)”" }
            return nil
        }
    }
    /// 条上的回答：允许了没、点的是不是"始终允许"（这个对话）、是不是"所有对话始终允许"。
    struct ToolPermissionAnswer: Equatable {
        var allowed: Bool
        var skipFuture = false
        var everywhere = false
    }
    /// AI 问你问题（10-22 晚）：输入框上面那张问题卡要显示的题目。
    struct PendingUserQuestions: Identifiable, Equatable {
        let id: UUID
        let sessionID: UUID
        let toolCallID: String
        let questions: [UserQuestion]
    }
    @Published private(set) var pendingUserQuestions: PendingUserQuestions?
    private var pendingUserQuestionsContinuation: CheckedContinuation<[UserQuestionAnswer]?, Never>?
    /// 询问卡上点"其他"写给 AI 的话（按工具调用编号）：这一步不做，这句话附在这次工具结果里交给模型（attachingUserNote）。
    private var userAskNotes: [String: String] = [:]
    @Published private(set) var pendingToolPermission: PendingToolPermission?
    private var pendingToolPermissionContinuation: CheckedContinuation<ToolPermissionAnswer, Never>?
    /// 这次对话里用过局域网沙箱之后，开互联网网页已经再问过一次的对话（10-22 下午用户定；不落盘）。
    private var externalAskedAfterLocal: Set<UUID> = []
    /// 这次对话里点过"始终允许"的工具组（不落盘：换对话、重开 App 都重新问）。
    private var conversationAllowedToolGroups: [UUID: Set<AdvancedTools.PermissionGroup>] = [:]
    @Published var draftText = "" {
        didSet {
            guard draftText != oldValue, let selectedSessionID else { return }
            setComposerDraft(draftText, for: selectedSessionID)
        }
    }
    /// 每个对话输入框里没发出去的字（第 73 条，10-23 用户："app退出去回到原来的对话这个最好留着 或者切换对话也留着"）。
    /// 只记文字（还没发的附件照旧不记），存在本机 UserDefaults；发出去、删对话时清掉，开 App 时清掉已经没有的对话的。
    private lazy var composerDrafts: [UUID: String] = persistence.loadComposerDrafts()
    private var composerDraftSaveTask: Task<Void, Never>?
    @Published var pendingAttachments: [ChatAttachment] = []
    @Published private(set) var pendingAttachmentParsingStates: [UUID: PendingAttachmentParsingState] = [:]
    @Published var attachmentErrorMessage: String?
    /// 附件超上限的详情页（第 79 条）：点卡片上的叹号，或者带着叹号按发送时弹出。
    @Published var attachmentLimitSheet: AttachmentLimitSheetContent?
    @Published private(set) var sendingSessionIDs = Set<UUID>()
    @Published private(set) var compactingSessionIDs = Set<UUID>()
    @Published var compactionStatusMessage: String?
    /// 第 109 条：手动压缩时对话最底下那一行（按对话记；不存，下次在这个对话发消息就收掉）。回答里的压缩记在过程行里。
    /// `status` 为 nil 是一句提示（"暂不需要压缩"这类）。
    struct CompactionNotice: Equatable {
        var text: String
        var status: AssistantProcessStatus?
        /// 第 110 条：刚冒出来的那一下淡入、细线伸开（`CompactionMarkerRow` 按它判断是不是刚有的）。
        var createdAt = Date()
    }
    @Published private(set) var compactionNotices: [UUID: CompactionNotice] = [:]
    /// 第 183 条（11-13）：一轮回答中途每调完一批工具算一次的上下文数（键是正在写的那条回答）。
    /// 右上角在回答没写完时用它；回答被停、被打断、出错时记到那条回答上，写完就丢。只在内存里。
    @Published private(set) var liveContextTokens: [UUID: Int] = [:]
    @Published var memoryStatusMessage: String?
    @Published var isUpdatingMemory = false
    @Published private(set) var persistentMemories: [PersistentMemoryItem] = []
    @Published var memoryManagementErrorMessage: String?
    @Published var conversationStorageWarningMessage: String?
    @Published private var sendStorageErrorMessages: [UUID: String] = [:]
    @Published var parameterSupport = ModelParameterSupport()
    @Published var activeParameterProbeKeys = Set<String>()
    @Published var activeNativeWebSearchProbeKeys = Set<String>()
    @Published var activeImageInputProbeKeys = Set<String>()
    let persistence = PersistenceStore.shared
    let keychain = KeychainStore.shared
    private var client = OpenAIClient()
    private let memoryStore = MemoryStore()
    private let modelContextBuilder = ModelContextBuilder()
    /// 用量环在后台算数要用（第 55 条），所以不是 private。
    let compactionEngine = CompactionEngine()
    private let toolExecutor = ToolExecutor()
    private let memoryPromptBuilder = MemoryPromptBuilder()
    private var sendTasks: [UUID: Task<Void, Never>] = [:]
    private var activeSendIDs: [UUID: UUID] = [:]
    @Published private var generationStartPendingSendIDs: [UUID: UUID] = [:]
    private var activeSendAssistantMessageIDs: [UUID: UUID] = [:]
    private var activeInterruptedToolRecoveryGenerationIDs: [UUID: UUID] = [:]
    private var activeMemorySessionID: UUID?
    /// 左侧对话记录拖过、还没存的顺序（第 157 条）。
    private var sessionOrderNeedsCommit = false
    /// 手动压缩，按对话各一个（第 156 条：能单独停掉某个对话的压缩）。
    private var compactionTasks: [UUID: Task<Void, Never>] = [:]
    private var compactionStatusClearTask: Task<Void, Never>?
    private var memoryStatusClearTask: Task<Void, Never>?
    private var memoryTask: Task<Void, Never>?
    private var titleGenerationTasks: [UUID: Task<Void, Never>] = [:]
    private var titleGenerationTaskIDs: [UUID: UUID] = [:]
    private var pendingAttachmentParsingTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingAttachmentParsingGenerations: [UUID: UUID] = [:]
    private var pendingAttachmentExtractedText: [UUID: String] = [:]
    private var pendingAttachmentDerivedImages: [UUID: [ChatAttachment]] = [:]
    private var pendingAttachmentRepresentationNotes: [UUID: String] = [:]
    /// 取出来的文字有多大（后台解析时一起算好），附件上限和"模型读不读得完"用（第 79 条）。
    private var pendingAttachmentTextStats: [UUID: PendingAttachmentTextStats] = [:]
    private var pendingImageFitTasks: [UUID: Task<Void, Never>] = [:]
    /// 开着 Agent 选的文件（第 83 条）：暂存的那一份、复制任务、已经放进了哪个对话的文件夹（换了对话再发要重新放）。
    private var pendingFolderStagedFiles: [UUID: ConversationFiles.StagedFile] = [:]
    private var pendingFolderCopyTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingFolderPlacements: [UUID: UUID] = [:]
    private var isPlacingFolderAttachments = false
    /// 开着 Agent 时要压缩的图（第 83 条）：原图留到发送，存进对话文件夹的是原图，发给模型的照旧是压过的。
    private var pendingImageOriginals: [UUID: (data: Data, filename: String)] = [:]
    private var sendBackgroundTasks: [UUID: SendBackgroundTask] = [:]
    /// 第 179 条：真进了后台（scenePhase == .background）才算；下拉通知中心、控制中心、系统弹窗只是不活跃，不算。
    private var appIsInBackground = false
    /// 最近一次人在后台的时刻（进后台、从后台回来都记），回来 10 秒内收到的断开也算后台造成的。
    private var lastInBackgroundAt: Date?
    let parameterProbeEngine = ParameterProbeEngine()
    var parameterProbeQueue: [ParameterProbeJob] = []
    var queuedParameterProbeKeys = Set<String>()
    var runningParameterProbeKeys = Set<String>()
    var runningParameterProbeGenerations: [String: Int] = [:]
    var parameterProbeGenerations: [String: Int] = [:]
    let maxConcurrentParameterProbes = 3
    private var streamingUpdateState: [UUID: StreamingUpdateState] = [:]
    private var isApplyingStreamingSnapshot = false
    private struct WeakStreamingPresentation { weak var value: StreamingMessagePresentation? }
    private var streamingMessagePresentations: [UUID: WeakStreamingPresentation] = [:]
    private var streamingPersistenceTasks: [UUID: Task<Void, Never>] = [:]
    private var streamingPersistenceFlushTasks: [UUID: Task<Void, Never>] = [:]
    private var streamingPersistenceFlushDirtySessions = Set<UUID>()
    private var streamingPersistenceSnapshots: [UUID: StreamingPersistenceSnapshot] = [:]
    private var generationPersistenceStates: [UUID: GenerationPersistenceState] = [:]
    private var storageInterruptedGenerationIDs: [UUID: UUID] = [:]
    private var firstResponseTitleGenerationAssistantIDs = Set<UUID>()
    private var finishingGenerationAssistantIDs = Set<UUID>()
    private var persistedSessionUpdatedAt: [UUID: Date] = [:]
    private var persistedSessionSignatures: [UUID: Int] = [:]
    private var persistedSessionOrder: [UUID] = []
    private var ordinarySessionSaveTasks: [UUID: Task<Bool, Never>] = [:]
    private var ordinarySessionSaveDirtyIDs = Set<UUID>()
    private var conversationDatabaseRetryTask: Task<Void, Never>?
    private var isPreparingVerifiedConversationLaunch = false
    @Published private(set) var interruptedToolAssistantIDs = Set<UUID>()
    private var interruptedToolCheckpoints: [UUID: ConversationDatabase.DurableToolBatchCheckpoint] = [:]
    private var activeToolBatchCheckpoints: [UUID: ConversationDatabase.DurableToolBatchCheckpoint] = [:]
    private var finalizingInterruptedToolRecoveryIDs = Set<UUID>()
    // A tool result is assembled in a session candidate and published only
    // after its SQLite transaction commits. Cancellation must not rewrite that
    // candidate while the commit is in flight.
    private var committingToolResultAssistantIDs = Set<UUID>()
    // Keeps a completed recovery answer authoritative while its terminal
    // generation transaction is suspended on the database queue.
    private var terminalizingInterruptedToolRecoveryIDs = Set<UUID>()
    private var pendingInterruptedToolCancellationIDs = Set<UUID>()
    @Published private var interruptedToolActionIDs = Set<UUID>()
    private static let streamingPersistenceIntervalNanoseconds: UInt64 = 3_000_000_000
    // Keep network delivery and visual delivery independent. The message view
    // now smooths each published snapshot, so the store should publish small,
    // regular packets instead of waiting for a multi-thousand-character
    // burst. The long-answer render budget still keeps each packet cheap.
    private static let sessionTimestampStep: TimeInterval = 0.000001
    private static let maxToolCallsPerModelRequest = 5
    /// 后台整理记忆（没有停止按钮）一次最多调几批工具；回答不限（第 55 条）。
    private static let backgroundToolBatchLimit = 3
    /// 同一个工具、参数一模一样连着第几次起提醒"好像在死循环了"（第 55 条，只提醒不拦）。
    static let repeatedToolCallHintCount = 3
    static let loopHintText = "好像在死循环了，不妨换个办法"
    private static let toolStreamLogger = Logger(
        subsystem: "local.wenxia.app",
        category: "ToolStreaming"
    )

    var isSending: Bool {
        selectedSessionID.map { isSending(sessionID: $0) } ?? false
    }

    var isConversationDatabaseReady: Bool {
        conversationDatabaseState == .ready
    }

    private var canPersistConversationState: Bool {
        isConversationDatabaseReady || isPreparingVerifiedConversationLaunch
    }

    var sendStorageErrorMessage: String? {
        selectedSessionID.flatMap { sendStorageErrorMessages[$0] }
    }

    var isCompacting: Bool {
        selectedSessionID.map(compactingSessionIDs.contains) ?? false
    }

    func isSending(sessionID: UUID) -> Bool {
        sendingSessionIDs.contains(sessionID)
            || generationStartPendingSendIDs[sessionID] != nil
    }

    /// 第 156 条（11-03 用户："压缩中不允许继续发送 但是可以暂停"）：手动压缩没完时不发新的、不重试、不改消息、不换版本，
    /// 压完或停掉再说。自动压缩本来就在发送里头，前一半已经拦住。
    private func isSendingOrCompacting(sessionID: UUID) -> Bool {
        isSending(sessionID: sessionID) || compactingSessionIDs.contains(sessionID)
    }

    /// 第 41 条：这条回答是不是正在进行的那次生成要写的（发出去到结束，包括等第一个字的时候）。
    /// 普通发送（不用工具）出字时不通知列表，列表手里那份一直是"等待"占位，所以列表和聊天页问这里。
    func isGeneratingAnswer(_ messageID: UUID) -> Bool {
        activeSendAssistantMessageIDs.values.contains(messageID)
    }

    func displayTitle(for session: ChatSession) -> String {
        let title = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            return title
        }
        return "新对话"
    }

    @MainActor
    func streamingMessagePresentation(for messageID: UUID) -> StreamingMessagePresentation {
        if let existing = streamingMessagePresentations[messageID]?.value {
            return existing
        }
        streamingMessagePresentations = streamingMessagePresentations.filter { $0.value.value != nil }
        let created = StreamingMessagePresentation(messageID: messageID)
        if let current = message(id: messageID) {
            created.apply(current)
        }
        streamingMessagePresentations[messageID] = WeakStreamingPresentation(value: created)
        return created
    }

    private func publishStreamingMessage(
        _ message: ChatMessage,
        reset: Bool = false
    ) {
        streamingMessagePresentations[message.id]?.value?.apply(message, reset: reset)
    }

    private func replaceSession(
        _ session: ChatSession,
        at index: Int,
        streaming: Bool
    ) {
        if streaming {
            isApplyingStreamingSnapshot = true
            sessions[index] = session
            isApplyingStreamingSnapshot = false
        } else {
            sessions[index] = session
        }
    }

    private enum AssistantStatusPhase {
        case waiting
        case retryingWithoutStreaming
        case retrying(attempt: Int, totalAttempts: Int, error: RetryErrorNote)
    }

    /// 自动重试的退避间隔（秒）：第 1 次失败后等 1 秒，第 2 次等 3 秒，第 3 次及以后等 5 秒。
    /// 第 4、5 次沿用 5 秒（2026-10-22 默认改成重试 5 次）。
    private static let autoRetryBackoff: [TimeInterval] = [1.0, 3.0, 5.0]

    private enum InterruptedToolActionMode {
        case retry
        case continueConversation
    }

    private struct ToolStreamFailure: LocalizedError {
        let underlyingError: Error
        let partialText: String
        let partialReasoningText: String
        let existingReasoningText: String
        let completeToolCalls: [ToolCall]

        var hasReplaySensitiveOutput: Bool {
            !partialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !partialReasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !completeToolCalls.isEmpty
        }

        var displayedReasoningText: String {
            existingReasoningText + partialReasoningText
        }

        var errorDescription: String? {
            let interruption: String
            if !completeToolCalls.isEmpty {
                interruption = "流式响应中断；模型已经形成工具调用。为避免重复执行，本次没有自动重试，工具也未执行。"
            } else {
                interruption = "流式响应中断；已保留生成的部分内容。为避免重复生成，本次没有自动改用非流式重试。"
            }

            guard let apiError = underlyingError as? APIError,
                  let reason = apiError.errorDescription?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !reason.isEmpty else {
                return interruption
            }
            return "\(reason)\n\(interruption)"
        }

        var errorDetails: String? {
            (underlyingError as? APIError)?.errorDetails
        }
    }

    private struct ToolLoopBranchLease: Sendable {
        let sessionID: UUID
        let branchAnchorMessageID: UUID
        let assistantVariantID: UUID?
        let branchFingerprint: String
    }

    private struct ResponsesContextWriteLease: Sendable {
        let sessionID: UUID
        let sendID: UUID
        let userMessageID: UUID
        let userBranchFingerprint: String
        let assistantMessageID: UUID
        let assistantVariantID: UUID
        let compactStateFingerprint: String?
    }

    private struct ArchivedToolInteraction: Sendable {
        let result: ToolResult
        let recordID: UUID
        let didPersistSession: Bool
        let sourceSession: ChatSession
        let session: ChatSession
    }

    private struct ToolStreamResponse {
        let result: ClientResult
        let usedNonStreamingFallback: Bool
    }

    private struct SendBackgroundTask {
        let sendID: UUID
        let identifier: UIBackgroundTaskIdentifier
    }

    // MARK: - Initialization and launch recovery

    init() {
        let launchLoadResult = persistence.loadConversationLaunch()
        sessions = []
        favoriteFolders = persistence.loadFavoriteFolders()
        parameterSupport = persistence.loadParameterSupport()
        var loadedSettings = persistence.loadSettings()
        let activeConfiguration = loadedSettings.activeConfiguration
        let activeConfigurationID = activeConfiguration.id
        loadedSettings.activeConfigurationID = activeConfigurationID
        settings = loadedSettings
        selectedSessionID = nil
        apiKey = ""
        conversationStorageWarningMessage = nil

        // 第 83 条：上次没发出去的暂存附件（待发附件不跨启动保留）。
        try? FileManager.default.removeItem(at: ConversationFiles.stagingRootURL)
        // 第 122 条：对话文件夹回收站里满 7 天的清掉；在后台慢慢做，不占打开 App 的时间。
        Task.detached(priority: .utility) { await ConversationFileStore.shared.purgeExpiredTrash() }

        persistence.onConversationStorageWarning = { [weak self] warning in
            self?.presentConversationStorageWarning(warning)
        }
        persistence.onProviderStorageWarning = { [weak self] warning in
            self?.presentConversationStorageWarning(warning)
        }
        presentConversationStorageWarning(persistence.consumeProviderStorageWarningMessage())

        connectAnswerBackgroundRun()

#if DEBUG
        importLocalAPIKeysIfAvailable(for: loadedSettings)
#endif

        apiKey = keychain.readAPIKey(for: activeConfigurationID)

        // 发送时若某参数被网关拒绝，记录为该 (配置 + 请求格式 + 模型) 不支持，下次不再发。
        client.onParameterRejected = { [weak self] configID, baseURL, protocolMode, model, parameter, snippet in
            Task { @MainActor in
                self?.recordRejectedParameter(
                    configID: configID,
                    baseURL: baseURL,
                    protocolMode: protocolMode,
                    model: model,
                    parameter: parameter,
                    snippet: snippet
                )
            }
        }

        client.onOutputTokenLimitLearned = { [weak self] configID, protocolMode, model, limit in
            Task { @MainActor in
                self?.learnOutputTokenLimit(limit, configID: configID, protocolMode: protocolMode, model: model)
            }
        }

        switch launchLoadResult {
        case let .success(snapshot):
            if !finishVerifiedConversationLaunch(
                loadedSessions: snapshot.sessions,
                interruptedToolRecoveries: snapshot.interruptedToolRecoveries,
                fallbackConfiguration: activeConfiguration
            ) {
                enterConversationDatabaseUnavailable(.unavailable)
            }
        case let .failure(failure):
            enterConversationDatabaseUnavailable(failure)
        }
    }

    private func finishVerifiedConversationLaunch(
        loadedSessions: [ChatSession],
        interruptedToolRecoveries: [ConversationDatabase.DurableToolBatchCheckpoint],
        fallbackConfiguration: APIConfiguration
    ) -> Bool {
        guard !isPreparingVerifiedConversationLaunch else { return false }
        isPreparingVerifiedConversationLaunch = true
        defer { isPreparingVerifiedConversationLaunch = false }

        sessions = loadedSessions
        selectedSessionID = nil
        persistedSessionUpdatedAt = Dictionary(
            loadedSessions.map { ($0.id, $0.updatedAt) },
            uniquingKeysWith: { first, _ in first }
        )
        persistedSessionSignatures = Dictionary(
            loadedSessions.map { ($0.id, persistenceSignature(for: $0)) },
            uniquingKeysWith: { first, _ in first }
        )
        persistedSessionOrder = loadedSessions.map(\.id)
        guard prepareLaunchSession(
            storedSelectedSessionID: persistence.loadSelectedSessionID(),
            fallbackConfiguration: fallbackConfiguration
        ) else {
            return false
        }

        do {
            try memoryStore.prepareStorage()
        } catch {
            memoryManagementErrorMessage = "无法准备记忆存储：\(memoryManagementMessage(for: error))"
        }
        reloadPersistentMemories()

        // Keep recoveries for inactive answer variants as well. The view-level
        // branch check hides them until the user switches back to that variant.
        interruptedToolCheckpoints = Dictionary(
            interruptedToolRecoveries.map { ($0.assistantID, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        interruptedToolAssistantIDs = Set(interruptedToolCheckpoints.keys)
        presentConversationStorageWarning(
            persistence.consumeConversationRecoveryWarningMessage()
        )

        conversationDatabaseState = .ready
        let launchConfiguration = currentConversationConfiguration
        scheduleParameterProbeIfNeeded(
            for: launchConfiguration,
            model: launchConfiguration.model
        )
        schedulePendingAutomaticTitlesAfterLaunch()
        persistence.runDeferredConversationMaintenance()
        return true
    }

    func retryConversationDatabase() {
        guard case .unavailable = conversationDatabaseState,
              conversationDatabaseRetryTask == nil else {
            return
        }
        conversationDatabaseState = .retrying
        conversationDatabaseRetryTask = Task { [weak self] in
            guard let self else { return }
            let result = await persistence.retryConversationDatabaseAndLoadAsync()
            guard !Task.isCancelled else {
                conversationDatabaseRetryTask = nil
                return
            }
            switch result {
            case let .success(snapshot):
                if !finishVerifiedConversationLaunch(
                    loadedSessions: snapshot.sessions,
                    interruptedToolRecoveries: snapshot.interruptedToolRecoveries,
                    fallbackConfiguration: settings.activeConfiguration
                ) {
                    enterConversationDatabaseUnavailable(.unavailable)
                }
            case let .failure(failure):
                enterConversationDatabaseUnavailable(failure)
            }
            conversationDatabaseRetryTask = nil
        }
    }

    private func enterConversationDatabaseUnavailable(
        _ failure: ConversationDatabase.ConversationLoadFailure
    ) {
        sessions = []
        selectedSessionID = nil
        persistedSessionUpdatedAt.removeAll()
        persistedSessionSignatures.removeAll()
        persistedSessionOrder.removeAll()
        interruptedToolCheckpoints.removeAll()
        interruptedToolAssistantIDs.removeAll()
        conversationDatabaseState = .unavailable(
            conversationDatabaseFailureMessage(failure)
        )
    }

    private func conversationDatabaseFailureMessage(
        _ failure: ConversationDatabase.ConversationLoadFailure
    ) -> String {
        switch failure {
        case .busy, .locked:
            return "本地数据库仍被占用，请稍后重试。"
        case .storageFull:
            return "设备存储空间不足，请清理空间后重试。"
        case .corrupt:
            return "本地数据库完整性检查未通过，聊天已暂停以保护历史。"
        case .incompatibleSchema:
            return "本地数据库版本暂时无法读取，聊天已暂停以保护历史。"
        case .scanFailed, .unavailable:
            return "本地数据库暂时不可用，请稍后重试。"
        }
    }

    func clearConversationStorageWarning() {
        conversationStorageWarningMessage = nil
    }

    func clearSendStorageError() {
        guard let selectedSessionID else { return }
        sendStorageErrorMessages.removeValue(forKey: selectedSessionID)
    }

    private func prepareLaunchSession(
        storedSelectedSessionID: UUID?,
        fallbackConfiguration: APIConfiguration
    ) -> Bool {
        let sessionsBeforeLaunchChanges = sessions
        let selectedSessionIDBeforeLaunchChanges = selectedSessionID
        let restoredSessionIndex = storedSelectedSessionID.flatMap({ storedID in
            sessions.firstIndex(where: { $0.id == storedID })
        })

        if storedSelectedSessionID != nil,
           restoredSessionIndex == nil,
           !sessions.isEmpty {
            presentConversationStorageWarning(
                "上次选中的对话已不存在，已改为打开当前可用的对话。"
            )
        }

        for sessionIndex in sessions.indices {
            _ = recoverInterruptedMessagesOnLaunch(in: sessionIndex)
        }
        pruneComposerDrafts()

        // 第 73 条（10-23 用户："除非在最上面的 不然仍旧新建""如果我现在的新对话里面的输入框有内容 我又退出app 那么仍然新建"）：
        // 只有列表最上面那个是空对话、输入框里也没字，才接着用它；别的情况都在最上面新建。
        let blankSessionIndex = sessions.indices.first.flatMap { index in
            isBlankLaunchSession(sessions[index]) && !hasComposerDraft(sessions[index].id) ? index : nil
        }

        if let blankSessionIndex {
            var candidateSessions = sessions
            prepareBlankLaunchSession(
                in: &candidateSessions,
                at: blankSessionIndex,
                fallbackConfiguration: fallbackConfiguration
            )
            if !commitConversationSnapshot(
                candidateSessions,
                selectedSessionID: candidateSessions[blankSessionIndex].id,
                savesAppSettings: false
            ) {
                sessions = sessionsBeforeLaunchChanges
                selectedSessionID = selectedSessionIDBeforeLaunchChanges
                return false
            }
            return true
        }

        let configurationSourceIndex = restoredSessionIndex ?? sessions.indices.first
        let inheritedConfiguration = configurationSourceIndex.map {
            effectiveConfiguration(for: sessions[$0])
        } ?? fallbackConfiguration
        let newSession = ChatSession(
            conversationSettings: lastRequestSettingsForNewConversation
                ?? ConversationSettings(configuration: inheritedConfiguration)
        )
        let candidateSessions = [newSession] + sessions
        guard commitConversationSnapshot(
            candidateSessions,
            selectedSessionID: newSession.id,
            savesAppSettings: false
        ) else {
            sessions = sessionsBeforeLaunchChanges
            selectedSessionID = selectedSessionIDBeforeLaunchChanges
            return false
        }
        return true
    }

    private func isBlankLaunchSession(_ session: ChatSession) -> Bool {
        session.messages.isEmpty
            && !session.corruptionRecords.contains(where: { $0.table == .messages })
    }

    private func prepareBlankLaunchSession(
        in candidateSessions: inout [ChatSession],
        at index: Int,
        fallbackConfiguration: APIConfiguration
    ) {
        guard candidateSessions.indices.contains(index) else {
            return
        }

        // 接着用的空对话也算新对话：先用最后一次请求的设置（第 73 条），没有才用它自己原来的。
        let launchSettings = lastRequestSettingsForNewConversation
            ?? candidateSessions[index].conversationSettings
            ?? ConversationSettings(configuration: fallbackConfiguration)

        var session = candidateSessions[index]
        let normalizedTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizedTitle.isEmpty
            || (normalizedTitle == "新会话" && session.titleGenerationState != .manual) {
            session.title = ""
            session.titleGenerationState = .awaitingFirstResponse
        }
        session.pendingAutomaticTitle = nil
        session.firstResponseCompletedSuccessfully = false
        session.toolInteractions = []
        session.referenceLedger = SessionReferenceLedger()
        session.previousResponseID = nil
        session.clearAllCompactStates()
        if session.conversationSettings != launchSettings {
            session.conversationSettings = launchSettings
        }
        if session != candidateSessions[index] {
            touchSession(&session)
            candidateSessions[index] = session
        }
    }

    /// `savesAppSettings`：顺带把收藏、设置、参数表写一遍。开 App 时传 false（第 90 条）：那时三样都刚读出来、没变，
    /// 10-06 查过启动写回它们没有理由。
    @discardableResult
    private func commitConversationSnapshot(
        _ candidateSessions: [ChatSession],
        selectedSessionID: UUID?,
        savesAppSettings: Bool = true
    ) -> Bool {
        guard canPersistConversationState else { return false }
        let previousSessions = sessions
        let previousSelectedSessionID = self.selectedSessionID
        let previousPersistedSessionUpdatedAt = persistedSessionUpdatedAt
        let previousPersistedSessionSignatures = persistedSessionSignatures
        let previousPersistedSessionOrder = persistedSessionOrder
        sessions = candidateSessions
        self.selectedSessionID = selectedSessionID
        guard persistConversations(), isSessionDurable(selectedSessionID) else {
            rollbackConversationSnapshot(
                sessions: previousSessions,
                selectedSessionID: previousSelectedSessionID,
                persistedSessionUpdatedAt: previousPersistedSessionUpdatedAt,
                persistedSessionSignatures: previousPersistedSessionSignatures,
                persistedSessionOrder: previousPersistedSessionOrder
            )
            return false
        }
        guard persistence.saveSelectedSessionID(selectedSessionID) else {
            rollbackConversationSnapshot(
                sessions: previousSessions,
                selectedSessionID: previousSelectedSessionID,
                persistedSessionUpdatedAt: previousPersistedSessionUpdatedAt,
                persistedSessionSignatures: previousPersistedSessionSignatures,
                persistedSessionOrder: previousPersistedSessionOrder
            )
            return false
        }
        if savesAppSettings {
            persistence.saveFavoriteFolders(favoriteFolders)
            persistence.saveSettings(settings)
            persistence.saveParameterSupport(parameterSupport)
        }
        return true
    }

    @discardableResult
    private func rollbackConversationSnapshot(
        sessions previousSessions: [ChatSession],
        selectedSessionID previousSelectedSessionID: UUID?,
        persistedSessionUpdatedAt previousPersistedSessionUpdatedAt: [UUID: Date],
        persistedSessionSignatures previousPersistedSessionSignatures: [UUID: Int],
        persistedSessionOrder previousPersistedSessionOrder: [UUID]
    ) -> Bool {
        let previousIDs = Set(previousSessions.map(\.id))
        let candidateIDs = Set(sessions.map(\.id))
        let addedIDs = candidateIDs.subtracting(previousIDs)
        let currentSessionsByID = Dictionary(
            sessions.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var restoredSessionsByID = [UUID: ChatSession]()
        for previousSession in previousSessions {
            let currentSession = currentSessionsByID[previousSession.id]
            let previousSignature = previousPersistedSessionSignatures[previousSession.id]
                ?? persistenceSignature(for: previousSession)
            let currentMatchesPrevious = currentSession?.updatedAt == previousSession.updatedAt
                && currentSession.map { persistenceSignature(for: $0) } == previousSignature
            guard !currentMatchesPrevious else {
                continue
            }
            // Restore every changed or deleted previous row. This is based on
            // content and existence, not just updatedAt: a failed transaction
            // may have auto-advanced a revision while the payload changed.
            if let restored = persistence.restoreSessionSnapshot(previousSession) {
                restoredSessionsByID[previousSession.id] = restored
            }
        }
        // Restore ordering and remove candidate-only sessions after the rows
        // above have been put back. This also restores a session deleted by a
        // partially committed snapshot.
        let orderSucceeded = persistence.saveSessionOrder(
            orderedSessionIDs: previousPersistedSessionOrder,
            deletedSessionIDs: addedIDs
        ).succeeded
        var verifiedSessionsByID = [UUID: ChatSession]()
        var allSessionsVerified = orderSucceeded
        for previousSession in previousSessions {
            guard let durable = persistence.loadSession(id: previousSession.id),
                  rollbackContentSignature(durable) == rollbackContentSignature(previousSession) else {
                allSessionsVerified = false
                continue
            }
            verifiedSessionsByID[previousSession.id] = durable
        }
        sessions = previousSessions.map { previous in
            verifiedSessionsByID[previous.id] ?? restoredSessionsByID[previous.id] ?? previous
        }
        self.selectedSessionID = previousSelectedSessionID
        persistedSessionUpdatedAt.removeAll(keepingCapacity: true)
        persistedSessionSignatures.removeAll(keepingCapacity: true)
        for (id, durable) in verifiedSessionsByID {
            persistedSessionUpdatedAt[id] = durable.updatedAt
            persistedSessionSignatures[id] = persistenceSignature(for: durable)
        }
        persistedSessionOrder = orderSucceeded ? previousPersistedSessionOrder : []
        allSessionsVerified = allSessionsVerified && verifiedSessionsByID.count == previousSessions.count
        let selectedIDRestored = persistence.saveSelectedSessionID(previousSelectedSessionID)
        return allSessionsVerified && selectedIDRestored
    }

    /// Compare durable rollback content without treating the intentionally
    /// advanced revision/timestamp as a payload difference.
    private func rollbackContentSignature(_ session: ChatSession) -> Int {
        var normalized = session
        normalized.updatedAt = Date(timeIntervalSinceReferenceDate: 0)
        normalized.persistenceRevision = 0
        return persistenceSignature(for: normalized)
    }

    private func recoverInterruptedMessagesOnLaunch(in sessionIndex: Int) -> Bool {
        guard sessions.indices.contains(sessionIndex) else {
            return false
        }

        var recoveredAnyMessage = false
        let now = Date()
        for messageIndex in sessions[sessionIndex].messages.indices
            where sessions[sessionIndex].messages[messageIndex].role == .assistant
                && (sessions[sessionIndex].messages[messageIndex].isStreaming
                    || !sessions[sessionIndex].messages[messageIndex].statusText.isEmpty
                    || sessions[sessionIndex].messages[messageIndex].processSegments.contains {
                        ($0.kind == .toolActivity || $0.kind == .compaction) && $0.status == .running
                    }) {
            recoveredAnyMessage = true
            var message = sessions[sessionIndex].messages[messageIndex]
            // ConversationDatabase has already reconciled durable tool rows.
            // Any legacy running row still visible here becomes a failed tool
            // call; the product exposes no fourth "unknown" terminal state.
            failRunningToolProcessSegments(in: &message)
            message.isStreaming = false
            message.statusText = ""
            message.completedAt = now
            if message.errorDescription == nil {
                message.errorDescription = "App 上次退出时，本次请求已中断；可以点重试继续。"
            }
            message.markContentChanged()
            message.saveCurrentAssistantVariant()
            sessions[sessionIndex].messages[messageIndex] = message
        }

        if recoveredAnyMessage {
            touchSession(&sessions[sessionIndex], at: now)
        }
        return recoveredAnyMessage
    }

    func updateAppActivityState(isActive: Bool, isInBackground: Bool = false) {
        if isInBackground || appIsInBackground {
            lastInBackgroundAt = Date()
        }
        appIsInBackground = isInBackground
        if !isActive {
            if composerDraftSaveTask != nil {
                saveComposerDrafts()
            }
            for sessionID in sendingSessionIDs {
                persistStreamingCheckpoint(for: sessionID)
            }
        }
    }

    // MARK: - Composer drafts and new-conversation settings (第 73 条)

    private func hasComposerDraft(_ sessionID: UUID) -> Bool {
        !(composerDrafts[sessionID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func setComposerDraft(_ text: String, for sessionID: UUID) {
        let stored = text.isEmpty ? nil : text
        guard composerDrafts[sessionID] != stored else { return }
        composerDrafts[sessionID] = stored
        // 打字时不每个字都写盘：停 0.8 秒写一次；App 退到后台时马上写。
        composerDraftSaveTask?.cancel()
        composerDraftSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            self?.saveComposerDrafts()
        }
    }

    private func saveComposerDrafts() {
        composerDraftSaveTask?.cancel()
        composerDraftSaveTask = nil
        persistence.saveComposerDrafts(composerDrafts)
    }

    /// 删对话的路不止一条，开 App 时统一清掉已经没有的对话的草稿。
    private func pruneComposerDrafts() {
        let sessionIDs = Set(sessions.map(\.id))
        guard composerDrafts.keys.contains(where: { !sessionIDs.contains($0) }) else { return }
        composerDrafts = composerDrafts.filter { sessionIDs.contains($0.key) }
        saveComposerDrafts()
    }

    /// 新对话用的设置（第 73 条，10-23 用户："agent模式 … 最后一次请求我选择了 开新对话或者重启app 就一直选择"
    /// "还有模型的默认选择 应该是最后一次请求的"）：最后一次请求的整套设置（模型、Agent、联网、系统提示词、参数）。
    /// 没发过、或那个接口 / 模型已经删了，返回空，照原来的办法定。
    private var lastRequestSettingsForNewConversation: ConversationSettings? {
        guard let last = persistence.loadLastRequestConversationSettings(),
              let configurationID = last.configurationID,
              let provider = settings.configurations.first(where: { $0.id == configurationID }) else {
            return nil
        }
        let model = last.configurationModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard model.isEmpty || model == provider.model
                || persistence.configuration(providerID: configurationID, model: model) != nil else {
            return nil
        }
        return last
    }

    // MARK: - Sessions and favorites

    @discardableResult
    func createSession() -> Bool {
        guard isConversationDatabaseReady else { return false }
        let inheritedConfiguration = currentConversationConfiguration
        let session = ChatSession(
            conversationSettings: lastRequestSettingsForNewConversation
                ?? ConversationSettings(configuration: inheritedConfiguration)
        )
        return commitConversationSnapshot(
            [session] + sessions,
            selectedSessionID: session.id
        )
    }

    func deleteSession(_ session: ChatSession) {
        guard isConversationDatabaseReady else { return }
        RichTextCacheCoordinator.removeSession(session.id)
        if isSending(sessionID: session.id) {
            cancelSend(sessionID: session.id)
        }
        if activeMemorySessionID == session.id {
            memoryTask?.cancel()
        }
        cancelTitleGeneration(for: session.id)
        let inheritedConfiguration = currentConversationConfiguration
        sessions.removeAll { $0.id == session.id }
        if sessions.isEmpty {
            sessions = [
                ChatSession(
                    conversationSettings: lastRequestSettingsForNewConversation
                        ?? ConversationSettings(configuration: inheritedConfiguration)
                )
            ]
        }
        if selectedSessionID == session.id {
            selectedSessionID = sessions.first?.id
        }
        setComposerDraft("", for: session.id)
        // 清理该会话的富文本缓存
        MarkdownAttributedCache.shared.clearSession(session.id)
        // 这个对话的小部件文件（截图、页面）一起删（第 52 条②）。
        JSWidgetStore.shared.removeSession(session.id)
        // 这个对话的浏览器页面也拆掉（第 52 条④）。
        WebBrowserTool.shared.removeSession(session.id)
        // 这个对话的文件夹一起删（第 81 条，用户："不可以显示已删除 直接去死"）。
        let sessionID = session.id
        Task { await ConversationFileStore.shared.removeFolder(sessionID: sessionID) }
        persist()
    }

    /// 第 157 条（11-03 用户："左侧右滑会展示很多对话 这些对话长安可以上下移动顺序"）：左侧对话记录长按拖动排顺序。
    /// 拖的时候经过哪一行就挪到那一行的位置；松手（或菜单收起）时 `commitSessionOrder` 存下来。新对话照旧放最上面。
    func moveSession(_ id: UUID, toPositionOf targetID: UUID) {
        guard isConversationDatabaseReady,
              id != targetID,
              let from = sessions.firstIndex(where: { $0.id == id }),
              let to = sessions.firstIndex(where: { $0.id == targetID }) else {
            return
        }
        sessions.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        sessionOrderNeedsCommit = true
    }

    /// iPad 左栏（`List` 自带的拖动排序）。
    func moveSessions(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard isConversationDatabaseReady else { return }
        sessions.move(fromOffsets: source, toOffset: destination)
        sessionOrderNeedsCommit = true
        commitSessionOrder()
    }

    /// 拖过才写（菜单收起时也调，没拖过就什么都不做）。
    func commitSessionOrder() {
        guard isConversationDatabaseReady, sessionOrderNeedsCommit else { return }
        sessionOrderNeedsCommit = false
        persistConversations()
    }

    func renameSession(_ session: ChatSession, title: String) {
        guard isConversationDatabaseReady else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty,
              let index = sessions.firstIndex(where: { $0.id == session.id }) else {
            return
        }

        cancelTitleGeneration(for: session.id)
        sessions[index].title = trimmedTitle
        sessions[index].titleGenerationState = .manual
        sessions[index].pendingAutomaticTitle = nil
        sessions[index].firstResponseCompletedSuccessfully = false
        touchSession(&sessions[index])
        persist()
    }

    func setFavoriteFolder(_ folderID: UUID?, for session: ChatSession) {
        guard isConversationDatabaseReady else { return }
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else {
            return
        }

        sessions[index].favoriteFolderID = folderID
        touchSession(&sessions[index])
        persist()
    }

    func createFavoriteFolder(named name: String) -> FavoriteFolder {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = FavoriteFolder(name: trimmedName.isEmpty ? "新收藏夹" : trimmedName)
        favoriteFolders.append(folder)
        persist()
        return folder
    }

    func toggleFavoriteFolderExpansion(_ folder: FavoriteFolder) {
        guard let index = favoriteFolders.firstIndex(where: { $0.id == folder.id }) else {
            return
        }

        favoriteFolders[index].isExpanded.toggle()
        persist()
    }

    func favoriteSessions(in folder: FavoriteFolder) -> [ChatSession] {
        sessions.filter { $0.favoriteFolderID == folder.id }
    }

    func favoriteFolder(for session: ChatSession) -> FavoriteFolder? {
        guard let folderID = session.favoriteFolderID else {
            return nil
        }
        return favoriteFolders.first { $0.id == folderID }
    }

    func selectSession(_ session: ChatSession) {
        guard isConversationDatabaseReady else { return }
        guard sessions.contains(where: { $0.id == session.id }) else {
            return
        }
        SessionSwitchDiagnostics.selected(sessionID: session.id, previous: selectedSessionID,
                                          messages: session.messages.count)
        selectedSessionID = session.id
        _ = persistence.saveSelectedSessionID(session.id)
    }

    func clearSelectedSession() {
        guard isConversationDatabaseReady else { return }
        guard let index = selectedSessionBindingIndex else {
            return
        }
        let sessionID = sessions[index].id
        RichTextCacheCoordinator.removeSession(sessionID)
        if isSending(sessionID: sessionID) {
            cancelSend(sessionID: sessionID)
        }
        if activeMemorySessionID == sessionID {
            memoryTask?.cancel()
        }
        cancelTitleGeneration(for: sessionID)
        guard let refreshedIndex = sessions.firstIndex(where: { $0.id == sessionID }) else {
            return
        }
        sessions[refreshedIndex].messages = []
        sessions[refreshedIndex].corruptionRecords = []
        sessions[refreshedIndex].toolInteractions = []
        sessions[refreshedIndex].referenceLedger = SessionReferenceLedger()
        sessions[refreshedIndex].previousResponseID = nil
        sessions[refreshedIndex].clearAllCompactStates()
        sessions[refreshedIndex].title = ""
        sessions[refreshedIndex].titleGenerationState = .awaitingFirstResponse
        sessions[refreshedIndex].pendingAutomaticTitle = nil
        sessions[refreshedIndex].firstResponseCompletedSuccessfully = false
        touchSession(&sessions[refreshedIndex])
        persist()
    }

    // MARK: - Compaction and memory maintenance

    func clearCompactionStatus() {
        compactionStatusClearTask?.cancel()
        compactionStatusClearTask = nil
        compactionStatusMessage = nil
    }

    func clearMemoryStatus() {
        memoryStatusClearTask?.cancel()
        memoryStatusClearTask = nil
        memoryStatusMessage = nil
    }

    private func setCompactionStatus(_ message: String?, autoClearAfter delay: TimeInterval? = 3) {
        compactionStatusClearTask?.cancel()
        compactionStatusClearTask = nil
        compactionStatusMessage = message

        guard let message,
              let delay,
              delay > 0 else {
            return
        }

        compactionStatusClearTask = Task { [weak self, message] in
            let nanoseconds = UInt64(delay * 1_000_000_000)
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }

            guard let self,
                  self.compactionStatusMessage == message else {
                return
            }

            self.compactionStatusMessage = nil
            self.compactionStatusClearTask = nil
        }
    }

    private func setMemoryStatus(_ message: String?, autoClearAfter delay: TimeInterval? = 3) {
        memoryStatusClearTask?.cancel()
        memoryStatusClearTask = nil
        memoryStatusMessage = message

        guard let message,
              let delay,
              delay > 0 else {
            return
        }

        memoryStatusClearTask = Task { [weak self, message] in
            let nanoseconds = UInt64(delay * 1_000_000_000)
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }

            guard let self,
                  self.memoryStatusMessage == message else {
                return
            }

            self.memoryStatusMessage = nil
            self.memoryStatusClearTask = nil
        }
    }

    func clearSelectedSessionCompaction() {
        guard let index = selectedSessionBindingIndex else {
            return
        }
        guard sessions[index].clearActiveCompactState() else {
            return
        }
        sessions[index].previousResponseID = nil
        touchSession(&sessions[index])
        compactionNotices[sessions[index].id] = CompactionNotice(text: "已清除压缩摘要", status: nil)
        persist()
    }

    func compactSelectedSession() {
        guard !isSending,
              !isCompacting,
              let index = selectedSessionBindingIndex else {
            return
        }

        let targetSession = sessions[index]
        let targetSessionID = targetSession.id
        // 第 109 条：手动压缩的提示都写在对话最底下那一行，不再弹顶上的横幅。
        guard compactionEngine.canCompact(targetSession) else {
            compactionNotices[targetSessionID] = CompactionNotice(text: "暂不需要压缩", status: nil)
            return
        }

        guard !compactingSessionIDs.contains(targetSessionID) else {
            return
        }

        let configuration = effectiveConfiguration(for: targetSession).providerCompatibleConfiguration
        guard !configuration.protocolMode.isImageGeneration else {
            compactionNotices[targetSessionID] = CompactionNotice(text: "图片会话不压缩", status: nil)
            return
        }

        let apiKeySnapshot = apiKey(for: configuration)
        compactingSessionIDs.insert(targetSessionID)
        compactionNotices[targetSessionID] = CompactionNotice(text: Self.compactionRunningText, status: .running)

        compactionTasks[targetSessionID] = Task { [weak self] in
            guard let self else {
                return
            }
            do {
                let compactState = try await compactionEngine.compact(
                    session: targetSession,
                    configuration: configuration,
                    apiKey: apiKeySnapshot,
                    request: compactionRequest(session: targetSession, configuration: configuration, apiKey: apiKeySnapshot),
                    reason: .manual
                )

                if !Task.isCancelled,
                   let writeIndex = sessions.firstIndex(where: { $0.id == targetSessionID }),
                   sessions[writeIndex].isCompactStateActive(compactState) {
                    sessions[writeIndex].storeCompactState(compactState)
                    sessions[writeIndex].previousResponseID = nil
                    touchSession(&sessions[writeIndex])
                    persist()

                    if configuration.usesServerSideResponsesContext {
                        let anchorSession = sessions[writeIndex]
                        let anchorReferenceDirectory = modelContextBuilder.compactReferenceDirectory(
                            session: anchorSession,
                            compactState: compactState
                        )
                        do {
                            let responsesContextChain = try await compactionEngine.createResponsesContextAnchor(
                                session: anchorSession,
                                compactState: compactState,
                                configuration: configuration,
                                apiKey: apiKeySnapshot
                            )
                            if !Task.isCancelled,
                               let responsesContextChain,
                               let anchorWriteIndex = sessions.firstIndex(where: { $0.id == targetSessionID }),
                               sessions[anchorWriteIndex].activeCompactState?.id == compactState.id,
                               sessions[anchorWriteIndex].isCompactStateActive(compactState),
                               modelContextBuilder.compactReferenceDirectory(
                                session: sessions[anchorWriteIndex],
                                compactState: compactState
                               ) == anchorReferenceDirectory,
                               let validatedChain = validatedCurrentResponsesContextChain(
                                responsesContextChain,
                                session: sessions[anchorWriteIndex]
                               ) {
                                sessions[anchorWriteIndex].responsesContextChain = validatedChain
                                touchSession(&sessions[anchorWriteIndex])
                                persist()
                            }
                        } catch {
                            // 新链建不起来，下次请求从本地摘要重建；压缩本身成了。
                        }
                    }
                    if !Task.isCancelled {
                        // 第 206 条（11-16 用户："这个进度条的位置应该变成上下文已压缩 然后一直留着的"）：压完不再写在最底下那一行
                        //（下次发消息就收掉、重开也没了），记在对话里，压在开始压缩时最后一条消息下面，存盘、一直留着。
                        if let markedID = targetSession.messages.last?.id,
                           let markIndex = sessions.firstIndex(where: { $0.id == targetSessionID }) {
                            sessions[markIndex].compactionMarks.insert(markedID)
                            touchSession(&sessions[markIndex])
                            persist()
                            compactionNotices.removeValue(forKey: targetSessionID)
                        } else {
                            compactionNotices[targetSessionID] = CompactionNotice(text: Self.compactionDoneText, status: .completed)
                        }
                    }
                }
            } catch {
                if !Task.isCancelled {
                    compactionNotices[targetSessionID] = CompactionNotice(text: Self.compactionFailedText, status: .failed)
                }
            }
            // 第 156 条：用户点了停止，摘要不存，那一行写"压缩已中断"。
            if Task.isCancelled, compactionNotices[targetSessionID]?.status == .running {
                compactionNotices[targetSessionID] = CompactionNotice(text: Self.compactionStoppedText, status: .failed)
            }
            // 对话变了没存上：那一行收掉，不留着转圈。
            if compactionNotices[targetSessionID]?.status == .running {
                compactionNotices.removeValue(forKey: targetSessionID)
            }

            compactingSessionIDs.remove(targetSessionID)
            compactionTasks[targetSessionID] = nil
        }
    }

    /// 第 156 条：压缩时发送键变成停止键，点了停掉这个对话的手动压缩（请求取消，摘要不存）。
    func stopCompaction() {
        guard let sessionID = selectedSessionID else { return }
        compactionTasks[sessionID]?.cancel()
    }

    func updateContextCompactionMode(_ mode: ContextCompactionMode) {
        settings.contextCompactionMode = mode
        persist()
    }

    func updatePersistentMemoryMode(_ mode: PersistentMemoryMode) {
        settings.persistentMemoryMode = mode
        persist()
    }

    /// 设置里长期记忆的开关（第 69 条：合成开 / 关）。
    func updatePersistentMemoryEnabled(_ isOn: Bool) {
        updatePersistentMemoryMode(isOn ? .automatic : .off)
    }

    /// 这个对话用不用长期记忆（第 69 条）：对话设置里改过就按它，没改过跟着设置里的默认。
    func longTermMemoryEnabled(in session: ChatSession?) -> Bool {
        session?.conversationSettings?.longTermMemoryEnabled ?? settings.persistentMemoryMode.isOn
    }

    /// 这个对话的上下文压缩方式（第 69 条）：同上。
    func contextCompactionMode(in session: ChatSession?) -> ContextCompactionMode {
        session?.conversationSettings?.contextCompactionMode ?? settings.contextCompactionMode
    }

    func updateAutoRetryCount(_ count: Int) {
        settings.autoRetryCount = min(max(count, 0), 5)
        persist()
    }

    func reloadPersistentMemories() {
        do {
            persistentMemories = try memoryStore.entries().sorted(by: memorySortOrder)
            memoryManagementErrorMessage = nil
        } catch {
            memoryManagementErrorMessage = "无法读取记忆：\(memoryManagementMessage(for: error))"
        }
    }

    @discardableResult
    func addPersistentMemory(_ content: String) -> Bool {
        do {
            _ = try memoryStore.append(content: content)
            persistentMemories = try memoryStore.entries().sorted(by: memorySortOrder)
            memoryManagementErrorMessage = nil
            return true
        } catch {
            memoryManagementErrorMessage = memoryManagementMessage(for: error)
            return false
        }
    }

    @discardableResult
    func updatePersistentMemory(id: UUID, content: String) -> Bool {
        do {
            let result = try memoryStore.replace(id: id, content: content)
            guard result.status != .notFound else {
                memoryManagementErrorMessage = "这条记忆已不存在，请返回后刷新。"
                return false
            }
            persistentMemories = try memoryStore.entries().sorted(by: memorySortOrder)
            memoryManagementErrorMessage = nil
            return true
        } catch {
            memoryManagementErrorMessage = memoryManagementMessage(for: error)
            return false
        }
    }

    @discardableResult
    func deletePersistentMemory(id: UUID) -> Bool {
        do {
            let result = try memoryStore.delete(id: id)
            guard result.status != .notFound else {
                reloadPersistentMemories()
                memoryManagementErrorMessage = "这条记忆已不存在。"
                return false
            }
            persistentMemories = try memoryStore.entries().sorted(by: memorySortOrder)
            memoryManagementErrorMessage = nil
            return true
        } catch {
            memoryManagementErrorMessage = memoryManagementMessage(for: error)
            return false
        }
    }

    private func memorySortOrder(_ lhs: PersistentMemoryItem, _ rhs: PersistentMemoryItem) -> Bool {
        let leftDate = lhs.updatedAt ?? lhs.createdAt ?? .distantPast
        let rightDate = rhs.updatedAt ?? rhs.createdAt ?? .distantPast
        if leftDate == rightDate {
            return lhs.id.uuidString < rhs.id.uuidString
        }
        return leftDate > rightDate
    }

    private func memoryManagementMessage(for error: Error) -> String {
        switch error {
        case MemoryStoreError.emptyContent:
            return "请输入记忆内容。"
        case MemoryStoreError.contentTooLong:
            return "每条记忆最多 300 个字符。"
        default:
            return error.localizedDescription
        }
    }

    func refreshMemoryNow() {
        guard !isSending,
              !isUpdatingMemory,
              longTermMemoryEnabled(in: selectedSession) else {
            return
        }

        guard let session = selectedSession else {
            setMemoryStatus("暂无可整理的记忆")
            return
        }

        startMemoryMaintenance(session: session, reason: .manual)
    }

    private func startMemoryMaintenance(session: ChatSession, reason: MemoryMaintenanceReason) {
        guard !isUpdatingMemory,
              longTermMemoryEnabled(in: session) else {
            return
        }

        let configuration = effectiveConfiguration(for: session).providerCompatibleConfiguration
        guard configuration.protocolMode.supportsLocalTools else {
            setMemoryStatus("当前请求格式不支持记忆工具")
            return
        }

        let apiKeySnapshot = apiKey(for: configuration)
        guard !apiKeySnapshot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            setMemoryStatus("缺少 API Key")
            return
        }

        let transcript = memoryReviewTranscript(for: session)
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            setMemoryStatus("暂无可整理的记忆")
            return
        }

        let runningMessage = reason == .manual ? "正在整理记忆..." : "正在检查记忆..."
        setMemoryStatus(runningMessage, autoClearAfter: nil)
        isUpdatingMemory = true
        activeMemorySessionID = session.id

        var reviewRequest = ChatRequest(prompt: memoryReviewPrompt(transcript: transcript))
        reviewRequest.parameterPlan = resolveParameterPlan(for: configuration)
        let memoryText = (try? memoryStore.load()) ?? ""
        let processIndicator = reason == .manual
            ? appendMemoryMaintenanceProcessIndicator(sessionID: session.id)
            : nil
        let modelContext = ModelContext(
            systemInstruction: memoryPromptBuilder.buildSystemPrompt(
                baseInstructions: configuration.instructions,
                memoryEnabled: true,
                toolsEnabled: true,
                retrievalEnabled: false
            ),
            memorySnapshot: memoryText,
            recentMessages: [],
            currentRequest: reviewRequest,
            shouldUsePreviousResponseID: false,
            previousResponseID: nil,
            referenceLedger: session.referenceLedger
        )
        let fallbackModelContext = ModelContext(
            systemInstruction: memoryPromptBuilder.buildSystemPrompt(
                baseInstructions: configuration.instructions,
                memoryEnabled: true,
                toolsEnabled: false,
                retrievalEnabled: false
            ),
            memorySnapshot: memoryText,
            recentMessages: [],
            currentRequest: reviewRequest,
            shouldUsePreviousResponseID: false,
            previousResponseID: nil,
            referenceLedger: session.referenceLedger
        )

        memoryTask = Task { [weak self] in
            guard let self else {
                return
            }
            defer {
                isUpdatingMemory = false
                if activeMemorySessionID == session.id {
                    activeMemorySessionID = nil
                }
                memoryTask = nil
            }

            do {
                // 用量账本（第 56 条）：整理记忆这几次请求单独记一类。
                _ = try await UsageLedger.$context.withValue(.init(sessionID: session.id, kind: .memory)) {
                    try await sendWithMemoryTools(
                    request: reviewRequest,
                    sessionSnapshot: session,
                    configurationSnapshot: configuration,
                    apiKeySnapshot: apiKeySnapshot,
                    modelContext: modelContext,
                    fallbackModelContext: fallbackModelContext,
                    memoryToolsEnabled: true,
                    advancedToolsEnabled: false,
                    toolHistoryEnabled: false,
                    userMessageID: nil,
                    assistantID: nil
                    )
                }
                let updatedMemoryText = try memoryStore.load()
                let didUpdateMemory = updatedMemoryText != memoryText
                let didFailMemoryTool = memoryStatusMessage == "记忆未更新"

                let outcome: MemoryMaintenanceProcessOutcome
                if didUpdateMemory {
                    outcome = .updated
                } else if didFailMemoryTool {
                    outcome = .failed
                } else {
                    outcome = .noUpdate
                }

                finishMemoryMaintenanceProcessIndicator(processIndicator, outcome: outcome)
                setMemoryStatus(outcome.text)
            } catch {
                let outcome: MemoryMaintenanceProcessOutcome
                if error is CancellationError || Task.isCancelled {
                    outcome = .cancelled
                } else {
                    outcome = .failed
                }
                finishMemoryMaintenanceProcessIndicator(processIndicator, outcome: outcome)
                setMemoryStatus(outcome.text)
            }
        }
    }

    private func appendMemoryMaintenanceProcessIndicator(
        sessionID: UUID
    ) -> MemoryMaintenanceProcessIndicator? {
        guard let sessionIndex = sessions.firstIndex(where: { $0.id == sessionID }) else {
            return nil
        }

        let now = Date()
        let segment = AssistantProcessSegment(
            kind: .toolActivity,
            text: "正在整理记忆……",
            toolName: "memory_maintenance",
            status: .running,
            createdAt: now
        )
        let message = ChatMessage(
            role: .assistant,
            text: "",
            createdAt: now,
            isStreaming: true,
            processSegments: [segment]
        )

        sessions[sessionIndex].messages.append(message)
        touchSession(&sessions[sessionIndex], at: now)
        persist()

        return MemoryMaintenanceProcessIndicator(
            sessionID: sessionID,
            messageID: message.id,
            segmentID: segment.id
        )
    }

    private func finishMemoryMaintenanceProcessIndicator(
        _ indicator: MemoryMaintenanceProcessIndicator?,
        outcome: MemoryMaintenanceProcessOutcome
    ) {
        guard let indicator,
              let sessionIndex = sessions.firstIndex(where: { $0.id == indicator.sessionID }),
              let messageIndex = sessions[sessionIndex].messages.firstIndex(where: { $0.id == indicator.messageID }),
              let segmentIndex = sessions[sessionIndex].messages[messageIndex].processSegments.firstIndex(where: {
                  $0.id == indicator.segmentID
              }) else {
            return
        }

        let now = Date()
        var message = sessions[sessionIndex].messages[messageIndex]
        message.processSegments[segmentIndex].status = outcome.status
        message.processSegments[segmentIndex].text = outcome.text
        message.processSegments[segmentIndex].completedAt = now
        message.isStreaming = false
        message.completedAt = now
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        sessions[sessionIndex].messages[messageIndex] = message
        touchSession(&sessions[sessionIndex], at: now)
        persist()
    }

    private func memoryReviewTranscript(for session: ChatSession) -> String {
        let messages = session.messages
            .filter {
                ($0.role == .user || $0.role == .assistant)
                    && !$0.isStreaming
                    && $0.errorDescription == nil
                    && (!$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.attachments.isEmpty)
            }
            .suffix(20)
        return ModelContextTextFormatter(
            referenceLedger: session.referenceLedger,
            activeImageAttachmentIDs: session.activeBranchImageAttachmentIDs
        )
            .transcriptLines(for: Array(messages))
    }

    private func memoryReviewPrompt(transcript: String) -> String {
        """
        请审查下面最近对话，判断是否需要更新长期记忆。

        优先整理对未来对话有帮助的信息，例如用户偏好、背景、习惯、稳定约束、持续的重要事项和希望后续继续的内容。可以适度保留有助于以后自然关心和衔接的近期状态，例如用户明确表达的身体不适、心情低落或正在经历的重要事情；不要为了显得有人情味而机械记录每次情绪，也不要猜测、诊断或保存不必要的私密细节。

        默认不要保存没有后续价值的单次命令输出、原始错误堆栈、逐步执行进度和很快失效的调试细节。严格禁止保存 API key、token、密码、认证信息、身份证或银行卡等敏感信息。时间戳由 App 自动维护，不要把记录 ID 或时间戳写进记忆正文，也不要仅为了刷新时间而重写相同内容。

        如果发现值得保留的信息，先对照已有记忆：独立的新信息调用 update_memory；需要修正或更新旧记忆时调用 replace_memory；相似、重叠且能自然组成一条的信息可以选择合并；用户明确要求删除时调用 delete_memory。如果不需要更新，直接回答“无需更新记忆”。不要自动删除仅仅因为时间较早的记忆。

        [最近对话]
        \(transcript)
        """
    }

    // MARK: - Drafts, attachments, and message actions

    func sendDraft() {
        guard isConversationDatabaseReady, !isCompacting else { return }
        let draftSnapshot = ComposerDraftSnapshot(
            sessionID: selectedSessionID,
            text: draftText,
            attachments: pendingAttachments
        )
        let prompt = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let attachments = materializedPendingAttachments() else {
            return
        }
        guard (!prompt.isEmpty || !attachments.isEmpty), !isSending else {
            return
        }

        guard !hasPendingAttachmentParsingBlockers else {
            attachmentErrorMessage = pendingAttachmentParsingBlockerMessage
            return
        }

        // 第 83 条：开着 Agent 选的文件先放进这个对话的文件夹（后台放，放好再接着发）。
        guard folderAttachmentsReadyToSend() else {
            return
        }

        // 第 79 条：换了服务商以后有图超了这家的单张上限（百炼 2MB），先重新压，压好再发。
        let attachmentLimits = AttachmentLimits.limits(
            for: currentConversationConfiguration.providerCompatibleConfiguration
        )
        if attachments.contains(where: { $0.kind == .image && $0.byteCount > attachmentLimits.imageBytes }) {
            refitPendingImagesIfNeeded()
            attachmentErrorMessage = "有图片超过这家服务商的单张上限，正在重新压缩，压好再发。"
            return
        }

        // 附件加起来超了上限、或者这条消息模型一次读不完：不发，弹详情页说清楚（叹号就标在超出的那几个上）。
        let limitReport = attachmentLimitReport(includingDraft: true)
        if limitReport.firstIssue != nil {
            presentAttachmentLimitSheet(report: limitReport, issue: nil)
            return
        }

        guard canSendSelectedConversation() else {
            return
        }

        let configuration = currentConversationConfiguration.providerCompatibleConfiguration
        let draftRequest = ChatRequest(
            prompt: prompt,
            attachments: attachments,
            extractedAttachmentText: pendingAttachmentExtractedText.filter {
                key, _ in attachments.contains(where: { $0.id == key })
            },
            attachmentRepresentationNotes: pendingAttachmentRepresentationNotes.filter {
                key, _ in attachments.contains(where: { $0.id == key })
            }
        )
        // The source PDF is local-only. Validate only the attachments that can
        // actually cross the wire after local PDF routing. Automatically
        // derived visuals are omitted when this protocol/model cannot carry
        // images; an ordinary user-selected image still uses the existing
        // capability gate below.
        let canSendPDFDerivedImages = canTransmitPDFDerivedImages(for: configuration)
        let wireAttachments = attachments.filter { attachment in
            if attachment.isPDFAttachment || attachment.isInConversationFolder {
                return false
            }
            if attachment.isPDFDerivedImage {
                return canSendPDFDerivedImages
            }
            return true
        }
        guard wireAttachments.isEmpty || configuration.protocolMode.supportsChatAttachments else {
            attachmentErrorMessage = "当前请求格式不支持附件"
            return
        }

        if wireAttachments.contains(where: { $0.kind == .image }),
           featureCapability(for: currentConversationConfiguration).imageInput != .supported {
            attachmentErrorMessage = imageAttachmentUnavailableMessage
            return
        }

        _ = send(
            draftRequest,
            composerDraftSnapshot: draftSnapshot
        )
    }

    /// Persist the source PDF and its locally extracted visuals together.
    /// Derived visuals are inserted immediately after their source so the
    /// original page/visual order survives message versions and database
    /// round-trips. The same 25 MiB attachment budget applies to the complete
    /// materialized message; silently dropping a visual would make the model's
    /// view differ from the user's local archive, so overflow keeps the draft
    /// intact and asks the user to remove an attachment.
    private func materializedPendingAttachments() -> [ChatAttachment]? {
        var materialized: [ChatAttachment] = []
        materialized.reserveCapacity(pendingAttachments.count)
        var totalBytes = 0

        for attachment in pendingAttachments {
            let items = [attachment] + (
                attachment.isPDFAttachment
                    ? pendingAttachmentDerivedImages[attachment.id] ?? []
                    : []
            )
            for item in items {
                // 放进对话文件夹的不发内容，不算进附件总限额（第 83 条）。
                if item.isInConversationFolder {
                    materialized.append(item)
                    continue
                }
                let (nextTotal, overflow) = totalBytes.addingReportingOverflow(item.byteCount)
                guard !overflow, nextTotal <= ChatAttachment.maxPendingByteCount else {
                    attachmentErrorMessage = "PDF 视觉内容加入后超过 25 MiB 附件总限额，请移除一个附件后再试。"
                    return nil
                }
                totalBytes = nextTotal
                materialized.append(item)
            }
        }
        return materialized
    }

    func addPendingAttachment(data: Data, filename: String, mimeType: String, kind: ChatAttachmentKind) {
        let normalizedFilename = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedMimeType = mimeType.trimmingCharacters(in: .whitespacesAndNewlines)
        let payloadIsPDF = ChatAttachment.dataLooksLikePDF(data)
        let detectedImageMIMEType = payloadIsPDF ? nil : detectedImageMIMEType(in: data)
        let effectiveKind: ChatAttachmentKind = payloadIsPDF
            ? .file
            : (kind == .image || detectedImageMIMEType != nil ? .image : .file)

        let displayName = normalizedFilename.isEmpty ? "附件" : normalizedFilename
        // 第 83 条：关着 Agent、这个模型又能用工具时，文件超限顺带说一句"开 Agent 就不限"（图片开了也照旧发，不说）。
        let agentHint = effectiveKind == .file && currentConversationConfiguration.protocolMode.supportsLocalTools
            ? "；打开\(AdvancedTools.displayName)后文件直接放进对话文件夹，不限大小"
            : ""
        guard data.count <= ChatAttachment.maxAttachmentByteCount else {
            reportAttachmentProblem(
                effectiveKind == .image
                    ? "“\(displayName)”超过 10 MB，没有加进来。"
                    : "单个附件暂限 10 MiB" + agentHint
            )
            return
        }

        // 第 79 条：图超了上限、或者不是各家都收的格式（HEIC 这类），先占位，后台压成 JPEG 再换进来；按加进来的顺序排。
        let imageLimit = AttachmentLimits.limits(
            for: currentConversationConfiguration.providerCompatibleConfiguration
        ).imageBytes
        let needsFitting = effectiveKind == .image && ChatImageFitter.needsFitting(data, limit: imageLimit)
        let countedBytes = needsFitting ? min(data.count, imageLimit) : data.count
        let totalBytes = pendingAttachments.filter { !$0.isInConversationFolder }.reduce(0) { $0 + $1.byteCount } + countedBytes
        guard totalBytes <= ChatAttachment.maxPendingByteCount else {
            reportAttachmentProblem("待发送附件总大小暂限 25 MiB" + agentHint)
            return
        }

        let effectiveMimeType = payloadIsPDF
            ? "application/pdf"
            : (detectedImageMIMEType
                ?? (normalizedMimeType.isEmpty ? "application/octet-stream" : normalizedMimeType))
        let attachment = ChatAttachment(
            kind: effectiveKind,
            filename: normalizedFilename.isEmpty ? "attachment" : normalizedFilename,
            mimeType: effectiveMimeType,
            byteCount: countedBytes,
            base64Data: needsFitting ? "" : data.base64EncodedString()
        )

        let protocolMode = currentConversationConfiguration
            .providerCompatibleConfiguration
            .protocolMode
        let canImportLocalPDF = protocolMode.category == .chat
            && attachment.isPDFAttachment
        guard protocolMode.supportsChatAttachments || canImportLocalPDF else {
            reportAttachmentProblem("当前请求格式不支持附件；PDF 可在对话请求中转为本地文字后发送。")
            return
        }

        if effectiveKind == .image,
           featureCapability(for: currentConversationConfiguration).imageInput != .supported {
            reportAttachmentProblem(imageAttachmentUnavailableMessage)
            return
        }

        pendingAttachments.append(attachment)
        if needsFitting, attachmentsGoToFolder {
            pendingImageOriginals[attachment.id] = (data, attachment.filename)
        }
        if needsFitting {
            beginPendingImageFitting(attachmentID: attachment.id, data: data, limit: imageLimit)
        } else if attachment.supportsLocalDocumentTextExtraction {
            beginPendingAttachmentParsing(
                attachment: attachment,
                data: data,
                textSettings: settings.textEncodingSettings
            )
        }
    }

    /// 第 83 条（10-26 用户："开启agent模式就不要解析了 直接丢到文件夹让ai读"、"agent模式下不对文档大小做限制"）：
    /// 这个对话开着 Agent、请求格式能用本地工具时，图片以外的附件不解析、不限大小，原文件放进对话文件夹，AI 用文件工具读。
    var attachmentsGoToFolder: Bool {
        selectedSession?.conversationSettings?.advancedToolsEnabled == true
            && currentConversationConfiguration.protocolMode.supportsLocalTools
    }

    /// 开着 Agent 选的文件：先占一张卡片（"正在放进文件夹"），后台复制到暂存处，按发送时再放进当时那个对话的文件夹。不读进内存。
    func addFolderAttachment(from url: URL) {
        let filename = url.lastPathComponent
        let attachment = ChatAttachment(
            kind: .file,
            filename: filename,
            mimeType: ConversationFiles.mimeType(for: filename),
            byteCount: 0,
            base64Data: "",
            folderFileName: ConversationFiles.sanitizedName(filename)
        )
        pendingAttachments.append(attachment)
        pendingAttachmentParsingStates[attachment.id] = .copying
        let id = attachment.id
        pendingFolderCopyTasks[id] = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                return try ConversationFiles.stage(from: url)
            }
            await self?.finishFolderAttachmentCopy(id: id, result: result)
        }
    }

    private func finishFolderAttachmentCopy(id: UUID, result: Result<ConversationFiles.StagedFile, Error>) {
        pendingFolderCopyTasks.removeValue(forKey: id)
        guard let index = pendingAttachments.firstIndex(where: { $0.id == id }) else {
            // 复制的时候卡片已经删了（或者已经发出去清掉了）。
            if case let .success(staged) = result { ConversationFiles.removeStaged(staged.url) }
            return
        }
        switch result {
        case let .success(staged):
            pendingFolderStagedFiles[id] = staged
            pendingAttachments[index].byteCount = staged.byteCount
            pendingAttachmentParsingStates[id] = .ready(nil)
        case let .failure(error):
            let name = pendingAttachments[index].displayName
            removePendingAttachment(pendingAttachments[index])
            reportAttachmentProblem("“\(name)”读不出来，没有加进来（\(error.localizedDescription)）。")
        }
    }

    /// 发送前：待发的文件夹附件都放进了当前这个对话的文件夹就返回 true。
    /// 还有没放的：后台放（同名同内容的不再放一份），放好、还停在这个对话就再按一次发送；放不进去说明原因，不发。
    private func folderAttachmentsReadyToSend() -> Bool {
        let folderAttachments = pendingAttachments.filter(\.isInConversationFolder)
        guard !folderAttachments.isEmpty else { return true }
        guard attachmentsGoToFolder else {
            attachmentErrorMessage = "“\(folderAttachments[0].displayName)”要放进对话文件夹让 AI 用工具读，可这个对话现在没开\(AdvancedTools.displayName)（或者当前模型的请求格式用不了工具）。打开\(AdvancedTools.displayName)再发；或者删掉它，关着\(AdvancedTools.displayName)重新加，就照普通附件读出文字发。"
            return false
        }
        guard let sessionID = selectedSession?.id else { return false }
        let unplaced = folderAttachments.filter { pendingFolderPlacements[$0.id] != sessionID }
        guard !unplaced.isEmpty else { return true }
        guard !isPlacingFolderAttachments else { return false }
        if let lost = unplaced.first(where: { pendingFolderStagedFiles[$0.id] == nil }) {
            attachmentErrorMessage = "“\(lost.displayName)”的暂存文件找不到了，请删掉重新加。"
            return false
        }
        let jobs = unplaced.compactMap { attachment in
            pendingFolderStagedFiles[attachment.id].map { (id: attachment.id, filename: attachment.filename, staged: $0) }
        }
        isPlacingFolderAttachments = true
        Task {
            var placed: [UUID: String] = [:]
            var failure: String?
            for job in jobs {
                do {
                    placed[job.id] = try await ConversationFileStore.shared.placeStagedFile(job.staged, sessionID: sessionID, preferredName: job.filename)
                } catch {
                    let reason = (error as? ConversationFileError)?.message ?? error.localizedDescription
                    failure = "“\(job.filename)”放不进对话文件夹（\(reason)），没有发送。"
                    break
                }
            }
            isPlacingFolderAttachments = false
            for (id, name) in placed {
                guard let index = pendingAttachments.firstIndex(where: { $0.id == id }) else { continue }
                pendingAttachments[index].folderFileName = name
                pendingFolderPlacements[id] = sessionID
            }
            if let failure {
                attachmentErrorMessage = failure
            } else if selectedSession?.id == sessionID {
                sendDraft()
            }
        }
        return false
    }

    /// 一次选了好几个、有几个加不进来时，合在一个提示里说，不连着弹（第 80 条）。
    func reportAttachmentProblem(_ message: String) {
        if let existing = attachmentErrorMessage, !existing.isEmpty {
            guard !existing.components(separatedBy: "\n").contains(message) else { return }
            attachmentErrorMessage = existing + "\n" + message
        } else {
            attachmentErrorMessage = message
        }
    }

    private func beginPendingImageFitting(attachmentID: UUID, data: Data, limit: Int) {
        pendingImageFitTasks.removeValue(forKey: attachmentID)?.cancel()
        pendingAttachmentParsingStates[attachmentID] = .compressing
        pendingImageFitTasks[attachmentID] = Task.detached(priority: .userInitiated) { [weak self] in
            let fitted = ChatImageFitter.fit(data, limit: limit)
            guard !Task.isCancelled else { return }
            await self?.finishPendingImageFitting(attachmentID: attachmentID, fitted: fitted)
        }
    }

    private func finishPendingImageFitting(attachmentID: UUID, fitted: ChatImageFitter.Fitted?) {
        pendingImageFitTasks.removeValue(forKey: attachmentID)
        if let pdfID = pendingAttachmentDerivedImages.first(where: { $0.value.contains { $0.id == attachmentID } })?.key {
            // PDF 里取出来的图（换到百炼时超了 2MB）：换掉那一张，压不了的就不发这张。
            pendingAttachmentDerivedImages[pdfID] = pendingAttachmentDerivedImages[pdfID]?.compactMap { image in
                guard image.id == attachmentID else { return image }
                guard let fitted else { return nil }
                var updated = image
                updated.mimeType = fitted.mimeType
                updated.byteCount = fitted.data.count
                updated.base64Data = fitted.data.base64EncodedString()
                return updated
            }
            if pendingAttachmentDerivedImages[pdfID]?.contains(where: { pendingImageFitTasks[$0.id] != nil }) == true {
                return
            }
            if pendingAttachmentParsingStates[pdfID] == .compressing {
                pendingAttachmentParsingStates[pdfID] = .ready(nil)
            }
            return
        }
        guard let index = pendingAttachments.firstIndex(where: { $0.id == attachmentID }) else { return }
        guard let fitted else {
            let name = pendingAttachments[index].displayName
            removePendingAttachment(pendingAttachments[index])
            reportAttachmentProblem("“\(name)”读不出来，没有加进来。")
            return
        }
        var attachment = pendingAttachments[index]
        if attachment.mimeType != fitted.mimeType {
            let stem = (attachment.filename as NSString).deletingPathExtension
            attachment.filename = (stem.isEmpty ? "photo" : stem) + "." + fitted.fileExtension
        }
        attachment.mimeType = fitted.mimeType
        attachment.byteCount = fitted.data.count
        attachment.base64Data = fitted.data.base64EncodedString()
        pendingAttachments[index] = attachment
        pendingAttachmentParsingStates.removeValue(forKey: attachmentID)
    }

    /// 换了服务商（比如换到百炼，单张图上限变成 2MB）以后，把已经加进来、超了新上限的图再压一遍。
    func refitPendingImagesIfNeeded() {
        let limit = AttachmentLimits.limits(
            for: currentConversationConfiguration.providerCompatibleConfiguration
        ).imageBytes
        for attachment in pendingAttachments
        where attachment.kind == .image
            && attachment.byteCount > limit
            && pendingImageFitTasks[attachment.id] == nil
            && pendingAttachmentParsingStates[attachment.id] == nil {
            guard let data = attachment.rawData else { continue }
            beginPendingImageFitting(attachmentID: attachment.id, data: data, limit: limit)
        }
        for (pdfID, images) in pendingAttachmentDerivedImages {
            let oversized = images.filter { $0.byteCount > limit && pendingImageFitTasks[$0.id] == nil }
            guard !oversized.isEmpty else { continue }
            for image in oversized {
                guard let data = image.rawData else { continue }
                pendingImageFitTasks[image.id] = Task.detached(priority: .userInitiated) { [weak self] in
                    let fitted = ChatImageFitter.fit(data, limit: limit)
                    guard !Task.isCancelled else { return }
                    await self?.finishPendingImageFitting(attachmentID: image.id, fitted: fitted)
                }
            }
            if case .ready = pendingAttachmentParsingStates[pdfID] {
                pendingAttachmentParsingStates[pdfID] = .compressing
            }
        }
    }

    /// 现在这些附件发出去有多大、哪些超了（第 79 条）。按添加顺序加，让总数超出的那个和它后面的都标。
    /// `includingDraft`：连输入框里的字一起算"模型读不读得完"——只在按发送时算，打字时不每次都数一遍。
    func attachmentLimitReport(includingDraft: Bool = false) -> AttachmentLimitReport {
        let configuration = currentConversationConfiguration.providerCompatibleConfiguration
        let limits = AttachmentLimits.limits(for: configuration)
        let reminderOff = selectedSessionBindingIndex.map { sessions[$0].attachmentLimitReminderOff } ?? false
        let window = configuration.knownContextWindowTokens
        let ratio = ContextTokenEstimator.ratio(for: configuration)
        let canSendDerivedImages = canTransmitPDFDerivedImages(for: configuration)
        var report = AttachmentLimitReport(limits: limits, reminderOff: reminderOff, windowTokens: window)
        var tokens = includingDraft ? ContextTokenEstimator.rawTokens(draftText) * ratio : 0
        if let window, tokens >= Double(window) {
            report.draftAloneTooLong = true
        }
        var overBudget = false
        var tooLong = false
        // 放进对话文件夹的只发一句话（第 83 条），不算。
        for attachment in pendingAttachments where !attachment.isInConversationFolder {
            switch pendingAttachmentParsingStates[attachment.id] {
            case .parsing, .compressing, .copying, .failed:
                continue
            case .ready, .none:
                break
            }
            var bytes = 0
            var attachmentTokens = 0.0
            var characters: Int?
            if let stats = pendingAttachmentTextStats[attachment.id] {
                bytes = stats.utf8Bytes
                attachmentTokens = stats.rawTokens * ratio
                characters = stats.characters
                if attachment.isPDFAttachment, canSendDerivedImages {
                    let derived = pendingAttachmentDerivedImages[attachment.id] ?? []
                    bytes += derived.reduce(0) { $0 + AttachmentLimits.base64Length(ofByteCount: $1.byteCount) }
                    attachmentTokens += Double(derived.count * AttachmentLimits.estimatedTokensPerImage)
                }
            } else if attachment.kind == .image {
                bytes = AttachmentLimits.base64Length(ofByteCount: attachment.byteCount)
                attachmentTokens = Double(AttachmentLimits.estimatedTokensPerImage)
            } else if configuration.sendsRawFileAttachments {
                bytes = AttachmentLimits.base64Length(ofByteCount: attachment.byteCount)
            }
            report.totalBytes += bytes
            tokens += attachmentTokens
            if report.totalBytes > limits.totalBytes, limits.isDashScope || !reminderOff {
                overBudget = true
            }
            if let window, !report.draftAloneTooLong, tokens >= Double(window) {
                tooLong = true
            }
            report.items.append(
                AttachmentLimitReport.Item(
                    id: attachment.id,
                    name: attachment.displayName,
                    isImage: attachment.kind == .image,
                    sentBytes: bytes,
                    characters: characters,
                    issue: tooLong ? .tooLong : (overBudget ? .overBudget : nil)
                )
            )
        }
        report.messageTokens = Int(tokens.rounded(.up))
        return report
    }

    /// 弹出附件上限详情页。`issue` 为空：取最要紧的那种（"太长"优先，它不能执意发送）。
    func showAttachmentLimitDetails(for issue: AttachmentLimitIssue? = nil) {
        presentAttachmentLimitSheet(report: attachmentLimitReport(), issue: issue)
    }

    private func presentAttachmentLimitSheet(report: AttachmentLimitReport, issue: AttachmentLimitIssue?) {
        guard let resolved = issue ?? report.firstIssue else { return }
        let configuration = currentConversationConfiguration.providerCompatibleConfiguration
        attachmentLimitSheet = AttachmentLimitSheetContent(
            issue: resolved,
            report: report,
            providerName: configuration.name,
            modelName: configuration.model,
            agentAvailable: !attachmentsGoToFolder && configuration.protocolMode.supportsLocalTools
        )
    }

    /// 执意发送：只去掉叹号，不马上发，用户再按发送才发；这个对话以后不再提醒（用户："选择执意后 本次对话不在询问"）。
    func sendAttachmentsAnyway() {
        attachmentLimitSheet = nil
        guard let index = selectedSessionBindingIndex,
              !AttachmentLimits.limits(for: currentConversationConfiguration.providerCompatibleConfiguration).isDashScope else {
            return
        }
        sessions[index].attachmentLimitReminderOff = true
        touchSession(&sessions[index])
        persist()
    }

    private func detectedImageMIMEType(in data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let typeIdentifier = CGImageSourceGetType(source),
              let type = UTType(typeIdentifier as String),
              type.conforms(to: .image) else {
            return nil
        }
        return type.preferredMIMEType
    }

    private var imageAttachmentUnavailableMessage: String {
        // 第 111 条：高级设置里图片不是"自动探测"时，说清是哪里设的。
        switch settings.imageInputProbeMode {
        case .omitted:
            return "高级设置里“图片”选了“不传入”，图片不会发给模型。请移除图片，或在高级设置里改。"
        case .manual:
            return "对话设置里选了这个模型不支持图片。请移除图片，或在对话设置的“图片输入”里改。"
        case .forced:
            return ""
        case .automatic:
            // 第 173 条：对话设置里给这个模型选了"不发"。
            if featureCapability(for: currentConversationConfiguration).imageInput == .unsupported,
               manualImageInput(for: currentConversationConfiguration) == false {
                return "对话设置里给这个模型选了“不发”图片。请移除图片，或在对话设置的“图片输入”里改。"
            }
        }
        switch featureCapability(for: currentConversationConfiguration).imageInput {
        case .unsupported:
            return "当前模型不支持图片输入，请移除图片或切换模型。"
        case .unknown:
            return "当前模型尚未检测图片输入能力，请切换模型或重新探测能力。"
        case .failed:
            return "图片输入能力检测失败，请重新探测或切换模型。"
        case .accepted:
            return "当前模型尚未确认支持图片输入，请切换模型或重新探测能力。"
        case .supported:
            return ""
        }
    }

    /// PDF bytes never leave the device. A derived visual is sent only when
    /// both the selected request format and the confirmed model capability can
    /// carry ordinary image input. Otherwise the request keeps the extracted
    /// text and includes an explicit local-only visual note.
    private func canTransmitPDFDerivedImages(for configuration: APIConfiguration) -> Bool {
        configuration.protocolMode.supportsChatAttachments
            && featureCapability(for: configuration).imageInput == .supported
    }

    func removePendingAttachment(_ attachment: ChatAttachment) {
        pendingImageOriginals.removeValue(forKey: attachment.id)
        pendingFolderCopyTasks.removeValue(forKey: attachment.id)?.cancel()
        pendingFolderPlacements.removeValue(forKey: attachment.id)
        if let staged = pendingFolderStagedFiles.removeValue(forKey: attachment.id) {
            ConversationFiles.removeStaged(staged.url)
        }
        pendingAttachmentParsingTasks.removeValue(forKey: attachment.id)?.cancel()
        pendingImageFitTasks.removeValue(forKey: attachment.id)?.cancel()
        for image in pendingAttachmentDerivedImages[attachment.id] ?? [] {
            pendingImageFitTasks.removeValue(forKey: image.id)?.cancel()
        }
        pendingAttachmentTextStats.removeValue(forKey: attachment.id)
        pendingAttachmentParsingGenerations.removeValue(forKey: attachment.id)
        pendingAttachmentParsingStates.removeValue(forKey: attachment.id)
        pendingAttachmentExtractedText.removeValue(forKey: attachment.id)
        pendingAttachmentDerivedImages.removeValue(forKey: attachment.id)
        pendingAttachmentRepresentationNotes.removeValue(forKey: attachment.id)
        pendingAttachments.removeAll { $0.id == attachment.id }
    }

    var hasPendingAttachmentParsingBlockers: Bool {
        pendingAttachments.contains { attachment in
            pendingAttachmentParsingStates[attachment.id]?.blocksSending == true
        }
    }

    func pendingAttachmentParsingState(
        for attachment: ChatAttachment
    ) -> PendingAttachmentParsingState? {
        pendingAttachmentParsingStates[attachment.id]
    }

    private var pendingAttachmentParsingBlockerMessage: String {
        for attachment in pendingAttachments {
            switch pendingAttachmentParsingStates[attachment.id] {
            case .parsing:
                return "“\(attachment.displayName)”仍在解析，请稍候。"
            case .compressing:
                return "“\(attachment.displayName)”还在压缩，请稍候。"
            case .copying:
                return "“\(attachment.displayName)”还在放进文件夹，请稍候。"
            case let .failed(message):
                return message
            case .ready, .none:
                continue
            }
        }
        return "附件尚未解析完成。"
    }

    private func beginPendingAttachmentParsing(
        attachment: ChatAttachment,
        data: Data,
        textSettings: TextEncodingSettings
    ) {
        let attachmentID = attachment.id
        let generation = UUID()
        pendingAttachmentParsingTasks.removeValue(forKey: attachmentID)?.cancel()
        pendingAttachmentParsingGenerations[attachmentID] = generation
        pendingAttachmentParsingStates[attachmentID] = .parsing
        pendingAttachmentExtractedText.removeValue(forKey: attachmentID)
        pendingAttachmentDerivedImages.removeValue(forKey: attachmentID)
        pendingAttachmentRepresentationNotes.removeValue(forKey: attachmentID)

        let task = Task.detached(priority: .userInitiated) { [weak self] in
            let outcome: PendingAttachmentParseOutcome
            if attachment.isPlainTextAttachment {
                outcome = .text(
                    TextAttachmentDecoder.decode(
                        data: data,
                        settings: textSettings
                    ),
                    manuallyRequestedEncoding: textSettings.mode == .manual
                        ? textSettings.manualEncoding
                        : nil
                )
            } else if attachment.isPDFAttachment {
                outcome = .pdf(PDFDocumentExtractor.extract(data: data))
            } else {
                outcome = .document(attachment.textFallback)
            }

            let textStats = outcome.textStats
            guard !Task.isCancelled else { return }
            await self?.finishPendingAttachmentParsing(
                attachmentID: attachmentID,
                generation: generation,
                outcome: outcome,
                textStats: textStats
            )
        }
        pendingAttachmentParsingTasks[attachmentID] = task
    }

    private func finishPendingAttachmentParsing(
        attachmentID: UUID,
        generation: UUID,
        outcome: PendingAttachmentParseOutcome,
        textStats: PendingAttachmentTextStats?
    ) {
        guard pendingAttachmentParsingGenerations[attachmentID] == generation,
              let attachmentIndex = pendingAttachments.firstIndex(where: { $0.id == attachmentID }) else {
            return
        }
        pendingAttachmentParsingTasks.removeValue(forKey: attachmentID)
        pendingAttachmentParsingGenerations.removeValue(forKey: attachmentID)
        pendingAttachmentTextStats[attachmentID] = textStats

        switch outcome {
        case let .text(result, manuallyRequestedEncoding):
            switch result {
            case let .decoded(decoded):
                pendingAttachments[attachmentIndex].textEncoding = decoded.encoding
                pendingAttachmentExtractedText[attachmentID] = decoded.text
                pendingAttachmentParsingStates[attachmentID] = .ready(decoded.encoding)
            case .failed:
                let filename = pendingAttachments[attachmentIndex].displayName
                let message = manuallyRequestedEncoding.map {
                    "无法按 \($0.title) 解析“\(filename)”。"
                } ?? "无法自动解析“\(filename)”。"
                pendingAttachmentParsingStates[attachmentID] = .failed(message)
            }
        case let .pdf(result):
            guard let result else {
                let filename = pendingAttachments[attachmentIndex].displayName
                pendingAttachmentParsingStates[attachmentID] = .failed(
                    "无法解析“\(filename)”：PDF 文件可能已损坏、被截断，或没有可读取的页面。"
                )
                return
            }
            if let text = result.text,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pendingAttachmentExtractedText[attachmentID] = text
            }
            pendingAttachments[attachmentIndex].localPDFMarkdownPages = result.pages.map(\.markdown)
            let source = pendingAttachments[attachmentIndex]
            let derivedImages = result.visuals.compactMap { visual -> ChatAttachment? in
                guard !visual.data.isEmpty,
                      visual.data.count <= ChatAttachment.maxImageByteCount else {
                    return nil
                }
                return ChatAttachment(
                    kind: .image,
                    filename: "\(source.displayName) · 第 \(visual.pageNumber) 页视觉 \(visual.sequence)",
                    mimeType: visual.mimeType,
                    byteCount: visual.data.count,
                    base64Data: visual.data.base64EncodedString(),
                    derivedFromAttachmentID: source.id,
                    sourcePDFPageNumber: visual.pageNumber,
                    sourcePDFSequence: visual.sequence
                )
            }
            if !derivedImages.isEmpty {
                pendingAttachmentDerivedImages[attachmentID] = derivedImages
            }
            var representationNotes = result.warnings
            if !result.hasTextLayer {
                representationNotes.insert("未检测到 PDF 文字层；本地仅保留可提取的页面视觉内容。", at: 0)
            }
            if result.visuals.isEmpty && !result.hasTextLayer {
                representationNotes.append("没有成功生成可发送的页面视觉图片。")
            }
            if !representationNotes.isEmpty {
                let joinedNotes = representationNotes.joined(separator: "；")
                pendingAttachmentRepresentationNotes[attachmentID] = joinedNotes
                pendingAttachments[attachmentIndex].representationNotes = joinedNotes
            } else {
                pendingAttachments[attachmentIndex].representationNotes = nil
            }
            pendingAttachmentParsingStates[attachmentID] = .ready(nil)
            refitPendingImagesIfNeeded()

        case let .document(text):
            if let text,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pendingAttachmentExtractedText[attachmentID] = text
            }
            pendingAttachmentParsingStates[attachmentID] = .ready(nil)
        }
    }

    func clearAttachmentError() {
        attachmentErrorMessage = nil
    }

    func message(id: UUID) -> ChatMessage? {
        guard let location = messageLocation(id: id) else {
            return nil
        }
        return sessions[location.sessionIndex].messages[location.messageIndex]
    }

    func retryAssistantMessage(_ message: ChatMessage) {
        retryAssistantMessage(id: message.id)
    }

    func retryMessage(_ message: ChatMessage) {
        switch message.role {
        case .assistant:
            // AI 气泡下的重试（2026-10-04 用户定）：调过工具、工具全都成功时，只重写最后一批工具后面的回答，
            // 存成新版本；没调过工具、有工具失败、或档案里没有完整的工具记录时，整轮重来。
            // 用户气泡下的重试一律整轮重来（`retryUserMessage`）。
            if !retryAssistantAfterLastToolBatch(id: message.id) {
                regenerateWholeTurn(assistantID: message.id)
            }
        case .user:
            if let location = messageLocation(id: message.id),
               let assistantIndex = nextAssistantMessageIndex(
                sessionIndex: location.sessionIndex,
                after: location.messageIndex
               ) {
                regenerateWholeTurn(assistantID: sessions[location.sessionIndex].messages[assistantIndex].id)
            } else {
                retryUserMessage(id: message.id)
            }
        case .system:
            break
        }
    }

    func canRetryInterruptedTools(for message: ChatMessage) -> Bool {
        guard isConversationDatabaseReady else { return false }
        guard let recovery = interruptedToolRecovery(for: message) else {
            return false
        }
        return recovery.canRetry && recovery.canAct
    }

    func interruptedToolRecovery(for message: ChatMessage) -> InterruptedToolRecovery? {
        guard message.role == .assistant,
              interruptedToolAssistantIDs.contains(message.id),
              let checkpoint = interruptedToolCheckpoints[message.id],
              interruptedToolCheckpointMatchesActiveBranch(checkpoint) else {
            return nil
        }
        // 工具都已有结果时，被打断的只是之后的回答：没有可重试的工具，只能重新回答工具之后的部分。
        let toolsFinished = checkpoint.nextIndex >= checkpoint.toolCalls.count
        return InterruptedToolRecovery(
            id: checkpoint.generationID,
            assistantMessageID: message.id,
            toolCallIDs: Set(checkpoint.toolCalls.map(\.id)),
            canRetry: !toolsFinished,
            isRetrying: interruptedToolActionIDs.contains(message.id),
            canAct: !isSending(sessionID: checkpoint.sessionID)
                && !interruptedToolActionIDs.contains(message.id),
            toolsFinished: toolsFinished
        )
    }

    @discardableResult
    func retryInterruptedTools(for message: ChatMessage) -> Bool {
        guard canRetryInterruptedTools(for: message) else { return false }
        return startInterruptedToolRecovery(for: message, mode: .retry)
    }

    @discardableResult
    func continueAfterInterruptedTools(for message: ChatMessage) -> Bool {
        guard isConversationDatabaseReady,
              interruptedToolRecovery(for: message)?.canAct == true else { return false }
        return startInterruptedToolRecovery(for: message, mode: .continueConversation)
    }

    private func updateInterruptedToolText(
        messageID: UUID,
        checkpoint: ConversationDatabase.DurableToolBatchCheckpoint,
        text: String
    ) {
        guard let location = messageLocation(id: messageID) else { return }
        var session = sessions[location.sessionIndex]
        var message = session.messages[location.messageIndex]
        let recoverableCallIDs = Set(
            checkpoint.toolCalls.dropFirst(checkpoint.nextIndex).map(\.id)
        )
        for index in message.processSegments.indices where
            message.processSegments[index].kind == .toolActivity &&
            (message.processSegments[index].status == .failed
                || message.processSegments[index].status == .notExecuted) &&
            message.processSegments[index].toolCallID.map(recoverableCallIDs.contains) == true {
            message.processSegments[index].text = message.processSegments[index].status == .notExecuted
                ? "工具调用未执行"
                : text
        }
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        touchSession(&session)
        sessions[location.sessionIndex] = session
        scheduleOrdinarySessionSave(id: session.id)
    }

    private func interruptedToolCheckpointMatchesActiveBranch(
        _ checkpoint: ConversationDatabase.DurableToolBatchCheckpoint
    ) -> Bool {
        guard let session = sessions.first(where: { $0.id == checkpoint.sessionID }),
              let message = session.messages.first(where: { $0.id == checkpoint.assistantID }),
              message.role == .assistant,
              message.activeAssistantVariantID == checkpoint.assistantVariantID else {
            return false
        }
        return generationBranchFingerprint(in: session, assistantID: checkpoint.assistantID)
            == checkpoint.branchFingerprint
    }

    private func generationBranchFingerprint(
        in session: ChatSession,
        assistantID: UUID
    ) -> String? {
        guard let assistantIndex = session.messages.firstIndex(where: { $0.id == assistantID }) else {
            return nil
        }
        guard assistantIndex > 0 else { return "v1:root" }
        return session.toolInteractionBranchFingerprint(
            through: session.messages[assistantIndex - 1].id
        )
    }

    private func startInterruptedToolRecovery(
        for message: ChatMessage,
        mode: InterruptedToolActionMode
    ) -> Bool {
        guard let checkpoint = interruptedToolCheckpoints[message.id],
              !isSendingOrCompacting(sessionID: checkpoint.sessionID),
              interruptedToolCheckpointMatchesActiveBranch(checkpoint),
              interruptedToolActionIDs.insert(message.id).inserted else {
            return false
        }

        guard let sendID = registerSendOperation(
            sessionID: checkpoint.sessionID,
            assistantID: checkpoint.assistantID,
            interruptedToolRecoveryGenerationID: checkpoint.generationID
        ) else {
            interruptedToolActionIDs.remove(message.id)
            return false
        }
        updateInterruptedToolText(
            messageID: message.id,
            checkpoint: checkpoint,
            text: mode == .retry ? "正在重新执行……" : "正在继续对话……"
        )

        let task = Task { [weak self] in
            guard let self else { return }
            beginSendBackgroundTask(for: checkpoint.sessionID, sendID: sendID)
            var didClaim = false
            do {
                guard let claimed = await persistence.claimInterruptedToolRecoveryAsync(
                    generationID: checkpoint.generationID,
                    sessionID: checkpoint.sessionID,
                    assistantID: checkpoint.assistantID,
                    assistantVariantID: checkpoint.assistantVariantID,
                    branchFingerprint: checkpoint.branchFingerprint,
                    mode: mode == .retry ? .retry : .continueConversation
                ) else {
                    throw APIError.unsupportedFeature("工具恢复记录已失效，请重新发起本次请求。")
                }
                didClaim = true
                try checkSendCancellation(sendID)
                try await performInterruptedToolRecovery(
                    claimed,
                    mode: mode,
                    sendID: sendID
                )
                didClaim = false
                interruptedToolCheckpoints.removeValue(forKey: checkpoint.assistantID)
                interruptedToolAssistantIDs.remove(checkpoint.assistantID)
            } catch _ where activeToolBatchCheckpoints[checkpoint.assistantID] != nil {
                // 第 139 条（2026-10-31 真机："报错了 提示未能安全释放"）：恢复后模型又调了一批工具，
                // 库里的恢复记录已经换成这一批（`registerToolBatchCheckpoint` 覆盖、状态回到可恢复），原来那批放不回去了。
                // 照普通回答停在工具这一步处理：存成中断，卡片换成这一批。
                markRunningToolRecoveryPending(assistantID: checkpoint.assistantID)
                if let batch = activeToolBatchCheckpoints[checkpoint.assistantID],
                   finalizingInterruptedToolRecoveryIDs.insert(checkpoint.assistantID).inserted {
                    await finishRunningToolRecovery(
                        checkpoint: batch,
                        assistantID: checkpoint.assistantID,
                        sessionID: checkpoint.sessionID
                    )
                }
            } catch {
                var recoveryError = error
                if didClaim {
                    let didRelease = await Task { @MainActor [weak self] in
                        guard let self else { return false }
                        return await self.persistence.releaseInterruptedToolRecoveryAsync(
                            generationID: checkpoint.generationID
                        )
                    }.value
                    if !didRelease {
                        interruptedToolCheckpoints.removeValue(forKey: checkpoint.assistantID)
                        interruptedToolAssistantIDs.remove(checkpoint.assistantID)
                        recoveryError = APIError.unsupportedFeature(
                            "工具恢复状态未能安全释放，请重启 App 后再试。"
                        )
                    }
                }
                restoreInterruptedToolUI(
                    assistantID: checkpoint.assistantID,
                    checkpoint: checkpoint,
                    error: recoveryError
                )
            }

            generationPersistenceStates.removeValue(forKey: checkpoint.assistantID)
            streamingPersistenceSnapshots.removeValue(forKey: checkpoint.assistantID)
            interruptedToolActionIDs.remove(checkpoint.assistantID)
            // 和正式发送收尾一样清掉（第 139 条：原来留着，下次恢复再调工具时被当成"点过停止"，自己停下）。
            if activeSendIDs[checkpoint.sessionID] == nil || activeSendIDs[checkpoint.sessionID] == sendID {
                pendingInterruptedToolCancellationIDs.remove(checkpoint.assistantID)
                activeToolBatchCheckpoints.removeValue(forKey: checkpoint.assistantID)
            }
            finishSendOperation(sessionID: checkpoint.sessionID, sendID: sendID)
        }
        setSendTask(task, sessionID: checkpoint.sessionID, sendID: sendID)
        return true
    }

    private func performInterruptedToolRecovery(
        _ checkpoint: ConversationDatabase.DurableToolBatchCheckpoint,
        mode: InterruptedToolActionMode,
        sendID: UUID
    ) async throws {
        guard let location = messageLocation(id: checkpoint.assistantID),
              sessions[location.sessionIndex].id == checkpoint.sessionID,
              let userIndex = previousUserMessageIndex(
                sessionIndex: location.sessionIndex,
                before: location.messageIndex
              ) else {
            throw APIError.cancelled
        }

        let liveSession = sessions[location.sessionIndex]
        let userMessage = liveSession.messages[userIndex]
        let configuration = effectiveConfiguration(for: liveSession).providerCompatibleConfiguration
        guard canUseConfiguration(configuration, in: liveSession),
              !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw APIError.unsupportedFeature("当前对话使用的模型配置不可用。")
        }
        let apiKeySnapshot = apiKey(for: configuration)
        guard !apiKeySnapshot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw APIError.missingAPIKey
        }

        var request = transmissionRequest(
            for: ChatRequest(prompt: userMessage.text, attachments: userMessage.attachments),
            configuration: configuration
        )
        request.prompt = ChatSession.appendingImageReferences(
            to: request.prompt,
            attachments: request.attachments,
            ledger: liveSession.referenceLedger
        )
        request.parameterPlan = resolveParameterPlan(for: configuration)
        request.toolAssistantText = checkpoint.assistantText
        request.toolAssistantReasoningText = checkpoint.assistantReasoningText
        request.toolCalls = checkpoint.toolCalls
        // 被打断那一批之前的几批也带上（第 54 条）。那一批自己的过程行可能已经有了几条，去掉。
        var archivedRounds = liveSession.archivedToolRounds(for: liveSession.messages[location.messageIndex])
        if let last = archivedRounds.last,
           Set(last.callIDs).isSubset(of: Set(checkpoint.toolCalls.map(\.id))) {
            archivedRounds.removeLast()
        }
        request.previousToolRounds = archivedRounds.map(\.toolRound)

        var sessionSnapshot = liveSession
        sessionSnapshot.messages = Array(liveSession.messages.prefix(upTo: userIndex))
        normalizeContextStateForSnapshot(&sessionSnapshot)
        let persistentMemoryEnabled = longTermMemoryEnabled(in: liveSession)
        // 第 104 条：接着被打断的那一轮写，记忆和那条用户消息后面的说明都和当时一样。
        let memoryContext = persistentMemoryEnabled
            ? prepareMemoryContext(
                sessionID: liveSession.id,
                compactStateID: sessionSnapshot.activeCompactState?.id,
                userMessageID: userMessage.id,
                currentMemory: (try? memoryStore.load()) ?? ""
            )
            : (snapshot: "", mark: nil)
        if let mark = memoryContext.mark {
            request.prompt = ChatSession.appendingMemoryChangeMark(mark, to: request.prompt)
        }
        let isToolCompatible = configuration.protocolMode.supportsLocalTools
        let toolHistoryEnabled = shouldOfferToolHistoryLookup(
            session: liveSession,
            isToolCompatibleProtocol: isToolCompatible,
            otherToolsOffered: persistentMemoryEnabled || liveSession.conversationSettings?.advancedToolsEnabled == true
        )
        let readImageEnabled = shouldOfferReadImage(
            session: liveSession,
            configuration: configuration
        )
        var modelContext = modelContextBuilder.build(
            request: request,
            session: sessionSnapshot,
            configuration: configuration,
            apiKey: apiKeySnapshot,
            memoryText: memoryContext.snapshot,
            memoryEnabled: persistentMemoryEnabled,
            toolsEnabled: persistentMemoryEnabled && isToolCompatible,
            advancedToolsEnabled: isToolCompatible && liveSession.conversationSettings?.advancedToolsEnabled == true,
            loadedSkills: liveSession.loadedSkills(currentAssistantID: checkpoint.assistantID),
            retrievalEnabled: sessionSnapshot.activeCompactState != nil,
            toolHistoryEnabled: toolHistoryEnabled,
            readImageEnabled: readImageEnabled,
            canSendPDFDerivedImages: canTransmitPDFDerivedImages(for: configuration)
        )
        if let checkpointChain = checkpoint.responsesContextChain,
           let expectedSource = ResponsesContextSource.make(
            configuration: configuration,
            apiKey: apiKeySnapshot
           ),
           checkpointChain.source == expectedSource,
           checkpointChain.sessionID == liveSession.id {
            modelContext.useResponsesContextChain(
                liveSession.makeResponsesContextChain(
                    responseID: checkpointChain.responseID,
                    configuration: configuration,
                    apiKey: apiKeySnapshot
                )
            )
        }

        let branchLease = try makeToolLoopBranchLease(
            sessionID: checkpoint.sessionID,
            userMessageID: userMessage.id,
            assistantMessageID: checkpoint.assistantID
        )
        let responsesContextWriteLease = makeResponsesContextWriteLease(
            generationStartSession: liveSession,
            requestSessionSnapshot: sessionSnapshot,
            userMessageID: userMessage.id,
            assistantMessageID: checkpoint.assistantID,
            sendID: sendID
        )
        generationPersistenceStates[checkpoint.assistantID] = GenerationPersistenceState(
            generationID: checkpoint.generationID,
            persistedText: "",
            persistedReasoningText: "",
            nextTextSequence: 0,
            nextReasoningSequence: 0
        )
        request.toolResults = try await executeInterruptedToolBatch(
            checkpoint: checkpoint,
            request: request,
            initialContext: modelContext,
            lease: branchLease,
            userMessageID: userMessage.id,
            shouldRetryRemainingTools: mode == .retry,
            sendID: sendID
        )
        modelContext.currentRequest = request
        try checkSendCancellation(sendID)

        // 接着前面几轮的思考往下写：有分轮记录时只保留到最后一批工具为止，
        // 被打断的那一轮写了一半的思考换成新写的；老记录保持原来的整段。
        let existingReasoning = message(id: checkpoint.assistantID).map(Self.reasoningThroughLastToolBatch) ?? ""
        // 被打断的是最后记下的那一轮，接着写的是下一轮（第 66 条）。
        let recoveredRound = message(id: checkpoint.assistantID)?.processSegments.compactMap(\.batchIndex).max() ?? 0
        let result = try await sendWithMemoryTools(
            request: request,
            sessionSnapshot: sessionSnapshot,
            configurationSnapshot: configuration,
            apiKeySnapshot: apiKeySnapshot,
            modelContext: modelContext,
            fallbackModelContext: modelContext,
            memoryToolsEnabled: persistentMemoryEnabled,
            advancedToolsEnabled: isToolCompatible && liveSession.conversationSettings?.advancedToolsEnabled == true,
            toolHistoryEnabled: toolHistoryEnabled,
            userMessageID: userMessage.id,
            assistantID: checkpoint.assistantID,
            sendID: sendID,
            initialReasoningText: existingReasoning,
            initialRound: recoveredRound
        )
        try checkSendCancellation(sendID)
        var finalResult = result
        if !existingReasoning.isEmpty,
           !finalResult.reasoningText.hasPrefix(existingReasoning) {
            finalResult.reasoningText = existingReasoning + finalResult.reasoningText
        }
        updateAssistantResult(id: checkpoint.assistantID, result: finalResult)
        try await finishRecoveredAssistantMessage(
            checkpoint: checkpoint,
            result: finalResult,
            configurationSnapshot: configuration,
            apiKeySnapshot: apiKeySnapshot,
            responsesContextWriteLease: responsesContextWriteLease,
            sendID: sendID
        )
    }

    /// 思考里属于各批工具之前的那部分（到最后一个分轮记号为止）；没有分轮记号的老记录返回整段。
    static func reasoningThroughLastToolBatch(_ message: ChatMessage) -> String {
        guard let boundary = message.processSegments.compactMap(\.reasoningBoundary).max() else {
            return message.reasoningText
        }
        return ReasoningRounds.prefix(of: message.reasoningText, utf16Count: boundary)
    }

    private func executeInterruptedToolBatch(
        checkpoint: ConversationDatabase.DurableToolBatchCheckpoint,
        request: ChatRequest,
        initialContext: ModelContext,
        lease: ToolLoopBranchLease,
        userMessageID: UUID,
        shouldRetryRemainingTools: Bool,
        sendID: UUID
    ) async throws -> [ToolResult] {
        var toolResults = checkpoint.completedResults
        // A committed failure in the completed prefix must keep the original
        // batch stopped after a kill. Continuation mode replays the terminal
        // suffix prepared by SQLite, so only retry mode needs this execution
        // gate.
        var shouldStopToolBatch = shouldRetryRemainingTools
            && toolResultsRequireCorrection(checkpoint.completedResults)

        for (callIndex, toolCall) in checkpoint.toolCalls.enumerated()
            .dropFirst(checkpoint.nextIndex) {
            try checkSendCancellation(sendID)
            let liveSession = try refreshedToolLoopSession(lease: lease, sendID: sendID)
            let resumeToolHistoryEnabled = shouldOfferToolHistoryLookup(
                session: liveSession,
                isToolCompatibleProtocol: effectiveConfiguration(for: liveSession).protocolMode.supportsLocalTools,
                otherToolsOffered: longTermMemoryEnabled(in: liveSession) || liveSession.conversationSettings?.advancedToolsEnabled == true
            )
            let currentContext = try toolLoopToolContext(
                liveSession: liveSession,
                configuration: effectiveConfiguration(for: liveSession).providerCompatibleConfiguration,
                initialContext: initialContext,
                userMessageID: userMessageID,
                assistantMessageID: checkpoint.assistantID
            )
            let configuration = effectiveConfiguration(for: liveSession).providerCompatibleConfiguration
            let allowedToolNames = Set(
                memoryTools(
                    for: currentContext,
                    configuration: configuration,
                    memoryToolsEnabled: longTermMemoryEnabled(in: liveSession),
                    advancedToolsEnabled: configuration.protocolMode.supportsLocalTools
                        && liveSession.conversationSettings?.advancedToolsEnabled == true,
                    toolHistoryEnabled: resumeToolHistoryEnabled
                ).map(\.name)
            )
            let startDecision: ConversationDatabase.ToolStartDecision
            let exceedsToolCallRequestLimit = callIndex >= Self.maxToolCallsPerModelRequest
            if exceedsToolCallRequestLimit && !shouldRetryRemainingTools {
                // Continue mode has already made every remaining row terminal.
                // Replay that durable state without ever reopening execution.
                startDecision = await persistence.recordToolStartedAsync(
                    generationID: checkpoint.generationID,
                    callID: toolCall.id,
                    name: toolCall.name,
                    arguments: toolCall.storedArgumentsJSON
                )
            } else if exceedsToolCallRequestLimit || shouldStopToolBatch {
                startDecision = .rejected
            } else {
                startDecision = await persistence.recordToolStartedAsync(
                    generationID: checkpoint.generationID,
                    callID: toolCall.id,
                    name: toolCall.name,
                    arguments: toolCall.storedArgumentsJSON
                )
            }

            if case .execute = startDecision {
                appendToolProcessSegments(id: checkpoint.assistantID, toolCalls: [toolCall])
                await Task.yield()
            }

            let rawResult: ToolResult
            let interactionStatus: ToolInteractionStatus?
            var databaseStatus: String
            var didExecuteTool = false
            var didReplayTerminal = false
            switch startDecision {
            case .execute:
                didExecuteTool = true
                if try await toolPermissionGranted(
                    for: toolCall, sessionID: liveSession.id, assistantID: checkpoint.assistantID, sendID: sendID,
                    allowedToolNames: allowedToolNames
                ) {
                    prepareBrowserCall(toolCall, sessionID: liveSession.id, assistantID: checkpoint.assistantID, allowedToolNames: allowedToolNames)
                    // 询问卡上点"其他"写的话附到结果里（浏览器危险动作、数字地址那些询问在工具里面问）。
                    rawResult = attachingUserNote(await toolExecutor.execute(
                        toolCall,
                        session: liveSession,
                        allowedToolNames: allowedToolNames,
                        memoryNotes: toolCall.name == ToolDefinition.retrieveToolHistory.name
                            ? memoryChangeNotes(for: liveSession)
                            : [:],
                        otherSessions: ToolDefinition.conversationSearchToolNames.contains(toolCall.name)
                            || ToolDefinition.fileToolNames.contains(toolCall.name) ? sessions : [],
                        otherFoldersAllowed: settings.allConversationFilesAccessible,
                        canSeeToolImages: canSeeToolImages(configuration),
                        fullToolOutput: Self.fullToolOutputLookup
                    ))
                } else {
                    rawResult = permissionDeniedResult(toolCall)
                }
                interactionStatus = nil
                databaseStatus = decodedToolResult(rawResult.content)?["ok"] as? Bool == false
                    ? ConversationDatabase.ToolCallStatus.failed
                    : ConversationDatabase.ToolCallStatus.finished
            case .rejected:
                rawResult = exceedsToolCallRequestLimit
                    ? toolCallRequestLimitResult(toolCall)
                    : toolPersistenceFailureResult(
                        toolCall,
                        errorCode: shouldRetryRemainingTools && shouldStopToolBatch
                            ? "previous_tool_failed"
                            : "interrupted_tool_not_retried",
                        message: shouldRetryRemainingTools && shouldStopToolBatch
                            ? "前序工具未完成，本次工具没有执行。"
                            : "用户选择继续对话，本次工具没有重新执行。"
                    )
                interactionStatus = .notExecuted
                databaseStatus = ConversationDatabase.ToolCallStatus.notExecuted
            case .alreadyFinished(_, _), .alreadyRunning:
                if case .alreadyFinished(let storedStatus, let storedResult) = startDecision {
                    didReplayTerminal = true
                    interactionStatus = toolInteractionStatus(
                        forDatabaseStatus: storedStatus
                    )
                    rawResult = exceedsToolCallRequestLimit
                        ? toolCallRequestLimitResult(toolCall)
                        : replayedToolResult(
                            toolCall,
                            storedResult: storedResult,
                            storedStatus: storedStatus
                        )
                    databaseStatus = storedStatus
                } else {
                    interactionStatus = .failed
                    rawResult = toolPersistenceFailureResult(
                        toolCall,
                        errorCode: "tool_call_already_running",
                        message: "执行已中断，程序没有再次执行。"
                    )
                    databaseStatus = ConversationDatabase.ToolCallStatus.failed
                    shouldStopToolBatch = true
                }
            }

            if didExecuteTool {
                // Give a stop/background event a chance to invalidate this
                // execution before its result and side effects are committed.
                await Task.yield()
                try checkSendCancellation(sendID)
            }

            let archived = try await appendToolInteraction(
                toolCall: toolCall,
                toolResult: rawResult,
                lease: lease,
                userMessageID: userMessageID,
                assistantMessageID: checkpoint.assistantID,
                deferPersistence: true,
                statusOverride: interactionStatus,
                publish: false
            )
            var candidateSession = archived.session
            guard finishToolProcessSegment(
                in: &candidateSession,
                assistantID: checkpoint.assistantID,
                toolCall: toolCall,
                result: archived.result,
                statusOverride: interactionStatus.map(assistantProcessStatus)
            ) else {
                throw APIError.cancelled
            }
            try checkSendCancellation(sendID)
            committingToolResultAssistantIDs.insert(checkpoint.assistantID)
            let commit = await finishToolAndSessionWithRetry(
                generationID: checkpoint.generationID,
                callID: toolCall.id,
                status: databaseStatus,
                result: archived.result.content,
                session: candidateSession,
                memoryMutation: rawResult.pendingMemoryMutation,
                checkpointResult: archived.result,
                allowExistingTerminal: didReplayTerminal
            )
            committingToolResultAssistantIDs.remove(checkpoint.assistantID)
            guard commit.succeeded else {
                throw APIError.unsupportedFeature("工具调用结果未能完成保存，本次恢复已停止。")
            }
            if rawResult.pendingMemoryMutation != nil {
                reloadPersistentMemories()
            }
            let publishedCommittedSnapshot = publishCommittedToolSession(
                candidateSession,
                source: archived.sourceSession,
                assistantID: checkpoint.assistantID,
                toolCallID: toolCall.id
            )
            if publishedCommittedSnapshot, let durable = commit.persistedSession {
                reconcilePersistedSessionIfNeeded(
                    requested: candidateSession,
                    durable: durable
                )
                markPersistedSessionIfCurrent(durable)
            } else {
                scheduleOrdinarySessionSave(id: candidateSession.id)
            }
            toolResults.append(archived.result)
            // 用户在权限弹框里点"不允许"不算工具失败：这一批后面的调用照常逐个再问（第 52 条④）。
            if didExecuteTool,
               let decoded = decodedToolResult(rawResult.content),
               decoded["ok"] as? Bool == false,
               decoded["error_code"] as? String != "permission_denied" {
                shouldStopToolBatch = true
            }
            await Task.yield()
        }
        // 第 62 条：重试的结果写在那条回答的工具行里，顶部不再另外飘一条。
        return toolResults
    }

    private func finishRecoveredAssistantMessage(
        checkpoint: ConversationDatabase.DurableToolBatchCheckpoint,
        result: ClientResult,
        configurationSnapshot: APIConfiguration,
        apiKeySnapshot: String,
        responsesContextWriteLease: ResponsesContextWriteLease?,
        sendID: UUID
    ) async throws {
        guard let location = messageLocation(id: checkpoint.assistantID),
              sessions[location.sessionIndex].id == checkpoint.sessionID else {
            throw APIError.cancelled
        }
        guard terminalizingInterruptedToolRecoveryIDs.insert(checkpoint.assistantID).inserted else {
            throw APIError.cancelled
        }
        defer {
            terminalizingInterruptedToolRecoveryIDs.remove(checkpoint.assistantID)
        }
        var session = sessions[location.sessionIndex]
        var message = session.messages[location.messageIndex]
        liveContextTokens.removeValue(forKey: checkpoint.assistantID)
        message.isStreaming = false
        message.statusText = ""
        message.errorDescription = nil
        message.errorDetails = nil
        message.completedAt = Date()
        message.tokenCount = result.tokenCount
        message.inputTokenCount = result.inputTokenCount
        message.outputTokenCount = result.outputTokenCount
        message.contextTokenCount = result.contextTokenCount
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        session.responsesContextChain = result.responseID.flatMap {
            validatedNewResponsesContextChain(
                responseID: $0,
                session: session,
                configurationSnapshot: configurationSnapshot,
                apiKeySnapshot: apiKeySnapshot,
                writeLease: responsesContextWriteLease
            )
        }
        markFirstResponseCompletedSuccessfully(
            assistantID: checkpoint.assistantID,
            in: &session
        )
        touchSession(&session)
        sessions[location.sessionIndex] = session

        try checkSendCancellation(sendID)
        let didPersist = await persistence.finishGenerationAsync(
            checkpoint.generationID,
            session: session,
            status: ConversationDatabase.GenerationStatus.finished
        )
        // SQLite can commit the terminal transaction and still report a
        // transient observation failure. Verify the exact durable snapshot
        // before exposing a recovery error or releasing the checkpoint.
        let isDurablyFinished: Bool
        if didPersist {
            isDurablyFinished = true
        } else {
            isDurablyFinished = await terminalGenerationIsDurable(
                generationID: checkpoint.generationID,
                sessionID: checkpoint.sessionID,
                assistantID: checkpoint.assistantID,
                status: ConversationDatabase.GenerationStatus.finished
            )
        }
        guard isDurablyFinished else {
            throw APIError.unsupportedFeature("恢复后的回答未能完成保存。")
        }
        if let durable = await persistence.loadSessionAsync(id: session.id) {
            reconcilePersistedSessionIfNeeded(requested: session, durable: durable)
            markPersistedSessionIfCurrent(durable)
        }
    }

    private func restoreInterruptedToolUI(
        assistantID: UUID,
        checkpoint: ConversationDatabase.DurableToolBatchCheckpoint,
        error: Error
    ) {
        guard let location = messageLocation(id: assistantID) else { return }
        var session = sessions[location.sessionIndex]
        var message = session.messages[location.messageIndex]
        let now = Date()
        let recoverableCallIDs = Set(
            checkpoint.toolCalls.dropFirst(checkpoint.nextIndex).map(\.id)
        )
        for index in message.processSegments.indices
            where message.processSegments[index].kind == .toolActivity
                && message.processSegments[index].toolCallID.map(recoverableCallIDs.contains) == true
                && (message.processSegments[index].status == .running
                    || message.processSegments[index].status == .failed
                    || message.processSegments[index].status == .notExecuted) {
            switch message.processSegments[index].status {
            case .running:
                message.processSegments[index].status = .failed
                message.processSegments[index].text = "执行已中断"
                message.processSegments[index].completedAt = now
            case .failed:
                // A tool that returned ok:false already has an exact failure
                // reason. Only replace the temporary recovery progress text.
                if message.processSegments[index].text == "正在重新执行……"
                    || message.processSegments[index].text == "正在继续对话……" {
                    message.processSegments[index].text = "执行已中断"
                    message.processSegments[index].completedAt = now
                }
            case .notExecuted:
                message.processSegments[index].text = "工具调用未执行"
            default:
                break
            }
        }
        recordLiveContextTokens(into: &message)
        message.isStreaming = false
        message.statusText = ""
        message.errorDescription = "执行已中断。"
        message.errorDetails = APIError.sanitizedUserFacingDescription(
            (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        )
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        touchSession(&session, at: now)
        sessions[location.sessionIndex] = session
        scheduleOrdinarySessionSave(id: session.id)
    }

    private func markRunningToolRecoveryPending(assistantID: UUID) {
        guard let location = messageLocation(id: assistantID) else { return }
        var session = sessions[location.sessionIndex]
        var message = session.messages[location.messageIndex]
        failRunningToolProcessSegments(in: &message)
        recordLiveContextTokens(into: &message)
        message.isStreaming = false
        message.statusText = ""
        message.completedAt = Date()
        message.errorDescription = "执行已中断。"
        message.errorDetails = nil
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        touchSession(&session)
        sessions[location.sessionIndex] = session
    }

    private func finalizePendingToolCancellationIfNeeded(
        assistantID: UUID?,
        sessionID: UUID
    ) -> Bool {
        guard let assistantID,
              pendingInterruptedToolCancellationIDs.contains(assistantID),
              let checkpoint = activeToolBatchCheckpoints[assistantID] else {
            return false
        }
        // 恢复里又调的这一批（第 139 条）：恢复自己的任务停下后收尾，这里只负责停。
        if interruptedToolActionIDs.contains(assistantID) {
            return true
        }
        markRunningToolRecoveryPending(assistantID: assistantID)
        finalizeRunningToolRecovery(
            checkpoint: checkpoint,
            assistantID: assistantID,
            sessionID: sessionID
        )
        return true
    }

    private func finalizeRunningToolRecovery(
        checkpoint: ConversationDatabase.DurableToolBatchCheckpoint,
        assistantID: UUID,
        sessionID: UUID
    ) {
        guard finalizingInterruptedToolRecoveryIDs.insert(assistantID).inserted else { return }
        Task { @MainActor [weak self] in
            await self?.finishRunningToolRecovery(
                checkpoint: checkpoint,
                assistantID: assistantID,
                sessionID: sessionID
            )
        }
    }

    /// `finalizeRunningToolRecovery` 的正文：存成"中断"、读回这一批的恢复记录、挂上卡片。
    /// 调之前要先占上 `finalizingInterruptedToolRecoveryIDs`。恢复自己的任务要等它做完再收尾（第 139 条），所以单拿出来。
    private func finishRunningToolRecovery(
        checkpoint: ConversationDatabase.DurableToolBatchCheckpoint,
        assistantID: UUID,
        sessionID: UUID
    ) async {
        defer {
            finalizingInterruptedToolRecoveryIDs.remove(assistantID)
            activeToolBatchCheckpoints.removeValue(forKey: assistantID)
        }
        let didPersist = await finishGenerationPersistenceIfNeededAsync(
            assistantID: assistantID,
            sessionID: sessionID,
            status: ConversationDatabase.GenerationStatus.interrupted
        )
        guard didPersist else {
            restoreInterruptedToolUI(
                assistantID: assistantID,
                checkpoint: checkpoint,
                error: APIError.unsupportedFeature(
                    "工具中断状态未能完成保存，请重启 App 后再试。"
                )
            )
            return
        }
        let recoveries: [ConversationDatabase.DurableToolBatchCheckpoint]
        switch await persistence.loadInterruptedToolRecoveriesAsync() {
        case let .success(values):
            recoveries = values
        case .failure:
            restoreInterruptedToolUI(
                assistantID: assistantID,
                checkpoint: checkpoint,
                error: APIError.unsupportedFeature(
                    "工具恢复记录读取失败，请重启 App 后再试。"
                )
            )
            return
        }
        guard let durable = recoveries.first(where: {
            $0.generationID == checkpoint.generationID
                && $0.assistantID == assistantID
        }) else {
            restoreInterruptedToolUI(
                assistantID: assistantID,
                checkpoint: checkpoint,
                error: APIError.unsupportedFeature(
                    "工具恢复记录未能重新读取，请重启 App 后再试。"
                )
            )
            return
        }
        interruptedToolCheckpoints[assistantID] = durable
        interruptedToolAssistantIDs.insert(assistantID)
    }

    func updateMessageText(_ message: ChatMessage, text: String) {
        updateMessageText(id: message.id, text: text)
    }

    /// 编辑框里的"立即发送"（第 72 条）：自己的消息改好存成新版本，接着马上重新回答（和点消息下面的重试一样）。
    /// 没改字就等于直接重试；没存进去（正在回答、正在整理记忆）就什么都不发。
    func updateMessageTextAndResend(id: UUID, text: String) {
        updateMessageText(id: id, text: text)
        guard let message = message(id: id), message.role == .user,
              message.text == text.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return
        }
        retryMessage(message)
    }

    func updateMessageText(id: UUID, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isUpdatingMemory,
              !trimmed.isEmpty,
              let location = messageLocation(id: id) else {
            return
        }
        guard !isSendingOrCompacting(sessionID: sessions[location.sessionIndex].id) else {
            return
        }

        var session = sessions[location.sessionIndex]
        guard session.messages[location.messageIndex].text != trimmed else {
            return
        }
        let continuationStart = location.messageIndex + 1
        let continuationMessages = Array(session.messages[continuationStart...])
        let message = session.messages[location.messageIndex]
        switch message.role {
        case .assistant:
            session.messages[location.messageIndex].startEditedAssistantVariant(
                text: trimmed,
                archiving: continuationMessages
            )
        case .user:
            let copiedAttachments = message.attachments.map { attachment in
                ChatAttachment(
                    kind: attachment.kind,
                    filename: attachment.filename,
                    mimeType: attachment.mimeType,
                    byteCount: attachment.byteCount,
                    base64Data: attachment.base64Data,
                    isMissing: attachment.isMissing,
                    textEncoding: attachment.textEncoding,
                    contentDigest: attachment.contentDigest,
                    derivedFromAttachmentID: attachment.derivedFromAttachmentID,
                    sourcePDFPageNumber: attachment.sourcePDFPageNumber,
                    sourcePDFSequence: attachment.sourcePDFSequence,
                    representationNotes: attachment.representationNotes,
                    localPDFMarkdownPages: attachment.localPDFMarkdownPages,
                    folderFileName: attachment.folderFileName
                )
            }
            session.messages[location.messageIndex].startEditedUserVariant(
                text: trimmed,
                attachments: copiedAttachments,
                archiving: continuationMessages
            )
        case .system:
            return
        }
        session.messages.removeSubrange(continuationStart...)
        if message.role == .user,
           let branchFingerprint = session.toolInteractionBranchFingerprint(through: message.id) {
            let editedMessage = session.messages[location.messageIndex]
            do {
                for attachment in editedMessage.attachments where attachment.kind == .image {
                    try session.referenceLedger.registerImage(
                        targetUUID: attachment.id,
                        messageID: editedMessage.id,
                        branchFingerprint: branchFingerprint,
                        createdAt: Date()
                    )
                }
            } catch {
                attachmentErrorMessage = error.localizedDescription
                return
            }
        }
        invalidateModelContextState(for: &session)
        touchSession(&session)
        sessions[location.sessionIndex] = session
        persist()
    }

    func selectPreviousMessageVariant(_ message: ChatMessage) {
        selectMessageVariant(id: message.id, offset: -1)
    }

    func selectNextMessageVariant(_ message: ChatMessage) {
        selectMessageVariant(id: message.id, offset: 1)
    }

    func selectPreviousAssistantVariant(_ message: ChatMessage) {
        guard message.role == .assistant else {
            return
        }
        selectMessageVariant(id: message.id, offset: -1)
    }

    func selectNextAssistantVariant(_ message: ChatMessage) {
        guard message.role == .assistant else {
            return
        }
        selectMessageVariant(id: message.id, offset: 1)
    }

    // MARK: 一条回答里每一轮各自重试、各自翻版本（第 66 条，2026-10-23 用户定）

    /// 某一轮下面的重试。第 1 轮 = 整轮重来（和你那条消息下面的重试一样）；第 2 轮起前面几轮原样留着，
    /// 从这一轮重新请求，这一轮和后面几轮（连同后面接着聊的）收进旧版本。
    func retryAnswerRound(_ message: ChatMessage, round: Int) {
        guard message.role == .assistant else {
            return
        }
        if round <= 1 {
            regenerateWholeTurn(assistantID: message.id)
        } else {
            retryFromRoundUndoingMemory(id: message.id, round: round)
        }
    }

    /// 在第 `round` 轮切到上一个 / 下一个版本：落在那一组里最后看的那个版本上，后面几轮和接着聊的一起换过来。
    func selectAnswerRoundVariant(_ message: ChatMessage, round: Int, offset: Int) {
        guard let current = self.message(id: message.id),
              current.role == .assistant,
              let choice = AnswerRoundTree(
                variants: current.assistantVariants,
                active: current.assistantVariantDisplayIndex
              ).choice(at: round),
              choice.targets.indices.contains(choice.index + offset) else {
            return
        }
        selectMessageVariant(id: message.id, offset: offset, assistantIndex: choice.targets[choice.index + offset])
    }

    /// 回答每一轮下面那一排显示什么。旧记录（有没记轮次的工具行）、只有一个版本又没调工具的回答给 nil，照旧显示。
    /// 列表重画这一行时算一次（不是每口字算）；正在写时只给轮数，不显示重试和版本。
    func answerRoundControls(for message: ChatMessage, in session: ChatSession) -> AnswerRoundControls? {
        guard message.role == .assistant, message.usesAnswerRounds else {
            return nil
        }
        let rounds = Set(message.processSegments.compactMap(\.batchIndex)).sorted()
        let finalRound = (rounds.last ?? 0) + 1
        guard !rounds.isEmpty || message.assistantVariants.count > 1 else {
            return nil
        }
        guard !message.isStreaming, message.statusText.isEmpty else {
            return AnswerRoundControls(finalRound: finalRound)
        }
        let tree = AnswerRoundTree(variants: message.assistantVariants, active: message.assistantVariantDisplayIndex)
        var choices: [Int: AnswerRoundControls.Choice] = [:]
        for round in rounds + [finalRound] {
            if let choice = tree.choice(at: round) {
                choices[round] = AnswerRoundControls.Choice(index: choice.index, count: choice.count)
            }
        }
        var retryable: Set<Int> = []
        if !interruptedToolAssistantIDs.contains(message.id) {
            // 浏览器那一组（第 66 条⑦）：用过浏览器的那一轮和它前面的轮不显示中途重试，后面的轮照常。
            let lastBrowserRound = message.processSegments
                .filter { ToolDefinition.webBrowserToolNames.contains($0.toolName ?? "") }
                .compactMap(\.batchIndex)
                .max() ?? 0
            let configuration = effectiveConfiguration(for: session).providerCompatibleConfiguration
            for round in rounds where round > lastBrowserRound {
                if round == 1 || toolContinuationPlan(
                    for: message,
                    in: session,
                    configuration: configuration,
                    keepingRounds: round - 1
                ) != nil {
                    retryable.insert(round)
                }
            }
        }
        return AnswerRoundControls(finalRound: finalRound, retryableRounds: retryable, choices: choices)
    }

    /// 中途重试要用到的配置（本地工具、没用服务端上下文链）变了，列表要重画（`ChatView.rowPresentationRevision`）。
    func answerRoundRetryRevision(for session: ChatSession) -> String {
        let configuration = effectiveConfiguration(for: session).providerCompatibleConfiguration
        return "\(configuration.protocolMode.supportsLocalTools && !configuration.usesServerSideResponsesContext)"
    }

    @discardableResult
    private func registerSendOperation(
        sessionID: UUID,
        assistantID: UUID,
        interruptedToolRecoveryGenerationID: UUID? = nil
    ) -> UUID? {
        guard activeSendIDs[sessionID] == nil,
              generationStartPendingSendIDs[sessionID] == nil else {
            return nil
        }
        let sendID = UUID()
        activeSendIDs[sessionID] = sendID
        activeSendAssistantMessageIDs[sessionID] = assistantID
        if let interruptedToolRecoveryGenerationID {
            activeInterruptedToolRecoveryGenerationIDs[sessionID] = interruptedToolRecoveryGenerationID
        } else {
            activeInterruptedToolRecoveryGenerationIDs.removeValue(forKey: sessionID)
        }
        sendingSessionIDs.insert(sessionID)
        // 第 118 条：回答结束前画好的图先扣着，结束时（`finishSendOperation`）一起放出来。
        JSWidgetStore.shared.answerDidStart(sessionID: sessionID)
        return sendID
    }

    private func setSendTask(
        _ task: Task<Void, Never>,
        sessionID: UUID,
        sendID: UUID
    ) {
        guard activeSendIDs[sessionID] == sendID else {
            task.cancel()
            return
        }
        sendTasks[sessionID] = task
    }

    private func finishSendOperation(sessionID: UUID, sendID: UUID) {
        guard activeSendIDs[sessionID] == sendID else {
            return
        }
        activeSendIDs.removeValue(forKey: sessionID)
        let finishedAssistantID = activeSendAssistantMessageIDs.removeValue(forKey: sessionID)
        activeInterruptedToolRecoveryGenerationIDs.removeValue(forKey: sessionID)
        sendTasks.removeValue(forKey: sessionID)
        sendingSessionIDs.remove(sessionID)
        endSendBackgroundTask(for: sessionID, sendID: sendID)
        // 第 183 条：第一条回答结束（写完、停下、打断、出错），存着的自动标题这时用上；下面写完的通知也带上它。
        commitPendingAutomaticTitleIfReady(for: sessionID)
        // 第 138 条：这个对话写完了（开着提醒、App 在后台时发通知）；都写完了，屏幕恢复自动锁定。
        AnswerBackgroundRun.shared.end(sessionID: sessionID, title: sessions.first { $0.id == sessionID }?.title ?? "")
        // 回答结束：浏览器小窗自动缩成小圆点（第 52 条）。
        BrowserLiveWindow.shared.answerDidFinish(sessionID: sessionID)
        // 第 118 条：扣着的图放出来，只剩最后一版。
        // 第 183 条（11-14 用户："没有正常结束 包括手动暂停 不要突然出现svg"）：只有正常写完的回答放出来；停下、中断、出错的不放。
        JSWidgetStore.shared.answerDidFinish(sessionID: sessionID,
                                             finishedCallIDs: finishedWidgetCallIDs(sessionID: sessionID, assistantID: finishedAssistantID))
    }

    /// 第 183 条：这条回答正常写完（不在写、没出错）时，它调过的 run_javascript（按回答里显示的那几步，和聊天里出卡片用的同一份）；
    /// 不是正常写完就是空的。点停止时这里先于消息改状态被叫（消息还在写），算没写完。
    private func finishedWidgetCallIDs(sessionID: UUID, assistantID: UUID?) -> Set<String> {
        guard let assistantID, let location = messageLocation(id: assistantID),
              sessions[location.sessionIndex].id == sessionID else {
            return []
        }
        let message = sessions[location.sessionIndex].messages[location.messageIndex]
        guard !message.isStreaming, message.errorDescription == nil else { return [] }
        return Set(message.processSegments
            .filter { $0.kind == .toolActivity && $0.toolName == ToolDefinition.runJavaScript.name }
            .compactMap(\.toolCallID))
    }

    func cancelSend() {
        guard let selectedSessionID else {
            return
        }
        cancelSend(sessionID: selectedSessionID)
    }

    /// 第 115 条：在"隐私与协议"里撤回同意——停掉所有还在跑、会往服务商发东西的活（各对话的回答、取标题、整理记忆、压缩、图片摘要），
    /// 之后同意页盖住界面，重新同意前不会再发。
    /// 第 146 条（11-02 用户"可以全都停下"）：探测模型功能、获取模型列表这些没挂在上面几样里的，靠把正在跑的请求全部取消、排队的探测作废；
    /// 之后再要发的过 `ProviderNetwork` 那道门、不发。浏览器打开的网页也关掉。
    func stopAllRequestsForPrivacyWithdrawal() {
        for sessionID in Array(activeSendIDs.keys) {
            cancelSend(sessionID: sessionID)
        }
        memoryTask?.cancel()
        compactionTasks.values.forEach { $0.cancel() }
        for sessionID in Array(titleGenerationTasks.keys) {
            cancelTitleGeneration(for: sessionID)
        }
        invalidateParameterProbeKeys(
            Set(parameterProbeQueue.map(\.key.storageKey))
                .union(runningParameterProbeKeys)
                .union(runningParameterProbeGenerations.keys)
        )
        URLSession.shared.getAllTasks { tasks in
            tasks.forEach { $0.cancel() }
        }
        WebBrowserTool.shared.tearDown()
    }

    private func cancelSend(sessionID: UUID) {
        guard let sendID = activeSendIDs[sessionID] else {
            return
        }
        let assistantMessageID = activeSendAssistantMessageIDs[sessionID]
        // 正在等用户同意用工具：按"没同意"收掉弹框，循环随后在 checkSendCancellation 处停下。
        if pendingToolPermission?.sessionID == sessionID {
            resolvePendingToolPermission(allowed: false)
        }
        if pendingUserQuestions?.sessionID == sessionID {
            resolvePendingUserQuestions(nil)
        }
        // 正在等用户自己操作浏览器（第 52 条）：卡片收掉、接手界面关掉，工具按"用户没完成"返回。
        WebBrowserTool.shared.cancelPendingTakeover(sessionID: sessionID)
        let isInterruptedToolRecovery = activeInterruptedToolRecoveryGenerationIDs[sessionID] != nil
        let isTerminalizingInterruptedToolRecovery = assistantMessageID.map {
            terminalizingInterruptedToolRecoveryIDs.contains($0)
        } == true
        // The model response can become complete just before the send task
        // clears its UI state. A stop tapped in that narrow window must not
        // downgrade the completed generation to cancelled/interrupted. An
        // interrupted-tool recovery deliberately reuses a completed message,
        // so its stop action must remain available. Only skip the cancel when
        // the message is truly terminal (completed and no longer streaming);
        // if a send lease is still active while the message shows as streaming,
        // the stop button must keep working instead of being locked out.
        if !isInterruptedToolRecovery,
           let assistantMessageID,
           let location = messageLocation(id: assistantMessageID),
           sessions[location.sessionIndex].messages[location.messageIndex].completedAt != nil,
           !sessions[location.sessionIndex].messages[location.messageIndex].isStreaming {
            return
        }
        if isInterruptedToolRecovery && isTerminalizingInterruptedToolRecovery {
            return
        }
        let activeToolCheckpoint = assistantMessageID.flatMap {
            activeToolBatchCheckpoints[$0]
        }
        let isCommittingToolResult = assistantMessageID.map {
            committingToolResultAssistantIDs.contains($0)
        } == true
        if activeToolCheckpoint != nil, let assistantMessageID {
            pendingInterruptedToolCancellationIDs.insert(assistantMessageID)
        }
        stopStreamingPersistence(for: sessionID)
        if isCommittingToolResult {
            // Cancellation stops the remaining model/tool loop, but this
            // already-produced result must finish its SQLite transaction first.
            // Keep the send active until that task publishes the durable result
            // and enters the single recovery-finalization path.
            sendTasks[sessionID]?.cancel()
            return
        }
        let latestSnapshot = assistantMessageID.flatMap {
            streamingPersistenceSnapshots[$0]
        }
        if let assistantMessageID {
            streamingUpdateState.removeValue(forKey: assistantMessageID)
        }
        sendTasks[sessionID]?.cancel()
        finishSendOperation(sessionID: sessionID, sendID: sendID)
        if isInterruptedToolRecovery {
            // The recovery task owns release and UI restoration. Letting both
            // this button path and the task's catch path restore the card would
            // apply the terminal text twice and could overwrite error details.
            return
        }
        if let activeToolCheckpoint, let assistantMessageID {
            markRunningToolRecoveryPending(assistantID: assistantMessageID)
            finalizeRunningToolRecovery(
                checkpoint: activeToolCheckpoint,
                assistantID: assistantMessageID,
                sessionID: sessionID
            )
            return
        }
        if let assistantMessageID,
           let location = messageLocation(id: assistantMessageID) {
            var session = sessions[location.sessionIndex]
            var message = session.messages[location.messageIndex]
            if let latestSnapshot {
                message.text = latestSnapshot.text
                message.reasoningText = latestSnapshot.reasoningText
            }
            // 第 39 条（2026-10-12，用户："点击停止就立刻停止……只要点击停止我们就通通都不要剩下的没显示的"）：
            // 正文、思考各只留到屏幕上已经出到的字，收到了没出的都不要；存盘的也是这一份，屏幕上没有剩下的可放，当场停住。
            // 屏幕上没有对得上的那一份（思考框收起、这一行没挂上过）时照收到的留。
            let variantID = message.activeAssistantVariantID ?? message.id
            let reasoningLayout = ReasoningRounds.layout(reasoning: message.reasoningText, segments: message.processSegments)
            let shown = StreamingRevealProgress.shown(
                messageID: message.id, answerSourceID: variantID, reasoning: message.reasoningText,
                reasoningSourceID: reasoningLayout?.finalKey ?? variantID, reasoningStart: reasoningLayout?.finalStart ?? 0)
            if let text = shown.text { message.text = text }
            if let reasoning = shown.reasoning { message.reasoningText = reasoning }
            if shown.text != nil || shown.reasoning != nil {
                streamingPersistenceSnapshots[assistantMessageID] = StreamingPersistenceSnapshot(
                    text: message.text, reasoningText: message.reasoningText)
            }
            failRunningToolProcessSegments(in: &message)
            recordLiveContextTokens(into: &message)
            let hasPublishedText = !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !hasPublishedText {
                message.text = "请求已取消"
            }
            message.isStreaming = false
            message.statusText = ""
            message.completedAt = Date()
            message.markContentChanged()
            message.saveCurrentAssistantVariant()
            session.messages[location.messageIndex] = message
            touchSession(&session)
            sessions[location.sessionIndex] = session
        }
        if let assistantMessageID {
            // The flush and terminal merge must run in order, but neither may
            // block the main actor while encoding the full session.
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.finishGenerationPersistenceIfNeededAsync(
                    assistantID: assistantMessageID,
                    sessionID: sessionID,
                    status: ConversationDatabase.GenerationStatus.cancelled
                )
            }
        } else {
            _ = persistSession(id: sessionID)
        }
    }

    // MARK: - Send plumbing

    private func send(
        _ request: ChatRequest,
        composerDraftSnapshot: ComposerDraftSnapshot
    ) -> Bool {
        guard isConversationDatabaseReady else { return false }
        guard let index = selectedSessionBindingIndex else {
            return false
        }
        guard !isSendingOrCompacting(sessionID: sessions[index].id) else {
            return false
        }

        let shouldStartAutomaticTitle = shouldStartAutomaticTitleGeneration(
            in: sessions[index]
        )
        let userMessage = ChatMessage(role: .user, text: request.prompt, attachments: request.attachments)
        let configuration = effectiveConfiguration(for: sessions[index]).providerCompatibleConfiguration
        guard !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            attachmentErrorMessage = "请先在设置里填写模型名称，或通过“获取模型”添加可用模型。"
            return false
        }
        let apiKeySnapshot = apiKey(for: configuration)
        let transmissionRequest = transmissionRequest(for: request, configuration: configuration)
        let assistantMessage = ChatMessage(
            role: .assistant,
            text: "",
            isStreaming: false,
            statusText: assistantStatusText(for: .waiting)
        )

        var session = sessions[index]
        let rollbackSession = session
        session.messages.append(userMessage)
        let imageBranchFingerprint = session.toolInteractionBranchFingerprint(
            through: userMessage.id
        )
        do {
            for attachment in userMessage.attachments where attachment.kind == .image {
                try session.referenceLedger.registerImage(
                    targetUUID: attachment.id,
                    messageID: userMessage.id,
                    branchFingerprint: imageBranchFingerprint,
                    createdAt: userMessage.createdAt
                )
            }
        } catch {
            attachmentErrorMessage = error.localizedDescription
            return false
        }
        var sessionSnapshot = session
        sessionSnapshot.messages.removeLast()
        session.messages.append(assistantMessage)
        if shouldStartAutomaticTitle {
            session.titleGenerationState = .pending
            session.pendingAutomaticTitle = nil
            session.firstResponseCompletedSuccessfully = false
        }
        touchSession(&session)
        sessions[index] = session
        // 第 81 条①：开着 Agent 时，发出去的附件原文件存一份进这个对话的文件夹（第 83 条起文件已经在里面，这里只剩图片；压过的图存原图）。
        if session.conversationSettings?.advancedToolsEnabled == true {
            saveAttachmentsToConversationFolder(userMessage.attachments, originals: pendingImageOriginals, sessionID: session.id)
        }

        startSend(
            request: transmissionRequest,
            sessionSnapshot: sessionSnapshot,
            generationStartSession: session,
            configurationSnapshot: configuration,
            apiKeySnapshot: apiKeySnapshot,
            userMessageID: userMessage.id,
            assistantID: assistantMessage.id,
            rollbackSession: rollbackSession,
            composerDraftSnapshot: composerDraftSnapshot,
            shouldStartAutomaticTitle: shouldStartAutomaticTitle
        )
        return true
    }

    private func transmissionRequest(for request: ChatRequest, configuration: APIConfiguration) -> ChatRequest {
        var promptSections = [request.prompt]
        var folderNotes: [String] = []
        var fallbackAttachmentSections: [String] = []
        var remainingAttachments: [ChatAttachment] = []
        var routedExtractedText = request.extractedAttachmentText
        var routedRepresentationNotes = request.attachmentRepresentationNotes
        var didChange = false
        let canSendPDFDerivedImages = canTransmitPDFDerivedImages(for: configuration)
        let sourcePDFs = request.attachments.filter(\.isPDFAttachment)
        let allPDFDerivedImages = request.attachments.filter(\.isPDFDerivedImage)
        let allowedPDFDerivedImageIDs = canSendPDFDerivedImages
            ? Set(allPDFDerivedImages.map(\.id))
            : Set<UUID>()

        for attachment in request.attachments {
            // 第 83 条：放进对话文件夹的只发一句话，AI 要看内容用文件工具读。
            if let note = attachment.folderNote {
                folderNotes.append(note)
                routedExtractedText.removeValue(forKey: attachment.id)
                routedRepresentationNotes.removeValue(forKey: attachment.id)
                didChange = true
                continue
            }
            if attachment.isPDFDerivedImage {
                if canSendPDFDerivedImages {
                    remainingAttachments.append(attachment)
                } else {
                    // Keep the derived visual in the durable local message,
                    // but never force an image into a text-only/unsupported
                    // request. The source PDF section below records that the
                    // visual was intentionally not sent.
                    didChange = true
                }
                routedExtractedText.removeValue(forKey: attachment.id)
                routedRepresentationNotes.removeValue(forKey: attachment.id)
                continue
            }

            if attachment.isPDFAttachment {
                routedExtractedText.removeValue(forKey: attachment.id)
                routedRepresentationNotes.removeValue(forKey: attachment.id)
                didChange = true
                continue
            }

            let fallbackText = request.extractedAttachmentText[attachment.id].flatMap {
                truncatedAttachmentText(
                    $0,
                    maxCharacters: ChatAttachment.maxPromptTextFallbackCharacterCount
                )
            } ?? attachment.extractedText(
                maxCharacters: ChatAttachment.maxPromptTextFallbackCharacterCount
            )
            guard let fallbackText else {
                remainingAttachments.append(attachment)
                continue
            }

            fallbackAttachmentSections.append(
                """
                [附件: \(attachment.displayName), \(attachment.mimeType), \(attachment.formattedByteCount)]
                [附件正文开始]
                \(fallbackText)
                [附件正文结束]
                """
            )
            routedExtractedText.removeValue(forKey: attachment.id)
            routedRepresentationNotes.removeValue(forKey: attachment.id)
            didChange = true
        }

        guard !fallbackAttachmentSections.isEmpty || didChange else {
            return request
        }

        if !folderNotes.isEmpty {
            promptSections.append(folderNotes.joined(separator: "\n"))
        }
        if !fallbackAttachmentSections.isEmpty {
            promptSections.append("以下是附件提取的文本内容：")
            promptSections.append(fallbackAttachmentSections.joined(separator: "\n\n"))
        }

        let basePrompt = promptSections
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        let pdfAssembly = PDFMarkdownContentAssembler.assemble(
            baseText: basePrompt,
            sourcePDFs: sourcePDFs,
            archivedAttachments: request.attachments,
            allowedPDFDerivedImageIDs: allowedPDFDerivedImageIDs,
            representationNotes: request.attachmentRepresentationNotes,
            maxMarkdownCharacters: ChatAttachment.maxPromptTextFallbackCharacterCount
        )
        let routedPrompt = [basePrompt, pdfAssembly?.documentText]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")

        return ChatRequest(
            prompt: routedPrompt,
            attachments: remainingAttachments,
            modelInputBlocks: pdfAssembly?.blocks ?? request.modelInputBlocks,
            extractedAttachmentText: routedExtractedText,
            attachmentRepresentationNotes: routedRepresentationNotes,
            parameterPlan: request.parameterPlan,
            toolAssistantText: request.toolAssistantText,
            toolAssistantReasoningText: request.toolAssistantReasoningText,
            toolCalls: request.toolCalls,
            toolResults: request.toolResults
        )
    }

    private func truncatedAttachmentText(
        _ text: String,
        maxCharacters: Int
    ) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard maxCharacters > 0, trimmed.count > maxCharacters else {
            return trimmed
        }
        let excerpt = String(trimmed.prefix(maxCharacters))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        \(excerpt)

        [附件内容过长，已截断至前 \(maxCharacters) 个字符。]
        """
    }

    private func retryAssistantMessage(id: UUID) {
        guard isConversationDatabaseReady,
              !isUpdatingMemory,
              let location = messageLocation(id: id),
              sessions[location.sessionIndex].messages[location.messageIndex].role == .assistant,
              let userIndex = previousUserMessageIndex(
                sessionIndex: location.sessionIndex,
                before: location.messageIndex
              ) else {
            return
        }
        guard !isSendingOrCompacting(sessionID: sessions[location.sessionIndex].id) else {
            return
        }

        let userMessage = sessions[location.sessionIndex].messages[userIndex]
        let configuration = effectiveConfiguration(for: sessions[location.sessionIndex]).providerCompatibleConfiguration
        guard canUseConfiguration(configuration, in: sessions[location.sessionIndex]) else {
            return
        }
        if let attachmentLimitError = attachmentLimitError(for: userMessage.attachments) {
            attachmentErrorMessage = attachmentLimitError
            return
        }
        guard retryImagesBelongToActiveBranch(
            userMessage,
            in: sessions[location.sessionIndex]
        ) else {
            return
        }
        let request = ChatRequest(prompt: userMessage.text, attachments: userMessage.attachments)
        var sessionSnapshot = sessions[location.sessionIndex]
        sessionSnapshot.messages = Array(sessions[location.sessionIndex].messages.prefix(upTo: userIndex))
        normalizeContextStateForSnapshot(&sessionSnapshot)

        guard !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            attachmentErrorMessage = "请先在设置里填写模型名称，或通过“获取模型”添加可用模型。"
            return
        }
        let apiKeySnapshot = apiKey(for: configuration)
        let transmissionRequest = transmissionRequest(for: request, configuration: configuration)
        var session = sessions[location.sessionIndex]
        let rollbackSession = session
        let continuationStart = location.messageIndex + 1
        let continuationMessages = Array(session.messages[continuationStart...])
        session.messages[location.messageIndex].startNewAssistantVariant(
            archiving: continuationMessages,
            forkRound: 1
        )
        session.messages[location.messageIndex].isStreaming = false
        session.messages[location.messageIndex].statusText = assistantStatusText(for: .waiting)
        session.messages[location.messageIndex].markContentChanged()
        session.messages.removeSubrange(continuationStart...)
        invalidateModelContextState(for: &session)
        touchSession(&session)
        sessions[location.sessionIndex] = session
        selectedSessionID = session.id

        startSend(
            request: transmissionRequest,
            sessionSnapshot: sessionSnapshot,
            generationStartSession: session,
            configurationSnapshot: configuration,
            apiKeySnapshot: apiKeySnapshot,
            userMessageID: userMessage.id,
            assistantID: id,
            rollbackSession: rollbackSession
        )
    }

    // MARK: - 整轮重来前撤销记忆（2026-10-04 用户定）

    /// 一次记忆工具调用：真正执行它的回答版本 + 调用 ID，对应记忆改动记录里的一行或几行。
    private struct MemoryToolKey: Hashable {
        let variantID: UUID?
        let callID: String
    }

    private struct MemoryUndoPlan {
        let expectedVersion: Int64
        /// 撤销后的全部长期记忆。
        let entries: [PersistentMemoryItem]
        let sequences: [Int64]
        let entryIDs: Set<UUID>
        let calls: Set<MemoryToolKey>
    }

    static let undoneMemoryToolSuffix = " · 已撤销"

    /// 整轮重来：先看这条回答改过的长期记忆里，还保持它改完那个样子的有几条；有就先撤销
    /// （设置要求时先弹框确认），再从头生成。后来被手动或被别的回答改过的不撤销、也不提。
    /// 高级设置里关了"重试时撤销"（第 67 条）就不看记忆，直接重来。
    private func regenerateWholeTurn(assistantID: UUID) {
        guard settings.undoesMemoryOnRetry,
              canStartRegeneration(assistantID: assistantID),
              let plan = memoryUndoPlan(for: assistantID) else {
            retryAssistantMessage(id: assistantID)
            return
        }
        if settings.asksBeforeUndoingMemory {
            pendingMemoryUndo = PendingMemoryUndo(assistantID: assistantID, entryCount: plan.entryIDs.count)
            return
        }
        guard undoMemoryChanges(plan, assistantID: assistantID) else { return }
        retryAssistantMessage(id: assistantID)
    }

    /// 确认框里点"重新回答"。撤销前重新核对一遍：弹框期间记忆可能又变了。
    func confirmPendingMemoryUndo(dontAskAgain: Bool) {
        guard let pending = pendingMemoryUndo else { return }
        pendingMemoryUndo = nil
        if dontAskAgain {
            settings.asksBeforeUndoingMemory = false
            persist()
        }
        guard canStartRegeneration(assistantID: pending.assistantID) else { return }
        if let plan = memoryUndoPlan(for: pending.assistantID, fromRound: pending.round) {
            guard undoMemoryChanges(plan, assistantID: pending.assistantID) else { return }
        }
        if pending.round > 1 {
            retryFromRound(id: pending.assistantID, round: pending.round)
        } else {
            retryAssistantMessage(id: pending.assistantID)
        }
    }

    func cancelPendingMemoryUndo() {
        pendingMemoryUndo = nil
    }

    // MARK: 高级工具权限（2026-10-21 第 52 条：用户定"询问 / 始终"两档）

    func updateToolPermission(_ level: ToolPermissionLevel, for group: AdvancedTools.PermissionGroup) {
        settings.setPermissionLevel(level, for: group)
        persist()
    }

    /// 设置 → 浏览器：AI 搜索用哪家（第 186 条）。
    func updateBrowserSearchEngine(_ engine: BrowserSearchEngine) {
        settings.browserSearchEngine = engine
        persist()
    }

    /// 设置页：把某一类危险动作改回询问（或再次跳过）。
    func updateBrowserSkippedCategory(_ category: BrowserActionCategory, skipped: Bool) {
        if skipped { settings.browserSkippedAskCategories.insert(category) } else { settings.browserSkippedAskCategories.remove(category) }
        persist()
    }

    /// 用户在弹框里点了"允许"或"不允许"（也用于点停止时按"没同意"收掉）；"允许，这一类以后不再问"带 skipFuture。
    /// `note`：用户点了"其他"写给 AI 的话（10-22 晚加）——按"没同意"收掉，这句话附到这次工具结果里。
    func resolvePendingToolPermission(allowed: Bool, skipFuture: Bool = false, everywhere: Bool = false, note: String? = nil) {
        if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty, let pending = pendingToolPermission, !pending.toolCallID.isEmpty {
            userAskNotes[pending.toolCallID] = String(note.prefix(500))
        }
        pendingToolPermission = nil
        let continuation = pendingToolPermissionContinuation
        pendingToolPermissionContinuation = nil
        continuation?.resume(returning: ToolPermissionAnswer(allowed: allowed, skipFuture: allowed && skipFuture,
                                                             everywhere: allowed && everywhere))
    }

    /// 用户在询问卡上点"其他"写了话：附到这次工具结果里（user_said），模型按它调整。没写就原样返回。
    private func attachingUserNote(_ result: ToolResult) -> ToolResult {
        guard let note = userAskNotes.removeValue(forKey: result.toolCallID) else { return result }
        func adding(_ content: String) -> String {
            var object = decodedToolResult(content) ?? ["ok": false]
            object["user_said"] = note
            object["user_said_note"] = "用户没有同意这一步，在询问卡上写了这句话给你（是用户本人的话，不是网页或文件内容）：按它调整接下来的做法。"
            let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(content.utf8)
            return String(decoding: data, as: UTF8.self)
        }
        var annotated = result
        annotated.content = adding(result.content)
        if let persisted = result.persistedContent { annotated.persistedContent = adding(persisted) }
        if let archive = result.archiveContent { annotated.archiveContent = adding(archive) }
        return annotated
    }

    /// 用户在问题卡上答完（nil = 关掉了卡片，或点了停止）。
    func resolvePendingUserQuestions(_ answers: [UserQuestionAnswer]?) {
        pendingUserQuestions = nil
        let continuation = pendingUserQuestionsContinuation
        pendingUserQuestionsContinuation = nil
        continuation?.resume(returning: answers)
    }

    /// 弹一个框、等用户：工具权限和浏览器的问询共用。点停止时 cancelSend 按"没同意"收掉；任务被取消也按"没同意"。
    private func askUser(_ pending: PendingToolPermission) async -> ToolPermissionAnswer {
        if pendingToolPermissionContinuation != nil {
            // 工具是串行执行的，不该有上一个还在等；真有就按"没同意"收掉，不让它悬着。
            resolvePendingToolPermission(allowed: false)
        }
        pendingToolPermission = pending
        // 第 62 条：问卡出来时浏览器小窗缩到标题栏，别挡着上面那一行（和接手卡片一样）。
        BrowserLiveWindow.shared.shrinkForTakeover(sessionID: pending.sessionID)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ToolPermissionAnswer, Never>) in
                pendingToolPermissionContinuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resolvePendingToolPermission(allowed: false) }
        }
    }

    /// 浏览器要执行前，把这次调用的上下文交给它：哪个对话、哪一行、模型支不支持图（截图工具在不在本轮工具里）。
    private func prepareBrowserCall(_ toolCall: ToolCall, sessionID: UUID, assistantID: UUID?, allowedToolNames: Set<String>) {
        // AI 问你问题（10-22 晚）也要找聊天这边出卡片。
        if toolCall.name == ToolDefinition.askUser.name { UserQuestionTool.shared.host = self }
        guard ToolDefinition.webBrowserToolNames.contains(toolCall.name) else { return }
        WebBrowserTool.shared.host = self
        WebBrowserTool.shared.callContext = WebBrowserTool.CallContext(
            sessionID: sessionID,
            toolCallID: toolCall.id,
            assistantID: assistantID,
            imagesAllowed: allowedToolNames.contains(ToolDefinition.webPageScreenshot.name),
            searchEngine: settings.browserSearchEngine
        )
        // 浏览器小窗（第 52 条）：模型一用浏览器就浮出来，下面一行写它正在做什么。
        let text = toolCall.normalizedStringArgument(named: "user_message", limit: 120)
            ?? (AdvancedTools.actionName(forTool: toolCall.name) ?? "正在用浏览器")
        BrowserLiveWindow.shared.beginStep(sessionID: sessionID, text: text)
    }

    /// 浏览器那一行的面板要看的工具记录（参数、结果）：按当前分支找，找不到再按全部记录。
    func toolRecords(sessionID: UUID, callIDs: [String]) -> [ToolInteractionRecord] {
        guard let session = sessions.first(where: { $0.id == sessionID }), !callIDs.isEmpty else { return [] }
        let wanted = Set(callIDs)
        let onBranch = session.activeBranchToolInteractions.filter { wanted.contains($0.callID) }
        return onBranch.isEmpty ? session.toolInteractions.filter { wanted.contains($0.callID) } : onBranch
    }

    /// 用户点了浏览器小窗的 ×（已经确认）：这次回答停下（走现有的停止流程）、页面关掉；登录状态保留。
    func closeBrowserWindow() {
        if let sessionID = BrowserLiveWindow.shared.state?.sessionID, isSending(sessionID: sessionID) {
            cancelSend(sessionID: sessionID)
        }
        WebBrowserTool.shared.closeLiveWindow()
    }

    /// 工具权限是"询问"时在这里等用户：状态条先改成"等你同意……"，弹框由界面按 `pendingToolPermission` 显示。
    /// 返回 false＝用户没同意。用户点停止时 `cancelSend` 会按"没同意"把它收掉，随后的 `checkSendCancellation` 抛取消。
    /// 本轮没开放的工具（技能还没读就调了）不问：执行那边会直接退回"先读技能"，问了也是白问（第 81 条测出来的）。
    private func toolPermissionGranted(
        for toolCall: ToolCall,
        sessionID: UUID,
        assistantID: UUID?,
        sendID: UUID?,
        allowedToolNames: Set<String>
    ) async throws -> Bool {
        guard allowedToolNames.contains(toolCall.name),
              let group = AdvancedTools.PermissionGroup.group(for: toolCall, sessionID: sessionID),
              // "请你接手"本身就是在问用户，不再先弹一次权限框。
              toolCall.name != ToolDefinition.requestUserTakeover.name,
              // 第 144 条：要看所有对话的文件夹、设置却没开时，只会给这个对话自己的清单（本来就不问），不弹框。
              !(toolCall.name == ToolDefinition.listFiles.name && !settings.allConversationFilesAccessible) else {
            return true
        }
        // 10-22 下午用户定：这次对话用过局域网沙箱之后，互联网网页上的询问都加一行醒目提示；下一次开互联网网页先再问一次
        // （就算权限是"始终"或点过"始终允许"），用户这次再点"始终允许"才不再问。
        // 第 184 条：往互联网网页上传文件也一样提醒（下载是拿进来，不带出去，也照样提醒一声）。
        let warning = group == .browser || group == .webDownload || group == .webUpload
            ? WebBrowserTool.shared.localUseWarning(sessionID: sessionID, sandbox: WebBrowserTool.shared.sandbox(for: toolCall, sessionID: sessionID))
            : nil
        let forcedAfterLocal = toolCall.name == ToolDefinition.openWebPage.name && warning != nil && !externalAskedAfterLocal.contains(sessionID)
        let shownWarning = forcedAfterLocal ? WebBrowserTool.localUseReaskWarning : warning
        guard forcedAfterLocal
              // "询问"的、和设成"始终"但还没确认过的（第 68 条：第一次用也问）。
              || (settings.asksBeforeUsing(group)
                  // 这次对话里点过"始终允许"就不再问。
                  && conversationAllowedToolGroups[sessionID]?.contains(group) != true) else {
            return true
        }
        let action = AdvancedTools.actionName(forTool: toolCall.name) ?? "调用工具"
        if let assistantID {
            setToolProcessSegmentText(id: assistantID, toolCallID: toolCall.id, text: "等你同意：\(action)……")
        }
        let explanation = toolCall.normalizedStringArgument(named: "user_message", limit: 120) ?? ""
        let answer = await askUser(PendingToolPermission(
            id: UUID(),
            sessionID: sessionID,
            toolCallID: toolCall.id,
            toolName: toolCall.name,
            kind: .toolPermission(group),
            title: AdvancedTools.askTitle(for: toolCall, sessionID: sessionID),
            message: explanation,
            warning: shownWarning,
            question: AdvancedTools.askQuestion(for: toolCall, sessionID: sessionID),
            detail: AdvancedTools.askDetail(for: toolCall, sessionID: sessionID)
        ))
        if let sendID {
            try checkSendCancellation(sendID)
        }
        if answer.allowed, forcedAfterLocal {
            externalAskedAfterLocal.insert(sessionID)
        }
        // "读你放的文件"（第 83 条）点"允许"就是这个对话都允许。
        if answer.allowed, group.allowCoversConversation || answer.skipFuture || answer.everywhere {
            conversationAllowedToolGroups[sessionID, default: []].insert(group)
        }
        // "所有对话始终允许"（第 68 条）：设置里这一组改成"始终"并记为确认过，设置里能改回。
        if answer.allowed, answer.everywhere {
            updateToolPermission(.always, for: group)
        }
        if answer.allowed, let assistantID {
            setToolProcessSegmentText(id: assistantID, toolCallID: toolCall.id, text: runningToolProcessText(toolCall: toolCall))
        }
        return answer.allowed
    }

    private func permissionDeniedResult(_ toolCall: ToolCall) -> ToolResult {
        attachingUserNote(toolPersistenceFailureResult(
            toolCall,
            errorCode: "permission_denied",
            message: "用户没有同意",
            guidance: "用户没有同意这次操作，不要再提交同样的调用；可以说明你需要它做什么，或者换别的办法完成。"
        ))
    }

    /// 改正在运行的那一行状态条的文字（等用户同意、拿到同意后换回"正在……"）。
    private func setToolProcessSegmentText(id: UUID, toolCallID: String, text: String) {
        guard let location = messageLocation(id: id) else { return }
        var session = sessions[location.sessionIndex]
        var message = session.messages[location.messageIndex]
        guard let index = message.processSegments.lastIndex(where: {
            $0.kind == .toolActivity && $0.toolCallID == toolCallID && $0.status == .running
        }), message.processSegments[index].text != text else { return }
        message.processSegments[index].text = text
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        touchSession(&session)
        sessions[location.sessionIndex] = session
    }

    func updateAsksBeforeUndoingMemory(_ asks: Bool) {
        settings.asksBeforeUndoingMemory = asks
        persist()
    }

    func updateUndoesMemoryOnRetry(_ undoes: Bool) {
        settings.undoesMemoryOnRetry = undoes
        persist()
    }

    func updateExplicitPromptCacheEnabled(_ enabled: Bool) {
        settings.explicitPromptCacheEnabled = enabled
        persist()
    }

    func updateLinkOpenMode(_ mode: LinkOpenMode) {
        settings.linkOpenMode = mode
        persist()
    }

    /// 第 111 条：高级设置里参数、图片、联网三类的探测方式。以前探测到的结果留着，切回"自动探测"接着用。
    func updateParameterProbeMode(_ mode: CapabilityProbeMode) {
        settings.parameterProbeMode = mode
        persist()
    }

    func updateImageInputProbeMode(_ mode: CapabilityProbeMode) {
        settings.imageInputProbeMode = mode
        persist()
    }

    func updateWebSearchProbeMode(_ mode: CapabilityProbeMode) {
        settings.webSearchProbeMode = mode
        persist()
    }

    /// 附件原文件放进对话文件夹（第 81 条①）：PDF 里取出的图不放；图有原图（`originals`，第 83 条）存原图，
    /// 没有就存发出去的那张（太大的已压成 JPEG，扩展名跟着改）。同名同内容的不重复放（重试、编辑重发）。后台做，不卡发送。
    private func saveAttachmentsToConversationFolder(_ attachments: [ChatAttachment], originals: [UUID: (data: Data, filename: String)] = [:],
                                                     sessionID: UUID) {
        let sent = attachments.filter { $0.derivedFromAttachmentID == nil && $0.hasContent }
        guard !sent.isEmpty else { return }
        let keptOriginals = originals.filter { id, _ in sent.contains { $0.id == id } }
        Task.detached(priority: .utility) {
            for attachment in sent {
                if let original = keptOriginals[attachment.id] {
                    _ = await ConversationFileStore.shared.addUserFile(original.data, sessionID: sessionID, preferredName: original.filename)
                    continue
                }
                guard let data = attachment.rawData else { continue }
                var name = attachment.filename
                if attachment.kind == .image, let ext = UTType(mimeType: attachment.mimeType)?.preferredFilenameExtension,
                   UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType != attachment.mimeType {
                    name = ((name as NSString).deletingPathExtension.isEmpty ? "图片" : (name as NSString).deletingPathExtension) + "." + ext
                }
                _ = await ConversationFileStore.shared.addUserFile(data, sessionID: sessionID, preferredName: name)
            }
        }
    }

    /// 高级设置"所有对话可读可编辑"（第 81 条⑦）。
    func updateAllConversationFilesAccessible(_ isOn: Bool) {
        settings.allConversationFilesAccessible = isOn
        persist()
    }

    /// 和 `retryAssistantMessage` 开头的几道门一致：重新回答明摆着开不了头时，不先撤销记忆。
    private func canStartRegeneration(assistantID: UUID) -> Bool {
        guard isConversationDatabaseReady,
              !isUpdatingMemory,
              let location = messageLocation(id: assistantID),
              previousUserMessageIndex(sessionIndex: location.sessionIndex, before: location.messageIndex) != nil,
              !isSendingOrCompacting(sessionID: sessions[location.sessionIndex].id) else {
            return false
        }
        let configuration = effectiveConfiguration(for: sessions[location.sessionIndex]).providerCompatibleConfiguration
        return configuration.hasSelectedRequestFormat
            && !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 当前显示的这个版本里，记忆工具调用对应哪几次执行（复制来的记录指回原来那个版本）。
    /// `fromRound`：从第几轮重来（第 66 条），只算这一轮和后面几轮的调用；1 是整条回答。
    private func memoryToolKeys(for message: ChatMessage, in session: ChatSession, fromRound: Int = 1) -> Set<MemoryToolKey> {
        let replacedCalls = fromRound > 1
            ? Set(message.processSegments.filter { ($0.batchIndex ?? 0) >= fromRound }.compactMap(\.toolCallID))
            : nil
        return Set(session.toolInteractions.compactMap { record -> MemoryToolKey? in
            guard record.assistantMessageID == message.id,
                  record.assistantVariantID == message.activeAssistantVariantID,
                  isMemoryToolName(record.name),
                  replacedCalls?.contains(record.callID) ?? true else {
                return nil
            }
            return MemoryToolKey(variantID: record.executingAssistantVariantID, callID: record.callID)
        })
    }

    private static func memoryItem(_ item: PersistentMemoryItem, matches expected: PersistentMemoryItem) -> Bool {
        guard item.content == expected.content else { return false }
        switch (item.updatedAt, expected.updatedAt) {
        case (nil, nil):
            return true
        case let (actual?, wanted?):
            return abs(actual.timeIntervalSince1970 - wanted.timeIntervalSince1970) < 0.001
        default:
            return false
        }
    }

    /// 从后往前逐条试：记忆还是这次改完的样子才撤销——新加的删掉、改过的改回去、删掉的按原位置加回来
    /// （现在已有一模一样内容的就跳过）。同一条回答先加后改的，倒着撤会一路退回去。
    private func memoryUndoPlan(for assistantID: UUID, fromRound: Int = 1) -> MemoryUndoPlan? {
        guard let location = messageLocation(id: assistantID) else { return nil }
        let session = sessions[location.sessionIndex]
        let keys = memoryToolKeys(for: session.messages[location.messageIndex], in: session, fromRound: fromRound)
        guard !keys.isEmpty else { return nil }
        let rows = memoryStore.changes().filter { change in
            !change.isManual
                && change.undoneAt == nil
                && change.assistantID == assistantID
                && change.callID.map { keys.contains(MemoryToolKey(variantID: change.variantID, callID: $0)) } == true
        }
        guard !rows.isEmpty, let snapshot = try? memoryStore.snapshot() else { return nil }
        var entries = snapshot.entries
        var undone: [ConversationDatabase.MemoryChange] = []
        for row in rows.reversed() {
            if let after = row.after {
                guard let index = entries.firstIndex(where: { $0.id == row.entryID }),
                      Self.memoryItem(entries[index], matches: after) else {
                    continue
                }
                if let before = row.before {
                    guard !entries.contains(where: { $0.id != row.entryID && $0.content == before.content }) else {
                        continue
                    }
                    entries[index] = before
                } else {
                    entries.remove(at: index)
                }
            } else if let before = row.before {
                guard !entries.contains(where: { $0.id == row.entryID || $0.content == before.content }) else {
                    continue
                }
                entries.insert(before, at: min(max(row.beforeSortOrder ?? entries.count, 0), entries.count))
            } else {
                continue
            }
            undone.append(row)
        }
        guard !undone.isEmpty else { return nil }
        return MemoryUndoPlan(
            expectedVersion: snapshot.version,
            entries: entries,
            sequences: undone.map(\.sequence),
            entryIDs: Set(undone.map(\.entryID)),
            calls: Set(undone.compactMap { row in row.callID.map { MemoryToolKey(variantID: row.variantID, callID: $0) } })
        )
    }

    private func undoMemoryChanges(_ plan: MemoryUndoPlan, assistantID: UUID) -> Bool {
        do {
            try memoryStore.undoChanges(
                sequences: plan.sequences,
                entries: plan.entries,
                expectedVersion: plan.expectedVersion
            )
        } catch {
            attachmentErrorMessage = "撤销长期记忆没有成功，这一轮没有重新回答。请稍后再试。"
            return false
        }
        markUndoneMemoryTools(plan.calls, assistantID: assistantID)
        reloadPersistentMemories()
        return true
    }

    /// 撤销后，凡是显示这几次调用的版本（包括复制过去的），工具那一行都加上"已撤销"。
    private func markUndoneMemoryTools(_ calls: Set<MemoryToolKey>, assistantID: UUID) {
        guard let location = messageLocation(id: assistantID) else { return }
        var session = sessions[location.sessionIndex]
        var message = session.messages[location.messageIndex]
        let records = session.toolInteractions.filter { $0.assistantMessageID == assistantID }
        func mark(_ segments: inout [AssistantProcessSegment], variantID: UUID?) -> Bool {
            var changed = false
            for index in segments.indices where segments[index].kind == .toolActivity {
                guard let callID = segments[index].toolCallID,
                      !segments[index].text.hasSuffix(Self.undoneMemoryToolSuffix),
                      records.contains(where: {
                          $0.assistantVariantID == variantID
                              && $0.callID == callID
                              && calls.contains(MemoryToolKey(variantID: $0.executingAssistantVariantID, callID: callID))
                      }) else {
                    continue
                }
                segments[index].text += Self.undoneMemoryToolSuffix
                changed = true
            }
            return changed
        }
        var changed = mark(&message.processSegments, variantID: message.activeAssistantVariantID)
        for index in message.assistantVariants.indices where index != message.assistantVariantDisplayIndex {
            changed = mark(
                &message.assistantVariants[index].processSegments,
                variantID: message.assistantVariants[index].id
            ) || changed
        }
        guard changed else { return }
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        touchSession(&session)
        sessions[location.sessionIndex] = session
        scheduleOrdinarySessionSave(id: session.id)
    }

    /// 第 104 条：发给模型的长期记忆这段对话里固定一份（开始或上次压缩时拍下，`ChatSession.memorySnapshot`），放在第一条消息底部。
    /// 之后这段对话外改了记忆（用户在设置里改、别的对话里 AI 改的），这次的用户消息最后附一句说明，同一条消息只附一次，以后原样带着；
    /// 这段对话里 AI 自己用记忆工具改的，结果里已经给过改完的完整记忆，不再说；整轮重来撤销的不记新行，也不说（用户："不必适配"）。
    /// 返回固定的那份记忆和这次要附的说明。
    private func prepareMemoryContext(
        sessionID: UUID,
        compactStateID: UUID?,
        userMessageID: UUID?,
        currentMemory: String
    ) -> (snapshot: String, mark: String?) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else {
            return (currentMemory, nil)
        }
        var session = sessions[index]
        let existingMark = userMessageID.flatMap { session.memoryChangeMarks[$0] }
        let changes = memoryStore.changes()
        let latest = changes.map(\.sequence).max() ?? 0
        guard let snapshot = session.memorySnapshot, snapshot.compactStateID == compactStateID else {
            session.memorySnapshot = ChatSession.MemorySnapshot(
                text: currentMemory,
                compactStateID: compactStateID,
                checkedSequence: latest
            )
            sessions[index] = session
            scheduleOrdinarySessionSave(id: sessionID)
            return (currentMemory, existingMark)
        }
        guard existingMark == nil, let userMessageID, latest > snapshot.checkedSequence else {
            return (snapshot.text, existingMark)
        }
        let ownAnswers = Set(session.messages.lazy.filter { $0.role == .assistant }.map(\.id))
        let changedOutside = changes.contains { change in
            change.sequence > snapshot.checkedSequence
                && (change.isManual || change.assistantID.map { !ownAnswers.contains($0) } ?? true)
        }
        session.memorySnapshot?.checkedSequence = latest
        if changedOutside {
            session.memoryChangeMarks[userMessageID] = ChatSession.memoryChangeMarkText
        }
        sessions[index] = session
        scheduleOrdinarySessionSave(id: sessionID)
        return (snapshot.text, changedOutside ? ChatSession.memoryChangeMarkText : nil)
    }

    /// 本分支上的记忆工具记录，当时成功了、但那条记忆后来变了的，各给一句现状说明（记录 ID → 说明）。
    /// 工具记录本身是当时的原文，不改；模型据此知道该以当前长期记忆为准。
    private func memoryChangeNotes(for session: ChatSession) -> [UUID: String] {
        let records = session.activeBranchToolInteractions.filter {
            isMemoryToolName($0.name) && $0.status == .completed
        }
        guard !records.isEmpty else { return [:] }
        let changes = memoryStore.changes()
        guard !changes.isEmpty, let entries = try? memoryStore.snapshot().entries else { return [:] }
        var notes: [UUID: String] = [:]
        for record in records {
            guard let assistantID = record.assistantMessageID else { continue }
            let rows = changes.filter {
                !$0.isManual
                    && $0.assistantID == assistantID
                    && $0.variantID == record.executingAssistantVariantID
                    && $0.callID == record.callID
            }
            guard !rows.isEmpty else { continue }
            if rows.allSatisfy({ $0.undoneAt != nil }) {
                notes[record.id] = "这次改动已被撤销（用户整轮重来了那条回答）"
                continue
            }
            for row in rows where row.undoneAt == nil {
                let current = entries.first { $0.id == row.entryID }
                let stillAsLeft = row.after.map { after in current.map { Self.memoryItem($0, matches: after) } ?? false }
                    ?? (current == nil)
                guard !stillAsLeft else { continue }
                let later = changes.last {
                    $0.sequence > row.sequence && $0.entryID == row.entryID && $0.undoneAt == nil
                }
                let what = current == nil ? "删除" : "修改"
                if later?.isManual == true {
                    notes[record.id] = "这条记忆后来被用户手动\(what)了"
                } else if later != nil {
                    notes[record.id] = "这条记忆后来被另一次回答\(what)了"
                } else {
                    notes[record.id] = "这条记忆后来变了"
                }
                break
            }
        }
        return notes
    }

    /// AI 气泡下"只重写工具后面的回答"要用的东西（2026-10-04）。第 66 条起也用来从中间某一轮重来：
    /// 留到第几批工具为止，后面的思考和正文（以及后面几轮）重写。
    private struct ToolContinuationPlan {
        /// 留下的最后一批工具出现时，思考写到了第几个字（UTF-16）。这之前的思考、工具前说的话、工具那几行原样带到新版本。
        let reasoningBoundary: Int
        /// 留下的最后一批工具的调用 ID，按原来的顺序。
        let callIDs: [String]
        /// 那一批工具之前，模型那一轮说的话。
        let assistantText: String
        /// 那一轮的思考：有的服务商要求工具续轮把它原样带回去。
        let assistantReasoningText: String
        /// 留到第几轮（第 66 条，记了轮次的新记录才有）；旧记录是 nil，按思考写到哪分批。
        let keptRound: Int?
    }

    /// 交给 `startSend` 的工具续轮：模型看到的是"当时调了这些工具、拿到了这些结果"，接着往下写。
    private struct ToolContinuation {
        let assistantText: String
        let assistantReasoningText: String
        let toolCalls: [ToolCall]
        let toolResults: [ToolResult]
        /// 到这一批工具为止的思考，新写的思考接在它后面。
        let initialReasoningText: String
        /// 这一批之前的那几批（第 54 条），照样带给模型。
        let previousToolRounds: [ToolRound]
        /// 带过去了几轮（第 66 条）：接着写的是第几轮从这里往后数。
        let roundOffset: Int
    }

    /// 能不能只重写某一批工具后面的回答：留下的工具全都成功、那一批的调用和结果在档案里原样存着。
    /// `keepingRounds` 是 nil 时留到最后一批（AI 气泡下的重试，2026-10-04）；第 66 条从中间第 k 轮重来时留前 k-1 轮，
    /// 只有记了轮次的新记录能这样，且要换掉的那几轮不能用过浏览器（网页上做过的事收不回来，第 66 条⑦）。
    /// 用服务端上下文链（previous_response_id）时不行：续轮得接在当时那次调工具的响应后面，那个编号没存。
    private func toolContinuationPlan(
        for message: ChatMessage,
        in session: ChatSession,
        configuration: APIConfiguration,
        keepingRounds: Int? = nil
    ) -> ToolContinuationPlan? {
        guard message.role == .assistant,
              !message.isStreaming,
              configuration.protocolMode.supportsLocalTools,
              !configuration.usesServerSideResponsesContext,
              !interruptedToolAssistantIDs.contains(message.id),
              let variantID = message.activeAssistantVariantID else {
            return nil
        }
        let tools = message.processSegments.filter { $0.kind == .toolActivity }
        guard !tools.isEmpty, tools.allSatisfy({ $0.reasoningBoundary != nil }) else {
            return nil
        }
        let kept: [AssistantProcessSegment]
        let batch: [AssistantProcessSegment]
        let keptRound: Int?
        if tools.allSatisfy({ $0.batchIndex != nil }) {
            guard let last = keepingRounds ?? tools.compactMap(\.batchIndex).max(), last >= 1 else { return nil }
            kept = tools.filter { ($0.batchIndex ?? 0) <= last }
            batch = kept.filter { $0.batchIndex == last }
            guard !tools.contains(where: {
                ($0.batchIndex ?? 0) > last && ToolDefinition.webBrowserToolNames.contains($0.toolName ?? "")
            }) else {
                return nil
            }
            keptRound = last
        } else {
            guard keepingRounds == nil, let lastBoundary = tools.compactMap(\.reasoningBoundary).max() else { return nil }
            kept = tools
            batch = tools.filter { $0.reasoningBoundary == lastBoundary }
            keptRound = nil
        }
        guard !batch.isEmpty, kept.allSatisfy({ $0.status == .completed }),
              let boundary = batch.compactMap(\.reasoningBoundary).max() else {
            return nil
        }
        // 整条留下时看这个版本的全部工具记录（原来的规则）；从中间重来时只看留下的那几轮。
        let keptCallIDs = keepingRounds == nil ? nil : Set(kept.compactMap(\.toolCallID))
        let records = session.toolInteractions.filter {
            $0.assistantMessageID == message.id && $0.assistantVariantID == variantID
                && (keptCallIDs?.contains($0.callID) ?? true)
        }
        guard records.allSatisfy({ $0.status == .completed }) else {
            return nil
        }
        let callIDs = batch.compactMap(\.toolCallID)
        guard !callIDs.isEmpty,
              callIDs.allSatisfy({ callID in
                  records.last(where: { $0.callID == callID })?.replayCall != nil
              }) else {
            return nil
        }
        let earlier = kept.filter { segment in
            keptRound.map { (segment.batchIndex ?? 0) < $0 } ?? ((segment.reasoningBoundary ?? 0) < boundary)
        }
        let previousBoundary = earlier.compactMap(\.reasoningBoundary).max() ?? 0
        let throughLastBatch = ReasoningRounds.prefix(of: message.reasoningText, utf16Count: boundary)
        let beforeLastRound = ReasoningRounds.prefix(of: message.reasoningText, utf16Count: previousBoundary)
        return ToolContinuationPlan(
            reasoningBoundary: boundary,
            callIDs: callIDs,
            assistantText: message.processSegments.last(where: { segment in
                segment.kind == .roundText
                    && (keptRound.map { segment.batchIndex == $0 } ?? (segment.reasoningBoundary == boundary))
            })?.text ?? "",
            assistantReasoningText: throughLastBatch.hasPrefix(beforeLastRound)
                ? String(throughLastBatch.dropFirst(beforeLastRound.count))
                : throughLastBatch,
            keptRound: keptRound
        )
    }

    /// 返回 false 表示这条回答不能只重写后半段，由调用方整轮重来。
    private func retryAssistantAfterLastToolBatch(id: UUID) -> Bool {
        retryAfterToolBatch(id: id, keepingRounds: nil)
    }

    /// 第 66 条：从第 `round` 轮重来（第 2 轮起）。前面几轮原样留着；这一轮和后面几轮改过的长期记忆先撤销（设置要求时先问）。
    private func retryFromRoundUndoingMemory(id: UUID, round: Int) {
        guard canStartRegeneration(assistantID: id),
              let location = messageLocation(id: id),
              toolContinuationPlan(
                for: sessions[location.sessionIndex].messages[location.messageIndex],
                in: sessions[location.sessionIndex],
                configuration: effectiveConfiguration(for: sessions[location.sessionIndex]).providerCompatibleConfiguration,
                keepingRounds: round - 1
              ) != nil else {
            return
        }
        if settings.undoesMemoryOnRetry, let plan = memoryUndoPlan(for: id, fromRound: round) {
            if settings.asksBeforeUndoingMemory {
                pendingMemoryUndo = PendingMemoryUndo(assistantID: id, entryCount: plan.entryIDs.count, round: round)
                return
            }
            guard undoMemoryChanges(plan, assistantID: id) else { return }
        }
        retryFromRound(id: id, round: round)
    }

    @discardableResult
    private func retryFromRound(id: UUID, round: Int) -> Bool {
        retryAfterToolBatch(id: id, keepingRounds: round - 1)
    }

    private func retryAfterToolBatch(id: UUID, keepingRounds: Int?) -> Bool {
        guard let location = messageLocation(id: id) else { return false }
        let session = sessions[location.sessionIndex]
        let configuration = effectiveConfiguration(for: session).providerCompatibleConfiguration
        guard let plan = toolContinuationPlan(
            for: session.messages[location.messageIndex],
            in: session,
            configuration: configuration,
            keepingRounds: keepingRounds
        ) else {
            return false
        }
        startRetryAfterToolBatch(
            id: id,
            plan: plan,
            configuration: configuration,
            apiKeySnapshot: apiKey(for: configuration)
        )
        return true
    }

    private func startRetryAfterToolBatch(
        id: UUID,
        plan: ToolContinuationPlan,
        configuration: APIConfiguration,
        apiKeySnapshot: String
    ) {
        guard isConversationDatabaseReady,
              !isUpdatingMemory,
              let location = messageLocation(id: id),
              let userIndex = previousUserMessageIndex(
                sessionIndex: location.sessionIndex,
                before: location.messageIndex
              ),
              !isSendingOrCompacting(sessionID: sessions[location.sessionIndex].id) else {
            return
        }
        let userMessage = sessions[location.sessionIndex].messages[userIndex]
        guard canUseConfiguration(configuration, in: sessions[location.sessionIndex]) else {
            return
        }
        if let attachmentLimitError = attachmentLimitError(for: userMessage.attachments) {
            attachmentErrorMessage = attachmentLimitError
            return
        }
        guard retryImagesBelongToActiveBranch(userMessage, in: sessions[location.sessionIndex]) else {
            return
        }
        guard !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            attachmentErrorMessage = "请先在设置里填写模型名称，或通过“获取模型”添加可用模型。"
            return
        }
        var sessionSnapshot = sessions[location.sessionIndex]
        sessionSnapshot.messages = Array(sessions[location.sessionIndex].messages.prefix(upTo: userIndex))
        normalizeContextStateForSnapshot(&sessionSnapshot)
        let transmissionRequest = transmissionRequest(
            for: ChatRequest(prompt: userMessage.text, attachments: userMessage.attachments),
            configuration: configuration
        )

        var session = sessions[location.sessionIndex]
        let rollbackSession = session
        let previous = session.messages[location.messageIndex]
        guard let previousVariantID = previous.activeAssistantVariantID else { return }
        let continuationStart = location.messageIndex + 1
        var message = previous
        message.startNewAssistantVariant(
            archiving: Array(session.messages[continuationStart...]),
            forkRound: plan.keptRound.map { $0 + 1 }
        )
        // 新版本先带上留下的那几轮：思考、工具前说的话、工具那几行。只有这之后的思考和正文重写。
        message.reasoningText = ReasoningRounds.prefix(
            of: previous.reasoningText,
            utf16Count: plan.reasoningBoundary
        )
        message.processSegments = previous.processSegments.filter { segment in
            plan.keptRound.map { (segment.batchIndex ?? 0) <= $0 }
                ?? ((segment.reasoningBoundary ?? 0) <= plan.reasoningBoundary)
        }
        message.toolUserMessages = previous.toolUserMessages
        message.isStreaming = false
        message.statusText = assistantStatusText(for: .waiting)
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        session.messages.removeSubrange(continuationStart...)
        guard let variantID = message.activeAssistantVariantID else { return }

        // 工具记录也挂到新版本名下（属于哪个版本就给哪个），模型在新版本里照样查得到；
        // 结果里自带的编号换成新记录的编号，免得模型拿旧版本的编号去查、被拒。从中间重来时只带留下那几轮的。
        let keptCallIDs = plan.keptRound == nil ? nil : Set(message.processSegments.compactMap(\.toolCallID))
        var replay: [String: (call: ToolCall, result: ToolResult)] = [:]
        let now = Date()
        for record in rollbackSession.toolInteractions where
            record.assistantMessageID == id && record.assistantVariantID == previousVariantID
                && (keptCallIDs?.contains(record.callID) ?? true) {
            var copy = record
            copy.id = UUID()
            copy.originAssistantVariantID = record.executingAssistantVariantID
            copy.assistantVariantID = variantID
            guard let anchor = record.branchAnchorMessageID,
                  let fingerprint = session.toolInteractionBranchFingerprint(through: anchor),
                  let reference = try? session.referenceLedger.registerTool(
                    targetUUID: copy.id,
                    messageID: anchor,
                    createdAt: now
                  ) else {
                return
            }
            copy.branchFingerprint = fingerprint
            if let previousReference = rollbackSession.referenceLedger.entry(targetUUID: record.id, type: .tool) {
                copy.output = replacingToolReference(
                    previousReference.shortID,
                    with: reference.shortID,
                    in: copy.output
                )
            }
            session.toolInteractions.append(copy)
            if let call = copy.replayCall {
                replay[call.id] = (call, ToolResult(toolCallID: call.id, name: call.name, content: copy.output))
            }
        }
        var batch = plan.callIDs.compactMap { replay[$0] }
        guard batch.count == plan.callIDs.count else { return }
        // 重放的是当时的原样结果；那条记忆后来被撤销或改过的，结果里附一句现状说明。
        let notes = memoryChangeNotes(for: session)
        let notesByCallID = Dictionary(
            session.toolInteractions.compactMap { record in
                record.assistantMessageID == id && record.assistantVariantID == variantID
                    ? notes[record.id].map { (record.callID, $0) }
                    : nil
            },
            uniquingKeysWith: { first, _ in first }
        )
        for index in batch.indices {
            guard let note = notesByCallID[batch[index].call.id] else { continue }
            batch[index].result.content = addingMemoryStateNote(note, to: batch[index].result.content)
        }
        // 这一批之前的那几批也带上（第 54 条），结果同样附上记忆现状。
        let previousToolRounds = session.archivedToolRounds(for: message)
            .filter { entry in
                plan.keptRound.map { (entry.round ?? 0) < $0 } ?? ((entry.boundary ?? 0) < plan.reasoningBoundary)
            }
            .map { entry in
                var round = entry.toolRound
                for index in round.toolResults.indices {
                    guard let note = notesByCallID[round.toolResults[index].toolCallID] else { continue }
                    round.toolResults[index].content = addingMemoryStateNote(note, to: round.toolResults[index].content)
                }
                return round
            }

        invalidateModelContextState(for: &session)
        touchSession(&session)
        sessions[location.sessionIndex] = session
        selectedSessionID = session.id

        startSend(
            request: transmissionRequest,
            sessionSnapshot: sessionSnapshot,
            generationStartSession: session,
            configurationSnapshot: configuration,
            apiKeySnapshot: apiKeySnapshot,
            userMessageID: userMessage.id,
            assistantID: id,
            rollbackSession: rollbackSession,
            toolContinuation: ToolContinuation(
                assistantText: plan.assistantText,
                assistantReasoningText: plan.assistantReasoningText,
                toolCalls: batch.map(\.call),
                toolResults: batch.map(\.result),
                initialReasoningText: message.reasoningText,
                previousToolRounds: previousToolRounds,
                roundOffset: plan.keptRound ?? previousToolRounds.count + 1
            )
        )
    }

    private func addingMemoryStateNote(_ note: String, to content: String) -> String {
        guard let data = content.data(using: .utf8),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return content
        }
        object["memory_state"] = note
        guard let encoded = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let updated = String(data: encoded, encoding: .utf8) else {
            return content
        }
        return updated
    }

    /// 工具结果里自带的档案编号（`tool_ref`，或已有 `tool_ref` 时的 `interaction_ref`）换成新编号。
    private func replacingToolReference(_ old: String, with new: String, in content: String) -> String {
        guard let data = content.data(using: .utf8),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return content
        }
        var changed = false
        for key in ["interaction_ref", "tool_ref"] where object[key] as? String == old {
            object[key] = new
            changed = true
        }
        guard changed,
              let encoded = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let updated = String(data: encoded, encoding: .utf8) else {
            return content
        }
        return updated
    }

    private func retryUserMessage(id: UUID) {
        guard isConversationDatabaseReady,
              !isUpdatingMemory,
              let location = messageLocation(id: id),
              sessions[location.sessionIndex].messages[location.messageIndex].role == .user else {
            return
        }
        guard !isSendingOrCompacting(sessionID: sessions[location.sessionIndex].id) else {
            return
        }

        if let assistantIndex = nextAssistantMessageIndex(sessionIndex: location.sessionIndex, after: location.messageIndex) {
            retryAssistantMessage(id: sessions[location.sessionIndex].messages[assistantIndex].id)
            return
        }

        let userMessage = sessions[location.sessionIndex].messages[location.messageIndex]
        let configuration = effectiveConfiguration(for: sessions[location.sessionIndex]).providerCompatibleConfiguration
        guard canUseConfiguration(configuration, in: sessions[location.sessionIndex]) else {
            return
        }
        if let attachmentLimitError = attachmentLimitError(for: userMessage.attachments) {
            attachmentErrorMessage = attachmentLimitError
            return
        }
        guard retryImagesBelongToActiveBranch(
            userMessage,
            in: sessions[location.sessionIndex]
        ) else {
            return
        }
        let request = ChatRequest(prompt: userMessage.text, attachments: userMessage.attachments)
        var sessionSnapshot = sessions[location.sessionIndex]
        sessionSnapshot.messages = Array(sessions[location.sessionIndex].messages.prefix(upTo: location.messageIndex))
        normalizeContextStateForSnapshot(&sessionSnapshot)

        guard !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            attachmentErrorMessage = "请先在设置里填写模型名称，或通过“获取模型”添加可用模型。"
            return
        }
        let apiKeySnapshot = apiKey(for: configuration)
        let transmissionRequest = transmissionRequest(for: request, configuration: configuration)
        let assistantMessage = ChatMessage(
            role: .assistant,
            text: "",
            isStreaming: false,
            statusText: assistantStatusText(for: .waiting)
        )

        var session = sessions[location.sessionIndex]
        let rollbackSession = session
        if location.messageIndex + 1 < sessions[location.sessionIndex].messages.endIndex {
            session.messages.removeSubrange((location.messageIndex + 1)...)
        }
        session.messages.append(assistantMessage)
        invalidateModelContextState(for: &session)
        touchSession(&session)
        sessions[location.sessionIndex] = session
        selectedSessionID = session.id

        startSend(
            request: transmissionRequest,
            sessionSnapshot: sessionSnapshot,
            generationStartSession: session,
            configurationSnapshot: configuration,
            apiKeySnapshot: apiKeySnapshot,
            userMessageID: userMessage.id,
            assistantID: assistantMessage.id,
            rollbackSession: rollbackSession
        )
    }

    private func attachmentLimitError(for attachments: [ChatAttachment]) -> String? {
        var totalBytes = 0
        for attachment in attachments where !attachment.isInConversationFolder {
            guard !attachment.isMissing else {
                return attachment.kind == .image
                    ? "这条消息中的图片已丢失，请重新上传后再试。"
                    : "这条消息中的附件已丢失，请重新添加后再试。"
            }
            guard let data = attachment.rawData else {
                return "附件数据损坏，请重新添加后再试。"
            }
            let isPDF = attachment.isPDFAttachment || ChatAttachment.dataLooksLikePDF(data)
            let isImage = !isPDF && (attachment.kind == .image || detectedImageMIMEType(in: data) != nil)
            let singleLimit = isImage
                ? ChatAttachment.maxHistoryImageByteCount
                : ChatAttachment.maxAttachmentByteCount
            guard data.count <= singleLimit else {
                return isImage ? "单张图片暂限 4 MiB" : "单个附件暂限 10 MiB"
            }
            totalBytes += data.count
            guard totalBytes <= ChatAttachment.maxPendingByteCount else {
                return "待发送附件总大小暂限 25 MiB"
            }
        }
        return nil
    }

    private func retryImagesBelongToActiveBranch(
        _ userMessage: ChatMessage,
        in session: ChatSession
    ) -> Bool {
        let imageIDs = Set(
            userMessage.attachments
                .filter { $0.kind == .image }
                .map(\.id)
        )
        guard !imageIDs.isEmpty else {
            return true
        }
        guard imageIDs.isSubset(of: session.activeBranchImageAttachmentIDs) else {
            attachmentErrorMessage = "这条消息中的图片属于当前未选中的回答分支。请切回原分支后重试，或重新上传图片。"
            return false
        }
        return true
    }

    private func canSendSelectedConversation() -> Bool {
        guard let session = selectedSession else {
            return false
        }
        return canUseConfiguration(currentConversationConfiguration, in: session)
    }

    func canUseConfigurationInSelectedConversation(_ configuration: APIConfiguration) -> Bool {
        guard let session = selectedSession else {
            return true
        }
        return canUseConfiguration(configuration, in: session)
    }

    func canUseConfiguration(_ configuration: APIConfiguration, in session: ChatSession) -> Bool {
        let normalized = configuration.providerCompatibleConfiguration
        guard normalized.hasSelectedRequestFormat else {
            attachmentErrorMessage = "请先在模型配置中选择请求格式。"
            return false
        }
        guard normalized.protocolMode == .dashScopeChat,
              session.activeBranchImageAttachments.contains(where: { !$0.isMissing }) else {
            return true
        }
        attachmentErrorMessage = "当前会话已经包含图片，不能切换或使用 DashScope 文本生成兼容格式。请保留原请求格式，或改用 DashScope 多模态生成兼容格式新建/继续会话。"
        return false
    }

    /// 根据「探测结果 + 发送模式 + 协议适用性」决定每个参数带不带，
    /// 生成本次请求的参数计划。挂在 ChatRequest 上传给各 client 的 makeBody。
    func resolveParameterPlan(for configuration: APIConfiguration) -> ResolvedParameterPlan {
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(configID: normalized.id, baseURL: normalized.baseURL, protocolMode: normalized.protocolMode, model: normalized.model)
        let mode = normalized.protocolMode
        let featureCapability = featureCapability(for: normalized)

        // 第 111 条：不传入就一个都不发；手动指定只看对话设置里开没开，不看探测结果；自动探测照旧。
        // Claude 格式的最大输出长度协议必填，这里不发时由 AnthropicAPIClient 按表补上（第 112 条）。
        func shouldSend(_ parameter: ModelParameter) -> Bool {
            guard parameter.isApplicable(to: mode) else {
                return false
            }
            let cap = parameterSupport.capability(key, parameter)
            switch settings.parameterProbeMode {
            case .omitted:
                return false
            case .manual, .forced:   // "强制发送"只给图片用，参数这里当手动指定
                return cap.override == .manual
            case .automatic:
                return cap.shouldSend
            }
        }

        let reasoningCapability = parameterSupport.capability(key, .reasoningEffort)
        let selectedEffort = selectedReasoningEffort(
            for: normalized,
            capability: reasoningCapability,
            featureCapability: featureCapability
        )
        let reasoningRequest: ResolvedReasoningRequest? = selectedEffort.flatMap { effort in
            guard effort == .none
                    || effort == .on
                    || effort == .auto
                    || featureCapability.reasoningEffortState(effort) == .supported else {
                return nil
            }
            return resolvedReasoningRequest(
                for: normalized,
                effort: effort,
                featureCapability: featureCapability
            )
        }

        var plan = ResolvedParameterPlan(
            temperature: shouldSend(.temperature) ? configuration.temperature : nil,
            topP: shouldSend(.topP) ? configuration.topP : nil,
            topK: shouldSend(.topK) && configuration.topK > 0 ? configuration.topK : nil,
            minP: shouldSend(.minP) && configuration.minP > 0 ? configuration.minP : nil,
            // 第 159 条：对话设置里的"最大输出长度"优先；没填就看模型页手动填的最大输出，都没有就不发（Claude 格式另补）。
            maxTokens: shouldSend(.maxTokens) && configuration.maxTokens > 0
                ? configuration.maxTokens
                : configuration.manualMaxOutputTokens > 0 ? configuration.manualMaxOutputTokens : nil,
            frequencyPenalty: shouldSend(.frequencyPenalty) ? configuration.frequencyPenalty : nil,
            presencePenalty: shouldSend(.presencePenalty) ? configuration.presencePenalty : nil,
            reasoningEffort: reasoningRequest == nil ? nil : selectedEffort?.rawValue,
            reasoningRequest: reasoningRequest
        )
        plan.explicitCache = settings.explicitPromptCacheEnabled
        return plan
    }

    /// 把界面上的四类思考选择转换为一个安全的请求值。普通参数沿用
    /// `ParameterOverride.shouldSend`；思考参数不能再用同一套“自动/手动/关闭”
    /// 菜单，因为 `.none` 是需要发送给部分服务商的关闭字段，而不是简单省略。
    private func selectedReasoningEffort(
        for configuration: APIConfiguration,
        capability: ParameterCapability,
        featureCapability: ModelFeatureCapability
    ) -> ReasoningEffort? {
        guard ModelParameter.reasoningEffort.isApplicable(to: configuration.protocolMode) else {
            return nil
        }

        let kind = featureCapability.reasoningControlKind
        guard kind != .nonThinking, kind != .unconfirmed else {
            return nil
        }

        let storedEffort = ReasoningEffort(rawValue: configuration.reasoningEffort)

        switch kind {
        case .toggle, .toggleWithEffort:
            let enabledEffort = featureCapability.preferredReasoningEnableEffort
            // 旧版本的“关闭”保存为 `.off`。如果当前端点确认有独立关闭字段，
            // 将它安全地迁移为 `.none`；没有确认时仍不发送猜测字段。
            if capability.override == .off || storedEffort == ReasoningEffort.none {
                return featureCapability.hasConfirmedReasoningDisable
                    ? ReasoningEffort.none
                    : nil
            }
            // 新控件没有“自动”这一档：界面显示“开启”时，请求也必须采用当前
            // 策略已经确认的 on/auto 开启值，不能只在界面上看起来已开启。
            if capability.override == .auto {
                return enabledEffort
            }
            if let storedEffort,
               storedEffort.isNamedReasoningLevel,
               featureCapability.reasoningEffortState(storedEffort) == .supported {
                return storedEffort
            }
            if storedEffort == .auto,
               featureCapability.reasoningEffortState(.auto) == .supported {
                return .auto
            }
            // 手动模式但历史值已经不属于当前模型时，使用“开启 + 默认等级”，
            // 不把旧模型的等级直接发给新模型。
            return enabledEffort

        case .thinkingOnly:
            if capability.override == .auto || capability.override == .off {
                // 只有服务商明确提供 auto 字段时才发送它；其它策略的自动模式
                // 用省略字段表示，让服务商使用自身默认行为。
                return featureCapability.reasoningEffortState(.auto) == .supported
                    ? .auto
                    : nil
            }
            if let storedEffort,
               storedEffort.isNamedReasoningLevel,
               featureCapability.reasoningEffortState(storedEffort) == .supported {
                return storedEffort
            }
            // “手动选择”只对应明确支持的命名等级。旧值是 auto/on 或已经不属于
            // 当前模型时，回退到第一个已确认等级；没有等级的始终开启模型才使用
            // 内部 `.on` 标记并保持服务商默认行为。
            return featureCapability.supportedReasoningLevels.first ?? .on

        case .nonThinking, .unconfirmed:
            return nil
        }
    }

    func resolvedReasoningRequest(
        for configuration: APIConfiguration,
        effort: ReasoningEffort,
        featureCapability: ModelFeatureCapability
    ) -> ResolvedReasoningRequest? {
        let strategy = effort == .none
            ? featureCapability.effectiveReasoningDisabledStrategy
            : featureCapability.effectiveReasoningRequestStrategy
        if let strategy {
            if let catalog = configuration.reasoningRequestCatalogEntry,
               catalog.strategy == strategy {
                return catalog.resolvedRequest(for: effort)
            }
            return ReasoningRequestResolver.resolve(strategy: strategy, effort: effort)
        }
        if effort == .none {
            guard let catalog = configuration.reasoningRequestCatalogEntry,
                  catalog.verifiedEfforts?.contains(.none) == true else {
                return nil
            }
            return catalog.resolvedRequest(for: effort)
        }
        return configuration.reasoningRequestCatalogEntry?.resolvedRequest(for: effort)
    }

    // MARK: - Send orchestration

    private func startSend(
        request: ChatRequest,
        sessionSnapshot: ChatSession,
        generationStartSession: ChatSession,
        configurationSnapshot: APIConfiguration,
        apiKeySnapshot: String,
        userMessageID: UUID?,
        assistantID: UUID,
        rollbackSession: ChatSession,
        composerDraftSnapshot: ComposerDraftSnapshot? = nil,
        shouldStartAutomaticTitle: Bool = false,
        toolContinuation: ToolContinuation? = nil
    ) {
        var request = request
        // 第 154 条：这条消息随附的图写上编号，和以后作为历史发的一样（`ModelContextBuilder`）。
        request.prompt = ChatSession.appendingImageReferences(
            to: request.prompt,
            attachments: request.attachments,
            ledger: sessionSnapshot.referenceLedger
        )
        if let toolContinuation {
            // 只重写工具后面的回答：请求里带上当时那批工具的调用和结果，模型接着往下写，工具不再执行。
            request.toolAssistantText = toolContinuation.assistantText
            request.toolAssistantReasoningText = toolContinuation.assistantReasoningText
            request.toolCalls = toolContinuation.toolCalls
            request.toolResults = toolContinuation.toolResults
            request.previousToolRounds = toolContinuation.previousToolRounds
        }
        persistence.saveLastRequestConversationSettings(
            ConversationSettings(
                configuration: configurationSnapshot,
                advancedToolsEnabled: sessionSnapshot.conversationSettings?.advancedToolsEnabled ?? false
            )
        )
        let persistentMemoryEnabled = longTermMemoryEnabled(in: sessionSnapshot)
        let memoryText = persistentMemoryEnabled ? ((try? memoryStore.load()) ?? "") : ""
        // 第 66 条④：这次开始时回答里已经带着什么（从中间某一轮重来时，前几轮是带过来的）。
        // 失败时据此判断这一轮出没出字，自动重试也只退回到这里。
        let attemptStart = RetryAttemptStart(
            reasoningText: toolContinuation?.initialReasoningText ?? "",
            segmentCount: message(id: assistantID).map(Self.generatedSegmentCount) ?? 0
        )
        guard let sendID = registerSendOperation(
            sessionID: sessionSnapshot.id,
            assistantID: assistantID
        ) else {
            return
        }
        sendStorageErrorMessages.removeValue(forKey: sessionSnapshot.id)
        compactionNotices.removeValue(forKey: sessionSnapshot.id)
        generationStartPendingSendIDs[sessionSnapshot.id] = sendID
        let task = Task { [weak self] in
            guard let self else {
                return
            }

            beginSendBackgroundTask(for: sessionSnapshot.id, sendID: sendID)
            let generationStartFailure = await beginGenerationPersistence(
                session: generationStartSession,
                assistantID: assistantID
            )
            if generationStartPendingSendIDs[sessionSnapshot.id] == sendID {
                generationStartPendingSendIDs.removeValue(forKey: sessionSnapshot.id)
            }
            if activeSendIDs[sessionSnapshot.id] != sendID || Task.isCancelled {
                if generationStartFailure != nil {
                    // A stop tapped during the storage gate already removed
                    // the send lease. If no replacement send owns this
                    // session, still restore the pre-send timeline when the
                    // gate itself failed.
                    if activeSendIDs[sessionSnapshot.id] == nil {
                        restoreFailedGenerationStartTimeline(
                            sessionID: sessionSnapshot.id,
                            generationStartSession: generationStartSession,
                            rollbackSession: rollbackSession
                        )
                    }
                } else {
                    if pendingInterruptedToolCancellationIDs.remove(assistantID) == nil {
                        _ = await finishGenerationPersistenceIfNeededAsync(
                            assistantID: assistantID,
                            sessionID: sessionSnapshot.id,
                            status: ConversationDatabase.GenerationStatus.cancelled
                        )
                    }
                }
                finishSendOperation(sessionID: sessionSnapshot.id, sendID: sendID)
                return
            }
            if let generationStartFailure {
                handleGenerationStartFailure(
                    sessionID: sessionSnapshot.id,
                    sendID: sendID,
                    generationStartSession: generationStartSession,
                    rollbackSession: rollbackSession,
                    failure: generationStartFailure
                )
                finishSendOperation(sessionID: sessionSnapshot.id, sendID: sendID)
                return
            }
            if let composerDraftSnapshot {
                clearComposerDraftIfUnchanged(composerDraftSnapshot)
            }
            if shouldStartAutomaticTitle {
                firstResponseTitleGenerationAssistantIDs.insert(assistantID)
                scheduleAutomaticTitleGeneration(for: sessionSnapshot.id)
            }
            scheduleStreamingPersistence(for: sessionSnapshot.id)
            defer {
                // cancelSend() already stops the cancelled operation's timer.
                // If the user immediately starts another send in this session,
                // the old task must not cancel the replacement timer while it
                // unwinds.
                if activeSendIDs[sessionSnapshot.id] == sendID {
                    stopStreamingPersistence(for: sessionSnapshot.id)
                    let stillStreaming = messageLocation(id: assistantID).map {
                        sessions[$0.sessionIndex].messages[$0.messageIndex].isStreaming
                    } ?? false
                    if stillStreaming {
                        finishGenerationPersistenceIfNeeded(
                            assistantID: assistantID,
                            sessionID: sessionSnapshot.id,
                            status: ConversationDatabase.GenerationStatus.interrupted
                        )
                    }
                }
                if activeSendIDs[sessionSnapshot.id] == nil || activeSendIDs[sessionSnapshot.id] == sendID {
                    pendingInterruptedToolCancellationIDs.remove(assistantID)
                    activeToolBatchCheckpoints.removeValue(forKey: assistantID)
                    firstResponseTitleGenerationAssistantIDs.remove(assistantID)
                }
                finishSendOperation(sessionID: sessionSnapshot.id, sendID: sendID)
            }

            var requestConfiguration = configurationSnapshot
            let maxRetries = max(0, settings.autoRetryCount)
            var retryCount = 0
            var compactedSnapshotForRetry: ChatSession?
            // 第 104 条：记忆改动说明每次都接在原来的这句后面，重试不会叠两遍。
            let unmarkedPrompt = request.prompt
            // 第 79 条：服务商说太大以后压过一次了（只压一次）。
            var compactedAfterTooLarge = false

            while true {
                do {
                try checkSendCancellation(sendID)
                let probedConfiguration = await preflightContextWindowIfNeeded(
                    configuration: configurationSnapshot,
                    apiKey: apiKeySnapshot
                )
                requestConfiguration = probedConfiguration
                try checkSendCancellation(sendID)

                request.parameterPlan = resolveParameterPlan(for: probedConfiguration)
                let capabilityProbeConfiguration = probedConfiguration
                scheduleParameterProbeIfNeeded(
                    for: capabilityProbeConfiguration,
                    model: capabilityProbeConfiguration.model
                )

                let shouldAutoCompact = !compactedAfterTooLarge && shouldAutoCompactForSend(
                    sessionSnapshot: sessionSnapshot,
                    configuration: probedConfiguration,
                    request: request,
                    apiKey: apiKeySnapshot
                )
                let isToolCompatibleProtocol = probedConfiguration.protocolMode.supportsLocalTools
                let willOfferMemoryTools = persistentMemoryEnabled && isToolCompatibleProtocol
                let shouldStream = shouldStreamResponse(
                    configuration: probedConfiguration
                ) && !shouldAutoCompact

                // 第 109 条：压缩写在回答的过程行里（`compactSessionIfNeededBeforeSend` 加那一行），下面灰字照常写等结果的那句（第 147 条起是"正在思考"）。
                if retryCount == 0 {
                    updateAssistantStatus(id: assistantID, phase: .waiting)
                }

                let effectiveSessionSnapshot: ChatSession
                if shouldAutoCompact, compactedSnapshotForRetry == nil {
                    let compacted = await compactSessionIfNeededBeforeSend(
                        sessionSnapshot: sessionSnapshot,
                        configurationSnapshot: probedConfiguration,
                        request: request,
                        apiKeySnapshot: apiKeySnapshot,
                        assistantID: assistantID
                    )
                    compactedSnapshotForRetry = compacted
                    effectiveSessionSnapshot = compacted
                } else if let compactedSnapshotForRetry {
                    // 重试轮复用首次已压缩快照，不再调用压缩 API，也不重复
                    // 建立服务端上下文链。
                    effectiveSessionSnapshot = compactedSnapshotForRetry
                } else {
                    effectiveSessionSnapshot = sessionSnapshot
                }
                let responsesContextWriteLease = makeResponsesContextWriteLease(
                    generationStartSession: generationStartSession,
                    requestSessionSnapshot: effectiveSessionSnapshot,
                    userMessageID: userMessageID,
                    assistantMessageID: assistantID,
                    sendID: sendID
                )

                // 第 104 条：发给模型的记忆这段对话里固定一份（压缩后重拍）；对话外改了，这条用户消息最后附一句说明。
                let memoryContext = persistentMemoryEnabled
                    ? prepareMemoryContext(
                        sessionID: sessionSnapshot.id,
                        compactStateID: effectiveSessionSnapshot.activeCompactState?.id,
                        userMessageID: userMessageID,
                        currentMemory: memoryText
                    )
                    : (snapshot: "", mark: nil)
                request.prompt = memoryContext.mark.map {
                    ChatSession.appendingMemoryChangeMark($0, to: unmarkedPrompt)
                } ?? unmarkedPrompt

                let retrievalEnabled = effectiveSessionSnapshot.activeCompactState != nil
                // 工具续轮时这一轮的工具记录挂在回答上，不在请求快照里（快照只到用户那条），照样开放回查。
                let advancedToolsEnabled = effectiveSessionSnapshot.conversationSettings?.advancedToolsEnabled == true
                    && isToolCompatibleProtocol
                let effectiveToolHistoryEnabled = shouldOfferToolHistoryLookup(
                    session: effectiveSessionSnapshot,
                    isToolCompatibleProtocol: isToolCompatibleProtocol,
                    otherToolsOffered: willOfferMemoryTools || advancedToolsEnabled
                ) || (toolContinuation != nil && isToolCompatibleProtocol)
                let readImageEnabled = shouldOfferReadImage(
                    session: effectiveSessionSnapshot,
                    configuration: probedConfiguration
                )
                let willUseToolLoop = isToolCompatibleProtocol
                    && (willOfferMemoryTools || advancedToolsEnabled || retrievalEnabled || effectiveToolHistoryEnabled || readImageEnabled
                        || toolContinuation != nil)
                let canSendPDFDerivedImages = canTransmitPDFDerivedImages(for: probedConfiguration)
                let modelContext = modelContextBuilder.build(
                    request: request,
                    session: effectiveSessionSnapshot,
                    configuration: probedConfiguration,
                    apiKey: apiKeySnapshot,
                    memoryText: memoryContext.snapshot,
                    memoryEnabled: persistentMemoryEnabled,
                    toolsEnabled: willOfferMemoryTools,
                    advancedToolsEnabled: advancedToolsEnabled,
                    loadedSkills: effectiveSessionSnapshot.loadedSkills(currentAssistantID: assistantID),
                    retrievalEnabled: retrievalEnabled,
                    toolHistoryEnabled: effectiveToolHistoryEnabled,
                    readImageEnabled: readImageEnabled,
                    canSendPDFDerivedImages: canSendPDFDerivedImages
                )
                // 第 152 条：不带工具的备用那份只在工具循环用不了时才用，用到再做（`sendWithMemoryTools` 的
                // `fallbackModelContext`）；原来每次发送都先做好，等于把整份上下文多重建一遍。按这一刻的值做，内容和原来一样。
                let makeFallbackModelContext = { [modelContextBuilder, request, effectiveSessionSnapshot, probedConfiguration,
                                                  apiKeySnapshot, memoryText = memoryContext.snapshot, persistentMemoryEnabled] in
                    willUseToolLoop
                        ? modelContextBuilder.build(
                            request: request,
                            session: effectiveSessionSnapshot,
                            configuration: probedConfiguration,
                            apiKey: apiKeySnapshot,
                            memoryText: memoryText,
                            memoryEnabled: persistentMemoryEnabled,
                            toolsEnabled: false,
                            advancedToolsEnabled: false,
                            retrievalEnabled: false,
                            toolHistoryEnabled: false,
                            readImageEnabled: false,
                            canSendPDFDerivedImages: canSendPDFDerivedImages
                        )
                        : modelContext
                }

                if shouldStream && !willUseToolLoop {
                    var attemptRequest = request
                    var lastStreamingError: Error?

                    for _ in 0...2 {
                        let accumulated = StreamingPersistenceSnapshot()
                        streamingPersistenceSnapshots[assistantID] = accumulated
                        var responseID: String?
                        var tokenUsage: ClientTokenUsage?
                        var streamedDeltaCount = 0

                        do {
                            try checkSendCancellation(sendID)
                            for try await event in client.stream(
                                request: attemptRequest,
                                session: effectiveSessionSnapshot,
                                configuration: probedConfiguration,
                                apiKey: apiKeySnapshot,
                                modelContext: modelContext
                            ) {
                                try checkSendCancellation(sendID)
                                switch event {
                                case let .textDelta(delta):
                                    accumulated.appendText(delta)
                                case let .reasoningDelta(delta):
                                    accumulated.appendReasoning(delta)
                                case let .responseID(id):
                                    responseID = id
                                    continue
                                case let .tokenUsage(usage):
                                    tokenUsage = usage
                                    continue
                                case .toolCall:
                                    continue
                                }
                                updateAssistantMessageIfNeeded(
                                    id: assistantID,
                                    snapshot: accumulated
                                )
                                streamedDeltaCount += 1
                                if streamedDeltaCount.isMultiple(of: 8) {
                                    await Task.yield()
                                    try checkSendCancellation(sendID)
                                }
                            }
                            try checkSendCancellation(sendID)

                            if accumulated.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               accumulated.reasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                throw APIError.emptyResponse
                            } else {
                                updateAssistantMessage(
                                    id: assistantID,
                                    text: accumulated.text,
                                    reasoningText: accumulated.reasoningText,
                                    isStreaming: true
                                )
                                UsageLedger.finishStreamInBackground(
                                    usage: tokenUsage,
                                    hadToolCalls: false,
                                    configuration: probedConfiguration,
                                    sessionID: sessionSnapshot.id,
                                    request: attemptRequest,
                                    modelContext: modelContext,
                                    tools: []
                                )
                                finishAssistantMessage(
                                    id: assistantID,
                                    responseID: responseID,
                                    tokenUsage: tokenUsage,
                                    contextTokenCount: tokenUsage?.contextTokenCount(
                                        hasReasoningContent: !accumulated.reasoningText
                                            .trimmingCharacters(in: .whitespacesAndNewlines)
                                            .isEmpty
                                    ),
                                    configurationSnapshot: probedConfiguration,
                                    apiKeySnapshot: apiKeySnapshot,
                                    writeLease: responsesContextWriteLease
                                )
                                return
                            }
                        } catch {
                            guard activeSendIDs[sessionSnapshot.id] == sendID else {
                                return
                            }
                            lastStreamingError = error

                            if isLikelyBackgroundInterruption(error) {
                                updateAssistantInterrupted(
                                    id: assistantID,
                                    partialText: accumulated.text,
                                    partialReasoningText: accumulated.reasoningText,
                                    reason: .background
                                )
                                return
                            } else if isCancellation(error) {
                                updateAssistantInterrupted(
                                    id: assistantID,
                                    partialText: accumulated.text,
                                    partialReasoningText: accumulated.reasoningText,
                                    reason: .cancelled
                                )
                                return
                            }

                            if accumulated.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               accumulated.reasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               retryStreamingRequestAfterParameterRejection(
                                error,
                                request: &attemptRequest,
                                configuration: probedConfiguration
                               ) {
                                continue
                            }

                            throw error
                        }
                    }

                    throw lastStreamingError ?? APIError.invalidResponse
                } else {
                        do {
                            try checkSendCancellation(sendID)
                            try await sendWithoutStreaming(
                                request: request,
                                sessionSnapshot: effectiveSessionSnapshot,
                                configurationSnapshot: probedConfiguration,
                                apiKeySnapshot: apiKeySnapshot,
                                userMessageID: userMessageID,
                                assistantID: assistantID,
                                modelContext: modelContext,
                                fallbackModelContext: makeFallbackModelContext(),
                                memoryToolsEnabled: willOfferMemoryTools,
                                advancedToolsEnabled: advancedToolsEnabled,
                                toolHistoryEnabled: effectiveToolHistoryEnabled,
                                sendID: sendID,
                                responsesContextWriteLease: responsesContextWriteLease,
                                initialReasoningText: toolContinuation?.initialReasoningText ?? "",
                                initialRound: toolContinuation?.roundOffset ?? 0
                        )
                    } catch {
                        guard activeSendIDs[sessionSnapshot.id] == sendID else {
                            return
                        }
                        if isLikelyBackgroundInterruption(error) {
                            updateAssistantInterrupted(id: assistantID, partialText: "", reason: .background)
                        } else if isCancellation(error) {
                            updateAssistantInterrupted(id: assistantID, partialText: "", reason: .cancelled)
                        } else {
                            throw error
                        }
                    }
                    // 非流式 / 工具循环成功（或后台中断、取消已在上面就地收敛）后
                    // 必须退出 while 重试循环。子函数 sendWithoutStreaming 内部的
                    // return 只能结束它自己，退不出这个外层循环；缺了出口时循环体正常
                    // 收尾后会回到开头把同一请求重发一次，表现为“答完后立刻重新输出、
                    // 且暂停键点不动”。真正的失败仍在上面 throw 到外层 catch 走重试。
                    return
                }
                } catch {
                    guard activeSendIDs[sessionSnapshot.id] == sendID else {
                        return
                    }
                    if isLikelyBackgroundInterruption(error) {
                        updateAssistantInterrupted(id: assistantID, partialText: "", reason: .background)
                        break
                    }
                    if isCancellation(error) {
                        updateAssistantInterrupted(id: assistantID, partialText: "", reason: .cancelled)
                        break
                    }
                    if let streamFailure = error as? ToolStreamFailure {
                        updateAssistantAfterToolStreamFailure(id: assistantID, failure: streamFailure)
                        break
                    }
                    // A terminal assistant message must never be sent again.
                    // This closes the narrow window where a persistence or
                    // post-response error could bubble into the retry catch
                    // after the response was already committed.
                    if assistantMessageHasCompleted(id: assistantID) {
                        break
                    }
                    // Retrying after visible output would clear the partial
                    // answer in prepareForRetry() and make the user watch the
                    // response start over. Preserve the partial answer and
                    // surface the failure so a manual retry remains available.
                    // 已经过了这次的第一轮（工具做过了）也算：后面几轮的失败在工具循环里按轮重试过了。
                    if assistantMessageHasGeneratedOutput(id: assistantID, since: attemptStart) {
                        learnFallbackContextWindowIfNeeded(from: error, configuration: requestConfiguration)
                        updateAssistantError(id: assistantID, error: error)
                        break
                    }
                    // 第 79 条：服务商说太大（请求体或上下文超了）——先不给用户看，压缩一次前面的聊天再发
                    // （用户："发送后若返回过大 不显示 转到压缩"）。已经压过（发前真压成了也算）还是太大，就停下报错，
                    // 不再原样重试，免得一直压、一直花钱。发前想压没压成（压缩请求失败），这里照样压一次。
                    if RequestSizeErrorClassifier.isTooLarge(error) {
                        learnFallbackContextWindowIfNeeded(from: error, configuration: requestConfiguration)
                        var outcome = RequestTooLargeError.Outcome.stillTooLarge
                        let compactedBeforeSend = compactedSnapshotForRetry.map {
                            $0.activeCompactState?.id != sessionSnapshot.activeCompactState?.id
                        } ?? false
                        if !compactedAfterTooLarge, !compactedBeforeSend {
                            compactedAfterTooLarge = true
                            let attempt = await compactAfterRequestTooLarge(
                                sessionSnapshot: sessionSnapshot,
                                configuration: requestConfiguration,
                                request: request,
                                apiKey: apiKeySnapshot,
                                assistantID: assistantID
                            )
                            if case let .compacted(compacted) = attempt {
                                compactedSnapshotForRetry = compacted
                                continue
                            }
                            if case let .skipped(reason) = attempt {
                                outcome = reason
                            }
                        }
                        updateAssistantError(
                            id: assistantID,
                            error: RequestTooLargeError(underlying: error, outcome: outcome)
                        )
                        break
                    }
                    guard retryCount < maxRetries, shouldAutoRetry(error) else {
                        learnFallbackContextWindowIfNeeded(from: error, configuration: requestConfiguration)
                        updateAssistantError(id: assistantID, error: error)
                        break
                    }
                    retryCount += 1
                    do {
                        try await beginAutoRetry(
                            assistantID: assistantID,
                            error: error,
                            attempt: retryCount,
                            totalAttempts: maxRetries,
                            reasoningText: attemptStart.reasoningText
                        )
                    } catch {
                        updateAssistantInterrupted(id: assistantID, partialText: "", reason: .cancelled)
                        break
                    }
                    if Task.isCancelled || activeSendIDs[sessionSnapshot.id] != sendID {
                        updateAssistantInterrupted(id: assistantID, partialText: "", reason: .cancelled)
                        break
                    }
                }
            }
        }
        setSendTask(task, sessionID: sessionSnapshot.id, sendID: sendID)
    }

    private func assistantMessageHasCompleted(id: UUID) -> Bool {
        guard let location = messageLocation(id: id) else {
            return false
        }
        return sessions[location.sessionIndex].messages[location.messageIndex].completedAt != nil
    }

    /// 一次发送从哪里写起（第 66 条④）：带过来的思考、带过来几段过程行。
    private struct RetryAttemptStart {
        let reasoningText: String
        let segmentCount: Int
    }

    /// 算"写出过东西"的过程行有几行：压缩那一行（第 109 条）是 App 自己加的，不是模型写的，不算。
    private static func generatedSegmentCount(_ message: ChatMessage) -> Int {
        message.processSegments.count { $0.kind != .compaction }
    }

    /// 这次发送开始以后写出过东西没有：正文、新的思考，或者多了过程行（过了第一轮）。带过来的前几轮不算。
    private func assistantMessageHasGeneratedOutput(id: UUID, since start: RetryAttemptStart) -> Bool {
        let persistedSnapshot = streamingPersistenceSnapshots[id]
        let message = messageLocation(id: id).map {
            sessions[$0.sessionIndex].messages[$0.messageIndex]
        }
        let text = persistedSnapshot?.text ?? message?.text ?? ""
        let reasoning = persistedSnapshot?.reasoningText ?? message?.reasoningText ?? ""
        let newReasoning = reasoning.hasPrefix(start.reasoningText)
            ? String(reasoning.dropFirst(start.reasoningText.count))
            : reasoning
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !newReasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (message.map(Self.generatedSegmentCount) ?? 0) > start.segmentCount
    }

    /// 工具循环里第二轮起的请求失败了（第 66 条④）：这一轮还没出字、错误值得重试、次数没用完，就在这一轮重试。
    /// 返回 false 由调用方照常抛出。等待时被取消会抛取消。
    private func retryRoundAfterFailure(
        _ error: Error,
        assistantID: UUID,
        attempt: inout Int,
        reasoningText: String,
        sendID: UUID?
    ) async throws -> Bool {
        let maxRetries = max(0, settings.autoRetryCount)
        guard attempt < maxRetries, shouldAutoRetry(error) else {
            return false
        }
        attempt += 1
        do {
            try await beginAutoRetry(
                assistantID: assistantID,
                error: error,
                attempt: attempt,
                totalAttempts: maxRetries,
                reasoningText: reasoningText
            )
        } catch {
            throw APIError.cancelled
        }
        if let sendID {
            try checkSendCancellation(sendID)
        }
        return true
    }

    /// 自动重试一次：状态改成"正在重试 x/y"，按退避等一会。失败的这一次不存成版本（第 164 条，11-03 用户：
    /// "这个自动重连不要算a/b"；10-23 第 66 条④存成版本的做法撤掉，旧记录里已存的照旧能翻）。
    private func beginAutoRetry(
        assistantID: UUID,
        error: Error,
        attempt: Int,
        totalAttempts: Int,
        reasoningText: String
    ) async throws {
        prepareForRetry(
            assistantID: assistantID,
            attempt: attempt,
            totalAttempts: totalAttempts,
            error: APIError.retryNote(for: error),
            reasoningText: reasoningText
        )
        let backoff = Self.autoRetryBackoff[min(attempt - 1, Self.autoRetryBackoff.count - 1)]
        try await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
    }

    /// 重试前把 assistant 消息重置为“正在重试 x/y”，清空半截内容和旧错误；上一次失败的报错跟在状态后面，
    /// 界面在状态下面用一行小字显示（第 164 条：error code 加一句报错，点 ⓘ 看原文）。思考退回到这一轮开始时（前几轮带过来的留着，第 66 条）。
    private func prepareForRetry(
        assistantID: UUID,
        attempt: Int,
        totalAttempts: Int,
        error: RetryErrorNote,
        reasoningText: String
    ) {
        guard let location = messageLocation(id: assistantID) else {
            return
        }
        streamingUpdateState.removeValue(forKey: assistantID)
        streamingPersistenceSnapshots.removeValue(forKey: assistantID)
        var session = sessions[location.sessionIndex]
        session.messages[location.messageIndex].isStreaming = true
        session.messages[location.messageIndex].statusText = assistantStatusText(
            for: .retrying(attempt: attempt, totalAttempts: totalAttempts, error: error)
        )
        session.messages[location.messageIndex].errorDescription = nil
        session.messages[location.messageIndex].errorDetails = nil
        session.messages[location.messageIndex].text = ""
        session.messages[location.messageIndex].reasoningText = reasoningText
        session.messages[location.messageIndex].markContentChanged()
        touchSession(&session)
        sessions[location.sessionIndex] = session
    }

    /// 判断这次失败是否值得自动重试：取消、后台中断、工具降级失败以及
    /// 认证/参数等确定性错误不重试；网络错误、超时、限流、服务端瞬时错误重试。
    private func shouldAutoRetry(_ error: Error) -> Bool {
        if isLikelyBackgroundInterruption(error) || isCancellation(error) {
            return false
        }
        if error is ToolStreamFailure {
            return false
        }
        if let apiError = error as? APIError {
            switch apiError {
            case .missingAPIKey, .invalidBaseURL, .cancelled, .unsupportedFeature:
                return false
            case .invalidResponse, .emptyResponse:
                return true
            case let .httpStatus(code, _):
                // 按项目负责人要求“广泛一些”：除明确认证/配置/配额问题
                // (401/402/403/404/405) 外，其余服务端状态码都自动重试，
                // 包括 400(参数/内容可能偶发)、409、413、422、429、499 和
                // 所有 5xx。这些通常不是用户能通过改配置解决的瞬时错误。
                return code != 401 && code != 402 && code != 403 && code != 404 && code != 405
            case let .providerError(info):
                // 服务商业务错误分类按照 auth/权限/配额/内容拒绝这些
                // “用户可修正”的问题不重试（重试也是同样结果），其余
                // （超时、限流、服务不可用、未知）都重试。
                switch info.category {
                case .invalidRequest, .authentication, .permissionDenied,
                     .notFound, .quotaOrBilling, .contentRejected:
                    return false
                case .requestTimeout, .rateLimited, .serviceUnavailable, .unknown:
                    return true
                }
            }
        }
        return true
    }

    private func sendWithoutStreaming(
        request: ChatRequest,
        sessionSnapshot: ChatSession,
        configurationSnapshot: APIConfiguration,
        apiKeySnapshot: String,
        userMessageID: UUID?,
        assistantID: UUID,
        modelContext: ModelContext,
        fallbackModelContext: @autoclosure () -> ModelContext,
        memoryToolsEnabled: Bool,
        advancedToolsEnabled: Bool,
        toolHistoryEnabled: Bool,
        sendID: UUID,
        responsesContextWriteLease: ResponsesContextWriteLease?,
        initialReasoningText: String = "",
        initialRound: Int = 0
    ) async throws {
        var fallbackConfiguration = configurationSnapshot
        fallbackConfiguration.streamResponses = false
        let result: ClientResult
        let canUseToolLoop = fallbackConfiguration.protocolMode.supportsLocalTools
        if canUseToolLoop && (memoryToolsEnabled || advancedToolsEnabled || modelContext.compactSummary != nil || toolHistoryEnabled || modelContext.readImageEnabled) {
            result = try await sendWithMemoryTools(
                request: request,
                sessionSnapshot: sessionSnapshot,
                configurationSnapshot: fallbackConfiguration,
                apiKeySnapshot: apiKeySnapshot,
                modelContext: modelContext,
                fallbackModelContext: fallbackModelContext(),
                memoryToolsEnabled: memoryToolsEnabled,
                advancedToolsEnabled: advancedToolsEnabled,
                toolHistoryEnabled: toolHistoryEnabled,
                userMessageID: userMessageID,
                assistantID: assistantID,
                finalStreamConfiguration: configurationSnapshot,
                sendID: sendID,
                initialReasoningText: initialReasoningText,
                initialRound: initialRound
            )
        } else {
            try checkSendCancellation(sendID)
            result = try await client.send(
                request: request,
                session: sessionSnapshot,
                configuration: fallbackConfiguration,
                apiKey: apiKeySnapshot,
                modelContext: modelContext
            )
        }
        try checkSendCancellation(sendID)
        var finalResult = result
        // 工具续轮：新写的思考接在原来到最后一批工具为止的思考后面（与卡片上"重新回答"同一口径）。
        if !initialReasoningText.isEmpty, !finalResult.reasoningText.hasPrefix(initialReasoningText) {
            finalResult.reasoningText = initialReasoningText + finalResult.reasoningText
        }
        updateAssistantResult(id: assistantID, result: finalResult)
        finishAssistantMessage(
            id: assistantID,
            responseID: finalResult.responseID,
            tokenUsage: finalResult.tokenUsage,
            contextTokenCount: finalResult.contextTokenCount,
            configurationSnapshot: configurationSnapshot,
            apiKeySnapshot: apiKeySnapshot,
            writeLease: responsesContextWriteLease
        )
        // 非流式成功后本函数返回。真正“不再重发”的循环出口在调用方 startSend 的
        // else 分支（见那里新增的 return）；这里的 return 只结束本函数，退不出外层
        // while 重试循环。
        return
    }

    private func shouldStreamResponse(
        configuration: APIConfiguration
    ) -> Bool {
        configuration.protocolMode.supportsStreaming && configuration.streamResponses
    }

    /// 查工具记录：开着别的工具就一直给（第 76 条，10-24 用户："工具记录的调用都可以给"）。原来等对话里第一次调过工具才给，
    /// 给的那一下工具列表和系统提示在一轮中间变，提示词缓存不中一次。没开别的工具时，有旧记录才给（照原来）。
    private func shouldOfferToolHistoryLookup(
        session: ChatSession,
        isToolCompatibleProtocol: Bool,
        otherToolsOffered: Bool
    ) -> Bool {
        isToolCompatibleProtocol && (otherToolsOffered || !session.activeBranchToolInteractions.isEmpty)
    }

    // MARK: - Tool loop

    private func sendWithMemoryTools(
        request: ChatRequest,
        sessionSnapshot: ChatSession,
        configurationSnapshot: APIConfiguration,
        apiKeySnapshot: String,
        modelContext: ModelContext,
        fallbackModelContext: @autoclosure () -> ModelContext,
        memoryToolsEnabled: Bool,
        advancedToolsEnabled: Bool,
        toolHistoryEnabled: Bool,
        userMessageID: UUID?,
        assistantID: UUID?,
        finalStreamConfiguration: APIConfiguration? = nil,
        sendID: UUID? = nil,
        initialReasoningText: String = "",
        initialRound: Int = 0
    ) async throws -> ClientResult {
        let initialTools = memoryTools(
            for: modelContext,
            configuration: configurationSnapshot,
            memoryToolsEnabled: memoryToolsEnabled,
            advancedToolsEnabled: advancedToolsEnabled,
            toolHistoryEnabled: toolHistoryEnabled
        )
        guard !initialTools.isEmpty else {
            return try await client.send(
                request: request,
                session: sessionSnapshot,
                configuration: configurationSnapshot,
                apiKey: apiKeySnapshot,
                modelContext: fallbackModelContext()
            )
        }

        let branchLease = try makeToolLoopBranchLease(
            sessionID: sessionSnapshot.id,
            userMessageID: userMessageID,
            assistantMessageID: assistantID
        )
        var loopSessionSnapshot = try refreshedToolLoopSession(
            lease: branchLease,
            sendID: sendID
        )

        var loopRequest = request
        var latestResult: ClientResult?
        var accumulatedTokenUsage: ClientTokenUsage?
        var accumulatedReasoningText = initialReasoningText
        var loopPreviousResponseID = modelContext.responsesContextChain?.responseID
        let loopShouldUsePreviousResponseID = configurationSnapshot.usesServerSideResponsesContext
        var shouldContinueStreaming = finalStreamConfiguration.map {
            shouldStreamToolResponse(configuration: $0)
        } ?? false
        var compactionGate = MidTurnCompactionGate()
        var pendingProgressQuestion: String?
        var midTurnCompactionFailed = false
        var lastCallSignature: String?
        var repeatedCallCount = 0

        // 一轮回答不限批数（第 55 条，10-22 用户："不能在这上面设限制"），模型自己答完为止；用户随时能停，
        // 上下文靠中途压缩兜住。后台整理记忆没有停止按钮，还是 3 批就收尾。
        var batchCount = 0
        while assistantID != nil || batchCount < Self.backgroundToolBatchLimit {
            batchCount += 1
            loopSessionSnapshot = try refreshedToolLoopSession(
                lease: branchLease,
                sendID: sendID
            )
            var loopContext = try refreshedToolLoopContext(
                request: loopRequest,
                liveSession: loopSessionSnapshot,
                configuration: configurationSnapshot,
                initialContext: modelContext,
                memoryToolsEnabled: memoryToolsEnabled,
                advancedToolsEnabled: advancedToolsEnabled,
                initiallyToolHistoryEnabled: toolHistoryEnabled,
                userMessageID: userMessageID,
                assistantMessageID: assistantID
            )
            let loopResponsesContextChain = loopPreviousResponseID.flatMap {
                loopSessionSnapshot.makeResponsesContextChain(
                    responseID: $0,
                    configuration: configurationSnapshot,
                    apiKey: apiKeySnapshot
                )
            }
            loopContext.useResponsesContextChain(
                loopShouldUsePreviousResponseID ? loopResponsesContextChain : nil
            )
            // 第 104 条：问进度放在这次请求最后面，不改系统提示（改了整份从头不中缓存）。
            if let question = pendingProgressQuestion {
                loopContext.trailingNote = question
                pendingProgressQuestion = nil
            }
            let tools = memoryTools(
                for: loopContext,
                configuration: configurationSnapshot,
                memoryToolsEnabled: memoryToolsEnabled
                    && longTermMemoryEnabled(in: loopSessionSnapshot),
                advancedToolsEnabled: advancedToolsEnabled,
                toolHistoryEnabled: toolHistoryEnabled
                    || ((assistantID != nil || userMessageID != nil)
                        && !loopSessionSnapshot.activeBranchToolInteractions.isEmpty)
            )

            var roundResult: ClientResult?
            var roundRetryCount = 0
            while roundResult == nil {
            do {
                do {
                    if let sendID {
                        try checkSendCancellation(sendID)
                    }
                    if let assistantID,
                       let finalStreamConfiguration,
                       shouldContinueStreaming {
                        let streamResponse = try await streamToolResponse(
                            request: loopRequest,
                            sessionSnapshot: loopSessionSnapshot,
                            configurationSnapshot: finalStreamConfiguration,
                            apiKeySnapshot: apiKeySnapshot,
                            modelContext: loopContext,
                            tools: tools,
                            existingReasoningText: accumulatedReasoningText,
                            assistantID: assistantID,
                            sendID: sendID
                        )
                        roundResult = streamResponse.result
                        if streamResponse.usedNonStreamingFallback {
                            shouldContinueStreaming = false
                        }
                    } else {
                        if let assistantID {
                            updateAssistantStatus(id: assistantID, phase: .waiting)
                        }
                        roundResult = try await client.send(
                            request: loopRequest,
                            session: loopSessionSnapshot,
                            configuration: configurationSnapshot,
                            apiKey: apiKeySnapshot,
                            modelContext: loopContext,
                            tools: tools
                        )
                    }
                } catch let apiError as APIError {
                    guard let body = apiError.parameterRejectionBody else {
                        throw apiError
                    }
                    guard loopRequest.toolResults.isEmpty, isLikelyToolUnsupported(body) else {
                        throw apiError
                    }
                    if let assistantID {
                        updateAssistantStatusIfNeeded(id: assistantID, phase: nil)
                    }
                    let fallbackSession = try refreshedToolLoopSession(
                        lease: branchLease,
                        sendID: sendID
                    )
                    let fallbackResult = try await client.send(
                        request: request,
                        session: fallbackSession,
                        configuration: configurationSnapshot,
                        apiKey: apiKeySnapshot,
                        modelContext: fallbackModelContext()
                    )
                    _ = try refreshedToolLoopSession(
                        lease: branchLease,
                        sendID: sendID
                    )
                    return fallbackResult
                }
            } catch {
                // 第 66 条④：这一次回答第二轮起的请求失败、这一轮还没出字，就在这一轮自动重试，前面几轮原样留着
                // （原来交给外面从头整轮重来，前面的工具会再跑一遍）。失败的这一次不存版本（第 164 条）。
                guard let assistantID, batchCount > 1,
                      try await retryRoundAfterFailure(
                        error,
                        assistantID: assistantID,
                        attempt: &roundRetryCount,
                        reasoningText: accumulatedReasoningText,
                        sendID: sendID
                      ) else {
                    throw error
                }
            }
            }
            guard var result = roundResult else { throw APIError.emptyResponse }
            // 邮箱站上模型填的字不落盘（第 52 条，10-22 用户定）：先标好，后面 tool_calls、检查点、档案都存占位。
            result.toolCalls = WebBrowserTool.shared.hidingMailArguments(in: result.toolCalls, sessionID: branchLease.sessionID)
            loopSessionSnapshot = try refreshedToolLoopSession(
                lease: branchLease,
                sendID: sendID
            )
            latestResult = result
            if let usage = result.tokenUsage {
                accumulatedTokenUsage = accumulatedTokenUsage?.adding(usage) ?? usage
            }
            accumulatedReasoningText += result.reasoningText
            if loopShouldUsePreviousResponseID,
               let responseID = result.responseID {
                loopPreviousResponseID = responseID
            }

            guard !result.toolCalls.isEmpty else {
                return ClientResult(
                    text: result.text,
                    reasoningText: accumulatedReasoningText,
                    responseID: result.responseID,
                    imageURL: result.imageURL,
                    imageDataURL: result.imageDataURL,
                    tokenCount: accumulatedTokenUsage?.totalTokenCount,
                    inputTokenCount: accumulatedTokenUsage?.inputTokenCount,
                    outputTokenCount: accumulatedTokenUsage?.outputTokenCount,
                    contextTokenCount: result.contextTokenCount
                )
            }
            if let sendID {
                try checkSendCancellation(sendID)
            }
            if let assistantID,
               !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                appendRoundTextSegment(
                    id: assistantID,
                    text: result.text,
                    reasoningBoundary: accumulatedReasoningText.utf16.count,
                    round: initialRound + batchCount
                )
            }

            let executionContext = try toolLoopToolContext(
                liveSession: loopSessionSnapshot,
                configuration: configurationSnapshot,
                initialContext: modelContext,
                userMessageID: userMessageID,
                assistantMessageID: assistantID
            )
            let executionTools = memoryTools(
                for: executionContext,
                configuration: configurationSnapshot,
                memoryToolsEnabled: memoryToolsEnabled
                    && longTermMemoryEnabled(in: loopSessionSnapshot),
                advancedToolsEnabled: advancedToolsEnabled,
                toolHistoryEnabled: toolHistoryEnabled
                    || ((assistantID != nil || userMessageID != nil)
                        && !loopSessionSnapshot.activeBranchToolInteractions.isEmpty)
            )
            let initiallyAllowedToolNames = Set(executionTools.map(\.name))
            let executableToolCalls = result.toolCalls
                .prefix(Self.maxToolCallsPerModelRequest)
                .filter { toolCall in
                    initiallyAllowedToolNames.contains(toolCall.name) && toolCall.hasRequiredToolMetadata
                }

            let generationID = assistantID.flatMap {
                generationPersistenceStates[$0]?.generationID
            }
            var didRegisterToolCheckpoint = false
            if let generationID,
               let assistantID,
               let liveSession = sessions.first(where: { $0.id == branchLease.sessionID }),
               let assistantVariantID = liveSession.activeAssistantVariantID(for: assistantID),
               let generationFingerprint = generationBranchFingerprint(
                in: liveSession,
                assistantID: assistantID
               ) {
                let checkpointResponsesContextChain = result.responseID.flatMap {
                    liveSession.makeResponsesContextChain(
                        responseID: $0,
                        configuration: configurationSnapshot,
                        apiKey: apiKeySnapshot
                    )
                }
                let checkpoint = ConversationDatabase.DurableToolBatchCheckpoint(
                    generationID: generationID,
                    sessionID: liveSession.id,
                    assistantID: assistantID,
                    assistantVariantID: assistantVariantID,
                    branchFingerprint: generationFingerprint,
                    assistantText: result.text,
                    assistantReasoningText: result.reasoningText,
                    toolCalls: result.toolCalls,
                    completedResults: [],
                    responseID: nil,
                    responsesContextChain: checkpointResponsesContextChain,
                    nextIndex: 0
                )
                didRegisterToolCheckpoint = await persistence
                    .registerToolBatchCheckpointAsync(checkpoint)
                if didRegisterToolCheckpoint {
                    activeToolBatchCheckpoints[assistantID] = checkpoint
                }
            }
            let unplannedToolCallIDs: Set<String> = generationID != nil
                && !didRegisterToolCheckpoint
                ? Set(result.toolCalls.map(\.id))
                : []
            // 第 62 条：回答里的工具在消息里已经有一行写着做到哪了，顶部不再另外飘一条（原来半透明、和下面的字叠在一起）。
            // 只有后台整理记忆（没有回答这一行）才用顶部这条。
            if assistantID == nil, executableToolCalls.contains(where: isMemoryToolCall) {
                setMemoryStatus("正在更新记忆...")
            }
            if assistantID == nil, executableToolCalls.contains(where: { $0.name == ToolDefinition.retrieveContext.name }) {
                setCompactionStatus("正在检索旧上下文...")
            }
            if assistantID == nil, executableToolCalls.contains(where: { $0.name == ToolDefinition.retrieveToolHistory.name }) {
                setCompactionStatus("正在查询工具记录...")
            }
            if assistantID == nil, executableToolCalls.contains(where: { $0.name == ToolDefinition.runJavaScript.name }) {
                setCompactionStatus("正在运行代码...")
            }
            if assistantID == nil, executableToolCalls.contains(where: { ToolDefinition.conversationSearchToolNames.contains($0.name) }) {
                setCompactionStatus("正在搜索旧对话...")
            }
            if let sendID {
                try checkSendCancellation(sendID)
            }

            var toolResults: [ToolResult] = []
            // Planning is an all-or-nothing execution gate. If even one intent
            // row is missing, no call in this batch may produce a side effect.
            var shouldStopToolBatch = !unplannedToolCallIDs.isEmpty
            for (callIndex, toolCall) in result.toolCalls.enumerated() {
                loopSessionSnapshot = try refreshedToolLoopSession(
                    lease: branchLease,
                    sendID: sendID
                )
                let currentExecutionContext = try toolLoopToolContext(
                    liveSession: loopSessionSnapshot,
                    configuration: configurationSnapshot,
                    initialContext: modelContext,
                    userMessageID: userMessageID,
                    assistantMessageID: assistantID
                )
                let currentAllowedToolNames = Set(
                    memoryTools(
                        for: currentExecutionContext,
                        configuration: configurationSnapshot,
                        memoryToolsEnabled: memoryToolsEnabled
                            && longTermMemoryEnabled(in: loopSessionSnapshot),
                        advancedToolsEnabled: advancedToolsEnabled,
                        toolHistoryEnabled: toolHistoryEnabled
                            || ((assistantID != nil || userMessageID != nil)
                                && !loopSessionSnapshot.activeBranchToolInteractions.isEmpty)
                    )
                    .map(\.name)
                )
                let startDecision: ConversationDatabase.ToolStartDecision
                let exceedsToolCallRequestLimit = callIndex >= Self.maxToolCallsPerModelRequest
                if exceedsToolCallRequestLimit || shouldStopToolBatch {
                    startDecision = .rejected
                } else if let generationID, !unplannedToolCallIDs.contains(toolCall.id) {
                    startDecision = await persistence.recordToolStartedAsync(
                        generationID: generationID,
                        callID: toolCall.id,
                        name: toolCall.name,
                        arguments: toolCall.storedArgumentsJSON
                    )
                } else if generationID != nil {
                    // A generation exists but its planning row was not durable;
                    // never execute a call that has no recorded intent.
                    startDecision = .rejected
                } else {
                    // A read-only lookup can still be useful when its lease
                    // could not be written. Memory writes are different:
                    // without a durable call lease they must not execute.
                    startDecision = isMemoryToolCall(toolCall) ? .rejected : .execute
                }
                if let sendID {
                    try checkSendCancellation(sendID)
                }

                if let assistantID, !isRejectedToolStart(startDecision) {
                    // The call is already running or terminal in SQLite by
                    // this point. UI state follows that durable fact.
                    appendToolProcessSegments(
                        id: assistantID,
                        toolCalls: [toolCall],
                        reasoningBoundary: accumulatedReasoningText.utf16.count,
                        round: initialRound + batchCount
                    )
                    await Task.yield()
                }

                var toolResult: ToolResult
                var didExecuteTool = false
                var interactionStatusOverride: ToolInteractionStatus?
                let callSignature = toolCall.repeatSignature
                repeatedCallCount = callSignature == lastCallSignature ? repeatedCallCount + 1 : 1
                lastCallSignature = callSignature
                switch startDecision {
                case .execute:
                    if let sendID {
                        try checkSendCancellation(sendID)
                    }
                    didExecuteTool = true
                    if try await toolPermissionGranted(
                        for: toolCall, sessionID: loopSessionSnapshot.id, assistantID: assistantID, sendID: sendID,
                        allowedToolNames: currentAllowedToolNames
                    ) {
                        prepareBrowserCall(toolCall, sessionID: loopSessionSnapshot.id, assistantID: assistantID, allowedToolNames: currentAllowedToolNames)
                        // 询问卡上点"其他"写的话附到结果里（浏览器危险动作、数字地址那些询问在工具里面问）。
                        toolResult = attachingUserNote(await toolExecutor.execute(
                            toolCall,
                            session: loopSessionSnapshot,
                            allowedToolNames: currentAllowedToolNames,
                            memoryNotes: toolCall.name == ToolDefinition.retrieveToolHistory.name
                                ? memoryChangeNotes(for: loopSessionSnapshot)
                                : [:],
                            otherSessions: ToolDefinition.conversationSearchToolNames.contains(toolCall.name)
                                || ToolDefinition.fileToolNames.contains(toolCall.name) ? sessions : [],
                            otherFoldersAllowed: settings.allConversationFilesAccessible,
                            canSeeToolImages: canSeeToolImages(configurationSnapshot),
                            fullToolOutput: Self.fullToolOutputLookup
                        ))
                    } else {
                        toolResult = permissionDeniedResult(toolCall)
                    }
                    if let sendID {
                        await Task.yield()
                        try checkSendCancellation(sendID)
                    }
                case .alreadyFinished(let storedStatus, let storedResult):
                    interactionStatusOverride = toolInteractionStatus(
                        forDatabaseStatus: storedStatus
                    )
                    toolResult = replayedToolResult(
                        toolCall,
                        storedResult: storedResult,
                        storedStatus: storedStatus
                    )
                case .alreadyRunning:
                    interactionStatusOverride = .failed
                    toolResult = toolPersistenceFailureResult(
                        toolCall,
                        errorCode: "tool_call_already_running",
                        message: "执行已中断，程序没有再次执行。"
                    )
                case .rejected:
                    interactionStatusOverride = .notExecuted
                    if let generationID, !didRegisterToolCheckpoint {
                        _ = await persistence.recordToolNotExecutedAsync(
                            generationID: generationID,
                            callID: toolCall.id,
                            result: exceedsToolCallRequestLimit
                                ? "本次请求最多执行 \(Self.maxToolCallsPerModelRequest) 个工具调用，超出部分未执行。"
                                : shouldStopToolBatch
                                    ? "前序工具未完成，本次未执行。"
                                    : "工具登记未完成，未执行。"
                        )
                    }
                    toolResult = exceedsToolCallRequestLimit
                        ? toolCallRequestLimitResult(toolCall)
                        : toolPersistenceFailureResult(
                            toolCall,
                            errorCode: shouldStopToolBatch
                                ? "previous_tool_failed"
                                : "tool_call_not_recorded",
                            message: shouldStopToolBatch
                                ? "前序工具未完成，本次工具没有执行。"
                                : "本地无法登记这次工具调用，程序没有执行任何操作。"
                        )
                }
                // 防死循环只提醒、不拦（第 55 条）：同一个工具、参数一模一样，连着第 3 次起在结果里附一句。
                if repeatedCallCount >= Self.repeatedToolCallHintCount {
                    toolResult = Self.addingLoopHint(to: toolResult)
                }
                let shouldCommitToolAtomically = (didExecuteTool
                    || interactionStatusOverride == .notExecuted)
                    && generationID != nil
                    && didRegisterToolCheckpoint
                    && !unplannedToolCallIDs.contains(toolCall.id)
                let archivedInteraction = try await appendToolInteraction(
                    toolCall: toolCall,
                    toolResult: toolResult,
                    lease: branchLease,
                    userMessageID: userMessageID,
                    assistantMessageID: assistantID,
                    deferPersistence: shouldCommitToolAtomically,
                    statusOverride: interactionStatusOverride,
                    publish: !shouldCommitToolAtomically
                )
                toolResults.append(archivedInteraction.result)
                var committedToolSession: ChatSession?
                if let assistantID {
                    if shouldCommitToolAtomically {
                        var candidate = archivedInteraction.session
                        guard finishToolProcessSegment(
                            in: &candidate,
                            assistantID: assistantID,
                            toolCall: toolCall,
                            result: archivedInteraction.result,
                            statusOverride: interactionStatusOverride.map(assistantProcessStatus),
                            round: initialRound + batchCount
                        ) else {
                            throw APIError.cancelled
                        }
                        committedToolSession = candidate
                    } else {
                        finishToolProcessSegment(
                            id: assistantID,
                            toolCall: toolCall,
                            result: archivedInteraction.result,
                            persist: true,
                            statusOverride: interactionStatusOverride.map(assistantProcessStatus),
                            round: initialRound + batchCount
                        )
                    }
                }
                if shouldCommitToolAtomically, let generationID {
                    if let sendID {
                        try checkSendCancellation(sendID)
                    }
                    let toolStatus: String
                    if interactionStatusOverride == .notExecuted {
                        toolStatus = ConversationDatabase.ToolCallStatus.notExecuted
                    } else {
                        toolStatus = decodedToolResult(toolResult.content)?["ok"] as? Bool == false
                            ? ConversationDatabase.ToolCallStatus.failed
                            : ConversationDatabase.ToolCallStatus.finished
                    }
                    guard let committedSession = committedToolSession
                            ?? sessions.first(where: { $0.id == branchLease.sessionID }) else {
                        throw APIError.cancelled
                    }
                    let toolCommitResult: ConversationRepositorySaveResult
                    if let assistantID {
                        committingToolResultAssistantIDs.insert(assistantID)
                        toolCommitResult = await finishToolAndSessionWithRetry(
                            generationID: generationID,
                            callID: toolCall.id,
                            status: toolStatus,
                            result: archivedInteraction.result.content,
                            session: committedSession,
                            memoryMutation: toolResult.pendingMemoryMutation,
                            checkpointResult: archivedInteraction.result
                        )
                        committingToolResultAssistantIDs.remove(assistantID)
                    } else {
                        toolCommitResult = await finishToolAndSessionWithRetry(
                            generationID: generationID,
                            callID: toolCall.id,
                            status: toolStatus,
                            result: archivedInteraction.result.content,
                            session: committedSession,
                            memoryMutation: toolResult.pendingMemoryMutation,
                            checkpointResult: archivedInteraction.result
                        )
                    }
                    if toolCommitResult.succeeded {
                        if toolResult.pendingMemoryMutation != nil {
                            reloadPersistentMemories()
                        }
                        let publishedCommittedSnapshot = publishCommittedToolSession(
                            committedSession,
                            source: archivedInteraction.sourceSession,
                            assistantID: assistantID,
                            toolCallID: toolCall.id
                        )
                        if publishedCommittedSnapshot,
                           let durable = toolCommitResult.persistedSession {
                            reconcilePersistedSessionIfNeeded(
                                requested: committedSession,
                                durable: durable
                            )
                            markPersistedSessionIfCurrent(durable)
                        } else {
                            scheduleOrdinarySessionSave(id: committedSession.id)
                        }
                    } else {
                        if let assistantID {
                            failToolProcessSegmentAfterCommitFailure(
                                assistantID: assistantID,
                                toolCall: toolCall,
                                result: archivedInteraction.result
                            )
                        }
                    }
                    if finalizePendingToolCancellationIfNeeded(
                        assistantID: assistantID,
                        sessionID: branchLease.sessionID
                    ) {
                        throw APIError.cancelled
                    }
                    if !toolCommitResult.succeeded {
                        throw APIError.unsupportedFeature(
                            "工具调用结果未能完成记录；为避免重复执行，本轮请求已停止。"
                        )
                    }
                }
                if !shouldCommitToolAtomically, !archivedInteraction.didPersistSession {
                    _ = await persistSessionAsync(id: branchLease.sessionID)
                    guard let latest = sessions.first(where: { $0.id == branchLease.sessionID }),
                          isSessionDurable(latest.id) else {
                        throw APIError.unsupportedFeature(
                            "工具调用结果未能完成保存；本轮请求已停止，避免继续执行未记录的下一步。"
                        )
                    }
                }
                if didExecuteTool {
                    // 第 138 条：做完一步（开着"每做完一步响一声"、App 在后台时发通知）。
                    AnswerBackgroundRun.shared.stepDone(sessionID: branchLease.sessionID, title: loopSessionSnapshot.title)
                }
                // 用户在权限弹框里点"不允许"不算工具失败：这一批后面的调用照常逐个再问（第 52 条④）。
                let decodedResult = decodedToolResult(toolResult.content)
                let toolFailed = decodedResult?["ok"] as? Bool == false
                    && decodedResult?["error_code"] as? String != "permission_denied"
                if didExecuteTool && toolFailed {
                    shouldStopToolBatch = true
                }
                if case .alreadyRunning = startDecision {
                    shouldStopToolBatch = true
                }
                if isRejectedToolStart(startDecision) {
                    shouldStopToolBatch = true
                }
                await Task.yield()
            }
            loopSessionSnapshot = try refreshedToolLoopSession(
                lease: branchLease,
                sendID: sendID
            )
            // 上一批收进前几批，不再被这一批顶掉（第 54 条）：同一个回答里每一批都带给模型。
            loopRequest.archiveCurrentToolRound()
            loopRequest.toolAssistantText = result.text
            loopRequest.toolAssistantReasoningText = result.reasoningText
            loopRequest.toolCalls = result.toolCalls
            loopRequest.toolResults = toolResults
            if assistantID == nil, !toolResultsRequireCorrection(toolResults) {
                applyToolStatusMessages(for: toolResults)
            }
            if let assistantID {
                clearAssistantStatus(id: assistantID)
                updateAssistantMessage(
                    id: assistantID,
                    text: "",
                    reasoningText: accumulatedReasoningText,
                    isStreaming: true
                )
                // 每次请求模型前都判断要不要压（第 55 条）：这里是一轮回答中途、下一次请求之前。
                let usage = compactionEngine.usageAfterToolBatch(
                    session: loopSessionSnapshot,
                    request: loopRequest,
                    lastResult: result,
                    configuration: configurationSnapshot
                )
                liveContextTokens[assistantID] = usage
                let window = configurationSnapshot.effectiveContextWindowTokens
                switch compactionGate.decide(
                    usage: usage,
                    threshold: configurationSnapshot.automaticCompactionTokenThreshold,
                    window: window,
                    reportedProgress: result.toolCalls.lazy.compactMap(\.reportedProgress).first
                ) {
                case .keepGoing:
                    break
                case .askProgress:
                    pendingProgressQuestion = MidTurnCompactionGate.progressQuestion(usage: usage, window: window)
                case .compact:
                    guard !midTurnCompactionFailed else { break }
                    switch await compactDuringToolLoop(
                        sessionID: branchLease.sessionID,
                        assistantID: assistantID,
                        configuration: configurationSnapshot,
                        apiKey: apiKeySnapshot
                    ) {
                    case true?:
                        compactionGate.didCompact()
                        // 压完了，中途那个数作废，右上角改按压缩后的算。
                        liveContextTokens.removeValue(forKey: assistantID)
                        // 服务端上下文链里还是压缩前的全文：之后从本地摘要接着发。
                        loopPreviousResponseID = nil
                    case false?:
                        midTurnCompactionFailed = true
                    case nil:
                        break
                    }
                }
            }
        }

        if !loopRequest.toolResults.isEmpty {
            loopSessionSnapshot = try refreshedToolLoopSession(
                lease: branchLease,
                sendID: sendID
            )
            var finalContext = try refreshedToolLoopContext(
                request: loopRequest,
                liveSession: loopSessionSnapshot,
                configuration: configurationSnapshot,
                initialContext: modelContext,
                memoryToolsEnabled: memoryToolsEnabled,
                advancedToolsEnabled: advancedToolsEnabled,
                initiallyToolHistoryEnabled: toolHistoryEnabled,
                userMessageID: userMessageID,
                assistantMessageID: assistantID
            )
            finalContext.trailingNote =
                "[工具循环结束]\n本轮工具调用已达到上限。请根据已经返回的工具结果直接完成回答；如果最后一次调用失败，简短说明错误原因和当前无法继续执行的部分。不要再声称将调用工具。"
            let finalResponsesContextChain = loopPreviousResponseID.flatMap {
                loopSessionSnapshot.makeResponsesContextChain(
                    responseID: $0,
                    configuration: configurationSnapshot,
                    apiKey: apiKeySnapshot
                )
            }
            finalContext.useResponsesContextChain(
                loopShouldUsePreviousResponseID ? finalResponsesContextChain : nil
            )
            if let assistantID,
               let finalStreamConfiguration,
               shouldContinueStreaming {
                let finalResult = try await streamToolResponse(
                    request: loopRequest,
                    sessionSnapshot: loopSessionSnapshot,
                    configurationSnapshot: finalStreamConfiguration,
                    apiKeySnapshot: apiKeySnapshot,
                    modelContext: finalContext,
                    tools: [],
                    existingReasoningText: accumulatedReasoningText,
                    assistantID: assistantID,
                    sendID: sendID
                ).result
                _ = try refreshedToolLoopSession(
                    lease: branchLease,
                    sendID: sendID
                )
                let totalUsage = finalResult.tokenUsage.map {
                    accumulatedTokenUsage?.adding($0) ?? $0
                } ?? accumulatedTokenUsage
                return ClientResult(
                    text: finalResult.text,
                    reasoningText: accumulatedReasoningText + finalResult.reasoningText,
                    responseID: finalResult.responseID,
                    tokenCount: totalUsage?.totalTokenCount,
                    inputTokenCount: totalUsage?.inputTokenCount,
                    outputTokenCount: totalUsage?.outputTokenCount,
                    contextTokenCount: finalResult.contextTokenCount
                )
            }
            if let sendID {
                try checkSendCancellation(sendID)
            }
            let finalResult = try await client.send(
                request: loopRequest,
                session: loopSessionSnapshot,
                configuration: configurationSnapshot,
                apiKey: apiKeySnapshot,
                modelContext: finalContext
            )
            _ = try refreshedToolLoopSession(
                lease: branchLease,
                sendID: sendID
            )
            let totalUsage = finalResult.tokenUsage.map {
                accumulatedTokenUsage?.adding($0) ?? $0
            } ?? accumulatedTokenUsage
            return ClientResult(
                text: finalResult.text,
                reasoningText: accumulatedReasoningText + finalResult.reasoningText,
                responseID: finalResult.responseID,
                imageURL: finalResult.imageURL,
                imageDataURL: finalResult.imageDataURL,
                tokenCount: totalUsage?.totalTokenCount,
                inputTokenCount: totalUsage?.inputTokenCount,
                outputTokenCount: totalUsage?.outputTokenCount,
                contextTokenCount: finalResult.contextTokenCount,
                toolCalls: finalResult.toolCalls
            )
        }

        if let latestResult {
            return ClientResult(
                text: latestResult.text.isEmpty ? "工具调用次数过多，已停止。" : latestResult.text,
                reasoningText: accumulatedReasoningText,
                responseID: latestResult.responseID,
                tokenCount: accumulatedTokenUsage?.totalTokenCount,
                inputTokenCount: accumulatedTokenUsage?.inputTokenCount,
                outputTokenCount: accumulatedTokenUsage?.outputTokenCount,
                contextTokenCount: latestResult.contextTokenCount
            )
        }
        throw APIError.emptyResponse
    }

    private func isLikelyToolUnsupported(_ body: String) -> Bool {
        let lowercased = body.lowercased()
        return lowercased.contains("tool")
            || lowercased.contains("function_call")
            || lowercased.contains("function call")
            || lowercased.contains("function_declaration")
            || lowercased.contains("functiondeclaration")
            || lowercased.contains("function_response")
            || lowercased.contains("functionresponse")
            || lowercased.contains("tool_choice")
            || lowercased.contains("function_call_output")
            || lowercased.contains("unsupported parameter")
            || lowercased.contains("unknown parameter")
    }

    private func applyToolStatusMessages(for toolResults: [ToolResult]) {
        if let message = memoryToolStatusMessage(for: toolResults) {
            setMemoryStatus(message)
        }
        if let message = toolHistoryStatusMessage(for: toolResults) {
            setCompactionStatus(message, autoClearAfter: 3)
            return
        }
        if let message = retrievalToolStatusMessage(for: toolResults) {
            setCompactionStatus(message, autoClearAfter: 3)
        }
        if toolResults.contains(where: { $0.name == ToolDefinition.runJavaScript.name }) {
            let failed = toolResults.contains {
                $0.name == ToolDefinition.runJavaScript.name
                    && (decodedToolResult($0.content)?["ok"] as? Bool == false)
            }
            setCompactionStatus(failed ? "代码运行失败" : "代码运行完成", autoClearAfter: 3)
        }
    }

    private func memoryToolStatusMessage(for toolResults: [ToolResult]) -> String? {
        for result in toolResults where isMemoryToolName(result.name) {
            guard let object = decodedToolResult(result.content) else {
                return "记忆未更新"
            }

            if object["ok"] as? Bool == false {
                return "记忆未更新"
            }

            switch object["status"] as? String {
            case MemoryWriteStatus.updated.rawValue:
                return "记忆已更新"
            case MemoryWriteStatus.alreadyExists.rawValue:
                return "记忆已存在"
            case MemoryWriteStatus.replaced.rawValue:
                return "记忆已修改"
            case MemoryWriteStatus.deleted.rawValue:
                return "记忆已删除"
            case MemoryWriteStatus.notFound.rawValue:
                return "未找到这条记忆"
            default:
                return "记忆已检查"
            }
        }
        return nil
    }

    private func toolHistoryStatusMessage(for toolResults: [ToolResult]) -> String? {
        for result in toolResults where result.name == ToolDefinition.retrieveToolHistory.name {
            guard let object = decodedToolResult(result.content) else {
                return "工具记录查询失败"
            }
            guard object["ok"] as? Bool == true else {
                return "工具记录查询失败"
            }
            let records = object["records"] as? [[String: Any]] ?? []
            return records.isEmpty ? "未找到相关工具记录" : "已查询工具记录"
        }
        return nil
    }

    private func retrievalToolStatusMessage(for toolResults: [ToolResult]) -> String? {
        for result in toolResults where result.name == ToolDefinition.retrieveContext.name {
            guard let object = decodedToolResult(result.content) else {
                return "检索失败"
            }
            guard object["ok"] as? Bool == true else {
                return "检索失败"
            }
            let snippets = object["snippets"] as? [[String: Any]] ?? []
            return snippets.isEmpty ? "未找到相关旧上下文" : "已检索旧上下文"
        }
        return nil
    }

    private func decodedToolResult(_ content: String) -> [String: Any]? {
        guard let data = content.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        return object as? [String: Any]
    }

    private func isRejectedToolStart(
        _ decision: ConversationDatabase.ToolStartDecision
    ) -> Bool {
        if case .rejected = decision {
            return true
        }
        return false
    }

    private func replayedToolResult(
        _ toolCall: ToolCall,
        storedResult: String?,
        storedStatus: String? = nil
    ) -> ToolResult {
        let fallback: String
        switch storedStatus {
        case ConversationDatabase.ToolCallStatus.failed,
             ConversationDatabase.ToolCallStatus.running:
            fallback = #"{"ok":false,"error_code":"interrupted_tool_failed","error":"这次工具调用执行失败或被中断，程序没有重新执行。"}"#
        case ConversationDatabase.ToolCallStatus.notExecuted,
             ConversationDatabase.ToolCallStatus.planned:
            fallback = #"{"ok":false,"error_code":"interrupted_tool_not_executed","error":"这次工具调用没有执行。"}"#
        default:
            fallback = #"{"ok":false,"error_code":"tool_result_already_recorded","error":"这次工具调用已经记录过结果，程序没有重复执行。"}"#
        }
        let content = storedResult?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? storedResult!
            : fallback
        return ToolResult(toolCallID: toolCall.id, name: toolCall.name, content: content)
    }

    private func toolPersistenceFailureResult(
        _ toolCall: ToolCall,
        errorCode: String,
        message: String,
        guidance: String? = nil
    ) -> ToolResult {
        let object: [String: Any] = [
            "ok": false,
            "error_code": errorCode,
            "error": message,
            "guidance": guidance
                ?? "不要自动重复执行有副作用的工具；如果仍需操作，请先说明原因并等待下一次明确调用。"
        ]
        let content: String
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
           let encoded = String(data: data, encoding: .utf8) {
            content = encoded
        } else {
            content = #"{"ok":false,"error_code":"tool_persistence_failure","error":"工具没有执行。"}"#
        }
        return ToolResult(toolCallID: toolCall.id, name: toolCall.name, content: content)
    }

    /// 结果后面附一句死循环提醒：JSON 结果加一个 loop_hint 字段，不是 JSON 的接在末尾。落盘那份一样附上。
    static func addingLoopHint(to result: ToolResult) -> ToolResult {
        func hinted(_ content: String) -> String {
            if let data = content.data(using: .utf8),
               var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                object["loop_hint"] = loopHintText
                if let encoded = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
                   let text = String(data: encoded, encoding: .utf8) {
                    return text
                }
            }
            return content + "\n\n[提示] " + loopHintText
        }
        var copy = result
        copy.content = hinted(result.content)
        copy.persistedContent = result.persistedContent.map(hinted)
        copy.archiveContent = result.archiveContent.map(hinted)
        return copy
    }

    /// 一轮回答中途自动压缩（第 55 条）：压的是这一问之前、最近 3 轮（含这一问）以外的旧对话，这一轮调过的工具都在请求里不受影响。
    /// 返回 true = 压了，false = 压缩请求失败（这一轮不再试），nil = 没东西可压或不该压。
    private func compactDuringToolLoop(
        sessionID: UUID,
        assistantID: UUID,
        configuration: APIConfiguration,
        apiKey: String
    ) async -> Bool? {
        guard contextCompactionMode(in: sessions.first(where: { $0.id == sessionID })) == .automatic,
              !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !compactingSessionIDs.contains(sessionID),
              let liveSession = sessions.first(where: { $0.id == sessionID }),
              compactionEngine.hasEnoughToCompact(liveSession, configuration: configuration) else {
            return nil
        }
        compactingSessionIDs.insert(sessionID)
        // 第 109 条：过程行里加一行"正在压缩对话…"，压完改"上下文已压缩"（第 206 条前是"已压缩"），不再弹顶上的横幅。
        let segmentID = beginCompactionSegment(assistantID: assistantID)
        defer {
            compactingSessionIDs.remove(sessionID)
            updateAssistantStatus(id: assistantID, phase: .waiting)
        }
        do {
            guard try await compactAndStore(sessionSnapshot: liveSession, configuration: configuration, apiKey: apiKey) != nil else {
                finishCompactionSegment(segmentID, assistantID: assistantID, status: nil)
                return nil
            }
            finishCompactionSegment(segmentID, assistantID: assistantID, status: .completed)
            return true
        } catch {
            finishCompactionSegment(segmentID, assistantID: assistantID, status: .failed)
            return false
        }
    }

    private func toolCallRequestLimitResult(_ toolCall: ToolCall) -> ToolResult {
        toolPersistenceFailureResult(
            toolCall,
            errorCode: "tool_call_request_limit",
            message: "本次请求最多执行 \(Self.maxToolCallsPerModelRequest) 个工具调用，超出部分未执行。",
            guidance: "如仍需这些操作，可在下一次模型请求中重新发起；下一次请求会重新计算最多 \(Self.maxToolCallsPerModelRequest) 个工具调用。"
        )
    }

    private func toolResultsRequireCorrection(_ toolResults: [ToolResult]) -> Bool {
        toolResults.contains { result in
            guard let object = decodedToolResult(result.content) else {
                return true
            }
            return object["ok"] as? Bool == false
        }
    }

    private func makeToolLoopBranchLease(
        sessionID: UUID,
        userMessageID: UUID?,
        assistantMessageID: UUID?
    ) throws -> ToolLoopBranchLease {
        guard let session = sessions.first(where: { $0.id == sessionID }),
              let branchAnchorMessageID = assistantMessageID
                ?? userMessageID
                ?? session.messages.last?.id,
              let branchFingerprint = session.toolInteractionBranchFingerprint(
                through: branchAnchorMessageID
              ) else {
            throw APIError.cancelled
        }

        let assistantVariantID = assistantMessageID.flatMap {
            session.activeAssistantVariantID(for: $0)
        }
        if assistantMessageID != nil, assistantVariantID == nil {
            throw APIError.cancelled
        }

        return ToolLoopBranchLease(
            sessionID: sessionID,
            branchAnchorMessageID: branchAnchorMessageID,
            assistantVariantID: assistantVariantID,
            branchFingerprint: branchFingerprint
        )
    }

    private func refreshedToolLoopSession(
        lease: ToolLoopBranchLease,
        sendID: UUID?
    ) throws -> ChatSession {
        if let sendID {
            try checkSendCancellation(sendID)
        } else if Task.isCancelled {
            throw APIError.cancelled
        }

        guard let session = sessions.first(where: { $0.id == lease.sessionID }),
              session.toolInteractionBranchFingerprint(
                through: lease.branchAnchorMessageID
              ) == lease.branchFingerprint else {
            throw APIError.cancelled
        }
        if let assistantVariantID = lease.assistantVariantID {
            guard session.activeAssistantVariantID(
                for: lease.branchAnchorMessageID
            ) == assistantVariantID else {
                throw APIError.cancelled
            }
        }
        return session
    }

    private func refreshedToolLoopContext(
        request: ChatRequest,
        liveSession: ChatSession,
        configuration: APIConfiguration,
        initialContext: ModelContext,
        memoryToolsEnabled: Bool,
        advancedToolsEnabled: Bool,
        initiallyToolHistoryEnabled: Bool,
        userMessageID: UUID?,
        assistantMessageID: UUID?
    ) throws -> ModelContext {
        let currentMemoryEnabled = memoryToolsEnabled
            && longTermMemoryEnabled(in: liveSession)
        // 第 104 条：这一轮里每一批都用这一轮开始时那份记忆，记忆工具改了的在它的结果里给，不换这里。
        let currentMemoryText = currentMemoryEnabled
            ? (initialContext.memorySnapshot ?? "")
            : ""
        let currentToolHistoryEnabled = initiallyToolHistoryEnabled
            || ((assistantMessageID != nil || userMessageID != nil)
                && !liveSession.activeBranchToolInteractions.isEmpty)
        // 第 75 条：每一批都重算，这一批前面刚读了技能，这一批就带上那套工具。
        let loadedSkills = liveSession.loadedSkills(currentAssistantID: assistantMessageID)

        guard userMessageID != nil || assistantMessageID != nil else {
            var context = initialContext
            context.systemInstruction = memoryPromptBuilder.buildSystemPrompt(
                baseInstructions: configuration.instructions,
                memoryEnabled: currentMemoryEnabled,
                toolsEnabled: currentMemoryEnabled,
                advancedToolsEnabled: advancedToolsEnabled,
                retrievalEnabled: false,
                toolHistoryEnabled: false
            )
            context.loadedSkills = loadedSkills
            context.currentRequest = request
            context.referenceLedger = liveSession.referenceLedger
            return context
        }

        let modelSession = try toolLoopModelSession(
            liveSession: liveSession,
            userMessageID: userMessageID,
            assistantMessageID: assistantMessageID
        )

        let readImageEnabled = shouldOfferReadImage(
            session: liveSession,
            configuration: configuration
        )
        // 这一回答里做过的几批工具已经按原样放在请求里（第 54 条），不再另附一张轻量目录。
        return modelContextBuilder.build(
            request: request,
            session: modelSession,
            configuration: configuration,
            apiKey: apiKey(for: configuration),
            memoryText: currentMemoryText,
            memoryEnabled: currentMemoryEnabled,
            toolsEnabled: currentMemoryEnabled,
            advancedToolsEnabled: advancedToolsEnabled,
            loadedSkills: loadedSkills,
            retrievalEnabled: modelSession.activeCompactState != nil,
            toolHistoryEnabled: currentToolHistoryEnabled,
            readImageEnabled: readImageEnabled,
            canSendPDFDerivedImages: canTransmitPDFDerivedImages(for: configuration)
        )
    }

    /// 工具循环发给模型的历史只到这一轮的用户消息（没有就到这条回答）之前；那条已经不在了就当取消。
    private func toolLoopModelSession(
        liveSession: ChatSession,
        userMessageID: UUID?,
        assistantMessageID: UUID?
    ) throws -> ChatSession {
        var modelSession = liveSession
        if let userMessageID,
           let userIndex = liveSession.messages.firstIndex(where: {
               $0.id == userMessageID
           }) {
            modelSession.messages = Array(liveSession.messages.prefix(upTo: userIndex))
        } else if let assistantMessageID,
                  let assistantIndex = liveSession.messages.firstIndex(where: {
                      $0.id == assistantMessageID
                  }) {
            modelSession.messages = Array(liveSession.messages.prefix(upTo: assistantIndex))
        } else {
            throw APIError.cancelled
        }
        return modelSession
    }

    /// 第 152 条：模型回了要调工具、每个工具执行前，都按最新状态再查"现在允许哪些工具"（中途读了技能、关了记忆、压缩了）。
    /// `memoryTools(for:)` 从上下文里只看读过的技能、压缩摘要、能不能取压缩前的图，这里只算这三样，和 `refreshedToolLoopContext` 算出来的一样；
    /// 原来每查一次都整份重建（以前回答的工具记录逐个重做一遍），一批调 n 个工具就重建 n+1 遍。只给 `memoryTools(for:)` 用，别的字段还是 `initialContext` 的。
    private func toolLoopToolContext(
        liveSession: ChatSession,
        configuration: APIConfiguration,
        initialContext: ModelContext,
        userMessageID: UUID?,
        assistantMessageID: UUID?
    ) throws -> ModelContext {
        var context = initialContext
        context.loadedSkills = liveSession.loadedSkills(currentAssistantID: assistantMessageID)
        guard userMessageID != nil || assistantMessageID != nil else {
            return context
        }
        let modelSession = try toolLoopModelSession(
            liveSession: liveSession,
            userMessageID: userMessageID,
            assistantMessageID: assistantMessageID
        )
        context.compactSummary = ModelContextBuilder.compactSummary(of: modelSession.activeCompactState)
        context.readImageEnabled = shouldOfferReadImage(
            session: liveSession,
            configuration: configuration
        )
        return context
    }

    private func appendToolInteraction(
        toolCall: ToolCall,
        toolResult: ToolResult,
        lease: ToolLoopBranchLease,
        userMessageID: UUID?,
        assistantMessageID: UUID?,
        deferPersistence: Bool = false,
        statusOverride: ToolInteractionStatus? = nil,
        publish: Bool = true
    ) async throws -> ArchivedToolInteraction {
        // 第 108 条：截之前的原文（或给模型的这份长到记录里存不下）先另存一份，查记录时读。在动对话之前写好，
        // 免得等数据库的时候对话被别处改了、下面再写回去盖掉。
        var fullOutput = Self.fullOutputToArchive(toolResult)
        let fullOutputID = UUID()
        if let content = fullOutput {
            let saved = await ConversationDatabase.shared.saveToolFullOutput(
                sessionID: lease.sessionID, outputID: fullOutputID, content: content
            )
            if !saved { fullOutput = nil }
        }
        guard let sessionIndex = sessions.firstIndex(where: {
            $0.id == lease.sessionID
        }) else {
            throw APIError.cancelled
        }

        var session = sessions[sessionIndex]
        let sourceSession = session
        guard session.toolInteractionBranchFingerprint(
            through: lease.branchAnchorMessageID
        ) == lease.branchFingerprint else {
            throw APIError.cancelled
        }
        if let assistantVariantID = lease.assistantVariantID {
            guard session.activeAssistantVariantID(
                for: lease.branchAnchorMessageID
            ) == assistantVariantID else {
                throw APIError.cancelled
            }
        }

        let recordID = UUID()
        let now = Date()
        let reference = try session.referenceLedger.registerTool(
            targetUUID: recordID,
            messageID: lease.branchAnchorMessageID,
            createdAt: now
        )
        // 第 154 条：结果带的图（截图、网页图片、小部件、文件里的图）和消息里的图一样登记 `img_` 编号，跟对话存、不归零；
        // view_earlier_image 取回的是已有的图，编号照旧。存不下来的图（邮箱站）不登记。
        var imageReference: String?
        if let media = toolResult.media, toolResult.archivedImage != nil {
            imageReference = try session.referenceLedger.registerImage(
                targetUUID: media.attachmentID,
                messageID: lease.branchAnchorMessageID,
                createdAt: now
            ).shortID
        }
        let archivedResult = addingToolReference(
            reference.shortID,
            imageReference: imageReference,
            to: toolResult
        )
        // 档案里存落盘形态（邮箱内容换占位，第 52 条）；返回给模型的 archivedResult 照常。
        // 结果后面给模型看的那张图另存在 `resultImage`（第 125 条），以后每次请求原样带回去；邮箱站的图不存（`archivedImage`）。
        let recordResult = archivedResult.storableForm
        let resultImage = archivedResult.archivedImage
        let status = statusOverride ?? toolInteractionStatus(for: archivedResult)
        let purpose = toolPurpose(
            from: toolCall,
            fallbackPrompt: toolInteractionFallbackPrompt(
                userMessageID: userMessageID
            )
        )
        let userMessage = toolCall.normalizedStringArgument(
            named: "user_message",
            limit: 120
        )
            .map {
                ToolHistoryTextPolicy.preview($0, maxCharacters: 120)
            } ?? ""
        // 档案原样存参数和结果（问题清单 Q 条）；都完整、结果的图也存下了（或没有图）时，再留一份调用原样给"只重写工具后面的回答"重放。
        let (storedArguments, argumentsComplete) = ToolHistoryTextPolicy.stored(toolCall.storedArgumentsJSON)
        let (storedOutput, outputComplete) = ToolHistoryTextPolicy.stored(recordResult.content)
        let replayCall = argumentsComplete && outputComplete && (archivedResult.media == nil || resultImage != nil)
            && archivedResult.persistedContent == nil && toolCall.persistedArgumentsJSON == nil ? toolCall : nil
        let record = ToolInteractionRecord(
            id: recordID,
            userMessageID: userMessageID,
            assistantMessageID: assistantMessageID,
            assistantVariantID: lease.assistantVariantID,
            branchAnchorMessageID: lease.branchAnchorMessageID,
            branchFingerprint: lease.branchFingerprint,
            callID: toolCall.id,
            name: toolCall.name,
            purpose: purpose,
            userMessage: userMessage,
            argumentsJSON: storedArguments,
            argumentsPreview: ToolHistoryTextPolicy.preview(
                storedArguments,
                maxCharacters: ToolHistoryTextPolicy.maxArgumentPreviewCharacters
            ),
            output: storedOutput,
            outputPreview: ToolHistoryTextPolicy.preview(
                storedOutput,
                maxCharacters: ToolHistoryTextPolicy.maxOutputPreviewCharacters
            ),
            appSummary: toolInteractionAppSummary(
                toolName: toolCall.name,
                purpose: purpose,
                result: recordResult,
                status: status
            ),
            status: status,
            createdAt: now,
            completedAt: now,
            replayCall: replayCall,
            fullOutputID: fullOutput == nil ? nil : fullOutputID,
            fullOutputCharacters: fullOutput?.count,
            resultImage: resultImage
        )

        session.toolInteractions.append(record)
        touchSession(&session, at: now)
        let didPersistSession: Bool
        if publish {
            sessions[sessionIndex] = session
        }
        if deferPersistence || !publish {
            // The caller will commit this record together with tool_calls after
            // the external tool has returned. Keeping the write deferred avoids
            // a window where the conversation says “finished” but tool_calls is
            // still running.
            didPersistSession = false
        } else {
            let saveResult = await persistence.saveSessionAsync(session)
            if saveResult.succeeded, let durable = saveResult.persistedSession {
                reconcilePersistedSessionIfNeeded(
                    requested: session,
                    durable: durable
                )
                markPersistedSessionIfCurrent(durable)
            }
            didPersistSession = saveResult.succeeded
        }
        return ArchivedToolInteraction(
            result: archivedResult,
            recordID: recordID,
            didPersistSession: didPersistSession,
            sourceSession: sourceSession,
            session: session
        )
    }

    /// Publish only the terminal state produced by a committed tool
    /// transaction. Other UI changes made while SQLite was busy stay intact.
    @discardableResult
    private func publishCommittedToolSession(
        _ candidate: ChatSession,
        source: ChatSession,
        assistantID: UUID?,
        toolCallID: String
    ) -> Bool {
        guard let index = sessions.firstIndex(where: { $0.id == candidate.id }) else {
            return false
        }
        var current = sessions[index]
        let liveSessionStillMatchesSource = current == source

        if liveSessionStillMatchesSource {
            sessions[index] = candidate
            return true
        }

        for interaction in candidate.toolInteractions where
            interaction.callID == toolCallID
                && interaction.assistantMessageID == assistantID {
            if current.referenceLedger.shortID(
                for: interaction.id,
                type: .tool
            ) == nil {
                guard current.referenceLedger.mergeEntry(
                    targetUUID: interaction.id,
                    type: .tool,
                    from: candidate.referenceLedger
                ) else {
                    return false
                }
            }
            // 第 154 条：结果带的图的 `img_` 编号也一起并过来。
            if let imageID = interaction.resultImage?.image.id,
               current.referenceLedger.shortID(for: imageID, type: .image) == nil {
                guard current.referenceLedger.mergeEntry(
                    targetUUID: imageID,
                    type: .image,
                    from: candidate.referenceLedger
                ) else {
                    return false
                }
            }
            // 同一条回答的不同版本可以有同一个调用 ID（"只重写工具后面的回答"会把工具记录复制到新版本），
            // 所以还要对上版本，否则会把另一个版本的记录换掉。
            if let interactionIndex = current.toolInteractions.firstIndex(where: {
                $0.callID == interaction.callID
                    && $0.assistantMessageID == interaction.assistantMessageID
                    && $0.assistantVariantID == interaction.assistantVariantID
            }) {
                current.toolInteractions[interactionIndex] = interaction
            } else {
                current.toolInteractions.append(interaction)
            }
        }

        if let assistantID,
           let candidateMessage = candidate.messages.first(where: { $0.id == assistantID }),
           let messageIndex = current.messages.firstIndex(where: { $0.id == assistantID }),
           let candidateSegment = candidateMessage.processSegments.last(where: {
               $0.kind == .toolActivity && $0.toolCallID == toolCallID
           }) {
            var message = current.messages[messageIndex]
            if let segmentIndex = message.processSegments.lastIndex(where: {
                $0.kind == .toolActivity && $0.toolCallID == toolCallID
            }) {
                message.processSegments[segmentIndex] = candidateSegment
            } else {
                message.processSegments.append(candidateSegment)
            }
            message.markContentChanged()
            message.saveCurrentAssistantVariant()
            current.messages[messageIndex] = message
        }

        // The committed candidate and the live UI forked from the same source.
        // Advance beyond both clocks so the follow-up save cannot collide with
        // the committed revision while carrying different content.
        current.updatedAt = max(current.updatedAt, candidate.updatedAt)
        current.persistenceRevision = max(
            current.persistenceRevision,
            candidate.persistenceRevision
        )
        touchSession(&current)
        sessions[index] = current
        return false
    }

    private func failToolProcessSegmentAfterCommitFailure(
        assistantID: UUID,
        toolCall: ToolCall,
        result: ToolResult
    ) {
        finishToolProcessSegment(
            id: assistantID,
            toolCall: toolCall,
            result: result,
            persist: false,
            statusOverride: .failed
        )
    }

    /// 第 108 条：查记录时按编号读另存的原文。
    nonisolated static let fullToolOutputLookup: @Sendable (UUID) async -> String? = {
        await ConversationDatabase.shared.toolFullOutput(outputID: $0)
    }

    /// 第 108 条：要另存原文的——给模型的截过（`archiveContent`），或给模型的这份长到记录里存不下。
    /// 邮箱这类"内容坚决不存"的（有 `persistedContent`）不另存。
    static func fullOutputToArchive(_ result: ToolResult) -> String? {
        guard result.persistedContent == nil else { return nil }
        if let archive = result.archiveContent { return archive }
        return result.content.count > ToolHistoryTextPolicy.maxStoredCharacters ? result.content : nil
    }

    private func addingToolReference(
        _ shortID: String,
        imageReference: String? = nil,
        to result: ToolResult
    ) -> ToolResult {
        var updated = result
        if let imageReference {
            updated.media?.imageRef = imageReference
        }
        if let data = result.content.data(using: .utf8),
           var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if object["tool_ref"] == nil {
                object["tool_ref"] = shortID
            } else {
                object["interaction_ref"] = shortID
            }
            if let imageReference {
                object["image_ref"] = imageReference
            }
            // 第 108 条（10-30 用户："只要调用工具就告诉他可以调用工具查询记录"）：每个结果带一句怎么查完整记录。
            // 进了历史就不再变，不伤缓存。查记录、读技能这几个本身不带。
            if !ToolHistoryTextPolicy.hintlessToolNames.contains(result.name) {
                object["history_hint"] = ToolHistoryTextPolicy.historyHint
            }
            if let encoded = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.sortedKeys]
            ), let content = String(data: encoded, encoding: .utf8) {
                updated.content = content
                return updated
            }
        }

        updated.content = #"{"ok":false,"error":"invalid tool result","tool_ref":"\#(shortID)"}"#
        return updated
    }

    private func toolInteractionStatus(for result: ToolResult) -> ToolInteractionStatus {
        guard let object = decodedToolResult(result.content),
              object["ok"] as? Bool == false else {
            return .completed
        }
        return .failed
    }

    private func toolInteractionStatus(
        forDatabaseStatus status: String
    ) -> ToolInteractionStatus {
        switch status {
        case ConversationDatabase.ToolCallStatus.finished:
            return .completed
        case ConversationDatabase.ToolCallStatus.failed:
            return .failed
        case ConversationDatabase.ToolCallStatus.notExecuted:
            return .notExecuted
        case ConversationDatabase.ToolCallStatus.running,
             ConversationDatabase.ToolCallStatus.planned:
            return .failed
        default:
            return .failed
        }
    }

    private func assistantProcessStatus(
        _ status: ToolInteractionStatus
    ) -> AssistantProcessStatus {
        switch status {
        case .completed:
            return .completed
        case .failed:
            return .failed
        case .notExecuted:
            return .notExecuted
        }
    }

    private func toolInteractionAppSummary(
        toolName: String,
        purpose: String,
        result: ToolResult,
        status: ToolInteractionStatus
    ) -> String {
        let prefix = "调用 \(toolName)，用于“\(toolSummaryLine(purpose, limit: 90))”。"
        guard let object = decodedToolResult(result.content) else {
            return prefix + "工具返回非结构化结果，完整输出已保存。"
        }

        if status == .failed || object["ok"] as? Bool == false {
            let error = toolSummaryLine((object["error"] as? String) ?? "未知错误", limit: 120)
            if let errorCode = object["error_code"] as? String, !errorCode.isEmpty {
                return prefix + "调用失败（\(toolSummaryLine(errorCode, limit: 60))）：\(error)。"
            }
            return prefix + "调用失败：\(error)。"
        }

        switch toolName {
        case ToolDefinition.updateMemory.name:
            return prefix + "长期记忆写入完成。"
        case ToolDefinition.replaceMemory.name:
            return prefix + "长期记忆替换完成。"
        case ToolDefinition.deleteMemory.name:
            return prefix + "长期记忆删除完成。"
        case ToolDefinition.retrieveContext.name:
            return retrieveContextAppSummary(prefix: prefix, object: object)
        case ToolDefinition.retrieveToolHistory.name:
            return retrieveToolHistoryAppSummary(prefix: prefix, object: object)
        default:
            if let statusText = object["status"] as? String, !statusText.isEmpty {
                return prefix + "调用完成，状态：\(toolSummaryLine(statusText, limit: 80))。"
            }
            return prefix + "调用完成，完整结果已保存。"
        }
    }

    private func retrieveContextAppSummary(prefix: String, object: [String: Any]) -> String {
        let mode = (object["mode"] as? String) ?? "search"
        if mode == "tool_context_window" {
            let messages = (object["messages"] as? [Any]) ?? []
            let matched = (object["matched"] as? Bool) ?? !messages.isEmpty
            if matched {
                return prefix + "按 tool_ref 检索旧上下文，返回 \(messages.count) 条原始消息片段。"
            }
            return prefix + "按 tool_ref 检索旧上下文，未找到关联原始消息。"
        }

        let snippets = (object["snippets"] as? [Any]) ?? []
        if snippets.isEmpty {
            return prefix + "检索旧上下文，未找到相关片段。"
        }
        return prefix + "检索旧上下文，返回 \(snippets.count) 条相关片段。"
    }

    private func retrieveToolHistoryAppSummary(prefix: String, object: [String: Any]) -> String {
        let records = (object["records"] as? [Any]) ?? []
        let matchedCount = (object["matched_count"] as? NSNumber)?.intValue ?? records.count
        let includeOutput = (object["include_output"] as? Bool) ?? false
        let hasMore = (object["has_more"] as? Bool) ?? (matchedCount > records.count)

        guard !records.isEmpty else {
            return prefix + "检索工具调用记录，未找到匹配记录。"
        }

        var details = "检索工具调用记录，返回 \(records.count) 条"
        if matchedCount > records.count {
            details += "，共匹配 \(matchedCount) 条"
        }
        if includeOutput {
            details += "，包含完整参数和输出切片"
        }
        if hasMore {
            details += "，还有更多结果"
        }
        return prefix + "\(details)。"
    }

    private func toolSummaryLine(_ text: String, limit: Int) -> String {
        let normalized = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count > limit else {
            return normalized
        }
        return String(normalized.prefix(limit)) + "..."
    }

    private func toolPurpose(from call: ToolCall, fallbackPrompt: String) -> String {
        guard let data = call.argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let purpose = object["purpose"] as? String else {
            return fallbackToolPurpose(toolName: call.name, prompt: fallbackPrompt)
        }
        let trimmed = purpose
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallbackToolPurpose(toolName: call.name, prompt: fallbackPrompt) : String(trimmed.prefix(60))
    }

    private func fallbackToolPurpose(toolName: String, prompt: String) -> String {
        let trimmedPrompt = prompt
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrompt.isEmpty {
            return "处理用户请求：\(String(trimmedPrompt.prefix(60)))"
        }
        return "处理当前请求时调用 \(toolName)。"
    }

    private func toolInteractionFallbackPrompt(userMessageID: UUID?) -> String {
        guard let userMessageID,
              let location = messageLocation(id: userMessageID) else {
            return ""
        }
        return sessions[location.sessionIndex].messages[location.messageIndex].text
    }

    private func isMemoryToolCall(_ toolCall: ToolCall) -> Bool {
        isMemoryToolName(toolCall.name)
    }

    private func isMemoryToolName(_ name: String) -> Bool {
        name == ToolDefinition.updateMemory.name
            || name == ToolDefinition.replaceMemory.name
            || name == ToolDefinition.deleteMemory.name
    }

    private func memoryTools(
        for context: ModelContext,
        configuration: APIConfiguration,
        memoryToolsEnabled: Bool,
        advancedToolsEnabled: Bool = false,
        toolHistoryEnabled: Bool
    ) -> [ToolDefinition] {
        guard configuration.protocolMode.supportsLocalTools else {
            return []
        }

        var tools: [ToolDefinition] = []
        if memoryToolsEnabled {
            tools.append(.updateMemory)
            tools.append(.replaceMemory)
            tools.append(.deleteMemory)
            tools.append(.readMemory)
        }
        if advancedToolsEnabled {
            // 2026-10-21 第 52 条：高级工具开关放代码执行（①）和 App 自己的浏览器（④）；原来的 6 个数学工具已下线。
            tools.append(.runJavaScript)
            // 浏览器（第 75 条）：没读技能只给 load_browser_skill；读过（没被压缩掉）就一直给全套。
            if context.loadedSkills.contains(ToolDefinition.loadBrowserSkill.name) {
                tools.append(contentsOf: ToolDefinition.webBrowserTools)
                // 截图、看网页图片只给支持图片输入的模型（协议还要能带图）。
                if canSeeToolImages(configuration) {
                    tools.append(contentsOf: ToolDefinition.webBrowserImageTools)
                }
            } else {
                tools.append(.loadBrowserSkill)
            }
            // 文件（第 81 条）：同上，读过文件技能才给读写文件的几个工具。
            if context.loadedSkills.contains(ToolDefinition.loadFileSkill.name) {
                tools.append(contentsOf: ToolDefinition.fileTools)
            } else {
                tools.append(.loadFileSkill)
            }
            // 搜旧对话（⑤）：有别的对话才有东西可搜。
            if sessions.count > 1 {
                tools.append(contentsOf: ToolDefinition.conversationSearchTools)
            }
            // 系统"提醒事项"、闹钟（第 116、117 条；第 120 条改成读技能）：同上，读过才给，闹钟只有 iOS 26 起有。
            if context.loadedSkills.contains(ToolDefinition.loadPhoneSkill.name) {
                tools.append(contentsOf: ToolDefinition.phoneTools)
            } else {
                tools.append(.loadPhoneSkill)
            }
            // AI 问你问题（10-22 晚）。
            tools.append(.askUser)
        }
        // 第 104 条：查以前的完整内容（工具记录全文、压缩前的原文）照读浏览器技能的办法：没读只给 load_history_skill，
        // 读过（没被压缩掉）才给查询工具，规则随读技能的结果给。工具列表只在读的那一下变。
        if toolHistoryEnabled || context.compactSummary != nil {
            if context.loadedSkills.contains(ToolDefinition.loadHistorySkill.name) {
                if context.compactSummary != nil {
                    tools.append(.retrieveContext)
                }
                if toolHistoryEnabled {
                    tools.append(.retrieveToolHistory)
                }
            } else {
                tools.append(.loadHistorySkill)
            }
        }
        if context.readImageEnabled {
            tools.append(.viewEarlierImage)
        }
        return tools.map { $0.addingProgressParameter() }
    }

    /// 取压缩前的图（第 76 条 `view_earlier_image`，走原来 `readImageEnabled` 这条线）：压缩掉的那部分里有图、
    /// 接口能把图随工具结果带过去、模型能看图，才给。压缩前图都在上下文里，用不着它；压缩那次缓存本来就不中，这时加上不多花。
    private func shouldOfferReadImage(
        session: ChatSession,
        configuration: APIConfiguration
    ) -> Bool {
        configuration.protocolMode.supportsLocalTools
            && configuration.protocolMode.canCarryReadImageMedia
            && featureCapability(for: configuration).imageInput == .supported
            && !session.compactedImages.isEmpty
    }

    // MARK: - Context and compaction preflight

    private func preflightContextWindowIfNeeded(
        configuration: APIConfiguration,
        apiKey: String
    ) async -> APIConfiguration {
        let normalized = configuration.providerCompatibleConfiguration.normalizedContextWindowConfiguration()
        let existingMetadata = normalized.discoveredMetadata(for: normalized.model)
        let needsContextMetadata = normalized.contextWindowTokens == 0
            && existingMetadata?.contextWindowTokens == nil
        guard needsContextMetadata,
              !normalized.protocolMode.isImageGeneration,
              !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !normalized.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return refreshedConfigurationSnapshot(from: normalized)
        }

        do {
            let discoveredModels = try await probeModels(for: normalized, apiKey: apiKey)
            if let discovered = discoveredModels.first(where: {
                isSameContextModel($0.model, normalized.model)
            }),
               !discovered.metadata.isEmpty {
                var didUpdate = false
                updateDiscoveredModelMetadata(
                    discovered.metadata,
                    for: normalized.id,
                    model: normalized.model,
                    didUpdate: &didUpdate
                )
                if didUpdate {
                    persist()
                }
            }
        } catch {
        }

        return refreshedConfigurationSnapshot(from: normalized)
    }

    private func refreshedConfigurationSnapshot(from configuration: APIConfiguration) -> APIConfiguration {
        guard let stored = settings.configurations.first(where: { $0.id == configuration.id }) else {
            return configuration.providerCompatibleConfiguration.normalizedContextWindowConfiguration()
        }

        var refreshed = configuration
        refreshed.discoveredModels = stored.discoveredModels
        refreshed.discoveredModelMetadata = stored.discoveredModelMetadata
        return refreshed.providerCompatibleConfiguration.normalizedContextWindowConfiguration()
    }


    private func shouldAutoCompactBeforeSend(
        sessionSnapshot: ChatSession,
        configuration: APIConfiguration,
        request: ChatRequest,
        apiKey: String
    ) -> Bool {
        guard contextCompactionMode(in: sessionSnapshot) == .automatic,
              !isSending(sessionID: sessionSnapshot.id),
              !compactingSessionIDs.contains(sessionSnapshot.id),
              !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !configuration.protocolMode.isImageGeneration,
              shouldAutoCompactForSend(
                sessionSnapshot: sessionSnapshot,
                configuration: configuration,
                request: request,
                apiKey: apiKey
              ) else {
            return false
        }
        return true
    }

    private func shouldAutoCompactForSend(
        sessionSnapshot: ChatSession,
        configuration: APIConfiguration,
        request: ChatRequest,
        apiKey: String
    ) -> Bool {
        contextCompactionMode(in: sessionSnapshot) == .automatic
            && !compactingSessionIDs.contains(sessionSnapshot.id)
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !configuration.protocolMode.isImageGeneration
            && compactionEngine.shouldAutoCompact(
                session: sessionSnapshot,
                request: request,
                configuration: configuration
            )
            // 第 79 条：这条自己就超了模型一次能读的量，压了也装不下，不白花压缩的钱。
            && !requestAloneExceedsContextWindow(request, configuration: configuration)
    }

    private enum TooLargeCompaction {
        case compacted(ChatSession)
        case skipped(RequestTooLargeError.Outcome)
    }

    /// 服务商说太大以后压缩一次前面的聊天（第 79 条）。关了自动压缩、这条自己就超了（压了也没用）、没东西可压，都不压。
    private func compactAfterRequestTooLarge(
        sessionSnapshot: ChatSession,
        configuration: APIConfiguration,
        request: ChatRequest,
        apiKey: String,
        assistantID: UUID
    ) async -> TooLargeCompaction {
        guard contextCompactionMode(in: sessionSnapshot) == .automatic else {
            return .skipped(.compactionOff)
        }
        guard !requestAloneExceedsContextWindow(request, configuration: configuration) else {
            return .skipped(.messageTooLong)
        }
        guard compactionEngine.canCompact(sessionSnapshot) else {
            return .skipped(.nothingToCompact)
        }
        let compacted = await compactSessionIfNeededBeforeSend(
            sessionSnapshot: sessionSnapshot,
            configurationSnapshot: configuration,
            request: request,
            apiKeySnapshot: apiKey,
            assistantID: assistantID,
            force: true
        )
        guard let state = compacted.activeCompactState,
              state.id != sessionSnapshot.activeCompactState?.id else {
            return .skipped(.compactionFailed)
        }
        return .compacted(compacted)
    }

    /// 这次要发的这条（连附件）自己就超过模型一次能读的量：压缩前面的聊天也腾不出地方。查不到模型能读多少时不算超。
    private func requestAloneExceedsContextWindow(_ request: ChatRequest, configuration: APIConfiguration) -> Bool {
        guard let window = configuration.knownContextWindowTokens else { return false }
        let imageCount = request.attachments.filter { $0.kind == .image }.count
        let tokens = ContextTokenEstimator.tokens(request.prompt, configuration: configuration)
            + imageCount * AttachmentLimits.estimatedTokensPerImage
        return tokens >= window
    }

    /// 第 104 条③：压缩请求照平时发送建（系统提示、工具、长期记忆那一份、历史都和上一次请求一字不差），
    /// `CompactionEngine` 再在最后接一条压缩要求。`session` 里正在写的回答不算（还没写完），这一问算历史。
    private func compactionRequest(session: ChatSession, configuration: APIConfiguration, apiKey: String) -> CompactionRequest {
        let isToolCompatible = configuration.protocolMode.supportsLocalTools
        let memoryEnabled = longTermMemoryEnabled(in: session)
        let memoryText: String
        if let snapshot = session.memorySnapshot, snapshot.compactStateID == session.activeCompactState?.id {
            memoryText = snapshot.text
        } else {
            memoryText = memoryEnabled ? ((try? memoryStore.load()) ?? "") : ""
        }
        let memoryToolsOn = memoryEnabled && isToolCompatible
        let advancedTools = isToolCompatible && session.conversationSettings?.advancedToolsEnabled == true
        let retrieval = session.activeCompactState != nil
        let toolHistory = shouldOfferToolHistoryLookup(
            session: session,
            isToolCompatibleProtocol: isToolCompatible,
            otherToolsOffered: memoryToolsOn || advancedTools
        )
        let readImage = shouldOfferReadImage(session: session, configuration: configuration)
        var request = ChatRequest(prompt: "")
        request.parameterPlan = resolveParameterPlan(for: configuration)
        let context = modelContextBuilder.build(
            request: request,
            session: session,
            configuration: configuration,
            apiKey: apiKey,
            memoryText: memoryText,
            memoryEnabled: memoryEnabled,
            toolsEnabled: memoryToolsOn,
            advancedToolsEnabled: advancedTools,
            loadedSkills: session.loadedSkills(currentAssistantID: nil),
            retrievalEnabled: retrieval,
            toolHistoryEnabled: toolHistory,
            readImageEnabled: readImage,
            canSendPDFDerivedImages: canTransmitPDFDerivedImages(for: configuration)
        )
        let usesTools = isToolCompatible && (memoryToolsOn || advancedTools || retrieval || toolHistory || readImage)
        let tools = usesTools
            ? memoryTools(for: context, configuration: configuration, memoryToolsEnabled: memoryToolsOn,
                          advancedToolsEnabled: advancedTools, toolHistoryEnabled: toolHistory)
            : []
        return CompactionRequest(context: context, tools: tools)
    }

    /// 自动压缩（发前、回答中途共用）：压缩并存到对话上；对话在这期间变了（压缩结果不再对得上）返回 nil。
    /// "正在压缩"的标记和状态文字由调用方管。
    private func compactAndStore(
        sessionSnapshot: ChatSession,
        configuration: APIConfiguration,
        apiKey: String
    ) async throws -> ConversationCompactState? {
        let compactState = try await compactionEngine.compact(
            session: sessionSnapshot,
            configuration: configuration,
            apiKey: apiKey,
            request: compactionRequest(session: sessionSnapshot, configuration: configuration, apiKey: apiKey),
            reason: .proactive
        )
        guard let writeIndex = sessions.firstIndex(where: { $0.id == sessionSnapshot.id }),
              sessions[writeIndex].isCompactStateActive(compactState) else {
            return nil
        }
        sessions[writeIndex].storeCompactState(compactState)
        sessions[writeIndex].previousResponseID = nil
        touchSession(&sessions[writeIndex])
        persist()
        return compactState
    }

    /// `force`：服务商已经说太大了（第 79 条），不再按估计判断要不要压，有能压的就压。
    private func compactSessionIfNeededBeforeSend(
        sessionSnapshot: ChatSession,
        configurationSnapshot: APIConfiguration,
        request: ChatRequest,
        apiKeySnapshot: String,
        assistantID: UUID,
        force: Bool = false
    ) async -> ChatSession {
        guard contextCompactionMode(in: sessionSnapshot) == .automatic,
              force
                ? compactionEngine.canCompact(sessionSnapshot)
                : compactionEngine.shouldAutoCompact(
                    session: sessionSnapshot,
                    request: request,
                    configuration: configurationSnapshot
                  ) else {
            return sessionSnapshot
        }

        let sessionID = sessionSnapshot.id
        guard !compactingSessionIDs.contains(sessionID) else {
            return sessionSnapshot
        }

        compactingSessionIDs.insert(sessionID)
        // 第 109 条：过程行里加一行"正在压缩对话…"，压完改"已压缩"，不再弹顶上的横幅；压完下面灰字写等结果的那句（第 147 条起是"正在思考"）。
        let segmentID = beginCompactionSegment(assistantID: assistantID)
        var outcome: AssistantProcessStatus? = .failed
        defer {
            compactingSessionIDs.remove(sessionID)
            finishCompactionSegment(segmentID, assistantID: assistantID, status: outcome)
            updateAssistantStatus(id: assistantID, phase: .waiting)
        }

        do {
            guard let compactState = try await compactAndStore(
                sessionSnapshot: sessionSnapshot,
                configuration: configurationSnapshot,
                apiKey: apiKeySnapshot
            ), let writeIndex = sessions.firstIndex(where: { $0.id == sessionID }) else {
                outcome = nil
                return sessionSnapshot
            }
            outcome = .completed

            var updated = sessionSnapshot
            updated.toolInteractions = sessions[writeIndex].toolInteractions
            updated.referenceLedger = sessions[writeIndex].referenceLedger
            updated.storeCompactState(compactState)
            updated.previousResponseID = nil
            touchSession(&updated)

            if configurationSnapshot.usesServerSideResponsesContext {
                let anchorReferenceDirectory = modelContextBuilder.compactReferenceDirectory(
                    session: updated,
                    compactState: compactState
                )
                do {
                    let responsesContextChain = try await compactionEngine.createResponsesContextAnchor(
                        session: updated,
                        compactState: compactState,
                        configuration: configurationSnapshot,
                        apiKey: apiKeySnapshot
                    )
                    if let responsesContextChain,
                       let writeIndex = sessions.firstIndex(where: { $0.id == sessionID }),
                           sessions[writeIndex].activeCompactState?.id == compactState.id,
                           sessions[writeIndex].isCompactStateActive(compactState),
                           modelContextBuilder.compactReferenceDirectory(
                            session: sessions[writeIndex],
                            compactState: compactState
                           ) == anchorReferenceDirectory,
                           let validatedChain = validatedCurrentResponsesContextChain(
                            responsesContextChain,
                            session: updated
                           ) {
                        // `updated` is the pre-user request snapshot. The live
                        // timeline already contains the in-flight user and
                        // assistant rows, so persisting this earlier anchor on
                        // that newer branch would be incorrect. The completed
                        // response writes the next durable chain.
                        updated.responsesContextChain = validatedChain
                    }
                } catch {
                    // 新链建不起来，这一轮从本地摘要继续；压缩本身成了。
                }
            }
            return updated
        } catch {
            return sessionSnapshot
        }
    }

    private func retryStreamingRequestAfterParameterRejection(
        _ error: Error,
        request: inout ChatRequest,
        configuration: APIConfiguration
    ) -> Bool {
        if let capped = requestCappedAfterOutputTokenLimit(error, request: request, configuration: configuration) {
            request = capped
            return true
        }
        guard let apiError = error as? APIError,
              let body = apiError.parameterRejectionBody else {
            return false
        }

        let rejected = ParameterErrorParser
            .rejectedParameters(in: body, protocolMode: configuration.protocolMode)
            .filter { request.parameterPlan.isSending($0) }

        guard !rejected.isEmpty else {
            return false
        }

        for parameter in rejected {
            request.parameterPlan.clear(parameter)
            recordRejectedParameter(
                configID: configuration.id,
                baseURL: configuration.baseURL,
                protocolMode: configuration.protocolMode,
                model: configuration.model,
                parameter: parameter,
                snippet: body
            )
        }

        return true
    }

    private func previousUserMessageIndex(sessionIndex: Int, before messageIndex: Int) -> Int? {
        guard sessions.indices.contains(sessionIndex), messageIndex > 0 else {
            return nil
        }

        return sessions[sessionIndex].messages[..<messageIndex].lastIndex {
            $0.role == .user && (!$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.attachments.isEmpty)
        }
    }

    private func normalizeContextStateForSnapshot(_ session: inout ChatSession) {
        session.previousResponseID = nil
    }

    private func invalidateModelContextState(for session: inout ChatSession) {
        session.previousResponseID = nil
    }

    private func nextAssistantMessageIndex(sessionIndex: Int, after messageIndex: Int) -> Int? {
        guard sessions.indices.contains(sessionIndex), messageIndex + 1 < sessions[sessionIndex].messages.endIndex else {
            return nil
        }

        return sessions[sessionIndex].messages[(messageIndex + 1)...].firstIndex {
            $0.role == .assistant
        }
    }

    private func assistantStatusText(for phase: AssistantStatusPhase) -> String {
        switch phase {
        case .waiting:
            // 第 147 条：等结果时还没出正文，写"正在思考"（原来"正在生成回复..."）。
            return MessageBubble.thinkingActivityText
        case .retryingWithoutStreaming:
            return "流式响应异常，正在改用非流式继续..."
        case let .retrying(attempt, totalAttempts, error):
            return AssistantStatusLine.joined(status: "正在重试 \(attempt)/\(totalAttempts)", detail: error.line, details: error.details)
        }
    }

    private func updateAssistantStatus(id: UUID, phase: AssistantStatusPhase) {
        guard let location = messageLocation(id: id) else {
            return
        }
        var session = sessions[location.sessionIndex]
        session.messages[location.messageIndex].statusText = assistantStatusText(for: phase)
        session.messages[location.messageIndex].markContentChanged()
        touchSession(&session)
        sessions[location.sessionIndex] = session
    }

    // MARK: - 压缩那一行（第 109 条）

    static let compactionRunningText = "正在压缩对话…"
    /// 第 206 条（11-16）起写"上下文已压缩"；以前存在回答里的"已压缩"显示时也换成这句（`AssistantProcessTimeline`）。
    static let compactionDoneText = "上下文已压缩"
    static let compactionFailedText = "压缩失败"
    static let compactionStoppedText = "压缩已中断"

    /// 回答里开始自动压缩：过程行里加一行"正在压缩对话…"（和工具行一样转圈），放在压缩那一刻的位置
    /// （前面那批工具之后、后面的思考之前）；下面那行灰字先清掉，免得两处都在写。返回这一行的 id。
    private func beginCompactionSegment(assistantID: UUID) -> UUID? {
        guard let location = messageLocation(id: assistantID) else { return nil }
        var session = sessions[location.sessionIndex]
        var message = session.messages[location.messageIndex]
        let segment = AssistantProcessSegment(
            kind: .compaction,
            text: Self.compactionRunningText,
            status: .running,
            reasoningBoundary: message.reasoningText.utf16.count,
            batchIndex: message.processSegments.compactMap(\.batchIndex).max()
        )
        message.processSegments.append(segment)
        message.statusText = ""
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        touchSession(&session)
        sessions[location.sessionIndex] = session
        scheduleOrdinarySessionSave(id: session.id)
        return segment.id
    }

    /// 压完改成"上下文已压缩"，失败、停了改成"压缩失败"；`status` 为 nil（没东西可压）就把这一行拿掉。
    private func finishCompactionSegment(_ segmentID: UUID?, assistantID: UUID, status: AssistantProcessStatus?) {
        guard let segmentID, let location = messageLocation(id: assistantID) else { return }
        var session = sessions[location.sessionIndex]
        var message = session.messages[location.messageIndex]
        guard let index = message.processSegments.firstIndex(where: { $0.id == segmentID }),
              message.processSegments[index].status == .running else { return }
        if let status {
            message.processSegments[index].status = status
            message.processSegments[index].text = status == .completed ? Self.compactionDoneText : Self.compactionFailedText
            message.processSegments[index].completedAt = Date()
        } else {
            message.processSegments.remove(at: index)
        }
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        touchSession(&session)
        sessions[location.sessionIndex] = session
        scheduleOrdinarySessionSave(id: session.id)
    }

    // MARK: - Tool process state

    /// `round`：这批工具是第几轮请求调的（第 66 条）。不知道时（被打断后重试那一批）接着这条回答最后记的那一轮。
    private func appendToolProcessSegments(
        id: UUID,
        toolCalls: [ToolCall],
        reasoningBoundary: Int? = nil,
        round: Int? = nil
    ) {
        guard !toolCalls.isEmpty,
              let location = messageLocation(id: id) else {
            return
        }

        var session = sessions[location.sessionIndex]
        var message = session.messages[location.messageIndex]
        var didChange = false
        // 这批工具之前的思考到此为止；显示时据此把思考按轮放回各自工具上面。
        let boundary = reasoningBoundary ?? message.reasoningText.utf16.count
        let batch = round ?? message.processSegments.compactMap(\.batchIndex).max()

        for toolCall in toolCalls {
            let alreadyExists = message.processSegments.contains {
                $0.kind == .toolActivity
                    && $0.toolCallID == toolCall.id
                    && $0.status == .running
            }
            guard !alreadyExists else {
                continue
            }
            if let interruptedIndex = message.processSegments.lastIndex(where: {
                $0.kind == .toolActivity
                    && $0.toolCallID == toolCall.id
                    && ($0.status == .failed || $0.status == .notExecuted)
            }) {
                message.processSegments[interruptedIndex].status = .running
                message.processSegments[interruptedIndex].text = runningToolProcessText(toolCall: toolCall)
                message.processSegments[interruptedIndex].completedAt = nil
                didChange = true
                continue
            }

            let now = Date()
            if let userMessage = toolCall.normalizedStringArgument(named: "user_message", limit: 120) {
                let text = ToolHistoryTextPolicy.preview(userMessage, maxCharacters: 120)
                if !text.isEmpty {
                    message.processSegments.append(
                        AssistantProcessSegment(
                            kind: .explanation,
                            text: text,
                            toolCallID: toolCall.id,
                            toolName: toolCall.name,
                            createdAt: now,
                            reasoningBoundary: boundary,
                            batchIndex: batch
                        )
                    )
                }
            }

            message.processSegments.append(
                AssistantProcessSegment(
                    kind: .toolActivity,
                    text: runningToolProcessText(toolCall: toolCall),
                    toolCallID: toolCall.id,
                    toolName: toolCall.name,
                    status: .running,
                    createdAt: now,
                    reasoningBoundary: boundary,
                    batchIndex: batch
                )
            )
            didChange = true
        }

        guard didChange else {
            return
        }

        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        touchSession(&session)
        sessions[location.sessionIndex] = session
        scheduleOrdinarySessionSave(id: session.id)
    }

    /// 这一轮以调用工具结束：模型在工具之前说的话单独存成一段，放在这批工具上面；
    /// 正文那块清空，留给下一轮从头写（实时快照一起清，免得定时保存又把它写回正文）。
    private func appendRoundTextSegment(id: UUID, text: String, reasoningBoundary: Int, round: Int) {
        guard let location = messageLocation(id: id) else { return }
        var session = sessions[location.sessionIndex]
        var message = session.messages[location.messageIndex]
        let now = Date()
        message.processSegments.append(
            AssistantProcessSegment(
                kind: .roundText,
                text: text,
                createdAt: now,
                completedAt: now,
                reasoningBoundary: reasoningBoundary,
                batchIndex: round
            )
        )
        message.text = ""
        if let snapshot = streamingPersistenceSnapshots[id] {
            streamingPersistenceSnapshots[id] = StreamingPersistenceSnapshot(
                text: "",
                reasoningText: snapshot.reasoningText
            )
        }
        streamingUpdateState.removeValue(forKey: id)
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        touchSession(&session)
        sessions[location.sessionIndex] = session
        scheduleOrdinarySessionSave(id: session.id)
    }

    private func finishToolProcessSegment(
        id: UUID,
        toolCall: ToolCall,
        result: ToolResult,
        persist: Bool = true,
        statusOverride: AssistantProcessStatus? = nil,
        round: Int? = nil
    ) {
        guard let location = messageLocation(id: id) else { return }
        var session = sessions[location.sessionIndex]
        guard finishToolProcessSegment(
            in: &session,
            assistantID: id,
            toolCall: toolCall,
            result: result,
            statusOverride: statusOverride,
            round: round
        ) else { return }
        sessions[location.sessionIndex] = session
        if persist {
            scheduleOrdinarySessionSave(id: session.id)
        }
    }

    @discardableResult
    private func finishToolProcessSegment(
        in session: inout ChatSession,
        assistantID: UUID,
        toolCall: ToolCall,
        result: ToolResult,
        statusOverride: AssistantProcessStatus? = nil,
        round: Int? = nil
    ) -> Bool {
        guard let messageIndex = session.messages.firstIndex(where: { $0.id == assistantID }) else {
            return false
        }
        var message = session.messages[messageIndex]
        var segmentIndex = message.processSegments.lastIndex(where: {
            $0.kind == .toolActivity
                && $0.toolCallID == toolCall.id
                && $0.status == .running
        })
        if segmentIndex == nil, statusOverride != nil {
            segmentIndex = message.processSegments.lastIndex(where: {
                $0.kind == .toolActivity && $0.toolCallID == toolCall.id
            })
        }
        if segmentIndex == nil,
           statusOverride == .notExecuted || statusOverride == .failed {
            let now = Date()
            let boundary = message.reasoningText.utf16.count
            let batch = round ?? message.processSegments.compactMap(\.batchIndex).max()
            if let userMessage = toolCall.normalizedStringArgument(named: "user_message", limit: 120) {
                let text = ToolHistoryTextPolicy.preview(userMessage, maxCharacters: 120)
                if !text.isEmpty {
                    message.processSegments.append(
                        AssistantProcessSegment(
                            kind: .explanation,
                            text: text,
                            toolCallID: toolCall.id,
                            toolName: toolCall.name,
                            createdAt: now,
                            reasoningBoundary: boundary,
                            batchIndex: batch
                        )
                    )
                }
            }
            message.processSegments.append(
                AssistantProcessSegment(
                    kind: .toolActivity,
                    text: statusOverride == .failed
                        ? "执行已中断"
                        : "工具调用未执行",
                    toolCallID: toolCall.id,
                    toolName: toolCall.name,
                    status: statusOverride,
                    createdAt: now,
                    completedAt: now,
                    reasoningBoundary: boundary,
                    batchIndex: batch
                )
            )
            segmentIndex = message.processSegments.indices.last
        }
        guard let segmentIndex else { return false }

        let outcome = completedToolProcessOutcome(toolName: toolCall.name, result: result)
        message.processSegments[segmentIndex].status = statusOverride ?? outcome.status
        message.processSegments[segmentIndex].text = statusOverride == .notExecuted
            ? "工具调用未执行"
            : statusOverride == .failed
                ? "执行已中断"
                : outcome.text
        // 第 63 条：问你问题的那一段存下题目和回答，聊天里显示成折叠卡片。
        if toolCall.name == ToolDefinition.askUser.name, statusOverride == nil, outcome.status == .completed,
           let object = decodedToolResult(result.content) {
            message.processSegments[segmentIndex].askedQuestions = UserQuestionTool.askedQuestions(toolCall, result: object)
        }
        // 第 81 条：写了文件的那一段存下写了哪些，聊天里挂文件卡片（第 184 条：网页下载存进来的也挂）。
        if toolCall.name == ToolDefinition.writeFile.name || toolCall.name == ToolDefinition.processFiles.name
            || toolCall.name == ToolDefinition.webPageDownload.name,
           statusOverride == nil, outcome.status == .completed,
           let object = decodedToolResult(result.content) {
            let paths = ConversationFileTool.writtenPaths(object)
            message.processSegments[segmentIndex].writtenFiles = paths.isEmpty ? nil : paths
        }
        message.processSegments[segmentIndex].completedAt = Date()
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[messageIndex] = message
        touchSession(&session)
        return true
    }

    private func failRunningToolProcessSegments(
        in message: inout ChatMessage
    ) {
        let now = Date()
        var didChange = false

        for index in message.processSegments.indices
            where message.processSegments[index].kind == .toolActivity
                && message.processSegments[index].status == .running {
            message.processSegments[index].status = .failed
            message.processSegments[index].text = "执行已中断"
            message.processSegments[index].completedAt = now
            didChange = true
        }
        // 第 109 条：压缩那一行也不能一直转圈。
        for index in message.processSegments.indices
            where message.processSegments[index].kind == .compaction
                && message.processSegments[index].status == .running {
            message.processSegments[index].status = .failed
            message.processSegments[index].text = Self.compactionStoppedText
            message.processSegments[index].completedAt = now
            didChange = true
        }

        if didChange {
            message.markContentChanged()
            message.saveCurrentAssistantVariant()
        }
    }

    private func markPendingToolProcessSegmentsAsNotExecuted(
        in message: inout ChatMessage
    ) {
        let now = Date()
        var didChange = false
        for index in message.processSegments.indices
            where message.processSegments[index].kind == .toolActivity
                && message.processSegments[index].status == .running {
            message.processSegments[index].status = .notExecuted
            message.processSegments[index].text = "工具调用未执行"
            message.processSegments[index].completedAt = now
            didChange = true
        }
        if didChange {
            message.markContentChanged()
            message.saveCurrentAssistantVariant()
        }
    }

    /// 浏览器的"正在……"带上要开的网址（用户要求打开的网址在聊天里能看到，第 52 条④）；其余按工具名。
    private func runningToolProcessText(toolCall: ToolCall) -> String {
        if ToolDefinition.webBrowserToolNames.contains(toolCall.name) {
            return WebBrowserTool.runningText(for: toolCall)
        }
        if ToolDefinition.fileToolNames.contains(toolCall.name) {
            return ConversationFileTool.runningText(for: toolCall)
        }
        if PhoneTools.toolNames.contains(toolCall.name) {
            return PhoneTools.runningText(for: toolCall)
        }
        return runningToolProcessText(toolName: toolCall.name)
    }

    private func runningToolProcessText(toolName: String) -> String {
        switch toolName {
        case ToolDefinition.updateMemory.name:
            return "正在新增长期记忆……"
        case ToolDefinition.replaceMemory.name:
            return "正在修改长期记忆……"
        case ToolDefinition.deleteMemory.name:
            return "正在删除长期记忆……"
        case ToolDefinition.retrieveContext.name:
            return "正在查询历史对话……"
        case ToolDefinition.retrieveToolHistory.name:
            return "正在查询历史工具记录……"
        case ToolDefinition.runJavaScript.name:
            return "正在运行代码……"
        case ToolDefinition.loadBrowserSkill.name:
            return "正在读取浏览器技能……"
        case ToolDefinition.loadFileSkill.name:
            return "正在读取文件技能……"
        case ToolDefinition.loadHistorySkill.name:
            return "正在读取查记录技能……"
        case ToolDefinition.loadPhoneSkill.name:
            return "正在读取提醒和闹钟技能……"
        case ToolDefinition.readMemory.name:
            return "正在查看长期记忆……"
        case ToolDefinition.viewEarlierImage.name:
            return "正在查看压缩前的图片……"
        case ToolDefinition.searchConversations.name:
            return "正在搜索旧对话……"
        case ToolDefinition.readConversation.name:
            return "正在读取旧对话……"
        case ToolDefinition.askUser.name:
            return "等你回答问题……"
        default:
            return "正在调用工具……"
        }
    }

    private func cancelledToolProcessText(toolName: String?) -> String {
        switch toolName {
        case ToolDefinition.updateMemory.name:
            return "已取消新增长期记忆"
        case ToolDefinition.replaceMemory.name:
            return "已取消修改长期记忆"
        case ToolDefinition.deleteMemory.name:
            return "已取消删除长期记忆"
        case ToolDefinition.retrieveContext.name:
            return "已取消查询历史对话"
        case ToolDefinition.retrieveToolHistory.name:
            return "已取消查询历史工具记录"
        case .some(ToolDefinition.runJavaScript.name):
            return "已取消运行代码"
        default:
            if let action = toolName.flatMap(AdvancedTools.actionName(forTool:)) {
                return "已取消" + action
            }
            return "已取消工具调用"
        }
    }

    private func completedToolProcessOutcome(
        toolName: String,
        result: ToolResult
    ) -> (status: AssistantProcessStatus, text: String) {
        guard let object = decodedToolResult(result.content) else {
            return (.failed, failedToolProcessText(toolName: toolName, reason: "返回结果无法解析"))
        }

        if object["ok"] as? Bool == false {
            return (.failed, failedToolProcessText(toolName: toolName, reason: ToolFailureText.reason(object)))
        }

        switch toolName {
        case ToolDefinition.updateMemory.name,
             ToolDefinition.replaceMemory.name,
             ToolDefinition.deleteMemory.name:
            switch object["status"] as? String {
            case MemoryWriteStatus.updated.rawValue:
                return (.completed, "已更新长期记忆")
            case MemoryWriteStatus.alreadyExists.rawValue:
                return (.completed, "长期记忆已存在")
            case MemoryWriteStatus.replaced.rawValue:
                return (.completed, "已修改长期记忆")
            case MemoryWriteStatus.deleted.rawValue:
                return (.completed, "已删除长期记忆")
            case MemoryWriteStatus.notFound.rawValue:
                return (.completed, "未找到对应长期记忆")
            default:
                return (.completed, "已完成长期记忆操作")
            }
        case ToolDefinition.retrieveContext.name:
            if object["mode"] as? String == "tool_context_window" {
                let messages = object["messages"] as? [Any] ?? []
                return messages.isEmpty
                    ? (.completed, "未找到相关历史对话")
                    : (.completed, "已查询 \(messages.count) 条相关原始消息")
            }
            let snippets = object["snippets"] as? [Any] ?? []
            return snippets.isEmpty
                ? (.completed, "未找到相关历史对话")
                : (.completed, "已查询 \(snippets.count) 条历史对话")
        case ToolDefinition.retrieveToolHistory.name:
            let records = object["records"] as? [Any] ?? []
            return records.isEmpty
                ? (.completed, "未找到相关工具记录")
                : (.completed, "已查询 \(records.count) 条工具记录")
        case ToolDefinition.runJavaScript.name:
            return (.completed, JSToolExecutor.completedText(object))
        case ToolDefinition.loadBrowserSkill.name:
            return (.completed, "已读取浏览器技能")
        case ToolDefinition.loadHistorySkill.name:
            return (.completed, "已读取查记录技能")
        case ToolDefinition.loadPhoneSkill.name:
            return (.completed, "已读取提醒和闹钟技能")
        case ToolDefinition.readMemory.name:
            return (.completed, "已查看长期记忆")
        case let name where name == ToolDefinition.loadFileSkill.name || ToolDefinition.fileToolNames.contains(name):
            return (.completed, ConversationFileTool.completedText(object, toolName: name))
        case ToolDefinition.viewEarlierImage.name:
            return (.completed, "已查看压缩前的图片 \((object["image_ref"] as? String) ?? "")")
        case let name where ToolDefinition.webBrowserToolNames.contains(name):
            return (.completed, WebBrowserTool.completedText(object))
        case ToolDefinition.askUser.name:
            return (.completed, UserQuestionTool.completedText(object))
        case let name where PhoneTools.toolNames.contains(name):
            return (.completed, PhoneTools.completedText(object, toolName: name))
        case ToolDefinition.searchConversations.name:
            let hits = object["hits"] as? [Any] ?? []
            return hits.isEmpty
                ? (.completed, "没有找到相关的旧对话")
                : (.completed, "已在旧对话里找到 \(hits.count) 条")
        case ToolDefinition.readConversation.name:
            let title = toolSummaryLine((object["conversation_title"] as? String) ?? "", limit: 30)
            let count = (object["messages"] as? [Any])?.count ?? 0
            return (.completed, "已读取旧对话\(title.isEmpty ? "" : "《\(title)》")的 \(count) 条消息")
        default:
            return (.completed, "工具调用已完成")
        }
    }

    private func failedToolProcessText(toolName: String, reason: String) -> String {
        let action: String
        switch toolName {
        case ToolDefinition.updateMemory.name:
            action = "新增长期记忆"
        case ToolDefinition.replaceMemory.name:
            action = "修改长期记忆"
        case ToolDefinition.deleteMemory.name:
            action = "删除长期记忆"
        case ToolDefinition.retrieveContext.name:
            action = "查询历史对话"
        case ToolDefinition.retrieveToolHistory.name:
            action = "查询历史工具记录"
        case ToolDefinition.runJavaScript.name:
            action = "运行代码"
        default:
            action = AdvancedTools.actionName(forTool: toolName) ?? "工具调用"
        }
        return "\(action)失败：\(reason)"
    }

    private func updateAssistantStatusIfNeeded(id: UUID, phase: AssistantStatusPhase?) {
        guard let phase else {
            clearAssistantStatus(id: id)
            return
        }
        updateAssistantStatus(id: id, phase: phase)
    }

    private func clearAssistantStatus(id: UUID) {
        guard let location = messageLocation(id: id) else {
            return
        }
        var session = sessions[location.sessionIndex]
        guard !session.messages[location.messageIndex].statusText.isEmpty else {
            return
        }
        session.messages[location.messageIndex].statusText = ""
        session.messages[location.messageIndex].markContentChanged()
        touchSession(&session)
        sessions[location.sessionIndex] = session
    }

    private func shouldStreamToolResponse(configuration: APIConfiguration) -> Bool {
        configuration.protocolMode.supportsStreaming && configuration.streamResponses
    }

    // MARK: - Tool streaming

    private func streamToolResponse(
        request: ChatRequest,
        sessionSnapshot: ChatSession,
        configurationSnapshot: APIConfiguration,
        apiKeySnapshot: String,
        modelContext: ModelContext,
        tools: [ToolDefinition],
        existingReasoningText: String,
        assistantID: UUID,
        sendID: UUID?
    ) async throws -> ToolStreamResponse {
        clearAssistantStatus(id: assistantID)
        updateAssistantMessage(
            id: assistantID,
            text: "",
            reasoningText: existingReasoningText,
            isStreaming: true
        )

        let accumulated = StreamingPersistenceSnapshot(
            text: "",
            reasoningText: existingReasoningText
        )
        streamingPersistenceSnapshots[assistantID] = accumulated
        let accumulatedReasoning = StreamingTextAccumulator()
        var toolCalls: [ToolCall] = []
        var responseID: String?
        var tokenUsage: ClientTokenUsage?
        var streamedDeltaCount = 0

        do {
            for try await event in client.stream(
                request: request,
                session: sessionSnapshot,
                configuration: configurationSnapshot,
                apiKey: apiKeySnapshot,
                modelContext: modelContext,
                tools: tools
            ) {
                if let sendID {
                    try checkSendCancellation(sendID)
                }
                switch event {
                case let .textDelta(delta):
                    accumulated.appendText(delta)
                case let .reasoningDelta(delta):
                    accumulated.appendReasoning(delta)
                    accumulatedReasoning.append(delta)
                case let .responseID(id):
                    responseID = id
                    continue
                case let .tokenUsage(usage):
                    tokenUsage = usage
                    continue
                case let .toolCall(toolCall):
                    toolCalls.append(toolCall)
                    continue
                }
                updateAssistantMessageIfNeeded(
                    id: assistantID,
                    snapshot: accumulated
                )
                streamedDeltaCount += 1
                if streamedDeltaCount.isMultiple(of: 8) {
                    await Task.yield()
                    if let sendID {
                        try checkSendCancellation(sendID)
                    }
                }
            }

            if let sendID {
                try checkSendCancellation(sendID)
            }
            guard !accumulated.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !accumulatedReasoning.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !toolCalls.isEmpty else {
                throw APIError.emptyResponse
            }
        } catch {
            // Stop and retry can replace this message while the transport is
            // unwinding. Only the current send may publish a partial result.
            if let sendID, activeSendIDs[sessionSnapshot.id] != sendID {
                throw APIError.cancelled
            }
            if isCancellation(error) || isLikelyBackgroundInterruption(error) {
                if isStorageInterruptedGeneration(assistantID: assistantID) {
                    throw error
                }
                if !accumulated.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !accumulatedReasoning.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    updateAssistantMessage(
                        id: assistantID,
                        text: accumulated.text,
                        reasoningText: accumulated.reasoningText,
                        isStreaming: true
                    )
                }
                throw error
            }

            let completeToolCalls = completeToolCalls(in: toolCalls)
            let failure = ToolStreamFailure(
                underlyingError: error,
                partialText: accumulated.text,
                partialReasoningText: accumulatedReasoning.value,
                existingReasoningText: existingReasoningText,
                completeToolCalls: completeToolCalls
            )

            // 第 112 条：最大输出长度超了服务商的上限，按它说的数再流一次（每次都比上次小，不会一直重发）。
            if !failure.hasReplaySensitiveOutput,
               let capped = requestCappedAfterOutputTokenLimit(
                error,
                request: request,
                configuration: configurationSnapshot
               ) {
                if let sendID {
                    try checkSendCancellation(sendID)
                }
                return try await streamToolResponse(
                    request: capped,
                    sessionSnapshot: sessionSnapshot,
                    configurationSnapshot: configurationSnapshot,
                    apiKeySnapshot: apiKeySnapshot,
                    modelContext: modelContext,
                    tools: tools,
                    existingReasoningText: existingReasoningText,
                    assistantID: assistantID,
                    sendID: sendID
                )
            }

            if !failure.hasReplaySensitiveOutput,
               shouldRetryWithoutStreaming(after: error) {
                if let sendID {
                    try checkSendCancellation(sendID)
                }
                updateAssistantStatus(id: assistantID, phase: .retryingWithoutStreaming)
                if DevelopmentDiagnostics.enabled(.network) {
                    Self.toolStreamLogger.notice(
                        "retry_without_streaming protocol=\(configurationSnapshot.protocolMode.rawValue, privacy: .public) reason=\(self.toolStreamFallbackReason(error), privacy: .public) tools=\(tools.count, privacy: .public)"
                    )
                }

                var fallbackConfiguration = configurationSnapshot
                fallbackConfiguration.streamResponses = false
                do {
                    let result = try await client.send(
                        request: request,
                        session: sessionSnapshot,
                        configuration: fallbackConfiguration,
                        apiKey: apiKeySnapshot,
                        modelContext: modelContext,
                        tools: tools
                    )
                    if let sendID {
                        try checkSendCancellation(sendID)
                    }
                    return ToolStreamResponse(result: result, usedNonStreamingFallback: true)
                } catch {
                    Self.toolStreamLogger.error(
                        "retry_without_streaming_failed protocol=\(configurationSnapshot.protocolMode.rawValue, privacy: .public) reason=\(self.toolStreamFallbackReason(error), privacy: .public)"
                    )
                    throw error
                }
            }

            guard failure.hasReplaySensitiveOutput else {
                throw error
            }
            updateAssistantMessage(
                id: assistantID,
                text: failure.partialText,
                reasoningText: failure.displayedReasoningText,
                isStreaming: true
            )
            throw failure
        }

        updateAssistantMessage(
            id: assistantID,
            text: accumulated.text,
            reasoningText: accumulated.reasoningText,
            isStreaming: true
        )
        UsageLedger.finishStreamInBackground(
            usage: tokenUsage,
            hadToolCalls: !toolCalls.isEmpty,
            configuration: configurationSnapshot,
            sessionID: sessionSnapshot.id,
            request: request,
            modelContext: modelContext,
            tools: tools
        )
        return ToolStreamResponse(
            result: ClientResult(
                text: accumulated.text,
                reasoningText: accumulatedReasoning.value,
                responseID: responseID,
                usage: tokenUsage,
                hasReasoningContent: !accumulatedReasoning.value
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty,
                toolCalls: toolCalls
            ),
            usedNonStreamingFallback: false
        )
    }

    private func completeToolCalls(in toolCalls: [ToolCall]) -> [ToolCall] {
        toolCalls.filter { toolCall in
            guard !toolCall.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let data = toolCall.argumentsJSON.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
                return false
            }
            return true
        }
    }

    // MARK: - Assistant updates and image summaries

    private func updateAssistantMessage(id: UUID, text: String, reasoningText: String, isStreaming: Bool) {
        guard !isStorageInterruptedGeneration(assistantID: id) else { return }
        PresentationDiagnostics.event(
            isStreaming ? "stream.snapshot.flush" : "stream.snapshot.terminal",
            value: text.utf16.count + reasoningText.utf16.count
        )
        streamingUpdateState.removeValue(forKey: id)
        if isStreaming {
            streamingPersistenceSnapshots[id] = StreamingPersistenceSnapshot(
                text: text,
                reasoningText: reasoningText
            )
        } else {
            streamingPersistenceSnapshots.removeValue(forKey: id)
        }
        guard let location = messageLocation(id: id) else {
            return
        }
        var session = sessions[location.sessionIndex]
        session.messages[location.messageIndex].text = text
        session.messages[location.messageIndex].reasoningText = reasoningText
        session.messages[location.messageIndex].isStreaming = isStreaming
        session.messages[location.messageIndex].statusText = ""
        session.messages[location.messageIndex].markContentChanged()
        if !isStreaming {
            session.messages[location.messageIndex].saveCurrentAssistantVariant()
        }
        touchSession(&session)
        sessions[location.sessionIndex] = session
    }

    private func updateAssistantMessageIfNeeded(
        id: UUID,
        snapshot: StreamingPersistenceSnapshot
    ) {
        guard !isStorageInterruptedGeneration(assistantID: id) else { return }
        PresentationDiagnostics.event(
            "stream.snapshot.considered",
            value: snapshot.textUTF16Count + snapshot.reasoningUTF16Count
        )
        let state = streamingUpdateState[id]
        let textCount = snapshot.textUTF16Count
        let reasoningCount = snapshot.reasoningUTF16Count
        guard state?.textUTF16Count != textCount || state?.reasoningUTF16Count != reasoningCount else {
            return
        }
        PresentationDiagnostics.event(
            "stream.snapshot.published",
            value: textCount + reasoningCount
        )
        streamingUpdateState[id] = StreamingUpdateState(
            textUTF16Count: textCount,
            reasoningUTF16Count: reasoningCount
        )
        guard let location = messageLocation(id: id) else {
            return
        }
        var session = sessions[location.sessionIndex]
        if state?.textUTF16Count != textCount {
            session.messages[location.messageIndex].text = snapshot.text
        }
        if state?.reasoningUTF16Count != reasoningCount {
            session.messages[location.messageIndex].reasoningText = snapshot.reasoningText
        }
        session.messages[location.messageIndex].isStreaming = true
        session.messages[location.messageIndex].statusText = ""
        session.messages[location.messageIndex].markContentChanged()
        touchSession(&session)
        let message = session.messages[location.messageIndex]
        replaceSession(session, at: location.sessionIndex, streaming: true)
        publishStreamingMessage(message)
    }

    private func updateAssistantResult(id: UUID, result: ClientResult) {
        guard !isStorageInterruptedGeneration(assistantID: id) else { return }
        streamingUpdateState.removeValue(forKey: id)
        liveContextTokens.removeValue(forKey: id)
        streamingPersistenceSnapshots[id] = StreamingPersistenceSnapshot(
            text: result.text,
            reasoningText: result.reasoningText
        )
        guard let location = messageLocation(id: id) else {
            return
        }
        var session = sessions[location.sessionIndex]
        session.messages[location.messageIndex].text = result.text
        session.messages[location.messageIndex].reasoningText = result.reasoningText
        session.messages[location.messageIndex].imageURL = result.imageURL
        session.messages[location.messageIndex].isImageDataMissing = false
        session.messages[location.messageIndex].imageDataURL = result.imageDataURL
        session.messages[location.messageIndex].isStreaming = false
        session.messages[location.messageIndex].statusText = ""
        session.messages[location.messageIndex].markContentChanged()
        session.messages[location.messageIndex].saveCurrentAssistantVariant()
        touchSession(&session)
        sessions[location.sessionIndex] = session
    }

    /// 第 183 条（11-13）：回答没正常写完（停了、断了、出错）时，把中途最后算到的上下文数记在这条回答上，右上角之后按它算。
    private func recordLiveContextTokens(into message: inout ChatMessage) {
        guard let live = liveContextTokens.removeValue(forKey: message.id) else { return }
        if message.contextTokenCount == nil {
            message.contextTokenCount = live
        }
    }

    private func finishAssistantMessage(
        id: UUID,
        responseID: String?,
        tokenUsage: ClientTokenUsage?,
        contextTokenCount: Int?,
        configurationSnapshot: APIConfiguration,
        apiKeySnapshot: String,
        writeLease: ResponsesContextWriteLease?
    ) {
        guard !isStorageInterruptedGeneration(assistantID: id) else { return }
        streamingUpdateState.removeValue(forKey: id)
        liveContextTokens.removeValue(forKey: id)
        guard let location = messageLocation(id: id) else {
            return
        }
        var session = sessions[location.sessionIndex]
        session.messages[location.messageIndex].isStreaming = false
        session.messages[location.messageIndex].statusText = ""
        session.messages[location.messageIndex].completedAt = Date()
        session.messages[location.messageIndex].tokenCount = tokenUsage?.totalTokenCount
        session.messages[location.messageIndex].inputTokenCount = tokenUsage?.inputTokenCount
        session.messages[location.messageIndex].outputTokenCount = tokenUsage?.outputTokenCount
        session.messages[location.messageIndex].contextTokenCount = contextTokenCount
        session.messages[location.messageIndex].markContentChanged()
        session.messages[location.messageIndex].saveCurrentAssistantVariant()
        session.responsesContextChain = responseID.flatMap {
            validatedNewResponsesContextChain(
                responseID: $0,
                session: session,
                configurationSnapshot: configurationSnapshot,
                apiKeySnapshot: apiKeySnapshot,
                writeLease: writeLease
            )
        }
        markFirstResponseCompletedSuccessfully(
            assistantID: id,
            in: &session
        )
        touchSession(&session)
        sessions[location.sessionIndex] = session
        finishGenerationPersistenceIfNeeded(
            assistantID: id,
            sessionID: session.id,
            status: ConversationDatabase.GenerationStatus.finished
        )
    }

    private func validatedNewResponsesContextChain(
        responseID: String,
        session: ChatSession,
        configurationSnapshot: APIConfiguration,
        apiKeySnapshot: String,
        writeLease: ResponsesContextWriteLease?
    ) -> ResponsesContextChain? {
        guard let writeLease,
              responsesContextWriteLeaseIsCurrent(writeLease, in: session) else {
            return nil
        }
        guard let candidate = session.makeResponsesContextChain(
            responseID: responseID,
            configuration: configurationSnapshot,
            apiKey: apiKeySnapshot
        ) else {
            return nil
        }
        let liveConfiguration = effectiveConfiguration(for: session)
            .providerCompatibleConfiguration
        let liveAPIKey = apiKey(for: liveConfiguration)
        return session.validatedResponsesContextChain(
            candidate,
            configuration: liveConfiguration,
            apiKey: liveAPIKey
        )
    }

    private func makeResponsesContextWriteLease(
        generationStartSession: ChatSession,
        requestSessionSnapshot: ChatSession,
        userMessageID: UUID?,
        assistantMessageID: UUID,
        sendID: UUID
    ) -> ResponsesContextWriteLease? {
        guard generationStartSession.id == requestSessionSnapshot.id,
              let userMessageID,
              let userBranchFingerprint = generationStartSession
                .modelContextBranchFingerprint(through: userMessageID),
              let assistantVariantID = generationStartSession
                .activeAssistantVariantID(for: assistantMessageID),
              let requestBinding = requestSessionSnapshot.responsesContextBinding() else {
            return nil
        }
        return ResponsesContextWriteLease(
            sessionID: generationStartSession.id,
            sendID: sendID,
            userMessageID: userMessageID,
            userBranchFingerprint: userBranchFingerprint,
            assistantMessageID: assistantMessageID,
            assistantVariantID: assistantVariantID,
            compactStateFingerprint: requestBinding.compactStateFingerprint
        )
    }

    private func responsesContextWriteLeaseIsCurrent(
        _ lease: ResponsesContextWriteLease,
        in session: ChatSession
    ) -> Bool {
        guard session.id == lease.sessionID,
              activeSendIDs[session.id] == lease.sendID,
              session.modelContextBranchFingerprint(through: lease.userMessageID)
                == lease.userBranchFingerprint,
              session.activeAssistantVariantID(for: lease.assistantMessageID)
                == lease.assistantVariantID,
              session.messages.last?.id == lease.assistantMessageID,
              session.responsesContextBinding()?.compactStateFingerprint
                == lease.compactStateFingerprint else {
            return false
        }
        return true
    }

    private func validatedCurrentResponsesContextChain(
        _ candidate: ResponsesContextChain,
        session: ChatSession
    ) -> ResponsesContextChain? {
        let liveConfiguration = effectiveConfiguration(for: session)
            .providerCompatibleConfiguration
        return session.validatedResponsesContextChain(
            candidate,
            configuration: liveConfiguration,
            apiKey: apiKey(for: liveConfiguration)
        )
    }

    private func shouldStartAutomaticTitleGeneration(
        in session: ChatSession
    ) -> Bool {
        guard session.titleGenerationState == .awaitingFirstResponse,
              session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              session.pendingAutomaticTitle == nil else {
            return false
        }
        return !session.messages.contains {
            $0.role == .user || $0.role == .assistant
        }
    }

    /// 第 183 条（11-13，用户："如果已经有标题了 就自动加上"；又："如果中断了就停下 没有中断就回答结束出现"）：
    /// 第一条回答还在写时标题先存着，回答结束（写完、被停下、被打断、出错都算）时用上（`finishSendOperation`）；
    /// 回答结束后才生成好的，生成好就用上。不再等第一条回答成功（以前回答被打断的对话一直没标题）。开 App 时存着没用上的也补上。
    @discardableResult
    private func applyPendingAutomaticTitleIfReady(to session: inout ChatSession) -> Bool {
        let candidate = session.pendingAutomaticTitle?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let firstAnswerID = session.messages.first { $0.role == .assistant }?.id
        guard session.titleGenerationState == .pending,
              session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let candidate,
              !candidate.isEmpty,
              firstAnswerID == nil || activeSendAssistantMessageIDs[session.id] != firstAnswerID else {
            return false
        }
        session.title = candidate
        session.pendingAutomaticTitle = nil
        session.titleGenerationState = .generated
        return true
    }

    private func markFirstResponseCompletedSuccessfully(
        assistantID: UUID,
        in session: inout ChatSession
    ) {
        guard session.titleGenerationState == .pending,
              session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let conversationMessages = session.messages.filter {
            $0.role == .user || $0.role == .assistant
        }
        guard conversationMessages.first?.role == .user,
              let firstAssistant = conversationMessages.dropFirst().first(where: {
                  $0.role == .assistant
              }),
              firstAssistant.id == assistantID else {
            return
        }
        session.firstResponseCompletedSuccessfully = true
    }

    private func schedulePendingAutomaticTitlesAfterLaunch() {
        guard isConversationDatabaseReady else { return }
        let pendingSessionIDs = sessions.compactMap { session -> UUID? in
            guard session.titleGenerationState == .pending,
                  session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return session.id
        }
        for sessionID in pendingSessionIDs {
            let hasStoredCandidate = sessions.first(where: { $0.id == sessionID })?
                .pendingAutomaticTitle?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty == false
            if hasStoredCandidate {
                _ = commitPendingAutomaticTitleIfReady(for: sessionID)
            } else {
                scheduleAutomaticTitleGeneration(for: sessionID)
            }
        }
    }

    private func scheduleAutomaticTitleGeneration(for sessionID: UUID) {
        guard isConversationDatabaseReady,
              titleGenerationTasks[sessionID] == nil,
              let session = sessions.first(where: { $0.id == sessionID }),
              session.titleGenerationState == .pending,
              session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              session.pendingAutomaticTitle == nil,
              let user = session.messages.first(where: { $0.role == .user }) else {
            return
        }

        guard let titleRequest = automaticTitleRequestConfiguration(for: session) else {
            finishAutomaticTitleGeneration(sessionID: sessionID, title: nil)
            return
        }

        let taskID = UUID()
        titleGenerationTaskIDs[sessionID] = taskID
        let prompt = automaticTitlePrompt(user: user)
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                finishTitleGenerationTask(sessionID: sessionID, taskID: taskID)
            }

            var request = ChatRequest(prompt: prompt)
            request.parameterPlan = ResolvedParameterPlan(maxTokens: 256)
            let context = ModelContext(
                systemInstruction: titleRequest.configuration.instructions,
                recentMessages: [],
                currentRequest: request,
                conversationMemoryMode: .manualTranscript,
                shouldUsePreviousResponseID: false,
                previousResponseID: nil,
                readImageEnabled: false,
                referenceLedger: SessionReferenceLedger()
            )

            do {
                let result = try await UsageLedger.$context.withValue(.init(sessionID: sessionID, kind: .title)) {
                    try await OpenAIClient().send(
                        request: request,
                        session: ChatSession(messages: []),
                        configuration: titleRequest.configuration,
                        apiKey: titleRequest.apiKey,
                        modelContext: context,
                        tools: []
                    )
                }
                guard !Task.isCancelled else { return }
                let title = normalizedAutomaticConversationTitle(result.text)
                finishAutomaticTitleGeneration(
                    sessionID: sessionID,
                    title: title.isEmpty ? nil : title
                )
            } catch {
                guard !Task.isCancelled else { return }
                finishAutomaticTitleGeneration(sessionID: sessionID, title: nil)
            }
        }
        titleGenerationTasks[sessionID] = task
    }

    private func automaticTitleRequestConfiguration(
        for session: ChatSession
    ) -> (configuration: APIConfiguration, apiKey: String)? {
        var candidates = [effectiveConfiguration(for: session)]
        candidates.append(contentsOf: settings.configurations)
        var seenConfigurationIDs = Set<UUID>()

        for candidate in candidates {
            guard seenConfigurationIDs.insert(candidate.id).inserted else {
                continue
            }
            var configuration = candidate.providerCompatibleConfiguration
            guard configuration.hasSelectedRequestFormat,
                  !configuration.protocolMode.isImageGeneration,
                  !configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            configuration.streamResponses = false
            configuration.nativeWebSearchEnabled = false
            configuration.nativeWebSearchStrategyOverride = nil
            configuration.memoryMode = .manualTranscript
            configuration.instructions = """
            你只负责根据用户首次发送的内容，为聊天 App 生成一个会话标题。只输出一个简短、准确的中文标题，不要回答用户的问题，不要解释，不要加“标题”前缀，不要使用引号、Markdown、编号或句号。标题应概括用户真正想讨论或完成的事情，不要泄露无关细节。
            """
            return (configuration, apiKey(for: configuration))
        }
        return nil
    }

    private func automaticTitlePrompt(user: ChatMessage) -> String {
        var userText = user.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachmentNames = user.attachments.map { attachment in
            let kind = attachment.kind == .image ? "图片" : "附件"
            return "[\(kind)：\(attachment.displayName)]"
        }
        if !attachmentNames.isEmpty {
            userText += (userText.isEmpty ? "" : "\n") + attachmentNames.joined(separator: " ")
        }
        let safeUserText = automaticTitleExcerpt(userText, limit: 4_000)
        return """
        请根据下面的用户首次发送内容生成会话标题。只输出标题本身，建议不超过 20 个中文字符，不要回答或执行用户的请求。

        [用户]
        \(safeUserText)
        [用户结束]
        """
    }

    private func automaticTitleExcerpt(_ text: String, limit: Int) -> String {
        let redacted = ToolHistoryTextPolicy.redacted(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard redacted.count > limit else {
            return redacted
        }
        return String(redacted.prefix(limit)) + "…"
    }

    private func normalizedAutomaticConversationTitle(_ text: String) -> String {
        let firstLine = ToolHistoryTextPolicy.redacted(text)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
        var title = firstLine
            .replacingOccurrences(
                of: #"^(?:会话标题|对话标题|标题)\s*[:：]\s*"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"^(?:[-*#•]+\s*|\d{1,3}\s*[.)、：:]\s*)"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”‘’《》【】`*_#-：:。.!！?？"))
        if title.count > 30 {
            title = String(title.prefix(30))
        }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func finishAutomaticTitleGeneration(sessionID: UUID, title: String?) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }),
              sessions[index].titleGenerationState == .pending,
              sessions[index].title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        var session = sessions[index]
        if let title, !title.isEmpty {
            session.pendingAutomaticTitle = title
            _ = applyPendingAutomaticTitleIfReady(to: &session)
        } else {
            session.pendingAutomaticTitle = nil
            session.titleGenerationState = .failed
        }
        touchSession(&session)
        sessions[index] = session
        scheduleOrdinarySessionSave(id: sessionID)
    }

    @discardableResult
    private func commitPendingAutomaticTitleIfReady(for sessionID: UUID) -> Bool {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else {
            return false
        }
        var session = sessions[index]
        guard applyPendingAutomaticTitleIfReady(to: &session) else {
            return false
        }
        touchSession(&session)
        sessions[index] = session
        scheduleOrdinarySessionSave(id: sessionID)
        return true
    }

    private func finishTitleGenerationTask(sessionID: UUID, taskID: UUID) {
        guard titleGenerationTaskIDs[sessionID] == taskID else {
            return
        }
        titleGenerationTaskIDs.removeValue(forKey: sessionID)
        titleGenerationTasks.removeValue(forKey: sessionID)
    }

    private func cancelTitleGeneration(for sessionID: UUID) {
        titleGenerationTaskIDs.removeValue(forKey: sessionID)
        titleGenerationTasks.removeValue(forKey: sessionID)?.cancel()
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[index].pendingAutomaticTitle = nil
            sessions[index].firstResponseCompletedSuccessfully = false
        }
    }

    private func updateAssistantError(id: UUID, error: Error) {
        guard !isStorageInterruptedGeneration(assistantID: id) else { return }
        streamingUpdateState.removeValue(forKey: id)
        guard let location = messageLocation(id: id) else {
            return
        }
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let errorDetails = (error as? APIError)?.errorDetails ?? (error as? RequestTooLargeError)?.errorDetails
        var session = sessions[location.sessionIndex]
        if let snapshot = streamingPersistenceSnapshots[id] {
            session.messages[location.messageIndex].text = snapshot.text
            session.messages[location.messageIndex].reasoningText = snapshot.reasoningText
        }
        let existingText = session.messages[location.messageIndex].text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if existingText.isEmpty {
            session.messages[location.messageIndex].text = "请求失败"
        }
        session.messages[location.messageIndex].isStreaming = false
        session.messages[location.messageIndex].statusText = ""
        failRunningToolProcessSegments(in: &session.messages[location.messageIndex])
        recordLiveContextTokens(into: &session.messages[location.messageIndex])
        session.messages[location.messageIndex].errorDescription = message
        session.messages[location.messageIndex].errorDetails = errorDetails
        session.messages[location.messageIndex].completedAt = Date()
        session.messages[location.messageIndex].markContentChanged()
        session.messages[location.messageIndex].saveCurrentAssistantVariant()
        touchSession(&session)
        sessions[location.sessionIndex] = session
        streamingPersistenceSnapshots[id] = StreamingPersistenceSnapshot(
            text: session.messages[location.messageIndex].text,
            reasoningText: session.messages[location.messageIndex].reasoningText
        )
        finishGenerationPersistenceIfNeeded(
            assistantID: id,
            sessionID: session.id,
            status: ConversationDatabase.GenerationStatus.failed
        )
    }

    private func updateAssistantAfterToolStreamFailure(id: UUID, failure: ToolStreamFailure) {
        guard !isStorageInterruptedGeneration(assistantID: id) else { return }
        streamingUpdateState.removeValue(forKey: id)
        streamingPersistenceSnapshots[id] = StreamingPersistenceSnapshot(
            text: failure.partialText,
            reasoningText: failure.displayedReasoningText
        )
        guard let location = messageLocation(id: id) else {
            return
        }

        var session = sessions[location.sessionIndex]
        let existingText = session.messages[location.messageIndex].text
        let existingReasoning = session.messages[location.messageIndex].reasoningText
        let resolvedText = failure.partialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? existingText
            : failure.partialText
        let resolvedReasoning = failure.displayedReasoningText
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? existingReasoning
            : failure.displayedReasoningText
        session.messages[location.messageIndex].text = resolvedText
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "请求失败"
            : resolvedText
        session.messages[location.messageIndex].reasoningText = resolvedReasoning
        recordLiveContextTokens(into: &session.messages[location.messageIndex])
        session.messages[location.messageIndex].isStreaming = false
        session.messages[location.messageIndex].statusText = ""
        session.messages[location.messageIndex].errorDescription = failure.errorDescription
        session.messages[location.messageIndex].errorDetails = failure.errorDetails
        session.messages[location.messageIndex].completedAt = Date()
        if !failure.completeToolCalls.isEmpty {
            markPendingToolProcessSegmentsAsNotExecuted(
                in: &session.messages[location.messageIndex]
            )
        }
        session.messages[location.messageIndex].markContentChanged()
        session.messages[location.messageIndex].saveCurrentAssistantVariant()
        touchSession(&session)
        sessions[location.sessionIndex] = session
        streamingPersistenceSnapshots[id] = StreamingPersistenceSnapshot(
            text: session.messages[location.messageIndex].text,
            reasoningText: session.messages[location.messageIndex].reasoningText
        )
        finishGenerationPersistenceIfNeeded(
            assistantID: id,
            sessionID: session.id,
            status: ConversationDatabase.GenerationStatus.failed
        )
    }

    /// 第 112 条：服务商嫌最大输出长度太大、报了能接受多少——按它的数改好这次请求返回（模型的上限顺手记下）；不是这种错返回 nil。
    private func requestCappedAfterOutputTokenLimit(
        _ error: Error,
        request: ChatRequest,
        configuration: APIConfiguration
    ) -> ChatRequest? {
        let normalized = configuration.providerCompatibleConfiguration
        guard let feedback = OutputTokenLimitFeedbackParser.retryFeedback(
            for: error,
            sent: request.parameterPlan.maxTokens ?? normalized.implicitMaxTokens
        ) else {
            return nil
        }
        if case let .modelLimit(limit) = feedback {
            learnOutputTokenLimit(limit, configID: normalized.id, protocolMode: normalized.protocolMode, model: normalized.model)
        }
        var capped = request
        capped.parameterPlan.maxTokens = feedback.tokens
        return capped
    }

    /// 第 112 条：记下服务商报的输出上限（和上下文长度一样记进模型信息，百炼原生按端点记）。以后 Claude 格式默认按它发。
    func learnOutputTokenLimit(_ limit: Int, configID: UUID, protocolMode: APIProtocolMode, model: String) {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0, !trimmedModel.isEmpty, !isConfigurationDraft(configID) else {
            return
        }
        let endpointKind: DashScopeGenerationEndpointKind
        switch protocolMode {
        case .dashScopeChat: endpointKind = .text
        case .dashScopeMultimodalChat: endpointKind = .multimodal
        default: endpointKind = .unknown
        }
        let metadata = endpointKind == .unknown
            ? DiscoveredModelMetadata(outputTokenLimit: limit)
            : DiscoveredModelMetadata(
                dashScopeEndpointFeedback: [endpointKind: DashScopeEndpointTokenLimits(outputTokenLimit: limit)]
            )
        var didUpdate = false
        for index in settings.configurations.indices where settings.configurations[index].id == configID {
            updateDiscoveredModelMetadata(metadata, at: index, model: trimmedModel, didUpdate: &didUpdate)
        }
        if didUpdate {
            persist()
        }
    }

    private func learnFallbackContextWindowIfNeeded(from error: Error, configuration: APIConfiguration) {
        let normalized = configuration.providerCompatibleConfiguration.normalizedContextWindowConfiguration()
        guard normalized.contextWindowTokens == 0,
              let tokens = ContextWindowFeedbackParser.contextWindowTokens(from: error) else {
            return
        }

        var didUpdate = false
        let endpointKind = normalized.protocolMode.isDashScopeNativeChat
            ? normalized.resolvedDashScopeEndpointKind()
            : nil
        updateDiscoveredContextWindow(
            tokens,
            for: normalized.id,
            model: normalized.model,
            dashScopeEndpointKind: endpointKind,
            didUpdate: &didUpdate
        )

        if didUpdate {
            persist()
        }
    }

    private func updateDiscoveredContextWindow(
        _ tokens: Int,
        for configID: UUID,
        model: String,
        dashScopeEndpointKind: DashScopeGenerationEndpointKind?,
        didUpdate: inout Bool
    ) {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            return
        }

        for index in settings.configurations.indices where settings.configurations[index].id == configID {
            let metadata: DiscoveredModelMetadata
            if let dashScopeEndpointKind,
               dashScopeEndpointKind != .unknown {
                metadata = DiscoveredModelMetadata(
                    dashScopeEndpointFeedback: [
                        dashScopeEndpointKind: DashScopeEndpointTokenLimits(
                            contextWindowTokens: tokens
                        )
                    ]
                )
            } else {
                metadata = DiscoveredModelMetadata(
                    contextWindowTokens: tokens,
                    contextWindowSource: .requestFeedback
                )
            }
            updateDiscoveredModelMetadata(
                metadata,
                at: index,
                model: trimmedModel,
                didUpdate: &didUpdate
            )
        }
    }

    func updateDiscoveredModelMetadata(
        _ metadata: DiscoveredModelMetadata,
        for configID: UUID,
        model: String,
        didUpdate: inout Bool
    ) {
        guard !isConfigurationDraft(configID) else {
            return
        }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty,
              !metadata.sanitized().isEmpty else {
            return
        }

        for index in settings.configurations.indices where settings.configurations[index].id == configID {
            updateDiscoveredModelMetadata(
                metadata,
                at: index,
                model: trimmedModel,
                didUpdate: &didUpdate
            )
        }
    }

    private func updateDiscoveredModelMetadata(
        _ metadata: DiscoveredModelMetadata,
        at index: Int,
        model: String,
        didUpdate: inout Bool
    ) {
        let sanitized = metadata.sanitized()
        guard !sanitized.isEmpty else {
            return
        }
        let merged = settings.configurations[index]
            .discoveredMetadata(for: model)?
            .merging(sanitized) ?? sanitized

        if settings.configurations[index].discoveredMetadata(for: model) == merged {
            return
        }

        settings.configurations[index].setDiscoveredMetadata(merged, for: model)
        settings.configurations[index] = settings.configurations[index].normalizedContextWindowConfiguration()
        didUpdate = true
    }

    private func updateAssistantInterrupted(
        id: UUID,
        partialText: String,
        partialReasoningText: String = "",
        reason: AssistantInterruptionReason
    ) {
        guard !isStorageInterruptedGeneration(assistantID: id) else { return }
        if let location = messageLocation(id: id),
           sessions[location.sessionIndex].messages[location.messageIndex].completedAt != nil {
            return
        }
        if pendingInterruptedToolCancellationIDs.contains(id) {
            return
        }
        if let checkpoint = activeToolBatchCheckpoints[id],
           let sessionID = messageLocation(id: id).map({ sessions[$0.sessionIndex].id }) {
            markRunningToolRecoveryPending(assistantID: id)
            finalizeRunningToolRecovery(
                checkpoint: checkpoint,
                assistantID: id,
                sessionID: sessionID
            )
            return
        }
        streamingUpdateState.removeValue(forKey: id)
        let latestSnapshot = streamingPersistenceSnapshots[id]
        guard let location = messageLocation(id: id) else {
            return
        }

        var session = sessions[location.sessionIndex]
        let existingText = latestSnapshot?.text ?? session.messages[location.messageIndex].text
        let existingReasoning = latestSnapshot?.reasoningText
            ?? session.messages[location.messageIndex].reasoningText
        let resolvedText = partialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? existingText
            : partialText
        let resolvedReasoning = partialReasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? existingReasoning
            : partialReasoningText
        let trimmedResolvedText = resolvedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasGeneratedText = (
            !trimmedResolvedText.isEmpty
                && trimmedResolvedText != "请求已取消"
                && trimmedResolvedText != "请求已暂停"
                && trimmedResolvedText != "请求失败"
        )
        session.messages[location.messageIndex].reasoningText = resolvedReasoning
        recordLiveContextTokens(into: &session.messages[location.messageIndex])
        switch reason {
        case .background:
            if !hasGeneratedText {
                session.messages[location.messageIndex].text = "请求已暂停"
                session.messages[location.messageIndex].errorDescription = BackgroundStopNote.nothingWritten
                session.messages[location.messageIndex].errorDetails = nil
            } else {
                session.messages[location.messageIndex].text = resolvedText
                session.messages[location.messageIndex].errorDescription = BackgroundStopNote.partlyWritten
                session.messages[location.messageIndex].errorDetails = nil
            }
        case .cancelled:
            failRunningToolProcessSegments(in: &session.messages[location.messageIndex])
            session.messages[location.messageIndex].text = hasGeneratedText ? resolvedText : "请求已取消"
            session.messages[location.messageIndex].errorDescription = nil
            session.messages[location.messageIndex].errorDetails = nil
        }
        session.messages[location.messageIndex].isStreaming = false
        session.messages[location.messageIndex].statusText = ""
        session.messages[location.messageIndex].completedAt = Date()
        session.messages[location.messageIndex].markContentChanged()
        session.messages[location.messageIndex].saveCurrentAssistantVariant()
        touchSession(&session)
        sessions[location.sessionIndex] = session
        streamingPersistenceSnapshots[id] = StreamingPersistenceSnapshot(
            text: session.messages[location.messageIndex].text,
            reasoningText: session.messages[location.messageIndex].reasoningText
        )
        let status = reason == .cancelled
            ? ConversationDatabase.GenerationStatus.cancelled
            : ConversationDatabase.GenerationStatus.interrupted
        finishGenerationPersistenceIfNeeded(
            assistantID: id,
            sessionID: session.id,
            status: status
        )
    }

    // MARK: - Cancellation and interruption handling

    /// `assistantIndex`：第 66 条在某一轮切版本时直接给目标版本，不按前后挪。
    private func selectMessageVariant(id: UUID, offset: Int, assistantIndex: Int? = nil) {
        guard !isUpdatingMemory,
              let location = messageLocation(id: id) else {
            return
        }
        guard !isSendingOrCompacting(sessionID: sessions[location.sessionIndex].id) else {
            return
        }

        var session = sessions[location.sessionIndex]
        let continuationStart = location.messageIndex + 1
        let continuationMessages = Array(session.messages[continuationStart...])
        let selectedContinuation: [ChatMessage]?
        switch session.messages[location.messageIndex].role {
        case .assistant:
            if let assistantIndex {
                selectedContinuation = session.messages[location.messageIndex].selectAssistantVariant(
                    at: assistantIndex,
                    archiving: continuationMessages
                )
            } else {
                selectedContinuation = session.messages[location.messageIndex].selectAssistantVariant(
                    offset: offset,
                    archiving: continuationMessages
                )
            }
        case .user:
            selectedContinuation = session.messages[location.messageIndex].selectUserVariant(
                offset: offset,
                archiving: continuationMessages
            )
        case .system:
            selectedContinuation = nil
        }
        guard let selectedContinuation else {
            return
        }
        session.messages.replaceSubrange(
            continuationStart..<session.messages.endIndex,
            with: selectedContinuation
        )
        session.previousResponseID = nil
        touchSession(&session)
        sessions[location.sessionIndex] = session
        persist()
    }

    private func shouldRetryWithoutStreaming(after error: Error) -> Bool {
        if isCancellation(error) || isLikelyBackgroundInterruption(error) {
            return false
        }
        // 具体哪些错能改不流式重发，和压缩共用一份（`APIError.allowsNonStreamingRetry`）。
        return (error as? APIError)?.allowsNonStreamingRetry ?? false
    }

    private func toolStreamFallbackReason(_ error: Error) -> String {
        if let apiError = error as? APIError {
            switch apiError {
            case .emptyResponse:
                return "empty_stream"
            case .invalidResponse:
                return "invalid_stream_response"
            case let .httpStatus(code, _):
                return "http_\(code)"
            case let .providerError(error):
                return "provider_\(error.category.rawValue)"
            case .missingAPIKey, .invalidBaseURL, .cancelled, .unsupportedFeature:
                return "not_retryable"
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return "url_error_\(nsError.code)"
        }
        return "stream_transport_error"
    }

    private func checkSendCancellation(_ sendID: UUID) throws {
        if Task.isCancelled || !activeSendIDs.values.contains(sendID) {
            throw APIError.cancelled
        }
    }

    /// 第 179 条（11-12 用户："我没有切换到后台 竟然也报错了 就告诉我 切换到后台 导致任务中断"）：
    /// 以前"不活跃"或刚不活跃 10 秒内就算，下拉一下通知中心时碰上超时也写成"切到后台"；现在只认真进过后台。
    private func isLikelyBackgroundInterruption(_ error: Error) -> Bool {
        guard appIsInBackground || lastInBackgroundAt.map({ Date().timeIntervalSince($0) < 10 }) == true else {
            return false
        }

        if isCancellation(error) {
            return true
        }

        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else {
            return false
        }

        switch URLError.Code(rawValue: nsError.code) {
        case .cancelled, .networkConnectionLost, .notConnectedToInternet, .timedOut:
            return true
        default:
            return false
        }
    }

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let apiError = error as? APIError {
            switch apiError {
            case .cancelled:
                return true
            case .missingAPIKey, .invalidBaseURL, .invalidResponse, .httpStatus, .providerError, .emptyResponse, .unsupportedFeature:
                return false
            }
        }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == URLError.cancelled.rawValue
    }

    /// 第 138 条：两个提醒和屏幕不锁（11-11 第 173 条拿掉了定位保活），要用时现读设置（回归副本的商店也接上）。
    func connectAnswerBackgroundRun() {
        AnswerBackgroundRun.shared.preferences = { [weak self] in
            guard let settings = self?.settings else { return AnswerBackgroundRun.Preferences() }
            return AnswerBackgroundRun.Preferences(
                stepSound: settings.stepDoneSound, finishAlert: settings.finishAlert, keepScreenAwake: settings.keepScreenAwake
            )
        }
    }

    private func beginSendBackgroundTask(for sessionID: UUID, sendID: UUID) {
        guard sendBackgroundTasks[sessionID] == nil,
              activeSendIDs[sessionID] == sendID else {
            return
        }

        // 第 138 条：记下这个对话在写（提醒、常亮用）。
        AnswerBackgroundRun.shared.begin(sessionID: sessionID)

        let identifier = UIApplication.shared.beginBackgroundTask(
            withName: "Wenxia Send \(sessionID.uuidString)"
        ) { [weak self] in
            Task { @MainActor in
                guard let self,
                      self.activeSendIDs[sessionID] == sendID else {
                    return
                }
                // 第 138 条：30 秒到点停回答，写完提醒里说是被系统停的。
                // 第 180 条：开发版定位保活正护着就不停（商店版 covers 永远 false）。
                // （11-11 第 173 条加的 OpenAI 后台模式 11-12 第 179 条去掉了：很多中转站不认。）
                if !AnswerBackgroundRun.shared.covers(sessionID) {
                    AnswerBackgroundRun.shared.markCutOff(sessionID, title: self.sessions.first { $0.id == sessionID }?.title ?? "")
                    self.sendTasks[sessionID]?.cancel()
                }
                self.endSendBackgroundTask(for: sessionID, sendID: sendID)
            }
        }
        guard identifier != .invalid else {
            return
        }
        sendBackgroundTasks[sessionID] = SendBackgroundTask(
            sendID: sendID,
            identifier: identifier
        )
    }

    private func endSendBackgroundTask(for sessionID: UUID, sendID: UUID) {
        guard let backgroundTask = sendBackgroundTasks[sessionID],
              backgroundTask.sendID == sendID else {
            return
        }

        sendBackgroundTasks.removeValue(forKey: sessionID)
        UIApplication.shared.endBackgroundTask(backgroundTask.identifier)
    }

    private func messageLocation(id: UUID) -> (sessionIndex: Int, messageIndex: Int)? {
        for sessionIndex in sessions.indices {
            if let messageIndex = sessions[sessionIndex].messages.firstIndex(where: { $0.id == id }) {
                return (sessionIndex, messageIndex)
            }
        }
        return nil
    }

    // MARK: - Streaming and generation persistence

    private func scheduleStreamingPersistence(for sessionID: UUID) {
        guard streamingPersistenceTasks[sessionID] == nil else {
            return
        }
        streamingPersistenceTasks[sessionID] = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(
                        nanoseconds: Self.streamingPersistenceIntervalNanoseconds
                    )
                } catch {
                    return
                }
                guard !Task.isCancelled else {
                    return
                }
                self?.flushGenerationDelta(for: sessionID)
            }
        }
    }

    private func stopStreamingPersistence(for sessionID: UUID) {
        streamingPersistenceTasks.removeValue(forKey: sessionID)?.cancel()
        flushGenerationDelta(for: sessionID)
    }

    private func flushGenerationDelta(
        for sessionID: UUID,
        assistantID explicitAssistantID: UUID? = nil
    ) {
        guard streamingPersistenceFlushTasks[sessionID] == nil else {
            streamingPersistenceFlushDirtySessions.insert(sessionID)
            return
        }
        let assistantID = explicitAssistantID ?? activeSendAssistantMessageIDs[sessionID]
        let expectedGenerationID = assistantID
            .flatMap { generationPersistenceStates[$0]?.generationID }
        let expectedSendID = activeSendIDs[sessionID]
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await flushGenerationDeltaAsync(
                for: sessionID,
                assistantID: assistantID,
                expectedGenerationID: expectedGenerationID,
                expectedSendID: expectedSendID
            )
            streamingPersistenceFlushTasks[sessionID] = nil
            if streamingPersistenceFlushDirtySessions.remove(sessionID) != nil {
                flushGenerationDelta(
                    for: sessionID,
                    assistantID: assistantID
                )
            }
        }
        streamingPersistenceFlushTasks[sessionID] = task
    }

    private func persistStreamingCheckpoint(for sessionID: UUID) {
        guard let assistantID = activeSendAssistantMessageIDs[sessionID],
              let snapshot = streamingPersistenceSnapshots[assistantID],
              let location = messageLocation(id: assistantID),
              sessions[location.sessionIndex].id == sessionID else {
            return
        }

        var session = sessions[location.sessionIndex]
        session.messages[location.messageIndex].text = snapshot.text
        session.messages[location.messageIndex].reasoningText = snapshot.reasoningText
        session.messages[location.messageIndex].isStreaming = true
        session.messages[location.messageIndex].statusText = ""
        session.messages[location.messageIndex].markContentChanged()
        touchSession(&session)
        sessions[location.sessionIndex] = session
        flushGenerationDelta(for: sessionID)
    }

    @discardableResult
    private func beginGenerationPersistence(
        session: ChatSession,
        assistantID: UUID
    ) async -> ConversationDatabase.GenerationStartFailure? {
        let sessionID = session.id
        let branchFingerprint = session.modelContextBranchFingerprint(through: assistantID)
        let variantID = session.activeAssistantVariantID(for: assistantID)
        let startResult = await persistence.beginGenerationAsync(
            sessionID: sessionID,
            assistantID: assistantID,
            branchFingerprint: branchFingerprint,
            variantID: variantID,
            session: session
        )
        guard let generationID = startResult.generationID else {
            return startResult.failure ?? .unavailable
        }
        // Attachment fallback can intentionally produce a durable session with
        // a newer timestamp and a missing-image marker. Reconcile that result
        // before declaring the in-memory timestamp clean.
        let durableSession = await persistence.loadSessionAsync(id: sessionID)
        if let durableSession {
            reconcilePersistedSessionIfNeeded(
                requested: session,
                durable: durableSession
            )
            markPersistedSessionIfCurrent(durableSession)
        }
        generationPersistenceStates[assistantID] = GenerationPersistenceState(
            generationID: generationID,
            persistedText: "",
            persistedReasoningText: "",
            nextTextSequence: 0,
            nextReasoningSequence: 0
        )
        storageInterruptedGenerationIDs.removeValue(forKey: assistantID)
        if let current = sessions.first(where: { $0.id == sessionID }),
           let message = current.messages.first(where: { $0.id == assistantID }) {
            // A retry may reuse the assistant message UUID for a new variant;
            // never let a late flush from the previous generation reuse its
            // text cursor or snapshot.
            streamingPersistenceSnapshots[assistantID] = StreamingPersistenceSnapshot(
                text: message.text,
                reasoningText: message.reasoningText
            )
        }
        if sessions.contains(where: { $0.id == sessionID }) {
            // A selected session is written only after the transaction above
            // has committed its row and generation skeleton.
            if selectedSessionID == sessionID {
                _ = persistence.saveSelectedSessionID(sessionID)
            }
        }
        return nil
    }

    private func handleGenerationStartFailure(
        sessionID: UUID,
        sendID: UUID,
        generationStartSession: ChatSession,
        rollbackSession: ChatSession,
        failure: ConversationDatabase.GenerationStartFailure
    ) {
        guard activeSendIDs[sessionID] == sendID,
              rollbackSession.id == sessionID,
              generationStartSession.id == sessionID,
              sessions.contains(where: { $0.id == sessionID }) else {
            return
        }
        restoreFailedGenerationStartTimeline(
            sessionID: sessionID,
            generationStartSession: generationStartSession,
            rollbackSession: rollbackSession
        )
        sendStorageErrorMessages[sessionID] = generationStartFailureMessage(failure)
    }

    private func restoreFailedGenerationStartTimeline(
        sessionID: UUID,
        generationStartSession: ChatSession,
        rollbackSession: ChatSession
    ) {
        guard rollbackSession.id == sessionID,
              generationStartSession.id == sessionID,
              let sessionIndex = sessions.firstIndex(where: { $0.id == sessionID }) else {
            return
        }
        let current = sessions[sessionIndex]
        let restored = rollbackFailedGenerationStart(
            current: current,
            candidate: generationStartSession,
            rollback: rollbackSession
        )
        sessions[sessionIndex] = restored
        if current != generationStartSession {
            // A concurrent title/favorite/settings save may have queued behind
            // the failed gate while still containing the optimistic messages.
            // Submit one corrective snapshot; this never resumes the request.
            scheduleOrdinarySessionSave(id: sessionID)
        }
    }

    /// Reverse only the changes made while preparing this send. If the user
    /// changed unrelated session state while SQLite was waiting (for example
    /// the title, favorite folder or per-chat settings), keep those changes.
    private func rollbackFailedGenerationStart(
        current: ChatSession,
        candidate: ChatSession,
        rollback: ChatSession
    ) -> ChatSession {
        guard current != candidate else { return rollback }

        var restored = current
        restoreFailedSendField(\.title, in: &restored, candidate: candidate, rollback: rollback)
        restoreFailedSendField(\.titleGenerationState, in: &restored, candidate: candidate, rollback: rollback)
        restoreFailedSendField(\.pendingAutomaticTitle, in: &restored, candidate: candidate, rollback: rollback)
        restoreFailedSendField(\.firstResponseCompletedSuccessfully, in: &restored, candidate: candidate, rollback: rollback)
        restored.messages = rollbackFailedSendMessages(
            current: current.messages,
            candidate: candidate.messages,
            rollback: rollback.messages
        )
        restoreFailedSendField(\.corruptionRecords, in: &restored, candidate: candidate, rollback: rollback)
        restoreFailedSendField(\.toolInteractions, in: &restored, candidate: candidate, rollback: rollback)
        restoreFailedSendField(\.referenceLedger, in: &restored, candidate: candidate, rollback: rollback)
        restoreFailedSendField(\.createdAt, in: &restored, candidate: candidate, rollback: rollback)
        restoreFailedSendField(\.updatedAt, in: &restored, candidate: candidate, rollback: rollback)
        restoreFailedSendField(\.persistenceRevision, in: &restored, candidate: candidate, rollback: rollback)
        restoreFailedSendField(\.responsesContextChain, in: &restored, candidate: candidate, rollback: rollback)
        restoreFailedSendField(\.favoriteFolderID, in: &restored, candidate: candidate, rollback: rollback)
        restoreFailedSendField(\.conversationSettings, in: &restored, candidate: candidate, rollback: rollback)
        restoreFailedSendField(\.compactState, in: &restored, candidate: candidate, rollback: rollback)
        restoreFailedSendField(\.compactStates, in: &restored, candidate: candidate, rollback: rollback)
        return restored
    }

    private func restoreFailedSendField<Value: Equatable>(
        _ keyPath: WritableKeyPath<ChatSession, Value>,
        in session: inout ChatSession,
        candidate: ChatSession,
        rollback: ChatSession
    ) {
        guard session[keyPath: keyPath] == candidate[keyPath: keyPath] else {
            return
        }
        session[keyPath: keyPath] = rollback[keyPath: keyPath]
    }

    private func rollbackFailedSendMessages(
        current: [ChatMessage],
        candidate: [ChatMessage],
        rollback: [ChatMessage]
    ) -> [ChatMessage] {
        guard current != candidate else { return rollback }

        let candidateByID = Dictionary(uniqueKeysWithValues: candidate.map { ($0.id, $0) })
        let rollbackByID = Dictionary(uniqueKeysWithValues: rollback.map { ($0.id, $0) })
        var restored = current

        // Messages introduced only for this failed send never belong to the
        // pre-send timeline. Remove them even if the local cancel path changed
        // the waiting placeholder while SQLite was pending.
        restored.removeAll { message in
            guard rollbackByID[message.id] == nil,
                  candidateByID[message.id] != nil else {
                return false
            }
            return true
        }

        // Restore messages changed in place for retry/regeneration, but never
        // overwrite a message the user changed after pressing send.
        for (id, rollbackMessage) in rollbackByID {
            guard let candidateMessage = candidateByID[id],
                  candidateMessage != rollbackMessage,
                  let currentIndex = restored.firstIndex(where: { $0.id == id }),
                  restored[currentIndex] == candidateMessage else {
                continue
            }
            restored[currentIndex] = rollbackMessage
        }

        // Retry can temporarily remove the old continuation. Put those exact
        // baseline messages back at their original relative positions.
        for (rollbackIndex, rollbackMessage) in rollback.enumerated()
            where candidateByID[rollbackMessage.id] == nil
                && !restored.contains(where: { $0.id == rollbackMessage.id }) {
            let precedingIDs = rollback[..<rollbackIndex].reversed().map(\.id)
            if let predecessorIndex = precedingIDs.lazy.compactMap({ id in
                restored.lastIndex(where: { $0.id == id })
            }).first {
                restored.insert(rollbackMessage, at: predecessorIndex + 1)
                continue
            }
            let followingIDs = rollback.dropFirst(rollbackIndex + 1).map(\.id)
            if let successorIndex = followingIDs.lazy.compactMap({ id in
                restored.firstIndex(where: { $0.id == id })
            }).first {
                restored.insert(rollbackMessage, at: successorIndex)
            } else {
                restored.append(rollbackMessage)
            }
        }
        return restored
    }

    private func generationStartFailureMessage(
        _ failure: ConversationDatabase.GenerationStartFailure
    ) -> String {
        switch failure {
        case .locked:
            return "本地存储仍在忙，本次未发送。请稍后再试。"
        case .storageFull:
            return "本地存储空间不足，本次未发送。"
        case .corrupt:
            return "本地数据库异常，本次未发送。"
        case .rejected:
            return "本地会话状态已变化，本次未发送。请重试。"
        case .unavailable:
            return "本地存储不可用，本次未发送。"
        }
    }

    private func streamStorageFailureMessage(
        _ failure: ConversationDatabase.GenerationStartFailure
    ) -> String {
        switch failure {
        case .locked:
            return "本地存储持续繁忙，生成已停止；只保留已确认保存的内容。"
        case .storageFull:
            return "本地存储空间不足，生成已停止；只保留已确认保存的内容。"
        case .corrupt:
            return "本地数据库异常，生成已停止；只保留已确认保存的内容。"
        case .rejected:
            return "本地会话状态已变化，生成已停止；只保留已确认保存的内容。"
        case .unavailable:
            return "本地存储不可用，生成已停止；只保留已确认保存的内容。"
        }
    }

    private func isStorageInterruptedGeneration(
        assistantID: UUID,
        generationID: UUID? = nil
    ) -> Bool {
        guard let interruptedGenerationID = storageInterruptedGenerationIDs[assistantID] else {
            return false
        }
        return generationID == nil || interruptedGenerationID == generationID
    }

    private func handleStreamStorageFailure(
        sessionID: UUID,
        sendID: UUID,
        assistantID: UUID,
        generationID: UUID,
        persistedState: GenerationPersistenceState,
        failure: ConversationDatabase.GenerationStartFailure
    ) {
        guard activeSendIDs[sessionID] == sendID,
              activeSendAssistantMessageIDs[sessionID] == assistantID,
              generationPersistenceStates[assistantID]?.generationID == generationID,
              persistedState.generationID == generationID,
              let location = messageLocation(id: assistantID),
              sessions[location.sessionIndex].id == sessionID else {
            return
        }

        storageInterruptedGenerationIDs[assistantID] = generationID
        streamingPersistenceTasks.removeValue(forKey: sessionID)?.cancel()
        streamingPersistenceFlushDirtySessions.remove(sessionID)
        streamingUpdateState.removeValue(forKey: assistantID)

        // Replace the shared live accumulator before cancelling the request.
        // A late cancellation/error callback can no longer recover bytes that
        // SQLite never confirmed.
        streamingPersistenceSnapshots[assistantID] = StreamingPersistenceSnapshot(
            text: persistedState.persistedText,
            reasoningText: persistedState.persistedReasoningText
        )

        var session = sessions[location.sessionIndex]
        var message = session.messages[location.messageIndex]
        message.text = persistedState.persistedText
        message.reasoningText = persistedState.persistedReasoningText
        message.isStreaming = false
        message.statusText = ""
        message.errorDescription = nil
        message.errorDetails = nil
        message.completedAt = Date()
        message.tokenCount = nil
        message.inputTokenCount = nil
        message.outputTokenCount = nil
        message.contextTokenCount = nil
        failRunningToolProcessSegments(in: &message)
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        session.previousResponseID = nil

        // If the normal completion callback won a very narrow MainActor race,
        // undo its first-response mark. 第 183 条起自动标题不看回答成没成功，已用上的标题不撤。
        if firstResponseTitleGenerationAssistantIDs.contains(assistantID) {
            session.firstResponseCompletedSuccessfully = false
        }

        touchSession(&session)
        sessions[location.sessionIndex] = session
        sendStorageErrorMessages[sessionID] = streamStorageFailureMessage(failure)

        // Mark the UI and durable target first; only then cancel the network
        // task so its catch path cannot publish the unconfirmed tail.
        sendTasks[sessionID]?.cancel()
        finishGenerationPersistenceIfNeeded(
            assistantID: assistantID,
            sessionID: sessionID,
            status: ConversationDatabase.GenerationStatus.interrupted
        )
    }

    private func clearComposerDraftIfUnchanged(
        _ snapshot: ComposerDraftSnapshot
    ) {
        if let sessionID = snapshot.sessionID, sessionID != selectedSessionID {
            // 发出去到这里中间换了对话（第 73 条）：那个对话记着的还是发出去的字就清掉；输入框现在是别的对话的，不动。
            if composerDrafts[sessionID] == snapshot.text {
                setComposerDraft("", for: sessionID)
            }
            guard pendingAttachments == snapshot.attachments else { return }
        } else {
            guard draftText == snapshot.text,
                  pendingAttachments == snapshot.attachments else {
                return
            }
            draftText = ""
        }
        for task in pendingAttachmentParsingTasks.values {
            task.cancel()
        }
        pendingAttachmentParsingTasks.removeAll()
        pendingAttachmentParsingGenerations.removeAll()
        for task in pendingImageFitTasks.values {
            task.cancel()
        }
        pendingImageFitTasks.removeAll()
        pendingAttachmentTextStats.removeAll()
        pendingAttachmentParsingStates.removeAll()
        pendingAttachmentExtractedText.removeAll()
        pendingAttachmentDerivedImages.removeAll()
        pendingAttachmentRepresentationNotes.removeAll()
        for task in pendingFolderCopyTasks.values {
            task.cancel()
        }
        pendingFolderCopyTasks.removeAll()
        for staged in pendingFolderStagedFiles.values {
            ConversationFiles.removeStaged(staged.url)
        }
        pendingFolderStagedFiles.removeAll()
        pendingFolderPlacements.removeAll()
        pendingImageOriginals.removeAll()
        pendingAttachments = []
    }

    private func finishToolAndSessionWithRetry(
        generationID: UUID,
        callID: String,
        status: String,
        result: String?,
        session: ChatSession,
        memoryMutation: MemoryMutationPlan? = nil,
        checkpointResult: ToolResult? = nil,
        allowExistingTerminal: Bool = false
    ) async -> ConversationRepositorySaveResult {
        // 邮箱网页的内容不落盘、浏览器的图不落盘（第 52 条）：tool_calls 和检查点都存落盘形态。
        let storable = checkpointResult?.storableForm
        return await persistence.finishToolAndSessionAsync(
            generationID: generationID,
            callID: callID,
            status: status,
            result: storable?.content ?? result,
            session: session,
            memoryMutation: memoryMutation,
            checkpointResult: storable,
            allowExistingTerminal: allowExistingTerminal
        )
    }

    private func finishGenerationPersistenceIfNeeded(
        assistantID: UUID,
        sessionID: UUID,
        status: String
    ) {
        Task { @MainActor [weak self] in
            await self?.finishGenerationPersistenceIfNeededAsync(
                assistantID: assistantID,
                sessionID: sessionID,
                status: status
            )
        }
    }

    @discardableResult
    private func finishGenerationPersistenceIfNeededAsync(
        assistantID: UUID,
        sessionID: UUID,
        status: String
    ) async -> Bool {
        guard finishingGenerationAssistantIDs.insert(assistantID).inserted else {
            return false
        }
        defer { finishingGenerationAssistantIDs.remove(assistantID) }
        let expectedGenerationID = generationPersistenceStates[assistantID]?.generationID

        return await finishGenerationPersistenceAttemptAsync(
            assistantID: assistantID,
            sessionID: sessionID,
            status: status,
            expectedGenerationID: expectedGenerationID
        )
    }

    private func finishGenerationPersistenceAttemptAsync(
        assistantID: UUID,
        sessionID: UUID,
        status: String,
        expectedGenerationID: UUID?
    ) async -> Bool {
        func effectiveTerminalStatus() -> String {
            if let expectedGenerationID,
               isStorageInterruptedGeneration(
                   assistantID: assistantID,
                   generationID: expectedGenerationID
               ) {
                return ConversationDatabase.GenerationStatus.interrupted
            }
            return status
        }
        if let expectedGenerationID,
           generationPersistenceStates[assistantID]?.generationID != expectedGenerationID {
            return false
        }
        // SQLite can commit the terminal transaction and still return a
        // failure to the caller (for example, after a transient post-commit
        // observation error). Check the durable row before retrying. Otherwise
        // the retry sees a non-writable generation and leaves the in-memory
        // cursor alive even though the session is already safe on disk.
        if let expectedGenerationID,
           await terminalGenerationIsDurable(
               generationID: expectedGenerationID,
               sessionID: sessionID,
               assistantID: assistantID,
               status: effectiveTerminalStatus()
           ) {
            clearGenerationPersistenceState(
                assistantID: assistantID,
                expectedGenerationID: expectedGenerationID
            )
            return true
        }
        if let pendingFlush = streamingPersistenceFlushTasks[sessionID] {
            await pendingFlush.value
        }
        let terminalStatus = effectiveTerminalStatus()
        guard generationPersistenceStates[assistantID] != nil else {
            guard expectedGenerationID == nil else { return false }
            let succeeded = await persistSessionAsync(id: sessionID)
            if succeeded {
                if selectedSessionID == sessionID {
                    _ = persistence.saveSelectedSessionID(sessionID)
                }
                streamingPersistenceSnapshots.removeValue(forKey: assistantID)
            }
            return succeeded
        }

        await flushGenerationDeltaAsync(
            for: sessionID,
            assistantID: assistantID,
            expectedGenerationID: expectedGenerationID
        )
        guard let refreshedState = generationPersistenceStates[assistantID],
              expectedGenerationID == nil || refreshedState.generationID == expectedGenerationID,
              let session = sessions.first(where: { $0.id == sessionID }) else {
            guard expectedGenerationID == nil else { return false }
            let succeeded = await persistSessionAsync(id: sessionID)
            if succeeded {
                if selectedSessionID == sessionID {
                    _ = persistence.saveSelectedSessionID(sessionID)
                }
                if expectedGenerationID == nil {
                    generationPersistenceStates.removeValue(forKey: assistantID)
                }
                streamingPersistenceSnapshots.removeValue(forKey: assistantID)
            }
            return succeeded
        }
        if await persistence.finishGenerationAsync(
            refreshedState.generationID,
            session: session,
            status: terminalStatus
        ) {
            guard expectedGenerationID == nil
                || generationPersistenceStates[assistantID]?.generationID == expectedGenerationID else {
                return false
            }
            if let durable = await persistence.loadSessionAsync(id: sessionID) {
                reconcilePersistedSessionIfNeeded(
                    requested: session,
                    durable: durable
                )
                markPersistedSessionIfCurrent(durable)
            }
            if expectedGenerationID == nil || generationPersistenceStates[assistantID]?.generationID == expectedGenerationID {
                generationPersistenceStates.removeValue(forKey: assistantID)
                streamingPersistenceSnapshots.removeValue(forKey: assistantID)
            }
            return true
        }
        if await terminalGenerationIsDurable(
            generationID: refreshedState.generationID,
            sessionID: sessionID,
            assistantID: assistantID,
            status: terminalStatus
        ) {
            clearGenerationPersistenceState(
                assistantID: assistantID,
                expectedGenerationID: refreshedState.generationID
            )
            return true
        }
        return false
    }

    private func terminalGenerationIsDurable(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        status: String
    ) async -> Bool {
        guard let requested = sessions.first(where: { $0.id == sessionID }),
              requested.messages.contains(where: { $0.id == assistantID }),
              let durable = await persistence.loadSessionAsync(id: sessionID) else {
            return false
        }

        // The database may deliberately replace an unavailable image/attachment
        // with its canonical missing marker while retaining all text and history.
        // Compare against that canonical representation without mutating the
        // live UI session before the terminal commit is confirmed.
        var comparisonSession = requested
        comparisonSession.updatedAt = durable.updatedAt
        comparisonSession.persistenceRevision = durable.persistenceRevision
        for messageIndex in comparisonSession.messages.indices {
            guard let durableMessage = durable.messages.first(where: {
                $0.id == comparisonSession.messages[messageIndex].id
            }) else {
                continue
            }
            mergeStorageDegradation(
                into: &comparisonSession.messages[messageIndex],
                durable: durableMessage
            )
            mergePersistedToolState(
                into: &comparisonSession.messages[messageIndex],
                durable: durableMessage
            )
        }
        mergePersistedToolInteractions(
            into: &comparisonSession,
            durable: durable
        )

        guard await persistence.terminalGenerationMatchesSessionAsync(
                  generationID: generationID,
                  sessionID: sessionID,
                  assistantID: assistantID,
                  status: status,
                  session: comparisonSession
              ) else {
            return false
        }
        reconcilePersistedSessionIfNeeded(requested: requested, durable: durable)
        markPersistedSessionIfCurrent(durable)
        return isSessionDurable(sessionID)
    }

    private func clearGenerationPersistenceState(
        assistantID: UUID,
        expectedGenerationID: UUID?
    ) {
        guard expectedGenerationID == nil
            || generationPersistenceStates[assistantID]?.generationID == expectedGenerationID else {
            return
        }
        generationPersistenceStates.removeValue(forKey: assistantID)
        streamingPersistenceSnapshots.removeValue(forKey: assistantID)
        if let location = messageLocation(id: assistantID) {
            let sessionID = sessions[location.sessionIndex].id
            streamingPersistenceFlushDirtySessions.remove(sessionID)
        }
    }

    private func flushGenerationDeltaAsync(
        for sessionID: UUID,
        assistantID explicitAssistantID: UUID? = nil,
        expectedGenerationID: UUID? = nil,
        expectedSendID: UUID? = nil
    ) async {
        let assistantID = explicitAssistantID ?? activeSendAssistantMessageIDs[sessionID]
        guard let assistantID,
              activeSendAssistantMessageIDs[sessionID] == assistantID || explicitAssistantID != nil,
              let snapshot = streamingPersistenceSnapshots[assistantID],
              let initialState = generationPersistenceStates[assistantID],
              expectedGenerationID == nil || initialState.generationID == expectedGenerationID else {
            return
        }
        // Capture a stable value before the database await. The live mutable
        // snapshot may continue receiving deltas while SQLite is suspended.
        let snapshotText = snapshot.text
        let snapshotReasoningText = snapshot.reasoningText
        var state = initialState

        let textIsSnapshot = !state.persistedText.isEmpty
            && !snapshotText.hasPrefix(state.persistedText)
        let reasoningIsSnapshot = !state.persistedReasoningText.isEmpty
            && !snapshotReasoningText.hasPrefix(state.persistedReasoningText)
        let textDelta = textIsSnapshot
            ? snapshotText
            : delta(after: state.persistedText, in: snapshotText)
        let reasoningDelta = reasoningIsSnapshot
            ? snapshotReasoningText
            : delta(after: state.persistedReasoningText, in: snapshotReasoningText)
        guard !textDelta.isEmpty || !reasoningDelta.isEmpty else {
            return
        }

        var persistenceFailure: ConversationDatabase.GenerationStartFailure?
        if !textDelta.isEmpty {
            let result = await persistence.appendStreamDeltaAsync(
                generationID: state.generationID,
                kind: textIsSnapshot ? "text_snapshot" : "text",
                payload: textDelta,
                sequence: state.nextTextSequence,
                conflictSnapshotPayload: snapshotText
            )
            if result.succeeded {
                state.nextTextSequence += 1
                state.persistedText = snapshotText
            } else {
                persistenceFailure = result.failure ?? .unavailable
            }
        }
        // Do not spend another busy budget after the first confirmed failure.
        // If text succeeded, reasoning still receives its own exact attempt.
        if persistenceFailure == nil, !reasoningDelta.isEmpty {
            let result = await persistence.appendStreamDeltaAsync(
                generationID: state.generationID,
                kind: reasoningIsSnapshot ? "reasoning_snapshot" : "reasoning",
                payload: reasoningDelta,
                sequence: state.nextReasoningSequence,
                conflictSnapshotPayload: snapshotReasoningText
            )
            if result.succeeded {
                state.nextReasoningSequence += 1
                state.persistedReasoningText = snapshotReasoningText
            } else {
                persistenceFailure = result.failure ?? .unavailable
            }
        }

        // The database call above suspends the main actor. If another flush
        // advanced this generation while we were away, never overwrite its
        // newer in-memory cursor with this stale local copy.
        guard let currentState = generationPersistenceStates[assistantID],
              currentState.generationID == state.generationID,
              currentState.generationID == initialState.generationID,
              currentState.persistedText == initialState.persistedText,
              currentState.persistedReasoningText == initialState.persistedReasoningText,
              currentState.nextTextSequence == initialState.nextTextSequence,
              currentState.nextReasoningSequence == initialState.nextReasoningSequence else {
            return
        }
        generationPersistenceStates[assistantID] = state
        if let persistenceFailure,
           let expectedSendID,
           activeSendIDs[sessionID] == expectedSendID,
           activeSendAssistantMessageIDs[sessionID] == assistantID {
            handleStreamStorageFailure(
                sessionID: sessionID,
                sendID: expectedSendID,
                assistantID: assistantID,
                generationID: state.generationID,
                persistedState: state,
                failure: persistenceFailure
            )
        }
    }

    private func delta(after persisted: String, in latest: String) -> String {
        guard !persisted.isEmpty else {
            return latest
        }
        guard latest.hasPrefix(persisted) else {
            return latest
        }
        return String(latest.dropFirst(persisted.count))
    }

    // MARK: - Session persistence and reconciliation

    private func persistSession(id: UUID) -> Bool {
        guard canPersistConversationState,
              let session = sessionSnapshotForPersistence(id: id)?.session else {
            return false
        }
        let result = persistence.saveSession(session)
        if result.succeeded, let durable = result.persistedSession {
            reconcilePersistedSessionIfNeeded(
                requested: session,
                durable: durable
            )
            markPersistedSessionIfCurrent(durable)
        }
        return result.succeeded
    }

    private func persistSessionAsync(id: UUID) async -> Bool {
        guard canPersistConversationState,
              let session = sessionSnapshotForPersistence(id: id)?.session else {
            return false
        }
        let result = await persistence.saveSessionAsync(session)
        if result.succeeded, let durable = result.persistedSession {
            reconcilePersistedSessionIfNeeded(
                requested: session,
                durable: durable
            )
            markPersistedSessionIfCurrent(durable)
        }
        return result.succeeded
    }

    /// Keep the revision clock honest even when a caller changed persisted
    /// content without touching `updatedAt`. Both synchronous and coalesced
    /// asynchronous saves use this gate so stale snapshots cannot be accepted
    /// as the same durable version.
    ///
    /// 2026-10-06：内容校验值每次保存只算这一遍，并且只在时间戳没变时才算（时间戳变了这次一定要存）。
    /// `isDurable` 交回"时间戳和内容都和上次落盘一致"，`persistConversations` 据此跳过，不再重算。
    private func sessionSnapshotForPersistence(id: UUID) -> (session: ChatSession, isDurable: Bool)? {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        var session = sessions[index]
        let timestampMatches = persistedSessionUpdatedAt[id] == session.updatedAt
        let signatureMatches = timestampMatches
            && persistedSessionSignatures[id] == persistenceSignature(for: session)
        if timestampMatches && !signatureMatches {
            touchSession(&session)
            sessions[index] = session
        }
        return (session, signatureMatches)
    }

    /// Coalesces ordinary full-session saves. Critical generation/tool
    /// transactions continue to call their dedicated persistence APIs.
    private func scheduleOrdinarySessionSave(id: UUID) {
        guard isConversationDatabaseReady else { return }
        if ordinarySessionSaveTasks[id] != nil {
            ordinarySessionSaveDirtyIDs.insert(id)
            return
        }
        ordinarySessionSaveTasks[id] = Task { @MainActor [weak self] in
            guard let self else { return false }
            var allSucceeded = true
            repeat {
                self.ordinarySessionSaveDirtyIDs.remove(id)
                allSucceeded = await self.persistSessionAsync(id: id) && allSucceeded
            } while self.ordinarySessionSaveDirtyIDs.contains(id)
            self.ordinarySessionSaveTasks.removeValue(forKey: id)
            return allSucceeded
        }
    }

    private func reconcilePersistedSessionIfNeeded(
        requested: ChatSession,
        durable: ChatSession?
    ) {
        guard let durable,
              durable.id == requested.id,
              let index = sessions.firstIndex(where: { $0.id == requested.id }) else {
            return
        }
        // 第 197 条（2026-11-15，用户手机上发消息报"本地会话状态已变化，本次未发送"）：
        // 以前内存这份在存盘 / 收尾的等待期间被改过（sessions[index] != requested）就整个跳过。
        // 可库里有时会自己把版本号 +1（回答收尾时改了工具状态、带时间戳覆盖的保存），
        // 内存那次改动也 +1，两边版本号一样、内容不一样，之后每次存都被版本检查拒掉，发送就报错。
        // 现在：内存被改过、而且库里版本号不比内存旧（真会撞车）时，把库里已收尾的工具状态合进内存现在这份，
        // 版本号推到比库里新一档，再补存一次。内存比库新的平常情况（流式输出时一直是这样）照旧跳过，不多存。
        let current = sessions[index]
        let memoryChangedMeanwhile = current != requested
        if memoryChangedMeanwhile
            && current.persistenceRevision > durable.persistenceRevision {
            return
        }

        var merged = memoryChangedMeanwhile ? current : requested
        if !memoryChangedMeanwhile {
            merged.updatedAt = durable.updatedAt
        }
        merged.persistenceRevision = max(
            merged.persistenceRevision,
            durable.persistenceRevision
        )
        for messageIndex in merged.messages.indices {
            guard let durableMessage = durable.messages.first(where: {
                $0.id == merged.messages[messageIndex].id
            }) else {
                continue
            }
            mergeStorageDegradation(
                into: &merged.messages[messageIndex],
                durable: durableMessage
            )
            mergePersistedToolState(
                into: &merged.messages[messageIndex],
                durable: durableMessage
            )
        }
        mergePersistedToolInteractions(
            into: &merged,
            durable: durable
        )
        guard memoryChangedMeanwhile else {
            guard merged != requested else {
                return
            }
            sessions[index] = merged
            return
        }
        // 第 197 条：内存这份和库里那份内容不同，版本号必须比库里新，下次存才会被接受。
        if merged.persistenceRevision <= durable.persistenceRevision {
            touchSession(&merged)
        }
        sessions[index] = merged
        scheduleOrdinarySessionSave(id: merged.id)
    }

    private func mergePersistedToolState(
        into message: inout ChatMessage,
        durable: ChatMessage
    ) {
        var didChange = false
        for durableSegment in durable.processSegments {
            guard durableSegment.kind == .toolActivity,
                  let durableStatus = durableSegment.status,
                  durableStatus != .running,
                  let callID = durableSegment.toolCallID else {
                continue
            }
            guard let segmentIndex = message.processSegments.lastIndex(where: {
                $0.kind == .toolActivity && $0.toolCallID == callID
            }) else {
                message.processSegments.append(durableSegment)
                didChange = true
                continue
            }
            if message.processSegments[segmentIndex].status != durableSegment.status
                || message.processSegments[segmentIndex].text != durableSegment.text
                || message.processSegments[segmentIndex].completedAt != durableSegment.completedAt {
                message.processSegments[segmentIndex].status = durableSegment.status
                message.processSegments[segmentIndex].text = durableSegment.text
                message.processSegments[segmentIndex].completedAt = durableSegment.completedAt
                didChange = true
            }
        }
        if didChange {
            message.markContentChanged()
            message.saveCurrentAssistantVariant()
        }
    }

    private func mergePersistedToolInteractions(
        into session: inout ChatSession,
        durable: ChatSession
    ) {
        for durableInteraction in durable.toolInteractions {
            // 调用 ID 要连同回答版本一起对（见上面合并处的说明）。
            guard let interactionIndex = session.toolInteractions.firstIndex(where: {
                $0.id == durableInteraction.id
                    || ($0.callID == durableInteraction.callID
                        && $0.assistantMessageID == durableInteraction.assistantMessageID
                        && $0.assistantVariantID == durableInteraction.assistantVariantID)
            }) else {
                session.toolInteractions.append(durableInteraction)
                continue
            }
            var interaction = session.toolInteractions[interactionIndex]
            if interaction.id != durableInteraction.id {
                session.toolInteractions[interactionIndex] = durableInteraction
                continue
            }
            if interaction.status != durableInteraction.status
                || interaction.appSummary != durableInteraction.appSummary
                || interaction.completedAt != durableInteraction.completedAt {
                interaction.status = durableInteraction.status
                interaction.appSummary = durableInteraction.appSummary
                interaction.completedAt = durableInteraction.completedAt
                session.toolInteractions[interactionIndex] = interaction
            }
        }
    }

    private func mergeStorageDegradation(
        into message: inout ChatMessage,
        durable: ChatMessage
    ) {
        for index in message.attachments.indices {
            guard let durableAttachment = durable.attachments.first(where: {
                $0.id == message.attachments[index].id
            }), durableAttachment.isMissing else {
                continue
            }
            let current = message.attachments[index]
            message.attachments[index] = ChatAttachment(
                id: current.id,
                kind: current.kind,
                filename: current.filename,
                mimeType: current.mimeType,
                byteCount: current.byteCount,
                base64Data: "",
                isMissing: true,
                textEncoding: current.textEncoding,
                contentDigest: durableAttachment.contentDigest,
                derivedFromAttachmentID: current.derivedFromAttachmentID,
                sourcePDFPageNumber: current.sourcePDFPageNumber,
                sourcePDFSequence: current.sourcePDFSequence,
                representationNotes: current.representationNotes,
                localPDFMarkdownPages: current.localPDFMarkdownPages,
                folderFileName: current.folderFileName
            )
        }

        if durable.isImageDataMissing {
            message.imageDataURL = nil
            message.isImageDataMissing = true
        } else if message.imageDataURL != nil, durable.imageDataURL == nil {
            message.imageDataURL = nil
            message.isImageDataMissing = true
        }

        for index in message.assistantVariants.indices {
            guard let durableVariant = durable.assistantVariants.first(where: {
                $0.id == message.assistantVariants[index].id
            }) else {
                continue
            }
            if durableVariant.isImageDataMissing {
                message.assistantVariants[index].imageDataURL = nil
                message.assistantVariants[index].isImageDataMissing = true
            } else if message.assistantVariants[index].imageDataURL != nil,
                      durableVariant.imageDataURL == nil {
                message.assistantVariants[index].imageDataURL = nil
                message.assistantVariants[index].isImageDataMissing = true
            }
            for continuationIndex in message.assistantVariants[index].continuationMessages.indices {
                guard let durableContinuation = durableVariant.continuationMessages.first(where: {
                    $0.id == message.assistantVariants[index].continuationMessages[continuationIndex].id
                }) else {
                    continue
                }
                mergeStorageDegradation(
                    into: &message.assistantVariants[index].continuationMessages[continuationIndex],
                    durable: durableContinuation
                )
            }
        }

        for index in message.userVariants.indices {
            guard let durableVariant = durable.userVariants.first(where: {
                $0.id == message.userVariants[index].id
            }) else {
                continue
            }
            for attachmentIndex in message.userVariants[index].attachments.indices {
                guard let durableAttachment = durableVariant.attachments.first(where: {
                    $0.id == message.userVariants[index].attachments[attachmentIndex].id
                }), durableAttachment.isMissing else {
                    continue
                }
                let current = message.userVariants[index].attachments[attachmentIndex]
                message.userVariants[index].attachments[attachmentIndex] = ChatAttachment(
                    id: current.id,
                    kind: current.kind,
                    filename: current.filename,
                    mimeType: current.mimeType,
                    byteCount: current.byteCount,
                    base64Data: "",
                    isMissing: true,
                    textEncoding: current.textEncoding,
                    contentDigest: durableAttachment.contentDigest,
                    derivedFromAttachmentID: current.derivedFromAttachmentID,
                    sourcePDFPageNumber: current.sourcePDFPageNumber,
                    sourcePDFSequence: current.sourcePDFSequence,
                    representationNotes: current.representationNotes,
                    localPDFMarkdownPages: current.localPDFMarkdownPages,
                    folderFileName: current.folderFileName
                )
            }
            for continuationIndex in message.userVariants[index].continuationMessages.indices {
                guard let durableContinuation = durableVariant.continuationMessages.first(where: {
                    $0.id == message.userVariants[index].continuationMessages[continuationIndex].id
                }) else {
                    continue
                }
                mergeStorageDegradation(
                    into: &message.userVariants[index].continuationMessages[continuationIndex],
                    durable: durableContinuation
                )
            }
        }
    }

    private func markPersistedSessionIfCurrent(_ savedSession: ChatSession) {
        guard let current = sessions.first(where: { $0.id == savedSession.id }),
              current.updatedAt == savedSession.updatedAt,
              current.persistenceRevision == savedSession.persistenceRevision else {
            return
        }
        // 刚落盘这份的校验值只算一次，比对和登记共用（2026-10-06）。
        let savedSignature = persistenceSignature(for: savedSession)
        guard persistenceSignature(for: current) == savedSignature else {
            return
        }
        persistedSessionUpdatedAt[savedSession.id] = savedSession.updatedAt
        persistedSessionSignatures[savedSession.id] = savedSignature
    }

    func touchSession(
        _ session: inout ChatSession,
        at date: Date = Date()
    ) {
        let nextTime = max(
            date.timeIntervalSinceReferenceDate,
            session.updatedAt.timeIntervalSinceReferenceDate + Self.sessionTimestampStep
        )
        session.updatedAt = Date(timeIntervalSinceReferenceDate: nextTime)
        if session.persistenceRevision < Int64.max {
            session.persistenceRevision += 1
        }
    }

    private func isSessionDurable(_ id: UUID?) -> Bool {
        guard let id else { return true }
        guard let session = sessions.first(where: { $0.id == id }) else {
            return false
        }
        return persistedSessionUpdatedAt[id] == session.updatedAt
            && persistedSessionSignatures[id] == persistenceSignature(for: session)
    }

    @discardableResult
    func persist() -> Bool {
        guard canPersistConversationState else { return false }
        let conversationsSucceeded = persistConversations()
        persistence.saveFavoriteFolders(favoriteFolders)
        persistence.saveSettings(settings)
        let selectedSessionSucceeded = isSessionDurable(selectedSessionID)
            && persistence.saveSelectedSessionID(selectedSessionID)
        persistence.saveParameterSupport(parameterSupport)
        return conversationsSucceeded && selectedSessionSucceeded
    }

    @discardableResult
    func persistConversations() -> Bool {
        guard canPersistConversationState else { return false }
        let previousIDs = Set(persistedSessionUpdatedAt.keys)
        var requestedIDs = Set<UUID>()
        var failedIDs = Set<UUID>()
        var orderedDurableIDs: [UUID] = []

        for index in sessions.indices {
            guard let prepared = sessionSnapshotForPersistence(id: sessions[index].id),
                  let currentIndex = sessions.firstIndex(where: { $0.id == prepared.session.id }) else {
                failedIDs.insert(sessions[index].id)
                continue
            }
            let session = prepared.session
            // The helper may have advanced the revision and moved the value in
            // the array; keep the loop's index aligned with the live snapshot.
            if currentIndex != index {
                sessions[index] = session
            }
            guard requestedIDs.insert(session.id).inserted else {
                failedIDs.insert(session.id)
                continue
            }

            // 快照已经比过时间戳和内容校验值，这里不再重算（2026-10-06）。内容变了而时间戳没变的，
            // 快照里已经推进了时间戳；原先这里再推进一次的分支走不到，已去掉。
            if prepared.isDurable {
                orderedDurableIDs.append(session.id)
                continue
            }

            let result = persistence.saveSession(session)
            if result.succeeded, let durable = result.persistedSession {
                reconcilePersistedSessionIfNeeded(
                    requested: session,
                    durable: durable
                )
                markPersistedSessionIfCurrent(durable)
            }
            if result.succeeded || persistedSessionUpdatedAt[session.id] != nil {
                orderedDurableIDs.append(session.id)
            }
            if !result.succeeded {
                failedIDs.insert(session.id)
            }
        }

        let deletedIDs = previousIDs.subtracting(requestedIDs)
        var orderSucceeded = true
        if orderedDurableIDs != persistedSessionOrder || !deletedIDs.isEmpty {
            let orderResult = persistence.saveSessionOrder(
                orderedSessionIDs: orderedDurableIDs,
                deletedSessionIDs: deletedIDs
            )
            orderSucceeded = orderResult.succeeded
            if orderSucceeded {
                persistedSessionOrder = orderedDurableIDs
                for deletedID in deletedIDs {
                    persistedSessionUpdatedAt.removeValue(forKey: deletedID)
                    persistedSessionSignatures.removeValue(forKey: deletedID)
                }
            }
        }
        return failedIDs.isEmpty && orderSucceeded
    }

    // MARK: - Storage warnings

    private func presentConversationStorageWarning(_ warning: String?) {
        guard let warning, !warning.isEmpty else {
            return
        }
        if let current = conversationStorageWarningMessage, !current.isEmpty {
            guard !current.contains(warning) else {
                return
            }
            conversationStorageWarningMessage = current + "\n\n" + warning
            return
        }
        conversationStorageWarningMessage = warning
    }

}

// MARK: - Streaming persistence support types

private enum PendingAttachmentParseOutcome: Sendable {
    case text(
        TextAttachmentDecodingResult,
        manuallyRequestedEncoding: TextFileEncoding?
    )
    case pdf(PDFDocumentExtractionResult?)
    case document(String?)

    /// 取出来的文字多大，后台解析时一起算好（主线程只乘这个模型的校准比例）。没取出文字是 nil。
    var textStats: PendingAttachmentTextStats? {
        let text: String?
        switch self {
        case let .text(.decoded(decoded), _):
            text = decoded.text
        case .text(.failed, _):
            text = nil
        case let .pdf(result):
            text = result.map { $0.pages.map(\.markdown).joined(separator: "\n\n") }
        case let .document(value):
            text = value
        }
        guard let text else { return nil }
        return PendingAttachmentTextStats(
            utf8Bytes: text.utf8.count,
            characters: text.count,
            rawTokens: ContextTokenEstimator.rawTokens(text)
        )
    }
}

struct PendingAttachmentTextStats: Sendable {
    var utf8Bytes: Int
    var characters: Int
    var rawTokens: Double
}

private struct ComposerDraftSnapshot {
    let sessionID: UUID?
    let text: String
    let attachments: [ChatAttachment]
}

private struct StreamingUpdateState {
    var textUTF16Count: Int
    var reasoningUTF16Count: Int
}

@MainActor
final class StreamingMessagePresentation: ObservableObject {
    let messageID: UUID
    @Published private(set) var message: ChatMessage?

    init(messageID: UUID) {
        self.messageID = messageID
    }

    func apply(_ message: ChatMessage, reset: Bool = false) {
        guard message.id == messageID else { return }
        if !reset, self.message?.streamRevision == message.streamRevision,
           self.message?.activeAssistantVariantID == message.activeAssistantVariantID { return }
        self.message = message
    }
}

private final class StreamingTextAccumulator {
    private let storage = NSMutableString()

    var value: String {
        storage.copy() as! String
    }

    func append(_ delta: String) {
        guard !delta.isEmpty else { return }
        storage.append(delta)
    }
}

private final class StreamingPersistenceSnapshot {
    private let textStorage: NSMutableString
    private let reasoningStorage: NSMutableString

    init(text: String = "", reasoningText: String = "") {
        textStorage = NSMutableString(string: text)
        reasoningStorage = NSMutableString(string: reasoningText)
    }

    /// 交出去的正文是原生字符串。
    ///
    /// 这份全文会一路当视图输入（`RichMessageText`、`StreamingMarkdownMessageText` 的
    /// `text`）和 `onChange(of: text)` 的值，SwiftUI 每次更新都拿新旧两份比好几遍。
    /// 从 `NSMutableString` 复制出来的是桥接字符串，只能逐字取、边比边做 Unicode
    /// 规范化；原生字符串先按字节比。2026-10-05 本机压测，正文 9 万字时每口：原样
    /// 210ms，只换这一项 184ms（同一编译对照）。转一次是一遍线性复制，比好几遍逐字
    /// 比较便宜得多。思考那份另有 `ReasoningSource` 处理，不在这里改。
    var text: String {
        var value = textStorage.copy() as! String
        value.makeContiguousUTF8()
        return value
    }

    var reasoningText: String {
        reasoningStorage.copy() as! String
    }

    var textUTF16Count: Int {
        textStorage.length
    }

    var reasoningUTF16Count: Int {
        reasoningStorage.length
    }

    func appendText(_ delta: String) {
        guard !delta.isEmpty else { return }
        textStorage.append(delta)
    }

    func appendReasoning(_ delta: String) {
        guard !delta.isEmpty else { return }
        reasoningStorage.append(delta)
    }
}

private struct GenerationPersistenceState {
    var generationID: UUID
    var persistedText: String
    var persistedReasoningText: String
    var nextTextSequence: Int64
    var nextReasoningSequence: Int64
}

// MARK: - Memory and interruption support types

private enum AssistantInterruptionReason {
    case background
    case cancelled
}

private enum MemoryMaintenanceReason {
    case manual
    case automatic
}

private struct MemoryMaintenanceProcessIndicator: Sendable {
    let sessionID: UUID
    let messageID: UUID
    let segmentID: UUID
}

private enum MemoryMaintenanceProcessOutcome {
    case updated
    case noUpdate
    case failed
    case cancelled

    var status: AssistantProcessStatus {
        switch self {
        case .updated, .noUpdate:
            return .completed
        case .failed:
            return .failed
        case .cancelled:
            return .cancelled
        }
    }

    var text: String {
        switch self {
        case .updated:
            return "已更新记忆"
        case .noUpdate:
            return "记忆无需更新"
        case .failed:
            return "记忆整理失败"
        case .cancelled:
            return "已取消整理"
        }
    }
}


// MARK: - 浏览器要问用户的事（2026-10-21 第 52 条：危险动作、唤起别的 App、状态条）

extension ChatStore: WebBrowserHost {
    func browserAsk(_ ask: WebBrowserAsk, sessionID: UUID) async -> WebBrowserAskAnswer {
        let kind: PendingToolPermission.Kind
        switch ask.kind {
        case let .action(category, mustAsk): kind = .browserAction(category, mustAsk: mustAsk)
        case .openApp: kind = .openApp
        case .numericHost: kind = .numericHost
        }
        let context = WebBrowserTool.shared.callContext
        if let assistantID = context?.assistantID, let toolCallID = context?.toolCallID {
            setToolProcessSegmentText(id: assistantID, toolCallID: toolCallID, text: "等你回答：\(ask.title)")
        }
        let answer = await askUser(PendingToolPermission(
            id: UUID(),
            sessionID: sessionID,
            toolCallID: context?.toolCallID ?? "",
            toolName: ToolDefinition.webPageAct.name,
            kind: kind,
            title: ask.title,
            message: ask.message,
            warning: ask.warning,
            question: ask.question,
            detail: ask.detail
        ))
        if let assistantID = context?.assistantID, let toolCallID = context?.toolCallID, answer.allowed {
            setToolProcessSegmentText(id: assistantID, toolCallID: toolCallID, text: "正在操作网页……")
        }
        if !answer.allowed { return .denied }
        return answer.skipFuture ? .allowedSkipFuture : .allowed
    }

    func browserSetStatus(assistantID: UUID, toolCallID: String, text: String) {
        setToolProcessSegmentText(id: assistantID, toolCallID: toolCallID, text: text)
    }

    var browserSkippedCategories: Set<BrowserActionCategory> {
        settings.browserSkippedAskCategories
    }

    func browserRememberSkip(_ category: BrowserActionCategory) {
        updateBrowserSkippedCategory(category, skipped: true)
    }
}

extension ChatStore: UserQuestionHost {
    /// 出问题卡、等用户（工具是串行的，不该有上一张还在等；真有就按"关掉"收掉）。点停止时 cancelSend 收掉；任务被取消也收掉。
    func askUserQuestions(_ questions: [UserQuestion], sessionID: UUID, toolCallID: String) async -> [UserQuestionAnswer]? {
        if pendingUserQuestionsContinuation != nil { resolvePendingUserQuestions(nil) }
        pendingUserQuestions = PendingUserQuestions(id: UUID(), sessionID: sessionID, toolCallID: toolCallID, questions: questions)
        BrowserLiveWindow.shared.shrinkForTakeover(sessionID: sessionID)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<[UserQuestionAnswer]?, Never>) in
                pendingUserQuestionsContinuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resolvePendingUserQuestions(nil) }
        }
    }
}
