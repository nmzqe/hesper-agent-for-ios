// 对话存盘、和数据库对账（第 207 条第二轮从 ChatStore.swift 原样搬来）。

import Foundation
import ImageIO
import OSLog
import UIKit
import UniformTypeIdentifiers

extension ChatStore {
    // MARK: - Session persistence and reconciliation

    func persistSession(id: UUID) -> Bool {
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

    /// 第 297 条（11-29 用户："这个 思考强度 从自动改成强制 总是会卡一下""会先回去一下 然后才变成正确的"）：
    /// 对话设置里改的只是选中这一个对话（换模型、档位、开关），只存它，还是当场存（点完马上关 App 也不丢）。
    /// 原来调 `persistConversations()`：对每个没变的对话都把全部消息算一遍校验值（手机上近百个对话、近 20 MB），
    /// 点一下要等它算完界面才重画。这个对话还没落过盘（数据库里没有它）时连顺序表一起写（第 342 条起也不再整个存一遍）。
    @discardableResult
    func persistChangedSession(id: UUID) -> Bool {
        guard persistedSessionUpdatedAt[id] != nil else {
            return persistSessions(ids: [id])
        }
        return persistSession(id: id)
    }

    func persistSessionAsync(id: UUID) async -> Bool {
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
    func scheduleOrdinarySessionSave(id: UUID) {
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

    func reconcilePersistedSessionIfNeeded(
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

    func mergePersistedToolState(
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

    func mergePersistedToolInteractions(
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

    func mergeStorageDegradation(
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

    func markPersistedSessionIfCurrent(_ savedSession: ChatSession) {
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

    func isSessionDurable(_ id: UUID?) -> Bool {
        guard let id else { return true }
        guard let session = sessions.first(where: { $0.id == id }) else {
            return false
        }
        return persistedSessionUpdatedAt[id] == session.updatedAt
            && persistedSessionSignatures[id] == persistenceSignature(for: session)
    }

    /// 全部存一遍：所有对话（每个都算一遍校验值，近百个对话一次 0.1～1 秒）+ 设置那几份。
    /// 第 330 条：只改了设置的用 `persistAppSettings()`，只改了某几个对话的用 `persistSessions(ids:)`。
    @discardableResult
    func persist() -> Bool {
        guard canPersistConversationState else { return false }
        let conversationsSucceeded = persistConversations()
        return persistAppSettings() && conversationsSucceeded
    }

    /// 第 330 条（12-14 用户："不是为啥所有对话存一遍 这都哪来的规定"）：只改了设置（主题、权限、模板、模型配置、SSH……）
    /// 就只存这几份，和 `persist()` 比只少了"存所有对话"那一步（不再给每个对话算校验值）。
    @discardableResult
    func persistAppSettings() -> Bool {
        guard canPersistConversationState else { return false }
        persistence.saveFavoriteFolders(storedFavoriteFolders)
        persistence.saveSettings(settings)
        let selectedSessionSucceeded = isSessionDurable(selectedSessionID)
            && persistence.saveSelectedSessionID(selectedSessionID)
        persistence.saveParameterSupport(parameterSupport)
        return selectedSessionSucceeded
    }

    /// 第 342 条（12-14 用户："你看看这个整个存一遍 尽可能不需要的都去掉"）：只改了收藏夹 / 分组清单（新建、改名、删、展开收起）
    /// 只存这一份。没读好库之前不写（和 `persist()` 同一道门）。
    func persistFolders() {
        guard canPersistConversationState else { return }
        persistence.saveFavoriteFolders(storedFavoriteFolders)
    }

    /// 第 330 条：只存这几个对话（新建的、改了的），别的对话不碰；有新落盘的就把顺序表也写上
    /// （顺序和 `persistConversations` 一样：按 `sessions` 的顺序、落过盘的）。
    @discardableResult
    func persistSessions(ids: [UUID]) -> Bool {
        guard canPersistConversationState else { return false }
        var succeeded = true
        for id in ids where !persistSession(id: id) {
            succeeded = false
        }
        let ordered = sessions.map(\.id).filter { persistedSessionUpdatedAt[$0] != nil }
        if ordered != persistedSessionOrder {
            if persistence.saveSessionOrder(orderedSessionIDs: ordered, deletedSessionIDs: []).succeeded {
                persistedSessionOrder = ordered
            } else {
                succeeded = false
            }
        }
        return succeeded
    }

    @discardableResult
    func persistConversations() -> Bool {
        guard canPersistConversationState else { return false }
        #if DEBUG
        regressionFullSaveCount += 1
        #endif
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

}
