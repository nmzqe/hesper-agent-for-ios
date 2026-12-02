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

/// 附件的内容放在哪（第 46 条，2026-10-27 用户："照片 我觉得可以算到150mb的三段式体系里面 超了删"）：
/// 长对话里 46 张照片的 base64 一直挂在消息上，占了 125 MB。刚加进来、还没存盘的放在内存里；存盘写好并核对过以后
/// 放掉内存里那份，只记文件，显示（缩略图做不出来时）、发送、核对时再读，读完不留。
///
/// 同一个附件的各份拷贝（界面上的消息、交给数据库存的那份）共用一个，存盘后一起改成从文件读。内容本身不会变：
/// 换内容就换一个新的（`ChatAttachment.base64Data` 的 set）。同一份内容万一存进了几个对话的文件夹（现在没有这种路子，
/// 防着），都记着，读的时候哪个读得到用哪个，删了一个对话不影响别处那份。
final class ChatAttachmentContent: @unchecked Sendable {
    private let lock = NSLock()
    private var inline: String?
    private var files: [URL] = []
    /// 核对过内容和这个摘要对得上（`ChatAttachment.isAvailable`），内容不会变，记一次就够。
    private var verifiedDigest: String?
    /// 开头像不像 PDF（`ChatAttachment.isPDFAttachment`，每次拼请求都要问），看一次就记住。
    private var pdfHeaderFound: Bool?

    init(base64: String) { inline = base64 }
    init(file: URL) { files = [file] }

    #if DEBUG
    /// 回归用：从文件读过几次整份内容（看存盘、读库、显示是不是真的不读）。
    nonisolated(unsafe) static var regressionFileReads = 0
    #endif

    private var snapshot: (inline: String?, files: [URL]) {
        lock.lock(); defer { lock.unlock() }
        return (inline, files)
    }

    /// 没有内容（放进对话文件夹的、丢了的）。不读文件。
    var isEmpty: Bool {
        let (inline, files) = snapshot
        return inline?.isEmpty ?? files.isEmpty
    }

    var isInMemory: Bool { snapshot.inline != nil }

    /// 原始字节：在文件里的直接读，读不到返回 nil（当丢了处理）。
    var data: Data? {
        let (inline, files) = snapshot
        if let inline { return Data(base64Encoded: inline) }
        #if DEBUG
        Self.regressionFileReads += 1
        #endif
        for file in files.reversed() {
            if let data = try? Data(contentsOf: file) { return data }
        }
        return nil
    }

    var base64: String {
        if let inline = snapshot.inline { return inline }
        return data?.base64EncodedString() ?? ""
    }

    func looksLikePDF() -> Bool {
        lock.lock()
        if let pdfHeaderFound { lock.unlock(); return pdfHeaderFound }
        lock.unlock()
        let found = prefix(ChatAttachment.pdfHeaderScanByteCount).map(ChatAttachment.dataLooksLikePDF) ?? false
        lock.lock(); pdfHeaderFound = found; lock.unlock()
        return found
    }

    /// 开头几个字节（认 PDF 用），在文件里的只读这么多。
    private func prefix(_ count: Int) -> Data? {
        let (inline, files) = snapshot
        if let inline {
            // 每 3 个字节 4 个字符，按 4 个一组截。
            let characters = min(inline.utf8.count, (count + 2) / 3 * 4) / 4 * 4
            return Data(base64Encoded: String(inline.prefix(characters)), options: [.ignoreUnknownCharacters])
        }
        for file in files.reversed() {
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: count) { return data }
        }
        return nil
    }

    /// 内容和摘要对得上。对上一次就记住；在文件里的要读一遍。
    func matches(digest: String) -> Bool {
        lock.lock()
        if verifiedDigest == digest { lock.unlock(); return true }
        lock.unlock()
        let text = base64
        guard let data = Data(base64Encoded: text), !data.isEmpty, ChatAttachment.digest(text) == digest else { return false }
        lock.lock(); verifiedDigest = digest; lock.unlock()
        return true
    }

    /// 这份内容写进了这个文件并核对过（数据库存盘时调）：放掉内存里那份。
    func stored(at file: URL) {
        lock.lock(); defer { lock.unlock() }
        inline = nil
        if !files.contains(file) { files.append(file) }
    }
}

struct ChatAttachment: Identifiable, Codable, Equatable, Sendable {
    /// 原文件上限（单个 10MB、一次合计 25MB）是管手机解析的，第 79 条没动（用户："大小不变"）。图片原图也按 10MB 收，再压到下面的上限。
    static let maxAttachmentByteCount = 10 * 1024 * 1024
    /// 发出去的单张图上限（百炼 dashscope 地址更小，见 AttachmentLimits）。PDF 里取出的图、浏览器截图也按它压。
    static let maxImageByteCount = AttachmentLimits.defaultImageBytes
    /// 第 79 条以前单张图收到 4MB。已经在对话里的图按这个数：照旧带原图、能重发、view_earlier_image 能取，不因为新上限变成占位或报错。
    static let maxHistoryImageByteCount = 4 * 1024 * 1024
    static let maxPendingByteCount = 25 * 1024 * 1024
    /// 第 79 条（2026-10-24 用户："不要截断了"，第一次发和以后成了旧消息一样）：附件文字不再截（原来这次 24 万、历史 6 万）。
    /// 太长交给发之前按模型能读的量算（AttachmentLimitReport），下面两个上限留着只是为了不改各处的调用。
    static let maxPromptTextFallbackCharacterCount = Int.max
    static let maxTranscriptTextFallbackCharacterCount = Int.max
    private static let pdfHeader = Data("%PDF-".utf8)
    static let pdfHeaderScanByteCount = 2_048
    private static let commonTextFileExtensions: Set<String> = [
        "txt", "md", "markdown", "csv", "tsv", "json", "jsonl", "xml",
        "yaml", "yml", "toml", "ini", "conf", "cfg", "log", "sql",
        "swift", "kt", "java", "c", "h", "m", "mm", "cpp", "hpp",
        "py", "js", "ts", "tsx", "jsx", "html", "css", "sh", "zsh",
        "bash", "fish", "rb", "rs", "go", "php", "r", "tex"
    ]

