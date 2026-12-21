import CryptoKit
import Foundation

enum ConversationCorruptionTable: String, Codable, Equatable, Sendable {
    case messages
    case toolInteractions = "tool_interactions"
}

struct ConversationCorruptionRecord: Identifiable, Codable, Equatable, Sendable {
    let table: ConversationCorruptionTable
    let rowKey: String
    let sortOrder: Int
    let displayIndex: Int
    let reason: String

    var id: String {
        "\(table.rawValue):\(rowKey)"
    }

    var isMessage: Bool {
        table == .messages
    }
}

enum SessionReferenceType: String, Codable, Sendable {
    case image
    case tool
}

struct SessionReferenceEntry: Identifiable, Codable, Equatable, Sendable {
    var shortID: String
    var type: SessionReferenceType
    var targetUUID: UUID
    var sequence: Int64
    var messageID: UUID?
    var branchFingerprint: String?
    var createdAt: Date

    var id: String {
        shortID
    }
}

struct SessionReferenceLedger: Codable, Equatable, Sendable {
    private(set) var entries: [SessionReferenceEntry]
    private(set) var nextImageNumber: Int
    private(set) var nextToolNumber: Int
    private(set) var nextSequence: Int64

    init(
        entries: [SessionReferenceEntry] = [],
        nextImageNumber: Int = 1,
        nextToolNumber: Int = 1,
        nextSequence: Int64 = 1
    ) {
        self.entries = entries
        self.nextImageNumber = max(1, nextImageNumber)
        self.nextToolNumber = max(1, nextToolNumber)
        self.nextSequence = max(1, nextSequence)
    }

    @discardableResult
    mutating func registerImage(
        targetUUID: UUID,
        messageID: UUID,
        branchFingerprint: String? = nil,
        createdAt: Date
    ) throws -> SessionReferenceEntry {
        try register(
            type: .image,
            targetUUID: targetUUID,
            messageID: messageID,
            branchFingerprint: branchFingerprint,
            createdAt: createdAt
        )
    }

    @discardableResult
    mutating func registerTool(
        targetUUID: UUID,
        messageID: UUID?,
        createdAt: Date
    ) throws -> SessionReferenceEntry {
        try register(
            type: .tool,
            targetUUID: targetUUID,
            messageID: messageID,
            branchFingerprint: nil,
            createdAt: createdAt
        )
    }

    func entry(shortID: String, type: SessionReferenceType) -> SessionReferenceEntry? {
        entries.first { $0.shortID == shortID && $0.type == type }
    }

    func entry(targetUUID: UUID, type: SessionReferenceType) -> SessionReferenceEntry? {
        entries.first { $0.targetUUID == targetUUID && $0.type == type }
    }

    func shortID(for targetUUID: UUID, type: SessionReferenceType) -> String? {
        entry(targetUUID: targetUUID, type: type)?.shortID
    }

    func targetUUID(for shortID: String, type: SessionReferenceType) -> UUID? {
        entry(shortID: shortID, type: type)?.targetUUID
    }

    func sequence(for targetUUID: UUID, type: SessionReferenceType) -> Int64? {
        entry(targetUUID: targetUUID, type: type)?.sequence
    }

    func orderedEntries(of type: SessionReferenceType) -> [SessionReferenceEntry] {
        entries
            .filter { $0.type == type }
            .sorted { $0.sequence < $1.sequence }
    }

    /// Merge one already-assigned reference without replacing entries that
    /// were added to the live session while a database transaction was busy.
    @discardableResult
    mutating func mergeEntry(
        targetUUID: UUID,
        type: SessionReferenceType,
        from source: SessionReferenceLedger
    ) -> Bool {
        guard let incoming = source.entry(targetUUID: targetUUID, type: type) else {
            return false
        }
        if let existing = entry(targetUUID: targetUUID, type: type) {
            guard existing == incoming else { return false }
        } else {
            guard !entries.contains(where: {
                $0.shortID == incoming.shortID || $0.sequence == incoming.sequence
            }) else {
                return false
            }
            entries.append(incoming)
        }
        nextImageNumber = max(nextImageNumber, source.nextImageNumber)
        nextToolNumber = max(nextToolNumber, source.nextToolNumber)
        nextSequence = max(nextSequence, source.nextSequence)
        return true
    }

    @discardableResult
    mutating func rebuildCounters(
        maxImageNumber: Int,
        maxToolNumber: Int,
        maxSequence: Int64
    ) -> Bool {
        let rebuiltImageNumber = maxImageNumber + 1
        let rebuiltToolNumber = maxToolNumber + 1
        let rebuiltSequence = maxSequence + 1
        let didChange = nextImageNumber != rebuiltImageNumber
            || nextToolNumber != rebuiltToolNumber
            || nextSequence != rebuiltSequence
        nextImageNumber = rebuiltImageNumber
        nextToolNumber = rebuiltToolNumber
        nextSequence = rebuiltSequence
        return didChange
    }

    private mutating func register(
        type: SessionReferenceType,
        targetUUID: UUID,
        messageID: UUID?,
        branchFingerprint: String?,
        createdAt: Date
    ) throws -> SessionReferenceEntry {
        if let existing = entry(targetUUID: targetUUID, type: type) {
            return existing
        }

        let number: Int
        let prefix: String
        switch type {
        case .image:
            number = nextImageNumber
            prefix = "img"
        case .tool:
            number = nextToolNumber
            prefix = "tool"
        }

        guard number > 0, number < Int.max else {
            throw SessionReferenceLedgerError.numberExhausted(type)
        }
        guard nextSequence > 0, nextSequence < Int64.max else {
            throw SessionReferenceLedgerError.sequenceExhausted
        }

        let newEntry = SessionReferenceEntry(
            shortID: Self.shortID(prefix: prefix, number: number),
            type: type,
            targetUUID: targetUUID,
            sequence: nextSequence,
            messageID: messageID,
            branchFingerprint: branchFingerprint,
            createdAt: createdAt
        )
        switch type {
        case .image:
            nextImageNumber += 1
        case .tool:
            nextToolNumber += 1
        }
        nextSequence += 1
        entries.append(newEntry)
        return newEntry
    }

    fileprivate static func shortID(prefix: String, number: Int) -> String {
        let digits = String(number)
        let padding = String(repeating: "0", count: max(0, 3 - digits.count))
        return "\(prefix)_\(padding)\(digits)"
    }
}

enum SessionReferenceLedgerError: LocalizedError {
    case numberExhausted(SessionReferenceType)
    case sequenceExhausted

    var errorDescription: String? {
        switch self {
        case .numberExhausted(.image):
            return "图片短编号已经用尽，无法继续登记图片"
        case .numberExhausted(.tool):
            return "工具短编号已经用尽，无法继续登记工具结果"
        case .sequenceExhausted:
            return "会话资料序号已经用尽，无法继续登记"
        }
    }
}

enum ToolInteractionStatus: String, Codable, Sendable {
    case completed
    case failed
    case notExecuted
}

