import CryptoKit
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

/// 第 329 条（2.0，第 82 条 SSH）：连服务器、登录、跑一条命令。用苹果的 swift-nio-ssh（Apache-2.0）。
/// 只往外连：不开端口，不做端口转发、代理转发、X11；服务器要开的通道一律拒绝。
/// 这一层不碰界面、不碰设置：指纹对不上、登录失败都抛出来，由 `ChatStore+SSH` 决定问不问用户、怎么告诉 AI。

// MARK: - 错误

enum SSHClientError: Error, Sendable {
    /// 连不上（解析不了地址、拒绝连接、网络不通）。
    case connectFailed(String)
    /// 服务器只有这个库不支持的主机密钥（比如只有 RSA）或加密方式（老服务器常见）。
    case unsupportedServer
    /// 复用的连接其实已经断了：会话没开起来，命令没跑（调用方悄悄重连再来一次）。
    case staleConnection(String)
    /// App 暂停所有新登录（某个 IP 短时间登录失败太多次，见 `SSHLoginGuard`）。
    case loginBanned(until: Date)
    /// 连接或登录超时。
    case timeout
    /// 用户名、密码或私钥不对。
    case authFailed
    /// 服务器不接受这种登录方式（只开了密钥却填了密码这种）。
    case authMethodUnavailable(String)
    /// 服务器指纹和记下的不一样。
    case hostKeyChanged(expected: String, actual: String)
    /// 连接中途断了。
    case closed(String)
    /// 服务器不让跑命令（exec 被拒）。
    case execRejected
    case cancelled

    /// 给 AI 和用户看的一句话（不含密码、私钥）。
    var message: String {
        switch self {
        case let .connectFailed(detail): return "连不上服务器：\(detail)"
        case .timeout: return "连接服务器超时（30 秒没连上或没登录上）"
        case .authFailed: return "登录失败：用户名、密码或私钥不对"
        case let .authMethodUnavailable(detail): return "登录失败：\(detail)"
        case .hostKeyChanged: return "服务器指纹和记下的不一样"
        case let .closed(detail): return "连接断了：\(detail)"
        case let .staleConnection(detail): return "连接已经断了，命令没跑：\(detail)"
        case let .loginBanned(until): return "有服务器 IP 短时间内登录失败太多次，App 暂停所有新登录，还要等\(SSHLoginGuard.remainingText(until: until))"
        case .unsupportedServer: return "这台服务器的主机密钥或加密方式 App 不支持（App 只支持 ed25519 / ECDSA 主机密钥和 AES-GCM 加密，很老的服务器、路由器、NAS 常见）"
        case .execRejected: return "服务器不让运行命令"
        case .cancelled: return "已停止"
        }
    }

    var code: String {
        switch self {
        case .connectFailed: return "ssh_connect_failed"
        case .timeout: return "ssh_timeout"
        case .authFailed: return "ssh_auth_failed"
        case .authMethodUnavailable: return "ssh_auth_method_unavailable"
        case .hostKeyChanged: return "ssh_host_key_changed"
        case .closed: return "ssh_connection_closed"
        case .unsupportedServer: return "ssh_server_unsupported"
        case .staleConnection: return "ssh_connection_closed"
        case .loginBanned: return "ssh_login_banned"
        case .execRejected: return "ssh_exec_rejected"
        case .cancelled: return "cancelled"
        }
    }
}

// MARK: - 私钥、公钥、指纹

enum SSHKeyError: Error, Equatable, Sendable {
    case empty
    case rsa
    case encrypted
    case unsupported(String)
    case publicKeyGiven
    case invalid

    var message: String {
        switch self {
        case .empty: return "没填私钥"
        case .rsa: return "不支持 RSA 私钥，请换 ed25519 或 ECDSA 的私钥"
        case .encrypted: return "不支持带口令的私钥，请先去掉口令"
        case let .unsupported(type): return "不支持这种私钥（\(type)），请换 ed25519 或 ECDSA 的私钥"
        case .publicKeyGiven: return "填的是公钥（ssh- 开头的那一行），这里要填私钥"
        case .invalid: return "私钥格式不对，读不出来"
        }
    }

    /// catch 里拿到的是 any Error：是这种错就给它的话，不是就说读不出来。
    static func describe(_ error: Error) -> String {
        (error as? SSHKeyError)?.message ?? SSHKeyError.invalid.message
    }
}

