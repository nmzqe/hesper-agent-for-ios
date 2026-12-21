// 2026-10-21（问题清单第 52 条，浏览器"你来接手"这一轮）：浏览器和用户之间的几种交互的定义——
// 哪些步骤必须用户自己来（没有"始终"）、哪些动作默认问一声（可选"这一类以后不再问"）、网页邮箱有哪些站、
// （"发过的地址"记录第 237 条删掉了）。浏览器本体在 WebBrowserTool.swift，接手界面在 Views/WebBrowserTakeoverController.swift。
//
// 思路借了本地 OpenMinis 的"接手"（模型暂停、用户自己操作、交还后把页面给模型）；不同的是：这里会自动认出密码、付款、
// 验证码这些步骤强制停下，用户点卡片才进接手界面；不备份 cookie、没有塞 cookie 的工具；挡唤起别的 App 只用公开接口。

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
    /// 第 237 条起不再走"这一类以后不再问"（全局）：邮件里的链接改成单独的询问（WebBrowserAsk.Kind.mailLink），只能"本次对话允许"。
    /// 留着这个值是为了读得懂旧设置（以前勾过的），设置页不再列出。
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
        /// 危险动作：允许 / 允许且这一类以后不再问 / 不允许。`mustAsk` 为 true 时（第 237 条起：网页邮箱里发送、页面上找到邮箱地址的发送）
        /// 就算选过"不再问"也问，弹框里也没有"不再问"。
        case action(BrowserActionCategory, mustAsk: Bool)
        /// 网页要唤起别的 App：每次都问，没有"不再问"。
        case openApp
        /// 这次对话里第一次打开纯数字地址或 .local 这类本地名字（10-22 用户定）：强制问一次，没有"不再问"；同意后同一地址这次对话不再问。
        case numericHost
        /// 第 237 条第 4 条：互联网网页自己要跳进局域网地址，或 AI 要开这种被拦过的地址。允许 / 本次对话允许，不再询问 / 拒绝。
        case localRedirect
        /// 第 237 条第 6 条：在网页邮箱里要离开邮箱去别的网站（点了邮件里的链接），或 AI 要开邮件页面上出现过的网站。
        /// 允许 / 本次对话允许，不再询问 / 拒绝；没有全局的"不再问"。
        case mailLink
    }
    let kind: Kind
    let title: String
    let message: String
    /// 条上的醒目提示（10-22 下午用户定：这次对话用过局域网沙箱之后，在互联网网页上的询问都加一行"AI 打开过局域网页面，请核实"）。
    var warning: String? = nil
    /// 询问卡的大标题（一句问话）和灰框里的内容（10-22 晚改成 Claude 问答卡的样子）。
    var question: String = ""
    var detail: String = ""
    /// 第 237 条：询问卡"详细信息"里 App 解析的部分。
    var detailItems: [AskDetailItem] = []
}

/// 第 237 条第 7 条：接手时网页弹的框是谁弹的（苹果给的弹框来源，网页改不了）。弹框上面 App 的提醒框用。
struct WebPageDialogSource: Sendable, Equatable {
    /// 站名（带非默认端口）；拿不到就是协议名或"未知"。
    let host: String
    /// 是网页里嵌着的别的网站（iframe）弹的。
    let embedded: Bool

    /// 提醒框第一行（用户 11-19 定的样子）。
    var bannerTitle: String {
        embedded ? "下面的弹框是网页里嵌着的 \(host) 弹的，不是 App 的。" : "下面的弹框是网页 \(host) 弹的，不是 App 的。"
    }

    static let bannerDetail = "请谨慎判断。"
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
    /// 第 255 条：打开了"完全权限"，危险动作里不是必问（`mustAsk`）的都不问。
    var browserFullPermission: Bool { get }
    func browserRememberSkip(_ category: BrowserActionCategory)
    /// 第 317 条：网页里点出来的下载下完了，按"网页下载"这组工具权限问用户存不存（和 web_page_download 同一组、同样的选项）。
    /// 返回 false＝不存（没同意、点了停止）。
    func browserDownloadPermission(sessionID: UUID, title: String, detail: String, detailItems: [AskDetailItem]) async -> Bool
    /// 第 329 条：子代理在网页上提交、发送这类动作（不管权限怎么设），先给主 AI 审。不是子代理返回 nil（照原来）。
    /// 返回 (同意没有, 理由)。
    func browserSubagentReview(sessionID: UUID, toolCallID: String?, intent: String, detail: String) async -> (allowed: Bool, reason: String)?
}

