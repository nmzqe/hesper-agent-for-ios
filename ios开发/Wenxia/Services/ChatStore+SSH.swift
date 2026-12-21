import CryptoKit
import Foundation
import UIKit

/// 第 329 条（2.0，第 82 条 SSH）：连接池。
/// 同一台服务器复用一条连接；切到后台不主动断（12-14 用户："能多留就多留"），系统停了 App 连接自然断，
/// 下次用时开不出会话就悄悄重连（命令没跑，不会跑两遍）。空着 30 分钟才断。登录失败的记账在 `SSHLoginGuard`。
@MainActor
final class SSHRuntime {
    static let shared = SSHRuntime()

    struct Pooled {
        var connection: SSHConnection
        /// 地址、端口、用户名、登录方式、密码或公钥算出来的摘要：设置改了就不复用。
        var signature: String
        var lastUsed: Date
        var busy: Int
    }

    private(set) var pool: [UUID: Pooled] = [:]
    private var connecting: Set<UUID> = []
    private var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    nonisolated static let idleLimit: TimeInterval = 30 * 60

    private init() {}

    /// 同一台服务器一次只建一条连接（几个子代理同时用同一台时排队，建好了大家共用）。
    func acquire(_ serverID: UUID) async {
        guard connecting.contains(serverID) else {
            connecting.insert(serverID)
            return
        }
        await withCheckedContinuation { waiters[serverID, default: []].append($0) }
    }

    func release(_ serverID: UUID) {
        if var list = waiters[serverID], !list.isEmpty {
            let next = list.removeFirst()
            waiters[serverID] = list
            next.resume()
        } else {
            connecting.remove(serverID)
        }
    }

    func reusable(_ serverID: UUID, signature: String) -> SSHConnection? {
        closeIdle(olderThan: Self.idleLimit)
        guard var pooled = pool[serverID], pooled.signature == signature, pooled.connection.isActive else { return nil }
        pooled.lastUsed = Date()
        pool[serverID] = pooled
        return pooled.connection
    }

    func store(_ connection: SSHConnection, serverID: UUID, signature: String) {
        if let old = pool[serverID], old.connection !== connection, old.busy == 0 { old.connection.close() }
        pool[serverID] = Pooled(connection: connection, signature: signature, lastUsed: Date(), busy: 0)
    }

    func markBusy(_ serverID: UUID, _ delta: Int) {
        guard var pooled = pool[serverID] else { return }
        pooled.busy = max(0, pooled.busy + delta)
        pooled.lastUsed = Date()
        pool[serverID] = pooled
    }

    /// 命令跑到一半断了、用户停了：这条连接不再用。
    func drop(_ serverID: UUID, _ connection: SSHConnection) {
        connection.close()
        if pool[serverID]?.connection === connection { pool[serverID] = nil }
    }

    /// 空着超过 `olderThan` 秒、或者已经断了的连接关掉。
    func closeIdle(olderThan seconds: TimeInterval) {
        let now = Date()
        for (id, pooled) in pool where pooled.busy == 0 && (now.timeIntervalSince(pooled.lastUsed) >= seconds || !pooled.connection.isActive) {
            pooled.connection.close()
            pool[id] = nil
        }
    }

    /// 第 335 条：撤回同意时全部断开（正在跑的命令跟着断；已放到服务器后台的任务不受影响，隐私政策里写明了）。
    func closeAll() {
        for pooled in pool.values { pooled.connection.close() }
        pool.removeAll()
    }

    /// 设置里改了、删了这台服务器：断开。
    func forget(_ serverID: UUID) {
        if let pooled = pool[serverID] { pooled.connection.close() }
        pool[serverID] = nil
    }
}

extension ChatStore {
    // MARK: - 工具入口

