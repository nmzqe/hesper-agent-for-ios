import CryptoKit
import CoreFoundation
import Foundation
import NaturalLanguage
import PDFKit
import UniformTypeIdentifiers
import zlib

enum ChatRole: String, Codable, Sendable {
    case user
    case assistant
    case system
}

enum ChatAttachmentKind: String, Codable, Sendable {
    case image
    case file
}

enum AssistantProcessSegmentKind: String, Codable, Sendable {
    case explanation
    case toolActivity
    /// 某一轮以调用工具结束时，模型在工具之前说的话（2026-10-03）。单独存下来放在那批工具上面，
    /// 否则下一轮一开始正文就被清空，这句话再也看不到。
    case roundText
    /// 第 109 条：回答里自动压缩上下文那一行（"正在压缩对话…" → "上下文已压缩"，第 206 条前是"已压缩"），放在压缩那一刻的位置；回答折叠时也不收。
    case compaction
}

enum AssistantProcessStatus: String, Codable, Sendable {
    case running
    case completed
    case failed
    case cancelled
    case notExecuted
}

struct AssistantProcessSegment: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var kind: AssistantProcessSegmentKind
    var text: String
    var toolCallID: String?
    var toolName: String?
    var status: AssistantProcessStatus?
    var createdAt: Date
    var completedAt: Date?
    /// 这一段出现时，整条回答的思考已经写到第几个字（UTF-16）。
    /// 显示时按它把思考切成一轮一轮，放回各自工具的上面；旧记录没有这个值，思考仍整块放在最上面。
    var reasoningBoundary: Int?
    /// AI 问你问题（ask_user）做完时存下每道题和你的回答，回答里显示成一张问答卡片（第 63 条，第 71 条起一问一答）。别的工具、旧记录是 nil。
    var askedQuestions: [AskedQuestion]?
    /// 写文件（write_file、process_files）做完时存下写出了哪些文件（第 81 条），回答里挂文件卡片。
    /// 自己对话的只是文件名，别的对话的是"文件夹编号/文件名"。别的工具、旧记录是 nil。
    var writtenFiles: [String]?
    /// 这一段是这条回答第几轮请求写的（从 1 数，第 66 条）。每一轮下面的重试、版本切换按它分；
    /// 不想调工具的模型每轮都没有思考，`reasoningBoundary` 分不开，靠它分。旧记录是 nil，照旧整条回答翻版本。
    var batchIndex: Int?

    init(
        id: UUID = UUID(),
        kind: AssistantProcessSegmentKind,
        text: String,
        toolCallID: String? = nil,
        toolName: String? = nil,
        status: AssistantProcessStatus? = nil,
        createdAt: Date = Date(),
        completedAt: Date? = nil,
        reasoningBoundary: Int? = nil,
        askedQuestions: [AskedQuestion]? = nil,
        writtenFiles: [String]? = nil,
        batchIndex: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.status = status
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.reasoningBoundary = reasoningBoundary
        self.askedQuestions = askedQuestions
        self.writtenFiles = writtenFiles
        self.batchIndex = batchIndex
    }

    var copyText: String {
        switch kind {
        case .toolActivity: return "[\(text)]"
        case .compaction: return ""
        case .explanation, .roundText: return text
        }
    }

    /// 问答卡片顶上阅读记号的 id。由这一段的 id 固定变出来，和思考框的键（某一段自己的 id）不撞；不是问答的那一段是 nil。
    /// （第 71 条起卡片不再开合，原来开合也记在这个键上。）
    var askCardKey: UUID? {
        guard kind == .toolActivity, toolName == ToolDefinition.askUser.name else { return nil }
        var value = id.uuid
        value.1 ^= 0x69
        value.14 ^= 0x69
        return UUID(uuid: value)
    }
}

/// AI 问你的一道题和你的回答（第 63 条）。
struct AskedQuestion: Codable, Equatable, Sendable {
    var question: String
    /// 你选的和"其他"里写的话，用"、"连起来（第 71 条起自己写的不加引号）；没回答是 nil。
    var answer: String?

    /// 没回答时卡片上"答"那一行写的（第 71 条，10-31 用户："没回复就直接空着 显示未回复"）。
    static let unanswered = "未回复"
}

/// 把一条回答的思考按工具分轮切开（见 `AssistantProcessSegment.reasoningBoundary`）。
/// 只影响显示：完整的思考仍是 `ChatMessage.reasoningText`，复制和发给模型的上下文不变。
enum ReasoningRounds {
    struct Round: Equatable {
        /// 这一组第一段的 ID，作为这一轮思考框的身份（展开状态、阅读锚点）。
        let key: UUID
        /// 这批工具上面那一轮的思考。
        let reasoning: String
        var segments: [AssistantProcessSegment]

        /// 这一轮是第几轮请求（第 66 条）；旧记录是 nil。
        var batchIndex: Int? { segments.first(where: { $0.batchIndex != nil })?.batchIndex }
    }

    struct Layout: Equatable {
        let rounds: [Round]
        /// 最后一批工具之后（回答正文那一轮）的思考。
        let finalReasoning: String
        /// 最后一轮思考框的身份：每多一批工具就换一个，新一轮从头播放。
        /// 由最后一组的身份变换得到，和那一组上面的思考框不重复（阅读锚点要求各不相同）。
        let finalKey: UUID
        /// 最后一轮思考在整段思考里从第几个 UTF-16 开始。点停止时按屏幕上出到的字截思考要用（2026-10-12，第 39 条）。
        let finalStart: Int
    }

