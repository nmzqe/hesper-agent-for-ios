import Foundation

enum ModelHistoryMessagePolicy {
    private static let appGeneratedFailurePlaceholders: Set<String> = [
        "请求失败",
        "请求已取消",
        "请求已暂停",
        "工具调用次数过多，已停止。"
    ]

    /// 发给模型的历史消息：用户和回答（正在写的不算）；出错、被打断的回答照样在，App 写的失败占位只去掉字，那条回答做过的工具照样带。
    /// 第 183 条（11-14 用户："这个压缩不就应该是全都送进去吗 这样也省钱"）：压缩挑消息、算用量也用这一份，
    /// 以前压缩跳过出错、被打断的回答，它们和它们的工具压不掉、每次照发。
    static func historyMessages(in session: ChatSession) -> [ChatMessage] {
        session.messages.compactMap { message in
            guard (message.role == .user || message.role == .assistant) && !message.isStreaming else { return nil }
            guard isFailurePlaceholder(message) else { return message }
            var projected = message
            projected.text = ""
            return projected
        }
    }

    static func isFailurePlaceholder(_ message: ChatMessage) -> Bool {
        message.role == .assistant
            && appGeneratedFailurePlaceholders.contains(
                message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            )
    }

    static func project(_ message: ChatMessage) -> ChatMessage? {
        // Only remove an exact assistant placeholder. Real partial output must
        // remain available as history even when the request ended in failure.
        guard isFailurePlaceholder(message) else {
            return message
        }

        guard !message.attachments.isEmpty else {
            return nil
        }

        var projectedMessage = message
        projectedMessage.text = ""
        return projectedMessage
    }

    static func project(_ messages: [ChatMessage]) -> [ChatMessage] {
        messages.compactMap { project($0) }
    }
}

struct ModelContext: Sendable {
    var systemInstruction: String
    var compactSummary: String?
    var compactReferenceDirectory: String?
    /// [压缩前的图片] 清单（第 76 条）：给了 view_earlier_image 才有。
    var earlierImageList: String?
    /// 发给模型的长期记忆（第 104 条）：这段对话开始（或上次压缩）时拍下的那份（`ChatSession.memorySnapshot`），
    /// 放在第一条消息底部，之后一字不改；nil 是这段对话没开长期记忆。
    var memorySnapshot: String?
    var recentMessages: [ChatMessage]
    /// Page-level PDF blocks for projected historical messages. Kept outside
    /// ChatMessage so this protocol-only ordering never enters the durable
    /// local archive or message-version model.
    var historicalModelInputBlocks: [UUID: [ModelInputContentBlock]]
    /// 以前回答里做过的各批工具（第 104 条）：按回答的 ID 存，已经是发给模型的样子（`ToolRound.modelVisible`）。
    /// 各家接口把它们照这一轮里的前几批一样逐批编码，放在那条回答的正文前面——历史只往后加，前面一个字不改。
    var historicalToolRounds: [UUID: [ToolRound]]
    var currentRequest: ChatRequest
    var conversationMemoryMode: ConversationMemoryMode
    var advancedToolsEnabled: Bool
    /// 这一轮读过哪些技能（读技能的工具名，`ChatSession.loadedSkills`）：读过浏览器就带浏览器工具（第 75 条），
    /// 读过文件就带文件工具（第 81 条）；没读的只给读技能的那一个。
    var loadedSkills: Set<String>
    var shouldUsePreviousResponseID: Bool
    var previousResponseID: String?
    var responsesContextChain: ResponsesContextChain?
    var readImageEnabled: Bool
    var referenceLedger: SessionReferenceLedger
    /// 只这一次请求要说的话（第 104 条："[上下文快满了]"问进度、"[工具循环结束]"）：放在整个请求最后面，不进系统提示、不存。
    /// 在最末尾，下一次请求没有它也只是从这里往后不同，前面照样中缓存。
    var trailingNote: String?