enum SSHKeys {
    /// 第 333 条（12-15）：手动输入的框是单行的（输入时显示圆点），粘进去的私钥换行会变成空格或者没了。
    /// 认出 BEGIN / END 两行，中间去掉空白、每 64 个字一行重新拼好；带 `Proc-Type:` 这类头的（带口令的老 PEM）原样留着，后面认出"带口令"。
    static func normalizedPrivateKeyText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let begin = trimmed.range(of: "-----BEGIN [A-Z0-9 ]+-----", options: .regularExpression),
              let end = trimmed.range(of: "-----END [A-Z0-9 ]+-----", options: .regularExpression,
                                      range: begin.upperBound..<trimmed.endIndex) else { return trimmed }
        let middle = trimmed[begin.upperBound..<end.lowerBound]
        guard !middle.contains(":") else { return trimmed }
        let body = Array(middle.filter { !$0.isWhitespace })
        guard !body.isEmpty else { return trimmed }
        var lines = [String(trimmed[begin])]
        var start = 0
        while start < body.count {
            lines.append(String(body[start..<min(start + 64, body.count)]))
            start += 64
        }
        lines.append(String(trimmed[end]))
        return lines.joined(separator: "\n")
    }

    /// 读私钥：OpenSSH 格式（BEGIN OPENSSH PRIVATE KEY）的 ed25519、ECDSA；PEM（SEC1）/ PKCS#8 的 ECDSA、PKCS#8 的 ed25519。
    /// 不支持 RSA、带口令的。
    static func parsePrivateKey(_ text: String) throws(SSHKeyError) -> NIOSSHPrivateKey {
        let trimmed = normalizedPrivateKeyText(text)
        guard !trimmed.isEmpty else { throw .empty }
        if trimmed.contains("BEGIN RSA PRIVATE KEY") { throw .rsa }
        if trimmed.contains("BEGIN ENCRYPTED PRIVATE KEY") || trimmed.contains("Proc-Type: 4,ENCRYPTED") { throw .encrypted }
        if trimmed.contains("BEGIN OPENSSH PRIVATE KEY") {
            guard let data = pemBody(trimmed, label: "OPENSSH PRIVATE KEY") else { throw .invalid }
            return try parseOpenSSHKey(data)
        }
        if trimmed.contains("BEGIN EC PRIVATE KEY") || trimmed.contains("BEGIN PRIVATE KEY") {
            if let key = try? P256.Signing.PrivateKey(pemRepresentation: trimmed) { return NIOSSHPrivateKey(p256Key: key) }
            if let key = try? P384.Signing.PrivateKey(pemRepresentation: trimmed) { return NIOSSHPrivateKey(p384Key: key) }
            if let key = try? P521.Signing.PrivateKey(pemRepresentation: trimmed) { return NIOSSHPrivateKey(p521Key: key) }
            // macOS 自带 ssh-keygen 导出的 EC PRIVATE KEY 把曲线参数展开写（不是曲线名），CryptoKit 不认：自己取私钥数。
            if trimmed.contains("BEGIN EC PRIVATE KEY"), let der = pemBody(trimmed, label: "EC PRIVATE KEY"),
               let key = sec1PrivateKey([UInt8](der)) {
                return key
            }
            // PKCS#8 的 ed25519：固定 48 字节，前 16 字节是固定头，后 32 字节是种子。
            if trimmed.contains("BEGIN PRIVATE KEY"), let der = pemBody(trimmed, label: "PRIVATE KEY") {
                let prefix: [UInt8] = [0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20]
                let bytes = [UInt8](der)
                if bytes.count == 48, Array(bytes.prefix(16)) == prefix,
                   let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: bytes.suffix(32)) {
                    return NIOSSHPrivateKey(ed25519Key: key)
                }
                // PKCS#8 里包的 EC 私钥（曲线参数展开写的那种）：PrivateKeyInfo 的第三项就是 SEC1。
                var info = DERReader(bytes)
                if let sequence = info.read(tag: 0x30) {
                    var fields = DERReader(sequence)
                    if fields.read(tag: 0x02) == [0], fields.read(tag: 0x30) != nil, let inner = fields.read(tag: 0x04),
                       let key = sec1PrivateKey(inner) {
                        return key
                    }
                }
                // RSA 的 PKCS#8 里有 rsaEncryption 这个 OID（1.2.840.113549.1.1.1）。
                if bytes.count > 20, contains(bytes, [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01]) { throw .rsa }
            }
            throw .invalid
        }
        if trimmed.hasPrefix("ssh-") || trimmed.hasPrefix("ecdsa-") { throw .publicKeyGiven }
        throw .invalid
    }

    /// SEC1 的 ECPrivateKey：SEQUENCE { 1, 私钥数, [0] 曲线参数, [1] 公钥 }。按私钥数的长度认曲线（32 / 48 / 66 字节），
    /// 带着公钥的话再核对一遍（曲线认错了对不上）。
    private static func sec1PrivateKey(_ der: [UInt8]) -> NIOSSHPrivateKey? {
        var outer = DERReader(der)
        guard let sequence = outer.read(tag: 0x30) else { return nil }
        var fields = DERReader(sequence)
        guard fields.read(tag: 0x02) == [1], let scalar = fields.read(tag: 0x04) else { return nil }
        var publicPoint: [UInt8]?
        while let field = fields.next() {
            guard field.tag == 0xA1 else { continue }
            var inner = DERReader(field.value)
            if let bits = inner.read(tag: 0x03), bits.first == 0 { publicPoint = Array(bits.dropFirst()) }
        }
        func matches(_ x963: Data) -> Bool { publicPoint.map { $0 == [UInt8](x963) } ?? true }
        switch scalar.count {
        case 32:
            if let key = try? P256.Signing.PrivateKey(rawRepresentation: scalar), matches(key.publicKey.x963Representation) {
                return NIOSSHPrivateKey(p256Key: key)
            }
        case 48:
            if let key = try? P384.Signing.PrivateKey(rawRepresentation: scalar), matches(key.publicKey.x963Representation) {
                return NIOSSHPrivateKey(p384Key: key)
            }
        case 66:
            if let key = try? P521.Signing.PrivateKey(rawRepresentation: scalar), matches(key.publicKey.x963Representation) {
                return NIOSSHPrivateKey(p521Key: key)
            }
        default:
            break
        }
        return nil
    }

    private static func contains(_ bytes: [UInt8], _ needle: [UInt8]) -> Bool {
        guard bytes.count >= needle.count else { return false }
        for start in 0...(bytes.count - needle.count) where bytes[start] == needle[0] {
            if Array(bytes[start..<(start + needle.count)]) == needle { return true }
        }
        return false
    }

    /// PEM 里 BEGIN 和 END 中间的 base64（去掉 `Key: value` 这种头）。
    static func pemBody(_ text: String, label: String) -> Data? {
        guard let begin = text.range(of: "-----BEGIN \(label)-----"),
              let end = text.range(of: "-----END \(label)-----", range: begin.upperBound..<text.endIndex) else { return nil }
        let body = text[begin.upperBound..<end.lowerBound]
            .split(whereSeparator: \.isNewline)
            .filter { !$0.contains(":") }
            .joined()
            .filter { !$0.isWhitespace }
        return Data(base64Encoded: String(body))
    }

    /// OpenSSH 私钥（openssh-key-v1）：只认没加密的、一把钥匙的。
    private static func parseOpenSSHKey(_ data: Data) throws(SSHKeyError) -> NIOSSHPrivateKey {
        try readOpenSSHKey(data).key
    }

    /// 第 333 条（12-15 用户测"改一两个字母照样能连"）：OpenSSH 私钥文件里除了私钥本身，还存着两份公钥（外面一份、里面一份；
    /// ed25519 的 64 字节里后一半也是公钥）。登录只用私钥本身，公钥那几份改了照样能登；这里顺带核对它们和私钥算出来的公钥对不对得上，
    /// 对不上的设置页弹窗提醒（不拦，用户："就提示他就行 可以存 出错不管"）。
    static func privateKeyLooksAltered(_ text: String) -> Bool {
        let trimmed = normalizedPrivateKeyText(text)
        guard trimmed.contains("BEGIN OPENSSH PRIVATE KEY"), let data = pemBody(trimmed, label: "OPENSSH PRIVATE KEY"),
              let read = try? readOpenSSHKey(data) else { return false }
        return !read.consistent
    }

    private static func readOpenSSHKey(_ data: Data) throws(SSHKeyError) -> (key: NIOSSHPrivateKey, consistent: Bool) {
        var reader = SSHWireReader(Array(data))
        let magic = Array("openssh-key-v1".utf8) + [0]
        guard reader.readBytes(magic.count) == magic,
              let cipher = reader.readString(), let kdf = reader.readString(), reader.readBlob() != nil,
              let count = reader.readUInt32(), count == 1, let outerPublic = reader.readBlob(),
              let privateBlob = reader.readBlob() else { throw .invalid }
        guard String(decoding: cipher, as: UTF8.self) == "none", String(decoding: kdf, as: UTF8.self) == "none" else { throw .encrypted }
        var section = SSHWireReader(privateBlob)
        guard let check1 = section.readUInt32(), let check2 = section.readUInt32(), check1 == check2,
              let typeBytes = section.readString() else { throw .invalid }
        let type = String(decoding: typeBytes, as: UTF8.self)
        /// 外面那份公钥（线上格式）和私钥算出来的一样不一样。
        func outerMatches(_ key: NIOSSHPrivateKey) -> Bool {
            let line = String(openSSHPublicKey: key.publicKey)
            let base64 = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            return Data(base64Encoded: base64).map { [UInt8]($0) == Array(outerPublic) } ?? false
        }
        switch type {
        case "ssh-ed25519":
            guard let innerPublic = section.readBlob(), let secret = section.readBlob(), secret.count == 64,
                  let signing = try? Curve25519.Signing.PrivateKey(rawRepresentation: secret.prefix(32)) else { throw .invalid }
            let key = NIOSSHPrivateKey(ed25519Key: signing)
            let derived = [UInt8](signing.publicKey.rawRepresentation)
            return (key, outerMatches(key) && Array(innerPublic) == derived && Array(secret.suffix(32)) == derived)
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            guard section.readString() != nil, let innerPoint = section.readBlob(), let scalar = section.readBlob() else { throw .invalid }
            let size = type.hasSuffix("256") ? 32 : type.hasSuffix("384") ? 48 : 66
            var bytes = Array(scalar.drop { $0 == 0 })
            guard bytes.count <= size else { throw .invalid }
            bytes = [UInt8](repeating: 0, count: size - bytes.count) + bytes
            let key: NIOSSHPrivateKey
            let point: Data
            do {
                switch size {
                case 32:
                    let signing = try P256.Signing.PrivateKey(rawRepresentation: bytes)
                    key = NIOSSHPrivateKey(p256Key: signing)
                    point = signing.publicKey.x963Representation
                case 48:
                    let signing = try P384.Signing.PrivateKey(rawRepresentation: bytes)
                    key = NIOSSHPrivateKey(p384Key: signing)
                    point = signing.publicKey.x963Representation
                default:
                    let signing = try P521.Signing.PrivateKey(rawRepresentation: bytes)
                    key = NIOSSHPrivateKey(p521Key: signing)
                    point = signing.publicKey.x963Representation
                }
            } catch {
                throw .invalid
            }
            return (key, outerMatches(key) && Array(innerPoint) == [UInt8](point))
        case "ssh-rsa":
            throw .rsa
        default:
            throw .unsupported(type)
        }
    }

    /// 用户填的公钥（`ssh-ed25519 AAAA… 注释`）；读不出来返回 nil。
    static func parsePublicKey(_ text: String) -> NIOSSHPublicKey? {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard !line.isEmpty else { return nil }
        return try? NIOSSHPublicKey(openSSHPublicKey: line)
    }

    /// 私钥对应的公钥，`ssh-ed25519 AAAA…` 这样一行。
    static func publicKeyLine(of key: NIOSSHPrivateKey) -> String {
        String(openSSHPublicKey: key.publicKey)
    }

    /// 私钥原文对应的公钥那一行；读不出来返回 nil（设置页用）。
    static func publicKeyLine(ofPrivateKeyText text: String) -> String? {
        guard let key = try? parsePrivateKey(text) else { return nil }
        return publicKeyLine(of: key)
    }

    /// 用户填的公钥整理成 `类型 base64` 一行（去掉注释）；读不出来返回 nil。
    static func normalizedPublicKeyLine(_ text: String) -> String? {
        parsePublicKey(text).map { String(openSSHPublicKey: $0) }
    }

    /// 和 `ssh-keygen -l` 一样的写法：`SHA256:` 加上公钥的 SHA-256（base64，去掉末尾的 =）。
    static func fingerprint(of key: NIOSSHPublicKey) -> String {
        let line = String(openSSHPublicKey: key)
        let base64 = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let wire = Data(base64Encoded: base64) ?? Data(line.utf8)
        let digest = Data(SHA256.hash(data: wire)).base64EncodedString()
        return "SHA256:" + digest.trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }

    /// 两个指纹是不是同一个：`SHA256:` 前缀、末尾的 = 、前后空白都不算。
    static func sameFingerprint(_ lhs: String, _ rhs: String) -> Bool {
        normalizedFingerprint(lhs) == normalizedFingerprint(rhs)
    }

    static func normalizedFingerprint(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("sha256:") { value = String(value.dropFirst(7)) }
        return value.trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }
}