    var id: UUID
    var kind: ChatAttachmentKind
    var filename: String
    var mimeType: String
    var byteCount: Int
    var isMissing: Bool
    var textEncoding: TextFileEncoding?
    /// 存过盘的附件每次取都从文件读，热的地方（界面、每次发送都要过一遍的检查）用 `hasContent`、`rawData`、`isAvailable`。
    var base64Data: String {
        get { content.base64 }
        set {
            content = ChatAttachmentContent(base64: newValue)
            contentDigest = Self.digest(newValue)
        }
    }
    private(set) var content: ChatAttachmentContent
    private(set) var contentDigest: String
    /// Non-nil only for a local visual extracted from a source PDF. The
    /// source PDF itself remains a separate attachment and is never replaced
    /// in the persisted message.
    var derivedFromAttachmentID: UUID?
    var sourcePDFPageNumber: Int?
    var sourcePDFSequence: Int?
    /// Explanations produced by the local parser (for example, an inline
    /// image fallback or a missing PDF text layer). Keeping this on the source
    /// attachment makes first-send and retry requests use the same honest
    /// representation even after the composer has been cleared.
    var representationNotes: String?
    /// Per-page Markdown produced by the local PDF parser. Images remain
    /// separate attachments; this array stores text only and lets first send,
    /// retry and history rebuild the same page/image order without rereading
    /// the source PDF. Legacy messages leave it nil and use a local fallback.
    var localPDFMarkdownPages: [String]?
    /// 第 83 条（10-26 用户："开启agent模式就不要解析了 直接丢到文件夹让ai读"、"agent模式下不对文档大小做限制"）：
    /// 不为 nil 时原文件在这个对话的文件夹里，叫这个名字；消息里不带内容（base64Data 为空、不算丢失），
    /// 发给模型的只有一句"已放进对话文件夹"（`folderNote`），AI 要看内容用文件工具读。
    var folderFileName: String?

    init(
        id: UUID = UUID(),
        kind: ChatAttachmentKind,
        filename: String,
        mimeType: String,
        byteCount: Int,
        base64Data: String,
        isMissing: Bool = false,
        textEncoding: TextFileEncoding? = nil,
        contentDigest: String? = nil,
        derivedFromAttachmentID: UUID? = nil,
        sourcePDFPageNumber: Int? = nil,
        sourcePDFSequence: Int? = nil,
        representationNotes: String? = nil,
        localPDFMarkdownPages: [String]? = nil,
        folderFileName: String? = nil,
        storedContent: ChatAttachmentContent? = nil
    ) {
        self.id = id
        self.kind = kind
        self.filename = filename
        self.mimeType = mimeType
        self.byteCount = byteCount
        self.isMissing = isMissing
        self.textEncoding = textEncoding
        // 数据库读出来的附件给 `storedContent`（只记文件），`base64Data` 传空、摘要用存着的。
        self.content = storedContent ?? ChatAttachmentContent(base64: base64Data)
        self.contentDigest = contentDigest ?? Self.digest(base64Data)
        self.derivedFromAttachmentID = derivedFromAttachmentID
        self.sourcePDFPageNumber = sourcePDFPageNumber
        self.sourcePDFSequence = sourcePDFSequence
        self.representationNotes = representationNotes
        self.localPDFMarkdownPages = localPDFMarkdownPages
        self.folderFileName = folderFileName
    }

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case filename
        case mimeType
        case byteCount
        case isMissing
        case textEncoding
        case base64Data
        case contentDigest
        case derivedFromAttachmentID
        case sourcePDFPageNumber
        case sourcePDFSequence
        case representationNotes
        case localPDFMarkdownPages
        case folderFileName
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(ChatAttachmentKind.self, forKey: .kind)
        filename = try container.decode(String.self, forKey: .filename)
        mimeType = try container.decode(String.self, forKey: .mimeType)
        byteCount = try container.decode(Int.self, forKey: .byteCount)
        isMissing = try container.decodeIfPresent(Bool.self, forKey: .isMissing) ?? false
        textEncoding = try container.decodeIfPresent(TextFileEncoding.self, forKey: .textEncoding)
        let base64Data = try container.decode(String.self, forKey: .base64Data)
        content = ChatAttachmentContent(base64: base64Data)
        contentDigest = try container.decodeIfPresent(String.self, forKey: .contentDigest)
            ?? Self.digest(base64Data)
        derivedFromAttachmentID = try container.decodeIfPresent(UUID.self, forKey: .derivedFromAttachmentID)
        sourcePDFPageNumber = try container.decodeIfPresent(Int.self, forKey: .sourcePDFPageNumber)
        sourcePDFSequence = try container.decodeIfPresent(Int.self, forKey: .sourcePDFSequence)
        representationNotes = try container.decodeIfPresent(String.self, forKey: .representationNotes)
        localPDFMarkdownPages = try container.decodeIfPresent(
            [String].self,
            forKey: .localPDFMarkdownPages
        )
        folderFileName = try container.decodeIfPresent(String.self, forKey: .folderFileName)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(filename, forKey: .filename)
        try container.encode(mimeType, forKey: .mimeType)
        try container.encode(byteCount, forKey: .byteCount)
        try container.encode(isMissing, forKey: .isMissing)
        try container.encodeIfPresent(textEncoding, forKey: .textEncoding)
        try container.encode(base64Data, forKey: .base64Data)
        try container.encode(contentDigest, forKey: .contentDigest)
        try container.encodeIfPresent(derivedFromAttachmentID, forKey: .derivedFromAttachmentID)
        try container.encodeIfPresent(sourcePDFPageNumber, forKey: .sourcePDFPageNumber)
        try container.encodeIfPresent(sourcePDFSequence, forKey: .sourcePDFSequence)
        try container.encodeIfPresent(representationNotes, forKey: .representationNotes)
        try container.encodeIfPresent(localPDFMarkdownPages, forKey: .localPDFMarkdownPages)
        try container.encodeIfPresent(folderFileName, forKey: .folderFileName)
    }

    /// 内容按摘要比（摘要跟着内容走），不为了比较去读文件。
    static func == (lhs: ChatAttachment, rhs: ChatAttachment) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.filename == rhs.filename && lhs.mimeType == rhs.mimeType
            && lhs.byteCount == rhs.byteCount && lhs.isMissing == rhs.isMissing && lhs.textEncoding == rhs.textEncoding
            && lhs.contentDigest == rhs.contentDigest && lhs.content.isEmpty == rhs.content.isEmpty
            && lhs.derivedFromAttachmentID == rhs.derivedFromAttachmentID
            && lhs.sourcePDFPageNumber == rhs.sourcePDFPageNumber && lhs.sourcePDFSequence == rhs.sourcePDFSequence
            && lhs.representationNotes == rhs.representationNotes && lhs.localPDFMarkdownPages == rhs.localPDFMarkdownPages
            && lhs.folderFileName == rhs.folderFileName
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).lowercaseHex
    }

    var dataURL: String {
        "data:\(mimeType);base64,\(base64Data)"
    }

    var isAvailable: Bool {
        !isMissing && content.matches(digest: contentDigest)
    }

    /// 有没有内容，不读文件。
    var hasContent: Bool { !content.isEmpty }

    /// 原始字节，在文件里的直接读（不经过 base64）。
    var rawData: Data? { content.data }

    var displayName: String {
        filename.isEmpty ? "附件" : filename
    }

    /// 原文件放在对话文件夹里（第 83 条）：不解析、不带内容、不按附件上限算。
    var isInConversationFolder: Bool { folderFileName != nil }

    /// 发给模型的那一句（这次发、以后作为历史都一样）。
    var folderNote: String? {
        guard let folderFileName else { return nil }
        return "[附件“\(folderFileName)”（\(formattedByteCount)）已放进这个对话的文件夹，没有放进消息。要看内容先读文件技能（load_file_skill），再用 read_file / process_files 读。]"
    }

    var isPDFAttachment: Bool {
        // 放进文件夹的不走 PDF 那条路（不解析、不取图）；它的 base64Data 本来就是空的。
        guard folderFileName == nil else { return false }
        let normalizedMIMEType = mimeType
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        let metadataMatches = normalizedMIMEType == "application/pdf"
            || URL(fileURLWithPath: displayName).pathExtension.lowercased() == "pdf"
        if kind == .file, metadataMatches {
            return true
        }
        // Do not trust a caller-provided kind/MIME/extension. A renamed PDF
        // must still stay on the local-only route, including legacy messages
        // created before this content check existed. Scan only a small prefix
        // of the payload so ordinary image/history checks remain cheap
        // (a stored attachment reads only that prefix from its file).
        return content.looksLikePDF()
    }

    var isPDFDerivedImage: Bool {
        kind == .image && derivedFromAttachmentID != nil
    }

    var formattedByteCount: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }

    var isPlainTextAttachment: Bool {
        guard kind == .file else { return false }
        let fileExtension = URL(fileURLWithPath: displayName).pathExtension.lowercased()
        if Self.commonTextFileExtensions.contains(fileExtension) {
            return true
        }
        if UTType(filenameExtension: fileExtension)?.conforms(to: .text) == true {
            return true
        }
        let normalizedMIMEType = mimeType
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return normalizedMIMEType.hasPrefix("text/")
    }

    var supportsLocalDocumentTextExtraction: Bool {
        guard folderFileName == nil else { return false }
        if isPDFAttachment { return true }
        guard kind == .file else { return false }
        if isPlainTextAttachment { return true }
        switch URL(fileURLWithPath: displayName).pathExtension.lowercased() {
        case "docx", "rtf":
            return true
        default:
            return false
        }
    }

    /// Content-based PDF detection used as a defense-in-depth backstop for
    /// renamed or incorrectly typed files. PDF headers are required near the
    /// beginning of the file (the spec allows a small binary prefix), so a
    /// bounded prefix is sufficient and avoids decoding a whole attachment.
    static func dataLooksLikePDF(_ data: Data) -> Bool {
        data.prefix(pdfHeaderScanByteCount).range(of: pdfHeader) != nil
    }
}