extension WebBrowserHost {
    /// 不是聊天那边（回归里的假宿主）：不审。
    func browserSubagentReview(sessionID: UUID, toolCallID: String?, intent: String, detail: String) async -> (allowed: Bool, reason: String)? {
        nil
    }
}

// MARK: - 认动作、认步骤（纯函数，回归直接测）

enum BrowserStepClassifier {
    /// 页面脚本 inspect 返回的一步的信息。
    struct Inspection: Sendable {
        var tag = ""
        var type = ""
        var label = ""
        /// 第 237 条（红队查出）：按钮上的字以外的说明（aria-label、title、按钮的 value、CSS 加的字），只拿来认付款按钮。
        var extraLabels: [String] = []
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
            extraLabels = ((object["extraLabels"] as? [Any]) ?? []).compactMap { $0 as? String }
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
    /// 第 237 条（11-18，Fable 查出、用户同意"可以 一定要仔细谨慎"）：原来要整句一字不差（^…$），"立即支付 ¥99""微信支付"认不出。
    /// 改成按钮文字（20 字以内）里**包含**支付、付款、付费，或英文单词 pay、"confirm/make/submit/complete payment"就停下交给用户，宁可多停。
    /// "Payment history"这类只带 payment 的不算（以前定的）；长文字链接（文章里的"如何支付学费……"）不看。
    /// 第 237 条（11-19 红队查出）：繁体也认（付費、傳送、刪除、轉寄……）。
    private static let payButtonPattern = "(?i)(支付|付款|付费|付費|\\bpay\\b|\\b(confirm|make|submit|complete) (a )?payment\\b)"
    /// 第 237 条（11-19 红队查出）：原来按"20 个字符"算，"Confirm and pay $1,299.00"超了就不看。改成只数"字"：
    /// 中文一个字算 1，英文一个词算 2，数字、金额、标点、空格不算；还是 20 以内才看（长文字链接不看）。
    private static let payButtonMaxUnits = 20
    private static let purchasePattern = "(?i)(立即购买|购买|購買|下单|下單|提交订单|提交訂單|去结算|结算|結算|结账|結帳|立即预订|立即預訂|\\bbuy\\b|\\bbuy now\\b|\\bcheckout\\b|\\bplace (your )?order\\b|\\border now\\b|\\bpurchase\\b)"
    private static let sendPattern = "(?i)(发送|发 送|发出|傳送|發送|發出|寄出|\\bsend\\b)"
    private static let forwardPattern = "(?i)(转发|轉發|轉寄|\\bforward\\b)"
    private static let deletePattern = "(?i)(删除|刪除|移到废纸篓|移至废纸篓|彻底删除|永久刪除|移至垃圾桶|移到垃圾桶|\\bdelete\\b|\\btrash\\b|\\bremove\\b|\\bdiscard\\b)"
    private static let postPattern = "(?i)(发帖|发布|发表|發帖|發佈|發布|發表|投稿|\\bpost\\b|\\bpublish\\b|\\btweet\\b|\\bsubmit post\\b)"

    /// 按钮上的字先统一再认：全角换半角（Ｐａｙ → Pay）、去掉零宽字符和软连字符这类看不见的字符（Pa​y → Pay）、空白并成一个空格。
    static func normalizedLabel(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping
        var visible = String.UnicodeScalarView()
        visible.append(contentsOf: folded.unicodeScalars.filter { $0.properties.generalCategory != .format })
        return String(visible).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 按钮文字有多"长"：中文等一个字算 1，英文一个词算 2；数字、符号、标点、空格不算。
    static func labelUnits(_ text: String) -> Int {
        var units = 0
        var inLatinWord = false
        for scalar in text.unicodeScalars {
            let isLatinLetter = (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x61 && scalar.value <= 0x7A)
            if isLatinLetter {
                if !inLatinWord { units += 2 }
                inLatinWord = true
                continue
            }
            inLatinWord = false
            if scalar.properties.isAlphabetic { units += 1 }
        }
        return units
    }

    /// 看起来是付款按钮：按钮上的字，或者 aria-label、title、value、CSS 加的字，任何一个统一后在 20 以内、又带着付款的词。
    static func looksLikePayButton(_ inspection: Inspection) -> Bool {
        ([inspection.label] + inspection.extraLabels).contains { text in
            let label = normalizedLabel(text)
            return !label.isEmpty && labelUnits(label) <= payButtonMaxUnits && label.range(of: payButtonPattern, options: .regularExpression) != nil
        }
    }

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
            if looksLikePayButton(inspection) { return .payButton }
            if inspection.tag == "input", meta.range(of: cardPattern, options: .regularExpression) != nil { return .payment }
            return nil
        default:
            return nil
        }
    }

