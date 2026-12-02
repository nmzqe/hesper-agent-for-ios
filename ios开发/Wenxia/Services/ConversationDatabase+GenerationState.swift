import Foundation
import SQLite3

extension ConversationDatabase {
    private func generationExistsLocked(_ id: UUID, database: OpaquePointer) -> Bool {
        let sql = "SELECT 1 FROM generations WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        _ = bindText(statement, index: 1, value: id.uuidString)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    func generationStateLocked(
        generationID: UUID,
        database: OpaquePointer
    ) -> GenerationState? {
        let sql = "SELECT session_id, status FROM generations WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: generationID.uuidString),
              sqlite3_step(statement) == SQLITE_ROW,
              let sessionValue = text(from: statement, column: 0),
              let sessionID = UUID(uuidString: sessionValue),
              let status = text(from: statement, column: 1) else {
            return nil
        }
        return GenerationState(sessionID: sessionID, status: status)
    }

    func generationExistsAndWritableLocked(_ id: UUID, database: OpaquePointer) -> Bool {
        let sql = "SELECT status FROM generations WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        _ = bindText(statement, index: 1, value: id.uuidString)
        guard sqlite3_step(statement) == SQLITE_ROW else { return false }
        let status = text(from: statement, column: 0) ?? ""
        return status == GenerationStatus.pending || status == GenerationStatus.generating
    }