/// SSH 线上格式的读法（uint32 长度 + 内容）。
/// 很小的 DER 读法（只读私钥用得到的：标签、长度、内容）。
struct DERReader {
    private let bytes: [UInt8]
    private var index = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func next() -> (tag: UInt8, value: [UInt8])? {
        guard index + 2 <= bytes.count else { return nil }
        let tag = bytes[index]
        var length = Int(bytes[index + 1])
        index += 2
        if length & 0x80 != 0 {
            let count = length & 0x7f
            guard (1...3).contains(count), index + count <= bytes.count else { return nil }
            length = bytes[index..<(index + count)].reduce(0) { $0 << 8 | Int($1) }
            index += count
        }
        guard index + length <= bytes.count else { return nil }
        defer { index += length }
        return (tag, Array(bytes[index..<(index + length)]))
    }

    mutating func read(tag: UInt8) -> [UInt8]? {
        guard let field = next(), field.tag == tag else { return nil }
        return field.value
    }
}

struct SSHWireReader {
    private let bytes: [UInt8]
    private var offset = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func readBytes(_ count: Int) -> [UInt8]? {
        guard count >= 0, offset + count <= bytes.count else { return nil }
        defer { offset += count }
        return Array(bytes[offset..<(offset + count)])
    }

    mutating func readUInt32() -> UInt32? {
        guard let raw = readBytes(4) else { return nil }
        return raw.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    mutating func readBlob() -> [UInt8]? {
        guard let length = readUInt32(), length <= 1_000_000 else { return nil }
        return readBytes(Int(length))
    }

    mutating func readString() -> [UInt8]? { readBlob() }
}

// MARK: - 输出文字

enum SSHText {
    /// 先按 UTF-8 读，读不通（中文 Windows 多半是 GBK）改按 GB18030（包含 GBK），再不行按 UTF-8 能读多少读多少。
    static func decode(_ bytes: [UInt8]) -> (text: String, encoding: String) {
        if bytes.isEmpty { return ("", "utf-8") }
        if let text = String(bytes: bytes, encoding: .utf8) { return (text, "utf-8") }
        // 截过的输出可能从半个字开始或结束：去掉头尾最多 3 个字节再试一次 UTF-8。
        for head in 0...3 {
            for tail in 0...3 where head + tail < bytes.count {
                if head == 0 && tail == 0 { continue }
                if let text = String(bytes: bytes[head..<(bytes.count - tail)], encoding: .utf8) { return (text, "utf-8") }
            }
        }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let text = String(bytes: bytes, encoding: gb18030) { return (text, "gbk") }
        return (String(decoding: bytes, as: UTF8.self), "utf-8（有读不出的字节）")
    }
}

// MARK: - 命令包装

/// App 自己在服务器上跑的命令（认系统、建杂项文件夹、放后台、查后台任务）。AI 写的命令原样跑，不在这里。
enum SSHCommands {
    /// 包进 sh 的单引号里（用户的登录 shell 可能是 zsh、fish，统一交给 sh）。
    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 认系统：Linux、macOS、其他 Unix 回 uname；Windows 的 cmd 没有 uname，会接着跑 ver。
    static let detectSystem = "uname -s 2>/dev/null || ver"
    /// PowerShell 当默认 shell 的 Windows 上，上面那条可能整条报错：再问一次 Windows 的版本。
    static let detectWindows = "cmd /c ver"

    static func system(fromDetectOutput output: String) -> SSHServerSystem? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if lower.contains("microsoft windows") || lower.contains("windows [") { return .windows }
        if lower.hasPrefix("linux") || lower.contains("\nlinux") { return .linux }
        if lower.hasPrefix("darwin") || lower.contains("\ndarwin") { return .macOS }
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let unixNames = ["freebsd", "openbsd", "netbsd", "dragonfly", "sunos", "aix", "hp-ux", "cygwin", "mingw", "msys", "haiku", "minix", "qnx"]
        if unixNames.contains(where: { first.lowercased().hasPrefix($0) }) { return .unix }
        return nil
    }

    /// 服务器上的杂项文件夹 hesper/{logs,trash,tmp}。
    static func prepareFolders(_ system: SSHServerSystem) -> String {
        if system.isWindows {
            return powerShell("""
                $root = Join-Path $env:USERPROFILE 'hesper'
                foreach ($d in 'logs','trash','tmp') { New-Item -ItemType Directory -Force -Path (Join-Path $root $d) | Out-Null }
                Write-Output $root
                """)
        }
        return "sh -c " + shellQuote("mkdir -p \"$HOME/hesper/logs\" \"$HOME/hesper/trash\" \"$HOME/hesper/tmp\" && echo \"$HOME/hesper\"")
    }

    /// 后台任务的编号：英文数字（日志文件名用），名字里的中文去掉，加上时间。
    static func jobID(name: String, date: Date = Date()) -> String {
        let ascii = name.lowercased().unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" }
        let base = String(ascii).split(separator: "-").joined(separator: "-").prefix(24)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let suffix = String(UUID().uuidString.prefix(4)).lowercased()
        return (base.isEmpty ? "job" : String(base)) + "-" + formatter.string(from: date) + "-" + suffix
    }

