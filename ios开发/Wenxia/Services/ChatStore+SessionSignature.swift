import Foundation

extension ChatStore {
    // MARK: - Persistence signature

    func persistenceSignature(for session: ChatSession) -> Int {
        var hasher = Hasher()
        hasher.combine(session.id)
        hasher.combine(session.persistenceRevision)
        hasher.combine(session.title)
        hasher.combine(session.titleGenerationState.rawValue)
        combineOptional(session.pendingAutomaticTitle, into: &hasher)
        hasher.combine(session.firstResponseCompletedSuccessfully)
        combineOptional(session.favoriteFolderID, into: &hasher)
        combineOptional(session.conversationGroupID, into: &hasher)
        combineOptional(session.responsesContextChain, into: &hasher)
        combineOptionalSettings(session.conversationSettings, into: &hasher)
        hasher.combine(session.attachmentLimitReminderOff)
        combineOptional(session.memorySnapshot, into: &hasher)
        hasher.combine(session.memoryChangeMarks)
        hasher.combine(session.compactionMarks)
        combineOptional(session.subagent, into: &hasher)
        hasher.combine(session.compactState != nil)
        if let compactState = session.compactState {
            combineCompactState(compactState, into: &hasher)
        }
        hasher.combine(session.compactStates.count)
        for state in session.compactStates {
            combineCompactState(state, into: &hasher)
        }
        hasher.combine(session.createdAt)
        combineReferenceLedger(session.referenceLedger, into: &hasher)

        hasher.combine(session.corruptionRecords.count)
        for record in session.corruptionRecords {
            hasher.combine(record.table.rawValue)
            hasher.combine(record.rowKey)
            hasher.combine(record.sortOrder)
            hasher.combine(record.displayIndex)
            hasher.combine(record.reason)
        }

        hasher.combine(session.messages.count)
        for message in session.messages {
            combineMessage(message, into: &hasher)
        }
        hasher.combine(session.toolInteractions.count)
        for interaction in session.toolInteractions {
            combineToolInteraction(interaction, into: &hasher)
        }
        return hasher.finalize()
    }

    private func combineOptional<T: Hashable>(_ value: T?, into hasher: inout Hasher) {
        hasher.combine(value != nil)
        if let value {
            hasher.combine(value)
        }
    }

    private func combineOptionalRaw<T: RawRepresentable>(
        _ value: T?,
        into hasher: inout Hasher
    ) where T.RawValue: Hashable {
        combineOptional(value?.rawValue, into: &hasher)
    }

    private func combineOptionalSettings(
        _ settings: ConversationSettings?,
        into hasher: inout Hasher
    ) {
        guard let settings else {
            hasher.combine(false)
            return
        }
        hasher.combine(true)
        combineOptional(settings.configurationID, into: &hasher)
        hasher.combine(settings.configurationModel)
        hasher.combine(settings.instructions)
        combineOptionalRaw(settings.memoryMode, into: &hasher)
        hasher.combine(settings.streamResponses)
        hasher.combine(settings.nativeWebSearchEnabled)
        hasher.combine(settings.agentModeChosen)
        hasher.combine(settings.nativeWebSearchOptions.searchContextSize)
        hasher.combine(settings.nativeWebSearchOptions.toolChoice)
        hasher.combine(settings.nativeWebSearchOptions.externalWebAccess)
        hasher.combine(settings.temperature)
        hasher.combine(settings.topP)
        hasher.combine(settings.topK)
        hasher.combine(settings.minP)
        hasher.combine(settings.maxTokens)
        hasher.combine(settings.contextWindowTokens)
        hasher.combine(settings.automaticCompactionUsagePercentage)
        hasher.combine(settings.automaticCompactionTokenLimit)
        hasher.combine(settings.frequencyPenalty)
        hasher.combine(settings.presencePenalty)
        hasher.combine(settings.reasoningEffort)
    }