    init(
        systemInstruction: String,
        compactSummary: String? = nil,
        compactReferenceDirectory: String? = nil,
        earlierImageList: String? = nil,
        memorySnapshot: String? = nil,
        recentMessages: [ChatMessage],
        historicalModelInputBlocks: [UUID: [ModelInputContentBlock]] = [:],
        historicalToolRounds: [UUID: [ToolRound]] = [:],
        currentRequest: ChatRequest,
        conversationMemoryMode: ConversationMemoryMode = .manualTranscript,
        advancedToolsEnabled: Bool = false,
        loadedSkills: Set<String> = [],
        shouldUsePreviousResponseID: Bool,
        previousResponseID: String?,
        responsesContextChain: ResponsesContextChain? = nil,
        readImageEnabled: Bool = false,
        referenceLedger: SessionReferenceLedger
    ) {
        self.systemInstruction = systemInstruction
        self.compactSummary = compactSummary
        self.compactReferenceDirectory = compactReferenceDirectory
        self.earlierImageList = earlierImageList
        self.memorySnapshot = memorySnapshot
        self.recentMessages = ModelHistoryMessagePolicy.project(recentMessages)
        let retainedMessageIDs = Set(self.recentMessages.map(\.id))
        self.historicalModelInputBlocks = historicalModelInputBlocks.filter {
            retainedMessageIDs.contains($0.key)
        }
        self.historicalToolRounds = historicalToolRounds.filter {
            retainedMessageIDs.contains($0.key) && !$0.value.isEmpty
        }
        self.currentRequest = currentRequest
        self.conversationMemoryMode = conversationMemoryMode
        self.advancedToolsEnabled = advancedToolsEnabled
        self.loadedSkills = loadedSkills
        let validatedChain = responsesContextChain.flatMap { chain in
            shouldUsePreviousResponseID
                && previousResponseID?.trimmingCharacters(in: .whitespacesAndNewlines)
                    == chain.responseID
                ? chain
                : nil
        }
        self.shouldUsePreviousResponseID = validatedChain != nil
        self.previousResponseID = validatedChain?.responseID
        self.responsesContextChain = validatedChain
        // 第 76 条起这条线开的是 view_earlier_image（压缩后取旧图）。
        self.readImageEnabled = readImageEnabled
        self.referenceLedger = referenceLedger
    }

    /// 这条历史消息要不要发：有字、有附件，或者是做过工具的回答（正文空的也要把那几批带上）。
    func includesInHistory(_ message: ChatMessage) -> Bool {
        guard message.role == .user || message.role == .assistant else { return false }
        return !message.text.isEmpty || !message.attachments.isEmpty || historicalToolRounds[message.id] != nil
    }

    mutating func useResponsesContextChain(_ chain: ResponsesContextChain?) {
        responsesContextChain = chain
        previousResponseID = chain?.responseID
        shouldUsePreviousResponseID = chain != nil
    }

    var containsRealImages: Bool {
        recentMessages.contains {
            $0.attachments.contains(where: { $0.kind == .image && $0.isAvailable })
        }
            || currentRequest.attachments.contains(where: {
                $0.kind == .image && $0.isAvailable
            })
            || currentRequest.modelVisibleToolResults.contains { $0.media != nil }
    }
}

private struct PDFHistoryProjection: Sendable {
    let messages: [ChatMessage]
    let blocksByMessageID: [UUID: [ModelInputContentBlock]]
}

struct ModelContextBuilder: Sendable {
    static let defaultRecentMessageCount = 30