    /// 放后台跑：输出写进 hesper/logs/<编号>.log，跑完把退出码写进 <编号>.exit；回 PID=、LOG=、EXIT= 三行。
    /// Linux 有 setsid 就单开一个进程组（停的时候连子进程一起停）；macOS 没有 setsid，停的时候按父子关系停。
    static func startBackground(_ command: String, jobID: String, system: SSHServerSystem) -> String {
        if system.isWindows {
            let encoded = Data(command.utf8).base64EncodedString()
            // 用 WMI 起进程（不挂在这次 SSH 会话下面），断开以后更可能接着跑（没实测，推测）；WMI 不行再用 Start-Process。
            return powerShell("""
                $root = Join-Path $env:USERPROFILE 'hesper'
                foreach ($d in 'logs','trash','tmp') { New-Item -ItemType Directory -Force -Path (Join-Path $root $d) | Out-Null }
                $cmdText = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('\(encoded)'))
                $bat = Join-Path $root 'tmp\\\(jobID).cmd'
                $log = Join-Path $root 'logs\\\(jobID).log'
                $exit = Join-Path $root 'logs\\\(jobID).exit'
                $body = "@echo off`r`n" + $cmdText + "`r`necho %ERRORLEVEL%> `"" + $exit + "`"`r`n"
                [IO.File]::WriteAllText($bat, $body, [Text.Encoding]::Default)
                $line = $env:ComSpec + ' /c ""' + $bat + '" > "' + $log + '" 2>&1"'
                $procId = $null
                try {
                    $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $line; CurrentDirectory = $env:USERPROFILE }
                    if ($r.ReturnValue -eq 0) { $procId = $r.ProcessId }
                } catch {}
                if (-not $procId) {
                    $p = Start-Process -FilePath $env:ComSpec -ArgumentList ('/c ""' + $bat + '" > "' + $log + '" 2>&1"') -WindowStyle Hidden -PassThru
                    $procId = $p.Id
                }
                Write-Output ("PID=" + $procId)
                Write-Output ("LOG=" + $log)
                Write-Output ("EXIT=" + $exit)
                """)
        }
        let inner = command + "\nprintf '%s\\n' \"$?\" > \"$HOME/hesper/logs/\(jobID).exit\""
        let script = """
            mkdir -p "$HOME/hesper/logs" "$HOME/hesper/trash" "$HOME/hesper/tmp" || exit 1
            cd "$HOME" || exit 1
            log="$HOME/hesper/logs/\(jobID).log"
            if command -v setsid >/dev/null 2>&1; then
              nohup setsid sh -c \(shellQuote(inner)) > "$log" 2>&1 < /dev/null &
            else
              nohup sh -c \(shellQuote(inner)) > "$log" 2>&1 < /dev/null &
            fi
            echo "PID=$!"
            echo "LOG=$log"
            echo "EXIT=$HOME/hesper/logs/\(jobID).exit"
            """
        return "sh -c " + shellQuote(script)
    }

    /// 后台任务还在不在跑、退出码：回 STATE=running/exited 和（跑完了）CODE=数字。
    static func jobStatus(_ job: SSHJobRecord, system: SSHServerSystem) -> String {
        if system.isWindows {
            return powerShell("""
                if (Get-Process -Id \(job.pid) -ErrorAction SilentlyContinue) { Write-Output 'STATE=running' } else { Write-Output 'STATE=exited' }
                $exit = '\(psQuote(job.exitPath))'
                if (Test-Path -LiteralPath $exit) { Write-Output ('CODE=' + (Get-Content -LiteralPath $exit -Raw).Trim()) }
                """)
        }
        let script = """
            if kill -0 \(job.pid) 2>/dev/null; then echo STATE=running; else echo STATE=exited; fi
            if [ -f \(shellQuote(job.exitPath)) ]; then echo "CODE=$(cat \(shellQuote(job.exitPath)))"; fi
            """
        return "sh -c " + shellQuote(script)
    }

    /// 日志最后几行。
    static func jobLog(_ job: SSHJobRecord, lines: Int, system: SSHServerSystem) -> String {
        let count = max(1, min(lines, 500))
        if system.isWindows {
            return powerShell("""
                $log = '\(psQuote(job.logPath))'
                if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Tail \(count) -Encoding Default } else { Write-Output '(还没有日志文件)' }
                """)
        }
        return "sh -c " + shellQuote("if [ -f \(shellQuote(job.logPath)) ]; then tail -n \(count) \(shellQuote(job.logPath)); else echo '(还没有日志文件)'; fi")
    }

    /// 停掉后台任务（连子进程）。
    static func jobStop(_ job: SSHJobRecord, system: SSHServerSystem) -> String {
        if system.isWindows {
            return powerShell("& taskkill.exe /PID \(job.pid) /T /F 2>&1 | Out-String | Write-Output")
        }
        let script = """
            if kill -0 \(job.pid) 2>/dev/null; then
              kill -TERM -- -\(job.pid) 2>/dev/null || { pkill -TERM -P \(job.pid) 2>/dev/null; kill -TERM \(job.pid) 2>/dev/null; }
              sleep 1
              if kill -0 \(job.pid) 2>/dev/null; then kill -KILL -- -\(job.pid) 2>/dev/null || kill -KILL \(job.pid) 2>/dev/null; fi
              echo STOPPED
            else
              echo ALREADY_EXITED
            fi
            """
        return "sh -c " + shellQuote(script)
    }

    /// 放进 PowerShell 单引号字符串里：单引号写两遍。
    static func psQuote(_ text: String) -> String {
        text.replacingOccurrences(of: "'", with: "''")
    }

    /// Windows 上 App 自己的命令一律交给 PowerShell（cmd、PowerShell 当默认 shell 都能跑），脚本用 -EncodedCommand 传，免得引号出事；输出改成 UTF-8。
    static func powerShell(_ script: String) -> String {
        let full = "[Console]::OutputEncoding = [Text.Encoding]::UTF8\n$ProgressPreference = 'SilentlyContinue'\n" + script
        var utf16 = Data()
        for unit in full.utf16 {
            utf16.append(UInt8(unit & 0xff))
            utf16.append(UInt8(unit >> 8))
        }
        return "powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand " + utf16.base64EncodedString()
    }

    /// 12-14 用户"只读的不用管"：App 自己认明显只读的查看命令（不听 AI 说），这种等结果跑的不问。
    /// 只认几个只读程序用 | 连起来；带 > < ; & ` $( \ 换行、sudo 的一律不算，拿不准的照问（宁可多问）。
    static func isPlainReadOnly(_ command: String) -> Bool {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 300 else { return false }
        for mark in [">", "<", ";", "&", "`", "$(", "\\", "\n", "\r"] where text.contains(mark) { return false }
        for segment in text.split(separator: "|", omittingEmptySubsequences: false) {
            let words = segment.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let program = words.first?.lowercased(), readOnlyPrograms.contains(program) else { return false }
            let args = Array(words.dropFirst())
            let lower = args.map { $0.lowercased() }
            let plainArgs = args.filter { !$0.hasPrefix("-") }
            switch program {
            case "find":
                let writes: Set<String> = ["-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls"]
                if lower.contains(where: writes.contains) { return false }
            case "git":
                guard let sub = lower.first, ["status", "log", "diff", "show"].contains(sub),
                      !lower.contains(where: { $0.hasPrefix("--output") || $0 == "--ext-diff" }) else { return false }
            case "systemctl":
                guard let sub = lower.first(where: { !$0.hasPrefix("-") }),
                      ["status", "is-active", "is-enabled", "is-failed", "list-units", "list-unit-files", "list-timers"].contains(sub) else { return false }
            case "docker":
                guard let sub = lower.first(where: { !$0.hasPrefix("-") }),
                      ["ps", "images", "logs", "inspect", "version", "info", "stats"].contains(sub) else { return false }
            case "journalctl":
                if lower.contains(where: { $0.hasPrefix("--vacuum") || $0.hasPrefix("--setup-keys")
                    || ["--rotate", "--flush", "--sync", "--relinquish-var", "--smart-relinquish-var"].contains($0) }) { return false }
            case "sort":
                if lower.contains(where: { $0 == "-o" || $0.hasPrefix("--output") }) { return false }
            case "uniq":
                // uniq a b 会把结果写进 b。
                if plainArgs.count > 1 { return false }
            case "date":
                if lower.contains(where: { $0.hasPrefix("-s") || $0.hasPrefix("--set") }) || plainArgs.contains(where: { !$0.hasPrefix("+") }) { return false }
            case "hostname":
                if !args.isEmpty { return false }
            case "ipconfig":
                if !lower.allSatisfy({ $0 == "/all" }) { return false }
            case "nvidia-smi":
                if !args.allSatisfy({ $0 == "-L" || $0.hasPrefix("--query") || $0.hasPrefix("--format") }) { return false }
            default:
                break
            }
        }
        return true
    }