struct ToolInteractionRecord: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var userMessageID: UUID?
    var assistantMessageID: UUID?
    var assistantVariantID: UUID?
    var branchAnchorMessageID: UUID?
    var branchFingerprint: String?
    var callID: String
    var name: String
    var purpose: String
    var userMessage: String
    var argumentsJSON: String
    var argumentsPreview: String
    var output: String
    var outputPreview: String
    var appSummary: String?
    var status: ToolInteractionStatus
    var createdAt: Date
    var completedAt: Date?
    /// 模型当时发出的这次调用，原样一份（含服务端调用 ID、Gemini 签名），给 AI 气泡下的"只重写工具后面的回答"
    /// 原样重放用；结果用 `output`（和 `resultImage`）。只在参数和结果都完整存下、结果的图也存下了（第 125 条以前是"不带图片"）时才有；旧记录没有，那条回答只能整轮重来。
    var replayCall: ToolCall?
    /// 复制到新版本的记录（"只重写工具后面的回答"）指回真正执行这次调用的那个版本；记忆改动记录按它对应。
    /// 不是复制来的记录为空，执行版本就是 `assistantVariantID`。
    var originAssistantVariantID: UUID?
    /// 第 108 条：给模型的结果截过（或长到档案这里存不下）时，截之前的完整原文另存在数据库 `tool_full_outputs`，
    /// 按这个编号取（就是当初执行那条记录的 ID；复制到新版本的记录沿用）；`fullOutputCharacters` 是它一共多少字。没有就是 nil。
    /// 不放在记录里，是因为每次存对话都要把记录重新编码、算摘要，大段原文放这里会拖慢保存。
    var fullOutputID: UUID?
    var fullOutputCharacters: Int?
    /// 第 125 条：结果后面给模型看的那张图（小部件截图、浏览器的图、read_file 看的图、取回的压缩前的图），以后每次请求原样带回去。
    /// 没有图、旧记录是 nil。
    var resultImage: ToolResultImage?

    /// 真正执行这次调用的回答版本。
    var executingAssistantVariantID: UUID? {
        originAssistantVariantID ?? assistantVariantID
    }

    enum CodingKeys: String, CodingKey {
        case id
        case userMessageID
        case assistantMessageID
        case assistantVariantID
        case branchAnchorMessageID
        case branchFingerprint
        case callID
        case name
        case purpose
        case userMessage
        case argumentsJSON
        case argumentsPreview
        case output
        case outputPreview
        case appSummary
        case status
        case createdAt
        case completedAt
        case replayCall
        case originAssistantVariantID
        case fullOutputID
        case fullOutputCharacters
        case resultImage
    }

    init(
        id: UUID = UUID(),
        userMessageID: UUID? = nil,
        assistantMessageID: UUID? = nil,
        assistantVariantID: UUID? = nil,
        branchAnchorMessageID: UUID? = nil,
        branchFingerprint: String? = nil,
        callID: String,
        name: String,
        purpose: String,
        userMessage: String = "",
        argumentsJSON: String,
        argumentsPreview: String,
        output: String,
        outputPreview: String,
        appSummary: String? = nil,
        status: ToolInteractionStatus,
        createdAt: Date = Date(),
        completedAt: Date? = nil,
        replayCall: ToolCall? = nil,
        originAssistantVariantID: UUID? = nil,
        fullOutputID: UUID? = nil,
        fullOutputCharacters: Int? = nil,
        resultImage: ToolResultImage? = nil
    ) {
        self.id = id
        self.userMessageID = userMessageID
        self.assistantMessageID = assistantMessageID
        self.assistantVariantID = assistantVariantID
        self.branchAnchorMessageID = branchAnchorMessageID
        self.branchFingerprint = branchFingerprint
        self.callID = callID
        self.name = name
        self.purpose = purpose
        self.userMessage = userMessage
        self.argumentsJSON = argumentsJSON
        self.argumentsPreview = argumentsPreview
        self.output = output
        self.outputPreview = outputPreview
        self.appSummary = appSummary
        self.status = status
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.replayCall = replayCall
        self.originAssistantVariantID = originAssistantVariantID
        self.fullOutputID = fullOutputID
        self.fullOutputCharacters = fullOutputCharacters
        self.resultImage = resultImage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        userMessageID = try container.decodeIfPresent(UUID.self, forKey: .userMessageID)
        assistantMessageID = try container.decodeIfPresent(UUID.self, forKey: .assistantMessageID)
        assistantVariantID = try container.decodeIfPresent(UUID.self, forKey: .assistantVariantID)
        branchAnchorMessageID = try container.decodeIfPresent(UUID.self, forKey: .branchAnchorMessageID)
        branchFingerprint = try container.decodeIfPresent(String.self, forKey: .branchFingerprint)
        callID = try container.decode(String.self, forKey: .callID)
        name = try container.decode(String.self, forKey: .name)
        purpose = try container.decode(String.self, forKey: .purpose)
        userMessage = try container.decodeIfPresent(String.self, forKey: .userMessage) ?? ""
        argumentsJSON = try container.decode(String.self, forKey: .argumentsJSON)
        argumentsPreview = try container.decode(String.self, forKey: .argumentsPreview)
        output = try container.decode(String.self, forKey: .output)
        outputPreview = try container.decode(String.self, forKey: .outputPreview)
        appSummary = try container.decodeIfPresent(String.self, forKey: .appSummary)
        status = try container.decode(ToolInteractionStatus.self, forKey: .status)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        replayCall = try container.decodeIfPresent(ToolCall.self, forKey: .replayCall)
        originAssistantVariantID = try container.decodeIfPresent(UUID.self, forKey: .originAssistantVariantID)
        fullOutputID = try? container.decodeIfPresent(UUID.self, forKey: .fullOutputID)
        fullOutputCharacters = try? container.decodeIfPresent(Int.self, forKey: .fullOutputCharacters)
        resultImage = try? container.decodeIfPresent(ToolResultImage.self, forKey: .resultImage)
    }
}

/// 工具结果后面给模型看的那张图存进对话档案（第 125 条，10-31 用户："125这个对话里面的要保存 但是不必单独保存到文件夹"）。
/// 原来这些图只给模型这一次、不落盘，下一次请求里那条结果就少了图，和上次发的不一样，缓存从那里断。
/// 图本身是一个附件：存盘时和上传的图一样放进附件文件（`ConversationDatabase` 按 "attachment:<id>" 存，不进对话文件夹）；
/// 取回的压缩前的图 id 就是原图的，同一份不存两遍。
struct ToolResultImage: Codable, Equatable, Sendable {
    var image: ChatAttachment
    var imageRef: String
    var source: String?

    init(_ media: ToolMediaPayload) {
        image = ChatAttachment(id: media.attachmentID, kind: .image, filename: media.filename, mimeType: media.mimeType,
                               byteCount: media.byteCount, base64Data: media.base64Data)
        imageRef = media.imageRef
        source = media.source
    }

    /// 发给模型的样子，和当时一样；图读不出来（文件丢了）是 nil，只发结果文字。
    var payload: ToolMediaPayload? {
        guard !image.isMissing else { return nil }
        let base64 = image.base64Data
        guard !base64.isEmpty else { return nil }
        return ToolMediaPayload(attachmentID: image.id, imageRef: imageRef, filename: image.filename, mimeType: image.mimeType,
                                byteCount: image.byteCount, base64Data: base64, source: source)
    }
}

struct ConversationSettings: Codable, Equatable, Sendable {
    var configurationID: UUID?
    var configurationModel: String
    var instructions: String
    var memoryMode: ConversationMemoryMode?
    var streamResponses: Bool
    var nativeWebSearchEnabled: Bool
    /// 仅对当前会话开放 App 本地高级工具（2026-10-21 起是代码执行 run_javascript，原来是 6 个数学工具）；
    /// 默认关闭，避免无关请求携带额外工具 schema。旧记录里的 mathToolsEnabled 照读，开着的对话继续开着。
    /// 存盘的是用户选没选（存盘名仍是 advancedToolsEnabled）；用不用得上看下面的 `advancedToolsEnabled`。
    var agentModeChosen: Bool
    /// 第 171 条：发布版里 Agent 模式要买（`AgentPurchase.unlocked`），没买时一律当关——已经打开的对话也一样，
    /// 买了（或恢复了）又照选的来。读的地方都走这里，不用各自判断。
    var advancedToolsEnabled: Bool {
        get { agentModeChosen && AgentPurchase.unlocked }
        set { agentModeChosen = newValue }
    }
    /// 这个对话自己的长期记忆开关、上下文压缩方式（第 69 条，10-23 用户："对话设置里的管的是当前的对话 设置管的是全局的"）。
    /// 空 = 跟着设置里的默认。
    var longTermMemoryEnabled: Bool?
    var contextCompactionMode: ContextCompactionMode?
    var nativeWebSearchOptions: NativeWebSearchOptions
    var temperature: Double
    var topP: Double
    var topK: Int
    var minP: Double
    var maxTokens: Int
    var contextWindowTokens: Int
    var automaticCompactionUsagePercentage: Int
    var automaticCompactionTokenLimit: Int
    var frequencyPenalty: Double
    var presencePenalty: Double
    var reasoningEffort: String

    init(configuration: APIConfiguration, advancedToolsEnabled: Bool = false) {
        configurationID = configuration.id
        configurationModel = configuration.model
        instructions = configuration.instructions
        memoryMode = configuration.memoryMode
        streamResponses = configuration.streamResponses
        nativeWebSearchEnabled = configuration.nativeWebSearchEnabled
        agentModeChosen = advancedToolsEnabled
        nativeWebSearchOptions = configuration.nativeWebSearchOptions
        temperature = configuration.temperature
        topP = configuration.topP
        topK = configuration.topK
        minP = configuration.minP
        maxTokens = configuration.maxTokens
        contextWindowTokens = configuration.contextWindowTokens
        automaticCompactionUsagePercentage = configuration.automaticCompactionUsagePercentage
        automaticCompactionTokenLimit = configuration.automaticCompactionTokenLimit
        frequencyPenalty = configuration.frequencyPenalty
        presencePenalty = configuration.presencePenalty
        reasoningEffort = configuration.reasoningEffort
    }

    enum CodingKeys: String, CodingKey {
        case configurationID
        case configurationModel
        case instructions
        case memoryMode
        case streamResponses
        case nativeWebSearchEnabled
        case agentModeChosen = "advancedToolsEnabled"
        case longTermMemoryEnabled
        case contextCompactionMode
        case nativeWebSearchOptions
        case temperature
        case topP
        case topK
        case minP
        case maxTokens
        case contextWindowTokens
        case automaticCompactionUsagePercentage
        case automaticCompactionTokenLimit
        case frequencyPenalty
        case presencePenalty
        case reasoningEffort
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        configurationID = try container.decodeIfPresent(UUID.self, forKey: .configurationID)
        configurationModel = try container.decodeIfPresent(String.self, forKey: .configurationModel) ?? ""
        instructions = try container.decode(String.self, forKey: .instructions)
        memoryMode = try container.decodeIfPresent(ConversationMemoryMode.self, forKey: .memoryMode)
        streamResponses = try container.decode(Bool.self, forKey: .streamResponses)
        nativeWebSearchEnabled = try container.decodeIfPresent(Bool.self, forKey: .nativeWebSearchEnabled) ?? false
        agentModeChosen = try container.decodeIfPresent(Bool.self, forKey: .agentModeChosen) ?? false
        longTermMemoryEnabled = try container.decodeIfPresent(Bool.self, forKey: .longTermMemoryEnabled)
        contextCompactionMode = try container.decodeIfPresent(ContextCompactionMode.self, forKey: .contextCompactionMode)
        nativeWebSearchOptions = try container.decodeIfPresent(
            NativeWebSearchOptions.self,
            forKey: .nativeWebSearchOptions
        ) ?? .defaults
        temperature = try container.decode(Double.self, forKey: .temperature)
        topP = try container.decodeIfPresent(Double.self, forKey: .topP) ?? 1.0
        topK = try container.decodeIfPresent(Int.self, forKey: .topK) ?? 0
        minP = try container.decodeIfPresent(Double.self, forKey: .minP) ?? 0
        maxTokens = try container.decodeIfPresent(Int.self, forKey: .maxTokens) ?? 0
        contextWindowTokens = try container.decodeIfPresent(Int.self, forKey: .contextWindowTokens) ?? 0
        automaticCompactionUsagePercentage = APIConfiguration.clampedAutomaticCompactionUsagePercentage(
            try container.decodeIfPresent(Int.self, forKey: .automaticCompactionUsagePercentage)
                ?? APIConfiguration.defaultAutomaticCompactionUsagePercentage
        )
        automaticCompactionTokenLimit = max(
            0,
            try container.decodeIfPresent(Int.self, forKey: .automaticCompactionTokenLimit) ?? 0
        )
        frequencyPenalty = try container.decodeIfPresent(Double.self, forKey: .frequencyPenalty) ?? 0
        presencePenalty = try container.decodeIfPresent(Double.self, forKey: .presencePenalty) ?? 0
        reasoningEffort = try container.decodeIfPresent(String.self, forKey: .reasoningEffort) ?? ""
    }