    private func combineCompactState(
        _ state: ConversationCompactState,
        into hasher: inout Hasher
    ) {
        hasher.combine(state.id)
        hasher.combine(state.summary)
        hasher.combine(state.summaryFormatVersion)
        combineUUIDs(state.coveredMessageIDs, into: &hasher)
        hasher.combine(state.coveredUntilMessageID)
        combineUUIDs(state.keptRecentMessageIDs, into: &hasher)
        combineOptional(state.branchFingerprint, into: &hasher)
        combineOptionalUUIDs(state.visibleToolInteractionIDs, into: &hasher)
        combineOptionalUUIDs(state.visibleImageAttachmentIDs, into: &hasher)
        hasher.combine(state.createdAt)
        hasher.combine(state.updatedAt)
        hasher.combine(state.summaryModel)
        hasher.combine(state.summaryProviderName)
        hasher.combine(state.sourceProtocolMode.rawValue)
        hasher.combine(state.estimatedTokensBefore)
        hasher.combine(state.estimatedTokensAfter)
        hasher.combine(state.sourceMessageCount)
        hasher.combine(state.compactionReason.rawValue)
        combineOptional(state.previousResponseIDBeforeCompaction, into: &hasher)
        hasher.combine(state.invalidatedPreviousResponseID)
        combineOptional(state.lastFailureReason, into: &hasher)
    }

    private func combineReferenceLedger(
        _ ledger: SessionReferenceLedger,
        into hasher: inout Hasher
    ) {
        hasher.combine(ledger.nextImageNumber)
        hasher.combine(ledger.nextToolNumber)
        hasher.combine(ledger.nextSequence)
        hasher.combine(ledger.entries.count)
        for entry in ledger.entries {
            hasher.combine(entry.shortID)
            hasher.combine(entry.type.rawValue)
            hasher.combine(entry.targetUUID)
            hasher.combine(entry.sequence)
            combineOptional(entry.messageID, into: &hasher)
            combineOptional(entry.branchFingerprint, into: &hasher)
            hasher.combine(entry.createdAt)
        }
    }

    private func combineUUIDs(_ values: [UUID], into hasher: inout Hasher) {
        hasher.combine(values.count)
        for value in values {
            hasher.combine(value)
        }
    }

    private func combineOptionalUUIDs(_ values: [UUID]?, into hasher: inout Hasher) {
        hasher.combine(values != nil)
        if let values {
            combineUUIDs(values, into: &hasher)
        }
    }

    private func combineAttachment(_ attachment: ChatAttachment, into hasher: inout Hasher) {
        hasher.combine(attachment.id)
        hasher.combine(attachment.kind.rawValue)
        hasher.combine(attachment.filename)
        hasher.combine(attachment.mimeType)
        hasher.combine(attachment.byteCount)
        hasher.combine(attachment.isMissing)
        hasher.combine(attachment.contentDigest)
        combineOptional(attachment.representationNotes, into: &hasher)
        hasher.combine(attachment.localPDFMarkdownPages != nil)
        if let pages = attachment.localPDFMarkdownPages {
            hasher.combine(pages.count)
            for page in pages {
                hasher.combine(page)
            }
        }
    }

    private func combineProcessSegment(
        _ segment: AssistantProcessSegment,
        into hasher: inout Hasher
    ) {
        hasher.combine(segment.id)
        hasher.combine(segment.kind.rawValue)
        hasher.combine(segment.text)
        combineOptional(segment.toolCallID, into: &hasher)
        combineOptional(segment.toolName, into: &hasher)
        combineOptionalRaw(segment.status, into: &hasher)
        hasher.combine(segment.createdAt)
        combineOptional(segment.completedAt, into: &hasher)
    }

    private func combineAssistantVariant(
        _ variant: AssistantMessageVariant,
        into hasher: inout Hasher
    ) {
        hasher.combine(variant.id)
        hasher.combine(variant.text)
        hasher.combine(variant.reasoningText)
        hasher.combine(variant.createdAt)
        combineOptional(variant.errorDescription, into: &hasher)
        combineOptional(variant.errorDetails, into: &hasher)
        combineOptional(variant.imageURL, into: &hasher)
        hasher.combine(variant.imageDataURLDigest)
        hasher.combine(variant.isImageDataMissing)
        combineOptional(variant.completedAt, into: &hasher)
        combineOptional(variant.tokenCount, into: &hasher)
        combineOptional(variant.inputTokenCount, into: &hasher)
        combineOptional(variant.outputTokenCount, into: &hasher)
        combineOptional(variant.contextTokenCount, into: &hasher)
        hasher.combine(variant.toolUserMessages.count)
        for value in variant.toolUserMessages {
            hasher.combine(value)
        }
        hasher.combine(variant.processSegments.count)
        for segment in variant.processSegments {
            combineProcessSegment(segment, into: &hasher)
        }
        hasher.combine(variant.continuationMessages.count)
        for message in variant.continuationMessages {
            combineMessage(message, into: &hasher)
        }
    }