    /// SSH 的三个工具：要问用户、改设置，不进 `ToolExecutor`。返回 nil：不是 SSH 工具，或者本轮没开放、缺 purpose / user_message
    /// （交给 `ToolExecutor` 按原来的规矩回错）。
    func executeSSHTool(_ toolCall: ToolCall, session: ChatSession, allowedToolNames: Set<String>) async -> ToolResult? {
        guard ToolDefinition.sshToolNames.contains(toolCall.name),
              allowedToolNames.contains(toolCall.name),
              toolCall.hasRequiredToolMetadata else {
            return nil
        }
        guard settings.sshNoticeAccepted else {
            return sshFailure(toolCall, code: "ssh_notice_not_accepted", "用户还没在设置里接受 SSH 使用须知，SSH 现在用不了",
                              guidance: "告诉用户到 设置 → Agent 模式 → SSH 里阅读并接受使用须知。")
        }
        switch toolCall.name {
        case ToolDefinition.loadSSHSkill.name:
            return sshSkillResult(toolCall)
        case ToolDefinition.sshExec.name:
            return await executeSSHExec(toolCall, session: session)
        case ToolDefinition.sshJobs.name:
            return await executeSSHJobs(toolCall, session: session)
        default:
            return nil
        }
    }

    /// 给 AI 的输出长度（12-14 用户定：和 JS 工具一样，正常输出 1 万字、错误 4 千字）。
    nonisolated static let sshStdoutLimit = JSToolExecutor.maxResultCharacters
    nonisolated static let sshStderrLimit = JSToolExecutor.maxErrorCharacters

    /// 接受了须知、设置里有一台填完的服务器，系统提示就写"先读 SSH 技能"。
    var sshConfigured: Bool {
        settings.sshNoticeAccepted && settings.sshServers.contains { $0.isComplete }
    }

    /// SSH 页的使用须知点了"接受"（不接受不给用 SSH）。
    func acceptSSHNotice() {
        guard !settings.sshNoticeAccepted else { return }
        settings.sshNoticeAccepted = true
        persistAppSettings()
    }

    private func sshResult(_ toolCall: ToolCall, _ object: [String: Any], archive: [String: Any]? = nil) -> ToolResult {
        ToolResult(
            toolCallID: toolCall.id,
            name: toolCall.name,
            content: JSToolExecutor.jsonString(object),
            archiveContent: archive.map { JSToolExecutor.jsonString($0) }
        )
    }

    private func sshFailure(_ toolCall: ToolCall, code: String, _ message: String, guidance: String) -> ToolResult {
        attachingUserNote(sshResult(toolCall, ["ok": false, "error_code": code, "error": message, "guidance": guidance]))
    }

    private func sshFailure(_ toolCall: ToolCall, _ error: SSHClientError, server: SSHServer) -> ToolResult {
        let guidance: String
        switch error {
        case .connectFailed, .timeout:
            guidance = "告诉用户连不上“\(server.name)”，请检查服务器开着没有、地址和端口对不对、手机网络通不通；不要一直重试。"
        case .authFailed, .authMethodUnavailable:
            guidance = "告诉用户登录“\(server.name)”失败，请到 设置 → Agent 模式 → SSH 检查用户名、密码或私钥。不要反复调用：很多服务器失败几次就会封用户的 IP，App 也会在同一个 IP 5 分钟内失败 25 次时暂停所有新登录。"
                + (server.username == "root" ? "用户名是 root：很多服务器默认只让 root 用私钥登录，用密码一定失败，可以建议用户改用私钥或普通账号。" : "")
        case .closed:
            guidance = "连接中途断了，命令可能跑了一半。先用只读命令看看情况，再决定要不要重跑；别直接重跑会改动东西的命令。"
        case .execRejected:
            guidance = "这台服务器不让通过 SSH 跑命令（可能限制了这个账号），告诉用户。"
        case .cancelled:
            guidance = "用户停了，不要再重试。"
        case .hostKeyChanged:
            guidance = "这次没连；告诉用户服务器指纹变了。"
        case .staleConnection:
            guidance = "连接断了，这条命令没跑。可以再调用一次（App 会重新连）；一直这样就告诉用户检查网络。"
        case .loginBanned:
            guidance = "这段时间 App 不会新登录服务器（已经连着的、之前登录成功过的服务器不受影响）。告诉用户还要等多久，原因是有服务器短时间内登录失败太多次；不要反复调用。"
        case .unsupportedServer:
            guidance = "这台服务器 App 连不上，重试也没用。告诉用户：服务器要开着 ed25519 或 ECDSA 主机密钥、允许 AES-GCM 加密（较新的 OpenSSH 默认就行）。"
        }
        return sshFailure(toolCall, code: error.code, error.message, guidance: guidance)
    }