    func applying(to configuration: APIConfiguration) -> APIConfiguration {
        var copy = configuration
        if !configurationModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.model = configurationModel
        }
        copy.instructions = instructions
        if let memoryMode {
            copy.memoryMode = memoryMode
        }
        copy.streamResponses = streamResponses
        copy.nativeWebSearchEnabled = nativeWebSearchEnabled
        copy.nativeWebSearchOptions = nativeWebSearchOptions
        copy.temperature = temperature
        copy.topP = topP
        copy.topK = topK
        copy.minP = minP
        copy.maxTokens = maxTokens
        copy.contextWindowTokens = contextWindowTokens
        copy.automaticCompactionUsagePercentage = automaticCompactionUsagePercentage
        copy.automaticCompactionTokenLimit = automaticCompactionTokenLimit
        if copy.automaticCompactionTokenLimit == 0,
           APIConfiguration.isCustomAutomaticCompactionUsagePercentage(copy.automaticCompactionUsagePercentage) {
            copy.automaticCompactionTokenLimit = copy.clampedAutomaticCompactionTokenLimit(
                Int(
                    Double(copy.effectiveContextWindowTokens)
                        * Double(copy.automaticCompactionUsagePercentage)
                        / 100
                )
            )
        }
        copy.frequencyPenalty = frequencyPenalty
        copy.presencePenalty = presencePenalty
        copy.reasoningEffort = reasoningEffort
        return copy
    }

    mutating func reanchor(to configuration: APIConfiguration) {
        let normalized = configuration.providerCompatibleConfiguration.normalizedContextWindowConfiguration()
        configurationID = normalized.id
        configurationModel = normalized.model
        instructions = normalized.instructions
        memoryMode = normalized.memoryMode
        streamResponses = normalized.streamResponses
        nativeWebSearchEnabled = normalized.nativeWebSearchEnabled
        nativeWebSearchOptions = normalized.nativeWebSearchOptions
        temperature = normalized.temperature
        topP = normalized.topP
        topK = normalized.topK
        minP = normalized.minP
        maxTokens = normalized.maxTokens
        automaticCompactionUsagePercentage = normalized.automaticCompactionUsagePercentage
        automaticCompactionTokenLimit = normalized.automaticCompactionTokenLimit
        frequencyPenalty = normalized.frequencyPenalty
        presencePenalty = normalized.presencePenalty
        reasoningEffort = normalized.reasoningEffort

        if !normalized.protocolMode.supportsStreaming {
            streamResponses = false
        }
        if !normalized.supportsNativeWebSearch {
            nativeWebSearchEnabled = false
        }
        if contextWindowTokens > 0 {
            contextWindowTokens = normalized.clampedManualContextWindow(contextWindowTokens)
        }
    }
}

enum ChatSessionTitleGenerationState: String, Codable, Equatable, Sendable {
    case awaitingFirstResponse
    case pending
    case generated
    case manual
    case failed
}

extension ResponsesContextSource {
    static func make(
        configuration: APIConfiguration,
        apiKey: String
    ) -> ResponsesContextSource? {
        let normalized = configuration.providerCompatibleConfiguration
        guard normalized.usesServerSideResponsesContext,
              let credentialFingerprint = credentialFingerprint(
                apiKey: apiKey,
                configurationID: normalized.id
              ) else {
            return nil
        }
        return ResponsesContextSource(
            configurationID: normalized.id,
            normalizedBaseURL: NativeWebSearchCatalog.normalizedBaseURL(normalized.baseURL),
            protocolMode: normalized.protocolMode.rawValue,
            model: normalized.model,
            credentialFingerprint: credentialFingerprint,
            clientKind: .responsesAPI
        )
    }
}

