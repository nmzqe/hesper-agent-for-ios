// 2026-10-21（问题清单第 52 条，浏览器"你来接手"这一轮）：浏览器和用户之间的几种交互的定义——
// 哪些步骤必须用户自己来（没有"始终"）、哪些动作默认问一声（可选"这一类以后不再问"）、网页邮箱有哪些站、
// "发过的地址"怎么记（只存加盐哈希）。浏览器本体在 WebBrowserTool.swift，接手界面在 Views/WebBrowserTakeoverController.swift。
//
// 思路借了本地 OpenMinis 的"接手"（模型暂停、用户自己操作、交还后把页面给模型）；不同的是：这里会自动认出密码、付款、
// 验证码这些步骤强制停下，用户点卡片才进接手界面；不备份 cookie、没有塞 cookie 的工具；挡唤起别的 App 只用公开接口。

import CryptoKit
import Foundation
import Security

// MARK: - 必须用户自己来的步骤（强制停下，没有"始终"）

enum BrowserSensitiveStep: String, Sendable, Equatable {
    case password
    case loginForm
    case payment
    case otp
    case payButton
    case paymentSite
    case httpAuth
    case mailLogin

    /// 卡片上"这一步需要你自己来：……"的原因。
    var reason: String {
        switch self {
        case .password: return "输入密码"
        case .loginForm: return "提交带密码的表单（登录）"
        case .payment: return "填银行卡信息"
        case .otp: return "输入短信或一次性验证码"
        case .payButton: return "付款"
        case .paymentSite: return "在支付网站上操作"
        case .httpAuth: return "这个网页要求输入账号密码（HTTP 认证）"
        case .mailLogin: return "登录邮箱"
        }
    }
}

// MARK: - 默认问一声的动作（弹框里可选"这一类以后不再问"，设置里能改回）

enum BrowserActionCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case submit
    case send
    case forward
    case delete
    case post
    case purchase
    case mailLink

    var id: String { rawValue }

    var title: String {
        switch self {
        case .submit: return "提交表单"
        case .send: return "发送"
        case .forward: return "转发"
        case .delete: return "删除"
        case .post: return "发帖、发布"
        case .purchase: return "购买、下单"
        case .mailLink: return "打开邮件里的链接"
        }
    }

    /// 弹框标题里的动词。
    var verb: String {
        switch self {
        case .submit: return "提交"
        case .send: return "发送"
        case .forward: return "转发"
        case .delete: return "删除"
        case .post: return "发布"
        case .purchase: return "下单"
        case .mailLink: return "打开邮件里的链接"
        }
    }
}

// MARK: - 浏览器问用户的一件事

struct WebBrowserAsk: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// 危险动作：允许 / 允许且这一类以后不再问 / 不允许。`mustAsk` 为 true 时（发给没发过的地址）就算选过"不再问"也问，
        /// 弹框里仍可以选"不再问"，但下次发给新地址还是会问。
        case action(BrowserActionCategory, mustAsk: Bool)
        /// 网页要唤起别的 App：每次都问，没有"不再问"。
        case openApp
        /// 这次对话里第一次打开纯数字地址或 .local 这类本地名字（10-22 用户定）：强制问一次，没有"不再问"；同意后同一地址这次对话不再问。
        case numericHost
    }
    let kind: Kind
    let title: String
    let message: String
    /// 条上的醒目提示（10-22 下午用户定：这次对话用过局域网沙箱之后，在互联网网页上的询问都加一行"AI 打开过局域网页面，请核实"）。
    var warning: String? = nil
    /// 询问卡的大标题（一句问话）和灰框里的内容（10-22 晚改成 Claude 问答卡的样子）。
    var question: String = ""
    var detail: String = ""
}

enum WebBrowserAskAnswer: Sendable, Equatable {
    case allowed
    case allowedSkipFuture
    case denied
}

/// 浏览器要找聊天那边做的事：弹框问用户、改状态条、记"不再问"。由 ChatStore 实现。
@MainActor
protocol WebBrowserHost: AnyObject {
    func browserAsk(_ ask: WebBrowserAsk, sessionID: UUID) async -> WebBrowserAskAnswer
    func browserSetStatus(assistantID: UUID, toolCallID: String, text: String)
    var browserSkippedCategories: Set<BrowserActionCategory> { get }
    func browserRememberSkip(_ category: BrowserActionCategory)
}

