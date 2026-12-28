
// MARK: - 第 329 条（SSH）回归测试用：本机 127.0.0.1 上的假 SSH 服务器
// 只在回归副本里：prepare-streaming-regressions.mjs 把这段接到 Wenxia/Services/SSHClient.swift 后面（那里已经 import 了 NIO），
// 测试用的私钥由 prepare 脚本当场用 ssh-keygen 生成、塞进 sshTestKeyFixturesBase64，不进代码库。

/// 假服务器：只认用户名 tester；密码对、或者用登记过的公钥就放行。命令按下面 `respond` 回固定内容，跑过的命令都记下来。
final class SSHFakeServer: @unchecked Sendable {
    let hostKey: NIOSSHPrivateKey
    let port: Int
    private let channel: Channel
    private let lock = NSLock()
    private var commands: [String] = []
    private var authAttempts = 0
    private var freezeNext = false

    var hostFingerprint: String { SSHKeys.fingerprint(of: hostKey.publicKey) }
    var ranCommands: [String] { lock.lock(); defer { lock.unlock() }; return commands }
    var authCount: Int { lock.lock(); defer { lock.unlock() }; return authAttempts }

    private init(hostKey: NIOSSHPrivateKey, channel: Channel) {
        self.hostKey = hostKey
        self.channel = channel
        self.port = channel.localAddress?.port ?? 0
    }

    fileprivate func record(command: String) { lock.lock(); commands.append(command); lock.unlock() }
    fileprivate func recordAuth() { lock.lock(); authAttempts += 1; lock.unlock() }

    /// 下一个会话 12 秒都不开（像连接已经死了）：手机那边 10 秒开不出来，应该丢掉这条连接重连。
    func freezeNextChannel() { lock.lock(); freezeNext = true; lock.unlock() }
    fileprivate func takeFreeze() -> Bool { lock.lock(); defer { lock.unlock() }; let value = freezeNext; freezeNext = false; return value }

    static func start(password: String, authorizedKey: NIOSSHPublicKey? = nil, hostKey: NIOSSHPrivateKey = NIOSSHPrivateKey(ed25519Key: .init())) async throws -> SSHFakeServer {
        let holder = SSHFakeServerHolder()
        let auth = SSHFakeAuth(password: password, key: authorizedKey, holder: holder)
        let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(NIOSSHHandler(
                        role: .server(.init(hostKeys: [hostKey], userAuthDelegate: auth)),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: { child, type in
                            guard case .session = type else { return child.eventLoop.makeFailedFuture(ChannelError.operationUnsupported) }
                            if holder.server?.takeFreeze() == true {
                                let stall = child.eventLoop.makePromise(of: Void.self)
                                child.eventLoop.scheduleTask(in: .seconds(12)) { stall.fail(ChannelError.ioOnClosedChannel) }
                                return stall.futureResult
                            }
                            return child.eventLoop.makeCompletedFuture {
                                try child.pipeline.syncOperations.addHandler(SSHFakeExecHandler(holder: holder))
                            }
                        }
                    ))
                }
            }
        let channel = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
        let server = SSHFakeServer(hostKey: hostKey, channel: channel)
        holder.server = server
        return server
    }

    func close() {
        channel.close(promise: nil)
    }

    /// 命令 → (标准输出, 错误输出, 退出码)。
    static func respond(_ command: String) -> ([UInt8], [UInt8], Int) {
        if command == SSHCommands.detectSystem { return (Array("Linux\n".utf8), [], 0) }
        if command.contains("nohup") {
            return (Array("PID=4242\nLOG=/home/tester/hesper/logs/x.log\nEXIT=/home/tester/hesper/logs/x.exit\n".utf8), [], 0)
        }
        if command.contains("kill -0 4242"), command.contains("STATE=") { return (Array("STATE=exited\nCODE=0\n".utf8), [], 0) }
        if command.contains("tail -n") { return (Array("log-line-fake-ssh\n".utf8), [], 0) }
        if command.hasPrefix("sh -c") && command.contains("mkdir -p") { return (Array("/home/tester/hesper\n".utf8), [], 0) }
        switch command {
        case "echo hi": return (Array("fake-ssh-output-7731\n".utf8), [], 0)
        case "fail3": return (Array("partial\n".utf8), Array("boom\n".utf8), 3)
        // "中文" 的 GBK 字节：Windows 中文版 cmd 默认这样输出。
        case "gbk": return ([0xD6, 0xD0, 0xCE, 0xC4, 0x0A], [], 0)
        case "big": return (Array((String(repeating: "a", count: 20_000) + "END-OF-BIG\n").utf8), [], 0)
        default: return (Array("ran\n".utf8), [], 0)
        }
    }
}

private final class SSHFakeServerHolder: @unchecked Sendable {
    weak var server: SSHFakeServer?
}

private final class SSHFakeAuth: NIOSSHServerUserAuthenticationDelegate, @unchecked Sendable {
    let password: String
    let key: NIOSSHPublicKey?
    let holder: SSHFakeServerHolder

    init(password: String, key: NIOSSHPublicKey?, holder: SSHFakeServerHolder) {
        self.password = password
        self.key = key
        self.holder = holder
    }

    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods {
        key == nil ? .password : [.password, .publicKey]
    }

    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        holder.server?.recordAuth()
        guard request.username == "tester" else { responsePromise.succeed(.failure); return }
        switch request.request {
        case let .password(given): responsePromise.succeed(given.password == password ? .success : .failure)
        case let .publicKey(given): responsePromise.succeed(key != nil && given.publicKey == key ? .success : .failure)
        default: responsePromise.succeed(.failure)
        }
    }
}

private final class SSHFakeExecHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    typealias OutboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData
    let holder: SSHFakeServerHolder

    init(holder: SSHFakeServerHolder) { self.holder = holder }

    func handlerAdded(context: ChannelHandlerContext) {
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { _ in }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {}

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        guard let exec = event as? SSHChannelRequestEvent.ExecRequest else {
            if case ChannelEvent.inputClosed = event { return }
            context.fireUserInboundEventTriggered(event)
            return
        }
        holder.server?.record(command: exec.command)
        if exec.wantReply { context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil) }
        let (out, err, code) = SSHFakeServer.respond(exec.command)
        if !out.isEmpty {
            context.write(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(context.channel.allocator.buffer(bytes: out)))), promise: nil)
        }
        if !err.isEmpty {
            context.write(wrapOutboundOut(SSHChannelData(type: .stdErr, data: .byteBuffer(context.channel.allocator.buffer(bytes: err)))), promise: nil)
        }
        context.flush()
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExitStatus(exitStatus: code), promise: nil)
        context.close(promise: nil)
    }
}

/// 测试文件（接在 MessageBubble.swift 后面）没 import NIOSSH，要写类型名时用这个。
typealias SSHTestPrivateKey = NIOSSHPrivateKey

/// prepare 脚本生成的测试私钥：名字 → 原文（ed / ed.pub / ed.fp / ec / ec.pub / ecpem / ecp8 / ec384 / ec384.pub / enc / rsa）。
var sshTestKeyFixtures: [String: String] {
    guard let data = Data(base64Encoded: sshTestKeyFixturesBase64),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return [:] }
    return object
}