    /// 没有任何分轮记号（老记录、没调工具）时返回 nil，照旧整块放在最上面。
    static func layout(reasoning: String, segments: [AssistantProcessSegment]) -> Layout? {
        guard segments.contains(where: { $0.reasoningBoundary != nil }) else { return nil }
        let total = reasoning.utf16.count
        var rounds: [Round] = []
        var cursor = 0
        var batch: Int?
        for segment in segments {
            let boundary = min(max(segment.reasoningBoundary ?? cursor, cursor), total)
            // 记了第几轮的（第 66 条）换一轮就分开：没有思考的模型每轮边界一样，只看边界会并成一轮。
            let nextBatch = segment.batchIndex.map { batch != nil && $0 != batch } ?? false
            if rounds.isEmpty || boundary > cursor || nextBatch {
                rounds.append(Round(key: segment.id,
                                    reasoning: stableSlices.stable(slice(reasoning, from: cursor, to: boundary),
                                                                   key: segment.id),
                                    segments: [segment]))
                cursor = boundary
                batch = segment.batchIndex
            } else {
                rounds[rounds.count - 1].segments.append(segment)
                batch = batch ?? segment.batchIndex
            }
        }
        var finalKey = (rounds.last?.key ?? UUID()).uuid
        finalKey.0 ^= 0xA5
        finalKey.15 ^= 0x5A
        let finalID = UUID(uuid: finalKey)
        return Layout(rounds: rounds,
                      finalReasoning: stableSlices.stable(slice(reasoning, from: cursor, to: total), key: finalID),
                      finalKey: finalID, finalStart: cursor)
    }

    /// 不用从头数就能拿到的长度（2026-10-05）：原生字符串取 UTF-8 字节数；从 NSString 桥接来的
    /// （出字期间的思考就是，见 `StreamingPersistenceSnapshot`）取 UTF-16 长度。各自都是现成的数，
    /// 反过来取（原生的 UTF-16、桥接的 UTF-8）都要把整段走一遍。
    enum CheapLength: Equatable, Sendable {
        case utf8(Int)
        case utf16(Int)

        init(of text: String) {
            if let count = text.utf8.withContiguousStorageIfAvailable({ $0.count }) {
                self = .utf8(count)
            } else {
                self = .utf16(text.utf16.count)
            }
        }

        /// 同一种长度且不相等，内容一定不同；种类不同时说不准，要再比内容。
        func mayMatch(_ other: CheapLength) -> Bool {
            switch (self, other) {
            case let (.utf8(left), .utf8(right)), let (.utf16(left), .utf16(right)): return left == right
            default: return true
            }
        }
    }

    /// 每轮思考的切片：内容和上次一样，就交回上次那一份（2026-10-05）。
    ///
    /// 气泡每重算一次都会重新切，切出来是新的一份字符串。往下传给思考框后，界面框架要拿它和上一次的比好几遍
    /// "变没变"；内容相同却不是同一份，每遍都要从头比到尾。这里只比一次，相同就交回上次那一份，之后的比较
    /// 认出是同一份，当场返回。按内容核对、不只看位置：自动重试会把思考清空重写，同一位置可能已是新内容。
    private static let stableSlices = StableSlices()

    private final class StableSlices: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [UUID: String] = [:]
        /// 先进先出；超过条数或总字节就丢最早的。只是少一次命中，不影响对错。
        private var order: [UUID] = []
        private var storedBytes = 0
        private let maxEntries = 32
        private let maxBytes = 4 << 20

        func stable(_ fresh: String, key: UUID) -> String {
            lock.lock(); defer { lock.unlock() }
            if let cached = entries[key] {
                if CheapLength(of: cached).mayMatch(CheapLength(of: fresh)), cached == fresh { return cached }
                storedBytes -= Self.bytes(cached)
                order.removeAll { $0 == key }
            }
            entries[key] = fresh
            order.append(key)
            storedBytes += Self.bytes(fresh)
            while order.count > 1, order.count > maxEntries || storedBytes > maxBytes {
                let oldest = order.removeFirst()
                if let removed = entries.removeValue(forKey: oldest) { storedBytes -= Self.bytes(removed) }
            }
            return fresh
        }

        /// 只用来控总量，不必精确；桥接字符串按 UTF-16 长度的两倍估。
        private static func bytes(_ text: String) -> Int {
            switch CheapLength(of: text) {
            case let .utf8(count): return count
            case let .utf16(count): return count * 2
            }
        }
    }

    static func prefix(of text: String, utf16Count: Int) -> String {
        slice(text, from: 0, to: utf16Count)
    }

    /// 一律交原生字符串（2026-10-05）。切到整段时 `String(text[...])` 会直接交回原串，出字期间那是桥接字符串，
    /// 存进切片缓存后，之后每次核对都只能逐字比（模拟器采样：工具后那几轮占主线程约 4%）。
    private static func slice(_ text: String, from start: Int, to end: Int) -> String {
        let lower = index(in: text, utf16Offset: start)
        let upper = index(in: text, utf16Offset: end)
        guard lower < upper else { return "" }
        var result = String(text[lower..<upper])
        result.makeContiguousUTF8()
        return result
    }

    /// UTF-16 偏移落在字符中间时往前退到字符边界。
    private static func index(in text: String, utf16Offset: Int) -> String.Index {
        let clamped = max(0, min(utf16Offset, text.utf16.count))
        var index = text.utf16.index(text.startIndex, offsetBy: clamped)
        while index > text.startIndex, String.Index(index, within: text) == nil {
            index = text.utf16.index(before: index)
        }
        return index
    }
}

