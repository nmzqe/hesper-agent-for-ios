import Foundation
import SQLite3

extension ConversationDatabase {
    // MARK: Usage ledger

    /// 记一行用量（问题清单第 56 条）。放到数据库队列上做，不等结果，不挡发请求。
    func appendUsage(_ record: UsageRecord) {
        Task.detached(priority: .utility) {
            _ = await self.asyncOnQueue { () -> Bool in
                guard self.ready, let database = self.database else { return false }
                return self.insertUsageLocked(record, database: database)
            }
        }
    }

    /// 测试和需要马上读回来的地方用：写完才返回。
    @discardableResult
    func appendUsageNow(_ record: UsageRecord) async -> Bool {
        await asyncOnQueue {
            guard self.ready, let database = self.database else { return false }
            return self.insertUsageLocked(record, database: database)
        }
    }

    /// 一段时间里的用量，按模型、请求种类、对话分好组加起来（`from` 为空 = 从头，`to` 为空 = 到现在）。
    func usageGroups(from: Date?, to: Date?) async -> [UsageGroup] {
        await asyncOnQueue {
            guard self.ready, let database = self.database else { return [] }
            return self.loadUsageGroupsLocked(from: from, to: to, database: database) ?? []
        }
    }

    /// 一个对话的缓存命中（第 216 条，上下文弹出框打开时读一次）。账本没按对话建索引，一次扫一遍整张表（每次请求一行，不大）。
    func usageCacheHits(sessionID: UUID) async -> UsageCacheHits {
        await asyncOnQueue {
            guard self.ready, let database = self.database else { return UsageCacheHits() }
            return self.loadUsageCacheHitsLocked(sessionID: sessionID, database: database) ?? UsageCacheHits()
        }
    }

    private func loadUsageCacheHitsLocked(sessionID: UUID, database: OpaquePointer) -> UsageCacheHits? {
        let kinds = "kind IN ('\(UsageRequestKind.answer.rawValue)', '\(UsageRequestKind.tool.rawValue)')"
        func rate(_ cached: Int64, _ input: Int64) -> Double? { input > 0 ? Double(cached) / Double(input) : nil }
        var hits = UsageCacheHits()
        let totalSQL = """
            SELECT SUM(input_tokens), SUM(cached_input_tokens) FROM model_usage
            WHERE session_id = ? AND \(kinds) AND input_tokens > 0 AND cached_input_tokens IS NOT NULL;
            """
        guard let total = prepare(totalSQL, database: database) else { return nil }
        defer { sqlite3_finalize(total) }
        guard bindText(total, index: 1, value: sessionID.uuidString) else { return nil }
        if sqlite3_step(total) == SQLITE_ROW, sqlite3_column_type(total, 0) != SQLITE_NULL {
            hits.total = rate(sqlite3_column_int64(total, 1), sqlite3_column_int64(total, 0))
        }
        return hits
    }

    /// 一段时间里的用量，按本地时间的钟点加起来，从早到晚（第 65 条）。
    /// 钟点由 SQLite 按系统时区算（`localtime`，夏令时也对），和 `Calendar.current` 用的是同一个时区。
    func usageHourBuckets(from: Date?, to: Date?) async -> [UsageHourBucket] {
        await asyncOnQueue {
            guard self.ready, let database = self.database else { return [] }
            return self.loadUsageHourBucketsLocked(from: from, to: to, database: database) ?? []
        }
    }

    /// 删一段时间的用量（都为空 = 全部删）；给了 `only` 就只删这段时间里那个模型 / 对话 / 种类的（第 132 条，明细左滑）。
    @discardableResult
    func deleteUsage(from: Date?, to: Date?, only match: UsageMatch? = nil) async -> Bool {
        await asyncOnQueue {
            guard self.ready, let database = self.database else { return false }
            var sql = "DELETE FROM model_usage WHERE created_at >= ? AND created_at < ?"
            switch match {
            case .model?: sql += " AND provider = ? AND model = ?"
            case .session?: sql += " AND session_id IS ?"
            case .kind?: sql += " AND kind = ?"
            case nil: break
            }
            guard let statement = self.prepare(sql + ";", database: database) else { return false }
            defer { sqlite3_finalize(statement) }
            guard self.bindDouble(statement, index: 1, value: from?.timeIntervalSince1970 ?? -Double.greatestFiniteMagnitude),
                  self.bindDouble(statement, index: 2, value: to?.timeIntervalSince1970 ?? Double.greatestFiniteMagnitude) else {
                return false
            }
            let bound: Bool
            switch match {
            case .model(let provider, let model)?:
                bound = self.bindText(statement, index: 3, value: provider) && self.bindText(statement, index: 4, value: model)
            case .session(let id)?:
                bound = self.bindOptionalText(statement, index: 3, value: id?.uuidString)
            case .kind(let kind)?:
                bound = self.bindText(statement, index: 3, value: kind.rawValue)
            case nil:
                bound = true
            }
            return bound && sqlite3_step(statement) == SQLITE_DONE
        }
    }