enum PendingAttachmentParsingState: Equatable, Sendable {
    case parsing
    /// 图片超了上限或格式不是各家都收的，正在压成 JPEG（第 79 条）。
    case compressing
    /// 开着 Agent 选的文件正在复制到暂存处（第 83 条，大文件要一会儿）。
    case copying
    case ready(TextFileEncoding?)
    case failed(String)

    var blocksSending: Bool {
        switch self {
        case .parsing, .compressing, .copying, .failed:
            return true
        case .ready:
            return false
        }
    }
}

struct DecodedTextAttachment: Equatable, Sendable {
    var encoding: TextFileEncoding
    var text: String
}

enum TextAttachmentDecodingResult: Equatable, Sendable {
    case decoded(DecodedTextAttachment)
    case failed
}

extension TextFileEncoding {
    var foundationEncoding: String.Encoding {
        switch self {
        case .utf8:
            return .utf8
        case .utf16LittleEndian:
            return .utf16LittleEndian
        case .utf16BigEndian:
            return .utf16BigEndian
        case .utf32LittleEndian:
            return .utf32LittleEndian
        case .utf32BigEndian:
            return .utf32BigEndian
        case .gb18030:
            return Self.foundationEncoding(.GB_18030_2000)
        case .gbk:
            return Self.foundationEncoding(.GBK_95)
        case .gb2312:
            // Apple 平台不再单独提供 GB2312 转换器；GBK 完整兼容其字节集。
            return Self.foundationEncoding(.GBK_95)
        case .big5:
            return Self.foundationEncoding(.big5)
        case .big5HKSCS:
            return Self.foundationEncoding(.big5_HKSCS_1999)
        case .shiftJIS:
            return Self.foundationEncoding(.shiftJIS)
        case .eucJP:
            return Self.foundationEncoding(.EUC_JP)
        case .iso2022JP:
            return Self.foundationEncoding(.ISO_2022_JP)
        case .eucKR:
            return Self.foundationEncoding(.EUC_KR)
        case .cp949:
            return Self.foundationEncoding(.dosKorean)
        case .windows1252:
            return .windowsCP1252
        case .iso8859_1:
            return .isoLatin1
        case .macRoman:
            return .macOSRoman
        case .windows1250:
            return .windowsCP1250
        case .iso8859_2:
            return .isoLatin2
        case .windows1257:
            return Self.foundationEncoding(.windowsBalticRim)
        case .windows1251:
            return .windowsCP1251
        case .iso8859_5:
            return Self.foundationEncoding(.isoLatinCyrillic)
        case .koi8R:
            return Self.foundationEncoding(.KOI8_R)
        case .windows1253:
            return .windowsCP1253
        case .iso8859_7:
            return Self.foundationEncoding(.isoLatinGreek)
        case .windows1254:
            return .windowsCP1254
        case .iso8859_9:
            return Self.foundationEncoding(.isoLatin5)
        case .windows1255:
            return Self.foundationEncoding(.windowsHebrew)
        case .iso8859_8:
            return Self.foundationEncoding(.isoLatinHebrew)
        case .windows1256:
            return Self.foundationEncoding(.windowsArabic)
        case .iso8859_6:
            return Self.foundationEncoding(.isoLatinArabic)
        case .windows1258:
            return Self.foundationEncoding(.windowsVietnamese)
        case .iso8859_11:
            return Self.foundationEncoding(.isoLatinThai)
        }
    }

    private static func foundationEncoding(_ encoding: CFStringEncodings) -> String.Encoding {
        let rawValue = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(encoding.rawValue)
        )
        return String.Encoding(rawValue: rawValue)
    }
}