    func hasUnfinishedToolCallsLocked(
        generationID: UUID,
        database: OpaquePointer
    ) -> Bool {
        let sql = """
            SELECT 1 FROM tool_calls
            WHERE generation_id = ? AND status IN (?, ?)
            LIMIT 1;
            """
        guard let statement = prepare(sql, database: database) else { return true }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: generationID.uuidString),
              bindText(statement, index: 2, value: ToolCallStatus.planned),
              bindText(statement, index: 3, value: ToolCallStatus.running) else {
            return true
        }
        let result = sqlite3_step(statement)
        return result != SQLITE_DONE
    }

    func generationBranchFingerprintLocked(
        _ id: UUID,
        database: OpaquePointer
    ) -> String? {
        let sql = "SELECT branch_fingerprint FROM generations WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        _ = bindText(statement, index: 1, value: id.uuidString)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return text(from: statement, column: 0)
    }

    @discardableResult
    func updateGenerationStatusLocked(
        generationID: String,
        status: String,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        let sql = "UPDATE generations SET status = ?, updated_at = ? WHERE id = ?;"
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: status),
              bindDouble(statement, index: 2, value: now),
              bindText(statement, index: 3, value: generationID),
              sqlite3_step(statement) == SQLITE_DONE else {
            return false
        }
        return sqlite3_changes(database) > 0
    }

    struct GenerationLease {
        let sessionID: UUID
        let assistantID: UUID
        let branchFingerprint: String?
        let variantID: UUID?
        let status: String
    }

    /// 第 249 条①：完整核对通过时的租约和对话版本号、整份指纹；下次一样就不用再读整个对话。
    struct VerifiedGenerationLease: Equatable {
        let sessionID: UUID
        let assistantID: UUID
        let branchFingerprint: String?
        let variantID: UUID?
        let status: String
        let revision: Int64
        let snapshotDigest: String

        init(lease: GenerationLease, version: StoredSessionVersion) {
            sessionID = lease.sessionID
            assistantID = lease.assistantID
            branchFingerprint = lease.branchFingerprint
            variantID = lease.variantID
            status = lease.status
            revision = version.revision
            snapshotDigest = version.snapshotDigest
        }
    }

    func generationLeaseLocked(
        _ id: UUID,
        database: OpaquePointer
    ) -> GenerationLease? {
        let sql = """
            SELECT session_id, assistant_message_id, branch_fingerprint, variant_id, status
            FROM generations WHERE id = ? LIMIT 1;
            """
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: id.uuidString),
              sqlite3_step(statement) == SQLITE_ROW,
              let sessionValue = text(from: statement, column: 0),
              let assistantValue = text(from: statement, column: 1),
              let sessionID = UUID(uuidString: sessionValue),
              let assistantID = UUID(uuidString: assistantValue) else {
            return nil
        }
        return GenerationLease(
            sessionID: sessionID,
            assistantID: assistantID,
            branchFingerprint: text(from: statement, column: 2),
            variantID: text(from: statement, column: 3).flatMap(UUID.init(uuidString:)),
            status: text(from: statement, column: 4) ?? ""
        )
    }

    func generationLeaseMatchesSessionLocked(
        _ id: UUID,
        session: ChatSession,
        database: OpaquePointer
    ) -> Bool {
        guard let lease = generationLeaseLocked(id, database: database),
              lease.sessionID == session.id,
              let message = session.messages.first(where: { $0.id == lease.assistantID }),
              message.role == .assistant,
              lease.variantID == message.activeAssistantVariantID else {
            return false
        }
        return lease.branchFingerprint
            == stableGenerationBranchFingerprint(session: session, assistantID: lease.assistantID)
    }

    /// 出字时每 3 秒存新字前的核对：这次生成还归这条消息、这个分支。
    /// 第 249 条①（11-24 用户定："可以 这样你先改"）：以前每次都把整个对话读出来核对，对话越长越慢（长对话里每次约 28 ms）。
    /// 现在完整核对通过一次后记下租约和对话的版本号、整份指纹（`sessions.revision`、`snapshot_digest`）；
    /// 下次只查这两个值，和记下的一样就说明对话没被动过，直接算通过。改消息、切分支、换版本、工具记录变了、
    /// 别处写过对话都会让版本号和指纹变，就照旧完整核对；对话删了查不到版本，也照旧完整核对（读不到，不通过）。
    func generationLeaseMatchesStoredSessionLocked(
        _ id: UUID,
        database: OpaquePointer
    ) -> Bool {
        guard let lease = generationLeaseLocked(id, database: database) else {
            verifiedGenerationLeases[id] = nil
            return false
        }
        let verified = storedSessionVersionLocked(lease.sessionID, database: database)
            .map { VerifiedGenerationLease(lease: lease, version: $0) }
        if let verified, verifiedGenerationLeases[id] == verified {
            #if DEBUG
            // 开发版测试里（影子实验打开时）照旧完整核对一遍对拍：新做法说通过、完整核对不通过就记一次不一致。
            if PersistenceShadow.isEnabled {
                let started = DispatchTime.now().uptimeNanoseconds
                let full = loadSessionLocked(id: lease.sessionID, database: database).map {
                    generationLeaseMatchesSessionLocked(id, session: $0, database: database)
                } ?? false
                PersistenceShadow.record("leaseCheck", fastHit: true, mismatch: !full,
                                         oldNanos: DispatchTime.now().uptimeNanoseconds - started,
                                         detail: "版本没变、新做法判通过，完整核对不通过")
            }
            #endif
            return true
        }
        #if DEBUG
        let started = DispatchTime.now().uptimeNanoseconds
        #endif
        let matched = loadSessionLocked(id: lease.sessionID, database: database).map {
            generationLeaseMatchesSessionLocked(id, session: $0, database: database)
        } ?? false
        #if DEBUG
        if PersistenceShadow.isEnabled {
            PersistenceShadow.record("leaseCheck", fastHit: false, mismatch: false,
                                     oldNanos: DispatchTime.now().uptimeNanoseconds - started)
        }
        #endif
        if matched, let verified {
            // 生成结束不会专门来删；攒多了（同时在出字的不会超过几个）整个清掉，下次各自完整核对一遍就又记上。
            if verifiedGenerationLeases.count >= 32 { verifiedGenerationLeases.removeAll() }
            verifiedGenerationLeases[id] = verified
        } else {
            verifiedGenerationLeases[id] = nil
        }
        return matched
    }

    func stableGenerationBranchFingerprint(
        session: ChatSession,
        assistantID: UUID
    ) -> String? {
        guard let index = session.messages.firstIndex(where: { $0.id == assistantID }) else {
            return nil
        }
        guard index > 0 else {
            return "v1:root"
        }
        return session.toolInteractionBranchFingerprint(
            through: session.messages[index - 1].id
        )
    }
}