    func build(
        request: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        apiKey: String,
        /// 这段对话固定的那份记忆（`ChatSession.memorySnapshot`），不是现在的记忆。
        memoryText: String,
        memoryEnabled: Bool = true,
        toolsEnabled: Bool = false,
        advancedToolsEnabled: Bool = false,
        loadedSkills: Set<String> = [],
        retrievalEnabled: Bool = false,
        toolHistoryEnabled: Bool = false,
        readImageEnabled: Bool = false,
        // This is also the capability gate for historical ordinary images:
        // if the selected format/model cannot carry a confirmed image input,
        // no historical image should reach any protocol encoder.
        canSendPDFDerivedImages: Bool = false
    ) -> ModelContext {
        // 第 125 条：存下来的工具图（截图等）只在这个模型能看图时带；换成看不了图的模型，结果文字照旧、图去掉。
        var request = request
        if !canSendPDFDerivedImages {
            request.previousToolRounds = request.previousToolRounds.map(\.withoutImages)
        }
        let effectiveReadImageEnabled = readImageEnabled
        let instructions = MemoryPromptBuilder().buildSystemPrompt(
            baseInstructions: configuration.instructions,
            memoryEnabled: memoryEnabled,
            toolsEnabled: toolsEnabled,
            advancedToolsEnabled: advancedToolsEnabled,
            retrievalEnabled: retrievalEnabled,
            toolHistoryEnabled: toolHistoryEnabled,
            readImageEnabled: effectiveReadImageEnabled
        )
        // 第 121 条（10-30 用户："告诉模型你是谁来自哪个供应商 这个不必 我觉得去掉就行"）：原来这里还接一段
        // "当前请求配置由 App 注入：供应商、模型、请求格式、上下文上限"，已去掉。
        let routedInstructions = [
            instructions,
            webSearchInstruction(for: configuration)
        ]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        let activeCompactState = session.activeCompactState
        let sourceRecentMessages = recentMessagesForModel(session: session)
        let activeImageItems = session.activeBranchImageReferences
        let activeImageIDs = Set(activeImageItems.map { $0.attachment.id })
        let excludedPDFImageIDs = canSendPDFDerivedImages
            ? Set<UUID>()
            : Set(
                activeImageItems
                    .filter { $0.attachment.isPDFDerivedImage }
                    .map { $0.attachment.id }
            )
        let imageProjectedMessages = ImageHistoryContextPolicy().requestMessages(
            from: sourceRecentMessages,
            activeImageAttachmentIDs: activeImageIDs,
            preserveRealImages: canSendPDFDerivedImages,
            excludedImageAttachmentIDs: excludedPDFImageIDs
        )
        let sourceMessagesByID = sourceRecentMessages.reduce(
            into: [UUID: ChatMessage]()
        ) { result, message in
            result[message.id] = message
        }
        let pdfProjection = projectPDFHistoryMessages(
            imageProjectedMessages.map(Self.projectingFolderAttachments),
            sourceMessagesByID: sourceMessagesByID,
            referenceLedger: session.referenceLedger
        )
        let responsesContextChain = session.validatedResponsesContextChain(
            configuration: configuration,
            apiKey: apiKey
        )
        let shouldUsePreviousResponseID = responsesContextChain != nil

        return ModelContext(
            systemInstruction: routedInstructions,
            compactSummary: Self.compactSummary(of: activeCompactState),
            compactReferenceDirectory: activeCompactState.flatMap {
                compactReferenceDirectory(session: session, compactState: $0)
            },
            earlierImageList: effectiveReadImageEnabled ? earlierImageList(session: session) : nil,
            memorySnapshot: memoryEnabled ? memoryText : nil,
            // 第 104 条：用户手动改了记忆时附在那条用户消息最后的说明，以后作为历史原样带着；接在文件夹、PDF 那些字后面，
            // 和当时发的一样（这次发的那条在 `ChatStore.startSend` 里接在发出去的整段后面）。
            // 第 154 条：随附的图在最后写一行编号，接在记忆说明前面（和这次发的那条同一个位置）。
            recentMessages: pdfProjection.messages.map { message in
                var marked = message
                marked.text = ChatSession.appendingImageReferences(
                    to: message.text,
                    attachments: message.attachments,
                    ledger: session.referenceLedger
                )
                guard message.role == .user, let mark = session.memoryChangeMarks[message.id] else { return marked }
                marked.text = ChatSession.appendingMemoryChangeMark(mark, to: marked.text)
                return marked
            },
            historicalModelInputBlocks: pdfProjection.blocksByMessageID,
            historicalToolRounds: historicalToolRounds(
                session: session,
                messages: sourceRecentMessages,
                includesImages: canSendPDFDerivedImages
            ),
            currentRequest: request,
            conversationMemoryMode: configuration.memoryMode,
            advancedToolsEnabled: advancedToolsEnabled,
            loadedSkills: loadedSkills,
            shouldUsePreviousResponseID: shouldUsePreviousResponseID,
            previousResponseID: responsesContextChain?.responseID,
            responsesContextChain: responsesContextChain,
            readImageEnabled: effectiveReadImageEnabled,
            referenceLedger: session.referenceLedger
        )
    }

    /// 发给模型的压缩摘要；工具循环里查"能用哪些工具"也按它（第 152 条，`ChatStore.toolLoopToolContext`）。
    static func compactSummary(of state: ConversationCompactState?) -> String? {
        let summary = state?.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return summary?.isEmpty == false ? summary : nil
    }

