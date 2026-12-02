import Foundation
import SQLite3

extension ConversationDatabase {
    // MARK: Memory

    /// 一次记忆改动是谁做的（2026-10-04，整轮重来前撤销本次回答改过的长期记忆要用）。
    enum MemoryChangeOrigin: Sendable, Equatable {
        /// 回答里的记忆工具：哪条回答、哪个版本（执行工具的那一代）、哪次调用。
        case tool(assistantID: UUID, variantID: UUID?, callID: String)
        /// 用户在设置里手动加、改、删。
        case manual
    }

    /// 记忆改动记录的一行：某一条记忆一次改动前后的样子。前为空是新加，后为空是删掉。
    struct MemoryChange: Sendable, Equatable {
        let sequence: Int64
        let entryID: UUID
        let before: PersistentMemoryItem?
        let beforeSortOrder: Int?
        let after: PersistentMemoryItem?
        let isManual: Bool
        let assistantID: UUID?
        let variantID: UUID?
        let callID: String?
        let undoneAt: Date?
    }

    func memorySnapshot() throws -> MemorySnapshot {
        guard let snapshot = syncOnQueue({ () -> MemorySnapshot? in
            guard ready, let database,
                  let version = memoryVersionLocked(database: database),
                  let entries = loadMemoryEntriesLocked(database: database) else {
                return nil
            }
            return MemorySnapshot(version: version, entries: entries)
        }) else {
            throw MemoryStoreError.storageUnavailable
        }
        return snapshot
    }

    func memoryEntries() throws -> [PersistentMemoryItem] {
        try memorySnapshot().entries
    }

    /// 新库第一次打开时建好记忆的版本号（第 154 条起不再搬旧的 MEMORY.md）。
    @discardableResult
    func prepareMemoryStorage() -> Bool {
        syncOnQueue {
            guard ready, let database else { return false }
            if memoryVersionLocked(database: database) != nil {
                return true
            }
            return insertMemoryMetadataLocked(version: 0, database: database)
        }
    }

    @discardableResult
    func replaceAllMemoryEntries(_ entries: [PersistentMemoryItem]) -> Bool {
        syncOnQueue {
            guard ready, let database,
                  let version = memoryVersionLocked(database: database) else {
                return false
            }
            return transaction(database: database) {
                guard let before = loadMemoryEntriesLocked(database: database),
                      replaceMemoryEntriesLocked(entries, database: database),
                      recordMemoryChangesLocked(before: before, after: entries, origin: .manual, database: database) else {
                    return false
                }
                return updateMemoryVersionLocked(
                    expectedVersion: version,
                    nextVersion: version + 1,
                    database: database
                )
            }
        }
    }

    @discardableResult
    func applyMemoryMutation(_ mutation: MemoryMutationPlan) -> Bool {
        syncOnQueue {
            guard ready, let database else { return false }
            return transaction(database: database) {
                applyMemoryMutationLocked(mutation, origin: .manual, database: database)
            }
        }
    }

    /// 全部记忆改动记录，按先后顺序。量很小（每次改一条记忆一行）。
    func memoryChanges() -> [MemoryChange] {
        syncOnQueue {
            guard ready, let database else { return [] }
            return loadMemoryChangesLocked(database: database) ?? []
        }
    }

    /// 撤销一批记忆改动：在同一个事务里核对版本、换上撤销后的记忆、把这些改动记为已撤销。
    /// 撤销本身不另记一行，被撤销的那几行带上 `undone_at`。
    @discardableResult
    func undoMemoryChanges(
        sequences: [Int64],
        entries: [PersistentMemoryItem],
        expectedVersion: Int64
    ) -> Bool {
        syncOnQueue {
            guard ready, let database else { return false }
            return transaction(database: database) {
                guard let currentVersion = memoryVersionLocked(database: database),
                      currentVersion == expectedVersion,
                      replaceMemoryEntriesLocked(entries, database: database),
                      updateMemoryVersionLocked(
                          expectedVersion: currentVersion,
                          nextVersion: currentVersion + 1,
                          database: database
                      ),
                      let statement = prepare(
                          "UPDATE memory_changes SET undone_at = ? WHERE sequence = ? AND undone_at IS NULL;",
                          database: database
                      ) else {
                    return false
                }
                defer { sqlite3_finalize(statement) }
                let now = Date().timeIntervalSince1970
                for sequence in sequences {
                    sqlite3_reset(statement)
                    sqlite3_clear_bindings(statement)
                    guard bindDouble(statement, index: 1, value: now),
                          bindInt64(statement, index: 2, value: sequence),
                          sqlite3_step(statement) == SQLITE_DONE,
                          sqlite3_changes(database) == 1 else {
                        return false
                    }
                }
                return true
            }
        }
    }