// MARK: - 认动作、认步骤（纯函数，回归直接测）

enum BrowserStepClassifier {
    /// 页面脚本 inspect 返回的一步的信息。
    struct Inspection: Sendable {
        var tag = ""
        var type = ""
        var label = ""
        var meta = ""
        var href = ""
        var inForm = false
        var formHasPassword = false
        var isSubmit = false
        var addresses: [String] = []

        init() {}

        init(_ object: [String: Any]) {
            tag = (object["tag"] as? String) ?? ""
            type = (object["type"] as? String) ?? ""
            label = (object["label"] as? String) ?? ""
            meta = (object["meta"] as? String) ?? ""
            href = (object["href"] as? String) ?? ""
            inForm = (object["inForm"] as? Bool) ?? false
            formHasPassword = (object["formHasPassword"] as? Bool) ?? false
            isSubmit = (object["isSubmit"] as? Bool) ?? false
            addresses = ((object["addresses"] as? [Any]) ?? []).compactMap { $0 as? String }
        }
    }

    /// 常见支付网站：在这些站上模型的任何操作都停下。
    static let paymentHosts: [String] = [
        "alipay.com", "alipays.com", "pay.weixin.qq.com", "wxpay.wxutil.com", "tenpay.com", "unionpay.com", "95516.com",
        "99bill.com", "paypal.com", "checkout.stripe.com", "pay.google.com", "payments.google.com", "pay.apple.com",
        "checkout.shopify.com", "pay.amazon.com", "payments.amazon.com", "adyen.com", "secure.payu.com", "lakala.com"
    ]

    private static let cardPattern = "(?i)(card.?number|card.?no|cardno|cc-|ccnum|cvv|cvc|cvn|security.?code|expir|exp-date|卡号|银行卡|信用卡|安全码|有效期|cardholder|持卡人)"
    private static let otpPattern = "(?i)(one-time-code|one.?time|otp|verification.?code|verify.?code|sms.?code|auth.?code|验证码|校验码|短信码|动态码|口令码)"
    /// 第 204 条：`type=text` 的密码框（用户点了"显示密码"、或网页自己用文本框收密码）也要认出来；关键词和 `WebBrowserTool.sensitiveFieldScript` 对齐。
    private static let passwordPattern = "(?i)(current-password|new-password|password|passwd|passcode|pwd|密码|口令)"
    private static let payButtonPattern = "(?i)^(确认支付|立即支付|去支付|马上支付|支付|付款|立即付款|确认付款|确认付费|立即付费|结算并支付|确认并支付|pay|pay now|confirm payment|confirm and pay|place order and pay|pay \\S+)$"
    private static let purchasePattern = "(?i)(立即购买|购买|下单|提交订单|去结算|结算|立即预订|\\bbuy\\b|\\bbuy now\\b|\\bcheckout\\b|\\bplace (your )?order\\b|\\border now\\b|\\bpurchase\\b)"
    private static let sendPattern = "(?i)(发送|发 送|发出|\\bsend\\b)"
    private static let forwardPattern = "(?i)(转发|\\bforward\\b)"
    private static let deletePattern = "(?i)(删除|移到废纸篓|移至废纸篓|彻底删除|\\bdelete\\b|\\btrash\\b|\\bremove\\b|\\bdiscard\\b)"
    private static let postPattern = "(?i)(发帖|发布|发表|投稿|\\bpost\\b|\\bpublish\\b|\\btweet\\b|\\bsubmit post\\b)"

    static func isPaymentHost(_ host: String) -> Bool {
        let lowered = (WebBrowserPolicy.normalizedHost(host) ?? "")
        return paymentHosts.contains { lowered == $0 || lowered.hasSuffix("." + $0) }
    }

    /// 这一步要不要强制停下。`kind` 是 click / type / select / press_enter。
    static func sensitiveStep(kind: String, inspection: Inspection, host: String) -> BrowserSensitiveStep? {
        if isPaymentHost(host) { return .paymentSite }
        let meta = inspection.meta
        switch kind {
        case "type":
            if inspection.type == "password" { return .password }
            if meta.range(of: cardPattern, options: .regularExpression) != nil { return .payment }
            if meta.range(of: otpPattern, options: .regularExpression) != nil { return .otp }
            if meta.range(of: passwordPattern, options: .regularExpression) != nil { return .password }
            return nil
        case "click", "press_enter":
            if inspection.formHasPassword { return .loginForm }
            if inspection.tag == "input", inspection.type == "password" { return .password }
            if inspection.label.trimmingCharacters(in: .whitespacesAndNewlines).range(of: payButtonPattern, options: .regularExpression) != nil {
                return .payButton
            }
            if inspection.tag == "input", meta.range(of: cardPattern, options: .regularExpression) != nil { return .payment }
            return nil
        default:
            return nil
        }
    }