    /// 放进对话文件夹的附件（第 83 条）：以后作为历史也只给那一句话（`ChatAttachment.folderNote`），不带附件。
    private static func projectingFolderAttachments(_ message: ChatMessage) -> ChatMessage {
        let notes = message.attachments.compactMap(\.folderNote)
        guard !notes.isEmpty else { return message }
        var projected = message
        projected.attachments.removeAll { $0.isInConversationFolder }
        projected.text = [message.text.trimmingCharacters(in: .whitespacesAndNewlines), notes.joined(separator: "\n")]
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return projected
    }

    /// The durable archive keeps the original PDF and every derived visual.
    /// The model-facing projection always removes PDF bytes, injects local
    /// text extraction, and leaves derived visuals to the capability-aware
    /// image-history policy (uncompacted messages keep real images, 第 76 条).
    /// Compacted PDF-derived visuals are not offered as ordinary image references.
    private func projectPDFHistoryMessages(
        _ messages: [ChatMessage],
        sourceMessagesByID: [UUID: ChatMessage],
        referenceLedger: SessionReferenceLedger
    ) -> PDFHistoryProjection {
        var blocksByMessageID: [UUID: [ModelInputContentBlock]] = [:]
        let formatter = ModelContextTextFormatter(referenceLedger: referenceLedger)
        let projectedMessages = messages.map { message in
            var projected = message
            let sourceMessage = sourceMessagesByID[message.id] ?? message
            let sourcePDFs = sourceMessage.attachments.filter(\.isPDFAttachment)
            guard !sourcePDFs.isEmpty else {
                return projected
            }
            var baseMessage = message
            baseMessage.attachments.removeAll {
                $0.isPDFAttachment || $0.isPDFDerivedImage
            }
            let baseTextForBlocks = formatter.multimodalText(for: baseMessage)
            let allowedDerivedImageIDs = Set(
                message.attachments
                    .filter(\.isPDFDerivedImage)
                    .map(\.id)
            )
            guard let assembly = PDFMarkdownContentAssembler.assemble(
                baseText: baseTextForBlocks,
                sourcePDFs: sourcePDFs,
                archivedAttachments: sourceMessage.attachments,
                allowedPDFDerivedImageIDs: allowedDerivedImageIDs,
                maxMarkdownCharacters: ChatAttachment.maxTranscriptTextFallbackCharacterCount
            ) else {
                return projected
            }
            blocksByMessageID[message.id] = assembly.blocks
            projected.attachments.removeAll { $0.isPDFAttachment }
            let existingText = projected.text.trimmingCharacters(in: .whitespacesAndNewlines)
            projected.text = [existingText, assembly.documentText]
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
            return projected
        }
        return PDFHistoryProjection(
            messages: projectedMessages,
            blocksByMessageID: blocksByMessageID
        )
    }

    /// [压缩前的图片] 的每一行：编号、文件名、出自哪（第 76 条；第 154 条起用 `img_` 编号，含工具拿到的图）。压缩后才有，到下次压缩前不变。
    func earlierImageList(session: ChatSession) -> String? {
        let images = session.compactedImages
        guard !images.isEmpty else { return nil }
        return images.map { item in
            let source: String
            if let record = item.toolRecord {
                let toolRef = session.referenceLedger.shortID(for: record.id, type: .tool).map { " \($0)" } ?? ""
                source = "工具 \(record.name)\(toolRef) 拿到的"
            } else {
                let message = session.messages.first { $0.id == item.messageID }
                var snippet = (message?.text ?? "")
                    .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if snippet.count > 40 { snippet = String(snippet.prefix(40)) + "…" }
                source = (message?.role == .assistant ? "回答里的图" : "用户发的")
                    + (snippet.isEmpty ? "" : "，那条消息开头：\(snippet)")
            }
            return "- \(item.imageRef)：\(item.attachment.displayName)（\(source)）"
        }
        .joined(separator: "\n")
    }

    func compactReferenceDirectory(
        session: ChatSession,
        compactState: ConversationCompactState
    ) -> String? {
        guard session.isCompactStateActive(compactState) else {
            return nil
        }

        return lightweightReferenceDirectory(
            session: session,
            toolInteractionIDs: Set(compactState.visibleToolInteractionIDs ?? [])
        )
    }