struct ChatSession: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    var titleGenerationState: ChatSessionTitleGenerationState
    var pendingAutomaticTitle: String?
    var firstResponseCompletedSuccessfully: Bool
    var messages: [ChatMessage] { didSet { derived = DerivedState() } }
    var corruptionRecords: [ConversationCorruptionRecord]
    var toolInteractions: [ToolInteractionRecord] { didSet { derived = derived.keepingMessageResults() } }
    var referenceLedger: SessionReferenceLedger { didSet { derived = derived.keepingMessageResults() } }
    var createdAt: Date
    var updatedAt: Date
    var persistenceRevision: Int64
    var responsesContextChain: ResponsesContextChain?
    /// Compatibility surface for older clear/read call sites. Assigning a
    /// non-nil naked ID deliberately fails closed; only a fully sourced chain
    /// may establish reusable Responses context.
    var previousResponseID: String? {
        get { responsesContextChain?.responseID }
        set {
            guard newValue == nil else {
                responsesContextChain = nil
                return
            }
            responsesContextChain = nil
        }
    }
    var favoriteFolderID: UUID?
    /// 第 275 条（11-28 用户：对话分组，手动新建、放进去就从"其他对话"里搬走、一个对话只在一个分组）：在哪个对话分组，nil 是没分组。
    /// 分组本身和收藏夹存在一起（`FavoriteFolder.isConversationGroup`）。旧数据没有这个键，读成 nil。
    var conversationGroupID: UUID?
    var conversationSettings: ConversationSettings?
    var compactState: ConversationCompactState? { didSet { derived = derived.keepingMessageResults() } }
    var compactStates: [ConversationCompactState] { didSet { derived = derived.keepingMessageResults() } }
    /// 第 160 条：从上面这几样算出来的东西记一份（见 `DerivedState`），不编码、不参与相等比较。
    private var derived = DerivedState()
    /// 附件超上限时选了"执意发送"：这个对话以后不再提醒（第 79 条，用户："选择执意后 本次对话不在询问"）。
    var attachmentLimitReminderOff = false
    /// 发给模型的长期记忆（第 104 条）：这段对话开始（或上次压缩）时拍下一份，放在第一条消息底部，之后一字不改。
    var memorySnapshot: MemorySnapshot?
    /// 用户手动改了记忆（设置里改、别的对话改的）以后，下一条用户消息最后附的说明（用户消息 ID → 说明），
    /// 以后作为历史原样带着（第 104 条，10-29 用户："就告诉ai用户已经手动修改 可以调用工具查看"）。
    var memoryChangeMarks: [UUID: String] = [:]
    /// 手动压缩成功后那一行"上下文已压缩"压在哪条消息下面（第 206 条，11-16 用户："应该变成上下文已压缩 然后一直留着的"）。
    /// 回答中途、发前自动压缩的那一行记在回答的过程行里，不在这。
    var compactionMarks: Set<UUID> = []
    /// 第 329 条：不为 nil 就是主 AI 派出去的子代理（藏起来的对话，见 `SubagentInfo`）。旧数据没有这个键，读成 nil。
    var subagent: SubagentInfo?

    var isSubagent: Bool { subagent != nil }

    /// 当前这条线上"上下文已压缩"有几行：回答过程行里压完的，加上手动压缩记下的（第 206 条，右上角"压缩次数"）。
    var compactionMarkerCount: Int {
        messages.reduce(0) { count, message in
            count + (compactionMarks.contains(message.id) ? 1 : 0)
                + message.processSegments.lazy.filter { $0.kind == .compaction && $0.status == .completed }.count
        }
    }

    struct MemorySnapshot: Codable, Hashable, Sendable {
        var text: String
        /// 拍的时候生效的压缩（`activeCompactState` 的 ID）；换了就重拍。
        var compactStateID: UUID?
        /// 记忆改动记录（`memory_changes`）已经看到第几条：之后这段对话外的改动，下一条用户消息附一句说明。
        var checkedSequence: Int64
    }

    static let memoryChangeMarkText = "[App 说明] 用户已手动修改了长期记忆，对话开头 [长期记忆] 里的可能不是最新的；需要时调用 read_memory 查看现在的样子。"

    /// 说明接在用户那条消息正文最后；这次发的和以后作为历史再发的走同一个函数，一字不差。
    /// 第 154 条：消息里随附的图在文字最后写一行编号（`img_`，和工具的 `tool_` 一样跟对话存），压缩后按编号取图时对得上。
    /// 这次发的那条（`ChatStore.startSend`）和以后作为历史（`ModelContextBuilder`）接在同一个位置、一字不差；没有图的消息原样不动。
    static func appendingImageReferences(
        to text: String,
        attachments: [ChatAttachment],
        ledger: SessionReferenceLedger
    ) -> String {
        let refs = attachments
            .filter { $0.kind == .image && !$0.isPDFAttachment && !$0.isPDFDerivedImage }
            .compactMap { ledger.shortID(for: $0.id, type: .image) }
        guard !refs.isEmpty else { return text }
        return [text.trimmingCharacters(in: .whitespacesAndNewlines), "[附图编号（按顺序）：\(refs.joined(separator: "、"))]"]
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    static func appendingMemoryChangeMark(_ mark: String, to text: String) -> String {
        [text.trimmingCharacters(in: .whitespacesAndNewlines), mark]
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    init(
        id: UUID = UUID(),
        title: String = "",
        titleGenerationState: ChatSessionTitleGenerationState = .awaitingFirstResponse,
        pendingAutomaticTitle: String? = nil,
        firstResponseCompletedSuccessfully: Bool = false,
        messages: [ChatMessage] = [],
        corruptionRecords: [ConversationCorruptionRecord] = [],
        toolInteractions: [ToolInteractionRecord] = [],
        referenceLedger: SessionReferenceLedger = SessionReferenceLedger(),
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        persistenceRevision: Int64 = 0,
        responsesContextChain: ResponsesContextChain? = nil,
        favoriteFolderID: UUID? = nil,
        conversationGroupID: UUID? = nil,
        conversationSettings: ConversationSettings? = nil,
        compactState: ConversationCompactState? = nil,
        compactStates: [ConversationCompactState] = []
    ) {
        self.id = id
        self.title = title
        self.titleGenerationState = titleGenerationState
        self.pendingAutomaticTitle = pendingAutomaticTitle
        self.firstResponseCompletedSuccessfully = firstResponseCompletedSuccessfully
        self.messages = messages
        self.corruptionRecords = corruptionRecords
        self.toolInteractions = toolInteractions
        self.referenceLedger = referenceLedger
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.persistenceRevision = max(0, persistenceRevision)
        self.responsesContextChain = responsesContextChain
        self.favoriteFolderID = favoriteFolderID
        self.conversationGroupID = conversationGroupID
        self.conversationSettings = conversationSettings
        self.compactState = compactState
        self.compactStates = compactStates.filter { $0.id != compactState?.id }
    }

    var activeBranchToolInteractions: [ToolInteractionRecord] {
        guard let projection = activeToolBranchProjection() else {
            return []
        }
        return toolInteractions.filter {
            isToolInteractionVisibleOnActiveBranch($0, projection: projection)
        }
    }

    var activeBranchImageReferences: [(reference: SessionReferenceEntry, attachment: ChatAttachment)] {
        guard let projection = activeToolBranchProjection() else {
            return []
        }
        return referenceLedger.orderedEntries(of: .image).compactMap { reference in
            guard isImageReferenceVisibleOnActiveBranch(reference, projection: projection),
                  let messageID = reference.messageID,
                  let attachment = projection.messagesByID[messageID]?.attachments.first(where: {
                    $0.id == reference.targetUUID && $0.kind == .image
                  }) else {
                return nil
            }
            return (reference, attachment)
        }
    }

    var activeBranchImageAttachments: [ChatAttachment] {
        activeBranchImageReferences.compactMap {
            $0.attachment.isAvailable ? $0.attachment : nil
        }
    }

    var activeBranchImageAttachmentIDs: Set<UUID> {
        Set(activeBranchImageReferences.map { $0.attachment.id })
    }

    var activeCompactState: ConversationCompactState? {
        derived.activeCompactState {
            compactStateCandidates
                .filter(isCompactStateActive)
                .max { lhs, rhs in
                    if lhs.coveredMessageIDs.count != rhs.coveredMessageIDs.count {
                        return lhs.coveredMessageIDs.count < rhs.coveredMessageIDs.count
                    }
                    return lhs.updatedAt < rhs.updatedAt
                }
        }
    }

    var compactStateCandidates: [ConversationCompactState] {
        var seenIDs = Set<UUID>()
        return ([compactState].compactMap { $0 } + compactStates).filter {
            seenIDs.insert($0.id).inserted
        }
    }

    func containsCompactState(id: UUID) -> Bool {
        compactStateCandidates.contains { $0.id == id }
    }

    mutating func storeCompactState(_ state: ConversationCompactState) {
        let activeStateIDs = Set(
            compactStateCandidates
                .filter(isCompactStateActive)
                .map(\.id)
        )
        compactStates = compactStateCandidates.filter {
            $0.id != state.id && !activeStateIDs.contains($0.id)
        }
        compactState = state
    }

    @discardableResult
    mutating func clearActiveCompactState() -> Bool {
        let activeStateIDs = Set(
            compactStateCandidates
                .filter(isCompactStateActive)
                .map(\.id)
        )
        guard !activeStateIDs.isEmpty else {
            return false
        }

        compactStates.removeAll { activeStateIDs.contains($0.id) }
        if compactState.map({ activeStateIDs.contains($0.id) }) == true {
            compactState = nil
        }
        promoteLatestArchivedCompactStateIfNeeded()
        return true
    }

    mutating func clearAllCompactStates() {
        compactState = nil
        compactStates = []
    }

    private mutating func promoteLatestArchivedCompactStateIfNeeded() {
        guard compactState == nil,
              let newestIndex = compactStates.indices.max(by: {
                compactStates[$0].updatedAt < compactStates[$1].updatedAt
              }) else {
            return
        }
        compactState = compactStates.remove(at: newestIndex)
    }

    func isCompactStateActive(_ compactState: ConversationCompactState) -> Bool {
        guard let boundaryIndex = messages.firstIndex(where: {
            $0.id == compactState.coveredUntilMessageID
        }), let branchFingerprint = compactState.branchFingerprint,
              matchesModelContextBranchFingerprint(
                branchFingerprint,
                through: compactState.coveredUntilMessageID
              ) else {
            return false
        }

        let prefixMessageIDs = Set(messages[...boundaryIndex].map(\.id))
        guard compactState.coveredMessageIDs.allSatisfy(prefixMessageIDs.contains) else {
            return false
        }

        let coveredMessageIDs = Set(compactState.coveredMessageIDs)
        let currentToolIDs = compactReferenceToolInteractionIDs(
            coveredMessageIDs: coveredMessageIDs
        )
        let currentImageIDs = compactReferenceImageAttachmentIDs(
            coveredMessageIDs: coveredMessageIDs
        )
        return currentToolIDs == (compactState.visibleToolInteractionIDs ?? [])
            && currentImageIDs == (compactState.visibleImageAttachmentIDs ?? [])
    }

    func compactBranchBinding(
        coveredMessageIDs: [UUID],
        coveredUntilMessageID: UUID
    ) -> (branchFingerprint: String, toolInteractionIDs: [UUID], imageAttachmentIDs: [UUID])? {
        guard let boundaryIndex = messages.firstIndex(where: {
            $0.id == coveredUntilMessageID
        }), let branchFingerprint = modelContextBranchFingerprint(
            through: coveredUntilMessageID
        ) else {
            return nil
        }
        let prefixMessageIDs = Set(messages[...boundaryIndex].map(\.id))
        guard coveredMessageIDs.allSatisfy(prefixMessageIDs.contains) else {
            return nil
        }
        let covered = Set(coveredMessageIDs)
        return (
            branchFingerprint,
            compactReferenceToolInteractionIDs(coveredMessageIDs: covered),
            compactReferenceImageAttachmentIDs(coveredMessageIDs: covered)
        )
    }

    func activeBranchToolInteraction(id: UUID) -> ToolInteractionRecord? {
        guard let record = toolInteractions.first(where: { $0.id == id }) else {
            return nil
        }
        return isToolInteractionVisibleOnActiveBranch(record) ? record : nil
    }

    func isImageReferenceVisibleOnActiveBranch(_ reference: SessionReferenceEntry) -> Bool {
        guard let projection = activeToolBranchProjection() else {
            return false
        }
        return isImageReferenceVisibleOnActiveBranch(reference, projection: projection)
    }

    func activeAssistantVariantID(for messageID: UUID) -> UUID? {
        messages.first(where: { $0.id == messageID })?.activeAssistantVariantID
    }

    private func compactReferenceToolInteractionIDs(
        coveredMessageIDs: Set<UUID>
    ) -> [UUID] {
        activeBranchToolInteractions
            .compactMap { record -> (UUID, Int64)? in
                let isCovered = [record.userMessageID, record.assistantMessageID]
                    .compactMap { $0 }
                    .contains(where: coveredMessageIDs.contains)
                guard isCovered,
                      let sequence = referenceLedger.sequence(for: record.id, type: .tool) else {
                    return nil
                }
                return (record.id, sequence)
            }
            .sorted { $0.1 < $1.1 }
            .map { $0.0 }
    }

    /// 压缩掉的那部分里的一张图（第 154 条）：编号、图、出自哪条消息或哪次工具调用。
    struct CompactedImage {
        let imageRef: String
        let attachment: ChatAttachment
        let messageID: UUID?
        let toolRecord: ToolInteractionRecord?
        let sequence: Int64
    }

    /// 压缩掉的那部分里的图（第 76 条，不含 PDF 和 PDF 派生的图），按登记先后；`view_earlier_image` 按编号取。
    /// 第 154 条起含压掉的工具记录带的图（网页截图、网页图片、小部件、文件里的图）；同一张图只列一次。
    var compactedImages: [CompactedImage] {
        guard let compactState = activeCompactState else { return [] }
        let messageImageIDs = Set(compactState.visibleImageAttachmentIDs ?? [])
        let toolIDs = Set(compactState.visibleToolInteractionIDs ?? [])
        var images: [CompactedImage] = activeBranchImageReferences.compactMap { item in
            guard messageImageIDs.contains(item.attachment.id),
                  !item.attachment.isPDFAttachment,
                  !item.attachment.isPDFDerivedImage else {
                return nil
            }
            return CompactedImage(
                imageRef: item.reference.shortID,
                attachment: item.attachment,
                messageID: item.reference.messageID,
                toolRecord: nil,
                sequence: item.reference.sequence
            )
        }
        var seen = Set(images.map(\.attachment.id))
        for record in toolInteractions where toolIDs.contains(record.id) {
            guard let image = record.resultImage?.image,
                  seen.insert(image.id).inserted,
                  let reference = referenceLedger.entry(targetUUID: image.id, type: .image) else {
                continue
            }
            images.append(CompactedImage(
                imageRef: reference.shortID,
                attachment: image,
                messageID: nil,
                toolRecord: record,
                sequence: reference.sequence
            ))
        }
        return images.sorted { $0.sequence < $1.sequence }
    }

    private func compactReferenceImageAttachmentIDs(
        coveredMessageIDs: Set<UUID>
    ) -> [UUID] {
        activeBranchImageReferences
            .filter { item in
                item.reference.messageID.map(coveredMessageIDs.contains) == true
            }
            .sorted { $0.reference.sequence < $1.reference.sequence }
            .map { $0.attachment.id }
    }

    func toolInteractionBranchFingerprint(
        through anchorMessageID: UUID?
    ) -> String? {
        guard let projection = activeToolBranchProjection() else {
            return nil
        }
        guard let anchorMessageID else {
            return projection.tailFingerprint
        }
        return projection.fingerprintsByMessageID[anchorMessageID]
    }

    func modelContextBranchFingerprint(
        through anchorMessageID: UUID?
    ) -> String? {
        modelContextBranchFingerprint(through: anchorMessageID, version: 3)
    }

    func makeResponsesContextChain(
        responseID: String,
        configuration: APIConfiguration,
        apiKey: String,
        createdAt: Date = Date()
    ) -> ResponsesContextChain? {
        guard let source = ResponsesContextSource.make(
            configuration: configuration,
            apiKey: apiKey
        ),
        let binding = responsesContextBinding() else {
            return nil
        }
        return ResponsesContextChain(
            responseID: responseID,
            source: source,
            sessionID: id,
            branchFingerprint: binding.branchFingerprint,
            compactStateFingerprint: binding.compactStateFingerprint,
            createdAt: createdAt
        )
    }

    func validatedResponsesContextChain(
        _ candidate: ResponsesContextChain?,
        configuration: APIConfiguration,
        apiKey: String
    ) -> ResponsesContextChain? {
        guard let candidate,
        let source = ResponsesContextSource.make(
            configuration: configuration,
            apiKey: apiKey
        ),
        let binding = responsesContextBinding(),
        candidate.matches(
            source: source,
            sessionID: id,
            branchFingerprint: binding.branchFingerprint,
            compactStateFingerprint: binding.compactStateFingerprint
        ) else {
            return nil
        }
        return candidate
    }

    func validatedResponsesContextChain(
        configuration: APIConfiguration,
        apiKey: String
    ) -> ResponsesContextChain? {
        validatedResponsesContextChain(
            responsesContextChain,
            configuration: configuration,
            apiKey: apiKey
        )
    }

    func responsesContextBinding() -> (
        branchFingerprint: String,
        compactStateFingerprint: String?
    )? {
        guard let branchFingerprint = modelContextBranchFingerprint(through: nil) else {
            return nil
        }
        return (
            branchFingerprint,
            responsesContextCompactStateFingerprint()
        )
    }

    private func responsesContextCompactStateFingerprint() -> String? {
        guard let compactState = activeCompactState else {
            return nil
        }
        let visibleToolIDs = Set(compactState.visibleToolInteractionIDs ?? [])
        let payload = ResponsesCompactStateBindingPayload(
            compactState: compactState,
            toolInteractions: toolInteractions
                .filter { visibleToolIDs.contains($0.id) }
                .sorted { $0.id.uuidString < $1.id.uuidString },
            toolReferences: referenceLedger.entries
                .filter { $0.type == .tool && visibleToolIDs.contains($0.targetUUID) }
                .sorted { $0.sequence < $1.sequence }
        )
        guard let data = try? JSONEncoder().encode(payload) else {
            return nil
        }
        return "v1:" + SHA256.hash(data: data).lowercaseHex
    }

    private func matchesModelContextBranchFingerprint(
        _ fingerprint: String,
        through anchorMessageID: UUID?
    ) -> Bool {
        let version = fingerprint.hasPrefix("v2:") ? 2 : 3
        return modelContextBranchFingerprint(through: anchorMessageID, version: version)
            == fingerprint
    }

    private func modelContextBranchFingerprint(
        through anchorMessageID: UUID?,
        version: Int
    ) -> String? {
        let chain = derived.branchFingerprints(version: version) {
            modelContextBranchFingerprintChain(version: version)
        }
        guard let anchorMessageID else { return chain.tail }
        return chain.byMessageID[anchorMessageID]
    }

    /// 第 160 条：整条链一次算完（每条消息一个指纹，`through:` 查表）。中途遇到重复的消息 ID 或编码失败就停：
    /// 停之前的照样能查（原来走到锚点就返回，不看后面），`tail` 为空（原来不带锚点时整条走完才有）。
    private func modelContextBranchFingerprintChain(version: Int) -> BranchFingerprints {
        var chain = BranchFingerprints()
        var seenMessageIDs = Set<UUID>()
        let prefix = version == 2 ? "v2" : "v3"
        var previousFingerprint = "\(prefix):root"

        for message in messages {
            guard seenMessageIDs.insert(message.id).inserted else {
                return chain
            }
            let components = [
                previousFingerprint,
                message.role.rawValue,
                message.id.uuidString,
                message.role == .assistant
                    ? message.activeAssistantVariantID?.uuidString ?? "missing-variant"
                    : message.role == .user && message.activeUserVariantID != message.id
                        ? message.activeUserVariantID?.uuidString ?? "missing-variant"
                        : "",
                message.text,
                message.attachments.map { attachment in
                    [
                        attachment.id.uuidString,
                        attachment.kind.rawValue,
                        attachment.filename,
                        attachment.mimeType,
                        String(attachment.byteCount),
                        attachment.contentDigest,
                        attachment.representationNotes ?? ""
                    ]
                    .joined(separator: "|")
                }
                .joined(separator: ","),
                message.imageURL ?? "",
                message.imageDataURLDigest,
                message.isImageDataMissing ? "missing-image-data" : ""
            ]
            guard let payload = try? JSONEncoder().encode(components) else {
                return chain
            }
            previousFingerprint = "\(prefix):" + SHA256.hash(data: payload).lowercaseHex
            chain.byMessageID[message.id] = previousFingerprint
        }

        chain.tail = previousFingerprint
        return chain
    }

    private struct BranchFingerprints {
        var byMessageID: [UUID: String] = [:]
        var tail: String?
    }

    /// 第 160 条（11-03 用户："发消息还是卡顿"）：分支指纹、工具分支投影、生效的压缩这三样记一份，输入没变就直接用。
    /// 压缩过的对话发一次消息要问十几次"现在用哪份压缩"，原来每次都把全部消息重做一遍指纹（手机上发送那一下 0.35 秒）。
    /// 盒子是引用：共用一个盒子的副本输入一定相同；哪个副本改了输入，`didSet` 给它换新盒子，别的副本不受影响。
    /// 消息变了全部重算；工具记录、编号账本、压缩记录变了只重算"生效的压缩"（指纹、投影只看消息）。
    private final class DerivedState: Equatable, @unchecked Sendable {
        private let lock = NSLock()
        private var fingerprints: [Int: BranchFingerprints] = [:]
        private var projection: ToolBranchProjection??
        private var compactState: ConversationCompactState??

        init() {}

        private init(fingerprints: [Int: BranchFingerprints], projection: ToolBranchProjection??) {
            self.fingerprints = fingerprints
            self.projection = projection
        }

        func keepingMessageResults() -> DerivedState {
            locked { DerivedState(fingerprints: fingerprints, projection: projection) }
        }

        func branchFingerprints(version: Int, _ compute: () -> BranchFingerprints) -> BranchFingerprints {
            if let cached = locked({ fingerprints[version] }) { return cached }
            let value = compute()
            locked { fingerprints[version] = value }
            return value
        }

        func toolBranchProjection(_ compute: () -> ToolBranchProjection?) -> ToolBranchProjection? {
            if let cached = locked({ projection }) { return cached }
            let value = compute()
            locked { projection = .some(value) }
            return value
        }

        func activeCompactState(_ compute: () -> ConversationCompactState?) -> ConversationCompactState? {
            if let cached = locked({ compactState }) { return cached }
            let value = compute()
            locked { compactState = .some(value) }
            return value
        }

        /// 算的时候不拿锁：算"生效的压缩"要回头问指纹和投影，拿着锁会自己等自己。两个线程同时算只是多算一遍。
        private func locked<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }

        /// 记下来的只是算出来的东西，不是对话内容：比较两个对话时不看它。
        static func == (lhs: DerivedState, rhs: DerivedState) -> Bool { true }
    }

    func isToolInteractionVisibleOnActiveBranch(_ record: ToolInteractionRecord) -> Bool {
        guard let projection = activeToolBranchProjection() else {
            return false
        }
        return isToolInteractionVisibleOnActiveBranch(record, projection: projection)
    }

    private func isToolInteractionVisibleOnActiveBranch(
        _ record: ToolInteractionRecord,
        projection: ToolBranchProjection
    ) -> Bool {
        let messagesByID = projection.messagesByID

        if let branchAnchorMessageID = record.branchAnchorMessageID,
           messagesByID[branchAnchorMessageID] == nil {
            return false
        }
        if let userMessageID = record.userMessageID,
           messagesByID[userMessageID] == nil {
            return false
        }

        if let assistantMessageID = record.assistantMessageID {
            guard let assistantMessage = messagesByID[assistantMessageID],
                  assistantMessage.role == .assistant,
                  let activeVariantID = assistantMessage.activeAssistantVariantID else {
                return false
            }

            guard record.assistantVariantID == activeVariantID else {
                return false
            }
        }

        guard let branchFingerprint = record.branchFingerprint,
              let branchAnchorMessageID = record.branchAnchorMessageID else {
            return false
        }
        return projection.fingerprintsByMessageID[branchAnchorMessageID] == branchFingerprint
    }

    private func isImageReferenceVisibleOnActiveBranch(
        _ reference: SessionReferenceEntry,
        projection: ToolBranchProjection
    ) -> Bool {
        guard reference.type == .image,
              let messageID = reference.messageID,
              let message = projection.messagesByID[messageID],
              message.attachments.contains(where: {
                $0.id == reference.targetUUID && $0.kind == .image
              }) else {
            return false
        }

        guard let branchFingerprint = reference.branchFingerprint else {
            return false
        }
        return projection.fingerprintsByMessageID[messageID] == branchFingerprint
    }

    private struct ToolBranchProjection {
        var messagesByID: [UUID: ChatMessage]
        var fingerprintsByMessageID: [UUID: String]
        var tailFingerprint: String
    }

    private func activeToolBranchProjection() -> ToolBranchProjection? {
        derived.toolBranchProjection(computeToolBranchProjection)
    }

    private func computeToolBranchProjection() -> ToolBranchProjection? {
        var messagesByID: [UUID: ChatMessage] = [:]
        var fingerprintsByMessageID: [UUID: String] = [:]
        var previousFingerprint = "v1:root"

        for message in messages {
            guard messagesByID[message.id] == nil else {
                return nil
            }
            messagesByID[message.id] = message

            var component: [String]
            switch message.role {
            case .assistant:
                component = [
                    message.role.rawValue,
                    message.id.uuidString,
                    message.activeAssistantVariantID?.uuidString ?? "missing-variant"
                ]
            case .user, .system:
                component = [
                    message.role.rawValue,
                    message.id.uuidString,
                    message.text,
                    message.attachments.map(\.id.uuidString).joined(separator: ",")
                ]
                if message.role == .user,
                   let activeUserVariantID = message.activeUserVariantID,
                   activeUserVariantID != message.id {
                    component.append(activeUserVariantID.uuidString)
                }
            }

            guard let payload = try? JSONEncoder().encode([previousFingerprint] + component) else {
                return nil
            }
            let digest = SHA256.hash(data: payload)
            previousFingerprint = "v1:" + digest.lowercaseHex
            fingerprintsByMessageID[message.id] = previousFingerprint
        }

        return ToolBranchProjection(
            messagesByID: messagesByID,
            fingerprintsByMessageID: fingerprintsByMessageID,
            tailFingerprint: previousFingerprint
        )
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case titleGenerationState
        case pendingAutomaticTitle
        case firstResponseCompletedSuccessfully
        case messages
        case corruptionRecords
        case toolInteractions
        case referenceLedger
        case createdAt
        case updatedAt
        case persistenceRevision
        case responsesContextChain
        case favoriteFolderID
        case conversationGroupID
        case conversationSettings
        case compactState
        case compactStates
        case attachmentLimitReminderOff
        case memorySnapshot
        case memoryChangeMarks
        case compactionMarks
        case subagent
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        titleGenerationState = try container.decodeIfPresent(
            ChatSessionTitleGenerationState.self,
            forKey: .titleGenerationState
        ) ?? (title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? .awaitingFirstResponse
            : .generated)
        pendingAutomaticTitle = try container.decodeIfPresent(
            String.self,
            forKey: .pendingAutomaticTitle
        )
        firstResponseCompletedSuccessfully = try container.decodeIfPresent(
            Bool.self,
            forKey: .firstResponseCompletedSuccessfully
        ) ?? (titleGenerationState == .pending || titleGenerationState == .generated)
        messages = try container.decode([ChatMessage].self, forKey: .messages)
        corruptionRecords = try container.decodeIfPresent(
            [ConversationCorruptionRecord].self,
            forKey: .corruptionRecords
        ) ?? []
        toolInteractions = try container.decodeIfPresent([ToolInteractionRecord].self, forKey: .toolInteractions) ?? []
        referenceLedger = try container.decode(SessionReferenceLedger.self, forKey: .referenceLedger)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        persistenceRevision = max(
            0,
            try container.decodeIfPresent(Int64.self, forKey: .persistenceRevision) ?? 0
        )
        responsesContextChain = (
            try? container.decodeIfPresent(
                ResponsesContextChain.self,
                forKey: .responsesContextChain
            )
        ) ?? nil
        favoriteFolderID = try container.decodeIfPresent(UUID.self, forKey: .favoriteFolderID)
        conversationGroupID = try container.decodeIfPresent(UUID.self, forKey: .conversationGroupID)
        conversationSettings = try container.decodeIfPresent(ConversationSettings.self, forKey: .conversationSettings)
        compactState = try container.decodeIfPresent(ConversationCompactState.self, forKey: .compactState)
        let decodedCompactStates = try container.decodeIfPresent(
            [ConversationCompactState].self,
            forKey: .compactStates
        ) ?? []
        let primaryCompactStateID = compactState?.id
        compactStates = decodedCompactStates.filter { $0.id != primaryCompactStateID }
        attachmentLimitReminderOff = try container.decodeIfPresent(Bool.self, forKey: .attachmentLimitReminderOff) ?? false
        memorySnapshot = try? container.decodeIfPresent(MemorySnapshot.self, forKey: .memorySnapshot)
        memoryChangeMarks = (try? container.decodeIfPresent([UUID: String].self, forKey: .memoryChangeMarks)) ?? [:]
        compactionMarks = (try? container.decodeIfPresent(Set<UUID>.self, forKey: .compactionMarks)) ?? []
        subagent = try? container.decodeIfPresent(SubagentInfo.self, forKey: .subagent)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(titleGenerationState, forKey: .titleGenerationState)
        try container.encodeIfPresent(pendingAutomaticTitle, forKey: .pendingAutomaticTitle)
        try container.encode(
            firstResponseCompletedSuccessfully,
            forKey: .firstResponseCompletedSuccessfully
        )
        try container.encode(messages, forKey: .messages)
        try container.encode(corruptionRecords, forKey: .corruptionRecords)
        try container.encode(toolInteractions, forKey: .toolInteractions)
        try container.encode(referenceLedger, forKey: .referenceLedger)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(persistenceRevision, forKey: .persistenceRevision)
        try container.encodeIfPresent(responsesContextChain, forKey: .responsesContextChain)
        try container.encodeIfPresent(favoriteFolderID, forKey: .favoriteFolderID)
        try container.encodeIfPresent(conversationGroupID, forKey: .conversationGroupID)
        try container.encodeIfPresent(conversationSettings, forKey: .conversationSettings)
        try container.encodeIfPresent(compactState, forKey: .compactState)
        try container.encode(compactStates, forKey: .compactStates)
        if attachmentLimitReminderOff {
            try container.encode(true, forKey: .attachmentLimitReminderOff)
        }
        try container.encodeIfPresent(memorySnapshot, forKey: .memorySnapshot)
        if !memoryChangeMarks.isEmpty {
            try container.encode(memoryChangeMarks, forKey: .memoryChangeMarks)
        }
        if !compactionMarks.isEmpty {
            try container.encode(compactionMarks, forKey: .compactionMarks)
        }
        try container.encodeIfPresent(subagent, forKey: .subagent)
    }
}

