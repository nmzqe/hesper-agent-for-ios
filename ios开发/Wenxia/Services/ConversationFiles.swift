// 2026-10-26（问题清单第 81 条）：每个对话一个文件夹。
// 用户："agent模式多一个虚拟文件夹 当开启agent模式 我们可以把支持的文件放进去 然后给ai工具叫他们读取处理"；
// "一个虚拟文件对应一个对话"；删对话时文件夹一起删（第 79 条 21:5x）。
// 开着 Agent 时用户发的附件原文件存一份进来（ChatStore.saveAttachmentsToConversationFolder），AI 用文件技能读写（ConversationFileTools.swift），
// 界面在对话设置里能看、能删（ConversationFolderPage）。
//
// 存放：Application Support/ConversationFiles/<对话 ID>/<文件名>；同目录 .wx-files.json 记每个文件是谁放的（用户 / AI）。
// 第 98 条（10-31 用户："98快做吧"）：能建子文件夹。文件的 `name` 是相对这个对话文件夹的路径（"资料/2024/报表.xlsx"），
// 每一层照原来文件名的规矩查（`validatedPath`）；索引里也按路径记。文件夹不能叫对话文件夹编号那样（c + 8 位十六进制），
// 这样"c1a2b3c4d/报表.xlsx"照旧只当别的对话的文件，原来存下的卡片、链接不用改写法。
// 第 83 条：开着 Agent 时附件（图片以外）不解析，选好就复制到暂存处（`stage`），发送时放进当时那个对话的文件夹（`placeStagedFile`），
// 不读进内存、不限大小（只看手机空间）。

import CryptoKit
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// 文件夹里的一个文件。
struct ConversationFileInfo: Equatable, Sendable, Identifiable {
    var id: String { name }
    /// 相对这个对话文件夹的路径（第 98 条），在最上面一层的就是文件名。
    let name: String
    let byteCount: Int
    let modifiedAt: Date
    let source: ConversationFileSource

    /// 最后一层的名字（文件夹页面里一行显示的）。
    var fileName: String { ConversationFiles.lastName(name) }
}

/// 文件夹页面里的一个子文件夹（第 98 条）。
struct ConversationSubfolder: Equatable, Sendable, Identifiable {
    var id: String { path }
    let path: String
    /// 里面所有层一共几个文件。
    let fileCount: Int

    var name: String { ConversationFiles.lastName(path) }
}

/// 一个对话的文件夹概况（设置里"文件夹"那一页）。
struct ConversationFolderSummary: Equatable, Sendable, Identifiable {
    /// 对话 ID。
    let id: UUID
    let fileCount: Int
    let byteCount: Int
    let modifiedAt: Date
}

/// 回收站里的一项（第 122 条）：原来在哪、什么时候删的、谁删的；`sources` 是它（和里面的文件）原来记的"谁放的"，
/// 键是相对它自己的后缀（文件本身是空串，文件夹里的是"/子路径"），恢复时接回新路径后面。
struct ConversationTrashItem: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let originalPath: String
    let deletedAt: Date
    let isFolder: Bool
    let byAI: Bool
    var sources: [String: ConversationFileSource]
    /// 第 144 条：AI 覆盖文件前放进来的旧版（不是删的）；旧记录没有这一项。
    var replaced: Bool? = nil

    var name: String { ConversationFiles.lastName(originalPath) }

    /// 还剩几天自动删（不足一天算 1 天）。
    var daysLeft: Int {
        let left = deletedAt.addingTimeInterval(TimeInterval(ConversationFiles.trashDays) * 86_400).timeIntervalSinceNow
        return max(1, Int((left / 86_400).rounded(.up)))
    }
}

/// 谁放进来的：用户（发的附件、在文件夹页面加的）还是 AI 写的。
enum ConversationFileSource: String, Codable, Sendable {
    case user
    case ai
    /// 第 184 条（11-13）：AI 用 web_page_download 从网页存进来的。
    case web

    /// 文件夹页每个文件下面的小字：用户放的不写来源，AI 的写"AI 生成/编辑"（第 131 条，用户："不要说是ai写的ai生成的 就说ai生成/编辑就行 也不要说你的"）。
    var label: String? {
        switch self {
        case .user: return nil
        case .ai: return "AI 生成/编辑"
        case .web: return "网页下载"
        }
    }
}

enum ConversationFileError: Error, Equatable {
    case invalidName(String)
    case notFound(String)
    case alreadyExists(String)
    /// 第 98 条：要的是文件，这个路径却是子文件夹。
    case isFolder(String)
    case unknownFolder(String)
    case otherFoldersOff
    case io(String)

    /// 给模型的 error_code。
    var code: String {
        switch self {
        case .invalidName: return "invalid_name"
        case .notFound: return "file_not_found"
        case .alreadyExists: return "file_exists"
        case .isFolder: return "is_folder"
        case .unknownFolder: return "folder_not_found"
        case .otherFoldersOff: return "other_folders_off"
        case .io: return "io_error"
        }
    }