    private func insertUsageLocked(_ record: UsageRecord, database: OpaquePointer) -> Bool {
        let sql = """
            INSERT INTO model_usage (
                created_at, session_id, provider, model, kind,
                input_tokens, output_tokens, reasoning_tokens, cached_input_tokens
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        func bindCount(_ index: Int32, _ value: Int?) -> Bool {
            guard let value else { return sqlite3_bind_null(statement, index) == SQLITE_OK }
            return bindInt64(statement, index: index, value: Int64(value))
        }
        guard bindDouble(statement, index: 1, value: record.createdAt.timeIntervalSince1970),
              bindOptionalText(statement, index: 2, value: record.sessionID?.uuidString),
              bindText(statement, index: 3, value: record.providerName),
              bindText(statement, index: 4, value: record.model),
              bindText(statement, index: 5, value: record.kind.rawValue),
              bindCount(6, record.inputTokens),
              bindCount(7, record.outputTokens),
              bindCount(8, record.reasoningTokens),
              bindCount(9, record.cachedInputTokens) else {
            return false
        }
        return sqlite3_step(statement) == SQLITE_DONE
    }

    private func loadUsageGroupsLocked(from: Date?, to: Date?, database: OpaquePointer) -> [UsageGroup]? {
        let sql = """
            SELECT provider, model, kind, session_id, COUNT(*),
                   SUM(COALESCE(input_tokens, 0)), SUM(COALESCE(output_tokens, 0)),
                   SUM(COALESCE(reasoning_tokens, 0)), SUM(COALESCE(cached_input_tokens, 0))
            FROM model_usage
            WHERE created_at >= ? AND created_at < ?
            GROUP BY provider, model, kind, session_id;
            """
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard bindDouble(statement, index: 1, value: from?.timeIntervalSince1970 ?? -Double.greatestFiniteMagnitude),
              bindDouble(statement, index: 2, value: to?.timeIntervalSince1970 ?? Double.greatestFiniteMagnitude) else {
            return nil
        }
        var groups: [UsageGroup] = []
        var stepResult = sqlite3_step(statement)
        while stepResult == SQLITE_ROW {
            groups.append(
                UsageGroup(
                    providerName: text(from: statement, column: 0) ?? "",
                    model: text(from: statement, column: 1) ?? "",
                    kind: text(from: statement, column: 2).flatMap(UsageRequestKind.init(rawValue:)) ?? .other,
                    sessionID: text(from: statement, column: 3).flatMap(UUID.init(uuidString:)),
                    requestCount: Int(sqlite3_column_int64(statement, 4)),
                    inputTokens: Int(sqlite3_column_int64(statement, 5)),
                    outputTokens: Int(sqlite3_column_int64(statement, 6)),
                    reasoningTokens: Int(sqlite3_column_int64(statement, 7)),
                    cachedInputTokens: Int(sqlite3_column_int64(statement, 8))
                )
            )
            stepResult = sqlite3_step(statement)
        }
        return stepResult == SQLITE_DONE ? groups : nil
    }

    private func loadUsageHourBucketsLocked(from: Date?, to: Date?, database: OpaquePointer) -> [UsageHourBucket]? {
        let sql = """
            SELECT strftime('%Y %m %d %H', created_at, 'unixepoch', 'localtime') AS hour, COUNT(*),
                   SUM(COALESCE(input_tokens, 0)), SUM(COALESCE(output_tokens, 0)), SUM(COALESCE(reasoning_tokens, 0))
            FROM model_usage
            WHERE created_at >= ? AND created_at < ?
            GROUP BY hour
            ORDER BY hour;
            """
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard bindDouble(statement, index: 1, value: from?.timeIntervalSince1970 ?? -Double.greatestFiniteMagnitude),
              bindDouble(statement, index: 2, value: to?.timeIntervalSince1970 ?? Double.greatestFiniteMagnitude) else {
            return nil
        }
        let calendar = Calendar.current
        var buckets: [UsageHourBucket] = []
        var stepResult = sqlite3_step(statement)
        while stepResult == SQLITE_ROW {
            let parts = (text(from: statement, column: 0) ?? "").split(separator: " ").compactMap { Int($0) }
            if parts.count == 4,
               let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3])) {
                buckets.append(
                    UsageHourBucket(
                        start: start,
                        requestCount: Int(sqlite3_column_int64(statement, 1)),
                        inputTokens: Int(sqlite3_column_int64(statement, 2)),
                        outputTokens: Int(sqlite3_column_int64(statement, 3)),
                        reasoningTokens: Int(sqlite3_column_int64(statement, 4))
                    )
                )
            }
            stepResult = sqlite3_step(statement)
        }
        return stepResult == SQLITE_DONE ? buckets : nil
    }
}