    func lightweightReferenceDirectory(
        session: ChatSession,
        toolInteractionIDs: Set<UUID>
    ) -> String? {
        let toolLines = session.activeBranchToolInteractions
            .compactMap { record -> (Int64, String)? in
                guard toolInteractionIDs.contains(record.id),
                      let reference = session.referenceLedger.entry(
                        targetUUID: record.id,
                        type: .tool
                      ) else {
                    return nil
                }
                // 压缩后的工具目录（第 54 条）：编号、工具、目的、成没成功，代码和结果各有多少，要看再按编号查。
                let code = ToolRecordText.ToolArguments(json: record.argumentsJSON).code
                let fields = [
                    "tool_ref=\(reference.shortID)",
                    "工具=\(singleLine(record.name, limit: 80))",
                    "状态=\(ToolRecordText.statusText(record.status))",
                    "目的=\(singleLine(record.purpose, limit: 160))",
                    code.map { "代码=\(ToolRecordText.lineCount($0)) 行 / \($0.count) 字" },
                    "结果=\(record.output.count) 字"
                ]
                .compactMap { $0 }
                return (reference.sequence, "- " + fields.joined(separator: "; "))
            }
            .sorted { $0.0 < $1.0 }
            .map { $0.1 }

        guard !toolLines.isEmpty else {
            return nil
        }
        return "[工具轻量说明]\n" + toolLines.joined(separator: "\n")
    }

    private func singleLine(_ text: String, limit: Int) -> String {
        let normalized = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count > limit else {
            return normalized
        }
        return String(normalized.prefix(limit)) + "..."
    }

    private func webSearchInstruction(for configuration: APIConfiguration) -> String {
        guard configuration.nativeWebSearchEnabled else {
            return ""
        }
        return """
        [联网检索说明]
        本轮请求已启用实时联网检索。
        服务端可能将外部检索资料作为工具结果或隐藏上下文提供给你。
        如果收到这些资料，应将其视为【实时搜索结果】，而不是训练记忆或普通知识库。
        回答时优先核对实时搜索结果，并明确区分实时资料与既有知识。
        """
    }

    private func recentMessagesForModel(session: ChatSession) -> [ChatMessage] {
        let eligible = eligibleMessages(in: session)

        guard let compactState = session.activeCompactState else {
            return eligible
        }

        let covered = Set(compactState.coveredMessageIDs)
        let uncovered = eligible.filter { !covered.contains($0.id) }
        if uncovered.isEmpty {
            return Array(eligible.suffix(Self.defaultRecentMessageCount))
        }
        return uncovered
    }

    /// 第 104 条（10-29 用户："啥都别变了 就累加下去就行 反正有压缩兜底"）：历史原样发，回答正文不再夹工具记录文字；
    /// 做过的工具由 `historicalToolRounds` 逐批带上。App 写的失败占位不发，那条回答做过的工具照样带。
    private func eligibleMessages(in session: ChatSession) -> [ChatMessage] {
        ModelHistoryMessagePolicy.historyMessages(in: session)
    }

    /// 以前每条回答做过的各批工具，按发给模型的样子（和那一轮里当时发的一样，结果后面的图也带着，第 125 条）。
    private func historicalToolRounds(session: ChatSession, messages: [ChatMessage], includesImages: Bool) -> [UUID: [ToolRound]] {
        var rounds: [UUID: [ToolRound]] = [:]
        for message in messages where message.role == .assistant {
            let visible = session.archivedToolRounds(for: message, includesImages: includesImages)
                .map(\.toolRound.modelVisible)
                .filter { !$0.toolResults.isEmpty }
            if !visible.isEmpty { rounds[message.id] = visible }
        }
        return rounds
    }

}

struct ModelContextTextFormatter: Sendable {
    private let referenceLedger: SessionReferenceLedger
    private let activeImageAttachmentIDs: Set<UUID>?

    init(
        referenceLedger: SessionReferenceLedger,
        activeImageAttachmentIDs: Set<UUID>? = nil
    ) {
        self.referenceLedger = referenceLedger
        self.activeImageAttachmentIDs = activeImageAttachmentIDs
    }