struct AssistantMessageVariant: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var text: String
    var reasoningText: String
    var createdAt: Date
    var errorDescription: String?
    var errorDetails: String?
    var imageURL: String?
    var imageDataURL: String? {
        didSet {
            if imageDataURL != oldValue {
                imageDataURLDigest = Self.digest(imageDataURL ?? "")
            }
        }
    }
    private(set) var imageDataURLDigest: String
    var isImageDataMissing: Bool
    var completedAt: Date?
    var tokenCount: Int?
    var inputTokenCount: Int?
    var outputTokenCount: Int?
    var contextTokenCount: Int?
    var toolUserMessages: [String]
    var processSegments: [AssistantProcessSegment]
    var continuationMessages: [ChatMessage]
    /// 第 66 条：这个版本是从 `parentVariantID` 那个版本的第几轮（从 1 数）分出来的，前面几轮和它一样。
    /// 整轮重来是 1；旧记录、改写出来的是 nil（当作单独一整条）。见 `AnswerRoundTree`。
    var forkRound: Int?
    var parentVariantID: UUID?
    /// 自动重试前失败的那一次存成的版本（第 66 条④）：错误代码，界面写"失败 · 代码"。
    /// 11-03 起自动重试不再存版本（第 164 条），只有旧记录里有。
    var failureCode: String?
    /// 上次从这个版本切走的时间：在某一轮切回一组版本时，回到这组里最后看的那个。
    var lastViewedAt: Date?

    init(
        id: UUID = UUID(),
        text: String,
        reasoningText: String = "",
        createdAt: Date = Date(),
        errorDescription: String? = nil,
        errorDetails: String? = nil,
        imageURL: String? = nil,
        imageDataURL: String? = nil,
        isImageDataMissing: Bool = false,
        completedAt: Date? = nil,
        tokenCount: Int? = nil,
        inputTokenCount: Int? = nil,
        outputTokenCount: Int? = nil,
        contextTokenCount: Int? = nil,
        toolUserMessages: [String] = [],
        processSegments: [AssistantProcessSegment] = [],
        continuationMessages: [ChatMessage] = [],
        forkRound: Int? = nil,
        parentVariantID: UUID? = nil,
        failureCode: String? = nil,
        lastViewedAt: Date? = nil
    ) {
        self.id = id
        self.text = text
        self.reasoningText = reasoningText
        self.createdAt = createdAt
        self.errorDescription = errorDescription
        self.errorDetails = errorDetails
        self.imageURL = imageURL
        self.imageDataURL = imageDataURL
        self.imageDataURLDigest = Self.digest(imageDataURL ?? "")
        self.isImageDataMissing = isImageDataMissing
        self.completedAt = completedAt
        self.tokenCount = tokenCount
        self.inputTokenCount = inputTokenCount
        self.outputTokenCount = outputTokenCount
        self.contextTokenCount = contextTokenCount
        self.toolUserMessages = toolUserMessages
        self.processSegments = processSegments
        self.continuationMessages = continuationMessages
        self.forkRound = forkRound
        self.parentVariantID = parentVariantID
        self.failureCode = failureCode
        self.lastViewedAt = lastViewedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case reasoningText
        case createdAt
        case errorDescription
        case errorDetails
        case imageURL
        case imageDataURL
        case imageDataURLDigest
        case isImageDataMissing
        case completedAt
        case tokenCount
        case inputTokenCount
        case outputTokenCount
        case contextTokenCount
        case toolUserMessages
        case processSegments
        case continuationMessages
        case forkRound
        case parentVariantID
        case failureCode
        case lastViewedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        reasoningText = try container.decodeIfPresent(String.self, forKey: .reasoningText) ?? ""
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        errorDescription = try container.decodeIfPresent(String.self, forKey: .errorDescription)
        errorDetails = try container.decodeIfPresent(String.self, forKey: .errorDetails)
        imageURL = try container.decodeIfPresent(String.self, forKey: .imageURL)
        imageDataURL = try container.decodeIfPresent(String.self, forKey: .imageDataURL)
        imageDataURLDigest = try container.decodeIfPresent(String.self, forKey: .imageDataURLDigest)
            ?? Self.digest(imageDataURL ?? "")
        isImageDataMissing = try container.decodeIfPresent(Bool.self, forKey: .isImageDataMissing) ?? false
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        tokenCount = try container.decodeIfPresent(Int.self, forKey: .tokenCount)
        inputTokenCount = try container.decodeIfPresent(Int.self, forKey: .inputTokenCount)
        outputTokenCount = try container.decodeIfPresent(Int.self, forKey: .outputTokenCount)
        contextTokenCount = try container.decodeIfPresent(Int.self, forKey: .contextTokenCount)
        toolUserMessages = try container.decodeIfPresent([String].self, forKey: .toolUserMessages) ?? []
        processSegments = try container.decodeIfPresent([AssistantProcessSegment].self, forKey: .processSegments)
            ?? toolUserMessages.map { AssistantProcessSegment(kind: .explanation, text: $0) }
        continuationMessages = try container.decodeIfPresent(
            [ChatMessage].self,
            forKey: .continuationMessages
        ) ?? []
        forkRound = try container.decodeIfPresent(Int.self, forKey: .forkRound)
        parentVariantID = try container.decodeIfPresent(UUID.self, forKey: .parentVariantID)
        failureCode = try container.decodeIfPresent(String.self, forKey: .failureCode)
        lastViewedAt = try container.decodeIfPresent(Date.self, forKey: .lastViewedAt)
    }

    private static func digest(_ text: String) -> String {
        guard !text.isEmpty else {
            return ""
        }
        return SHA256.hash(data: Data(text.utf8)).lowercaseHex
    }
}