    var message: String {
        switch self {
        case let .invalidName(name):
            return "名字“\(name)”不能用：用 / 分子文件夹，每一层不能空、不能以点开头、不能带 \\ : 和控制字符，最多 \(ConversationFiles.maxNameLength) 个字；"
                + "文件夹不能叫 c 加 8 位十六进制数（那是对话文件夹编号的写法）。"
        case let .notFound(name):
            return "文件夹里没有“\(name)”。"
        case let .alreadyExists(name):
            return "文件夹里已经有“\(name)”了。"
        case let .isFolder(name):
            return "“\(name)”是子文件夹，不是文件。"
        case let .unknownFolder(id):
            return "没有编号是 \(id) 的对话文件夹。"
        case .otherFoldersOff:
            return "设置里没有打开“" + AdvancedTools.crossConversationFoldersTitle + "”，只能用这个对话自己的文件夹。"
        case let .io(detail):
            return "读写文件出错：\(detail)"
        }
    }
}

enum ConversationFiles {
    // 文件大小不设上限（第 97 条，10-27 用户："放入文件不管大小 作死的自己负责"）：原来 AI 写的单个文件 30 MB、
    // read_file 读文字 30 MB；用户放进来的本来就不限（第 83 条）。特别大的整个读进内存，App 可能被系统关掉。
    static let maxNameLength = 120
    static let indexFileName = ".wx-files.json"
    /// 回收站里放几天后自动删（第 122 条，用户："7天后自动滚蛋"）。
    static let trashDays = 7

