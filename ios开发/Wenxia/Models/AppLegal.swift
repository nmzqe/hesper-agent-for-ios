import Foundation
import UIKit

/// 第 115 条（2026-10-30 用户："直接开机的时候做一个协议阅读得了"）：第一次打开 App 先读《用户协议》《隐私政策》，勾选并点同意才建主界面；
/// 设置 → 隐私与协议里能撤回。存的是同意过的版本号：政策有实质变化时把 `currentVersion` 加一，所有人重新同意一次。
/// 第 138 条（11-01）：加了第三份《后台保活说明》、隐私政策补了定位和通知，版本 1 → 2。
/// 第 173 条（11-11，苹果要求去掉后台定位后用户定"先不做保活了"）：拿掉定位保活和《后台保活说明》，两份协议写明"只提供软件、不提供互联网信息服务"，
/// 隐私政策补 OpenAI 后台模式在服务商那边暂存回答，版本 2 → 3。
/// 第 179 条（11-12）：OpenAI 后台模式去掉，隐私政策删掉那段（少了一项处理，不用重新同意），版本仍是 3。
/// 第 202 条（11-15）：为 App 备案设立网站 example.com，两份协议改掉"未设立服务器""不提供互联网信息服务"，
/// 隐私政策补本网站的访问日志（多了一项处理），版本 3 → 4。
/// 第 222 条（11-17）：备案改成只备 App、不备网站，两份协议删掉网站和它的访问日志（少了一项处理，照第 179 条的先例不用重新同意），版本仍是 4。
/// 第 264 条（11-25 App 备案通过，用户："你先改协议啥的"）：两份协议换成备案后的版本（`备案/协议草稿/` 两轮审核后的定稿）：
/// 隐私政策补"本地网络"权限（多了一项）、写备案号和备案关联域名、内购一次性解锁不含额度、相机麦克风说准；
/// 用户协议补 AI 风险与免责（含"完全权限"）、行为规范。照第 202 条的先例，版本 4 → 5，所有人重新同意一次。
/// 第 335 条（12-14，2.0）：两份协议补 SSH（连你的服务器、存什么发什么、加密算法、核对指纹、防爆破、风险）和子代理（可能发到别的配置），
/// 多了接收方和处理，版本 5 → 6，所有人重新同意一次。
enum PrivacyConsent {
    static let versionKey = "privacyConsent.agreedVersion"
    static let dateKey = "privacyConsent.agreedAt"
    static let currentVersion = 6

    /// 第 264 条（11-25 备案号下来，用户："我说放里面就行了别放网站了"）：App 备案号，"关于"页显示（只放号、不放查询网站链接）；
    /// 两份协议里写的是同一个号，legal 回归核对两边一致。
    static let icpFilingNumber = "<备案号>"

    static var isGranted: Bool {
        UserDefaults.standard.integer(forKey: versionKey) >= currentVersion
    }

    static var agreedAt: Date? {
        UserDefaults.standard.object(forKey: dateKey) as? Date
    }

    static func grant() {
        UserDefaults.standard.set(Date(), forKey: dateKey)
        UserDefaults.standard.set(currentVersion, forKey: versionKey)
    }

    static func withdraw() {
        UserDefaults.standard.removeObject(forKey: dateKey)
        UserDefaults.standard.set(0, forKey: versionKey)
    }

    /// 先《用户协议》后《隐私政策》，同意页、设置页都按这个顺序列。（11-01 第 138 条加过第三份《后台保活说明》，11-11 第 173 条随定位保活一起拿掉。）
    enum Document: String, CaseIterable, Identifiable {
        case userAgreement = "user-agreement"
        case privacyPolicy = "privacy-policy"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .privacyPolicy: return "隐私政策"
            case .userAgreement: return "用户协议"
            }
        }

        /// 原文在 App 包 Legal/ 里（Markdown 的一小部分写法：# 标题、## / ### 小标题、- 列表、**加粗**）；上架用的网页版也从这几份生成。
        var text: String {
            guard let url = Bundle.main.url(forResource: rawValue, withExtension: "md", subdirectory: "Legal"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else {
                return "没有找到\(title)文件。"
            }
            return text
        }
    }
}

/// 第 114 条：开源声明。清单和原文在 App 包 OpenSourceNotices/ 里（notices.json + 每项一个文件夹），
/// 由 ios开发/scripts/oss-notices/ 按各库官方发布包生成；只收许可证要求附声明的。
struct OpenSourceNotice: Decodable, Identifiable, Hashable {
    struct File: Decodable, Hashable {
        let title: String
        let path: String
        let note: String?
    }

    let id: String
    let name: String
    let version: String
    let group: String
    let license: String
    let copyright: String?
    let source: String
    /// 主要组件写一两个词的用途；随附依赖、工具链为空（用户 10-30："不用说开源库用在哪吧 就算用简单的讲一下就行"）。
    let usage: String?
    let bundledIn: [String]
    let versionNote: String?
    let files: [File]

    /// 第 142 条：许可证一栏里出现的、App 带了中文参考译文的几种，按在这栏里出现的先后排（"MIT 或 NCSA" 先 MIT 后 NCSA）。
    var translatedLicenseIDs: [String] {
        OpenSourceNoticeCatalog.translatedLicenses
            .compactMap { id in license.range(of: id).map { (id, $0.lowerBound) } }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }
}