    /// 只读的程序（`isPlainReadOnly` 用）。会改东西、能再跑别的命令的（sed、awk、tee、xargs、env、less、top……）不在里面。
    static let readOnlyPrograms: Set<String> = [
        "ls", "cat", "head", "tail", "grep", "egrep", "fgrep", "wc", "cut", "tr", "sort", "uniq", "echo",
        "df", "du", "free", "ps", "uptime", "whoami", "id", "w", "who", "last", "uname", "hostname", "pwd", "date",
        "which", "whereis", "stat", "file", "realpath", "basename", "dirname", "printenv", "nproc", "lscpu", "lsblk",
        "lsof", "netstat", "md5sum", "sha1sum", "sha256sum", "lsb_release", "sw_vers", "find", "git", "systemctl",
        "docker", "journalctl", "nvidia-smi",
        // Windows
        "ver", "systeminfo", "tasklist", "ipconfig", "dir", "type"
    ]

    // MARK: 高危命令（第 344 条）

    /// 第 344 条（12-14 用户："对于高危的指令 我建议做一些拦截""即便完全权限也是这样"）：AI 要跑的命令是不是高危，是的话返回哪一类（询问卡上写），
    /// 不是返回 nil。主 AI 的高危命令单独问用户（开了完全权限也问），子代理的每一条先给主 AI 审。
    /// 整条命令里找：包在 wsl、bash -c、powershell -Command、cmd /c、sudo、xargs、find -exec 里的也算；
    /// App 看不懂的（解码出来再跑、从网上下载下来直接跑、python -c 这类一行脚本）也算。
    /// 认错了只是多问一次（宁可多问）；故意改写过、写进脚本再跑的认不出来，这一层只是多一道，不是保证。明显只读的（`isPlainReadOnly`）不算。
    static func highRiskReason(_ command: String) -> String? {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isPlainReadOnly(text) else { return nil }
        let lower = text.lowercased()
        for (pattern, reason) in highRiskPatterns where lower.range(of: pattern, options: .regularExpression) != nil {
            return reason
        }
        // 引号去掉（bash -lc "rm -rf x" 里的 rm 也要看到），再按 ; & | 换行 括号 反引号切成一段一段。
        let flat = text.replacingOccurrences(of: "\"", with: " ").replacingOccurrences(of: "'", with: " ")
        for segment in flat.components(separatedBy: CharacterSet(charactersIn: ";&|\n\r(){}`")) {
            let words = segment.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            for index in words.indices {
                if let reason = programRisk(programName(words, at: index), args: Array(words[(index + 1)...])) {
                    return reason
                }
            }
        }
        return nil
    }

    enum HighRisk {
        static let deleteAll = "删整个目录或一批文件"
        static let disk = "格式化、分区或写硬盘"
        static let power = "关机、重启或拖垮服务器"
        static let permissions = "批量改权限或属主"
        static let users = "删用户或改密码"
        static let firewall = "改防火墙"
        static let git = "强推、重置或清掉代码改动"
        static let containers = "删除或停掉容器"
        static let database = "删数据库或清空表"
        static let services = "停掉服务或进程"
        static let registry = "改注册表或开机设置"
        static let schedule = "删定时任务"
        static let opaque = "看不出要干什么（解码出来再跑、下载下来直接跑、一行脚本）"
    }