private struct ResponsesCompactStateBindingPayload: Encodable {
    let compactState: ConversationCompactState
    let toolInteractions: [ToolInteractionRecord]
    let toolReferences: [SessionReferenceEntry]
}

enum ChatSessionIntegrityError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case let .invalid(reason):
            return reason
        }
    }
}

extension ChatSession {
    func validatedForPersistence(
        synchronizingStreamingAssistantVariants: Bool = false
    ) throws -> ChatSession {
        var validated = self
        if synchronizingStreamingAssistantVariants {
            Self.synchronizeStreamingAssistantVariants(in: &validated.messages)
        }
        try validated.validatePersistenceIntegrity()
        return validated
    }

    private static func synchronizeStreamingAssistantVariants(
        in messages: inout [ChatMessage]
    ) {
        for messageIndex in messages.indices {
            if messages[messageIndex].role == .assistant,
               messages[messageIndex].isStreaming {
                messages[messageIndex].saveCurrentAssistantVariant()
            }
            for variantIndex in messages[messageIndex].assistantVariants.indices {
                synchronizeStreamingAssistantVariants(
                    in: &messages[messageIndex].assistantVariants[variantIndex].continuationMessages
                )
            }
            for variantIndex in messages[messageIndex].userVariants.indices {
                synchronizeStreamingAssistantVariants(
                    in: &messages[messageIndex].userVariants[variantIndex].continuationMessages
                )
            }
        }
    }