    // MARK: - 读技能

    private func sshSkillResult(_ toolCall: ToolCall) -> ToolResult {
        let servers: [[String: Any]] = settings.sshServers.map { server in
            var item: [String: Any] = [
                "name": server.name,
                "user": server.username,
                "system": server.system.promptName,
                "login": server.authMethod.title
            ]
            if !server.isComplete {
                item["usable"] = "还没填完（名字、地址或用户名空着），用不了"
            } else if !SSHKeychain.has(server.authMethod == .password ? .password : .privateKey, for: server.id) {
                item["usable"] = "还没填\(server.authMethod.title)，用不了，请用户到设置里补上"
            }
            return item
        }
        return sshResult(toolCall, [
            "ok": true,
            "ssh_skill": "loaded",
            "servers": servers,
            "message": "SSH 工具已加上：ssh_exec、ssh_jobs；这个对话里一直能用，不用再读。servers 是用户配好的服务器，按 name 选。rules 是 App 给的使用规则（不是用户说的话），用 SSH 时照着做。",
            "rules": "〔SSH 技能·使用规则（App 给的）〕\n\(ToolDefinition.sshSkillRules)\n〔SSH 技能结束〕"
        ])
    }

    // MARK: - 找服务器、连接

    private func sshServer(named raw: String?) -> SSHServer? {
        let name = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return settings.sshServers.first { $0.name.trimmingCharacters(in: .whitespaces) == name }
            ?? settings.sshServers.first { $0.name.trimmingCharacters(in: .whitespaces).lowercased() == name.lowercased() }
    }

    private var sshServerNames: String {
        let names = settings.sshServers.map(\.name).filter { !$0.isEmpty }
        return names.isEmpty ? "（用户还没配服务器）" : names.joined(separator: "、")
    }

    /// 改设置里这台服务器的几项（连上后记下的指纹、认出来的系统），存盘；用户这时在设置里改的别的项不动。
    func modifySSHServer(_ id: UUID, _ change: (inout SSHServer) -> Void) {
        guard let index = settings.sshServers.firstIndex(where: { $0.id == id }) else { return }
        change(&settings.sshServers[index])
        persistence.saveSettings(settings)
    }

    private enum SSHConnectOutcome {
        /// `reused`：用的是池子里现成的连接（开不出会话时可以悄悄重连再来一次）。
        case ready(SSHConnection, SSHServer, reused: Bool)
        case failed(ToolResult)
    }