#if DEBUG
/// 第 249 条实验（2026-11-23 用户："这样你都实验一下"、"奇奇怪怪的场景……反正你都试试吧"）：
/// 存库提速的几个新做法先"影子"跑——旧做法照常算、照常用；新做法同时算一遍，只拿来和旧的对拍、计时，不影响结果。
/// 默认关，只有回归测试打开（`setEnabled(true)`）。各项：
/// - `leaseCheck`：①出字存新字前的核对（11-24 起正式用新做法：版本没变就不读整个对话；这里照旧完整核对一遍对拍）；
/// - `readBackSave` / `readBackTool` / `readBackBegin` / `readBackFinish` / `readBackOther`：②存完读回（11-24 起正式用
///   刚写进库的那份；这里照旧整段读一遍对拍，`fastHits` 是用上记下那份的次数）；
/// - `messageEncode` / `toolEncode`：③没变的消息、工具记录沿用上次的编码指纹（11-24 起正式用新做法，这里照旧编码一遍对拍）；
/// - `context.*`：④拼请求（11-24 起正式：长回答不再整段比占位句、目录行按记录记住；这里照旧算一遍对拍）。
/// `mismatches` 不是 0 就说明新做法在那种情况下和旧的不一样；`samples` 留前 20 条说明。
final class PersistenceShadow: @unchecked Sendable {
    struct Item: Codable, Sendable {
        var checks = 0
        var fastHits = 0
        var mismatches = 0
        var oldMS = 0.0
        var newMS = 0.0
        var samples: [String] = []
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var on = false
    nonisolated(unsafe) private static var items: [String: Item] = [:]

    nonisolated(unsafe) private static var label = ""

    static var isEnabled: Bool { lock.withLock { on } }

    /// 现在在跑哪个测试块：记进不一致的说明里，好定位。
    static func setLabel(_ value: String) { lock.withLock { label = value } }

    /// 打开时清空计数。
    static func setEnabled(_ value: Bool) {
        lock.withLock {
            on = value
            if value { items = [:] }
        }
    }

    static func record(_ name: String, fastHit: Bool, mismatch: Bool, oldNanos: UInt64 = 0, newNanos: UInt64 = 0,
                       detail: @autoclosure () -> String = "") {
        let text = mismatch ? detail() : ""
        lock.withLock {
            var item = items[name] ?? Item()
            item.checks += 1
            if fastHit { item.fastHits += 1 }
            item.oldMS += Double(oldNanos) / 1_000_000
            item.newMS += Double(newNanos) / 1_000_000
            if mismatch {
                item.mismatches += 1
                if item.samples.count < 20 { item.samples.append(label.isEmpty ? text : "[\(label)] " + text) }
            }
            items[name] = item
        }
    }

    static func snapshot() -> [String: Item] { lock.withLock { items } }

    /// 两个值逐字段（Mirror）比，列出不一样的字段名；长的只给长度。引用类型的字段（附件内容）打印出来一样，另行说明。
    static func fieldDifferences<T>(_ a: T, _ b: T) -> [String] {
        var names: [String] = []
        for (x, y) in zip(Mirror(reflecting: a).children, Mirror(reflecting: b).children) {
            let p = String(describing: x.value), q = String(describing: y.value)
            guard p != q else { continue }
            names.append(p.count > 40 || q.count > 40
                         ? "\(x.label ?? "?") \(p.count)/\(q.count)字" : "\(x.label ?? "?") \(p)≠\(q)")
        }
        return names
    }

    /// 版本里嵌着的消息哪里不一样（第一处）。
    static func nestedDifference(_ a: [ChatMessage], _ b: [ChatMessage]) -> String? {
        if a.count != b.count { return "嵌着的消息条数 \(a.count)≠\(b.count)" }
        guard let (x, y) = zip(a, b).first(where: { $0 != $1 }) else { return nil }
        var names = fieldDifferences(x, y)
        if x.statusText != y.statusText { names.append("状态字 \(x.statusText.count)/\(y.statusText.count)字") }
        if x.attachments != y.attachments { names.append("附件") }
        return "嵌着的 \(x.role.rawValue) 消息（" + names.joined(separator: "，") + "）"
    }