    private func memoryVersionLocked(database: OpaquePointer) -> Int64? {
        guard let statement = prepare(
            "SELECT version FROM memory_metadata WHERE singleton = 1 LIMIT 1;",
            database: database
        ) else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(statement, 0)
    }

    private func insertMemoryMetadataLocked(
        version: Int64,
        database: OpaquePointer
    ) -> Bool {
        let sql = """
            INSERT INTO memory_metadata(singleton, version, updated_at)
            VALUES (1, ?, ?)
            ON CONFLICT(singleton) DO NOTHING;
            """
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        return bindInt64(statement, index: 1, value: version)
            && bindDouble(statement, index: 2, value: Date().timeIntervalSince1970)
            && sqlite3_step(statement) == SQLITE_DONE
            && memoryVersionLocked(database: database) != nil
    }

    private func updateMemoryVersionLocked(
        expectedVersion: Int64,
        nextVersion: Int64,
        database: OpaquePointer
    ) -> Bool {
        let sql = """
            UPDATE memory_metadata SET version = ?, updated_at = ?
            WHERE singleton = 1 AND version = ?;
            """
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        guard bindInt64(statement, index: 1, value: nextVersion),
              bindDouble(statement, index: 2, value: Date().timeIntervalSince1970),
              bindInt64(statement, index: 3, value: expectedVersion),
              sqlite3_step(statement) == SQLITE_DONE else {
            return false
        }
        return sqlite3_changes(database) == 1
    }

    private func loadMemoryEntriesLocked(
        database: OpaquePointer
    ) -> [PersistentMemoryItem]? {
        let sql = """
            SELECT id, content, created_at, updated_at
            FROM memory_entries ORDER BY sort_order ASC, id ASC;
            """
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        var entries: [PersistentMemoryItem] = []
        var stepResult = sqlite3_step(statement)
        while stepResult == SQLITE_ROW {
            guard let storedID = text(from: statement, column: 0),
                  let id = UUID(uuidString: storedID),
                  let content = text(from: statement, column: 1) else {
                return nil
            }
            let createdAt = sqlite3_column_type(statement, 2) == SQLITE_NULL
                ? nil
                : Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
            let updatedAt = sqlite3_column_type(statement, 3) == SQLITE_NULL
                ? nil
                : Date(timeIntervalSince1970: sqlite3_column_double(statement, 3))
            entries.append(
                PersistentMemoryItem(
                    id: id,
                    content: content,
                    createdAt: createdAt,
                    updatedAt: updatedAt
                )
            )
            stepResult = sqlite3_step(statement)
        }
        return stepResult == SQLITE_DONE ? entries : nil
    }

    private func replaceMemoryEntriesLocked(
        _ entries: [PersistentMemoryItem],
        database: OpaquePointer
    ) -> Bool {
        guard execute("DELETE FROM memory_entries;", database: database) else {
            return false
        }
        let sql = """
            INSERT INTO memory_entries(
                id, sort_order, content, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?);
            """
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        for (index, entry) in entries.enumerated() {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            guard bindText(statement, index: 1, value: entry.id.uuidString),
                  bindInt64(statement, index: 2, value: Int64(index)),
                  bindText(statement, index: 3, value: entry.content),
                  bindOptionalDouble(
                      statement,
                      index: 4,
                      value: entry.createdAt?.timeIntervalSince1970
                  ),
                  bindOptionalDouble(
                      statement,
                      index: 5,
                      value: entry.updatedAt?.timeIntervalSince1970
                  ),
                  sqlite3_step(statement) == SQLITE_DONE else {
                return false
            }
        }
        return true
    }

    func applyMemoryMutationLocked(
        _ mutation: MemoryMutationPlan,
        origin: MemoryChangeOrigin,
        database: OpaquePointer
    ) -> Bool {
        guard let currentVersion = memoryVersionLocked(database: database),
              currentVersion == mutation.expectedVersion else {
            return false
        }
        guard mutation.changesMemory else { return true }
        guard let before = loadMemoryEntriesLocked(database: database),
              replaceMemoryEntriesLocked(mutation.entries, database: database),
              recordMemoryChangesLocked(
                  before: before,
                  after: mutation.entries,
                  origin: origin,
                  database: database
              ) else {
            return false
        }
        return updateMemoryVersionLocked(
            expectedVersion: currentVersion,
            nextVersion: currentVersion + 1,
            database: database
        )
    }