    private func combineUserVariant(
        _ variant: UserMessageVariant,
        into hasher: inout Hasher
    ) {
        hasher.combine(variant.id)
        hasher.combine(variant.text)
        hasher.combine(variant.createdAt)
        hasher.combine(variant.attachments.count)
        for attachment in variant.attachments {
            combineAttachment(attachment, into: &hasher)
        }
        hasher.combine(variant.continuationMessages.count)
        for message in variant.continuationMessages {
            combineMessage(message, into: &hasher)
        }
    }

    private func combineMessage(_ message: ChatMessage, into hasher: inout Hasher) {
        hasher.combine(message.id)
        hasher.combine(message.role.rawValue)
        hasher.combine(message.text)
        hasher.combine(message.reasoningText)
        hasher.combine(message.createdAt)
        hasher.combine(message.isStreaming)
        combineOptional(message.errorDescription, into: &hasher)
        combineOptional(message.errorDetails, into: &hasher)
        combineOptional(message.imageURL, into: &hasher)
        hasher.combine(message.imageDataURLDigest)
        hasher.combine(message.isImageDataMissing)
        combineOptional(message.completedAt, into: &hasher)
        combineOptional(message.tokenCount, into: &hasher)
        combineOptional(message.inputTokenCount, into: &hasher)
        combineOptional(message.outputTokenCount, into: &hasher)
        combineOptional(message.contextTokenCount, into: &hasher)
        hasher.combine(message.attachments.count)
        for attachment in message.attachments {
            combineAttachment(attachment, into: &hasher)
        }
        hasher.combine(message.assistantVariants.count)
        for variant in message.assistantVariants {
            combineAssistantVariant(variant, into: &hasher)
        }
        hasher.combine(message.activeAssistantVariantIndex)
        hasher.combine(message.userVariants.count)
        for variant in message.userVariants {
            combineUserVariant(variant, into: &hasher)
        }
        hasher.combine(message.activeUserVariantIndex)
        hasher.combine(message.streamRevision)
        hasher.combine(message.toolUserMessages.count)
        for value in message.toolUserMessages {
            hasher.combine(value)
        }
        hasher.combine(message.processSegments.count)
        for segment in message.processSegments {
            combineProcessSegment(segment, into: &hasher)
        }
    }

    private func combineToolInteraction(
        _ interaction: ToolInteractionRecord,
        into hasher: inout Hasher
    ) {
        hasher.combine(interaction.id)
        combineOptional(interaction.userMessageID, into: &hasher)
        combineOptional(interaction.assistantMessageID, into: &hasher)
        combineOptional(interaction.assistantVariantID, into: &hasher)
        combineOptional(interaction.branchAnchorMessageID, into: &hasher)
        combineOptional(interaction.branchFingerprint, into: &hasher)
        hasher.combine(interaction.callID)
        hasher.combine(interaction.name)
        hasher.combine(interaction.purpose)
        hasher.combine(interaction.userMessage)
        hasher.combine(interaction.argumentsJSON)
        hasher.combine(interaction.argumentsPreview)
        hasher.combine(interaction.output)
        hasher.combine(interaction.outputPreview)
        combineOptional(interaction.appSummary, into: &hasher)
        hasher.combine(interaction.status.rawValue)
        hasher.combine(interaction.createdAt)
        combineOptional(interaction.completedAt, into: &hasher)
        combineOptional(interaction.fullOutputID, into: &hasher)
        combineOptional(interaction.fullOutputCharacters, into: &hasher)
        // 第 125 条：结果后面那张图。
        hasher.combine(interaction.resultImage != nil)
        if let image = interaction.resultImage {
            combineAttachment(image.image, into: &hasher)
            hasher.combine(image.imageRef)
            combineOptional(image.source, into: &hasher)
        }
    }

}