    /// 两份对话哪里不一样，给不一致的说明用（只在不一致时算）。
    static func difference(_ lhs: ChatSession, _ rhs: ChatSession) -> String {
        var parts: [String] = []
        if lhs.updatedAt != rhs.updatedAt { parts.append("时间 \(lhs.updatedAt.timeIntervalSince1970)≠\(rhs.updatedAt.timeIntervalSince1970)") }
        if lhs.persistenceRevision != rhs.persistenceRevision { parts.append("版本 \(lhs.persistenceRevision)≠\(rhs.persistenceRevision)") }
        if lhs.title != rhs.title { parts.append("标题") }
        if lhs.messages.count != rhs.messages.count { parts.append("消息数 \(lhs.messages.count)≠\(rhs.messages.count)") }
        if lhs.toolInteractions != rhs.toolInteractions {
            // 第一条不一样的工具记录差在哪几个字段（长的只给长度）：合并只用状态、摘要、完成时间，要分清。
            var names: [String] = []
            if let (a, b) = zip(lhs.toolInteractions, rhs.toolInteractions).first(where: { $0 != $1 }) {
                names = fieldDifferences(a, b)
                if let x = a.resultImage?.image, let y = b.resultImage?.image, x != y {
                    names.append("结果图（" + (fieldDifferences(x, y)
                        + (x.content.isEmpty != y.content.isEmpty ? ["内容空不空 \(x.content.isEmpty)≠\(y.content.isEmpty)"] : []))
                        .joined(separator: "，") + "）")
                }
            }
            parts.append("工具记录 \(lhs.toolInteractions.count)/\(rhs.toolInteractions.count)（" + names.joined(separator: "，") + "）")
        }
        if lhs.corruptionRecords.count != rhs.corruptionRecords.count { parts.append("坏行记录") }
        for (left, right) in zip(lhs.messages, rhs.messages) where left != right {
            var fields: [String] = []
            if left.id != right.id { fields.append("id") }
            if left.text != right.text { fields.append("正文") }
            if left.reasoningText != right.reasoningText { fields.append("思考") }
            if left.attachments != right.attachments {
                // 哪几项不一样（字段名；长文字只给长度），好查是不是"附件丢了"的标记。
                var names: [String] = []
                if left.attachments.count != right.attachments.count {
                    names.append("个数 \(left.attachments.count)≠\(right.attachments.count)")
                }
                for (a, b) in zip(left.attachments, right.attachments) where a != b {
                    names += fieldDifferences(a, b)
                    if a.content.isEmpty != b.content.isEmpty { names.append("内容空不空 \(a.content.isEmpty)≠\(b.content.isEmpty)") }
                }
                fields.append("附件（" + names.joined(separator: "，") + "）")
            }
            if left.assistantVariants != right.assistantVariants { fields.append("分支") }
            if left.processSegments != right.processSegments { fields.append("过程段") }
            if left.isStreaming != right.isStreaming { fields.append("流式标记") }
            if left.streamRevision != right.streamRevision { fields.append("流式版本") }
            if left.statusText != right.statusText { fields.append("状态字") }
            if left.imageDataURL != right.imageDataURL || left.isImageDataMissing != right.isImageDataMissing { fields.append("图") }
            if left.userVariants != right.userVariants,
               let (a, b) = zip(left.userVariants, right.userVariants).first(where: { $0 != $1 }) {
                fields.append("问题版本（" + ([nestedDifference(a.continuationMessages, b.continuationMessages)].compactMap { $0 }
                    + (a.attachments != b.attachments ? ["附件"] : []) + (a.text != b.text ? ["文字"] : [])).joined(separator: "，") + "）")
            }
            if left.assistantVariants != right.assistantVariants,
               let (a, b) = zip(left.assistantVariants, right.assistantVariants).first(where: { $0 != $1 }),
               let nested = nestedDifference(a.continuationMessages, b.continuationMessages) {
                fields.append("回答版本里" + nested)
            }
            if fields.isEmpty { fields.append("其他字段（" + fieldDifferences(left, right).joined(separator: "，") + "）") }
            parts.append("消息 \(left.role.rawValue) " + fields.joined(separator: "、"))
            break
        }
        if parts.isEmpty, lhs != rhs { parts.append("对话其他字段") }
        return parts.joined(separator: "；")
    }
}
#endif
