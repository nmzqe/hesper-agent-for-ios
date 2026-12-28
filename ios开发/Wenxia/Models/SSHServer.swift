import Foundation

/// 第 329 条（2.0，第 82 条 SSH）：设置 → Agent 模式 → SSH 里的一台服务器。
/// 存在设置里的只有名字、地址这些；密码、私钥只存手机钥匙串（`SSHKeychain`），AI 看不到。
struct SSHServer: Codable, Identifiable, Hashable, Sendable {
    enum AuthMethod: String, Codable, CaseIterable, Identifiable, Sendable {
        case password
        case privateKey

        var id: String { rawValue }
        var title: String {
            switch self {
            case .password: return "密码"
            case .privateKey: return "私钥"
            }
        }
    }

    var id: UUID
    /// 给 AI 看、给用户认的名字（AI 调工具按名字选）。
    var name: String
    /// 域名（含 DDNS）、IPv4、IPv6 都行；每次连接重新解析。
    var host: String
    var port: Int
    var username: String
    var authMethod: AuthMethod
    /// 选填：私钥对应的公钥（`ssh-ed25519 AAAA…`），保存时和私钥核对。
    var publicKey: String
    /// 公钥和私钥对不上时用户选了"仍然保存"：不再问。
    var publicKeyMismatchAccepted: Bool
    /// 系统：第一次连上自动认，用户可以改。
    var system: SSHServerSystem
    /// 用户自己选过系统（不再自动认）。
    var systemChosenByUser: Bool
    /// 服务器指纹（`SHA256:…`），选填；空着的话第一次连上自动记下。
    var hostFingerprint: String
    /// 服务器上的杂项文件夹（hesper/logs、trash、tmp）建过了。
    var folderPrepared: Bool

    init(
        id: UUID = UUID(),
        name: String = "",
        host: String = "",
        port: Int = 22,
        username: String = "",
        authMethod: AuthMethod = .password,
        publicKey: String = "",
        publicKeyMismatchAccepted: Bool = false,
        system: SSHServerSystem = .unknown,
        systemChosenByUser: Bool = false,
        hostFingerprint: String = "",
        folderPrepared: Bool = false
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.publicKey = publicKey
        self.publicKeyMismatchAccepted = publicKeyMismatchAccepted
        self.system = system
        self.systemChosenByUser = systemChosenByUser
        self.hostFingerprint = hostFingerprint
        self.folderPrepared = folderPrepared
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, host, port, username, authMethod, publicKey, publicKeyMismatchAccepted
        case system, systemChosenByUser, hostFingerprint, folderPrepared
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        host = try container.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? 22
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        authMethod = (try? container.decodeIfPresent(AuthMethod.self, forKey: .authMethod)) ?? .password
        publicKey = try container.decodeIfPresent(String.self, forKey: .publicKey) ?? ""
        publicKeyMismatchAccepted = try container.decodeIfPresent(Bool.self, forKey: .publicKeyMismatchAccepted) ?? false
        system = (try? container.decodeIfPresent(SSHServerSystem.self, forKey: .system)) ?? .unknown
        systemChosenByUser = try container.decodeIfPresent(Bool.self, forKey: .systemChosenByUser) ?? false
        hostFingerprint = try container.decodeIfPresent(String.self, forKey: .hostFingerprint) ?? ""
        folderPrepared = try container.decodeIfPresent(Bool.self, forKey: .folderPrepared) ?? false
    }

    /// 去掉 IPv6 外面的方括号、前后空白。
    var connectHost: String {
        var text = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("["), text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
        return text
    }

    /// 名字、地址、用户名都填了才能用。
    var isComplete: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !connectHost.isEmpty
            && !username.trimmingCharacters(in: .whitespaces).isEmpty
            && (1...65_535).contains(port)
    }

    /// 地址、端口、用户名变了：系统、指纹、杂项文件夹要重新认（换了一台机器）。
    func sameMachine(as other: SSHServer) -> Bool {
        connectHost.lowercased() == other.connectHost.lowercased() && port == other.port
    }
}

enum SSHServerSystem: String, Codable, CaseIterable, Identifiable, Sendable {
    case unknown
    case linux
    case macOS
    case windows
    case unix

    var id: String { rawValue }

    var title: String {
        switch self {
        case .unknown: return "自动认"
        case .linux: return "Linux"
        case .macOS: return "macOS"
        case .windows: return "Windows"
        case .unix: return "其他 Unix"
        }
    }

    /// 给 AI 看的写法。
    var promptName: String {
        switch self {
        case .unknown: return "还不知道（第一次连上自动认）"
        case .linux: return "Linux"
        case .macOS: return "macOS"
        case .windows: return "Windows（命令默认在 cmd 里跑）"
        case .unix: return "Unix（非 Linux / macOS，比如 FreeBSD）"
        }
    }

    var isWindows: Bool { self == .windows }
}

/// 放后台跑的命令（`ssh_exec` 选 background）：App 记下名字、进程号、日志位置，换个回答、过几天也能用 `ssh_jobs` 查。
struct SSHJobRecord: Codable, Identifiable, Hashable, Sendable {
    /// 英文数字的编号（日志文件名用它），比如 `build-20261214-013000`。
    var id: String
    var serverID: UUID
    /// AI 给命令起的短名字（比如"装依赖"）。
    var name: String
    /// 命令开头（最多 2000 字），给 AI 认。
    var command: String
    var pid: Int
    var logPath: String
    var exitPath: String
    var startedAt: Date
    /// 最后一次查到的状态：running / exited / unknown。
    var lastState: String
    var exitCode: Int?
}