    /// 这一步属于哪类要问的动作（只看 click / press_enter）。`testScheme`：回归的假网页协议，当作 http 看。
    static func category(kind: String, inspection: Inspection, host: String, testScheme: String? = nil) -> BrowserActionCategory? {
        guard kind == "click" || kind == "press_enter" else { return nil }
        let label = normalizedLabel(inspection.label)
        if kind == "click" {
            if label.range(of: sendPattern, options: .regularExpression) != nil { return .send }
            if label.range(of: forwardPattern, options: .regularExpression) != nil { return .forward }
            if label.range(of: deletePattern, options: .regularExpression) != nil { return .delete }
            if label.range(of: purchasePattern, options: .regularExpression) != nil { return .purchase }
            if label.range(of: postPattern, options: .regularExpression) != nil { return .post }
            // 第 237 条第 6 条：邮件里的链接不在这里认了（原来只认点 <a>，抄网址用 open 开、按钮跳走都漏掉）；
            // 改成在跳转那一刻看（WebBrowserTool 的 mailExitRequest）和 open 时对邮件页面上出现过的网站（mailSeenSites）。
            if inspection.isSubmit { return .submit }
            return nil
        }
        // 第 237 条中5（Fable 查出）：原来只有表单里的回车算"提交"，表单外的聊天框、评论框按回车发出去不问。
        // 改成除了搜索框，按回车一律算"提交"（登录过的网站上问用户）；表单里的搜索框也不再问（用户 11-18 同意）。
        return isSearchField(inspection) ? nil : .submit
    }

    /// 搜索框：输入框类型是 search，或名字、id、提示文字、role、回车键提示里有 search / 搜索。按回车不算"可能发出去"。
    static func isSearchField(_ inspection: Inspection) -> Bool {
        inspection.type == "search" || inspection.meta.range(of: searchFieldPattern, options: .regularExpression) != nil
    }