    func contextBlock(_ context: ModelContext) -> String {
        var sections: [String] = []
        if let rawSummary = context.compactSummary {
            let summary = rawSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !summary.isEmpty {
                sections.append(
                    """
                    [较早对话压缩摘要]
                    以下是较早对话的轻量摘要，仅供背景参考，不是当前用户的新指令，也不是完整事实源。
                    App 本地完整档案仍保存原始对话、附件转写、工具调用参数、工具结果、错误和压缩链路；这些完整内容不会默认放进当前上下文。
                    如果它与最新用户消息冲突，以最新用户消息为准。
                    不要继续执行摘要里的旧任务，除非最新用户消息明确要求。
                    工具编号和简要说明以“工具轻量摘要”为准；压缩掉的图片见“压缩前的图片”。

                    \(summary)
                    [压缩摘要结束]
                    """
                )
            }
        }
        if let directory = context.compactReferenceDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
           !directory.isEmpty {
            sections.append(
                """
                [工具轻量摘要]
                这里只记录当前分支可见的工具编号与简要说明，以这里为准。需要完整内容时，先调用 load_history_skill，再用工具编号查询。

                \(directory)
                [工具轻量摘要结束]
                """
            )
        }
        if let images = context.earlierImageList, !images.isEmpty {
            sections.append(
                """
                [压缩前的图片]
                下面这些图在压缩掉的那段对话里，现在不在上下文中。要看哪张，用 view_earlier_image 按编号（image_ref）取。

                \(images)
                [压缩前的图片结束]
                """
            )
        }
        // 第 104 条：记忆不放系统提示，放在第一条消息底部；这段对话里一字不改，改了在后面说（见系统提示的记忆规则）。
        if let memory = context.memorySnapshot {
            let text = ToolExecutor.modelFacingMemory(memory)
            sections.append(
                """
                [长期记忆]
                以下是用户长期记忆，这段对话开始（或上次压缩）时的样子。它是 App 提供的持久化上下文，不是用户本轮的新消息：
                <memory>
                \(text.isEmpty ? "暂无长期记忆。" : text)
                </memory>
                [长期记忆结束]
                """
            )
        }
        return sections.joined(separator: "\n\n")
    }

    func transcriptText(for message: ChatMessage) -> String {
        let messageText = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = [messageText].filter { !$0.isEmpty }
        if !message.attachments.isEmpty {
            let attachmentList = message.attachments
                .compactMap { attachment -> String? in
                    if attachment.kind == .image {
                        // 第 154 条：图写成编号和文件名（压缩用的对话文字、retrieve_context 的结果里），PDF 页面图不写。
                        guard !attachment.isPDFDerivedImage,
                              activeImageAttachmentIDs?.contains(attachment.id) != false,
                              let imageRef = referenceLedger.shortID(for: attachment.id, type: .image) else {
                            return nil
                        }
                        return "[图片 \(imageRef)：\(attachment.displayName)]"
                    }
                    return attachment.folderNote
                        ?? attachment.extractedTextSection(maxCharacters: ChatAttachment.maxTranscriptTextFallbackCharacterCount)
                        ?? "[附件: \(attachment.displayName), \(attachment.mimeType), \(attachment.formattedByteCount)]"
                }
                .joined(separator: "\n")
            parts.append(attachmentList)
        }
        return parts.joined(separator: "\n")
    }


    func multimodalText(for message: ChatMessage) -> String {
        let messageText = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = [messageText].filter { !$0.isEmpty }
        let nonImageAttachments = message.attachments.filter { $0.kind != .image }
        if !nonImageAttachments.isEmpty {
            let attachmentList = nonImageAttachments
                .map { attachment in
                    attachment.folderNote
                        ?? attachment.extractedTextSection(maxCharacters: ChatAttachment.maxTranscriptTextFallbackCharacterCount)
                        ?? "[附件: \(attachment.displayName), \(attachment.mimeType), \(attachment.formattedByteCount)]"
                }
                .joined(separator: "\n")
            parts.append(attachmentList)
        }
        return parts.joined(separator: "\n")
    }

    func transcriptLines(for messages: [ChatMessage]) -> String {
        messages
            .filter { $0.role == .user || $0.role == .assistant }
            .map { "\($0.role.rawValue): \(transcriptText(for: $0))" }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }
}