    /// 整段找的（小写后）：写硬盘设备、fork 炸弹、SQL 删库删表、下载了直接交给 shell。
    private static let highRiskPatterns: [(String, String)] = [
        (#">\s*/dev/(sd|hd|vd|xvd|nvme|mmcblk|disk|rdisk)"#, HighRisk.disk),
        (#":\s*\(\s*\)\s*\{"#, HighRisk.power),
        (#"\bdrop\s+(table|database|schema|user|role|view)\b"#, HighRisk.database),
        (#"\btruncate\s+table\b"#, HighRisk.database),
        (#"\bdelete\s+from\s+[a-z0-9_.`"\[\]]+\s*(;|$|"|')"#, HighRisk.database),
        (#"\bflushall\b|\bflushdb\b|\.dropdatabase\s*\("#, HighRisk.database),
        (#"\b(curl|wget|iwr|irm|invoke-webrequest|invoke-restmethod)\b[^|\n]*\|\s*(sudo\s+(-\S+\s+)*)?(sh|bash|zsh|dash|ksh|fish|python[0-9.]*|perl|ruby|node|php|iex|invoke-expression|powershell|pwsh)\b"#, HighRisk.opaque),
        (#"<\(\s*(curl|wget)\b"#, HighRisk.opaque),
        (#"\$\(\s*(curl|wget)\b"#, HighRisk.opaque)
    ]

    /// 跟在这些后面的词也当程序看（sudo rm、xargs rm、wsl -e bash -lc rm……）。
    private static let commandWrappers: Set<String> = [
        "sudo", "doas", "env", "nohup", "time", "nice", "ionice", "timeout", "exec", "command", "builtin", "xargs", "watch",
        "stdbuf", "chroot", "busybox", "wsl", "bash", "sh", "zsh", "dash", "cmd", "powershell", "pwsh", "start-process", "invoke-command"
    ]

    /// 删的目标是整个盘、整个家目录、当前目录下全部。
    private static let bulkTargets: Set<String> = ["/", "/*", "~", "~/", "~/*", "*", "*.*", ".", "..", "./*", "$home", "c:\\", "c:\\*", "c:/", "c:"]

    /// 第 index 个词当程序名：在程序位置上的（第一个、跟在 sudo 这类或参数后面的）去掉路径；都去掉 .exe、转小写。
    /// 不在程序位置的只认原样（cat /etc/passwd 里的 /etc/passwd 不算 passwd）。
    private static func programName(_ words: [String], at index: Int) -> String {
        var word = words[index].lowercased()
        let atProgram: Bool = {
            guard index > 0 else { return true }
            let previous = words[index - 1].lowercased()
            let bare = previous.hasSuffix(".exe") ? String(previous.dropLast(4)) : previous
            return previous.hasPrefix("-") || previous.contains("=") || commandWrappers.contains(bare)
                || (previous.count <= 3 && previous.hasPrefix("/"))
        }()
        if atProgram, let slash = word.lastIndex(where: { $0 == "/" || $0 == "\\" }), slash != word.index(before: word.endIndex) {
            word = String(word[word.index(after: slash)...])
        }
        if word.hasSuffix(".exe") { word.removeLast(4) }
        return word
    }

    /// rm 的"递归"参数：-r、-R、-rf、-fr、--recursive、PowerShell 的 -Recurse（-Force 不算）。参数已转小写。
    private static func isRecursiveFlag(_ arg: String) -> Bool {
        if arg == "--recursive" { return true }
        guard arg.hasPrefix("-"), !arg.hasPrefix("--") else { return false }
        let letters = arg.dropFirst()
        if letters.hasPrefix("r") { return true }
        return letters.count <= 4 && letters.allSatisfy(\.isLetter) && letters.contains("r")
    }

    private static func programRisk(_ name: String, args original: [String]) -> String? {
        let args = original.map { $0.lowercased() }
        func has(_ items: String...) -> Bool { args.contains { items.contains($0) } }
        func hasPrefix(_ items: String...) -> Bool { args.contains { arg in items.contains { arg.hasPrefix($0) } } }
        let bulk = args.contains { bulkTargets.contains($0) }
        if name.hasPrefix("mkfs") { return HighRisk.disk }
        if name.hasPrefix("python") || name == "py" || name.hasPrefix("pypy") { return has("-c") ? HighRisk.opaque : nil }
        switch name {
        // 删整个目录、一批文件
        case "rm":
            if bulk || has("--no-preserve-root") || args.contains(where: isRecursiveFlag) { return HighRisk.deleteAll }
        case "rd", "rmdir":
            if has("/s") || hasPrefix("-r") { return HighRisk.deleteAll }
        case "del", "erase":
            if has("/s") || bulk || hasPrefix("-r") { return HighRisk.deleteAll }
        case "remove-item", "ri":
            if hasPrefix("-r") || bulk { return HighRisk.deleteAll }
            if hasPrefix("hklm:", "hkcu:", "hkcr:", "hku:", "registry::") { return HighRisk.registry }
        case "find":
            if has("-delete") || (has("-exec", "-execdir", "-ok") && has("rm", "shred", "unlink")) { return HighRisk.deleteAll }
        case "xargs":
            if has("rm", "shred") { return HighRisk.deleteAll }
        // 硬盘
        case "fdisk", "sfdisk", "gdisk", "sgdisk", "parted":
            // 只列分区（fdisk -l）不算。
            if has("-l", "--list"), args.allSatisfy({ $0 == "-l" || $0 == "--list" || $0.hasPrefix("/dev/") }) { return nil }
            return HighRisk.disk
        case "shred", "wipefs", "cfdisk", "diskpart", "mkswap", "mke2fs", "format-volume", "clear-disk", "initialize-disk",
             "remove-partition", "lvremove", "vgremove", "pvremove":
            return HighRisk.disk
        case "dd":
            if hasPrefix("of=") { return HighRisk.disk }
        case "format":
            if args.contains(where: { $0.count == 2 && $0.hasSuffix(":") && $0.first?.isLetter == true }) { return HighRisk.disk }
        case "cipher":
            if hasPrefix("/w") { return HighRisk.disk }
        case "vssadmin", "wbadmin":
            if has("delete") { return HighRisk.disk }
        case "diskutil":
            if hasPrefix("erase", "zerodisk", "randomdisk", "secureerase", "partitiondisk", "reformat") { return HighRisk.disk }
        // 关机、重启
        case "shutdown", "reboot", "poweroff", "halt", "telinit", "stop-computer", "restart-computer":
            return HighRisk.power
        case "init":
            if has("0", "6") { return HighRisk.power }
        case "systemctl":
            if has("poweroff", "reboot", "halt", "kexec", "suspend", "hibernate") { return HighRisk.power }
            if has("stop", "disable", "mask", "kill", "isolate") { return HighRisk.services }
        // 权限、属主
        case "chmod", "chown", "chgrp", "setfacl":
            if has("--recursive", "/") || original.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("R") }) {
                return HighRisk.permissions
            }
        case "icacls":
            if has("/t", "/reset") { return HighRisk.permissions }
        case "takeown":
            if has("/r") { return HighRisk.permissions }
        // 用户、密码
        case "userdel", "deluser", "groupdel", "delgroup", "passwd", "chpasswd", "remove-localuser", "disable-localuser", "remove-aduser":
            return HighRisk.users
        case "usermod":
            if has("-l", "--lock", "-p", "--password", "-e", "--expiredate") { return HighRisk.users }
        case "set-localuser":
            if hasPrefix("-password") { return HighRisk.users }
        case "net":
            if has("stop") { return HighRisk.services }
            if let user = args.firstIndex(of: "user") {
                let rest = args[(user + 1)...]
                if rest.contains("/delete") || rest.contains("/del") || rest.filter({ !$0.hasPrefix("/") }).count >= 2 { return HighRisk.users }
            }
            if has("localgroup"), has("/delete", "/add") { return HighRisk.users }
        // 防火墙
        case "iptables", "ip6tables", "iptables-legacy", "iptables-nft":
            if original.contains(where: { ["-F", "--flush", "-X", "--delete-chain", "-P", "--policy"].contains($0) }) { return HighRisk.firewall }
        case "nft":
            if has("flush") || (has("delete") && has("table", "chain", "ruleset")) { return HighRisk.firewall }
        case "ufw":
            if has("disable", "reset", "delete") { return HighRisk.firewall }
        case "netsh":
            if has("advfirewall", "firewall"), has("reset", "off", "disable") { return HighRisk.firewall }
        case "set-netfirewallprofile":
            if has("false", "$false") || hasPrefix("-enabled:$false", "-enabled:false") { return HighRisk.firewall }
        case "pfctl":
            if has("-d", "-f") { return HighRisk.firewall }
        case "firewall-cmd":
            if has("--panic-on") || hasPrefix("--remove") { return HighRisk.firewall }
        // 定时任务
        case "crontab":
            if has("-r") { return HighRisk.schedule }
        case "schtasks":
            if has("/delete") { return HighRisk.schedule }
        case "unregister-scheduledtask":
            return HighRisk.schedule
        // 代码
        case "git":
            if has("push"), has("--force", "-f", "--force-with-lease", "--delete", "-d", "--mirror", "--prune")
                || (has("push") && args.contains { $0.hasPrefix("--force-with-lease=") || $0.hasPrefix("+") || ($0.hasPrefix(":") && $0.count > 1) }) {
                return HighRisk.git
            }
            if has("reset"), has("--hard") { return HighRisk.git }
            if has("clean"), has("--force") || args.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("f") }) { return HighRisk.git }
            if has("branch"), original.contains("-D") || (has("--delete") && has("--force")) { return HighRisk.git }
            if has("stash"), has("clear", "drop") { return HighRisk.git }
            if has("filter-branch", "filter-repo") { return HighRisk.git }
            if has("checkout", "restore"), has(".") { return HighRisk.git }
        // 容器
        case "docker", "podman", "nerdctl", "docker-compose":
            if has("rm", "rmi", "prune", "kill", "stop") { return HighRisk.containers }
            if has("down"), has("-v", "--volumes") || hasPrefix("--rmi") { return HighRisk.containers }
        case "kubectl", "oc":
            if has("delete", "drain") { return HighRisk.containers }
        case "helm":
            if has("uninstall", "delete") { return HighRisk.containers }
        // 数据库
        case "dropdb", "dropuser":
            return HighRisk.database
        case "mysqladmin":
            if has("drop") { return HighRisk.database }
        // 服务、进程
        case "service":
            if has("stop") { return HighRisk.services }
        case "sc":
            if has("stop", "delete", "config") { return HighRisk.services }
        case "launchctl":
            if has("unload", "bootout", "remove", "disable", "kill") { return HighRisk.services }
        case "killall", "pkill", "taskkill", "stop-service", "remove-service", "stop-process":
            return HighRisk.services
        case "set-service":
            if has("disabled") { return HighRisk.services }
        case "kill":
            if has("-1") { return HighRisk.services }
        // 注册表、开机设置
        case "reg":
            if has("delete", "import", "restore", "unload") { return HighRisk.registry }
        case "regedit":
            if has("/s") { return HighRisk.registry }
        case "bcdedit":
            return HighRisk.registry
        case "remove-itemproperty":
            if hasPrefix("hklm:", "hkcu:", "hkcr:", "hku:", "registry::") { return HighRisk.registry }
        // 看不懂的
        case "base64":
            if has("-d", "--decode") { return HighRisk.opaque }
        case "xxd":
            if has("-r") { return HighRisk.opaque }
        case "eval", "iex", "invoke-expression":
            return HighRisk.opaque
        case "node", "nodejs", "bun":
            if has("-e", "--eval", "-p", "--print") { return HighRisk.opaque }
        case "deno":
            if has("eval") { return HighRisk.opaque }
        case "perl", "ruby":
            if args.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("e") && $0.count <= 4 }) { return HighRisk.opaque }
        case "php":
            if has("-r") { return HighRisk.opaque }
        case "osascript", "lua", "luajit":
            if has("-e") { return HighRisk.opaque }
        case "powershell", "pwsh":
            if args.contains(where: { $0 == "-e" || $0 == "-ec" || $0.hasPrefix("-enc") }) { return HighRisk.opaque }
        default:
            break
        }
        return nil
    }

    /// App 自己命令的输出里 `KEY=value` 那几行。
    static func fields(_ output: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard let equals = text.firstIndex(of: "="), equals != text.startIndex else { continue }
            let key = String(text[..<equals])
            guard key.allSatisfy({ $0.isUppercase || $0 == "_" }) else { continue }
            result[key] = String(text[text.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
        }
        return result
    }
}

// MARK: - 连接

/// 登录用的东西（只在内存里，从钥匙串读出来就用、不存别处）。
struct SSHCredentials: Sendable {
    enum Secret: Sendable {
        case password(String)
        case privateKey(NIOSSHPrivateKey)
    }

    var username: String
    var secret: Secret
}

/// 一条命令跑完的结果：输出太长只留开头和结尾（字节数照实记）。
struct SSHExecResult: Sendable {
    var stdout: SSHOutputBuffer.Snapshot
    var stderr: SSHOutputBuffer.Snapshot
    var exitCode: Int?
    var exitSignal: String?
    var seconds: Double
}

/// 收输出：开头留 `headLimit` 字节，超出的只留最后 `tailLimit` 字节。
struct SSHOutputBuffer: Sendable {
    struct Snapshot: Sendable {
        var head: [UInt8]
        var tail: [UInt8]
        var totalBytes: Int
        var truncated: Bool { totalBytes > head.count + tail.count }

        /// 解码成文字；截过的中间写一行说明。
        func text() -> (text: String, encoding: String) {
            let headText = SSHText.decode(head)
            guard !tail.isEmpty else { return headText }
            let tailText = SSHText.decode(tail)
            let skipped = totalBytes - head.count - tail.count
            let middle = skipped > 0 ? "\n…（中间 \(skipped) 字节没留，手机上只留开头和结尾）…\n" : ""
            return (headText.text + middle + tailText.text, headText.encoding)
        }
    }

    let headLimit: Int
    let tailLimit: Int
    private(set) var head: [UInt8] = []
    private(set) var tail: [UInt8] = []
    private(set) var totalBytes = 0

    init(headLimit: Int = 2 * 1_048_576, tailLimit: Int = 512 * 1024) {
        self.headLimit = headLimit
        self.tailLimit = tailLimit
    }

    mutating func append(_ bytes: [UInt8]) {
        totalBytes += bytes.count
        var rest = bytes[...]
        if head.count < headLimit {
            let room = headLimit - head.count
            head.append(contentsOf: rest.prefix(room))
            rest = rest.dropFirst(room)
        }
        guard !rest.isEmpty else { return }
        tail.append(contentsOf: rest)
        if tail.count > tailLimit * 2 { tail.removeFirst(tail.count - tailLimit) }
    }

    var snapshot: Snapshot {
        Snapshot(head: head, tail: Array(tail.suffix(tailLimit)), totalBytes: totalBytes)
    }
}

/// 一个 promise 只完成一次（几处都可能来完成它：成功、出错、断开、超时）。
final class SSHPromiseBox<Value: Sendable>: @unchecked Sendable {
    private let promise: EventLoopPromise<Value>
    private let lock = NSLock()
    private var done = false

    init(_ promise: EventLoopPromise<Value>) { self.promise = promise }

    var futureResult: EventLoopFuture<Value> { promise.futureResult }

    func succeed(_ value: Value) {
        guard take() else { return }
        promise.succeed(value)
    }

    func fail(_ error: Error) {
        guard take() else { return }
        promise.fail(error)
    }

    var isDone: Bool { lock.lock(); defer { lock.unlock() }; return done }

    private func take() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// 核对服务器指纹：记下的是空的就接受（第一次连），对不上就不连，把新指纹带回去问用户。
final class SSHHostKeyCheck: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let expected: String
    private let lock = NSLock()
    private var seen: String?
    private var mismatch = false

    init(expected: String) { self.expected = expected }

    var seenFingerprint: String? { lock.lock(); defer { lock.unlock() }; return seen }
    var didMismatch: Bool { lock.lock(); defer { lock.unlock() }; return mismatch }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let fingerprint = SSHKeys.fingerprint(of: hostKey)
        let ok = expected.trimmingCharacters(in: .whitespaces).isEmpty || SSHKeys.sameFingerprint(expected, fingerprint)
        lock.lock()
        seen = fingerprint
        mismatch = !ok
        lock.unlock()
        if ok {
            validationCompletePromise.succeed(())
        } else {
            validationCompletePromise.fail(SSHClientError.hostKeyChanged(expected: expected, actual: fingerprint))
        }
    }
}

/// 登录：只试一次（密码或私钥）。服务器不认就算失败，不反复试（有的服务器失败几次会封地址）。
final class SSHUserAuth: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private let credentials: SSHCredentials
    private let lock = NSLock()
    private var attempts = 0
    private var failure: SSHClientError?

    init(credentials: SSHCredentials) { self.credentials = credentials }

    var recordedFailure: SSHClientError? { lock.lock(); defer { lock.unlock() }; return failure }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        lock.lock()
        attempts += 1
        let attempt = attempts
        lock.unlock()
        if attempt > 1 {
            record(.authFailed)
            nextChallengePromise.fail(SSHClientError.authFailed)
            return
        }
        switch credentials.secret {
        case let .password(password):
            guard availableMethods.contains(.password) else {
                record(.authMethodUnavailable("服务器不接受密码登录（可能只开了密钥登录），请到设置里改成私钥"))
                nextChallengePromise.fail(SSHClientError.authFailed)
                return
            }
            nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(
                username: credentials.username, serviceName: "", offer: .password(.init(password: password))
            ))
        case let .privateKey(key):
            guard availableMethods.contains(.publicKey) else {
                record(.authMethodUnavailable("服务器不接受密钥登录（可能只开了密码登录），请到设置里改成密码"))
                nextChallengePromise.fail(SSHClientError.authFailed)
                return
            }
            nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(
                username: credentials.username, serviceName: "", offer: .privateKey(.init(privateKey: key))
            ))
        }
    }

    private func record(_ error: SSHClientError) {
        lock.lock(); defer { lock.unlock() }
        if failure == nil { failure = error }
    }
}