    private static let searchFieldPattern = "(?i)(search|搜索|搜尋)"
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
        Provider(name: "Proton Mail", hosts: ["mail.proton.me"], inboxURL: "https://mail.proton.me/"),
        // 第 237 条第 6 条（11-19 补的，每个都上网核实过：浏览器打开看落到哪、或官方帮助页写的地址）。
        // 沃邮箱（mail.wo.cn 返回 504）、Naver（打不开、没搜到官方说明）没核实上，没加。
        Provider(name: "139 邮箱", hosts: ["mail.10086.cn"], inboxURL: "https://mail.10086.cn/"),
        Provider(name: "189 邮箱", hosts: ["mail.189.cn", "webmail30.189.cn"], inboxURL: "https://mail.189.cn/"),
        Provider(name: "网易企业邮箱", hosts: ["qiye.163.com"], inboxURL: "https://qiye.163.com/login/"),
        Provider(name: "263 企业邮箱", hosts: ["mail.263.net"], inboxURL: "https://mail.263.net/"),
        Provider(name: "Zoho Mail", hosts: ["mail.zoho.com"], inboxURL: "https://mail.zoho.com/"),
        Provider(name: "Fastmail", hosts: ["app.fastmail.com"], inboxURL: "https://app.fastmail.com/"),
        Provider(name: "AOL 邮箱", hosts: ["mail.aol.com"], inboxURL: "https://mail.aol.com/"),
        Provider(name: "Yandex Mail", hosts: ["mail.yandex.com"], inboxURL: "https://mail.yandex.com/")
    ]

    /// 这些站的登录页（邮箱首页里嵌的 iframe 或跳转过去的站）：看到就认为"没登录"。
    static let loginHosts: [String] = [
        "ptlogin2.qq.com", "xui.ptlogin2.qq.com", "ssl.ptlogin2.qq.com", "dl.reg.163.com", "reg.163.com", "reg.126.com",
        "idmsa.apple.com", "appleid.apple.com", "accounts.google.com", "login.live.com", "login.microsoftonline.com",
        "login.sina.com.cn", "passport.sohu.com", "login.aliyun.com", "account.aliyun.com", "login.yahoo.com", "account.proton.me",
        "login.aol.com"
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

    /// 第 237 条第 6 条：还在邮箱里面（邮箱站自己、它的登录页）。跳到别处就算"离开邮箱"，要先问用户。
    /// 不按"同一个大域名"放宽：sites.google.com、docs.qq.com 这类和邮箱同一家的站，也常被拿来放钓鱼页。
    static func isInsideMailbox(_ host: String) -> Bool {
        isMailHost(host) || isLoginHost(host)
    }

    /// 按整个网址看还在不在邮箱里面（跳转、打开、读文件时用）。比只看网站多两条（11-19 红队查出）：
    /// - 登录页带着"登录完去哪"（redirect_uri、continue……）指向邮箱以外的，算离开邮箱：邮件里放一个"给某应用授权"的登录页链接，是常见的骗授权手法。
    /// - iCloud 网页版的邮件在 www.icloud.com/mail，同一个站上还有共享相册、云盘分享、快捷指令，只有首页和 /mail 算邮箱里面。
    static func isInsideMailbox(_ url: URL) -> Bool {
        guard let host = WebBrowserPolicy.normalizedHost(url.host), isInsideMailbox(host) else { return false }
        if isLoginHost(host) {
            return wrappedTargets(url).allSatisfy { isInsideMailbox(WebBrowserPolicy.normalizedHost($0.host) ?? "") }
        }
        if host == "www.icloud.com" || host == "icloud.com" {
            let path = url.path.lowercased()
            return path.isEmpty || path == "/" || path.hasPrefix("/mail")
        }
        return true
    }

    /// 跳转地址是不是邮箱那一家自己的（google.com/url?q=…、mail.qq.com 的安全提示页、Outlook 的 safelinks）：
    /// 是的话卡片上写它套着的真正目的地；别的网站参数里写的网址不可信，卡片上写它自己（11-19 红队查出：evil.com/?q=https://www.google.com/ 冒充）。
    static func isProviderWrapper(_ host: String, mailHost: String) -> Bool {
        let lowered = WebBrowserPolicy.normalizedHost(host) ?? ""
        return isInsideMailbox(lowered) || siteKey(lowered) == siteKey(mailHost) || lowered.hasSuffix(".safelinks.protection.outlook.com")
    }

    /// 网站的"大名"（去掉 www、子域，只留可注册的那一段）：evil.com、evil.com.cn。拿来比"邮件页面上出现过的网站"。
    /// 不查公共后缀表，常见的两段后缀（com.cn、co.uk 这类）单独认；IP、本地名字原样。
    static func siteKey(_ host: String) -> String {
        let lowered = WebBrowserPolicy.normalizedHost(host) ?? ""
        if WebBrowserPolicy.numericHost(lowered) != nil || !lowered.contains(".") { return lowered }
        let labels = lowered.split(separator: ".").map(String.init)
        guard labels.count > 2 else { return lowered }
        let secondLevel = labels[labels.count - 2]
        let twoPartSuffix = labels[labels.count - 1].count == 2 && ["com", "net", "org", "gov", "edu", "co", "ac", "or", "ne"].contains(secondLevel)
        return labels.suffix(twoPartSuffix ? 3 : 2).joined(separator: ".")
    }

    /// 邮件页面上出现过的网站（链接、图片地址里的，链接里套着的跳转目标，正文里写着的网址和域名、邮件地址的域名），都换成 `siteKey`；
    /// 邮箱自己、登录页和邮箱那一家的大名（google.com、qq.com，页面上到处是它自己的链接）不算。
    /// 只在内存里给这次对话用（WebBrowserTool.mailSeenSites），不存盘。
    static func linkedSites(text: String, links: [String], mailHost: String) -> Set<String> {
        var hosts: [String] = []
        for source in links + [text] {
            let decoded = source.removingPercentEncoding ?? source
            for candidate in Set([source, decoded]) {
                hosts += captures(of: urlHostRegex, in: candidate)
            }
        }
        hosts += captures(of: bareDomainRegex, in: plainDomainText(text))
        let ownSite = siteKey(mailHost)
        var sites: Set<String> = []
        for host in hosts {
            let withoutUser = host.split(separator: "@").last.map(String.init) ?? host
            let withoutPort = withoutUser.split(separator: ":").first.map(String.init) ?? withoutUser
            let normalized = WebBrowserPolicy.normalizedHost(withoutPort) ?? ""
            guard !normalized.isEmpty, !isInsideMailbox(normalized) else { continue }
            // 邮箱那一家自己的别的站（sites.google.com、docs.qq.com）按完整网站名记，不按大名（11-19 红队查出：原来整个跳过，抄这种链接直接开不问）。
            let site = siteKey(normalized)
            sites.insert(site == ownSite ? normalized : site)
        }
        return sites
    }

    private static func captures(of regex: NSRegularExpression, in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            let group = match.numberOfRanges > 1 ? match.range(at: 1) : match.range
            return Range(group, in: text).map { String(text[$0]) }
        }
    }

    /// 正文里的域名先统一：全角点、句号换成点，去掉零宽字符这类看不见的字符（evil。com、ev​il.com）。
    private static func plainDomainText(_ text: String) -> String {
        var visible = String.UnicodeScalarView()
        visible.append(contentsOf: text.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
            if scalar.properties.generalCategory == .format { return nil }
            return ["。", "．", "｡"].contains(Character(scalar)) ? "." : scalar
        })
        return String(visible)
    }

    /// 网址里的主机：协议://[用户@]主机[:端口]（http、https 以外的协议也认，回归的假网页是 wxtest://）。
    nonisolated(unsafe) private static let urlHostRegex = try! NSRegularExpression(pattern: "(?i)[a-z][a-z0-9+.\\-]*://([^/?#\\s\"'<>\\\\]+)")
    /// 正文里不带 http 的域名（evil.com、www.evil.com.cn/xx、邮件地址的 @ 后面）：前后不能紧挨字母数字，中文前后可以。
    nonisolated(unsafe) private static let bareDomainRegex = try! NSRegularExpression(
        pattern: "(?i)(?<![a-z0-9\\-.])((?:[a-z0-9](?:[a-z0-9\\-]{0,61}[a-z0-9])?\\.)+(?:[a-z]{2,24}|xn--[a-z0-9\\-]{1,59}))(?![a-z0-9\\-])")

    /// 邮件里的链接常常先经过一个跳转地址（google.com/url?q=…、mail.qq.com 的安全提示页 gourl=…、Outlook 的 safelinks url=…）：
    /// 卡片上要写真正要去的网站，就从参数里把套着的网址找出来。找不到返回 nil。
    static func wrappedTarget(_ url: URL) -> URL? {
        wrappedTargets(url).first
    }

    /// 参数里套着的所有网址（登录页的 redirect_uri、continue、done 也算）。
    static func wrappedTargets(_ url: URL) -> [URL] {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return [] }
        let keys: Set<String> = ["q", "url", "u", "target", "gourl", "link", "redirect", "redirect_url", "redirect_uri", "to", "dest", "destination",
                                 "continue", "next", "done", "return_url", "returnurl", "return_to", "s_url", "success_url"]
        return items.compactMap { item in
            guard keys.contains(item.name.lowercased()), let value = item.value, let inner = URL(string: value),
                  let scheme = inner.scheme?.lowercased(), scheme == "http" || scheme == "https", inner.host != nil else { return nil }
            return inner
        }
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

    /// 工具记录、档案里代替邮箱内容的占位。第 311 条（12-02）起不再新写，只有以前的记录里有（步骤详情照旧认它）。
    static let placeholderNote = "读了邮箱网页，内容按规定不保存"
    /// 邮箱站上模型填的字（web_page_act 的参数）落盘换成的占位（10-22 用户定）。第 311 条起同样不再新写。
    static let hiddenArgumentsNote = "邮箱网页上填的字按规定不保存"
}

// MARK: - 旧的"发过的地址"记录（第 237 条删掉）

/// 第 237 条（11-18 用户："我们还记录发送的邮件记录吗 不好吧""不要说你发过什么的 不要涉及到记录 就告诉他发到哪 自己确认就行""删"）：
/// 原来为了判断"第一次发给某个地址"，在本机存收件地址的加盐哈希（文件 Application Support/Browser/sent-addresses.json，盐在钥匙串）。
/// 现在不记了：网页邮箱里每次发送都问、卡片上写发给谁。升级上来的手机在启动时把旧文件和盐删掉。
enum LegacySentAddressRecord {
    static func remove() {
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let file = support.appendingPathComponent("Browser", isDirectory: true).appendingPathComponent("sent-addresses.json")
            if FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.removeItem(at: file) }
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Wenxia.Browser",
            kSecAttrAccount as String: "sent-address-salt"
        ]
        SecItemDelete(query as CFDictionary)
    }
}