    /// 这一步属于哪类要问的动作（只看 click / press_enter）。`testScheme`：回归的假网页协议，当作 http 看。
    static func category(kind: String, inspection: Inspection, host: String, testScheme: String? = nil) -> BrowserActionCategory? {
        guard kind == "click" || kind == "press_enter" else { return nil }
        let label = inspection.label
        if kind == "click" {
            if label.range(of: sendPattern, options: .regularExpression) != nil { return .send }
            if label.range(of: forwardPattern, options: .regularExpression) != nil { return .forward }
            if label.range(of: deletePattern, options: .regularExpression) != nil { return .delete }
            if label.range(of: purchasePattern, options: .regularExpression) != nil { return .purchase }
            if label.range(of: postPattern, options: .regularExpression) != nil { return .post }
            if inspection.tag == "a", WebMailSites.isMailHost(host), let target = URL(string: inspection.href),
               let targetHost = WebBrowserPolicy.normalizedHost(target.host), targetHost != WebBrowserPolicy.normalizedHost(host),
               target.scheme == "http" || target.scheme == "https" || (testScheme != nil && target.scheme == testScheme) {
                return .mailLink
            }
            if inspection.isSubmit { return .submit }
            return nil
        }
        return inspection.inForm ? .submit : nil
    }
}

// MARK: - 网页邮箱

enum WebMailSites {
    struct Provider: Sendable {
        let name: String
        let hosts: [String]
        let inboxURL: String
    }

    static let providers: [Provider] = [
        Provider(name: "QQ 邮箱", hosts: ["mail.qq.com", "wx.mail.qq.com", "exmail.qq.com"], inboxURL: "https://mail.qq.com/"),
        Provider(name: "163 邮箱", hosts: ["mail.163.com", "smail.163.com"], inboxURL: "https://mail.163.com/"),
        Provider(name: "126 邮箱", hosts: ["mail.126.com"], inboxURL: "https://mail.126.com/"),
        Provider(name: "yeah.net 邮箱", hosts: ["mail.yeah.net"], inboxURL: "https://mail.yeah.net/"),
        Provider(name: "iCloud 邮件", hosts: ["www.icloud.com", "icloud.com"], inboxURL: "https://www.icloud.com/mail/"),
        Provider(name: "Gmail", hosts: ["mail.google.com"], inboxURL: "https://mail.google.com/"),
        Provider(name: "Outlook 网页版", hosts: ["outlook.live.com", "outlook.office.com", "outlook.office365.com"], inboxURL: "https://outlook.live.com/mail/"),
        Provider(name: "新浪邮箱", hosts: ["mail.sina.com.cn", "m0.mail.sina.com.cn"], inboxURL: "https://mail.sina.com.cn/"),
        Provider(name: "搜狐邮箱", hosts: ["mail.sohu.com"], inboxURL: "https://mail.sohu.com/"),
        Provider(name: "阿里邮箱", hosts: ["mail.aliyun.com", "qiye.aliyun.com"], inboxURL: "https://mail.aliyun.com/"),
        Provider(name: "Yahoo 邮箱", hosts: ["mail.yahoo.com"], inboxURL: "https://mail.yahoo.com/"),
        Provider(name: "Proton Mail", hosts: ["mail.proton.me"], inboxURL: "https://mail.proton.me/")
    ]

    /// 这些站的登录页（邮箱首页里嵌的 iframe 或跳转过去的站）：看到就认为"没登录"。
    static let loginHosts: [String] = [
        "ptlogin2.qq.com", "xui.ptlogin2.qq.com", "ssl.ptlogin2.qq.com", "dl.reg.163.com", "reg.163.com", "reg.126.com",
        "idmsa.apple.com", "appleid.apple.com", "accounts.google.com", "login.live.com", "login.microsoftonline.com",
        "login.sina.com.cn", "passport.sohu.com", "login.aliyun.com", "account.aliyun.com", "login.yahoo.com", "account.proton.me"
    ]