    /// 对比改动前后的全部记忆，按记忆 ID 逐条记下新加、改动、删掉（和记忆写入在同一个事务里）。
    private func recordMemoryChangesLocked(
        before: [PersistentMemoryItem],
        after: [PersistentMemoryItem],
        origin: MemoryChangeOrigin,
        database: OpaquePointer
    ) -> Bool {
        var beforeByID: [UUID: (order: Int, item: PersistentMemoryItem)] = [:]
        for (order, item) in before.enumerated() where beforeByID[item.id] == nil {
            beforeByID[item.id] = (order, item)
        }
        var afterByID: [UUID: PersistentMemoryItem] = [:]
        for item in after where afterByID[item.id] == nil {
            afterByID[item.id] = item
        }
        var changes: [(id: UUID, before: (order: Int, item: PersistentMemoryItem)?, after: PersistentMemoryItem?)] = []
        for item in before where afterByID[item.id] == nil {
            changes.append((item.id, beforeByID[item.id], nil))
        }
        for item in after {
            if let previous = beforeByID[item.id] {
                if previous.item.content != item.content
                    || previous.item.createdAt != item.createdAt
                    || previous.item.updatedAt != item.updatedAt {
                    changes.append((item.id, previous, item))
                }
            } else {
                changes.append((item.id, nil, item))
            }
        }
        guard !changes.isEmpty else { return true }
        let sql = """
            INSERT INTO memory_changes(
                entry_id, before_content, before_created_at, before_updated_at, before_sort_order,
                after_content, after_created_at, after_updated_at,
                source, assistant_id, variant_id, call_id, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        let now = Date().timeIntervalSince1970
        let source: String
        let assistantID: String?, variantID: String?, callID: String?
        switch origin {
        case let .tool(assistant, variant, call):
            source = "tool"
            assistantID = assistant.uuidString
            variantID = variant?.uuidString
            callID = call
        case .manual:
            source = "manual"
            assistantID = nil
            variantID = nil
            callID = nil
        }
        for change in changes {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            let boundSortOrder: Bool
            if let order = change.before?.order {
                boundSortOrder = bindInt64(statement, index: 5, value: Int64(order))
            } else {
                boundSortOrder = sqlite3_bind_null(statement, 5) == SQLITE_OK
            }
            guard boundSortOrder,
                  bindText(statement, index: 1, value: change.id.uuidString),
                  bindOptionalText(statement, index: 2, value: change.before?.item.content),
                  bindOptionalDouble(statement, index: 3, value: change.before?.item.createdAt?.timeIntervalSince1970),
                  bindOptionalDouble(statement, index: 4, value: change.before?.item.updatedAt?.timeIntervalSince1970),
                  bindOptionalText(statement, index: 6, value: change.after?.content),
                  bindOptionalDouble(statement, index: 7, value: change.after?.createdAt?.timeIntervalSince1970),
                  bindOptionalDouble(statement, index: 8, value: change.after?.updatedAt?.timeIntervalSince1970),
                  bindText(statement, index: 9, value: source),
                  bindOptionalText(statement, index: 10, value: assistantID),
                  bindOptionalText(statement, index: 11, value: variantID),
                  bindOptionalText(statement, index: 12, value: callID),
                  bindDouble(statement, index: 13, value: now),
                  sqlite3_step(statement) == SQLITE_DONE else {
                return false
            }
        }
        return true
    }

    private func loadMemoryChangesLocked(database: OpaquePointer) -> [MemoryChange]? {
        let sql = """
            SELECT sequence, entry_id, before_content, before_created_at, before_updated_at, before_sort_order,
                   after_content, after_created_at, after_updated_at, source, assistant_id, variant_id, call_id,
                   undone_at
            FROM memory_changes ORDER BY sequence ASC;
            """
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        func optionalDate(_ column: Int32) -> Date? {
            sqlite3_column_type(statement, column) == SQLITE_NULL
                ? nil
                : Date(timeIntervalSince1970: sqlite3_column_double(statement, column))
        }
        var changes: [MemoryChange] = []
        var stepResult = sqlite3_step(statement)
        while stepResult == SQLITE_ROW {
            guard let storedEntryID = text(from: statement, column: 1),
                  let entryID = UUID(uuidString: storedEntryID),
                  let source = text(from: statement, column: 9) else {
                return nil
            }
            let before = text(from: statement, column: 2).map {
                PersistentMemoryItem(id: entryID, content: $0, createdAt: optionalDate(3), updatedAt: optionalDate(4))
            }
            let after = text(from: statement, column: 6).map {
                PersistentMemoryItem(id: entryID, content: $0, createdAt: optionalDate(7), updatedAt: optionalDate(8))
            }
            changes.append(
                MemoryChange(
                    sequence: sqlite3_column_int64(statement, 0),
                    entryID: entryID,
                    before: before,
                    beforeSortOrder: sqlite3_column_type(statement, 5) == SQLITE_NULL
                        ? nil
                        : Int(sqlite3_column_int64(statement, 5)),
                    after: after,
                    isManual: source == "manual",
                    assistantID: text(from: statement, column: 10).flatMap(UUID.init(uuidString:)),
                    variantID: text(from: statement, column: 11).flatMap(UUID.init(uuidString:)),
                    callID: text(from: statement, column: 12),
                    undoneAt: optionalDate(13)
                )
            )
            stepResult = sqlite3_step(statement)
        }
        return stepResult == SQLITE_DONE ? changes : nil
    }
}