enum TextAttachmentDecoder {
    /// 阈值 N：不超过 N 时用全文比较，超过 N 时从首、中、尾合计抽取 N。
    /// 本机低功耗基准后取 0.5 MiB，在识别余量、速度和内存之间折中。
    static let automaticEvaluationByteLimit = 512 * 1024

    static func decode(
        data: Data,
        settings: TextEncodingSettings
    ) -> TextAttachmentDecodingResult {
        guard !data.isEmpty else { return .failed }

        switch settings.mode {
        case .automatic:
            return decodeAutomatically(
                data: data,
                candidates: settings.automaticCandidateEncodings
            )
        case .manual:
            guard let text = decode(data: data, using: settings.manualEncoding),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failed
            }
            return .decoded(
                DecodedTextAttachment(
                    encoding: settings.manualEncoding,
                    text: text
                )
            )
        }
    }

    static func decode(data: Data, using encoding: TextFileEncoding) -> String? {
        guard var text = String(data: data, encoding: encoding.foundationEncoding) else {
            return nil
        }
        while text.unicodeScalars.first?.value == 0xFEFF {
            text.removeFirst()
        }
        return text
    }

    private struct EvaluationSegment {
        var data: Data
        var canTrimStart: Bool
        var canTrimEnd: Bool
    }

    private struct EvaluationPlan {
        var segments: [EvaluationSegment]
        var usesFullData: Bool
    }

    private struct CandidateAssessment {
        var encoding: TextFileEncoding
        var text: String
        var languageSample: String
        var score: Double
    }

    private static func decodeAutomatically(
        data: Data,
        candidates: [TextFileEncoding]
    ) -> TextAttachmentDecodingResult {
        if let bomEncoding = byteOrderMarkEncoding(in: data),
           candidates.contains(bomEncoding),
           let text = decode(data: data, using: bomEncoding),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .decoded(DecodedTextAttachment(encoding: bomEncoding, text: text))
        }

        let plan = evaluationPlan(for: data)
        if candidates.contains(.utf8),
           let sampledUTF8Segments = decodeSegments(plan: plan, using: .utf8),
           automaticTextQuality(sampledUTF8Segments) >= 0.72 {
            let sampledUTF8 = sampledUTF8Segments.joined(separator: "\n")
            if let fullUTF8 = plan.usesFullData
                ? sampledUTF8
                : decode(data: data, using: .utf8),
               !fullUTF8.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .decoded(DecodedTextAttachment(encoding: .utf8, text: fullUTF8))
            }
        }

        let remainingCandidates = candidates.filter { $0 != .utf8 }
        let suggestedEncoding = systemSuggestedEncoding(
            for: plan,
            candidates: remainingCandidates
        )

        var assessments: [CandidateAssessment] = []
        assessments.reserveCapacity(remainingCandidates.count)
        for encoding in remainingCandidates {
            // 无 BOM 的 UTF-16/UTF-32 很容易把任意偶数字节文件“强行”解成文字。
            // 只有字节排列本身有 Unicode 特征，或系统检测明确建议时才纳入候选。
            if encoding.isUnicode,
               nullPatternAffinity(of: data, for: encoding) == 0,
               encoding != suggestedEncoding {
                continue
            }

            guard let decodedSegments = decodeSegments(plan: plan, using: encoding) else {
                continue
            }
            let text = decodedSegments.joined(separator: "\n")
            guard
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }

            var score = automaticTextQuality(decodedSegments)
            score += nullPatternAffinity(of: data, for: encoding)
            score += multibyteStructureAffinity(of: data, for: encoding)
            if encoding == suggestedEncoding {
                // 系统检测只作轻量排序依据，最终仍与文字质量、语言和
                // 字节结构共同决定自动回退顺序。
                score += 0.08
            }
            assessments.append(
                CandidateAssessment(
                    encoding: encoding,
                    text: text,
                    languageSample: languageSample(from: decodedSegments),
                    score: score
                )
            )
        }

        var distinctAssessments = deduplicated(assessments)
        distinctAssessments.sort {
            if $0.score == $1.score {
                return encodingPreference($0.encoding) < encodingPreference($1.encoding)
            }
            return $0.score > $1.score
        }
        let languageAssessmentEncodings = Set(
            distinctAssessments.prefix(8).map(\.encoding)
        )
        for index in distinctAssessments.indices
            where languageAssessmentEncodings.contains(distinctAssessments[index].encoding) {
            distinctAssessments[index].score += languageAffinity(
                of: distinctAssessments[index].languageSample,
                for: distinctAssessments[index].encoding.category
            ) * 0.28
        }
        distinctAssessments.sort {
                if $0.score == $1.score {
                    return encodingPreference($0.encoding) < encodingPreference($1.encoding)
                }
                return $0.score > $1.score
        }

        guard distinctAssessments.first?.score ?? 0 >= 0.55 else {
            return .failed
        }

        // 自动模式不会因候选接近而停下来要求用户确认。按综合得分从高到低
        // 尝试全文解码；第一名若只在样本上成立，则自动回退到下一名。
        for assessment in distinctAssessments where assessment.score >= 0.55 {
            let fullText = plan.usesFullData
                ? assessment.text
                : decode(data: data, using: assessment.encoding)
            guard let fullText,
                  !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            return .decoded(
                DecodedTextAttachment(
                    encoding: assessment.encoding,
                    text: fullText
                )
            )
        }
        return .failed
    }

    private static func evaluationPlan(for data: Data) -> EvaluationPlan {
        let limit = automaticEvaluationByteLimit
        guard data.count > limit else {
            return EvaluationPlan(
                segments: [
                    EvaluationSegment(
                        data: data,
                        canTrimStart: false,
                        canTrimEnd: false
                    )
                ],
                usesFullData: true
            )
        }

        let firstCount = limit / 3
        let middleCount = limit / 3
        let lastCount = limit - firstCount - middleCount
        let middleStart = max(firstCount, (data.count - middleCount) / 2)
        let lastStart = data.count - lastCount

        return EvaluationPlan(
            segments: [
                EvaluationSegment(
                    data: data.subdata(in: 0..<firstCount),
                    canTrimStart: false,
                    canTrimEnd: true
                ),
                EvaluationSegment(
                    data: data.subdata(in: middleStart..<(middleStart + middleCount)),
                    canTrimStart: true,
                    canTrimEnd: true
                ),
                EvaluationSegment(
                    data: data.subdata(in: lastStart..<data.count),
                    canTrimStart: true,
                    canTrimEnd: false
                )
            ],
            usesFullData: false
        )
    }

    private static func decodeSegments(
        plan: EvaluationPlan,
        using encoding: TextFileEncoding
    ) -> [String]? {
        let segments = encoding == .iso2022JP && !plan.usesFullData
            ? Array(plan.segments.prefix(1))
            : plan.segments
        var decodedSegments: [String] = []
        decodedSegments.reserveCapacity(segments.count)
        for segment in segments {
            guard let text = decode(segment: segment, using: encoding) else {
                return nil
            }
            decodedSegments.append(text)
        }
        return decodedSegments
    }

    private static func decode(
        segment: EvaluationSegment,
        using encoding: TextFileEncoding
    ) -> String? {
        if let text = decode(data: segment.data, using: encoding) {
            return text
        }

        let maxStartTrim = segment.canTrimStart ? min(4, segment.data.count) : 0
        let maxEndTrim = segment.canTrimEnd ? min(4, segment.data.count) : 0
        guard maxStartTrim + maxEndTrim > 0 else { return nil }
        for totalTrim in 1...(maxStartTrim + maxEndTrim) {
            for startTrim in 0...min(totalTrim, maxStartTrim) {
                let endTrim = totalTrim - startTrim
                guard endTrim <= maxEndTrim,
                      startTrim + endTrim < segment.data.count else {
                    continue
                }
                let lower = segment.data.startIndex + startTrim
                let upper = segment.data.endIndex - endTrim
                if let text = decode(
                    data: Data(segment.data[lower..<upper]),
                    using: encoding
                ) {
                    return text
                }
            }
        }
        return nil
    }

    private static func byteOrderMarkEncoding(in data: Data) -> TextFileEncoding? {
        if data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            return .utf32BigEndian
        }
        if data.starts(with: [0xFF, 0xFE, 0x00, 0x00]) {
            return .utf32LittleEndian
        }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return .utf8
        }
        if data.starts(with: [0xFE, 0xFF]) {
            return .utf16BigEndian
        }
        if data.starts(with: [0xFF, 0xFE]) {
            return .utf16LittleEndian
        }
        return nil
    }

    private static func systemSuggestedEncoding(
        for plan: EvaluationPlan,
        candidates: [TextFileEncoding]
    ) -> TextFileEncoding? {
        var votes: [TextFileEncoding: (count: Int, firstIndex: Int)] = [:]
        for (index, segment) in plan.segments.enumerated() {
            guard let suggestion = systemSuggestedEncoding(
                for: segment.data,
                candidates: candidates
            ) else {
                continue
            }
            if let existing = votes[suggestion] {
                votes[suggestion] = (existing.count + 1, existing.firstIndex)
            } else {
                votes[suggestion] = (1, index)
            }
        }

        return votes.max { lhs, rhs in
            if lhs.value.count == rhs.value.count {
                return lhs.value.firstIndex > rhs.value.firstIndex
            }
            return lhs.value.count < rhs.value.count
        }?.key
    }

    private static func systemSuggestedEncoding(
        for data: Data,
        candidates: [TextFileEncoding]
    ) -> TextFileEncoding? {
        guard !data.isEmpty, !candidates.isEmpty else { return nil }
        let options: [StringEncodingDetectionOptionsKey: Any] = [
            .suggestedEncodingsKey: candidates.map {
                NSNumber(value: $0.foundationEncoding.rawValue)
            },
            .useOnlySuggestedEncodingsKey: true,
            .allowLossyKey: false
        ]

        var convertedString: NSString?
        var usedLossyConversion = ObjCBool(false)
        let rawEncoding = NSString.stringEncoding(
            for: data,
            encodingOptions: options,
            convertedString: &convertedString,
            usedLossyConversion: &usedLossyConversion
        )
        guard !usedLossyConversion.boolValue else { return nil }
        return candidates.first {
            $0.foundationEncoding.rawValue == rawEncoding
        }
    }

    private static func automaticTextQuality(_ segments: [String]) -> Double {
        var scalarCount = 0
        var controlCount = 0
        var nulCount = 0
        var replacementCount = 0
        var letterOrNumberCount = 0
        let perSegmentLimit = max(1, 80_000 / max(1, segments.count))

        for text in segments {
            for scalar in text.unicodeScalars.prefix(perSegmentLimit) {
                scalarCount += 1
                switch scalar.value {
                case 0:
                    nulCount += 1
                case 0xFFFD:
                    replacementCount += 1
                case 0x09, 0x0A, 0x0D:
                    break
                case 0x00...0x1F, 0x7F...0x9F:
                    controlCount += 1
                default:
                    break
                }
                switch scalar.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter,
                     .modifierLetter, .otherLetter, .decimalNumber,
                     .letterNumber, .otherNumber:
                    letterOrNumberCount += 1
                default:
                    break
                }
            }
        }

        guard scalarCount > 0 else { return 0 }
        let count = Double(scalarCount)
        var score = 1.0
        score -= Double(controlCount) / count * 12.0
        score -= Double(nulCount) / count * 24.0
        score -= Double(replacementCount) / count * 24.0
        if scalarCount >= 20, Double(letterOrNumberCount) / count < 0.08 {
            score -= 0.25
        }
        return max(0, min(1, score))
    }

    private static func languageSample(from segments: [String]) -> String {
        guard !segments.isEmpty else { return "" }
        let perSegmentLimit = max(1, 16_000 / segments.count)
        return segments
            .map { String($0.prefix(perSegmentLimit)) }
            .joined(separator: "\n")
    }

    private static func balancedByteSample(
        from data: Data,
        byteLimit: Int
    ) -> Data {
        guard byteLimit > 0, data.count > byteLimit else { return data }
        let firstCount = byteLimit / 3
        let middleCount = byteLimit / 3
        let lastCount = byteLimit - firstCount - middleCount
        let middleStart = max(firstCount, (data.count - middleCount) / 2)
        let lastStart = data.count - lastCount

        var sample = Data()
        sample.reserveCapacity(byteLimit + 2)
        sample.append(data.subdata(in: 0..<firstCount))
        sample.append(0x20)
        sample.append(data.subdata(in: middleStart..<(middleStart + middleCount)))
        sample.append(0x20)
        sample.append(data.subdata(in: lastStart..<data.count))
        return sample
    }

    private static func nullPatternAffinity(
        of data: Data,
        for encoding: TextFileEncoding
    ) -> Double {
        let bytes = data.prefix(4_096)
        guard bytes.count >= 8 else { return 0 }
        let array = Array(bytes)

        func zeroRatio(at positions: Set<Int>, modulo: Int) -> Double {
            var total = 0
            var zeroes = 0
            for (index, byte) in array.enumerated() where positions.contains(index % modulo) {
                total += 1
                if byte == 0 { zeroes += 1 }
            }
            return total == 0 ? 0 : Double(zeroes) / Double(total)
        }

        switch encoding {
        case .utf16LittleEndian:
            return zeroRatio(at: [1], modulo: 2) >= 0.45 ? 0.34 : 0
        case .utf16BigEndian:
            return zeroRatio(at: [0], modulo: 2) >= 0.45 ? 0.34 : 0
        case .utf32LittleEndian:
            return zeroRatio(at: [1, 2, 3], modulo: 4) >= 0.72 ? 0.42 : 0
        case .utf32BigEndian:
            return zeroRatio(at: [0, 1, 2], modulo: 4) >= 0.72 ? 0.42 : 0
        default:
            return 0
        }
    }

    private static func multibyteStructureAffinity(
        of data: Data,
        for encoding: TextFileEncoding
    ) -> Double {
        let bytes = Array(balancedByteSample(from: data, byteLimit: 65_536))
        guard !bytes.isEmpty else { return 0 }

        if encoding == .iso2022JP {
            for index in bytes.indices.dropLast(2)
                where bytes[index] == 0x1B
                    && (bytes[index + 1] == 0x24 || bytes[index + 1] == 0x28) {
                return 0.52
            }
            return 0
        }

        switch encoding {
        case .gb18030, .gbk, .gb2312, .big5, .big5HKSCS,
             .shiftJIS, .eucJP, .eucKR, .cp949:
            break
        default:
            return 0
        }

        let highByteCount = bytes.reduce(into: 0) { count, byte in
            if byte >= 0x80 { count += 1 }
        }
        guard highByteCount > 0 else { return 0 }

        var index = 0
        var recognizedHighBytes = 0
        var gb18030FourByteSequenceCount = 0

        func countHighBytes(in range: Range<Int>) -> Int {
            range.reduce(into: 0) { count, position in
                if bytes[position] >= 0x80 { count += 1 }
            }
        }

        while index < bytes.count {
            let byte = bytes[index]
            guard byte >= 0x80 else {
                index += 1
                continue
            }

            let consumed: Int
            switch encoding {
            case .gb18030:
                if index + 3 < bytes.count,
                   (0x81...0xFE).contains(byte),
                   (0x30...0x39).contains(bytes[index + 1]),
                   (0x81...0xFE).contains(bytes[index + 2]),
                   (0x30...0x39).contains(bytes[index + 3]) {
                    consumed = 4
                    gb18030FourByteSequenceCount += 1
                } else if index + 1 < bytes.count,
                          (0x81...0xFE).contains(byte),
                          ((0x40...0x7E).contains(bytes[index + 1])
                              || (0x80...0xFE).contains(bytes[index + 1])) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            case .gbk, .gb2312:
                if index + 1 < bytes.count,
                   (0x81...0xFE).contains(byte),
                   ((0x40...0x7E).contains(bytes[index + 1])
                       || (0x80...0xFE).contains(bytes[index + 1])) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            case .big5, .big5HKSCS:
                if index + 1 < bytes.count,
                   (0x81...0xFE).contains(byte),
                   ((0x40...0x7E).contains(bytes[index + 1])
                       || (0xA1...0xFE).contains(bytes[index + 1])) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            case .shiftJIS:
                if (0xA1...0xDF).contains(byte) {
                    consumed = 1
                    recognizedHighBytes += 1
                } else if index + 1 < bytes.count,
                          ((0x81...0x9F).contains(byte) || (0xE0...0xFC).contains(byte)),
                          ((0x40...0x7E).contains(bytes[index + 1])
                              || (0x80...0xFC).contains(bytes[index + 1])) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            case .eucJP:
                if index + 2 < bytes.count,
                   byte == 0x8F,
                   (0xA1...0xFE).contains(bytes[index + 1]),
                   (0xA1...0xFE).contains(bytes[index + 2]) {
                    consumed = 3
                } else if index + 1 < bytes.count,
                          byte == 0x8E,
                          (0xA1...0xDF).contains(bytes[index + 1]) {
                    consumed = 2
                } else if index + 1 < bytes.count,
                          (0xA1...0xFE).contains(byte),
                          (0xA1...0xFE).contains(bytes[index + 1]) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            case .eucKR:
                if index + 1 < bytes.count,
                   (0xA1...0xFE).contains(byte),
                   (0xA1...0xFE).contains(bytes[index + 1]) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            case .cp949:
                if index + 1 < bytes.count,
                   (0x81...0xFE).contains(byte),
                   ((0x41...0x5A).contains(bytes[index + 1])
                       || (0x61...0x7A).contains(bytes[index + 1])
                       || (0x81...0xFE).contains(bytes[index + 1])) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            default:
                consumed = 1
            }

            if consumed > 1 {
                recognizedHighBytes += countHighBytes(in: index..<(index + consumed))
            }
            index += consumed
        }

        let coverage = Double(recognizedHighBytes) / Double(highByteCount)
        let density = Double(highByteCount) / Double(bytes.count)
        var affinity = 0.32 * coverage * min(1, density * 4)
        if encoding == .gb18030, gb18030FourByteSequenceCount > 0 {
            affinity += 0.38
        }
        return min(0.70, affinity)
    }

    private static func languageAffinity(
        of text: String,
        for category: TextFileEncodingCategory
    ) -> Double {
        guard category != .unicode else { return 0 }
        let sample = String(text.prefix(16_000))
        guard sample.unicodeScalars.contains(where: { $0.value > 0x7F }) else {
            return 0
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 6)
        let probabilities = Dictionary(
            uniqueKeysWithValues: hypotheses.map { ($0.key.rawValue, $0.value) }
        )

        let languageCodes: [String]
        switch category {
        case .unicode:
            languageCodes = []
        case .simplifiedChinese:
            languageCodes = ["zh-Hans", "zh"]
        case .traditionalChinese:
            languageCodes = ["zh-Hant", "zh"]
        case .japanese:
            languageCodes = ["ja"]
        case .korean:
            languageCodes = ["ko"]
        case .westernEuropean:
            languageCodes = ["en", "fr", "de", "es", "it", "pt", "nl", "sv", "da", "no"]
        case .centralEuropean:
            languageCodes = ["pl", "cs", "sk", "hu", "ro", "hr", "sl", "lt", "lv", "et"]
        case .cyrillic:
            languageCodes = ["ru", "uk", "bg", "sr", "mk"]
        case .greekAndTurkish:
            languageCodes = ["el", "tr"]
        case .middleEastern:
            languageCodes = ["ar", "he", "fa", "ur"]
        case .southeastAsian:
            languageCodes = ["th", "vi"]
        }
        return languageCodes.compactMap { probabilities[$0] }.max() ?? 0
    }

    private static func deduplicated(
        _ assessments: [CandidateAssessment]
    ) -> [CandidateAssessment] {
        var byTextDigest: [String: CandidateAssessment] = [:]
        for assessment in assessments {
            let digest = SHA256.hash(data: Data(assessment.text.utf8)).lowercaseHex
            guard let existing = byTextDigest[digest] else {
                byTextDigest[digest] = assessment
                continue
            }
            if assessment.score > existing.score
                || (assessment.score == existing.score
                    && encodingPreference(assessment.encoding) < encodingPreference(existing.encoding)) {
                byTextDigest[digest] = assessment
            }
        }
        return Array(byTextDigest.values)
    }

    private static func encodingPreference(_ encoding: TextFileEncoding) -> Int {
        TextFileEncoding.allCases.firstIndex(of: encoding) ?? Int.max
    }

}