    private mutating func validatePersistenceIntegrity() throws {
        var archiveIndex = ChatSessionArchiveIndex()
        try archiveIndex.collect(messages: messages)
        try archiveIndex.collectBranchFingerprints(messages: messages)

        var toolRecordsByID: [UUID: ToolInteractionRecord] = [:]
        for record in toolInteractions {
            guard toolRecordsByID.updateValue(record, forKey: record.id) == nil else {
                throw ChatSessionIntegrityError.invalid("会话包含重复的工具记录 ID：\(record.id.uuidString)")
            }
            guard let branchAnchorMessageID = record.branchAnchorMessageID,
                  archiveIndex.messageRoles[branchAnchorMessageID] != nil,
                  let branchFingerprint = record.branchFingerprint,
                  archiveIndex.branchFingerprintsByMessageID[branchAnchorMessageID]?.contains(
                    branchFingerprint
                  ) == true,
                  let branchMembership = archiveIndex.branchMembershipsByFingerprint[
                    branchFingerprint
                  ],
                  branchMembership.messageIDs.contains(branchAnchorMessageID) else {
                throw ChatSessionIntegrityError.invalid("工具记录的分支归属无效：\(record.id.uuidString)")
            }
            if let userMessageID = record.userMessageID {
                guard archiveIndex.messageRoles[userMessageID] == .user,
                      branchMembership.messageIDs.contains(userMessageID) else {
                    throw ChatSessionIntegrityError.invalid("工具记录引用了无效的用户消息：\(record.id.uuidString)")
                }
            }
            if let assistantMessageID = record.assistantMessageID {
                guard archiveIndex.messageRoles[assistantMessageID] == .assistant,
                      let assistantVariantID = record.assistantVariantID,
                      archiveIndex.assistantVariantOwners[assistantVariantID] == assistantMessageID,
                      branchMembership.messageIDs.contains(assistantMessageID),
                      branchMembership.assistantVariantIDs.contains(assistantVariantID) else {
                    throw ChatSessionIntegrityError.invalid("工具记录引用了无效的回答版本：\(record.id.uuidString)")
                }
            } else if record.assistantVariantID != nil {
                throw ChatSessionIntegrityError.invalid("工具记录的回答版本缺少所属消息：\(record.id.uuidString)")
            }
        }

        // 第 154 条：工具结果带的图也登记 `img_` 编号；图存在工具记录的 `resultImage`，编号挂在那次调用的锚点消息上。
        var toolImageAnchors: [UUID: Set<UUID>] = [:]
        for record in toolInteractions {
            if let imageID = record.resultImage?.image.id, let anchor = record.branchAnchorMessageID {
                toolImageAnchors[imageID, default: []].insert(anchor)
            }
        }
        var seenShortIDs = Set<String>()
        var seenSequences = Set<Int64>()
        var imageTargets = Set<UUID>()
        var toolTargets = Set<UUID>()
        var maxImageNumber = 0
        var maxToolNumber = 0
        var maxSequence: Int64 = 0

        for entry in referenceLedger.entries {
            guard seenShortIDs.insert(entry.shortID).inserted else {
                throw ChatSessionIntegrityError.invalid("会话包含重复的短编号：\(entry.shortID)")
            }
            guard entry.sequence > 0,
                  entry.sequence < Int64.max,
                  seenSequences.insert(entry.sequence).inserted else {
                throw ChatSessionIntegrityError.invalid("短编号序号无效：\(entry.shortID)")
            }
            maxSequence = max(maxSequence, entry.sequence)

            guard let number = Self.referenceNumber(for: entry), number < Int.max else {
                throw ChatSessionIntegrityError.invalid("短编号格式无效：\(entry.shortID)")
            }

            switch entry.type {
            case .image where archiveIndex.imageMessageIDs[entry.targetUUID] == nil:
                guard imageTargets.insert(entry.targetUUID).inserted,
                      let messageID = entry.messageID,
                      toolImageAnchors[entry.targetUUID]?.contains(messageID) == true,
                      entry.branchFingerprint == nil else {
                    throw ChatSessionIntegrityError.invalid("工具图片短编号目标无效：\(entry.shortID)")
                }
                maxImageNumber = max(maxImageNumber, number)
            case .image:
                guard imageTargets.insert(entry.targetUUID).inserted,
                      let messageID = entry.messageID,
                      archiveIndex.imageMessageIDs[entry.targetUUID] == messageID,
                      let branchFingerprint = entry.branchFingerprint,
                      archiveIndex.branchFingerprintsByMessageID[messageID]?.contains(
                        branchFingerprint
                      ) == true,
                      let branchMembership = archiveIndex.branchMembershipsByFingerprint[
                        branchFingerprint
                      ],
                      branchMembership.messageIDs.contains(messageID),
                      branchMembership.imageAttachmentIDs.contains(entry.targetUUID) else {
                    throw ChatSessionIntegrityError.invalid("图片短编号目标或分支无效：\(entry.shortID)")
                }
                maxImageNumber = max(maxImageNumber, number)
            case .tool:
                guard toolTargets.insert(entry.targetUUID).inserted,
                      let record = toolRecordsByID[entry.targetUUID],
                      entry.messageID == record.branchAnchorMessageID,
                      entry.branchFingerprint == nil else {
                    throw ChatSessionIntegrityError.invalid("工具短编号目标无效：\(entry.shortID)")
                }
                maxToolNumber = max(maxToolNumber, number)
            }
        }

        guard Set(archiveIndex.imageMessageIDs.keys).isSubset(of: imageTargets) else {
            throw ChatSessionIntegrityError.invalid("会话中的图片与图片短编号不完整对应")
        }
        guard toolTargets == Set(toolRecordsByID.keys) else {
            throw ChatSessionIntegrityError.invalid("会话中的工具记录与工具短编号不完整对应")
        }

        referenceLedger.rebuildCounters(
            maxImageNumber: maxImageNumber,
            maxToolNumber: maxToolNumber,
            maxSequence: maxSequence
        )
    }