    static var rootURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("ConversationFiles", isDirectory: true)
    }

    static func folderURL(for sessionID: UUID) -> URL {
        rootURL.appendingPathComponent(folderOwner(of: sessionID).uuidString, isDirectory: true)
    }

    /// 给模型看的文件夹编号：c + 对话 ID 前 8 位（小写），比整串 UUID 短，同一个对话一直不变。
    static func folderID(for sessionID: UUID) -> String {
        "c" + folderOwner(of: sessionID).uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
    }

    /// 第 329 条：子代理和派它的主对话共用一个文件夹（不然子代理写的文件主 AI 看不到）。子代理对话 ID → 主对话 ID，
    /// 读进对话、派出子代理时登记（`ChatStore.registerSubagentFolders`）。文件工具、代码执行都按对话 ID 找文件夹，换在这一处。
    private static let folderAliasLock = NSLock()
    nonisolated(unsafe) private static var folderAliases: [UUID: UUID] = [:]

    static func setFolderAlias(_ subagentID: UUID, owner: UUID) {
        folderAliasLock.lock()
        folderAliases[subagentID] = owner
        folderAliasLock.unlock()
    }

    static func removeFolderAlias(_ subagentID: UUID) {
        folderAliasLock.lock()
        folderAliases[subagentID] = nil
        folderAliasLock.unlock()
    }

    static func folderOwner(of sessionID: UUID) -> UUID {
        folderAliasLock.lock()
        defer { folderAliasLock.unlock() }
        return folderAliases[sessionID] ?? sessionID
    }

    static func isFolderID(_ text: String) -> Bool {
        text.count == 9 && text.hasPrefix("c") && text.dropFirst().allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// "c1a2b3c4d/报表.xlsx" → (c1a2b3c4d, 报表.xlsx)；没写编号的就是这个对话自己的。
    static func splitPath(_ raw: String) -> (folderID: String?, name: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let slash = trimmed.firstIndex(of: "/") {
            let head = String(trimmed[..<slash])
            if isFolderID(head) {
                return (head, String(trimmed[trimmed.index(after: slash)...]))
            }
        }
        return (nil, trimmed)
    }

    /// 检查文件名（模型给的）；不合规就报错，不替它改。
    static func validatedName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !name.isEmpty, name != ".", name != "..", !name.hasPrefix("."),
              name.count <= maxNameLength,
              !name.unicodeScalars.contains(where: { $0 == "/" || $0 == "\\" || $0 == ":" || $0.value < 0x20 || $0.value == 0x7F }) else {
            throw ConversationFileError.invalidName(raw)
        }
        return name
    }

    /// 第 98 条：相对路径（"资料/2024/报表.xlsx"），按 / 分层、每层照 `validatedName` 查；不合规就报错，不替它改。
    /// 当文件夹的那几层（`lastIsFolder` 时连最后一层）不能叫对话文件夹编号那样，不然和别的对话的写法分不清。
    static func validatedPath(_ raw: String, lastIsFolder: Bool = false) throws -> String {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        var names: [String] = []
        for (index, part) in parts.enumerated() {
            guard let name = try? validatedName(String(part)),
                  !(isFolderID(name) && (lastIsFolder || index < parts.count - 1)) else {
                throw ConversationFileError.invalidName(raw)
            }
            names.append(name)
        }
        return names.joined(separator: "/")
    }

    /// 路径最后一层的名字。
    static func lastName(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// 路径所在的那一层（最上面一层是空串）。
    static func parentPath(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    /// 这一层下面的一个名字。
    static func joinPath(_ directory: String, _ name: String) -> String {
        directory.isEmpty ? name : directory + "/" + name
    }

    /// 文件夹里所有层的文件（相对路径），不含隐藏的（索引文件）；`directories` 为 true 时给子文件夹。不跟进替身。
    static func paths(in folder: URL, directories: Bool = false) -> [String] {
        let all = (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []
        return all.filter { path in
            guard !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return false }
            let values = try? folder.appendingPathComponent(path).resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            return directories ? values?.isDirectory == true : values?.isRegularFile == true
        }
    }

    /// 用户附件的名字：不合规的字换成下划线（用户的文件名不该让放不进来）。
    static func sanitizedName(_ raw: String) -> String {
        var name = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping.unicodeScalars.map {
            ($0 == "/" || $0 == "\\" || $0 == ":" || $0.value < 0x20 || $0.value == 0x7F) ? "_" : Character($0)
        })
        while name.hasPrefix(".") { name.removeFirst() }
        if name.count > maxNameLength {
            let ext = (name as NSString).pathExtension
            let stem = (name as NSString).deletingPathExtension
            let keep = maxNameLength - (ext.isEmpty ? 0 : ext.count + 1)
            name = String(stem.prefix(max(1, keep))) + (ext.isEmpty ? "" : "." + ext)
        }
        return name.isEmpty ? "附件" : name
    }

    static func mimeType(for name: String) -> String {
        UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// 界面用：文件卡片上记的文件（自己对话的是名字，别的对话的是"编号/名字"）现在还在不在，在就给地址。
    static func fileURL(sessionID: UUID, path: String) -> URL? {
        let split = splitPath(path)
        var folder = folderURL(for: sessionID)
        if let folderID = split.folderID, folderID != self.folderID(for: sessionID) {
            // 别的对话的文件夹：按编号在根目录里找（文件夹名是完整的对话 ID）。
            let names = (try? FileManager.default.contentsOfDirectory(atPath: rootURL.path)) ?? []
            guard let match = names.first(where: { name in UUID(uuidString: name).map { self.folderID(for: $0) == folderID } == true }) else {
                return nil
            }
            folder = rootURL.appendingPathComponent(match, isDirectory: true)
        }
        // 第 98 条：可能带子文件夹；不合规的（例如 ".."，链接里 AI 随便写的）不去找。
        guard let name = try? validatedPath(split.name) else { return nil }
        let url = folder.appendingPathComponent(name, isDirectory: false)
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue ? url : nil
    }

    /// 文件是谁放的（第 83 条，询问分"读你放的文件"还是"读文件"时用，读的是那个小索引文件）；文件不在返回 nil。
    /// 索引里没记的算用户放的（和 `ConversationFileStore.list` 一样）。
    static func source(sessionID: UUID, name: String) -> ConversationFileSource? {
        let folder = folderURL(for: sessionID)
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(name, isDirectory: false).path) else { return nil }
        return readIndex(folder)[name] ?? .user
    }

    /// 谁放的索引（`.wx-files.json`）。写只在 `ConversationFileStore` 里（原子写），这里读不会读到半截。
    static func readIndex(_ folder: URL) -> [String: ConversationFileSource] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(indexFileName)),
              let index = try? JSONDecoder().decode([String: ConversationFileSource].self, from: data) else { return [:] }
        return index
    }

    /// 按文件夹编号找是哪个对话的（文件夹名是完整的对话 ID）；第 86 条文件链接打开别的对话的文件夹时用。
    static func sessionID(forFolderID folderID: String) -> UUID? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: rootURL.path)) ?? []
        return names.lazy.compactMap(UUID.init(uuidString:)).first { self.folderID(for: $0) == folderID }
    }

    /// 设置里"文件夹"那一页（第 86 条）：每个有文件的文件夹几个文件、多大、最近什么时候改过，最近的在前。
    /// 每个文件只读目录里的大小和时间，不读内容；第 98 条起子文件夹里的也算。
    static func folderSummaries() -> [ConversationFolderSummary] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return folders.compactMap { folder -> ConversationFolderSummary? in
            guard let id = UUID(uuidString: folder.lastPathComponent) else { return nil }
            var count = 0, bytes = 0
            var latest = Date.distantPast
            for path in paths(in: folder) {
                guard let values = try? folder.appendingPathComponent(path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { continue }
                count += 1
                bytes += values.fileSize ?? 0
                latest = max(latest, values.contentModificationDate ?? .distantPast)
            }
            return count == 0 ? nil : ConversationFolderSummary(id: id, fileCount: count, byteCount: bytes, modifiedAt: latest)
        }
        .sorted { $0.modifiedAt > $1.modifiedAt }
    }

    /// 对话设置里"文件夹"那一行的数字（不含隐藏的索引文件；第 98 条起子文件夹里的也算，子文件夹本身不算）。
    static func fileCount(sessionID: UUID) -> Int {
        paths(in: folderURL(for: sessionID)).count
    }

    // MARK: - 暂存（第 83 条）

    /// 选好的附件先复制到这里，发送时再放进对话文件夹；附件发出去、删掉、App 重开都会清掉。
    static var stagingRootURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ConversationFileStaging", isDirectory: true)
    }

    struct StagedFile: Equatable, Sendable {
        let url: URL
        let byteCount: Int
        let sha256: String
    }

    /// 把用户选的文件复制到暂存处（APFS 上是克隆，不占双份空间），再一块块读一遍算 SHA-256；不整个读进内存。在后台线程调。
    static func stage(from source: URL) throws -> StagedFile {
        let folder = stagingRootURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(sanitizedName(source.lastPathComponent), isDirectory: false)
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { coordinated in
            do { try FileManager.default.copyItem(at: coordinated, to: destination) } catch { copyError = error }
        }
        if let error = coordinationError ?? copyError {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return StagedFile(url: destination, byteCount: size, sha256: try sha256(of: destination))
    }

    /// 暂存的那一份连同它的小文件夹删掉。
    static func removeStaged(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().lowercaseHex
    }

    static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).lowercaseHex
    }

    // 卡片、列表里的图标见 `FileTypeIcon`（第 144 条，原来这里按扩展名选系统图标）。
}

