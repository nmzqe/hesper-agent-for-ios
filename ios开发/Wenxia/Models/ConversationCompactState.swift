import Foundation

enum CompactionReason: String, Codable, Sendable {
    case manual
    case proactive
    case reactive
}

struct ConversationCompactState: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var summary: String
    var summaryFormatVersion: Int
    var coveredMessageIDs: [UUID]
    var coveredUntilMessageID: UUID
    var keptRecentMessageIDs: [UUID]
    var branchFingerprint: String?
    var visibleToolInteractionIDs: [UUID]?
    var visibleImageAttachmentIDs: [UUID]?
    var createdAt: Date
    var updatedAt: Date
    var summaryModel: String
    var summaryProviderName: String
    var sourceProtocolMode: APIProtocolMode
    var estimatedTokensBefore: Int
    var estimatedTokensAfter: Int
    var sourceMessageCount: Int
    var compactionReason: CompactionReason
    var previousResponseIDBeforeCompaction: String?
    var invalidatedPreviousResponseID: Bool
    var lastFailureReason: String?
    /// 压完以后这个对话用了多少 token（第 55 条）：固定部分 + 摘要 + 工具目录 + 原样留着的那几轮（第 206 条起两次真实数相减，
    /// 见 `CompactionEngine.compact`），挂在压缩时最后一条有真实数的回答（`contextAnchorMessageID`）上。
    /// 下一次回答回来有了新的真实数就不用它了。没有真实数可依的为空。
    var contextTokensAfter: Int?
    var contextAnchorMessageID: UUID?

    init(
        id: UUID = UUID(),
        summary: String,
        summaryFormatVersion: Int = 2,
        coveredMessageIDs: [UUID],
        coveredUntilMessageID: UUID,
        keptRecentMessageIDs: [UUID],
        branchFingerprint: String? = nil,
        visibleToolInteractionIDs: [UUID]? = nil,
        visibleImageAttachmentIDs: [UUID]? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        summaryModel: String,
        summaryProviderName: String,
        sourceProtocolMode: APIProtocolMode,
        estimatedTokensBefore: Int,
        estimatedTokensAfter: Int,
        sourceMessageCount: Int,
        compactionReason: CompactionReason,
        previousResponseIDBeforeCompaction: String?,
        invalidatedPreviousResponseID: Bool,
        lastFailureReason: String? = nil,
        contextTokensAfter: Int? = nil,
        contextAnchorMessageID: UUID? = nil
    ) {
        self.id = id
        self.summary = summary
        self.summaryFormatVersion = summaryFormatVersion
        self.coveredMessageIDs = coveredMessageIDs
        self.coveredUntilMessageID = coveredUntilMessageID
        self.keptRecentMessageIDs = keptRecentMessageIDs
        self.branchFingerprint = branchFingerprint
        self.visibleToolInteractionIDs = visibleToolInteractionIDs
        self.visibleImageAttachmentIDs = visibleImageAttachmentIDs
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.summaryModel = summaryModel
        self.summaryProviderName = summaryProviderName
        self.sourceProtocolMode = sourceProtocolMode
        self.estimatedTokensBefore = estimatedTokensBefore
        self.estimatedTokensAfter = estimatedTokensAfter
        self.sourceMessageCount = sourceMessageCount
        self.compactionReason = compactionReason
        self.previousResponseIDBeforeCompaction = previousResponseIDBeforeCompaction
        self.invalidatedPreviousResponseID = invalidatedPreviousResponseID
        self.lastFailureReason = lastFailureReason
        self.contextTokensAfter = contextTokensAfter
        self.contextAnchorMessageID = contextAnchorMessageID
    }
}