extension ChatAttachment {
    var textFallback: String? {
        guard folderFileName == nil else { return nil }
        let trimmedFilename = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileExtension = URL(fileURLWithPath: trimmedFilename.isEmpty ? filename : trimmedFilename)
            .pathExtension
            .lowercased()

        guard let data = rawData else {
            return nil
        }

        // A legacy or incorrectly typed attachment can still contain a PDF.
        // Recognize it by bytes before applying the ordinary file-only
        // fallbacks, so callers never need to trust the imported kind.
        if isPDFAttachment {
            return pdfTextFallback(for: data)
        }

        guard kind == .file else {
            return nil
        }

        if let text = plainTextFallback(for: data) {
            return text
        }

        switch fileExtension {
        case "docx":
            return docxTextFallback(for: data)
        case "rtf":
            return attributedTextFallback(for: data, documentType: .rtf)
        default:
            return nil
        }
    }

    func extractedText(maxCharacters: Int) -> String? {
        guard let text = textFallback?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }

        guard maxCharacters > 0, text.count > maxCharacters else {
            return text
        }

        let excerpt = String(text.prefix(maxCharacters))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        \(excerpt)

        [附件内容过长，已截断至前 \(maxCharacters) 个字符。]
        """
    }

    func extractedTextSection(maxCharacters: Int) -> String? {
        guard let extractedText = extractedText(maxCharacters: maxCharacters) else {
            return nil
        }

        return """
        [附件: \(displayName), \(mimeType), \(formattedByteCount)]
        [附件正文开始]
        \(extractedText)
        [附件正文结束]
        """
    }

    private func plainTextFallback(for data: Data) -> String? {
        guard isPlainTextAttachment else {
            return nil
        }

        let decodedText: String?
        if let textEncoding {
            decodedText = TextAttachmentDecoder.decode(data: data, using: textEncoding)
        } else {
            switch TextAttachmentDecoder.decode(data: data, settings: .defaults) {
            case let .decoded(result):
                decodedText = result.text
            case .failed:
                decodedText = nil
            }
        }

        let text = decodedText?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    private func attributedTextFallback(for data: Data, documentType: NSAttributedString.DocumentType) -> String? {
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: documentType
        ]

        guard let attributedString = try? NSAttributedString(
            data: data,
            options: options,
            documentAttributes: nil
        ) else {
            return nil
        }

        let text = attributedString.string.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private func pdfTextFallback(for data: Data) -> String? {
        let text = resolvedLocalPDFMarkdownPages(
            sourceData: data,
            maxCharacters: Self.maxPromptTextFallbackCharacterCount
        )
            .joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Return the parser-persisted page Markdown when available. Older
    /// messages are rebuilt from their local PDF bytes using the same heading
    /// and scan-page wording. The result never contains image bytes or local
    /// file URLs.
    func resolvedLocalPDFMarkdownPages(maxCharacters: Int) -> [String] {
        let sourceData = rawData
        return resolvedLocalPDFMarkdownPages(
            sourceData: sourceData,
            maxCharacters: maxCharacters
        )
    }

    private func resolvedLocalPDFMarkdownPages(
        sourceData: Data?,
        maxCharacters: Int
    ) -> [String] {
        if let stored = localPDFMarkdownPages, !stored.isEmpty {
            return boundedPDFMarkdownPages(stored, maxCharacters: maxCharacters)
        }
        guard let sourceData,
              let document = PDFDocument(data: sourceData),
              document.pageCount > 0 else {
            return []
        }
        return boundedPDFMarkdownPages(Self.localPDFMarkdownPages(document: document), maxCharacters: maxCharacters)
    }

    /// 每页一段"## 第 N 页"加这页的文字；对话文件夹里的 PDF 用 read_file 读文字时也用它（第 83 条，没文字的页换一句话）。
    static func localPDFMarkdownPages(
        document: PDFDocument,
        emptyPageNote: String = "> 本页没有可提取的文字层；如有视觉内容，将以真实图片块紧随本页。"
    ) -> [String] {
        var pages: [String] = []
        pages.reserveCapacity(document.pageCount)
        for pageIndex in 0..<document.pageCount {
            let pageText = document.page(at: pageIndex)?.string?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let body = pageText.isEmpty ? emptyPageNote : pageText
            pages.append("## 第 \(pageIndex + 1) 页\n\n\(body)")
        }
        return pages
    }

    private func boundedPDFMarkdownPages(
        _ pages: [String],
        maxCharacters: Int
    ) -> [String] {
        guard maxCharacters > 0 else { return [] }
        var remaining = maxCharacters
        var result: [String] = []
        result.reserveCapacity(pages.count)

        for (index, rawPage) in pages.enumerated() {
            let page = rawPage.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !page.isEmpty else {
                result.append("## 第 \(index + 1) 页\n\n> 本页没有可用的本地文字表示。")
                continue
            }
            guard remaining > 0 else {
                result.append(
                    "## 第 \(index + 1) 页\n\n> PDF 文字内容已达到本地字符预算，本页文字未继续加入模型上下文。"
                )
                continue
            }
            if page.count <= remaining {
                result.append(page)
                remaining -= page.count
            } else {
                let prefix = String(page.prefix(remaining))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                result.append(
                    prefix
                        + "\n\n> PDF 文字内容过长，已按本地字符预算截断。"
                )
                remaining = 0
            }
        }
        return result
    }

    private func docxTextFallback(for data: Data) -> String? {
        guard let documentData = Self.zipEntryData(named: "word/document.xml", in: data) else {
            return nil
        }

        let parser = WordDocumentTextParser()
        let xmlParser = XMLParser(data: documentData)
        xmlParser.delegate = parser
        guard xmlParser.parse() else {
            return nil
        }

        let text = parser.text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// 压缩包里某一项解开后的内容（docx、pptx、xlsx 都是 zip）；第 97 条 AI 写出的 Office 文件也用它检查能不能打开。
    static func zipEntry(named name: String, in zipData: Data) -> Data? { zipEntryData(named: name, in: zipData) }

    private static func zipEntryData(named targetName: String, in zipData: Data) -> Data? {
        guard let centralDirectory = centralDirectory(in: zipData) else {
            return nil
        }

        var offset = centralDirectory.offset
        let endOffset = centralDirectory.offset + centralDirectory.size

        while offset + 46 <= endOffset, offset + 46 <= zipData.count {
            guard readUInt32LE(from: zipData, at: offset) == 0x0201_4B50,
                  let compressionMethod = readUInt16LE(from: zipData, at: offset + 10),
                  let compressedSize = readUInt32LE(from: zipData, at: offset + 20),
                  let uncompressedSize = readUInt32LE(from: zipData, at: offset + 24),
                  let filenameLength = readUInt16LE(from: zipData, at: offset + 28),
                  let extraLength = readUInt16LE(from: zipData, at: offset + 30),
                  let commentLength = readUInt16LE(from: zipData, at: offset + 32),
                  let localHeaderOffset = readUInt32LE(from: zipData, at: offset + 42) else {
                return nil
            }

            let filenameStart = offset + 46
            let filenameEnd = filenameStart + Int(filenameLength)
            guard filenameEnd <= zipData.count,
                  let filename = String(data: zipData[filenameStart..<filenameEnd], encoding: .utf8) else {
                return nil
            }

            if filename == targetName {
                return localFileData(
                    in: zipData,
                    offset: Int(localHeaderOffset),
                    compressionMethod: compressionMethod,
                    compressedSize: Int(compressedSize),
                    uncompressedSize: Int(uncompressedSize)
                )
            }

            offset += 46 + Int(filenameLength) + Int(extraLength) + Int(commentLength)
        }

        return nil
    }

    private static func centralDirectory(in zipData: Data) -> (offset: Int, size: Int)? {
        let minimumEOCDSize = 22
        guard zipData.count >= minimumEOCDSize else {
            return nil
        }

        let maxCommentLength = 65_535
        let searchStart = max(0, zipData.count - minimumEOCDSize - maxCommentLength)

        for offset in stride(from: zipData.count - minimumEOCDSize, through: searchStart, by: -1) {
            guard readUInt32LE(from: zipData, at: offset) == 0x0605_4B50,
                  let size = readUInt32LE(from: zipData, at: offset + 12),
                  let directoryOffset = readUInt32LE(from: zipData, at: offset + 16) else {
                continue
            }

            let directoryOffsetInt = Int(directoryOffset)
            let sizeInt = Int(size)
            guard directoryOffsetInt >= 0,
                  sizeInt >= 0,
                  directoryOffsetInt + sizeInt <= zipData.count else {
                return nil
            }
            return (directoryOffsetInt, sizeInt)
        }

        return nil
    }

    private static func localFileData(
        in zipData: Data,
        offset: Int,
        compressionMethod: UInt16,
        compressedSize: Int,
        uncompressedSize: Int
    ) -> Data? {
        guard offset + 30 <= zipData.count,
              readUInt32LE(from: zipData, at: offset) == 0x0403_4B50,
              let filenameLength = readUInt16LE(from: zipData, at: offset + 26),
              let extraLength = readUInt16LE(from: zipData, at: offset + 28) else {
            return nil
        }

        let dataStart = offset + 30 + Int(filenameLength) + Int(extraLength)
        let dataEnd = dataStart + compressedSize
        guard dataStart >= 0, dataEnd <= zipData.count else {
            return nil
        }

        let compressedData = zipData[dataStart..<dataEnd]
        switch compressionMethod {
        case 0:
            return Data(compressedData)
        case 8:
            return inflateRawDeflate(Data(compressedData), uncompressedSize: uncompressedSize)
        default:
            return nil
        }
    }

    private static func inflateRawDeflate(_ data: Data, uncompressedSize: Int) -> Data? {
        guard !data.isEmpty else {
            return Data()
        }

        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            return nil
        }
        defer {
            inflateEnd(&stream)
        }

        let outputCapacity = max(uncompressedSize, 1)
        var output = Data(count: outputCapacity)
        let status = data.withUnsafeBytes { inputBuffer -> Int32 in
            guard let inputBase = inputBuffer.baseAddress else {
                return Z_DATA_ERROR
            }

            return output.withUnsafeMutableBytes { outputBuffer -> Int32 in
                guard let outputBase = outputBuffer.baseAddress else {
                    return Z_MEM_ERROR
                }

                stream.next_in = UnsafeMutablePointer<Bytef>(
                    mutating: inputBase.assumingMemoryBound(to: Bytef.self)
                )
                stream.avail_in = uInt(data.count)
                stream.next_out = outputBase.assumingMemoryBound(to: Bytef.self)
                stream.avail_out = uInt(outputCapacity)
                return inflate(&stream, Z_FINISH)
            }
        }

        guard status == Z_STREAM_END else {
            return nil
        }

        output.count = output.count - Int(stream.avail_out)
        return output
    }

    private static func readUInt16LE(from data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else {
            return nil
        }

        return UInt16(data[offset])
            | UInt16(data[offset + 1]) << 8
    }

    private static func readUInt32LE(from data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else {
            return nil
        }

        return UInt32(data[offset])
            | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16
            | UInt32(data[offset + 3]) << 24
    }
}

private final class WordDocumentTextParser: NSObject, XMLParserDelegate {
    private var chunks: [String] = []
    private var isReadingText = false

    var text: String {
        normalized(chunks.joined())
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = qName ?? elementName
        if isElement(name, named: "t") {
            isReadingText = true
        } else if isElement(name, named: "tab") {
            chunks.append(" ")
        } else if isElement(name, named: "br") || isElement(name, named: "cr") {
            chunks.append("\n")
        }
    }

    func parser(
        _ parser: XMLParser,
        foundCharacters string: String
    ) {
        if isReadingText {
            chunks.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = qName ?? elementName
        if isElement(name, named: "t") {
            isReadingText = false
        } else if isElement(name, named: "p") {
            chunks.append("\n")
        }
    }

    private func isElement(_ elementName: String, named localName: String) -> Bool {
        elementName == localName || elementName.hasSuffix(":\(localName)")
    }

    private func normalized(_ text: String) -> String {
        text
            .components(separatedBy: .newlines)
            .map { line in
                line
                    .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .joined(separator: "\n")
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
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
              lhs.processSegments == rhs.processSegments else {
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