/// 等登录成功：登录成功、出错、断开，谁先来算谁。
private final class SSHAuthWatcher: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any

    private let box: SSHPromiseBox<Void>

    init(box: SSHPromiseBox<Void>) { self.box = box }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent { box.succeed(()) }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        box.fail(error)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        box.fail(SSHClientError.closed("服务器断开了连接"))
        context.fireChannelInactive()
    }
}

/// 跑一条命令：发 exec，收标准输出和错误输出、退出码，通道关了就交结果。
private final class SSHExecHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    private let command: String
    private let box: SSHPromiseBox<SSHExecResult>
    private let started = Date()
    private var stdout = SSHOutputBuffer()
    private var stderr = SSHOutputBuffer()
    private var exitCode: Int?
    private var exitSignal: String?
    private var rejected = false
    private var error: Error?

    init(command: String, box: SSHPromiseBox<SSHExecResult>) {
        self.command = command
        self.box = box
    }

    func handlerAdded(context: ChannelHandlerContext) {
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { _ in }
    }

    func channelActive(context: ChannelHandlerContext) {
        // 等太久已经按"连接断了"报回去了：这时才开起来也不跑（调用方会在新连接上重跑，不能跑两遍）。
        guard !box.isDone else {
            context.close(promise: nil)
            return
        }
        let request = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
        context.triggerUserOutboundEvent(request, promise: nil)
        // 不给命令输入：发完 exec 就关掉这边的输入，读输入的命令不会一直等。
        context.close(mode: .output, promise: nil)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case let .byteBuffer(buffer) = message.data else { return }
        let bytes = Array(buffer.readableBytesView)
        if message.type == .stdErr {
            stderr.append(bytes)
        } else {
            stdout.append(bytes)
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case let status as SSHChannelRequestEvent.ExitStatus:
            exitCode = status.exitStatus
        case let signal as SSHChannelRequestEvent.ExitSignal:
            exitSignal = signal.signalName
        case is ChannelFailureEvent:
            rejected = true
            context.close(promise: nil)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        self.error = error
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish()
        context.fireChannelInactive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        finish()
    }

    private func finish() {
        if rejected {
            box.fail(SSHClientError.execRejected)
            return
        }
        if exitCode == nil, exitSignal == nil, let error {
            box.fail(error)
            return
        }
        box.succeed(SSHExecResult(
            stdout: stdout.snapshot,
            stderr: stderr.snapshot,
            exitCode: exitCode,
            exitSignal: exitSignal,
            seconds: Date().timeIntervalSince(started)
        ))
    }
}