    private static func referenceNumber(for entry: SessionReferenceEntry) -> Int? {
        let prefix: String
        switch entry.type {
        case .image:
            prefix = "img"
        case .tool:
            prefix = "tool"
        }
        let components = entry.shortID.split(separator: "_", omittingEmptySubsequences: false)
        guard components.count == 2,
              components[0] == Substring(prefix),
              !components[1].isEmpty,
              components[1].allSatisfy(\.isNumber),
              let number = Int(components[1]),
              number > 0,
              SessionReferenceLedger.shortID(prefix: prefix, number: number) == entry.shortID else {
            return nil
        }
        return number
    }
}

private struct ChatSessionArchiveIndex {
    var messageRoles: [UUID: ChatRole] = [:]
    var assistantVariantOwners: [UUID: UUID] = [:]
    var userVariantOwners: [UUID: UUID] = [:]
    var imageMessageIDs: [UUID: UUID] = [:]
    var imageAttachmentsByID: [UUID: ChatAttachment] = [:]
    var branchFingerprintsByMessageID: [UUID: Set<String>] = [:]
    var branchMembershipsByFingerprint: [String: ChatSessionBranchMembership] = [:]

    mutating func collect(messages: [ChatMessage]) throws {
        for message in messages {
            guard messageRoles.updateValue(message.role, forKey: message.id) == nil else {
                throw ChatSessionIntegrityError.invalid("消息树包含重复的消息 ID：\(message.id.uuidString)")
            }

            switch message.role {
            case .assistant:
                if message.assistantVariants.isEmpty {
                    try registerAssistantVariant(id: message.id, messageID: message.id)
                } else {
                    let activeIndex = message.assistantVariantDisplayIndex
                    let activeVariant = message.assistantVariants[activeIndex]
                    guard activeVariant.continuationMessages.isEmpty else {
                        throw ChatSessionIntegrityError.invalid("当前回答版本同时保存了两份后续消息：\(message.id.uuidString)")
                    }
                    guard assistantVariant(activeVariant, matches: message) else {
                        throw ChatSessionIntegrityError.invalid("回答消息与当前版本内容不一致：\(message.id.uuidString)")
                    }
                    for variant in message.assistantVariants {
                        try registerAssistantVariant(id: variant.id, messageID: message.id)
                        try collect(messages: variant.continuationMessages)
                    }
                }
                try registerImages(message.attachments, messageID: message.id)
            case .user:
                if message.userVariants.isEmpty {
                    try registerUserVariant(id: message.id, messageID: message.id)
                    try registerImages(message.attachments, messageID: message.id)
                } else {
                    let activeIndex = message.userVariantDisplayIndex
                    let activeVariant = message.userVariants[activeIndex]
                    guard activeVariant.continuationMessages.isEmpty else {
                        throw ChatSessionIntegrityError.invalid("当前用户消息版本同时保存了两份后续消息：\(message.id.uuidString)")
                    }
                    guard activeVariant.text == message.text,
                          activeVariant.attachments == message.attachments else {
                        throw ChatSessionIntegrityError.invalid("用户消息与当前版本内容不一致：\(message.id.uuidString)")
                    }
                    for variant in message.userVariants {
                        try registerUserVariant(id: variant.id, messageID: message.id)
                        try registerImages(variant.attachments, messageID: message.id)
                        try collect(messages: variant.continuationMessages)
                    }
                    try registerImages(
                        message.attachments,
                        messageID: message.id,
                        allowsActiveVariantMirror: true
                    )
                }
            case .system:
                try registerImages(message.attachments, messageID: message.id)
            }
        }
    }