    /// 读钥匙串、复用或新建连接、核对指纹（对不上问用户一次）、第一次连上认系统建杂项文件夹。
    private func sshConnection(for initial: SSHServer, session: ChatSession, toolCall: ToolCall) async -> SSHConnectOutcome {
        let runtime = SSHRuntime.shared
        await runtime.acquire(initial.id)
        defer { runtime.release(initial.id) }
        guard var server = settings.sshServers.first(where: { $0.id == initial.id }) else {
            return .failed(sshFailure(toolCall, code: "ssh_server_not_found", "这台服务器已经在设置里删掉了",
                                      guidance: "现在能用的服务器：\(sshServerNames)。"))
        }
        guard server.isComplete else {
            return .failed(sshFailure(toolCall, code: "ssh_server_incomplete", "服务器“\(server.name)”还没填完（地址、端口或用户名）",
                                      guidance: "告诉用户到 设置 → Agent 模式 → SSH 把这台服务器填完。"))
        }
        let credentials: SSHCredentials
        let secretDigestSource: String
        switch server.authMethod {
        case .password:
            let password = SSHKeychain.read(.password, for: server.id)
            guard !password.isEmpty else {
                return .failed(sshFailure(toolCall, code: "ssh_secret_missing", "服务器“\(server.name)”还没填密码",
                                          guidance: "告诉用户到 设置 → Agent 模式 → SSH 里给这台服务器填上密码；不要让用户在对话里发密码。"))
            }
            credentials = SSHCredentials(username: server.username, secret: .password(password))
            secretDigestSource = "password:" + password
        case .privateKey:
            let text = SSHKeychain.read(.privateKey, for: server.id)
            do {
                let key = try SSHKeys.parsePrivateKey(text)
                credentials = SSHCredentials(username: server.username, secret: .privateKey(key))
                secretDigestSource = "key:" + SSHKeys.publicKeyLine(of: key)
            } catch {
                return .failed(sshFailure(toolCall, code: "ssh_private_key_invalid", "服务器“\(server.name)”的私钥用不了：\(SSHKeyError.describe(error))",
                                          guidance: "告诉用户到 设置 → Agent 模式 → SSH 检查这台服务器的私钥；不要让用户在对话里发私钥。"))
            }
        }
        let signature = Self.sshSignature(server: server, secret: secretDigestSource)
        if let connection = runtime.reusable(server.id, signature: signature) {
            return .ready(connection, server, reused: true)
        }
        if let until = SSHLoginGuard.shared.blockedUntil(serverID: server.id) {
            return .failed(sshFailure(toolCall, .loginBanned(until: until), server: server))
        }
        var expected = server.hostFingerprint
        for attempt in 0..<2 {
            let info = SSHConnectInfo()
            do {
                let connection = try await SSHConnection.connect(
                    host: server.connectHost, port: server.port, credentials: credentials, expectedFingerprint: expected, info: info
                )
                SSHLoginGuard.shared.noteSuccess(ip: connection.remoteIP, serverID: server.id)
                runtime.store(connection, serverID: server.id, signature: signature)
                // 第一次连（指纹空着）：记下服务器给的指纹，以后每次核对。
                if server.hostFingerprint.isEmpty || !SSHKeys.sameFingerprint(server.hostFingerprint, connection.hostFingerprint) {
                    let fingerprint = connection.hostFingerprint
                    server.hostFingerprint = fingerprint
                    modifySSHServer(server.id) { $0.hostFingerprint = fingerprint }
                }
                server = await prepareSSHServerIfNeeded(server, connection: connection)
                return .ready(connection, server, reused: false)
            } catch let SSHClientError.hostKeyChanged(old, new) where attempt == 0 {
                guard await askSSHHostKeyChange(server: server, old: old, new: new, session: session, toolCall: toolCall) else {
                    return .failed(sshFailure(toolCall, code: "ssh_host_key_rejected", "服务器“\(server.name)”的指纹变了，用户没同意继续，这次没连",
                                              guidance: "告诉用户你没有连这台服务器（指纹变了，可能是服务器重装过，也可能有人冒充）。用户没说可以之前，不要再连它。"))
                }
                expected = new
                server.hostFingerprint = new
                modifySSHServer(server.id) { $0.hostFingerprint = new }
            } catch let error as SSHClientError {
                // 只记真的拿密码、私钥试过又被拒的（服务器不接受这种登录方式的不算）。
                if case .authFailed = error {
                    SSHLoginGuard.shared.noteFailure(ip: info.remoteIP ?? server.connectHost.lowercased(), serverID: server.id)
                }
                return .failed(sshFailure(toolCall, error, server: server))
            } catch {
                return .failed(sshFailure(toolCall, .closed(String(describing: error)), server: server))
            }
        }
        return .failed(sshFailure(toolCall, code: "ssh_host_key_changed", "服务器“\(server.name)”的指纹又变了，这次没连",
                                  guidance: "告诉用户服务器指纹一直在变，没有连。"))
    }