    #if DEBUG
    /// 回归用：把假网页的主机当邮箱站（wxtest://mail/...）。发布版没有。
    nonisolated(unsafe) static var testMailHosts: Set<String> = []
    #endif

    static func isMailHost(_ host: String) -> Bool {
        let lowered = WebBrowserPolicy.normalizedHost(host) ?? ""
        #if DEBUG
        if testMailHosts.contains(lowered) { return true }
        #endif
        return providers.contains { $0.hosts.contains { lowered == $0 || lowered.hasSuffix("." + $0) } }
    }

    static func isLoginHost(_ host: String) -> Bool {
        let lowered = WebBrowserPolicy.normalizedHost(host) ?? ""
        return loginHosts.contains { lowered == $0 || lowered.hasSuffix("." + $0) }
    }

    static func providerName(for host: String) -> String? {
        let lowered = WebBrowserPolicy.normalizedHost(host) ?? ""
        return providers.first { $0.hosts.contains { lowered == $0 || lowered.hasSuffix("." + $0) } }?.name
    }

    /// 数据仓里的记录名是可注册域名（google.com、qq.com）；邮箱站的记录按这个认。只清缓存时用。
    static func recordBelongsToMail(_ displayName: String) -> Bool {
        let lowered = displayName.lowercased()
        #if DEBUG
        if testMailHosts.contains(lowered) { return true }
        #endif
        return providers.contains { $0.hosts.contains { host in host == lowered || host.hasSuffix("." + lowered) } }
    }

    /// 提示词里给模型看的清单。
    static var promptList: String {
        providers.map { "\($0.name) \($0.inboxURL)" }.joined(separator: "；")
    }

    /// 工具记录、档案里代替邮箱内容的占位。
    static let placeholderNote = "读了邮箱网页，内容按规定不保存"
    /// 邮箱站上模型填的字（web_page_act 的参数）落盘换成的占位（10-22 用户定）。
    static let hiddenArgumentsNote = "邮箱网页上填的字按规定不保存"
}

// MARK: - 发过的地址（只存加盐哈希）

/// 发邮件给"从没发过的地址"要问（就算这一类选了不再问）。为了不存邮件内容、也不存地址明文，只存 SHA-256(盐 + 小写地址)，
/// 盐 32 字节放钥匙串（和 API Key 不同的 service，清 API Key 不影响）。文件在 Application Support/Browser/sent-addresses.json。
@MainActor
final class BrowserSentAddressStore {
    static let shared = BrowserSentAddressStore()

    private static let keychainService = "Wenxia.Browser"
    private static let keychainAccount = "sent-address-salt"
    private var hashes: Set<String>?
    private var salt: Data?

    var count: Int {
        loadIfNeeded()
        return hashes?.count ?? 0
    }

    func isKnown(_ address: String) -> Bool {
        loadIfNeeded()
        guard let hashes, let salt else { return false }
        return hashes.contains(Self.hash(address, salt: salt))
    }

    func remember(_ addresses: [String]) {
        loadIfNeeded()
        guard !addresses.isEmpty, let salt else { return }
        var set = hashes ?? []
        for address in addresses { set.insert(Self.hash(address, salt: salt)) }
        hashes = set
        save()
    }

    func clear() {
        hashes = []
        save()
    }

    private static func hash(_ address: String, salt: Data) -> String {
        let normalized = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var input = salt
        input.append(Data(normalized.utf8))
        return SHA256.hash(data: input).lowercaseHex
    }

    private var fileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("Browser", isDirectory: true).appendingPathComponent("sent-addresses.json")
    }

    private func loadIfNeeded() {
        if salt == nil { salt = loadOrCreateSalt() }
        guard hashes == nil else { return }
        if let data = try? Data(contentsOf: fileURL),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let list = object["hashes"] as? [String] {
            hashes = Set(list)
        } else {
            hashes = []
        }
    }

    private func save() {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let payload: [String: Any] = ["hashes": Array(hashes ?? []).sorted()]
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func loadOrCreateSalt() -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data, data.count == 32 {
            return data
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let data = Data(bytes)
        var addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecValueData as String: data
        ]
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(addQuery as CFDictionary, nil)
        return data
    }
}
