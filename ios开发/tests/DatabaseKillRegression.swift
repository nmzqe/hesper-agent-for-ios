import UIKit
import SQLite3

/// 第 336 条（12-14 用户："专门搞一个数据库的测试 尽可能把类似的情况都考虑进去 比如主动关闭 sys强杀 还有就是内存爆满的情况
/// 都试一试 尽可能把边界情况都考虑进去"）。真杀进程：`scripts/run-db-kill.py` 让 App 干活（`WENXIA_DB_KILL_PHASE=work`，
/// 场景 `WENXIA_DB_KILL_SCENARIO`），干到一半随机 kill -9（= 手动划掉、系统强杀、内存爆了被杀）或 terminate，再按正常开 App
/// 打开（`phase=check`）查：能打开、记下来已经存进库的一条不少、没有挂着"正在生成"的、库完整、没走到"只标这一条"的保险。
/// 同一个模拟器容器一轮接一轮用（像真手机一样越攒越多），上一轮查过的东西下一轮还得在。
@MainActor
enum DatabaseKillRegression {
    private static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private static var databasePath: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Conversations-v4/conversations.sqlite").path
    }
    private typealias Packet = StreamingReplayURLProtocol.Packet

    static func run() async {
        let environment = ProcessInfo.processInfo.environment
        let round = Int(environment["WENXIA_DB_KILL_ROUND"] ?? "0") ?? 0
        let scenario = environment["WENXIA_DB_KILL_SCENARIO"] ?? "stream"
        PrivacyConsent.grant()
        switch environment["WENXIA_DB_KILL_PHASE"] {
        case "work": await work(scenario: scenario, round: round)
        case "check": checkPhase(round: round, scenario: scenario)
        case "diskfull", "diskfill", "diskcheck":
            diskPhase(environment["WENXIA_DB_KILL_PHASE"] ?? "", folder: URL(fileURLWithPath: environment["WENXIA_DB_KILL_DIR"] ?? "/nonexistent"))
        default: break
        }
    }

    // MARK: - 记账（写在 Documents，脚本和下一轮都读）

    private static func readJSON<T: Decodable>(_ name: String, as type: T.Type) -> T? {
        guard let data = try? Data(contentsOf: documents.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func writeJSON<T: Encodable>(_ value: T, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: documents.appendingPathComponent(name), options: .atomic)
    }

    private static func writeRaw(_ object: [String: Any], _ name: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: documents.appendingPathComponent(name), options: .atomic)
    }

    /// 干活这边：现在到哪一步了（脚本看到 busy 才开始掐表）。
    private static func mark(_ round: Int, _ scenario: String, _ stage: String, _ detail: String = "") {
        writeRaw(["round": round, "scenario": scenario, "stage": stage, "detail": detail,
                  "at": Date().timeIntervalSince1970], "db-kill-marker.json")
    }

    /// 确认已经存进库的用户消息（对话 ID、消息 ID）：下一次打开必须还在。
    private static func expect(_ sessionID: UUID, _ messageID: UUID) {
        var list = readJSON("db-kill-expect.json", as: [[String]].self) ?? []
        list.append([sessionID.uuidString, messageID.uuidString])
        writeJSON(list, "db-kill-expect.json")
    }

    // MARK: - 干活

    private static func raw(_ object: [String: Any], delay: Int) -> Packet {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return .init(delayMS: delay, data: Data("data: ".utf8) + data + Data("\r\n\r\n".utf8))
    }
    private static let done = Packet(delayMS: 5, data: Data("data: [DONE]\r\n\r\n".utf8))
    private static let finishTools = raw(["choices": [["index": 0, "delta": [String: String](), "finish_reason": "tool_calls"]]], delay: 10)

    private static func slowText(_ tag: String, chunks: Int, delay: Int) -> [Packet] {
        (0..<chunks).map { StreamingPipelineRegression.packet(["content": "第 \($0) 段（\(tag)）写得慢一点，好让进程在半路被杀。"], delay: delay) } + [done]
    }

    private static func slowThinking(chunks: Int, delay: Int) -> [Packet] {
        (0..<chunks).map { StreamingPipelineRegression.packet(["reasoning_content": "想第 \($0) 步。"], delay: delay) }
    }

    private static func calls(_ round: Int, count: Int, sleepMS: Int) -> [Packet] {
        (0..<count).map { index in
            let arguments = ["purpose": "等一会儿", "user_message": "等一会儿", "code": "await wx.sleep(\(sleepMS)); return 'kill ok \(index)'", "display": "none"]
            let json = String(data: try! JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]), encoding: .utf8)!
            return raw(["choices": [["index": 0, "delta": ["role": "assistant", "tool_calls": [[
                "index": index, "id": "call_kill_\(round)_\(index)", "type": "function", "function": ["name": "run_javascript", "arguments": json]
            ]]]]]], delay: 10)
        } + [finishTools, done]
    }

    private static func toolCall(_ id: String, _ name: String, _ arguments: [String: Any]) -> [Packet] {
        let json = String(data: try! JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]), encoding: .utf8)!
        return [raw(["choices": [["index": 0, "delta": ["role": "assistant", "tool_calls": [[
            "index": 0, "id": id, "type": "function", "function": ["name": name, "arguments": json]
        ]]]]]], delay: 10), finishTools, done]
    }

    /// 第 337 条：写上窗口大小，正式发送前不去查模型列表（replay.invalid 在模拟器上要等好几秒，子代理交汇报那一轮赶不上被杀）。
    private static let offline: APIConfiguration = {
        var configuration = APIConfiguration(name: "offline-kill", baseURL: "https://replay.invalid/v1", model: "offline", instructions: "",
                                             protocolMode: .chatCompletions, memoryMode: .manualTranscript, streamResponses: true, temperature: 1)
        configuration.contextWindowTokens = 128_000
        return configuration
    }()

    /// 发一句：等用户那条真进了库再记账（记了的下一次打开必须在）。
    private static func send(_ store: ChatStore, _ text: String) async -> UUID? {
        guard let sessionID = store.regressionPrepareKillSession(offline) else { return nil }
        store.draftText = text
        store.sendDraft()
        guard let userID = store.sessions.first(where: { $0.id == sessionID })?.messages.last(where: { $0.role == .user && $0.text == text })?.id else {
            return sessionID
        }
        for _ in 0..<150 {
            if ConversationDatabase.shared.loadSession(id: sessionID)?.messages.contains(where: { $0.id == userID }) == true {
                expect(sessionID, userID)
                break
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return sessionID
    }

    private static func waitIdle(_ store: ChatStore, _ sessionID: UUID?, seconds: Double) async {
        guard let sessionID else { return }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, store.isSending(sessionID: sessionID) {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private static func work(scenario: String, round: Int) async {
        mark(round, scenario, "launching")
        URLProtocol.registerClass(StreamingReplayURLProtocol.self)
        StreamingReplayURLProtocol.configure([])
        let store = ChatStore()
        guard store.isConversationDatabaseReady else {
            mark(round, scenario, "not-ready", String(describing: store.conversationDatabaseState))
            return
        }
        store.settings.confirmedAlwaysToolGroups = Set(AdvancedTools.PermissionGroup.allCases)
        store.setFullAgentPermission(true)
        store.apiKey = "sk-regression-kill"
        let tag = "r\(round)"
        // 回的内容先做好（Packet 能跨线程传），分流的闭包里只挑（闭包不在主线程上跑）。
        let answer = slowText(tag, chunks: 20, delay: 120)
        let toolRound = slowThinking(chunks: 8, delay: 60) + calls(round, count: 4, sleepMS: 1_200)
        switch scenario {
        case "tools":
            StreamingReplayURLProtocol.router = { body in body.contains("kill ok") ? answer : toolRound }
            _ = store.createSession()
            mark(round, scenario, "busy")
            let id = await send(store, "跑几条工具 \(tag)")
            await waitIdle(store, id, seconds: 30)
        case "resume":
            // 上一轮在跑工具时被杀，留下了中断卡片：点重试，跑的中途再被杀（12-14 手机上那次就是这样）。
            // 只点测试自己留下的卡片（放了手机库的那一轮，手机上的卡片不碰：重试会真去跑那些工具）。
            let pending = store.sessions.filter { $0.messages.contains { $0.role == .user && $0.text.hasPrefix("跑几条工具 r") } }
                .flatMap(\.messages).last { store.canRetryInterruptedTools(for: $0) }
            StreamingReplayURLProtocol.router = { body in body.contains("kill ok") ? answer : toolRound }
            if let pending {
                mark(round, scenario, "busy", "retry")
                _ = store.retryInterruptedTools(for: pending)
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            } else {
                _ = store.createSession()
                mark(round, scenario, "busy", "no-card-tools")
                let id = await send(store, "跑几条工具 \(tag)")
                await waitIdle(store, id, seconds: 30)
            }
        case "subagents":
            let delegate = toolCall("call_kill_delegate_\(round)", ToolDefinition.delegateTasks.name, [
                "purpose": "分头查", "user_message": "派三个子代理分头查",
                "tasks": [["title": "查A", "brief": "查 A，交回一句话。"], ["title": "查B", "brief": "查 B，交回一句话。"],
                          ["title": "查C", "brief": "查 C，交回一句话。"]]])
            let skill = toolCall("call_kill_skill_\(round)", ToolDefinition.loadSubagentSkill.name, ["purpose": "派子代理"])
            let subReply = slowText(tag + "-sub", chunks: 25, delay: 150), finalReply = slowText(tag + "-final", chunks: 10, delay: 100)
            let ack = [StreamingPipelineRegression.packet(["content": "已经派出去了。"], delay: 5), done]
            // 第 337 条起派完马上返回：主 AI 先回一句"派出去了"，子代理做完 App 再发一条 [子代理汇报]。
            StreamingReplayURLProtocol.router = { body in
                if body.contains("派给你的任务：") { return subReply }
                if body.contains("[子代理汇报] App 自动发给你的") { return finalReply }
                if body.contains("dispatched") { return ack }
                if body.contains("派子代理的工具已加上") { return delegate }
                return skill
            }
            _ = store.createSession()
            mark(round, scenario, "busy")
            let id = await send(store, "派子代理 \(tag)")
            await waitIdle(store, id, seconds: 40)
        case "delete":
            // 先攒三个有内容的对话，再一次删两个（删在后台做，第 326 条）；删的同时另一个对话在写长回答。
            let long = slowText(tag, chunks: 40, delay: 120), short = [StreamingPipelineRegression.packet(["content": "好。"], delay: 5), done]
            StreamingReplayURLProtocol.router = { body in body.contains("长回答") ? long : short }
            var made: [UUID] = []
            for index in 0..<3 {
                _ = store.createSession()
                if let id = await send(store, "攒一个对话 \(tag)-\(index)") {
                    await waitIdle(store, id, seconds: 5)
                    made.append(id)
                }
            }
            _ = store.createSession()
            let longID = await send(store, "长回答 \(tag)")
            let victims = Array(made.prefix(2))
            // 要删的先记下（这些对话里的消息不再要求在）；库里确认删掉了的另记（以后不许再出现）。
            var deleting = readJSON("db-kill-deleting.json", as: [String].self) ?? []
            deleting += victims.map(\.uuidString)
            writeJSON(deleting, "db-kill-deleting.json")
            mark(round, scenario, "busy", "deleting")
            let asked = CACurrentMediaTime()
            store.deleteSessions(victims)
            for _ in 0..<500 {
                if !victims.contains(where: { ConversationDatabase.shared.loadSession(id: $0) != nil }) { break }
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            let gone = victims.filter { ConversationDatabase.shared.loadSession(id: $0) == nil }
            var deleted = readJSON("db-kill-deleted.json", as: [String].self) ?? []
            deleted += gone.map(\.uuidString)
            writeJSON(deleted, "db-kill-deleted.json")
            mark(round, scenario, "busy", "deleted in \(Int((CACurrentMediaTime() - asked) * 1000))ms")
            await waitIdle(store, longID, seconds: 20)
        case "memory":
            // 内存吃紧：一边写长回答，一边每 100ms 发一次内存警告、一块块占内存（模拟器上不会真被系统杀，杀由脚本来）。
            let reply = slowThinking(chunks: 20, delay: 50) + slowText(tag, chunks: 40, delay: 100)
            StreamingReplayURLProtocol.router = { _ in reply }
            _ = store.createSession()
            mark(round, scenario, "busy")
            let id = await send(store, "内存紧的时候写长回答 \(tag)")
            var ballast: [Data] = []
            let deadline = Date().addingTimeInterval(12)
            while Date() < deadline, let id, store.isSending(sessionID: id) {
                NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared)
                if ballast.count < 24 {
                    var block = Data(count: 32 * 1024 * 1024)
                    block.withUnsafeMutableBytes { buffer in
                        guard let base = buffer.baseAddress else { return }
                        memset(base, Int32(ballast.count & 0xFF), buffer.count)
                    }
                    ballast.append(block)
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            _ = ballast.count
        default:
            let reply = slowThinking(chunks: 15, delay: 60) + slowText(tag, chunks: 40, delay: 120)
            StreamingReplayURLProtocol.router = { _ in reply }
            _ = store.createSession()
            mark(round, scenario, "busy")
            let id = await send(store, "写一段长回答 \(tag)")
            await waitIdle(store, id, seconds: 20)
        }
        mark(round, scenario, "done")
    }

    // MARK: - 打开后查

    private static func sqliteRows(_ sql: String) -> [String]? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(databasePath, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else { return nil }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append(sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "")
        }
        return rows
    }

    private static func checkPhase(round: Int, scenario: String) {
        var checks: [[String: Any]] = []
        func check(_ passed: Bool, _ name: String) { checks.append(["name": name, "passed": passed]) }
        let started = CACurrentMediaTime()
        let store = ChatStore()
        let launchMS = Int((CACurrentMediaTime() - started) * 1000)
        let state = store.conversationDatabaseState
        check(state == .ready, "db kill r\(round) \(scenario): the app opens (\(state), \(launchMS)ms)")

        let sessions = store.sessions
        let present = Dictionary(sessions.map { ($0.id.uuidString, Set($0.messages.map(\.id.uuidString))) }, uniquingKeysWith: { a, _ in a })
        let deleting = Set(readJSON("db-kill-deleting.json", as: [String].self) ?? [])
        let expected = readJSON("db-kill-expect.json", as: [[String]].self) ?? []
        let missing = expected.filter { $0.count == 2 && !deleting.contains($0[0]) && present[$0[0]]?.contains($0[1]) != true }
        check(missing.isEmpty, "db kill r\(round) \(scenario): every user message that had reached the database is still there (\(expected.count) expected, \(missing.count) missing)")
        let known = readJSON("db-kill-known.json", as: [String: [String]].self) ?? [:]
        var lostKnown = 0
        for (sessionID, messageIDs) in known where !deleting.contains(sessionID) {
            lostKnown += messageIDs.filter { present[sessionID]?.contains($0) != true }.count
        }
        check(lostKnown == 0, "db kill r\(round) \(scenario): everything seen at the previous open is still there (\(known.values.reduce(0) { $0 + $1.count }) messages, \(lostKnown) lost)")
        // 点了删除、库里还没删完就被杀的，回来算正常（记个数）；库里确认删掉的，再出现就是错。
        let deletedForSure = Set(readJSON("db-kill-deleted.json", as: [String].self) ?? [])
        let reappeared = deletedForSure.filter { present[$0] != nil }
        let cameBackUncommitted = deleting.subtracting(deletedForSure).filter { present[$0] != nil }.count
        check(reappeared.isEmpty, "db kill r\(round) \(scenario): conversations already deleted in the database do not come back (\(deletedForSure.count) deleted, \(reappeared.count) back)")

        let messages = sessions.flatMap(\.messages)
        let streaming = messages.filter(\.isStreaming).count
        let runningTools = messages.filter { $0.processSegments.contains { $0.kind == .toolActivity && $0.status == .running } }.count
        let runningSubagents = sessions.compactMap(\.subagent).filter { $0.status == .running || $0.status == .queued }.count
        check(streaming == 0 && runningTools == 0 && runningSubagents == 0,
              "db kill r\(round) \(scenario): nothing is left looking like it is still running (streaming \(streaming), tools \(runningTools), sub-agents \(runningSubagents))")

        let integrity = sqliteRows("PRAGMA integrity_check;") ?? ["nil"]
        let foreignKeys = sqliteRows("PRAGMA foreign_key_check;")?.count ?? -1
        let unfinished = sqliteRows("SELECT count(*) FROM generations WHERE status IN ('pending', 'generating', 'streaming');")?.first ?? "nil"
        check(integrity == ["ok"] && foreignKeys == 0 && unfinished == "0",
              "db kill r\(round) \(scenario): the database is intact (integrity \(integrity.prefix(2)), foreign keys \(foreignKeys), unfinished generations \(unfinished))")
        check(ConversationDatabase.shared.regressionRecoveryConflictCount == 0,
              "db kill r\(round) \(scenario): every unfinished reply was closed normally, none needed the one-reply safety net (\(ConversationDatabase.shared.regressionRecoveryConflictCount))")
        let interruptedCards = messages.filter { store.canRetryInterruptedTools(for: $0) }.count
        if let minimum = Int(ProcessInfo.processInfo.environment["WENXIA_DB_KILL_MIN_SESSIONS"] ?? "") {
            // 手机库那一轮：手机上 194 个对话（含子代理）都要读出来。
            check(sessions.count >= minimum, "db kill r\(round) \(scenario): the phone database opens with all its conversations (\(sessions.count) of at least \(minimum))")
        }

        if state == .ready {
            writeJSON(present.mapValues { Array($0) }, "db-kill-known.json")
        }
        let failed = checks.filter { ($0["passed"] as? Bool) != true }.count
        writeRaw(["round": round, "scenario": scenario, "passed": checks.count - failed, "failed": failed, "checks": checks,
                  "launchMS": launchMS, "sessions": sessions.count, "deletedButBack": cameBackUncommitted, "messages": messages.count, "retryCards": interruptedCards],
                 "db-kill-check.json")
    }
    // MARK: - 磁盘满了

    /// 磁盘满：脚本挂一个 8 MB 的小磁盘，库开在上面，一直存到存不进（SQLITE_FULL）。要求：存不进只是返回失败、不闪退；
    /// 已经存进的都读得出、库没坏；腾出地方以后又能存。`diskfill` 只管存（脚本半路 kill -9），`diskcheck` 是杀完再打开查。
    private static func diskPhase(_ phase: String, folder: URL) {
        let fm = FileManager.default
        let support = folder.appendingPathComponent("support", isDirectory: true)
        let filler = folder.appendingPathComponent("filler.bin")
        let savedFile = "db-kill-disk-saved.json"
        var checks: [[String: Any]] = []
        func check(_ passed: Bool, _ name: String) { checks.append(["name": name, "passed": passed]) }
        func session(_ index: Int) -> ChatSession {
            let body = String(repeating: "磁盘快满了还在写。", count: 3_000) + "（\(index)）"
            return ChatSession(title: "满盘 \(index)", messages: [
                ChatMessage(role: .user, text: "第 \(index) 问"),
                ChatMessage(role: .assistant, text: body, completedAt: Date())
            ])
        }
        func storedIDs(_ database: ConversationDatabase) -> Set<String>? {
            database.loadSessions().sessions.map { Set($0.map(\.id.uuidString)) }
        }
        func integrity() -> String {
            var handle: OpaquePointer?
            let path = support.appendingPathComponent("Conversations-v4/conversations.sqlite").path
            guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else { return "open failed" }
            defer { sqlite3_close(handle) }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "PRAGMA integrity_check;", -1, &statement, nil) == SQLITE_OK, let statement else { return "prepare failed" }
            defer { sqlite3_finalize(statement) }
            return sqlite3_step(statement) == SQLITE_ROW ? (sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "") : "no row"
        }
        if phase != "diskcheck" {
            try? fm.removeItem(at: support)
            try? fm.removeItem(at: filler)
            try? fm.createDirectory(at: support, withIntermediateDirectories: true)
            // 先占 1.5 MB，满了以后删掉它腾地方。
            fm.createFile(atPath: filler.path, contents: Data(count: 1_500_000))
            writeJSON([String](), savedFile)
            let database = ConversationDatabase(applicationSupportDirectory: support)
            // 脚本看到 filling 才开始掐表（App 起来要一会儿，早杀了就根本没存）。
            writeRaw(["stage": "filling", "at": Date().timeIntervalSince1970], "db-kill-disk-marker.json")
            var saved: [String] = []
            var failedAt: Int?
            for index in 0..<400 {
                let next = session(index)
                if database.saveSession(next) {
                    saved.append(next.id.uuidString)
                    writeJSON(saved, savedFile)
                    // 存得慢一点，脚本的 kill -9 才落得在"正在存、快满了"的时候。
                    if phase == "diskfill" { Thread.sleep(forTimeInterval: 0.03) }
                } else {
                    failedAt = index
                    break
                }
            }
            writeRaw(["stage": "filled", "saved": saved.count], "db-kill-disk-marker.json")
            if phase == "diskfill" { return }
            check(failedAt != nil && saved.count > 5, "disk full: saving stops with a failure, not a crash, once the disk is full (\(saved.count) saved, failed at \(failedAt.map(String.init) ?? "never"))")
            let sameConnection = storedIDs(database)
            check(sameConnection.map { Set(saved).isSubset(of: $0) } == true,
                  "disk full: the same connection still reads every saved conversation (\(sameConnection?.count ?? -1) of \(saved.count))")
            check(!database.saveSession(session(999)), "disk full: one more save on the full disk still fails cleanly")
        }
        let saved = readJSON(savedFile, as: [String].self) ?? []
        let reopened = ConversationDatabase(applicationSupportDirectory: support)
        let launch = reopened.loadLaunch(recoverInterrupted: true).result
        var launchIDs: Set<String>?
        if case .success(let snapshot) = launch { launchIDs = Set(snapshot.sessions.map(\.id.uuidString)) }
        check(launchIDs.map { Set(saved).isSubset(of: $0) } == true,
              "disk \(phase): a new connection on the full disk opens and reads every saved conversation (\(launchIDs?.count ?? -1) in the database, \(saved.count) confirmed saved)")
        let integrityFull = integrity()
        check(integrityFull == "ok", "disk \(phase): the database on the full disk is intact (\(integrityFull))")
        try? fm.removeItem(at: filler)
        let extra = session(1_000)
        check(reopened.saveSession(extra), "disk \(phase): after freeing space, saving works again")
        let third = ConversationDatabase(applicationSupportDirectory: support)
        let finalIDs = storedIDs(third)
        check(finalIDs.map { Set(saved + [extra.id.uuidString]).isSubset(of: $0) } == true && integrity() == "ok",
              "disk \(phase): after freeing space everything is there and the database is intact (\(finalIDs?.count ?? -1))")
        let failed = checks.filter { ($0["passed"] as? Bool) != true }.count
        // 库里比"确认存上的"多出来几条（正在存时被杀、还没来得及记账的那条），记个数。
        let extraAfterReopen = (launchIDs?.count ?? 0) - Set(saved).intersection(launchIDs ?? []).count
        writeRaw(["phase": phase, "passed": checks.count - failed, "failed": failed, "checks": checks, "saved": saved.count,
                  "extraAfterReopen": extraAfterReopen], "db-kill-disk-\(phase).json")
    }
}