    mutating func collectBranchFingerprints(
        messages: [ChatMessage],
        previousFingerprint: String = "v1:root",
        previousMembership: ChatSessionBranchMembership = ChatSessionBranchMembership()
    ) throws {
        var runningFingerprint = previousFingerprint
        var runningMembership = previousMembership
        for message in messages {
            let currentFingerprint = try branchFingerprint(
                previousFingerprint: runningFingerprint,
                messageID: message.id,
                role: message.role,
                assistantVariantID: message.activeAssistantVariantID,
                userVariantID: message.activeUserVariantID,
                text: message.text,
                attachments: message.attachments
            )
            let currentMembership = membership(
                previous: runningMembership,
                messageID: message.id,
                assistantVariantID: message.activeAssistantVariantID,
                attachments: message.attachments
            )
            try registerBranch(
                fingerprint: currentFingerprint,
                messageID: message.id,
                membership: currentMembership
            )

            switch message.role {
            case .assistant:
                for variant in message.assistantVariants {
                    let variantFingerprint = try branchFingerprint(
                        previousFingerprint: runningFingerprint,
                        messageID: message.id,
                        role: .assistant,
                        assistantVariantID: variant.id,
                        userVariantID: nil,
                        text: variant.text,
                        attachments: []
                    )
                    let variantMembership = membership(
                        previous: runningMembership,
                        messageID: message.id,
                        assistantVariantID: variant.id,
                        attachments: message.attachments
                    )
                    try registerBranch(
                        fingerprint: variantFingerprint,
                        messageID: message.id,
                        membership: variantMembership
                    )
                    try collectBranchFingerprints(
                        messages: variant.continuationMessages,
                        previousFingerprint: variantFingerprint,
                        previousMembership: variantMembership
                    )
                }
            case .user:
                for variant in message.userVariants {
                    let variantFingerprint = try branchFingerprint(
                        previousFingerprint: runningFingerprint,
                        messageID: message.id,
                        role: .user,
                        assistantVariantID: nil,
                        userVariantID: variant.id,
                        text: variant.text,
                        attachments: variant.attachments
                    )
                    let variantMembership = membership(
                        previous: runningMembership,
                        messageID: message.id,
                        assistantVariantID: nil,
                        attachments: variant.attachments
                    )
                    try registerBranch(
                        fingerprint: variantFingerprint,
                        messageID: message.id,
                        membership: variantMembership
                    )
                    try collectBranchFingerprints(
                        messages: variant.continuationMessages,
                        previousFingerprint: variantFingerprint,
                        previousMembership: variantMembership
                    )
                }
            case .system:
                break
            }

            runningFingerprint = currentFingerprint
            runningMembership = currentMembership
        }
    }

    private mutating func registerBranch(
        fingerprint: String,
        messageID: UUID,
        membership: ChatSessionBranchMembership
    ) throws {
        if let existing = branchMembershipsByFingerprint[fingerprint],
           existing != membership {
            throw ChatSessionIntegrityError.invalid("消息树包含冲突的分支指纹")
        }
        branchMembershipsByFingerprint[fingerprint] = membership
        branchFingerprintsByMessageID[messageID, default: []].insert(fingerprint)
    }

    private func membership(
        previous: ChatSessionBranchMembership,
        messageID: UUID,
        assistantVariantID: UUID?,
        attachments: [ChatAttachment]
    ) -> ChatSessionBranchMembership {
        var membership = previous
        membership.messageIDs.insert(messageID)
        if let assistantVariantID {
            membership.assistantVariantIDs.insert(assistantVariantID)
        }
        membership.imageAttachmentIDs.formUnion(
            attachments.lazy.filter { $0.kind == .image }.map(\.id)
        )
        return membership
    }

    private mutating func registerAssistantVariant(id: UUID, messageID: UUID) throws {
        guard assistantVariantOwners.updateValue(messageID, forKey: id) == nil else {
            throw ChatSessionIntegrityError.invalid("消息树包含重复的回答版本 ID：\(id.uuidString)")
        }
    }

    private mutating func registerUserVariant(id: UUID, messageID: UUID) throws {
        guard userVariantOwners.updateValue(messageID, forKey: id) == nil else {
            throw ChatSessionIntegrityError.invalid("消息树包含重复的用户版本 ID：\(id.uuidString)")
        }
    }

    private mutating func registerImages(
        _ attachments: [ChatAttachment],
        messageID: UUID,
        allowsActiveVariantMirror: Bool = false
    ) throws {
        var attachmentIDs = Set<UUID>()
        for attachment in attachments where attachment.kind == .image {
            guard attachmentIDs.insert(attachment.id).inserted else {
                throw ChatSessionIntegrityError.invalid("同一消息重复包含图片附件：\(attachment.id.uuidString)")
            }
            if let existingMessageID = imageMessageIDs[attachment.id] {
                guard allowsActiveVariantMirror,
                      existingMessageID == messageID,
                      imageAttachmentsByID[attachment.id] == attachment else {
                    throw ChatSessionIntegrityError.invalid("图片附件跨消息或版本重复：\(attachment.id.uuidString)")
                }
                continue
            }
            imageMessageIDs[attachment.id] = messageID
            imageAttachmentsByID[attachment.id] = attachment
        }
    }

    private func assistantVariant(
        _ variant: AssistantMessageVariant,
        matches message: ChatMessage
    ) -> Bool {
        variant.text == message.text
            && variant.reasoningText == message.reasoningText
            && variant.errorDescription == message.errorDescription
            && variant.errorDetails == message.errorDetails
            && variant.imageURL == message.imageURL
            && variant.imageDataURL == message.imageDataURL
            && variant.isImageDataMissing == message.isImageDataMissing
            && variant.completedAt == message.completedAt
            && variant.tokenCount == message.tokenCount
            && variant.inputTokenCount == message.inputTokenCount
            && variant.outputTokenCount == message.outputTokenCount
            && variant.contextTokenCount == message.contextTokenCount
            && variant.toolUserMessages == message.toolUserMessages
            && variant.processSegments == message.processSegments
    }

    private func branchFingerprint(
        previousFingerprint: String,
        messageID: UUID,
        role: ChatRole,
        assistantVariantID: UUID?,
        userVariantID: UUID?,
        text: String,
        attachments: [ChatAttachment]
    ) throws -> String {
        var component: [String]
        switch role {
        case .assistant:
            guard let assistantVariantID else {
                throw ChatSessionIntegrityError.invalid("回答消息缺少当前版本：\(messageID.uuidString)")
            }
            component = [role.rawValue, messageID.uuidString, assistantVariantID.uuidString]
        case .user, .system:
            component = [
                role.rawValue,
                messageID.uuidString,
                text,
                attachments.map(\.id.uuidString).joined(separator: ",")
            ]
            if role == .user,
               let userVariantID,
               userVariantID != messageID {
                component.append(userVariantID.uuidString)
            }
        }

        let payload = try JSONEncoder().encode([previousFingerprint] + component)
        let digest = SHA256.hash(data: payload)
        return "v1:" + digest.lowercaseHex
    }
}

private struct ChatSessionBranchMembership: Equatable {
    var messageIDs = Set<UUID>()
    var assistantVariantIDs = Set<UUID>()
    var imageAttachmentIDs = Set<UUID>()
}

extension FavoriteFolder {
    private static let userRemovedAllFavoritesKey = "favoriteFoldersRemovedByUser"

    /// 第 286 条：收藏夹现在能删（11-28 用户："收藏也可以"，照分组来）。没有这个记号时，读出来一个收藏夹都没有就补一个
    /// "默认收藏夹"（老规矩，新装也是这样来的）；用户自己删光了就记上，不再补，不然删光以后下次打开又冒出来。新建收藏夹时清掉。
    static var userRemovedAllFavorites: Bool {
        get { UserDefaults.standard.bool(forKey: userRemovedAllFavoritesKey) }
        set { UserDefaults.standard.set(newValue, forKey: userRemovedAllFavoritesKey) }
    }

    /// 读出来的收藏夹：一个都没有、用户也没自己删光，就补一个"默认收藏夹"。读收藏夹的几处都走这里。
    static func withDefaultFavorite(_ folders: [FavoriteFolder]) -> [FavoriteFolder] {
        folders.isEmpty && !userRemovedAllFavorites ? [FavoriteFolder(name: "默认收藏夹")] : folders
    }
}

struct FavoriteFolder: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var createdAt: Date
    var isExpanded: Bool
    /// 第 275 条：这是"对话分组"不是收藏夹。两样存在同一个收藏夹仓库里（同一种文件），读出来再分开
    /// （`ChatStore.favoriteFolders` / `conversationGroups`）；收藏夹的文件里不写这个键，和以前一字不差。
    var isConversationGroup: Bool

    init(id: UUID = UUID(), name: String, createdAt: Date = Date(), isExpanded: Bool = false, isConversationGroup: Bool = false) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.isExpanded = isExpanded
        self.isConversationGroup = isConversationGroup
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case createdAt
        case isExpanded
        case isConversationGroup
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        isExpanded = try container.decodeIfPresent(Bool.self, forKey: .isExpanded) ?? false
        isConversationGroup = try container.decodeIfPresent(Bool.self, forKey: .isConversationGroup) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(isExpanded, forKey: .isExpanded)
        if isConversationGroup {
            try container.encode(true, forKey: .isConversationGroup)
        }
    }
}

private let lowercaseHexDigits = Array("0123456789abcdef".utf8)

extension Sequence where Element == UInt8 {
    /// 小写十六进制，和 `map { String(format: "%02x", $0) }.joined()` 逐字一样。
    /// 第 160 条：发送时成千上万次 `String(format:)` 是卡顿的大头（每次都要解析格式串）。
    var lowercaseHex: String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(underestimatedCount * 2)
        for byte in self {
            bytes.append(lowercaseHexDigits[Int(byte >> 4)])
            bytes.append(lowercaseHexDigits[Int(byte & 0x0f)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