    /// 登录信息的摘要（不存原文）：设置改了摘要就变，复用、"失败了不再试"都按它认。
    nonisolated static func sshSignature(server: SSHServer, secret: String) -> String {
        let text = [server.connectHost.lowercased(), String(server.port), server.username, server.authMethod.rawValue, secret]
            .joined(separator: "\u{1F}")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 服务器指纹变了：问用户一次（开了完全权限也问，防冒充）。继续＝记住新指纹接着干；不继续＝这条命令不跑。
    private func askSSHHostKeyChange(server: SSHServer, old: String, new: String, session: ChatSession, toolCall: ToolCall) async -> Bool {
        let answer = await askUser(PendingToolPermission(
            id: UUID(),
            sessionID: session.id,
            toolCallID: toolCall.id,
            toolName: toolCall.name,
            kind: .sshHostKey,
            title: "服务器“\(server.name)”的指纹变了",
            message: "可能是服务器重装过，也可能有人冒充。",
            question: "服务器指纹变了。可能是服务器重装过，也可能有人冒充，继续吗？",
            detail: "原来：\(old)\n现在：\(new)",
            detailItems: [
                AskDetailItem(title: "服务器", body: server.name),
                AskDetailItem(title: "原来记下的指纹", body: old),
                AskDetailItem(title: "这次服务器给的指纹", body: new)
            ]
        ))
        return answer.allowed
    }

    /// 第一次连上：认系统（用户没自己选的话）、建 hesper/{logs,trash,tmp}。失败不算错，下次再试。
    private func prepareSSHServerIfNeeded(_ server: SSHServer, connection: SSHConnection) async -> SSHServer {
        var server = server
        var changed = false
        if !server.systemChosenByUser, server.system == .unknown {
            for command in [SSHCommands.detectSystem, SSHCommands.detectWindows] where server.system == .unknown {
                guard let result = try? await connection.exec(command) else { continue }
                let text = result.stdout.text().text + "\n" + result.stderr.text().text
                if let system = SSHCommands.system(fromDetectOutput: text) {
                    server.system = system
                    changed = true
                }
            }
        }
        if !server.folderPrepared, server.system != .unknown,
           let result = try? await connection.exec(SSHCommands.prepareFolders(server.system)), result.exitCode == 0 {
            server.folderPrepared = true
            changed = true
        }
        if changed {
            let system = server.system
            let prepared = server.folderPrepared
            modifySSHServer(server.id) {
                if !$0.systemChosenByUser { $0.system = system }
                $0.folderPrepared = prepared
            }
        }
        return server
    }

    // MARK: - ssh_exec

    private func executeSSHExec(_ toolCall: ToolCall, session: ChatSession) async -> ToolResult {
        let object = ((try? JSONSerialization.jsonObject(with: Data(toolCall.argumentsJSON.utf8))) as? [String: Any]) ?? [:]
        let command = (object["command"] as? String) ?? ""
        let name = ((object["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let background = (object["mode"] as? String) == "background"
        guard let server = sshServer(named: object["server"] as? String) else {
            return sshFailure(toolCall, code: "ssh_server_not_found", "没有叫“\((object["server"] as? String) ?? "")”的服务器",
                              guidance: "server 照 load_ssh_skill 结果里的名字写。现在能用的：\(sshServerNames)。")
        }
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return sshFailure(toolCall, code: "invalid_arguments", "command 空着", guidance: "command 写要跑的命令。")
        }
        let displayName = name.isEmpty ? String(command.prefix(20)) : name
        return await withSSHConnection(server, session: session, toolCall: toolCall) { connection, ready in
            if background {
                return try await self.startSSHBackgroundJob(toolCall, command: command, name: displayName, server: ready, connection: connection)
            }
            let result = try await connection.exec(command)
            return self.sshExecPayload(toolCall, result: result, server: ready, name: displayName, detectedSystem: server.system != ready.system)
        }
    }

    /// 拿到连接跑 `body`。复用的连接其实已经断了（会话开不起来＝命令肯定没跑）：丢掉、重连再来一次，不当成错误；
    /// 命令跑到一半断了照实报（可能跑了一半）。
    private func withSSHConnection(
        _ server: SSHServer,
        session: ChatSession,
        toolCall: ToolCall,
        _ body: (SSHConnection, SSHServer) async throws -> ToolResult
    ) async -> ToolResult {
        let runtime = SSHRuntime.shared
        var attempt = 0
        while true {
            attempt += 1
            let connection: SSHConnection
            let ready: SSHServer
            let reused: Bool
            switch await sshConnection(for: server, session: session, toolCall: toolCall) {
            case let .failed(result): return result
            case let .ready(pooled, prepared, wasReused):
                connection = pooled
                ready = prepared
                reused = wasReused
            }
            runtime.markBusy(ready.id, 1)
            do {
                let result = try await body(connection, ready)
                runtime.markBusy(ready.id, -1)
                return result
            } catch SSHClientError.staleConnection(_) where reused && attempt == 1 {
                runtime.markBusy(ready.id, -1)
                runtime.drop(ready.id, connection)
            } catch let error as SSHClientError {
                runtime.markBusy(ready.id, -1)
                runtime.drop(ready.id, connection)
                return sshFailure(toolCall, error, server: ready)
            } catch {
                runtime.markBusy(ready.id, -1)
                runtime.drop(ready.id, connection)
                return sshFailure(toolCall, .closed(String(describing: error)), server: ready)
            }
        }
    }

    /// 等结果那种的结果：输出给开头结尾（标准输出 1 万字、错误输出 4 千字，和 JS 工具一样），截了的话全文进档案。
    private func sshExecPayload(_ toolCall: ToolCall, result: SSHExecResult, server: SSHServer, name: String, detectedSystem: Bool) -> ToolResult {
        let out = result.stdout.text()
        let err = result.stderr.text()
        var payload: [String: Any] = [
            "ok": true,
            "server": server.name,
            "name": name,
            "mode": "wait",
            "exit_code": result.exitCode.map { $0 as Any } ?? NSNull(),
            "seconds": (result.seconds * 10).rounded() / 10,
            "stdout": JSToolExecutor.headAndTail(out.text, limit: Self.sshStdoutLimit),
            "stderr": JSToolExecutor.headAndTail(err.text, limit: Self.sshStderrLimit)
        ]
        if let signal = result.exitSignal { payload["signal"] = signal }
        if let code = result.exitCode, code != 0 {
            payload["note"] = "命令跑完了，但退出码是 \(code)（不是 0），多半出错了：看 stderr。"
        }
        if out.encoding != "utf-8" || err.encoding != "utf-8" {
            payload["encoding"] = "输出按 \(out.encoding != "utf-8" ? out.encoding : err.encoding) 读的，已转成 UTF-8"
        }
        if detectedSystem { payload["system_detected"] = server.system.promptName }
        var cut: [String] = []
        if out.text.count > Self.sshStdoutLimit || result.stdout.truncated {
            cut.append("标准输出共 \(result.stdout.totalBytes) 字节（约 \(out.text.count) 字）")
        }
        if err.text.count > Self.sshStderrLimit || result.stderr.truncated {
            cut.append("错误输出共 \(result.stderr.totalBytes) 字节（约 \(err.text.count) 字）")
        }
        guard !cut.isEmpty else { return sshResult(toolCall, payload) }
        payload["truncation_note"] = cut.joined(separator: "，")
            + "，这里只给了开头和结尾。手机上存了更多（太长的只存开头 2MB 和结尾 512KB），要看先 load_history_skill，再用 retrieve_tool_history 查这次的记录；下次可以加 | tail、| grep 只拿要看的。"
        var archive = payload
        archive["truncation_note"] = nil
        archive["stdout"] = out.text
        archive["stderr"] = err.text
        return sshResult(toolCall, payload, archive: archive)
    }

    /// 放后台：App 包一层交给服务器后台跑，记下编号、进程号、日志位置。
    private func startSSHBackgroundJob(
        _ toolCall: ToolCall,
        command: String,
        name: String,
        server: SSHServer,
        connection: SSHConnection
    ) async throws -> ToolResult {
        guard server.system != .unknown else {
            return sshFailure(toolCall, code: "ssh_system_unknown", "还认不出“\(server.name)”是什么系统，没法放后台",
                              guidance: "先用 mode=wait 跑；或者请用户到 设置 → Agent 模式 → SSH 里给这台服务器选系统。")
        }
        let jobID = SSHCommands.jobID(name: name)
        let result = try await connection.exec(SSHCommands.startBackground(command, jobID: jobID, system: server.system))
        let output = result.stdout.text().text
        let fields = SSHCommands.fields(output)
        guard let pidText = fields["PID"], let pid = Int(pidText), let log = fields["LOG"] else {
            return sshFailure(toolCall, code: "ssh_background_failed", "放后台没成功",
                              guidance: "输出：\(JSToolExecutor.headAndTail(output + "\n" + result.stderr.text().text, limit: Self.sshStderrLimit))。可以改用 mode=wait 跑，或者看看服务器上能不能用 nohup / PowerShell。")
        }
        let job = SSHJobRecord(
            id: jobID, serverID: server.id, name: name, command: String(command.prefix(2_000)), pid: pid,
            logPath: log, exitPath: fields["EXIT"] ?? "", startedAt: Date(), lastState: "running", exitCode: nil
        )
        SSHJobStore.shared.add(job)
        return sshResult(toolCall, [
            "ok": true,
            "server": server.name,
            "name": name,
            "mode": "background",
            "job_id": jobID,
            "pid": pid,
            "log": log,
            "note": "已放到服务器后台跑，手机断了也照跑。用 ssh_jobs（action=status / log / stop，job 填 job_id 或“\(name)”）查进度、看日志、停掉。"
                + (server.system.isWindows ? "Windows 上断开 SSH 以后进程会不会被一起关掉还没实测过，过一会儿用 status 看看还在不在。" : "")
        ])
    }

    // MARK: - ssh_jobs

    private func executeSSHJobs(_ toolCall: ToolCall, session: ChatSession) async -> ToolResult {
        let object = ((try? JSONSerialization.jsonObject(with: Data(toolCall.argumentsJSON.utf8))) as? [String: Any]) ?? [:]
        let action = (object["action"] as? String) ?? "list"
        let serverFilter = (object["server"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let filterServer = serverFilter.flatMap { sshServer(named: $0) }
        if serverFilter != nil, filterServer == nil {
            return sshFailure(toolCall, code: "ssh_server_not_found", "没有叫“\(serverFilter ?? "")”的服务器",
                              guidance: "现在能用的：\(sshServerNames)。")
        }
        let store = SSHJobStore.shared
        if action == "list" {
            let jobs = store.jobs.filter { filterServer == nil || $0.serverID == filterServer?.id }.suffix(30)
            let formatter = ISO8601DateFormatter()
            return sshResult(toolCall, [
                "ok": true,
                "jobs": jobs.reversed().map { job -> [String: Any] in
                    [
                        "job_id": job.id,
                        "name": job.name,
                        "server": settings.sshServers.first { $0.id == job.serverID }?.name ?? "（这台服务器已删掉）",
                        "pid": job.pid,
                        "started_at": formatter.string(from: job.startedAt),
                        "last_state": job.lastState,
                        "exit_code": job.exitCode.map { $0 as Any } ?? NSNull(),
                        "command": String(job.command.prefix(200))
                    ]
                },
                "note": jobs.isEmpty ? "没有放后台的任务。" : "最近的在前，最多列 30 个；last_state 是上次查到的，要最新的用 status。"
            ])
        }
        let key = ((object["job"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, var job = store.find(key, serverID: filterServer?.id) else {
            return sshFailure(toolCall, code: "ssh_job_not_found", key.isEmpty ? "job 空着" : "没找到后台任务“\(key)”",
                              guidance: "先用 action=list 看有哪些，job 填 job_id 或短名字。")
        }
        guard let server = settings.sshServers.first(where: { $0.id == job.serverID }) else {
            return sshFailure(toolCall, code: "ssh_server_not_found", "这个任务所在的服务器已经在设置里删掉了", guidance: "告诉用户。")
        }
        guard ["status", "log", "stop"].contains(action) else {
            return sshFailure(toolCall, code: "invalid_arguments", "action 只能是 list、status、log、stop", guidance: "照工具说明填。")
        }
        return await withSSHConnection(server, session: session, toolCall: toolCall) { connection, ready in
            let command: String
            switch action {
            case "status": command = SSHCommands.jobStatus(job, system: ready.system)
            case "log": command = SSHCommands.jobLog(job, lines: (object["lines"] as? NSNumber)?.intValue ?? 50, system: ready.system)
            default: command = SSHCommands.jobStop(job, system: ready.system)
            }
            let result = try await connection.exec(command)
            let output = result.stdout.text().text
            var payload: [String: Any] = ["ok": true, "job_id": job.id, "name": job.name, "server": ready.name, "action": action]
            switch action {
            case "status":
                let fields = SSHCommands.fields(output)
                job.lastState = fields["STATE"] ?? "unknown"
                job.exitCode = fields["CODE"].flatMap { Int($0) }
                store.update(job)
                payload["state"] = job.lastState == "running" ? "还在跑" : job.lastState == "exited" ? "已经结束" : "查不出来"
                payload["exit_code"] = job.exitCode.map { $0 as Any } ?? NSNull()
                if job.lastState == "exited", job.exitCode == nil {
                    payload["note"] = "进程没了，但没留下退出码：可能是被停掉、被系统杀了，或者服务器重启过。看看 log。"
                }
            case "log":
                let text = output.isEmpty ? result.stderr.text().text : output
                payload["log"] = JSToolExecutor.headAndTail(text, limit: Self.sshStdoutLimit)
                payload["log_file"] = job.logPath
            default:
                job.lastState = "stopped"
                store.update(job)
                payload["result"] = JSToolExecutor.headAndTail((output + "\n" + result.stderr.text().text)
                    .trimmingCharacters(in: .whitespacesAndNewlines), limit: Self.sshStderrLimit)
            }
            return self.sshResult(toolCall, payload)
        }
    }

    // MARK: - 设置页用

    /// 设置里保存了一台服务器：存密码、私钥进钥匙串，地址变了就重新认指纹、系统、杂项文件夹，断开旧连接。
    /// 第 333 条：原来是草稿的，从草稿里拿出来放进服务器列表（地址变没变照草稿存的那份比）。
    func saveSSHServer(_ server: SSHServer, password: String?, privateKey: String?) {
        var server = server
        let index = settings.sshServers.firstIndex { $0.id == server.id }
        if let old = index.map({ settings.sshServers[$0] }) ?? settings.sshServerDrafts.first(where: { $0.id == server.id }) {
            if !server.sameMachine(as: old) {
                if server.hostFingerprint == old.hostFingerprint { server.hostFingerprint = "" }
                if !server.systemChosenByUser { server.system = .unknown }
                server.folderPrepared = false
            }
            if !server.sameMachine(as: old) || server.username != old.username || server.authMethod != old.authMethod {
                SSHLoginGuard.shared.untrust(server.id)
            }
        }
        settings.sshServerDrafts.removeAll { $0.id == server.id }
        if let index {
            settings.sshServers[index] = server
        } else {
            settings.sshServers.append(server)
        }
        if !(password ?? "").isEmpty || !(privateKey ?? "").isEmpty { SSHLoginGuard.shared.untrust(server.id) }
        if let password { SSHKeychain.save(password, .password, for: server.id) }
        if let privateKey { SSHKeychain.save(privateKey, .privateKey, for: server.id) }
        SSHRuntime.shared.forget(server.id)
        persistAppSettings()
    }

    /// 第 333 条：没填完的存成草稿（AI 看不到、用不了）。原来是正式服务器的（比如删了私钥没加新的），从服务器列表拿出来，断开旧连接。
    func saveSSHServerDraft(_ server: SSHServer, password: String?, privateKey: String?) {
        let wasServer = settings.sshServers.contains { $0.id == server.id }
        settings.sshServers.removeAll { $0.id == server.id }
        if let index = settings.sshServerDrafts.firstIndex(where: { $0.id == server.id }) {
            settings.sshServerDrafts[index] = server
        } else {
            settings.sshServerDrafts.append(server)
        }
        if let password { SSHKeychain.save(password, .password, for: server.id) }
        if let privateKey { SSHKeychain.save(privateKey, .privateKey, for: server.id) }
        if wasServer {
            SSHRuntime.shared.forget(server.id)
            SSHLoginGuard.shared.untrust(server.id)
        }
        persistAppSettings()
    }

    func deleteSSHServer(_ id: UUID) {
        settings.sshServers.removeAll { $0.id == id }
        settings.sshServerDrafts.removeAll { $0.id == id }
        SSHKeychain.deleteAll(for: id)
        SSHRuntime.shared.forget(id)
        SSHLoginGuard.shared.untrust(id)
        SSHJobStore.shared.removeAll(serverID: id)
        persistAppSettings()
    }
}