/// 文件夹的读写都在这里排队做（不在主线程）。
actor ConversationFileStore {
    static let shared = ConversationFileStore()

    private let fileManager = FileManager.default

    /// 所有层的文件（第 98 条起 `name` 是路径）。`directory` 不为空时只要这一层的（文件夹页面用）。
    func list(sessionID: UUID, directory: String? = nil) -> [ConversationFileInfo] {
        let folder = ConversationFiles.folderURL(for: sessionID)
        let index = readIndex(folder)
        return ConversationFiles.paths(in: folder)
            .filter { directory == nil || ConversationFiles.parentPath($0) == directory }
            .map { path -> ConversationFileInfo in
                let values = try? folder.appendingPathComponent(path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return ConversationFileInfo(
                    name: path,
                    byteCount: values?.fileSize ?? 0,
                    modifiedAt: values?.contentModificationDate ?? .distantPast,
                    source: index[path] ?? .user
                )
            }
            .sorted { $0.modifiedAt == $1.modifiedAt ? $0.name < $1.name : $0.modifiedAt < $1.modifiedAt }
    }

    /// 所有子文件夹的路径（第 98 条，list_files 给模型看，空的也列）。
    func folderPaths(sessionID: UUID) -> [String] {
        ConversationFiles.paths(in: ConversationFiles.folderURL(for: sessionID), directories: true).sorted()
    }

    /// 文件夹页面这一层的子文件夹，按名字排，带里面一共几个文件。
    func subfolders(sessionID: UUID, directory: String) -> [ConversationSubfolder] {
        let folder = ConversationFiles.folderURL(for: sessionID)
        let files = ConversationFiles.paths(in: folder)
        return folderPaths(sessionID: sessionID)
            .filter { ConversationFiles.parentPath($0) == directory }
            .map { path in ConversationSubfolder(path: path, fileCount: files.filter { $0.hasPrefix(path + "/") }.count) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func info(sessionID: UUID, name: String) -> ConversationFileInfo? {
        list(sessionID: sessionID).first { $0.name == name }
    }

    /// 一个已有文件的地址：没有报 notFound，是子文件夹报 isFolder（第 98 条）。
    private func existingFile(sessionID: UUID, name: String) throws -> URL {
        let url = ConversationFiles.folderURL(for: sessionID).appendingPathComponent(name, isDirectory: false)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { throw ConversationFileError.notFound(name) }
        guard !isDirectory.boolValue else { throw ConversationFileError.isFolder(name) }
        return url
    }

    /// read_file 分段读同一个文件时不重复解析：记住最近读的那一个（路径、大小、修改时间都对得上才用）。
    private var textCache: (key: String, text: String?)?

    /// 读出文字（第 81 条 read_file）：和附件一样走 `ChatAttachment.textFallback`（文本认编码，docx、rtf 取文字）；不是文字返回 nil。
    /// PDF 直接按文件打开、一页页取文字（第 83 条：用户放进来的 PDF 不限大小，不整个读进内存）。
    func text(sessionID: UUID, name: String) throws -> String? {
        let url = try existingFile(sessionID: sessionID, name: name)
        let key = cacheKey(url)
        if let textCache, textCache.key == key { return textCache.text }
        let text: String?
        if let document = try pdfDocument(sessionID: sessionID, name: name) {
            let joined = ChatAttachment.localPDFMarkdownPages(document: document, emptyPageNote: ConversationFileTool.pdfEmptyPageNote)
                .joined(separator: "\n\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            text = joined.isEmpty ? nil : joined
        } else {
            let data = try read(sessionID: sessionID, name: name)
            let attachment = ChatAttachment(kind: .file, filename: name, mimeType: ConversationFiles.mimeType(for: name),
                                            byteCount: data.count, base64Data: data.base64EncodedString())
            text = attachment.textFallback
        }
        textCache = (key, text)
        return text
    }

    /// 路径、大小、修改时间：文件换了内容缓存就不认。
    private func cacheKey(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return "\(url.path)|\(values?.fileSize ?? -1)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
    }

    // MARK: - PDF 按页（第 83 条 read_file 的 parsed / image）

    /// 同一个 PDF 分几次读不重开（大文件打开也要时间）。
    private var pdfCache: (key: String, document: PDFDocument)?

    /// 是 PDF 就按文件打开（PDFKit 按需读页，不整个读进内存）；不是 PDF 返回 nil。
    private func pdfDocument(sessionID: UUID, name: String) throws -> PDFDocument? {
        let url = try existingFile(sessionID: sessionID, name: name)
        let key = cacheKey(url)
        if let pdfCache, pdfCache.key == key { return pdfCache.document }
        guard Self.looksLikePDF(url), let document = PDFDocument(url: url), document.pageCount > 0 else { return nil }
        pdfCache = (key, document)
        return document
    }

    /// 看文件头（改了扩展名的 PDF 也认）。
    private static func looksLikePDF(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return ChatAttachment.dataLooksLikePDF((try? handle.read(upToCount: 2_048)) ?? Data())
    }

    func pdfPageCount(sessionID: UUID, name: String) throws -> Int? {
        try pdfDocument(sessionID: sessionID, name: name)?.pageCount
    }

    /// 本地解析几页（每页的文字 + 页里的图，和发附件时同一套 `PDFDocumentExtractor`）。`firstPage` 从 1 数。
    func pdfParsedPages(sessionID: UUID, name: String, firstPage: Int, count: Int) throws -> PDFDocumentExtractionResult? {
        guard let document = try pdfDocument(sessionID: sessionID, name: name) else { return nil }
        return PDFDocumentExtractor.extract(document: document, pageIndices: (firstPage - 1)..<(firstPage - 1 + count))
    }

    /// 一页的画面（`figure` 为空），或这页本地解析出的第几张图（从 1 数）。JPEG。
    func pdfImage(sessionID: UUID, name: String, page: Int, figure: Int?) throws -> (data: Data, mimeType: String)? {
        guard let document = try pdfDocument(sessionID: sessionID, name: name) else { return nil }
        if let figure {
            let visuals = PDFDocumentExtractor.extract(document: document, pageIndices: (page - 1)..<page)?.visuals ?? []
            guard visuals.indices.contains(figure - 1) else { return nil }
            return (visuals[figure - 1].data, visuals[figure - 1].mimeType)
        }
        guard let pdfPage = document.page(at: page - 1), let image = PDFDocumentExtractor.render(page: pdfPage) else { return nil }
        return PDFDocumentExtractor.encode(image: image, maxPixelDimension: PDFDocumentExtractor.maxRenderedPixelDimension)
    }

    /// 文件大小（不读内容；process_files 先按这个算合计，超了就不读）。
    func byteCount(sessionID: UUID, name: String) throws -> Int {
        let url = try existingFile(sessionID: sessionID, name: name)
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { throw ConversationFileError.notFound(name) }
        return size
    }

    func read(sessionID: UUID, name: String) throws -> Data {
        let url = try existingFile(sessionID: sessionID, name: name)
        do {
            return try Data(contentsOf: url)
        } catch {
            throw ConversationFileError.io(error.localizedDescription)
        }
    }

    /// `oldToTrash`（第 144 条，AI 写的时候用）：覆盖已有文件前先把旧的放进回收站，用户能恢复；写不进去再放回来。
    @discardableResult
    func write(_ data: Data, sessionID: UUID, name: String, source: ConversationFileSource, overwrite: Bool,
               oldToTrash: Bool = false) throws -> ConversationFileInfo {
        let folder = ConversationFiles.folderURL(for: sessionID)
        let url = folder.appendingPathComponent(name, isDirectory: false)
        if !overwrite, fileManager.fileExists(atPath: url.path) {
            throw ConversationFileError.alreadyExists(name)
        }
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            throw ConversationFileError.isFolder(name)
        }
        var old: ConversationTrashItem?
        if oldToTrash, fileManager.fileExists(atPath: url.path) {
            old = try moveToTrash(sessionID: sessionID, path: name, byAI: true, replaced: true)
        }
        do {
            // 第 98 条：路径里没有的子文件夹一路建上。
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            if let old { _ = try? restore(sessionID: sessionID, id: old.id) }
            throw ConversationFileError.io(error.localizedDescription)
        }
        var index = readIndex(folder)
        index[name] = source
        writeIndex(index, folder: folder)
        return ConversationFileInfo(name: name, byteCount: data.count, modifiedAt: Date(), source: source)
    }

    func delete(sessionID: UUID, name: String) throws {
        let folder = ConversationFiles.folderURL(for: sessionID)
        let url = try existingFile(sessionID: sessionID, name: name)
        do {
            try fileManager.removeItem(at: url)
        } catch {
            throw ConversationFileError.io(error.localizedDescription)
        }
        var index = readIndex(folder)
        if index.removeValue(forKey: name) != nil {
            writeIndex(index, folder: folder)
        }
    }

    // MARK: - 子文件夹（第 98 条，文件夹页面用）

    /// 新建一个子文件夹（路径已经查过）；已有同名的文件或文件夹报 alreadyExists。
    func createFolder(sessionID: UUID, path: String) throws {
        let url = ConversationFiles.folderURL(for: sessionID).appendingPathComponent(path, isDirectory: true)
        guard !fileManager.fileExists(atPath: url.path) else { throw ConversationFileError.alreadyExists(path) }
        do {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw ConversationFileError.io(error.localizedDescription)
        }
    }

    /// 文件或子文件夹改名（同一层里，`to` 是新路径、已经查过）；子文件夹改名时里面的文件在索引里跟着改。
    func rename(sessionID: UUID, from: String, to: String) throws {
        let folder = ConversationFiles.folderURL(for: sessionID)
        let source = folder.appendingPathComponent(from)
        let destination = folder.appendingPathComponent(to)
        guard fileManager.fileExists(atPath: source.path) else { throw ConversationFileError.notFound(from) }
        // 只改大小写时（"a.txt" → "A.txt"）文件系统认成同一个，照样能改。
        if fileManager.fileExists(atPath: destination.path), from.lowercased() != to.lowercased() {
            throw ConversationFileError.alreadyExists(to)
        }
        do {
            try fileManager.moveItem(at: source, to: destination)
        } catch {
            throw ConversationFileError.io(error.localizedDescription)
        }
        var index = readIndex(folder)
        for key in Array(index.keys) where key == from || key.hasPrefix(from + "/") {
            index[to + key.dropFirst(from.count)] = index.removeValue(forKey: key)
        }
        writeIndex(index, folder: folder)
    }

    /// 第 144 条：复制文件或子文件夹，可以复制到别的对话的文件夹（`path` 已经查过）；没有的上层子文件夹建上。
    /// 复制出来的都记成 AI 放的。返回复制了几个文件。
    func copy(sessionID: UUID, from: String, toSession destinationID: UUID, path: String) throws -> Int {
        let source = ConversationFiles.folderURL(for: sessionID).appendingPathComponent(from)
        let folder = ConversationFiles.folderURL(for: destinationID)
        let destination = folder.appendingPathComponent(path)
        guard fileManager.fileExists(atPath: source.path) else { throw ConversationFileError.notFound(from) }
        guard !fileManager.fileExists(atPath: destination.path) else { throw ConversationFileError.alreadyExists(path) }
        do {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: source, to: destination)
        } catch {
            throw ConversationFileError.io(error.localizedDescription)
        }
        var index = readIndex(folder)
        var isDirectory: ObjCBool = false
        var copied: [String] = [path]
        if fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory), isDirectory.boolValue {
            copied = ((try? fileManager.subpathsOfDirectory(atPath: destination.path)) ?? []).compactMap { sub in
                var isFolder: ObjCBool = false
                fileManager.fileExists(atPath: destination.appendingPathComponent(sub).path, isDirectory: &isFolder)
                return isFolder.boolValue ? nil : path + "/" + sub
            }
        }
        for name in copied { index[name] = .ai }
        writeIndex(index, folder: folder)
        return copied.count
    }

    /// 删掉一个子文件夹和里面所有东西（删了找不回来）。
    func deleteFolder(sessionID: UUID, path: String) throws {
        let folder = ConversationFiles.folderURL(for: sessionID)
        let url = folder.appendingPathComponent(path, isDirectory: true)
        guard fileManager.fileExists(atPath: url.path) else { throw ConversationFileError.notFound(path) }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            throw ConversationFileError.io(error.localizedDescription)
        }
        var index = readIndex(folder)
        let before = index.count
        index = index.filter { !$0.key.hasPrefix(path + "/") }
        if index.count != before { writeIndex(index, folder: folder) }
    }

    // MARK: - 回收站（第 122 条）

    /// AI 删的、用户选"移到回收站"的放这里：`.wx-trash/<编号>/<原来的名字>`，记录在 `.wx-trash/index.json`。
    /// 点开头，列文件、AI 的路径都碰不到；满 `ConversationFiles.trashDays` 天自动删。删对话时跟着文件夹一起删。
    private static let trashFolderName = ".wx-trash"

    private func trashURL(_ folder: URL) -> URL { folder.appendingPathComponent(Self.trashFolderName, isDirectory: true) }

    /// 放进回收站：文件或子文件夹整个挪进去，索引里它（和里面）的"谁放的"记在回收站里，恢复时还回去。
    @discardableResult
    func moveToTrash(sessionID: UUID, path: String, byAI: Bool, replaced: Bool = false) throws -> ConversationTrashItem {
        let folder = ConversationFiles.folderURL(for: sessionID)
        let source = folder.appendingPathComponent(path)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory) else { throw ConversationFileError.notFound(path) }
        let item = ConversationTrashItem(id: UUID(), originalPath: path, deletedAt: Date(), isFolder: isDirectory.boolValue, byAI: byAI,
                                         sources: [:], replaced: replaced ? true : nil)
        let holder = trashURL(folder).appendingPathComponent(item.id.uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: holder, withIntermediateDirectories: true)
            try fileManager.moveItem(at: source, to: holder.appendingPathComponent(ConversationFiles.lastName(path)))
        } catch {
            try? fileManager.removeItem(at: holder)
            throw ConversationFileError.io(error.localizedDescription)
        }
        var index = readIndex(folder)
        var sources: [String: ConversationFileSource] = [:]
        for key in Array(index.keys) where key == path || key.hasPrefix(path + "/") {
            sources[String(key.dropFirst(path.count))] = index.removeValue(forKey: key)
        }
        writeIndex(index, folder: folder)
        var stored = item
        stored.sources = sources
        var records = readTrash(folder)
        records.append(stored)
        writeTrash(records, folder: folder)
        return stored
    }

    /// 回收站里的东西（最近删的在前）；先把满了天数的清掉。
    func trashItems(sessionID: UUID) -> [ConversationTrashItem] {
        let folder = ConversationFiles.folderURL(for: sessionID)
        purgeExpiredTrash(folder: folder)
        return readTrash(folder).sorted { $0.deletedAt > $1.deletedAt }
    }

    /// 回收站里一项现在的地址（预览、算大小用）。
    func trashedURL(sessionID: UUID, item: ConversationTrashItem) -> URL {
        trashURL(ConversationFiles.folderURL(for: sessionID))
            .appendingPathComponent(item.id.uuidString, isDirectory: true)
            .appendingPathComponent(ConversationFiles.lastName(item.originalPath))
    }

    /// 放回原处；原来那一层没了就建上，同名的已经有了就叫"名字 (2)"。返回放回去的路径。
    @discardableResult
    func restore(sessionID: UUID, id: UUID) throws -> String {
        let folder = ConversationFiles.folderURL(for: sessionID)
        var records = readTrash(folder)
        guard let position = records.firstIndex(where: { $0.id == id }) else { throw ConversationFileError.notFound(id.uuidString) }
        let item = records[position]
        let parent = ConversationFiles.parentPath(item.originalPath)
        let name = ConversationFiles.lastName(item.originalPath)
        let stem = item.isFolder ? name : (name as NSString).deletingPathExtension
        let ext = item.isFolder ? "" : (name as NSString).pathExtension
        var free: String?
        for number in 1...999 {
            let candidate = ConversationFiles.joinPath(parent, number == 1 ? name : "\(stem) (\(number))" + (ext.isEmpty ? "" : "." + ext))
            if !fileManager.fileExists(atPath: folder.appendingPathComponent(candidate).path) { free = candidate; break }
        }
        guard let path = free else { throw ConversationFileError.alreadyExists(item.originalPath) }
        let destination = folder.appendingPathComponent(path)
        do {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: trashedURL(sessionID: sessionID, item: item), to: destination)
        } catch {
            throw ConversationFileError.io(error.localizedDescription)
        }
        try? fileManager.removeItem(at: trashURL(folder).appendingPathComponent(item.id.uuidString, isDirectory: true))
        var index = readIndex(folder)
        for (suffix, source) in item.sources { index[path + suffix] = source }
        writeIndex(index, folder: folder)
        records.remove(at: position)
        writeTrash(records, folder: folder)
        return path
    }

    /// 彻底删掉回收站里的一项；`id` 为 nil 时清空。
    func deleteFromTrash(sessionID: UUID, id: UUID?) {
        let folder = ConversationFiles.folderURL(for: sessionID)
        guard let id else {
            try? fileManager.removeItem(at: trashURL(folder))
            return
        }
        try? fileManager.removeItem(at: trashURL(folder).appendingPathComponent(id.uuidString, isDirectory: true))
        writeTrash(readTrash(folder).filter { $0.id != id }, folder: folder)
    }

    /// 打开 App 时把所有对话回收站里满了天数的清掉（在后台跑）。
    func purgeExpiredTrash() {
        let folders = (try? fileManager.contentsOfDirectory(at: ConversationFiles.rootURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for folder in folders where fileManager.fileExists(atPath: trashURL(folder).path) {
            purgeExpiredTrash(folder: folder)
        }
    }

    private func purgeExpiredTrash(folder: URL) {
        let records = readTrash(folder)
        let deadline = Date().addingTimeInterval(-TimeInterval(ConversationFiles.trashDays) * 86_400)
        let expired = records.filter { $0.deletedAt < deadline }
        guard !expired.isEmpty else { return }
        for item in expired {
            try? fileManager.removeItem(at: trashURL(folder).appendingPathComponent(item.id.uuidString, isDirectory: true))
        }
        let kept = records.filter { $0.deletedAt >= deadline }
        if kept.isEmpty { try? fileManager.removeItem(at: trashURL(folder)) } else { writeTrash(kept, folder: folder) }
    }

    private func readTrash(_ folder: URL) -> [ConversationTrashItem] {
        guard let data = try? Data(contentsOf: trashURL(folder).appendingPathComponent("index.json")),
              let records = try? JSONDecoder().decode([ConversationTrashItem].self, from: data) else { return [] }
        return records
    }

    private func writeTrash(_ records: [ConversationTrashItem], folder: URL) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? fileManager.createDirectory(at: trashURL(folder), withIntermediateDirectories: true)
        try? data.write(to: trashURL(folder).appendingPathComponent("index.json"), options: .atomic)
    }

    /// 删对话时整个文件夹一起删（用户："不可以显示已删除 直接去死"）；第 122 条起回收站在里面，跟着一起删（用户："直接去死"）。
    func removeFolder(sessionID: UUID) {
        try? fileManager.removeItem(at: ConversationFiles.folderURL(for: sessionID))
    }

    /// 用户发的图片放进来（第 81 条）：同名同内容的不再放一份；同名不同内容换成"名字 (2).扩展名"。返回放进去的名字，放不进去返回 nil。
    func addUserFile(_ data: Data, sessionID: UUID, preferredName: String) -> String? {
        let folder = ConversationFiles.folderURL(for: sessionID)
        guard let slot = userFileSlot(preferredName, folder: folder, directory: "", byteCount: data.count,
                                      sha256: ConversationFiles.sha256(of: data)) else { return nil }
        if slot.existing { return slot.name }
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(slot.name, isDirectory: false), options: .atomic)
        } catch {
            return nil
        }
        markUserFile(slot.name, folder: folder)
        return slot.name
    }

    /// 暂存的附件放进对话文件夹（第 83 条），起名同 `addUserFile`。克隆复制、不读进内存；暂存的那份留着（没发成还能再发），
    /// 由调用的人在附件清掉时删。返回放进去的名字。`directory`：文件夹页面在子文件夹里点"+"时放进那一层（第 98 条），返回的是路径。
    /// `source`：第 184 条网页下载的记成 `.web`（同名同内容已有的就用它，不改它原来的记号）。
    func placeStagedFile(_ staged: ConversationFiles.StagedFile, sessionID: UUID, preferredName: String, directory: String = "",
                         source: ConversationFileSource = .user) throws -> String {
        let folder = ConversationFiles.folderURL(for: sessionID)
        guard let slot = userFileSlot(preferredName, folder: folder, directory: directory, byteCount: staged.byteCount, sha256: staged.sha256) else {
            throw ConversationFileError.alreadyExists(preferredName)
        }
        if slot.existing { return slot.name }
        do {
            let destination = folder.appendingPathComponent(slot.name, isDirectory: false)
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: staged.url, to: destination)
        } catch {
            throw ConversationFileError.io(error.localizedDescription)
        }
        markSource(source, name: slot.name, folder: folder)
        return slot.name
    }

    /// 用户的文件放进来用哪个名字：同名同内容（大小一样、SHA-256 一样）的就用它（existing），同名不同内容换成"名字 (2).扩展名"。
    private func userFileSlot(_ preferredName: String, folder: URL, directory: String, byteCount: Int, sha256: String) -> (name: String, existing: Bool)? {
        let base = ConversationFiles.sanitizedName(preferredName)
        let stem = (base as NSString).deletingPathExtension
        let ext = (base as NSString).pathExtension
        for number in 1...999 {
            let candidate = ConversationFiles.joinPath(directory, number == 1 ? base : "\(stem) (\(number))" + (ext.isEmpty ? "" : "." + ext))
            let url = folder.appendingPathComponent(candidate, isDirectory: false)
            guard fileManager.fileExists(atPath: url.path) else { return (candidate, false) }
            if (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize == byteCount,
               (try? ConversationFiles.sha256(of: url)) == sha256 {
                return (candidate, true)
            }
        }
        return nil
    }

    private func markUserFile(_ name: String, folder: URL) {
        markSource(.user, name: name, folder: folder)
    }

    private func markSource(_ source: ConversationFileSource, name: String, folder: URL) {
        var index = readIndex(folder)
        index[name] = source
        writeIndex(index, folder: folder)
    }

    // MARK: - 谁放的

    private func readIndex(_ folder: URL) -> [String: ConversationFileSource] {
        ConversationFiles.readIndex(folder)
    }

    private func writeIndex(_ index: [String: ConversationFileSource], folder: URL) {
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: folder.appendingPathComponent(ConversationFiles.indexFileName), options: .atomic)
    }
}