/// 第 66 条：一条回答的几个版本按"从第几轮分开"连成一棵树（回答里面的树状上下文）。
///
/// 每个版本记着从哪个版本的第几轮分出来；第 r 轮是谁写的：顺着往上找，第一个从 r 轮或更早就自己写的那个版本。
/// 两个版本前 r-1 轮是同一批写的、第 r 轮不是，它们就是第 r 轮的两个版本——A/B 只在这一轮显示。
struct AnswerRoundTree {
    struct Choice: Equatable, Sendable {
        /// 现在是第几个（从 0 数）、一共几个。
        var index: Int
        var count: Int
        /// 每个版本切过去落在哪个版本上（这一组里最后看的那个）。
        var targets: [Int]
    }

    let variants: [AssistantMessageVariant]
    let active: Int
    private let parents: [Int?]

    init(variants: [AssistantMessageVariant], active: Int) {
        self.variants = variants
        self.active = active
        let positions = Dictionary(variants.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        parents = variants.map { variant in
            variant.forkRound == nil ? nil : variant.parentVariantID.flatMap { positions[$0] }
        }
    }

    /// 第 `round` 轮是哪个版本写的（下标）。
    func origin(_ index: Int, round: Int) -> Int {
        var current = index
        // 正常不会成环；最多走版本数那么多步。
        for _ in variants.indices {
            guard let fork = variants[current].forkRound, round < fork, let parent = parents[current] else {
                return current
            }
            current = parent
        }
        return current
    }

    /// 当前版本在第 `round` 轮有几个版本可选；只有一个时 nil。
    func choice(at round: Int) -> Choice? {
        guard variants.count > 1, variants.indices.contains(active), round >= 1 else { return nil }
        let path = (1..<round).map { origin(active, round: $0) }
        var groups: [Int: [Int]] = [:]
        for index in variants.indices where path.indices.allSatisfy({ origin(index, round: $0 + 1) == path[$0] }) {
            groups[origin(index, round: round), default: []].append(index)
        }
        guard groups.count > 1 else { return nil }
        let order = groups.keys.sorted()
        let mine = origin(active, round: round)
        guard let position = order.firstIndex(of: mine) else { return nil }
        let targets = order.map { key in
            key == mine ? active : (groups[key] ?? [key]).max { lastSeen($0) < lastSeen($1) } ?? key
        }
        return Choice(index: position, count: order.count, targets: targets)
    }

    private func lastSeen(_ index: Int) -> Date {
        variants[index].lastViewedAt ?? variants[index].createdAt
    }
}

struct UserMessageVariant: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var text: String
    var attachments: [ChatAttachment]
    var createdAt: Date
    var continuationMessages: [ChatMessage]

    init(
        id: UUID = UUID(),
        text: String,
        attachments: [ChatAttachment],
        createdAt: Date = Date(),
        continuationMessages: [ChatMessage] = []
    ) {
        self.id = id
        self.text = text
        self.attachments = attachments
        self.createdAt = createdAt
        self.continuationMessages = continuationMessages
    }
}

struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var role: ChatRole
    var text: String
    var reasoningText: String
    var createdAt: Date
    var isStreaming: Bool
    var errorDescription: String?
    var errorDetails: String?
    var imageURL: String?
    var imageDataURL: String? {
        didSet {
            if imageDataURL != oldValue {
                imageDataURLDigest = Self.digest(imageDataURL ?? "")
                if imageDataURL != nil {
                    isImageDataMissing = false
                }
            }
        }
    }
    private(set) var imageDataURLDigest: String
    var isImageDataMissing: Bool
    var completedAt: Date?
    var tokenCount: Int?
    var inputTokenCount: Int?
    var outputTokenCount: Int?
    var contextTokenCount: Int?
    var attachments: [ChatAttachment]
    var assistantVariants: [AssistantMessageVariant]
    var activeAssistantVariantIndex: Int
    var userVariants: [UserMessageVariant]
    var activeUserVariantIndex: Int
    var streamRevision: Int
    var statusText: String
    var toolUserMessages: [String]
    var processSegments: [AssistantProcessSegment]
    /// 第 334 条（12-14 用户："一次性不管执行多少个指令 都直接当作一捆"）：这条回答正在跑一批工具——从这批第一条开始到最后一条做完。
    /// 界面据此把一批当一捆：中间不冒"正在思考"，那一行一直是"在跑"。只在内存里，不存盘（不在 CodingKeys 里，读回来是 false）。
    var isToolBatchRunning = false
    /// 第 337 条：这条用户消息带着子代理汇报（见 `SubagentReportNote`）。旧数据没有这一项，是 nil。
    var subagentReport: SubagentReportNote? = nil

    init(
        id: UUID = UUID(),
        role: ChatRole,
        text: String,
        reasoningText: String = "",
        createdAt: Date = Date(),
        isStreaming: Bool = false,
        errorDescription: String? = nil,
        errorDetails: String? = nil,
        imageURL: String? = nil,
        imageDataURL: String? = nil,
        isImageDataMissing: Bool = false,
        completedAt: Date? = nil,
        tokenCount: Int? = nil,
        inputTokenCount: Int? = nil,
        outputTokenCount: Int? = nil,
        contextTokenCount: Int? = nil,
        attachments: [ChatAttachment] = [],
        assistantVariants: [AssistantMessageVariant] = [],
        activeAssistantVariantIndex: Int = 0,
        userVariants: [UserMessageVariant] = [],
        activeUserVariantIndex: Int = 0,
        streamRevision: Int = 0,
        statusText: String = "",
        toolUserMessages: [String] = [],
        processSegments: [AssistantProcessSegment] = []
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.reasoningText = reasoningText
        self.createdAt = createdAt
        self.isStreaming = isStreaming
        self.errorDescription = errorDescription
        self.errorDetails = errorDetails
        self.imageURL = imageURL
        self.imageDataURL = imageDataURL
        self.imageDataURLDigest = Self.digest(imageDataURL ?? "")
        self.isImageDataMissing = isImageDataMissing
        self.completedAt = completedAt
        self.tokenCount = tokenCount
        self.inputTokenCount = inputTokenCount
        self.outputTokenCount = outputTokenCount
        self.contextTokenCount = contextTokenCount
        self.attachments = attachments
        self.assistantVariants = assistantVariants
        self.activeAssistantVariantIndex = activeAssistantVariantIndex
        self.userVariants = userVariants
        self.activeUserVariantIndex = activeUserVariantIndex
        self.streamRevision = streamRevision
        self.statusText = statusText
        self.toolUserMessages = toolUserMessages
        self.processSegments = processSegments
    }

    enum CodingKeys: String, CodingKey {
        case id
        case role
        case text
        case reasoningText
        case createdAt
        case isStreaming
        case errorDescription
        case errorDetails
        case imageURL
        case imageDataURL
        case imageDataURLDigest
        case isImageDataMissing
        case completedAt
        case tokenCount
        case inputTokenCount
        case outputTokenCount
        case contextTokenCount
        case attachments
        case assistantVariants
        case activeAssistantVariantIndex
        case userVariants
        case activeUserVariantIndex
        case streamRevision
        case statusText
        case toolUserMessages
        case processSegments
        case subagentReport
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        role = try container.decode(ChatRole.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        reasoningText = try container.decodeIfPresent(String.self, forKey: .reasoningText) ?? ""
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        isStreaming = try container.decode(Bool.self, forKey: .isStreaming)
        errorDescription = try container.decodeIfPresent(String.self, forKey: .errorDescription)
        errorDetails = try container.decodeIfPresent(String.self, forKey: .errorDetails)
        imageURL = try container.decodeIfPresent(String.self, forKey: .imageURL)
        imageDataURL = try container.decodeIfPresent(String.self, forKey: .imageDataURL)
        imageDataURLDigest = try container.decodeIfPresent(String.self, forKey: .imageDataURLDigest)
            ?? Self.digest(imageDataURL ?? "")
        isImageDataMissing = try container.decodeIfPresent(Bool.self, forKey: .isImageDataMissing) ?? false
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        tokenCount = try container.decodeIfPresent(Int.self, forKey: .tokenCount)
        inputTokenCount = try container.decodeIfPresent(Int.self, forKey: .inputTokenCount)
        outputTokenCount = try container.decodeIfPresent(Int.self, forKey: .outputTokenCount)
        contextTokenCount = try container.decodeIfPresent(Int.self, forKey: .contextTokenCount)
        attachments = try container.decodeIfPresent([ChatAttachment].self, forKey: .attachments) ?? []
        assistantVariants = try container.decodeIfPresent([AssistantMessageVariant].self, forKey: .assistantVariants) ?? []
        activeAssistantVariantIndex = try container.decodeIfPresent(Int.self, forKey: .activeAssistantVariantIndex) ?? 0
        userVariants = try container.decodeIfPresent([UserMessageVariant].self, forKey: .userVariants) ?? []
        activeUserVariantIndex = try container.decodeIfPresent(Int.self, forKey: .activeUserVariantIndex) ?? 0
        streamRevision = try container.decodeIfPresent(Int.self, forKey: .streamRevision) ?? 0
        statusText = ""
        toolUserMessages = try container.decodeIfPresent([String].self, forKey: .toolUserMessages) ?? []
        processSegments = try container.decodeIfPresent([AssistantProcessSegment].self, forKey: .processSegments)
            ?? toolUserMessages.map { AssistantProcessSegment(kind: .explanation, text: $0) }
        subagentReport = try? container.decodeIfPresent(SubagentReportNote.self, forKey: .subagentReport)
        normalizeAssistantVariantState()
    }

    /// 先比便宜的、最后比长文字（2026-10-02）。语义与编译器自动生成的 `==` 完全相同：
    /// 同样逐个字段比，只是换了顺序，并给长文字加了按字节的快路。
    ///
    /// 真机录制里，这次比较占出字期间主线程约 4%，思考越长越费。自动生成的版本按声明顺序
    /// 先比 `text`、`reasoningText`，而流式那一行新旧两份的思考共享几万字前缀；Swift 对非 ASCII
    /// 字符串走 Unicode 规范等价的慢路逐字比（采样里 1240 次有 1237 次在 `_stringCompareSlow`）。
    /// 现在 `streamRevision` 排在前面（流式每发布一口都会 `markContentChanged()`），版本号不同
    /// 就立刻返回。版本号相同时，长文字先按字节比：字节完全相同即相等，不同才走标准比较。
    ///
    /// **新增存储属性必须同时加进这里**；隔离回归里有一项按 `Mirror` 核对字段清单。
    static func == (lhs: ChatMessage, rhs: ChatMessage) -> Bool {
        guard lhs.id == rhs.id,
              lhs.role == rhs.role,
              lhs.streamRevision == rhs.streamRevision,
              lhs.isStreaming == rhs.isStreaming,
              lhs.isToolBatchRunning == rhs.isToolBatchRunning,
              lhs.activeAssistantVariantIndex == rhs.activeAssistantVariantIndex,
              lhs.activeUserVariantIndex == rhs.activeUserVariantIndex,
              lhs.isImageDataMissing == rhs.isImageDataMissing,
              lhs.createdAt == rhs.createdAt,
              lhs.completedAt == rhs.completedAt,
              lhs.tokenCount == rhs.tokenCount,
              lhs.inputTokenCount == rhs.inputTokenCount,
              lhs.outputTokenCount == rhs.outputTokenCount,
              lhs.contextTokenCount == rhs.contextTokenCount,
              lhs.attachments.count == rhs.attachments.count,
              lhs.assistantVariants.count == rhs.assistantVariants.count,
              lhs.userVariants.count == rhs.userVariants.count,
              lhs.toolUserMessages.count == rhs.toolUserMessages.count,
              lhs.processSegments.count == rhs.processSegments.count,
              lhs.statusText == rhs.statusText,
              lhs.errorDescription == rhs.errorDescription,
              lhs.errorDetails == rhs.errorDetails,
              lhs.imageURL == rhs.imageURL,
              lhs.imageDataURLDigest == rhs.imageDataURLDigest,
              sameString(lhs.text, rhs.text),
              sameString(lhs.reasoningText, rhs.reasoningText),
              lhs.attachments == rhs.attachments,
              lhs.assistantVariants == rhs.assistantVariants,
              lhs.userVariants == rhs.userVariants,
              lhs.toolUserMessages == rhs.toolUserMessages,
              lhs.processSegments == rhs.processSegments,
              lhs.subagentReport == rhs.subagentReport else {
            return false
        }
        switch (lhs.imageDataURL, rhs.imageDataURL) {
        case (nil, nil): return true
        case let (left?, right?): return sameString(left, right)
        default: return false
        }
    }

    /// 字节完全相同就一定相等（规范等价的特例），直接 memcmp；否则交给标准比较，结果与 `==` 一致。
    static func sameString(_ lhs: String, _ rhs: String) -> Bool {
        let identical: Bool?? = lhs.utf8.withContiguousStorageIfAvailable { left -> Bool? in
            rhs.utf8.withContiguousStorageIfAvailable { right -> Bool in
                guard left.count == right.count else { return false }
                guard let l = left.baseAddress, let r = right.baseAddress else { return left.count == 0 }
                return memcmp(l, r, left.count) == 0
            }
        }
        if identical == .some(.some(true)) { return true }
        return lhs == rhs
    }

    private static func digest(_ text: String) -> String {
        guard !text.isEmpty else {
            return ""
        }
        return SHA256.hash(data: Data(text.utf8)).lowercaseHex
    }

    var assistantVariantCount: Int {
        role == .assistant ? max(assistantVariants.count, 1) : 1
    }

    var userVariantCount: Int {
        role == .user ? max(userVariants.count, 1) : 1
    }

    var messageVariantCount: Int {
        switch role {
        case .assistant:
            return assistantVariantCount
        case .user:
            return userVariantCount
        case .system:
            return 1
        }
    }

    var assistantVariantDisplayIndex: Int {
        min(max(activeAssistantVariantIndex, 0), assistantVariantCount - 1)
    }

    var userVariantDisplayIndex: Int {
        min(max(activeUserVariantIndex, 0), userVariantCount - 1)
    }

    var messageVariantDisplayIndex: Int {
        switch role {
        case .assistant:
            return assistantVariantDisplayIndex
        case .user:
            return userVariantDisplayIndex
        case .system:
            return 0
        }
    }

    var canNavigateAssistantVariants: Bool {
        role == .assistant && assistantVariantCount > 1
    }

    var canNavigateMessageVariants: Bool {
        messageVariantCount > 1
    }

    /// 第 66 条：每一段都记着第几轮的回答（这次以后的新记录）按轮重试、按轮翻版本。旧记录里有没记轮次的工具行，
    /// 照旧整条回答翻版本（第 66 条⑧）。没调过工具的回答两种翻法一样。
    var usesAnswerRounds: Bool {
        guard role == .assistant else { return false }
        func recordsRounds(_ segments: [AssistantProcessSegment]) -> Bool {
            !segments.contains { $0.batchIndex == nil }
        }
        return recordsRounds(processSegments) && assistantVariants.allSatisfy { recordsRounds($0.processSegments) }
    }

    /// 现在显示的这个版本是不是自动重试前失败的那一次（第 66 条④）：是就给错误代码。
    var activeFailureCode: String? {
        guard role == .assistant, assistantVariants.indices.contains(assistantVariantDisplayIndex) else { return nil }
        return assistantVariants[assistantVariantDisplayIndex].failureCode
    }

    var activeAssistantVariantID: UUID? {
        guard role == .assistant else {
            return nil
        }
        guard !assistantVariants.isEmpty else {
            return id
        }
        return assistantVariants[assistantVariantDisplayIndex].id
    }

    var activeUserVariantID: UUID? {
        guard role == .user else {
            return nil
        }
        guard !userVariants.isEmpty else {
            return id
        }
        return userVariants[userVariantDisplayIndex].id
    }

    mutating func markContentChanged() {
        streamRevision += 1
    }

    mutating func startNewAssistantVariant() {
        startNewAssistantVariant(archiving: [])
    }

    /// `forkRound`：新版本从当前版本的第几轮起重写（第 66 条，整轮重来是 1）；nil 是旧记录的写法，当作单独一整条。
    mutating func startNewAssistantVariant(archiving continuationMessages: [ChatMessage], forkRound: Int? = nil) {
        guard role == .assistant else {
            return
        }

        captureCurrentAssistantVariantIfNeeded()
        saveCurrentAssistantVariant()
        let parent = assistantVariantDisplayIndex
        assistantVariants[parent].continuationMessages = continuationMessages
        assistantVariants[parent].lastViewedAt = Date()
        assistantVariants.append(
            AssistantMessageVariant(
                text: "",
                reasoningText: "",
                errorDescription: nil,
                errorDetails: nil,
                imageURL: nil,
                imageDataURL: nil,
                isImageDataMissing: false,
                completedAt: nil,
                tokenCount: nil,
                inputTokenCount: nil,
                outputTokenCount: nil,
                contextTokenCount: nil,
                toolUserMessages: [],
                processSegments: [],
                continuationMessages: [],
                forkRound: forkRound,
                parentVariantID: forkRound == nil ? nil : assistantVariants[parent].id
            )
        )
        activeAssistantVariantIndex = assistantVariants.count - 1
        applyAssistantVariant(at: activeAssistantVariantIndex)
        isStreaming = true
        statusText = ""
        markContentChanged()
    }

    mutating func saveCurrentAssistantVariant() {
        guard role == .assistant, !assistantVariants.isEmpty else {
            return
        }

        let index = assistantVariantDisplayIndex
        assistantVariants[index] = AssistantMessageVariant(
            id: assistantVariants[index].id,
            text: text,
            reasoningText: reasoningText,
            createdAt: assistantVariants[index].createdAt,
            errorDescription: errorDescription,
            errorDetails: errorDetails,
            imageURL: imageURL,
            imageDataURL: imageDataURL,
            isImageDataMissing: isImageDataMissing,
            completedAt: completedAt,
            tokenCount: tokenCount,
            inputTokenCount: inputTokenCount,
            outputTokenCount: outputTokenCount,
            contextTokenCount: contextTokenCount,
            toolUserMessages: toolUserMessages,
            processSegments: processSegments,
            continuationMessages: assistantVariants[index].continuationMessages,
            forkRound: assistantVariants[index].forkRound,
            parentVariantID: assistantVariants[index].parentVariantID,
            failureCode: assistantVariants[index].failureCode,
            lastViewedAt: assistantVariants[index].lastViewedAt
        )
    }

    mutating func selectAssistantVariant(offset: Int) {
        guard canNavigateAssistantVariants else {
            return
        }

        saveCurrentAssistantVariant()
        let nextIndex = min(max(activeAssistantVariantIndex + offset, 0), assistantVariants.count - 1)
        applyAssistantVariant(at: nextIndex)
    }

    mutating func selectAssistantVariant(
        offset: Int,
        archiving continuationMessages: [ChatMessage]
    ) -> [ChatMessage]? {
        guard canNavigateAssistantVariants else {
            return nil
        }

        let nextIndex = min(max(assistantVariantDisplayIndex + offset, 0), assistantVariants.count - 1)
        return selectAssistantVariant(at: nextIndex, archiving: continuationMessages)
    }

    /// 切到第 `nextIndex` 个版本（第 66 条在某一轮切版本时直接给目标）：后面接着聊的那些收进现在这个版本，换出那个版本的。
    mutating func selectAssistantVariant(
        at nextIndex: Int,
        archiving continuationMessages: [ChatMessage]
    ) -> [ChatMessage]? {
        let currentIndex = assistantVariantDisplayIndex
        guard role == .assistant,
              assistantVariants.indices.contains(nextIndex),
              nextIndex != currentIndex else {
            return nil
        }
        saveCurrentAssistantVariant()
        assistantVariants[currentIndex].continuationMessages = continuationMessages
        assistantVariants[currentIndex].lastViewedAt = Date()
        let selectedContinuation = assistantVariants[nextIndex].continuationMessages
        assistantVariants[nextIndex].continuationMessages = []
        applyAssistantVariant(at: nextIndex)
        return selectedContinuation
    }

    mutating func startEditedAssistantVariant(
        text: String,
        archiving continuationMessages: [ChatMessage]
    ) {
        guard role == .assistant else {
            return
        }

        captureCurrentAssistantVariantIfNeeded()
        saveCurrentAssistantVariant()
        assistantVariants[assistantVariantDisplayIndex].continuationMessages = continuationMessages
        assistantVariants[assistantVariantDisplayIndex].lastViewedAt = Date()
        assistantVariants.append(
            AssistantMessageVariant(
                text: text,
                completedAt: Date()
            )
        )
        activeAssistantVariantIndex = assistantVariants.count - 1
        applyAssistantVariant(at: activeAssistantVariantIndex)
    }

    mutating func startEditedUserVariant(
        text: String,
        attachments: [ChatAttachment],
        archiving continuationMessages: [ChatMessage]
    ) {
        guard role == .user else {
            return
        }

        captureCurrentUserVariantIfNeeded()
        saveCurrentUserVariant()
        userVariants[userVariantDisplayIndex].continuationMessages = continuationMessages
        userVariants.append(
            UserMessageVariant(
                text: text,
                attachments: attachments
            )
        )
        activeUserVariantIndex = userVariants.count - 1
        applyUserVariant(at: activeUserVariantIndex)
    }

    mutating func selectUserVariant(
        offset: Int,
        archiving continuationMessages: [ChatMessage]
    ) -> [ChatMessage]? {
        guard role == .user, canNavigateMessageVariants else {
            return nil
        }

        let currentIndex = userVariantDisplayIndex
        let nextIndex = min(max(currentIndex + offset, 0), userVariants.count - 1)
        guard nextIndex != currentIndex else {
            return nil
        }
        saveCurrentUserVariant()
        userVariants[currentIndex].continuationMessages = continuationMessages
        let selectedContinuation = userVariants[nextIndex].continuationMessages
        userVariants[nextIndex].continuationMessages = []
        applyUserVariant(at: nextIndex)
        return selectedContinuation
    }

    mutating func applyAssistantVariant(at index: Int) {
        guard role == .assistant, assistantVariants.indices.contains(index) else {
            return
        }

        let variant = assistantVariants[index]
        activeAssistantVariantIndex = index
        text = variant.text
        reasoningText = variant.reasoningText
        errorDescription = variant.errorDescription
        errorDetails = variant.errorDetails
        imageURL = variant.imageURL
        imageDataURL = variant.imageDataURL
        isImageDataMissing = variant.isImageDataMissing
        completedAt = variant.completedAt
        tokenCount = variant.tokenCount
        inputTokenCount = variant.inputTokenCount
        outputTokenCount = variant.outputTokenCount
        contextTokenCount = variant.contextTokenCount
        toolUserMessages = variant.toolUserMessages
        processSegments = variant.processSegments
        isStreaming = false
        statusText = ""
        markContentChanged()
    }

    private mutating func captureCurrentAssistantVariantIfNeeded() {
        guard role == .assistant, assistantVariants.isEmpty else {
            return
        }

        assistantVariants = [
            AssistantMessageVariant(
                id: id,
                text: text,
                reasoningText: reasoningText,
                createdAt: createdAt,
                errorDescription: errorDescription,
                errorDetails: errorDetails,
                imageURL: imageURL,
                imageDataURL: imageDataURL,
                isImageDataMissing: isImageDataMissing,
                completedAt: completedAt,
                tokenCount: tokenCount,
                inputTokenCount: inputTokenCount,
                outputTokenCount: outputTokenCount,
                contextTokenCount: contextTokenCount,
                toolUserMessages: toolUserMessages,
                processSegments: processSegments,
                continuationMessages: []
            )
        ]
        activeAssistantVariantIndex = 0
    }

    private mutating func saveCurrentUserVariant() {
        guard role == .user, !userVariants.isEmpty else {
            return
        }

        let index = userVariantDisplayIndex
        userVariants[index] = UserMessageVariant(
            id: userVariants[index].id,
            text: text,
            attachments: attachments,
            createdAt: userVariants[index].createdAt,
            continuationMessages: userVariants[index].continuationMessages
        )
    }

    private mutating func applyUserVariant(at index: Int) {
        guard role == .user, userVariants.indices.contains(index) else {
            return
        }

        let variant = userVariants[index]
        activeUserVariantIndex = index
        text = variant.text
        attachments = variant.attachments
        markContentChanged()
    }

    private mutating func captureCurrentUserVariantIfNeeded() {
        guard role == .user, userVariants.isEmpty else {
            return
        }

        userVariants = [
            UserMessageVariant(
                id: id,
                text: text,
                attachments: attachments,
                createdAt: createdAt
            )
        ]
        activeUserVariantIndex = 0
    }

    private mutating func normalizeAssistantVariantState() {
        guard role == .assistant else {
            assistantVariants = []
            activeAssistantVariantIndex = 0
            if role == .user {
                activeUserVariantIndex = min(max(activeUserVariantIndex, 0), max(userVariants.count - 1, 0))
            } else {
                userVariants = []
                activeUserVariantIndex = 0
                reasoningText = ""
            }
            return
        }

        userVariants = []
        activeUserVariantIndex = 0

        if !assistantVariants.isEmpty {
            activeAssistantVariantIndex = min(max(activeAssistantVariantIndex, 0), assistantVariants.count - 1)
        } else {
            activeAssistantVariantIndex = 0
        }
    }
}