struct OpenSourceNoticeCatalog: Decodable {
    struct Group: Decodable, Hashable {
        let id: String
        let title: String
    }

    let updated: String
    let groups: [Group]
    let components: [OpenSourceNotice]

    static let directory = "OpenSourceNotices"

    static let shared: OpenSourceNoticeCatalog? = {
        guard let url = Bundle.main.url(forResource: "notices", withExtension: "json", subdirectory: directory),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(OpenSourceNoticeCatalog.self, from: data)
    }()

    /// 第 142 条（11-01 用户："最好给正规文本 英文也行 然后可以附加中文翻译"）：清单里用到的几种许可证的中文参考译文，
    /// 在 App 包 Legal/licenses/ 里，文件名是 SPDX 写法；写法同协议原文。英文原文仍以各组件自带的许可文件为准。
    static let translatedLicenses = ["Apache-2.0", "BSD-3-Clause", "BSD-2-Clause", "ISC", "Zlib", "NCSA", "MIT"]

    static func translation(of licenseID: String) -> String? {
        guard let url = Bundle.main.url(forResource: licenseID, withExtension: "md", subdirectory: "Legal/licenses") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    static func text(of file: OpenSourceNotice.File) -> String? {
        guard let root = Bundle.main.resourceURL else { return nil }
        let url = root.appendingPathComponent(directory).appendingPathComponent(file.path)
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

/// 常见问题（10-31 用户："还有qaq问题 你随便搞几个页面"）：原文在 App 包 Help/faq.md，从 产品说明.md「问题解答」整理，
/// 去掉了内部编号和日期。`## ` 是分组，`### ` 是问题，到下一个标题之前是回答（回答的写法同协议原文）。
struct HelpFAQ {
    struct Question: Identifiable, Hashable {
        let id: Int
        let title: String
        let answer: String
    }

    struct Group: Identifiable, Hashable {
        let id: Int
        let title: String
        let questions: [Question]
    }

    let groups: [Group]

    static let shared = HelpFAQ(text: {
        guard let url = Bundle.main.url(forResource: "faq", withExtension: "md", subdirectory: "Help"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return ""
        }
        return text
    }())

    init(text: String) {
        var groups: [Group] = []
        var groupTitle: String?
        var questions: [Question] = []
        var questionTitle: String?
        var answer: [String] = []
        var nextID = 0
        func closeQuestion() {
            if let title = questionTitle {
                let body = answer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                questions.append(Question(id: nextID, title: title, answer: body))
                nextID += 1
            }
            questionTitle = nil
            answer = []
        }
        func closeGroup() {
            closeQuestion()
            if let title = groupTitle, !questions.isEmpty {
                groups.append(Group(id: groups.count, title: title, questions: questions))
            }
            groupTitle = nil
            questions = []
        }
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                closeGroup()
                groupTitle = String(line.dropFirst(3))
            } else if line.hasPrefix("### ") {
                closeQuestion()
                questionTitle = String(line.dropFirst(4))
            } else if questionTitle != nil {
                answer.append(line)
            }
        }
        closeGroup()
        self.groups = groups
    }
}

/// 第 189 条（11-14 用户："设置里面加一个更新日志 和 版本号 现在发布的是1.0 后面每次发布新的都要写更新了哪些"）：
/// 原文在 App 包 Help/changelog.md。`## ` 是版本号（新的在上），下面到下一个 `## ` 是这一版改了什么（写法同协议原文）。
/// 发版时在最上面加一版，版本号和工程的 MARKETING_VERSION 一样（回归核对第一版就是 App 自己的版本号）。
struct ReleaseChangelog {
    struct Entry: Identifiable, Hashable {
        let version: String
        let notes: String
        var id: String { version }
    }

    let entries: [Entry]

    static let shared = ReleaseChangelog(text: {
        guard let url = Bundle.main.url(forResource: "changelog", withExtension: "md", subdirectory: "Help"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return ""
        }
        return text
    }())

    init(text: String) {
        var entries: [Entry] = []
        var version: String?
        var notes: [String] = []
        func close() {
            if let version {
                entries.append(Entry(version: version, notes: notes.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            version = nil
            notes = []
        }
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                close()
                version = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
            } else if version != nil {
                notes.append(line)
            }
        }
        close()
        self.entries = entries
    }
}

/// 第 273 条（11-28，1.7 起 iPhone、iPad 同一个 App；用户："改成ipad"）：给人看的字里写"手机"的地方，在 iPad 上换成"iPad"，
/// 中文和 iPad 之间留一个空格（"这台手机上" → "这台 iPad 上"）。iPhone 上原样不动。发给模型的提示、协议原文不走这里。
@MainActor
enum DeviceWording {
    static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    static func local(_ text: String) -> String {
        isPad ? padText(text) : text
    }

    /// 换字本身（不看设备，回归里直接测）。
    nonisolated static func padText(_ text: String) -> String {
        func isHan(_ c: Character?) -> Bool {
            guard let v = c?.unicodeScalars.first?.value else { return false }
            return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
        }
        var out = ""
        var rest = Substring(text)
        while let r = rest.range(of: "手机") {
            out += rest[..<r.lowerBound]
            if isHan(out.last) { out += " " }
            out += "iPad"
            rest = rest[r.upperBound...]
            if isHan(rest.first) { out += " " }
        }
        out += rest
        return out
    }
}