/// 一条登录好的连接；一个回答里同一台服务器复用它（`ChatStore+SSH` 管），断了下次用时重连。
/// 连接过程里查到的服务器 IP（登录失败时也要用它记账，所以不放在返回值里）。
final class SSHConnectInfo: @unchecked Sendable {
    private let lock = NSLock()
    private var ip: String?
    var remoteIP: String? {
        get { lock.lock(); defer { lock.unlock() }; return ip }
        set { lock.lock(); ip = newValue; lock.unlock() }
    }
}

final class SSHConnection: Sendable {
    let channel: Channel
    let hostFingerprint: String
    /// 真正连上的 IP（防爆破按它记）。
    let remoteIP: String

    private init(channel: Channel, hostFingerprint: String, remoteIP: String) {
        self.channel = channel
        self.hostFingerprint = hostFingerprint
        self.remoteIP = remoteIP
    }

    var isActive: Bool { channel.isActive }

    func close() {
        channel.close(promise: nil)
    }

    /// 连上、核对指纹、登录。`expectedFingerprint` 空着就接受服务器给的（第一次连），结果里带回服务器的指纹。
    static func connect(
        host: String,
        port: Int,
        credentials: SSHCredentials,
        expectedFingerprint: String,
        info: SSHConnectInfo? = nil
    ) async throws -> SSHConnection {
        let loop = MultiThreadedEventLoopGroup.singleton.next()
        let hostCheck = SSHHostKeyCheck(expected: expectedFingerprint)
        let userAuth = SSHUserAuth(credentials: credentials)
        let authBox = SSHPromiseBox<Void>(loop.makePromise(of: Void.self))
        // 连上加登录最多 30 秒（指纹对不上不在这里等用户：先断开，问完再连）。
        let timeout = loop.scheduleTask(in: .seconds(30)) { authBox.fail(SSHClientError.timeout) }
        let bootstrap = ClientBootstrap(group: loop)
            .connectTimeout(.seconds(15))
            .channelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let ssh = NIOSSHHandler(
                        role: .client(.init(userAuthDelegate: userAuth, serverAuthDelegate: hostCheck)),
                        allocator: channel.allocator,
                        // 服务器要开到手机上的通道（端口转发、X11 这些）一律拒绝。
                        inboundChildChannelInitializer: { child, _ in
                            child.eventLoop.makeFailedFuture(SSHClientError.closed("不接受服务器开来的通道"))
                        }
                    )
                    try channel.pipeline.syncOperations.addHandler(ssh)
                    try channel.pipeline.syncOperations.addHandler(SSHAuthWatcher(box: authBox))
                }
            }
        let channel: Channel
        do {
            channel = try await withTaskCancellationHandler {
                try await bootstrap.connect(host: host, port: port).get()
            } onCancel: {
                authBox.fail(SSHClientError.cancelled)
            }
        } catch {
            authBox.fail(error)
            timeout.cancel()
            if Task.isCancelled { throw SSHClientError.cancelled }
            throw SSHClientError.connectFailed(describeConnectError(error))
        }
        // 记下真正连上的 IP：登录失败按 IP 记账（`SSHLoginGuard`）。
        let remoteIP = channel.remoteAddress?.ipAddress ?? host
        info?.remoteIP = remoteIP
        do {
            try await withTaskCancellationHandler {
                try await authBox.futureResult.get()
            } onCancel: {
                authBox.fail(SSHClientError.cancelled)
                channel.close(promise: nil)
            }
            timeout.cancel()
        } catch {
            timeout.cancel()
            channel.close(promise: nil)
            if Task.isCancelled { throw SSHClientError.cancelled }
            if hostCheck.didMismatch, let seen = hostCheck.seenFingerprint {
                throw SSHClientError.hostKeyChanged(expected: expectedFingerprint, actual: seen)
            }
            if let failure = userAuth.recordedFailure { throw failure }
            if let known = error as? SSHClientError { throw known }
            if let ssh = error as? NIOSSHError,
               [.keyExchangeNegotiationFailure, .invalidHostKeyForKeyExchange, .unsupportedVersion].contains(ssh.type) {
                throw SSHClientError.unsupportedServer
            }
            throw SSHClientError.closed(String(describing: error))
        }
        return SSHConnection(channel: channel, hostFingerprint: hostCheck.seenFingerprint ?? "", remoteIP: remoteIP)
    }

    /// 跑一条命令，等它跑完。用户点停止（任务取消）就断开这条连接。
    func exec(_ command: String) async throws -> SSHExecResult {
        let loop = channel.eventLoop
        let resultBox = SSHPromiseBox<SSHExecResult>(loop.makePromise(of: SSHExecResult.self))
        let childPromise = loop.makePromise(of: Channel.self)
        // 会话没开起来＝命令没跑：报 staleConnection，调用方（复用的连接）悄悄重连再来一次。
        // 连接其实已经死了的时候请求发出去没人回，10 秒开不出来也按这个算；之后真开起来了 SSHExecHandler 看到已经结束就直接关掉，不跑。
        let openTimeout = loop.scheduleTask(in: .seconds(10)) {
            resultBox.fail(SSHClientError.staleConnection("10 秒没打开会话"))
        }
        childPromise.futureResult.whenComplete { _ in openTimeout.cancel() }
        childPromise.futureResult.whenFailure { error in
            resultBox.fail((error as? SSHClientError) ?? SSHClientError.staleConnection(String(describing: error)))
        }
        let channel = self.channel
        loop.execute {
            do {
                let ssh = try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                ssh.createChannel(childPromise, channelType: .session) { child, type in
                    guard type == .session else {
                        return child.eventLoop.makeFailedFuture(SSHClientError.execRejected)
                    }
                    return child.eventLoop.makeCompletedFuture {
                        try child.pipeline.syncOperations.addHandler(SSHExecHandler(command: command, box: resultBox))
                    }
                }
            } catch {
                childPromise.fail(error)
            }
        }
        return try await withTaskCancellationHandler {
            do {
                return try await resultBox.futureResult.get()
            } catch let error as SSHClientError {
                throw error
            } catch {
                if Task.isCancelled { throw SSHClientError.cancelled }
                throw SSHClientError.closed(String(describing: error))
            }
        } onCancel: {
            resultBox.fail(SSHClientError.cancelled)
            channel.close(promise: nil)
        }
    }

    private static func describeConnectError(_ error: Error) -> String {
        if let connect = error as? NIOConnectionError {
            if connect.dnsAAAAError != nil || connect.dnsAError != nil, connect.connectionErrors.isEmpty {
                return "找不到这个地址（域名解析失败）"
            }
            // 第 335 条：这句会发给 AI，不带地址和端口（NIO 的 target 里有），隐私政策写的是 AI 看不到地址。
            if let first = connect.connectionErrors.first {
                return String(describing: first.error)
            }
            return "没有能连的地址"
        }
        if let channelError = error as? ChannelError, case .connectTimeout = channelError {
            return "15 秒没连上（地址、端口不对，或者网络不通）"
        }
        return String(describing: error)
    }
}