extension ChatMessage {
    /// 这条回答里画图卡片的调用 ID（做完的 `run_javascript`，按先后）。卡片挂在这几步下面（`ToolRunView`）。
    var widgetCallIDs: [String] {
        processSegments.compactMap {
            $0.kind == .toolActivity && $0.toolName == ToolDefinition.runJavaScript.name && $0.status == .completed ? $0.toolCallID : nil
        }
    }
}

/// 助手消息的状态文字可以带一行小字和点 ⓘ 看的原文（现在只有自动重试时的报错，第 164 条）：用换行分开，
/// 第一行是状态、第二行是小字、再往后是原文。状态文字不存盘。
enum AssistantStatusLine {
    static func joined(status: String, detail: String, details: String = "") -> String {
        let detail = detail.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !detail.isEmpty else { return status }
        let details = details.trimmingCharacters(in: .whitespacesAndNewlines)
        return status + "\n" + detail + (details.isEmpty ? "" : "\n" + details)
    }

    static func split(_ text: String) -> (status: String, detail: String?, details: String?) {
        let parts = text.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        let detail = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let details = parts.count > 2 ? parts[2].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return (String(parts[0]), detail.isEmpty ? nil : detail, details.isEmpty ? nil : details)
    }
}

extension ModelHistoryMessagePolicy {
    /// "请求已取消""请求已暂停""请求失败"这几句是 App 自己填的占位，不是模型写的：界面用小字一次显示，不当正文、不逐字出
    /// （2026-10-22 用户："请求已取消 是流式输出的 直接全吐出来这五个字就行"，暂停、失败"一样的改"）。
    static func statusPlaceholder(_ message: ChatMessage) -> String? {
        guard message.role == .assistant, !message.isStreaming else { return nil }
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["请求已取消", "请求已暂停", "请求失败"].contains(text) ? text : nil
    }
}