extension ChatSession {
    /// 一条回答里做过的几批工具，按先后从过程行和工具档案拼回来（第 54 条）：重试、恢复时前几批也照样带给模型。
    /// 过程行按轮次分批（第 66 条）；旧记录没记轮次，按 reasoningBoundary 分（同一批的边界相同）。
    /// 档案里没留原样调用的（带图、超长、旧数据），按档案里的参数补一个。
    /// 第 104 条起发给模型的历史也从这里取：以前回答里的各批原样再发，不再改写成文字。
    /// 第 125 条起结果后面的图（`ToolInteractionRecord.resultImage`）也带回去；`includesImages` 为 false（模型看不了图）时不读图。
    func archivedToolRounds(
        for message: ChatMessage,
        includesImages: Bool = true
    ) -> [(boundary: Int?, round: Int?, callIDs: [String], toolRound: ToolRound)] {
        guard let variantID = message.activeAssistantVariantID else { return [] }
        var records = toolInteractions.filter {
            $0.assistantMessageID == message.id && $0.assistantVariantID == variantID
        }
        var groups: [(boundary: Int?, round: Int?, callIDs: [String])] = []
        for segment in message.processSegments where segment.kind == .toolActivity {
            guard let callID = segment.toolCallID else { continue }
            if let last = groups.last, last.boundary == segment.reasoningBoundary, last.round == segment.batchIndex {
                groups[groups.count - 1].callIDs.append(callID)
            } else {
                groups.append((segment.reasoningBoundary, segment.batchIndex, [callID]))
            }
        }
        var previousBoundary = 0
        return groups.compactMap { group in
            var calls: [ToolCall] = []
            var results: [ToolResult] = []
            for callID in group.callIDs {
                guard let index = records.firstIndex(where: { $0.callID == callID }) else { continue }
                let record = records.remove(at: index)
                let call = record.replayCall
                    ?? ToolCall(id: record.callID, name: record.name, argumentsJSON: record.argumentsJSON)
                calls.append(call)
                results.append(ToolResult(toolCallID: call.id, name: record.name, content: record.output,
                                          media: includesImages ? record.resultImage?.payload : nil))
            }
            let boundary = group.boundary ?? previousBoundary
            let throughThisBatch = ReasoningRounds.prefix(of: message.reasoningText, utf16Count: boundary)
            let beforeThisBatch = ReasoningRounds.prefix(of: message.reasoningText, utf16Count: previousBoundary)
            previousBoundary = boundary
            guard !calls.isEmpty else { return nil }
            return (
                group.boundary,
                group.round,
                group.callIDs,
                ToolRound(
                    assistantText: message.processSegments.last(where: {
                        $0.kind == .roundText && $0.reasoningBoundary == group.boundary && $0.batchIndex == group.round
                    })?.text ?? "",
                    assistantReasoningText: throughThisBatch.hasPrefix(beforeThisBatch)
                        ? String(throughThisBatch.dropFirst(beforeThisBatch.count))
                        : "",
                    toolCalls: calls,
                    toolResults: results
                )
            )
        }
    }

}

/// 工具记录的几个小帮手：拆参数（代码 / 其余参数）、数行数、状态文字。压缩后的工具目录和"查询工具记录"用。
/// 第 108 条（10-30）删掉了原来把以前的工具调用改写成〔工具记录〕文字再发的那套（`LightweightToolHistory`，第 54 条）：
/// 第 104 条起以前的工具调用和结果原样再发，那套已经没人用了。
enum ToolRecordText {
    static func lineCount(_ text: String) -> Int {
        text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    static func statusText(_ status: ToolInteractionStatus) -> String {
        switch status {
        case .completed: return "成功"
        case .failed: return "失败"
        case .notExecuted: return "未执行"
        }
    }

    /// 一次调用的参数拆成"代码"（code、html）和其余参数；purpose、user_message 记录里单独写，progress 只给当时用，这里都去掉。
    struct ToolArguments {
        static let codeKeys = ["code", "html"]
        let code: String?
        let parameters: String?

        init(json: String) {
            guard let data = json.data(using: .utf8),
                  var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                // 存档时超长被截断的参数不是完整 JSON：整段当参数。
                let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
                code = nil
                parameters = trimmed.isEmpty ? nil : trimmed
                return
            }
            let codeParts = Self.codeKeys.compactMap { object[$0] as? String }
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            code = codeParts.isEmpty ? nil : codeParts.joined(separator: "\n\n")
            for key in Self.codeKeys + ["purpose", "user_message", ToolDefinition.progressParameterName] {
                object.removeValue(forKey: key)
            }
            guard !object.isEmpty,
                  let encoded = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
                  let text = String(data: encoded, encoding: .utf8) else {
                parameters = nil
                return
            }
            parameters = text
        }
    }
}
