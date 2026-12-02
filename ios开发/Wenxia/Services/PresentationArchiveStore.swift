import Foundation
import CryptoKit

/// Disposable presentation artifacts, independent of the conversation database.
/// All writes/encoding run on one utility queue; atomic replacement means an
/// interrupted write never leaves a partially readable entry. Memory pressure
/// does not delete these files. Schema/OS changes select a separate directory.
final class PresentationArchiveStore: @unchecked Sendable {
    static let shared = PresentationArchiveStore()
    let directory: URL
    private let queue = DispatchQueue(label: "wenxia.presentation.archive", qos: .utility)
    private var writesSinceMaintenance = 0
    private let maximumEntryBytes = 32 * 1_024 * 1_024
    private let capacityBytes = 1_024 * 1_024 * 1_024
    private let lock = NSLock()
    private var generation: UInt64 = 0
    var epoch: UInt64 { lock.lock(); defer { lock.unlock() }; return generation }

    init(directory: URL? = nil) {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        // v18（第 143 条）：化学式、KaTeX 命令补全后，原来排不出、显示原文的公式要重排；提示框、画图也是新块。
        // v19（第 145 条）：`<ruby>` 注音成了新的行内节点，原来按原文存着的要重新解析。
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WenxiaPresentation-v19-\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", isDirectory: true)
        if directory == nil {
            queue.async { [self] in
                let parent = self.directory.deletingLastPathComponent()
                guard let entries = try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else { return }
                for entry in entries where entry.lastPathComponent.range(of: #"^WenxiaPresentation-v[0-9]+-[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil && entry != self.directory {
                    try? FileManager.default.removeItem(at: entry)
                }
            }
        }
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).lowercaseHex
    }

    private func url(_ kind: String, _ key: String) -> URL {
        directory.appendingPathComponent(kind + "-" + Self.digest(Data(key.utf8)) + ".plist")
    }

    /// Archive access belongs to preparation workers, never view construction
    /// or synchronous layout. A main-thread miss must use the source fallback.
    func read<Value: Decodable>(_ type: Value.Type, kind: String, key: String,
                                maximumBytes: Int = 32 * 1_024 * 1_024) -> Value? {
        guard !Thread.isMainThread else {
            PresentationDiagnostics.event("presentation.archive.mainReadAvoided")
            return nil
        }
        let file = url(kind, key)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = attributes[.size] as? Int, size <= min(maximumEntryBytes, maximumBytes),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              data.count <= min(maximumEntryBytes, maximumBytes) else { return nil }
        return try? PropertyListDecoder().decode(type, from: data)
    }

    func write<Value: Encodable & Sendable>(_ value: Value, kind: String, key: String) {
        writeGenerated(kind: kind, key: key) { value }
    }

    func writeGenerated<Value: Encodable & Sendable>(kind: String, key: String,
                                                     lease: UInt64? = nil,
                                                     _ generate: @escaping @Sendable () -> Value?) {
        let lease = lease ?? epoch
        queue.async { [self] in
            guard lease == epoch else { return }
            guard let value = generate() else { return }
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            guard let data = try? encoder.encode(value), data.count <= maximumEntryBytes else { return }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: url(kind, key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                writesSinceMaintenance += 1
                if writesSinceMaintenance >= 128 { writesSinceMaintenance = 0; trim() }
            } catch { /* Cache failure must not prevent reading the source message. */ }
        }
    }

    func perform(_ operation: @escaping @Sendable () -> Void) { queue.async(execute: operation) }

    /// One cached artifact turned out to be wrong. Delete just that entry on the
    /// write queue, so a later `restore` cannot hand the stale value back before
    /// the next correct measurement overwrites it.
    func remove(kind: String, key: String) {
        queue.async { [self] in
            try? FileManager.default.removeItem(at: url(kind, key))
        }
    }

    /// Removing one conversation must not evict every other conversation and
    /// make their visible layouts synchronously rebuild during the same action.
    /// Shared formula artifacts remain reusable and expire through the budget.
    func removeSession(_ sessionID: UUID) {
        queue.async { [self] in
            struct Identity: Decodable { let sessionID: UUID }
            struct Block: Decodable { let id: UUID }
            struct Document: Decodable { let identity: Identity; let blocks: [Block] }
            struct Measurement: Decodable {
                struct Key: Decodable { let id: UUID }
                let key: Key
            }
            guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
            var blockIDs = Set<UUID>()
            for file in files where file.lastPathComponent.hasPrefix("document-") {
                guard let data = try? Data(contentsOf: file),
                      let value = try? PropertyListDecoder().decode(Document.self, from: data),
                      value.identity.sessionID == sessionID else { continue }
                blockIDs.formUnion(value.blocks.map(\.id))
                try? FileManager.default.removeItem(at: file)
            }
            guard !blockIDs.isEmpty else { return }
            for file in files where file.lastPathComponent.hasPrefix("block-size-") {
                guard let data = try? Data(contentsOf: file),
                      let value = try? PropertyListDecoder().decode(Measurement.self, from: data),
                      blockIDs.contains(value.key.id) else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func removeAll() {
        lock.lock(); generation &+= 1; lock.unlock()
        queue.async { [self] in try? FileManager.default.removeItem(at: directory) }
    }

    func flush() async {
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }

    private func trim() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        let entries = files.compactMap { file -> (URL, Int, Date)? in
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let bytes = values.fileSize else { return nil }
            return (file, bytes, values.contentModificationDate ?? .distantPast)
        }
        var bytes = entries.reduce(0) { $0 + $1.1 }
        guard bytes > capacityBytes else { return }
        for entry in entries.sorted(by: { $0.2 < $1.2 }) {
            try? FileManager.default.removeItem(at: entry.0)
            bytes -= entry.1
            if bytes <= capacityBytes * 3 / 4 { break }
        }
    }
}
