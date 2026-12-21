// 2026-10-21（问题清单第 52 条①②）：模型的代码执行工具 run_javascript，和聊天里的小部件（静态图 / 可交互）。
// 取代原来的 6 个数学工具（MathTooling.swift 已下线；旧对话里的数学记录仍按存下的状态文字显示）。
// 原型见 调研/JS工具原型-20261021/prototype/JSToolDefinition.swift。

import CryptoKit
import Foundation
import UIKit

/// 这一系列"高级功能"（代码执行、小部件、浏览器、搜旧对话）给用户看的名字集中在这里。
/// 10-21 用户"你先随便起一个"：先叫"Agent 模式"（App 里"智能工具"已经指记忆、查历史，再叫"工具"会撞名）；要改名只改这一处。
/// 询问卡"详细信息"里 App 解析的一条（第 237 条，11-18）：一句说明，下面可能跟一段全文（要填的字、完整网址、代码），全文不截断。
struct AskDetailItem: Equatable, Sendable {
    var title: String
    var body: String = ""
}

enum AdvancedTools {
    static let displayName = "Agent 模式"
    static let enableLabel = "开启" + displayName
    static let disableLabel = "关闭" + displayName
    /// 第 327 条（12-13 用户："我没有找到跨对话搜索文件夹的选项"）：原名"所有对话可读可编辑"，高级设置"文件"和 Agent 设置页各放一个。
    static let crossConversationFoldersTitle = "跨对话读写文件夹"
    static let crossConversationFoldersNote = "打开后，开着" + displayName + "的对话里 AI 也能查看、读写别的对话的文件夹；关着时每个对话只用自己的。读、改照样先按“" + displayName + "”里的权限问你。"
    /// 点输入栏按钮弹出的面板里那段说明（2026-10-21 用户："打开新的标识后出现一个简短说明 然后给你俩选项 打开 关闭"）。
    /// 也兼做"网页内容会发给模型"的提醒，不另弹第一次使用说明。加了新本事（邮件）要在这里补一句。
    /// 第 273 条：iPad 上"在手机上"说成"在 iPad 上"。
    @MainActor static var panelSummary: String { DeviceWording.local(panelSummaryText) }
    private static let panelSummaryText = "打开后，AI 可以在手机上运行代码、画图表和小部件，打开网页并在网页上点按（默认先问你；密码、付款、验证码永远由你自己输），在你登录过的网页邮箱里读信、发信，搜你以前的对话，读写这个对话的文件夹（你发的附件原文件会放进去，读、改、删前先问你），在系统“提醒事项”里查看、新建、修改、删除提醒，定闹钟（iOS 26 起；这两样每次动之前先问你），连接你在设置里添加的服务器运行命令（默认先问你，明显只读的查看命令除外），较大的任务可以分给几个子代理同时做。网页、邮件、文件、提醒和命令输出的内容会发给模型，并和 AI 的回答一样存在这个对话里。"
    /// "完全权限"（第 255 条，11-24 用户："好就这样 就按照当前的ui做 就算b"）的字都在这里。
    /// "仍需询问"那几条要和代码里照旧弹的卡对得上：网页邮箱里发送 / 发往页面上的邮箱地址（`mustAsk`）、邮件里的链接（`.mailLink`）、
    /// 互联网网页跳进局域网（`.localRedirect`）和用过局域网网页后再动互联网网页（`ChatStore` 的局域网后再问）、
    /// 第一次开数字地址或局域网设备名（`.numericHost`）、网页要打开别的 App（`.openApp`）。
    static let fullPermissionTitle = "完全权限"
    static let fullPermissionSubtitle = "大部分工具直接执行，部分操作仍需确认"
    static let fullPermissionFooterOff = "打开前需阅读说明。"
    static let fullPermissionFooterOn = "已打开。这几样仍会询问：\(fullPermissionStillAsksShort)。"
    static let fullPermissionGroupValue = "完全权限"
    static let fullPermissionPanelLine = "完全权限已打开"
    static let fullPermissionIntro = "打开后，Agent 模式下的大部分工具将直接执行，不再逐项询问；“仍需询问”所列操作除外。"
    static let fullPermissionNoLongerAsks = [
        "运行代码",
        "网页中的点按、填写、下单",
        "网页文件的下载与上传",
        "对话文件夹中文件的读取、写入与删除",
        "搜索历史对话、读取附件",
        "提醒事项与闹钟的查看、新建、修改与删除",
        "在 SSH 服务器上运行命令"
    ]
    static let fullPermissionStillAsks = [
        "在 SSH 服务器上运行高危命令（删除整个目录、格式化、关机重启等），除非在工具权限中将“SSH 高危命令”设为始终",
        "打开邮件中的链接",
        "互联网网页跳转到局域网地址，或用过局域网网页后再操作互联网网页",
        "首次访问数字地址或局域网设备名",
        "网页请求打开其他 App",
        "SSH 服务器指纹变化"
    ]
    static let fullPermissionUserOnly = ["输入密码、银行卡号、验证码", "付款"]
    static let fullPermissionRisks = [
        "网页、邮件或文件中可能含有诱导 AI 执行操作的内容，App 内置的防护无法完全避免此类风险。",
        "App 无法确认你所用模型的来源与安全性。经第三方中转服务接入的模型，其回复可能被改动；缺少安全防护的模型，可能不遵守内置防护，执行与你意图不符的操作。",
        "请仅在信任当前任务和所用模型时打开。可随时关闭，关闭后恢复此前各项权限设置。"
    ]
    /// 第 333 条（12-15）：工具权限页 SSH 高危命令那一行，不受完全权限影响；说明用书面、简短的说法（用户："说明不要太口语化 简单说 说明白就行"）。
    /// 第 346 条：Agent 模式页里随时能再看完全权限说明的那一行。
    static let fullPermissionNoticeRowTitle = "完全权限说明"
    static let sshHighRiskRowTitle = "SSH 高危命令"
    static let sshHighRiskRowNote = "删除目录、格式化、关机重启等，不受完全权限影响"
    static let toolPermissionsFooterOn = "已打开完全权限，以上工具直接执行，“SSH 高危命令”除外。输入密码、银行卡号、验证码及付款仍由你本人完成；网页请求打开其他 App、SSH 服务器指纹变化时仍会询问。关闭完全权限后，各项恢复原设置。"
    static let toolPermissionsFooterOff = "询问：每次使用前确认（“读附件”每个对话确认一次，SSH 明显只读的查看命令不确认）。始终：直接使用，仅首次使用时确认。输入密码、银行卡号、验证码及付款始终由你本人完成；网页请求打开其他 App、SSH 服务器指纹变化时每次询问。以上工具仅在对话中打开“\(displayName)”时可用。"
    /// 说明页"打开"按钮要等几秒才能点（用户："强制阅读5s"）。
    static let fullPermissionReadSeconds = 5

    /// 输入栏按钮的图标（原来数学计算是 `function`）。
    static let composerSystemImage = "chevron.left.forwardslash.chevron.right"

    /// 工具权限分组（2026-10-21 第 52 条④，用户定两档"询问 / 始终"，每组一个设置项）。
    enum PermissionGroup: String, CaseIterable, Identifiable, Codable, Sendable {
        case javaScript
        case browser
        /// 第 184 条（11-13 用户："上网的工具应该继续放开 可以上传/下载文件 但仅限于当前的虚拟文件夹内"）：
        /// 网页文件存进这个对话的文件夹、把这个对话文件夹里的文件传到网页上，各一组，默认都是"询问"。
        case webDownload
        case webUpload
        case conversationSearch
        /// 读用户自己放进这个对话文件夹的文件（第 83 条：开着 Agent 时附件不解析、原文件放进文件夹，AI 要读得用工具）：
        /// "询问"时每个对话第一次读问一次，询问卡上点"允许"这个对话就不再问。
        case userFiles
        /// 对话文件夹（第 81 条，用户："读写删前先问"），读和改分两组，默认都是"询问"。
        case fileRead
        case fileWrite
        /// 系统"提醒事项"、闹钟（第 116、117 条，10-30 用户："老规矩询问一次 可以选择永久不在询问"），默认都是"询问"。
        case reminders
        case alarms
        /// 第 329 条（2.0）：在服务器上跑命令（SSH），默认每条先问；权限放在 设置 → Agent 模式 → SSH 那一页。
        case ssh

        var id: String { rawValue }

        /// 设置里列出来的：闹钟只有 iOS 26 起有；SSH 的权限在 SSH 那一页，不在这张表里。
        static var visibleCases: [PermissionGroup] {
            allCases.filter { $0 != .alarms || PhoneTools.alarmsSupported }
        }

        var title: String {
            switch self {
            case .javaScript: return "代码执行"
            case .browser: return "浏览器"
            case .webDownload: return "网页下载"
            case .webUpload: return "网页上传"
            case .conversationSearch: return "搜旧对话"
            case .userFiles: return "读附件"
            case .fileRead: return "读文件"
            case .fileWrite: return "改文件"
            case .reminders: return "提醒事项"
            case .alarms: return "闹钟"
            case .ssh: return "SSH"
            }
        }

        /// 询问卡上点"允许"就算这个对话都允许（第 83 条，用户："就每次对话第一次问他一下"）。
        var allowCoversConversation: Bool { self == .userFiles }

        /// 这个工具属于哪一组；不是高级工具返回 nil（记忆、查历史这些不走权限弹框）。
        /// 文件工具按参数分组，这里只给最严的一组；问不问以 `group(for:)` 为准。
        static func group(forTool name: String) -> PermissionGroup? {
            if name == ToolDefinition.runJavaScript.name { return .javaScript }
            if name == ToolDefinition.webPageDownload.name { return .webDownload }
            if name == ToolDefinition.webPageUploadFile.name { return .webUpload }
            if ToolDefinition.webBrowserToolNames.contains(name) { return .browser }
            if ToolDefinition.conversationSearchToolNames.contains(name) { return .conversationSearch }
            if name == ToolDefinition.readFile.name || name == ToolDefinition.listFiles.name { return .fileRead }
            if ToolDefinition.fileToolNames.contains(name) { return .fileWrite }
            if name == ToolDefinition.manageReminders.name { return .reminders }
            if name == ToolDefinition.manageAlarms.name { return .alarms }
            if name == ToolDefinition.sshExec.name || name == ToolDefinition.sshJobs.name { return .ssh }
            return nil
        }

        /// 这一次调用要问哪一组（文件工具看参数：只看自己文件夹的清单不问，process_files 只读的算"读文件"；
        /// 只读这个对话里用户放的文件算"读你放的文件"，要知道是哪个对话，所以带 `sessionID`）。
        static func group(for toolCall: ToolCall, sessionID: UUID? = nil) -> PermissionGroup? {
            if ToolDefinition.fileToolNames.contains(toolCall.name) {
                return ConversationFileTool.permissionGroup(for: toolCall, sessionID: sessionID)
            }
            // 第 329 条：查后台任务（列出、看状态、看日志）只读，不问；停掉要问。
            if toolCall.name == ToolDefinition.sshJobs.name,
               toolCall.normalizedStringArgument(named: "action", limit: 10) != "stop" {
                return nil
            }
            // 12-14 用户"只读的不用管"：明显只读的查看命令（App 自己认，见 `SSHCommands.isPlainReadOnly`）等结果跑的不问。
            if toolCall.name == ToolDefinition.sshExec.name {
                let object = (try? JSONSerialization.jsonObject(with: Data(toolCall.argumentsJSON.utf8))) as? [String: Any]
                if (object?["mode"] as? String) != "background", let command = object?["command"] as? String,
                   SSHCommands.isPlainReadOnly(command) {
                    return nil
                }
            }
            // 第 97 条：运行代码时要读文件夹里的文件，按读文件那一组问（和 process_files 只读时一样）。
            if toolCall.name == ToolDefinition.runJavaScript.name {
                let reads = ConversationFileTool.readNames(of: toolCall)
                if !reads.isEmpty { return ConversationFileTool.readGroup(reads, sessionID: sessionID) }
            }
            return group(forTool: toolCall.name)
        }
    }

    /// 第 344 条：这次 ssh_exec 要跑的命令是高危的话，返回哪一类（见 `SSHCommands.highRiskReason`）；别的工具、不是高危返回 nil。
    static func sshHighRiskReason(for toolCall: ToolCall) -> String? {
        guard toolCall.name == ToolDefinition.sshExec.name,
              let object = (try? JSONSerialization.jsonObject(with: Data(toolCall.argumentsJSON.utf8))) as? [String: Any],
              let command = object["command"] as? String else { return nil }
        return SSHCommands.highRiskReason(command)
    }

    /// 第 344 条：完全权限打开时，设置里那一行下面直接写出哪几样仍会问（用户："要标注出来完全权限下部分仍会询问"）。
    static let fullPermissionStillAsksShort = "SSH 高危命令（删整个目录、格式化、关机重启这类）、服务器指纹变化、邮件里的链接、网页跳进局域网、第一次开数字地址、网页打开别的 App"
    /// 高危命令询问卡上 App 写的那行。
    static let sshHighRiskCardNote = "删整个目录、格式化、关机重启这类命令，开了完全权限也会单独问你。"

    /// 状态条、权限弹框用的动作名（"运行代码""打开网页"……）；不是高级工具返回 nil。
    static func actionName(forTool name: String) -> String? {
        if name == ToolDefinition.runJavaScript.name { return "运行代码" }
        if name == ToolDefinition.requestUserTakeover.name { return "请你接手" }
        if name == ToolDefinition.searchConversations.name { return "搜索旧对话" }
        if name == ToolDefinition.readConversation.name { return "读取旧对话" }
        if name == ToolDefinition.askUser.name { return "问你问题" }
        // 第 329 条子代理。
        if name == ToolDefinition.loadSubagentSkill.name { return "读取子代理技能" }
        if name == ToolDefinition.delegateTasks.name { return "派子代理" }
        if name == ToolDefinition.messageSubagent.name { return "给子代理发话" }
        if name == ToolDefinition.closeSubagents.name { return "关闭子代理" }
        if name == ToolDefinition.stopSubagents.name { return "停下子代理" }
        if name == ToolDefinition.askMain.name { return "问主 AI" }
        // 第 329 条 SSH。
        if name == ToolDefinition.loadSSHSkill.name { return "读取 SSH 技能" }
        if name == ToolDefinition.sshExec.name { return "在服务器上运行命令" }
        if name == ToolDefinition.sshJobs.name { return "查服务器上的后台任务" }
        if name == ToolDefinition.loadBrowserSkill.name { return "读取浏览器技能" }
        if name == ToolDefinition.loadHistorySkill.name { return "读取查记录技能" }
        if name == ToolDefinition.loadPhoneSkill.name { return "读取提醒和闹钟技能" }
        if name == ToolDefinition.readMemory.name { return "查看长期记忆" }
        if name == ToolDefinition.getCurrentTime.name { return "查时间" }
        if name == ToolDefinition.viewEarlierImage.name { return "查看压缩前的图片" }
        if name == ToolDefinition.manageReminders.name { return "管理提醒事项" }
        if name == ToolDefinition.manageAlarms.name { return "管理闹钟" }
        if let action = ConversationFileTool.actionName(forTool: name) { return action }
        return WebBrowserTool.actionName(forTool: name)
    }

    /// 权限弹框正文里，模型的说明之外还要让用户看到的细节：浏览器是要开的网址 / 要在哪个网站上做哪些动作。
    @MainActor
    static func permissionDetail(for toolCall: ToolCall, sessionID: UUID? = nil) -> String {
        if ToolDefinition.webBrowserToolNames.contains(toolCall.name) { return WebBrowserTool.shared.summary(for: toolCall, sessionID: sessionID) }
        if PhoneTools.toolNames.contains(toolCall.name) { return PhoneTools.permissionDetail(for: toolCall) }
        return ""
    }

    /// 询问条的第一行："AI 想打开：网址""AI 想在 某站 上：点…""AI 想运行代码"。
    @MainActor
    static func askTitle(for toolCall: ToolCall, sessionID: UUID? = nil) -> String {
        let action = actionName(forTool: toolCall.name) ?? "调用工具"
        if toolCall.name == ToolDefinition.openWebPage.name {
            let url = (toolCall.normalizedStringArgument(named: "url", limit: 300) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let query = toolCall.normalizedStringArgument(named: "search", limit: 100) ?? ""
            if url.isEmpty, !query.isEmpty { return "AI 想搜索：\(query)" }
            return url.isEmpty ? "AI 想打开网页" : "AI 想打开：\(url)"
        }
        // 第 329 条：SSH 写清在哪台服务器上做什么。
        if toolCall.name == ToolDefinition.sshExec.name {
            let server = toolCall.normalizedStringArgument(named: "server", limit: 40) ?? ""
            let name = toolCall.normalizedStringArgument(named: "name", limit: 30) ?? ""
            return "AI 想在“\(server)”上运行：\(name.isEmpty ? "一条命令" : name)"
        }
        if toolCall.name == ToolDefinition.sshJobs.name {
            let job = toolCall.normalizedStringArgument(named: "job", limit: 40) ?? ""
            return "AI 想停掉服务器上的后台任务：\(job)"
        }
        // 浏览器别的调用：summary 本身就是"在 某站 上：点…""继续读当前网页"这样的句子。
        let detail = permissionDetail(for: toolCall, sessionID: sessionID)
        return detail.isEmpty ? "AI 想\(action)" : "AI 想\(detail)"
    }

    /// 询问卡的大标题：一句问话（10-22 晚用户发来 Claude 手机版问答卡截图："就类似这种"）。
    static func askQuestion(for toolCall: ToolCall, sessionID: UUID? = nil) -> String {
        switch toolCall.name {
        case ToolDefinition.openWebPage.name:
            let searching = (toolCall.normalizedStringArgument(named: "url", limit: 10) ?? "").isEmpty
                && !(toolCall.normalizedStringArgument(named: "search", limit: 10) ?? "").isEmpty
            return searching ? "要让 AI 上网搜索吗？" : "要让 AI 打开这个网页吗？"
        case ToolDefinition.webPageDownload.name: return "要让 AI 把这个文件存进对话文件夹吗？"
        case ToolDefinition.webPageUploadFile.name: return "要让 AI 把这些文件传到这个网页吗？"
        case ToolDefinition.runJavaScript.name:
            return ConversationFileTool.readNames(of: toolCall).isEmpty ? "要让 AI 运行代码吗？" : "要让 AI 读这些文件、运行代码吗？"
        case let name where ToolDefinition.conversationSearchToolNames.contains(name): return "要让 AI 看你的旧对话吗？"
        case let name where ToolDefinition.webBrowserToolNames.contains(name): return "要让 AI 在网页上这样做吗？"
        case let name where ToolDefinition.fileToolNames.contains(name):
            return ConversationFileTool.askQuestion(for: toolCall, sessionID: sessionID) ?? "要让 AI \(actionName(forTool: name) ?? "用文件")吗？"
        case let name where PhoneTools.toolNames.contains(name): return PhoneTools.askQuestion(for: toolCall)
        case ToolDefinition.sshExec.name:
            return (toolCall.normalizedStringArgument(named: "mode", limit: 20) == "background")
                ? "要让 AI 在服务器上放后台运行这条命令吗？" : "要让 AI 在服务器上运行这条命令吗？"
        case ToolDefinition.sshJobs.name: return "要让 AI 停掉服务器上的这个后台任务吗？"
        default: return "要让 AI \(actionName(forTool: toolCall.name) ?? "调用工具")吗？"
        }
    }

    /// 询问卡"详细信息"里 App 解析的部分（第 237 条）：浏览器按步骤写、要填的字和网址全文；代码给全文；别的照灰框那几行。
    @MainActor
    static func askDetailItems(for toolCall: ToolCall, sessionID: UUID? = nil) -> [AskDetailItem] {
        if ToolDefinition.webBrowserToolNames.contains(toolCall.name) {
            return WebBrowserTool.shared.detailItems(for: toolCall, sessionID: sessionID)
        }
        if toolCall.name == ToolDefinition.runJavaScript.name {
            let object = (try? JSONSerialization.jsonObject(with: Data(toolCall.argumentsJSON.utf8))) as? [String: Any]
            let code = String(((object?["code"] as? String) ?? "").prefix(20_000))
            let reads = ConversationFileTool.stringArray(object?["read_files"])
            return (reads.isEmpty ? [] : [AskDetailItem(title: "要读的文件", body: reads.joined(separator: "\n"))])
                + [AskDetailItem(title: "要运行的代码（共 \(code.split(separator: "\n", omittingEmptySubsequences: false).count) 行）", body: code)]
        }
        // 第 329 条：SSH 给服务器、跑法和命令全文。
        if toolCall.name == ToolDefinition.sshExec.name {
            let object = (try? JSONSerialization.jsonObject(with: Data(toolCall.argumentsJSON.utf8))) as? [String: Any]
            let command = String(((object?["command"] as? String) ?? "").prefix(20_000))
            let background = (object?["mode"] as? String) == "background"
            return [
                AskDetailItem(title: "服务器", body: (object?["server"] as? String) ?? ""),
                AskDetailItem(title: "跑法", body: background ? "放到服务器后台跑（手机断了也照跑）" : "等它跑完拿结果"),
                AskDetailItem(title: "要运行的命令（共 \(command.split(separator: "\n", omittingEmptySubsequences: false).count) 行）", body: command)
            ]
        }
        let detail = askDetail(for: toolCall, sessionID: sessionID)
        return detail.isEmpty ? [] : [AskDetailItem(title: askTitle(for: toolCall, sessionID: sessionID), body: detail)]
    }

    /// 询问卡灰框里那几行：要开的网址、要在网页上做的事、代码开头几行、要搜的词。没有就空着。
    @MainActor
    static func askDetail(for toolCall: ToolCall, sessionID: UUID? = nil) -> String {
        if toolCall.name == ToolDefinition.openWebPage.name {
            let url = (toolCall.normalizedStringArgument(named: "url", limit: 300) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let query = toolCall.normalizedStringArgument(named: "search", limit: 200) ?? ""
            if url.isEmpty, !query.isEmpty { return "搜索：\(query)" }
            return url
        }
        if ToolDefinition.webBrowserToolNames.contains(toolCall.name) {
            return permissionDetail(for: toolCall, sessionID: sessionID)
        }
        if toolCall.name == ToolDefinition.runJavaScript.name {
            // 代码要留换行，不能用 normalizedStringArgument（它把空白压成一个空格）。
            let object = (try? JSONSerialization.jsonObject(with: Data(toolCall.argumentsJSON.utf8))) as? [String: Any]
            let code = (object?["code"] as? String) ?? ""
            let lines = code.split(separator: "\n", omittingEmptySubsequences: true).prefix(4).map { String($0.prefix(80)) }
            let reads = ConversationFileTool.stringArray(object?["read_files"])
            return ((reads.isEmpty ? [] : ["读：" + reads.joined(separator: "、")]) + lines).joined(separator: "\n")
        }
        if toolCall.name == ToolDefinition.searchConversations.name {
            return toolCall.normalizedStringArgument(named: "query", limit: 120) ?? ""
        }
        if ToolDefinition.fileToolNames.contains(toolCall.name) {
            return ConversationFileTool.askDetail(for: toolCall)
        }
        if PhoneTools.toolNames.contains(toolCall.name) {
            return PhoneTools.askDetail(for: toolCall)
        }
        if toolCall.name == ToolDefinition.sshExec.name {
            let object = (try? JSONSerialization.jsonObject(with: Data(toolCall.argumentsJSON.utf8))) as? [String: Any]
            let command = (object?["command"] as? String) ?? ""
            let lines = command.split(separator: "\n", omittingEmptySubsequences: true).prefix(4).map { String($0.prefix(80)) }
            return (["服务器：" + ((object?["server"] as? String) ?? "")] + lines).joined(separator: "\n")
        }
        if toolCall.name == ToolDefinition.sshJobs.name {
            return "任务：" + (toolCall.normalizedStringArgument(named: "job", limit: 60) ?? "")
        }
        return ""
    }
}

extension AppSettings {
    func permissionLevel(for group: AdvancedTools.PermissionGroup) -> ToolPermissionLevel {
        switch group {
        case .javaScript: return javaScriptPermission
        case .browser: return browserPermission
        case .webDownload: return webDownloadPermission
        case .webUpload: return webUploadPermission
        case .conversationSearch: return conversationSearchPermission
        case .userFiles: return userFilesPermission
        case .fileRead: return fileReadPermission
        case .fileWrite: return fileWritePermission
        case .reminders: return remindersPermission
        case .alarms: return alarmsPermission
        case .ssh: return sshPermission
        }
    }

    mutating func setPermissionLevel(_ level: ToolPermissionLevel, for group: AdvancedTools.PermissionGroup) {
        switch group {
        case .javaScript: javaScriptPermission = level
        case .browser: browserPermission = level
        case .webDownload: webDownloadPermission = level
        case .webUpload: webUploadPermission = level
        case .conversationSearch: conversationSearchPermission = level
        case .userFiles: userFilesPermission = level
        case .fileRead: fileReadPermission = level
        case .fileWrite: fileWritePermission = level
        case .reminders: remindersPermission = level
        case .alarms: alarmsPermission = level
        case .ssh: sshPermission = level
        }
        // 第 68 条：自己选了"始终"（设置里或询问卡上"所有对话始终允许"）就算确认过；改回"询问"清掉，下次再选"始终"重新算。
        if level == .always { confirmedAlwaysToolGroups.insert(group) } else { confirmedAlwaysToolGroups.remove(group) }
    }

    /// 用这一组工具前要不要先问（第 68 条，10-23 用户："首次执行前最好也要问一下"，选"全 App 只问一次"）：
    /// "询问"每次问；"始终"但还没确认过（默认的代码执行、搜旧对话），第一次要用时也问一次。
    /// 第 255 条：打开"完全权限"时都不问（盖在各组设置上面，各组原来的设置不动）；局域网后再问那张不走这里，照旧。
    func asksBeforeUsing(_ group: AdvancedTools.PermissionGroup) -> Bool {
        if fullAgentPermission { return false }
        return permissionLevel(for: group) == .ask || !confirmedAlwaysToolGroups.contains(group)
    }
}

extension ToolDefinition {
    /// 给模型看的工具说明。写法照现有工具：中文、说清能做什么、不能做什么、怎么拿结果。
    static let runJavaScript = ToolDefinition(
        name: "run_javascript",
        description: """
        在用户手机上一个隔离的网页环境（WebKit，无网络、无 App 数据）里运行一段 JavaScript，把结果交回给你。\
        要用这个对话文件夹里的文件（例如读 Excel 画图）时把文件名写进 read_files（先读文件技能看有哪些文件），代码里 wx.files.read(名字) 拿到 Uint8Array、wx.files.readText(名字) 拿到文字；要写文件用 process_files。\
        适合：精确计算（含 BigInt 大整数）、单位/进制换算、日期时区（Intl）、正则与文本处理、JSON/CSV 整理、排序统计、模拟与枚举、\
        用 Canvas/SVG/HTML 画图表或示意图，以及做一个可交互的小网页（动画、滑块、演示）给用户看。\
        代码放在 async 函数体里执行：可以用 await；用 return 交回结果（对象、数组、BigInt、Map、Date 都能自动转成 JSON）。\
        画图、动画、绑事件的代码直接写进 code，App 当场执行；不要把代码或 HTML 写成字符串再 return，那样只会原样交回、不会执行。\
        console.log 的内容也会一起返回。没有 fetch/XMLHttpRequest 联网能力；浏览器自带 Math、Intl、Canvas、SVG、Web Worker 都能用。\
        需要库时用 libraries 指定（不填就没有），处理文件的那几个库这里也能用：\(ToolDefinition.processFilesLibraries.map { "\($0.name)（全局 \($0.global)）" }.joined(separator: "、"))；没有 numpy。\
        display 决定画面：none 只要结果；static 把页面截成一张静态图放进聊天；interactive 把页面作为可交互小部件放进聊天（出现在用户屏幕上就运行，用户直接操作）。\
        画好的图由你在正式回答里放出来：结果里的 widget.embed 是一行引用，在回答里想让图出现的位置单独写一行、原样照抄（上下各空一行），图就显示在那里；同一张图可以写几次。没写的图放在回答最后。改图前的说明只写在 user_message 里，不要先写进正文。\
        可交互小部件里 localStorage 能用（只用 getItem/setItem/removeItem/clear），存在用户手机上、每个小部件一份、最多 2MB；\
        做可交互小部件时把用户操作出来的东西（画的笔画、选的、填的、进度、分数）随时用 localStorage.setItem 存成 JSON，页面开始时先 getItem 读回来接着显示，\
        这样用户滑走、重开 App 再回来还在（小部件滑出屏幕会停掉，再出现时页面重新运行一遍）。工具这次运行时 localStorage 是空的。\
        静态图和可交互两种都可以，由你按内容选：只是看一眼的图、公式推导、数据图表选 static；需要拖动、播放、点按才有意义的演示选 interactive。\
        只会自己动、不用操作的动画（像一段视频）也用 interactive：结果里 widget.video_ok 为 true，用户能在卡片下面导出成 mp4，你也能读文件技能后用 record_widget_video 录；\
        页面里有按钮、输入框、链接，或者登记了点按、拖动、按键事件，就算能交互，不能转视频。\
        能用手指拖着转的图（地球仪、立体图形、3D 场景）方向要和手指一致：手指往右拖，离用户最近的那一面也往右走（像用手拨地球仪）；拖着平移时画面跟着手指走。拿不准正负号时，先算一下转角变大时最前面那个点往哪边移，再定是加还是减。\
        做循环动画尽量用 SVG（animate 写 dur 和 repeatCount="indefinite"）或 CSS 动画（写 animation-duration、infinite），App 能读出一个循环多长；用 JS 自己画的（requestAnimationFrame、canvas），在代码里写 window.wxLoopSeconds = 一圈的秒数，只播一遍的写 window.wxDurationSeconds = 总秒数，不写用户导出时只能自己选时长。\
        改已经做好的小部件（用户要改、补功能、修毛病）时，把 replaces 填成旧的那次调用的 call_id 或 tool_ref：这条回答里画的旧卡片会换成新的，聊天里不会叠两个；前面回答里已经给用户看过的留着不动，新版本出在这条回答里；不要为了小改动另做一个。\
        只改上一版的几处时不用整段重写：edit_of 填上一版那次调用的 call_id 或 tool_ref，edits 写要改的地方（old 是上一版原文，new 是改成什么），code 填空字符串；App 在上一版的 code 和 html 上替换后运行，没写的 display、title、大小、libraries 照上一版，旧卡片照上面 replaces 的规矩换。\
        同一条回答里标题一样的卡片，新的出来旧的自动换掉。\
        出画面时结果里有 self_check（App 在页面画好后自查：内容超出画面、文字被裁、按钮折行、字太小、画布发虚等）；模型能看图时还会附上画出来的截图，就是用户看到的样子（按用户现在的深浅色画，见 widget.color_scheme；另一种 App 自己补）。有问题就修正后重做（只改几处用 edit_of）。\
        页面宽度默认就是聊天里卡片的宽度（手机上约 320～380，写了更宽的也按卡片宽建），高度：不写 height 就自适应，App 等页面渲染稳定后按实际内容定（最大 1024），用户操作后内容变高（切页签、展开）卡片跟着长高、下面的内容往下挪，所以有几个页签的尽量每页一样高；写了 height 就按它固定，App 不改，内容超出在卡片里上下滑（游戏这类要整块接手指的，别让内容超出）。结果里 widget.width/height 是实际用的，height_mode 是 fixed（写死）或 auto（自适应）。比卡片宽的页面会整体缩小显示、字跟着变小，所以不要写死比卡片宽的像素宽度：布局用百分比或 flex，SVG 写 viewBox 加 width="100%"。页面背景已按用户的深浅色设好，用 currentColor 或 prefers-color-scheme 取色。\
        timeout_ms 只管加载页面和跑代码，默认 5 秒，最多 60 秒；出画面的之后还要缩放、量大小、自查、截图，不算在里面，结果里 timing_ms 是各段用时。超时或出错会返回 ok:false 和原因，请修正后再调用。
        """,
        parameters: [
            "type": .string("object"),
            "properties": .object([
                "purpose": .object([
                    "type": .string("string"),
                    "description": .string("必填。模型在调用前写明本次工具调用的真实意图：为了完成用户请求中的什么具体事情，不超过 60 个中文字。不要写“调用工具”这类空泛描述。"),
                    "maxLength": .number(60)
                ]),
                "user_message": .object([
                    "type": .string("string"),
                    "description": .string("必填。展示给用户的一句简短说明，说明为什么要运行这段代码。若上一次运行失败，应简短说明错误原因和本次修正方式。不要包含原始 JSON、完整错误堆栈或敏感信息。"),
                    "maxLength": .number(120)
                ]),
                "code": .object([
                    "type": .string("string"),
                    "description": .string("要运行的 JavaScript。作为 async 函数体直接执行，可用 await，用 return 交回结果（只交回数据，不要 return 代码字符串）。display 不为 none 时，可以用 document/wx.svg(markup)/wx.canvas(w,h) 往页面上画。最多 60000 字符。用 edit_of 时填空字符串。")
                ]),
                "html": .object([
                    "type": .string("string"),
                    "description": .string("可选。先放进页面 <body> 的 HTML/SVG 片段（可含 <style> 和 <script>）；做小部件时把界面写在这里，code 可留空字符串。最多 60000 字符。")
                ]),
                "display": .object([
                    "type": .string("string"),
                    "enum": .array([.string("none"), .string("static"), .string("interactive")]),
                    "description": .string("none：只要计算结果（默认）。static：页面截成静态图放进聊天。interactive：页面作为可交互小部件放进聊天，出现在屏幕上就运行，用户直接操作；用户的操作结果用 localStorage 存。")
                ]),
                "width": .object([
                    "type": .string("integer"),
                    "description": .string("可选。页面起始宽度（CSS 像素）。默认和聊天里的卡片一样宽（手机上约 320～380），写更大的也按卡片宽建；App 会按实际渲染出来的内容调整。")
                ]),
                "height": .object([
                    "type": .string("integer"),
                    "description": .string("可选。写了就按这个高度（CSS 像素，64～1024）：App 不量、不改，卡片也不会自己长高，内容比它高就在卡片里上下滑。不写就自适应：App 按渲染出来的内容定高度，用户操作后内容变高（切页签、展开）卡片跟着长高，最高 1024。")
                ]),
                "timeout_ms": .object([
                    "type": .string("integer"),
                    "description": .string("可选。加载页面加跑代码的时限（毫秒），默认 5000，最大 60000；之后的缩放、量大小、自查、截图不算在里面。")
                ]),
                "keep_context": .object([
                    "type": .string("boolean"),
                    "description": .string("可选。为 true 时保留这次定义的全局变量，供本对话后续调用继续使用（只对 display 为 none 且没有 html 的调用有效）。")
                ]),
                "title": .object([
                    "type": .string("string"),
                    "description": .string("可选。小部件/图的一行标题，显示在聊天里。"),
                    "maxLength": .number(40)
                ]),
                "replaces": .object([
                    "type": .string("string"),
                    "description": .string("可选。这次是改之前做的哪个小部件或图：填那次调用的 call_id 或 tool_ref。填了以后这条回答里的旧卡片换成这次的新卡片，不叠两个；前面回答里的留着。display 为 none 时不用填。")
                ]),
                "edit_of": .object([
                    "type": .string("string"),
                    "description": .string("可选。只改上一版的几处时填上一版那次调用的 call_id 或 tool_ref，和 edits 一起用；这时 code 填空字符串、不写 html。")
                ]),
                "edits": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "old": .object([
                                "type": .string("string"),
                                "description": .string("上一版 code 或 html 里要换掉的原文，一字不差，只能出现一次。")
                            ]),
                            "new": .object([
                                "type": .string("string"),
                                "description": .string("换成什么，可以是空字符串。")
                            ])
                        ]),
                        "required": .array([.string("old"), .string("new")]),
                        "additionalProperties": .bool(false)
                    ]),
                    "description": .string("可选。和 edit_of 一起用：按顺序一处处替换，最多 50 条。")
                ]),
                "libraries": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string"), "enum": .array(ToolDefinition.processFilesLibraries.map { .string($0.name) })]),
                    "description": .string("可选。要加载的内置库：" + ToolDefinition.processFilesLibraries.map { "\($0.name)（全局 \($0.global)，\($0.summary)）" }.joined(separator: "；") + "。")
                ]),
                "read_files": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string")]),
                    "description": .string("可选。要读的这个对话文件夹里的文件名（别的对话的写成“文件夹编号/文件名”），代码里 wx.files.read 用同样的名字。会按设置先问用户。")
                ])
            ]),
            "required": .array([.string("purpose"), .string("user_message"), .string("code")]),
            "additionalProperties": .bool(false)
        ]
    )
}

/// 把模型的调用参数交给沙盒，把沙盒结果包成工具结果 JSON；出画面的调用顺手把小部件存下来。
@MainActor
final class JSToolExecutor {
    static let shared = JSToolExecutor()
    nonisolated static let maxCodeCharacters = 60_000
    /// 结果和打印合起来最多 1 万字（第 54 条，10-22 用户定）。打印超了留开头和结尾（报错常在最后），没看全的模型自己去查。
    nonisolated static let maxResultCharacters = 10_000
    /// 第 272 条：没截到图时自查的说法（自查只看排版，不看画出来的像素）。
    nonisolated static let selfCheckWithoutPicture = "排版没发现问题；这次没截到图，画面上到底画出来没有没看到"

    /// 工具结果里 self_check 那一项：有问题就列出来；没问题时，截到图说"没发现问题"，没截到图说只查了排版。
    nonisolated static func selfCheckPayload(_ issues: [String], hasPicture: Bool) -> Any {
        guard issues.isEmpty else { return issues }
        return hasPicture ? "没发现问题" : selfCheckWithoutPicture
    }

    private let sandbox = JavaScriptSandbox()
    /// keep_context 保留的变量只在同一个对话里延续；换了对话就清掉。
    private var contextSessionID: UUID?

    nonisolated static let maxErrorCharacters = 4_000

    /// 打印的行塞进 `budget` 字、`maxLines` 行：塞不下就留开头一半、结尾一半，中间写省略了几行；单行太长的截一段。
    nonisolated static func fittedLogs(_ logs: [String], budget: Int, maxLines: Int = .max) -> (lines: [String], trimmed: Bool) {
        guard logs.reduce(0, { $0 + $1.count }) > budget || logs.count > maxLines else { return (logs, false) }
        var head: [String] = []
        var headBudget = budget / 2
        let headLines = maxLines / 2
        for line in logs {
            guard head.count < headLines else { break }
            guard line.count <= headBudget else {
                if headBudget > 0 { head.append(String(line.prefix(headBudget))) }
                break
            }
            head.append(line)
            headBudget -= line.count
        }
        var tail: [String] = []
        var tailBudget = budget - budget / 2
        let tailLines = maxLines - headLines
        for line in logs.dropFirst(head.count).reversed() {
            guard tail.count < tailLines else { break }
            guard line.count <= tailBudget else {
                if tailBudget > 0 { tail.insert(String(line.suffix(tailBudget)), at: 0) }
                break
            }
            tail.insert(line, at: 0)
            tailBudget -= line.count
        }
        let omitted = max(0, logs.count - head.count - tail.count)
        return (head + ["…（中间省略 \(omitted) 行打印）…"] + tail, true)
    }

    nonisolated static func headAndTail(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let half = limit / 2
        return String(text.prefix(half)) + "\n…（中间省略 \(text.count - limit) 字）…\n" + String(text.suffix(limit - half))
    }

    /// 第 108 条（10-30 用户："轻量如果被截断了 就告诉他一共多少字 想看自己调用工具去"，"全量上下文 必须得全"）：
    /// 把结果、打印、报错填进给模型的 `payload`——打印最多 100 行 / 8 千字、结果最多 1 万字、报错最多 4 千字，超了留开头结尾，
    /// 并写明一共多少；截了就返回档案那份要换的字段（截之前的完整内容），没截返回 nil。运行代码、处理文件共用。
    nonisolated static func fillOutput(_ result: JavaScriptSandbox.RunResult, into payload: inout [String: Any]) -> [String: Any]? {
        let mainText = result.ok ? (result.valueJSON ?? "") : (result.error ?? "")
        let logBudget = min(JavaScriptSandbox.maxLogCharacters, max(0, maxResultCharacters - min(mainText.count, maxErrorCharacters)))
        let logs = fittedLogs(result.logs, budget: logBudget, maxLines: JavaScriptSandbox.maxLogLines)
        if !logs.lines.isEmpty { payload["logs"] = logs.lines }
        var archive: [String: Any] = [:]
        var cut: [String] = []
        if logs.trimmed {
            let characters = result.logs.reduce(0) { $0 + $1.count }
            payload["logs_truncated"] = true
            payload["logs_total_lines"] = result.logs.count
            payload["logs_total_chars"] = characters
            archive["logs"] = result.logs
            cut.append("打印共 \(result.logs.count) 行、\(characters) 字")
        }
        if result.ok {
            if let valueJSON = result.valueJSON, valueJSON.count > JavaScriptSandbox.maxValueCharacters {
                payload["result"] = headAndTail(valueJSON, limit: JavaScriptSandbox.maxValueCharacters)
                payload["result_truncated"] = true
                payload["result_total_chars"] = valueJSON.count
                archive["result"] = parsedValue(valueJSON)
                cut.append("结果共 \(valueJSON.count) 字")
            } else {
                payload["result"] = parsedValue(result.valueJSON)
            }
        } else {
            let error = result.error ?? "未知错误"
            payload["error"] = headAndTail(error, limit: maxErrorCharacters)
            if error.count > maxErrorCharacters {
                archive["error"] = error
                cut.append("报错共 \(error.count) 字")
            }
        }
        guard !cut.isEmpty else { return nil }
        let capped = result.logsTruncated || result.valueTruncated
        if capped {
            archive["archive_limit_note"] = "超过 \(JavaScriptSandbox.archiveCharacters) 字的部分没收，后面的没存。"
        }
        payload["truncation_note"] = cut.joined(separator: "，")
            + "，这里只给了开头和结尾。截之前的完整内容存在这次的工具记录里，要看按 history_hint 查。"
            + (capped ? "（超过 \(JavaScriptSandbox.archiveCharacters) 字的部分没存。）" : "")
        return archive
    }

    /// 只给模型、不进档案的那几项（档案那份是完整的，不用说截了）。
    nonisolated static let modelOnlyOutputKeys = ["truncation_note", "logs_truncated", "logs_total_lines", "logs_total_chars",
                                                  "result_truncated", "result_total_chars"]

    /// 档案那份：最后给模型的 `payload` 去掉只给模型的几项，换上 `fillOutput` 返回的完整字段。
    nonisolated static func archivePayload(_ payload: [String: Any], replacing archive: [String: Any]) -> [String: Any] {
        var full = payload
        for key in modelOnlyOutputKeys { full[key] = nil }
        full.merge(archive) { _, archived in archived }
        return full
    }

    /// return 的值：能解析就按结构放，解析不了（太长被截了）就按字符串放。
    /// 第 338 条：return 回来的对象里有没有一段代码文字（非空的 code 或 script）。只交回页面 HTML 看看的（调试）不算。
    nonisolated static func returnedSource(_ json: String?) -> Bool {
        guard let object = parsedValue(json) as? [String: Any] else { return false }
        return ["code", "script"].contains { !((object[$0] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    nonisolated static func parsedValue(_ json: String?) -> Any {
        guard let json else { return NSNull() }
        if let parsed = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed]) { return parsed }
        return json
    }

    /// `replacing`：replaces 指的旧小部件的调用 ID（tool_ref 已在外面换好）；`attachesSnapshot`：模型能看图，
    /// 出画面时把截图附给它（第 78 条④；第 125 条起截图存进对话档案，以后的请求里原样带着）。
    /// `inputFiles`：read_files 读进来的文件（第 97 条，名字 → 内容），代码里用 wx.files 读；外面按对话找好、读好再交进来。
    func execute(_ toolCall: ToolCall, sessionID: UUID, replacing: String? = nil, attachesSnapshot: Bool = false,
                 inputFiles: [String: Data] = [:]) async -> ToolResult {
        if contextSessionID != sessionID {
            sandbox.resetContext()
            contextSessionID = sessionID
        }
        guard let data = toolCall.argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = object["code"] as? String else {
            return failure(toolCall, code: "invalid_arguments", error: "缺少 code，或参数不是有效 JSON 对象。",
                           guidance: "请按工具 schema 重新提交：code 必填，display 只能是 none/static/interactive。")
        }
        let html = (object["html"] as? String) ?? ""
        guard code.count <= Self.maxCodeCharacters, html.count <= Self.maxCodeCharacters else {
            return failure(toolCall, code: "code_too_long", error: "code 或 html 超过 \(Self.maxCodeCharacters) 字符。",
                           guidance: "请精简代码后重试。")
        }
        let displayRaw = (object["display"] as? String) ?? "none"
        guard let display = JavaScriptSandbox.Display(rawValue: displayRaw) else {
            return failure(toolCall, code: "invalid_display", error: "display 只能是 none、static 或 interactive。",
                           guidance: "请改正 display 后重试。")
        }
        let darkMode = Self.currentDarkMode()
        var request = JavaScriptSandbox.RunRequest(code: code)
        request.html = html
        request.display = display
        request.darkMode = darkMode
        request.timeout = JavaScriptSandbox.defaultTimeout
        // 出画面的页面按聊天里卡片的宽度建（第 78 条⑤）：没写宽度就用卡片宽，写宽了也压到卡片宽。
        let cardWidth = JavaScriptSandbox.chatCardWidth()
        let declaredWidth = (object["width"] as? NSNumber).map { CGFloat($0.doubleValue) }
        request.width = display == .none ? (declaredWidth ?? request.width) : min(declaredWidth ?? cardWidth, cardWidth)
        if let height = (object["height"] as? NSNumber)?.doubleValue {
            request.height = CGFloat(height)
            // 第 270 条：写了高度就按它固定；不写自适应。
            request.fixedHeight = display != .none
        }
        if let timeout = (object["timeout_ms"] as? NSNumber)?.doubleValue { request.timeout = timeout / 1000 }
        request.keepContext = (object["keep_context"] as? Bool) ?? false
        let title = String(((object["title"] as? String) ?? "").prefix(40))
        let libraries = ((object["libraries"] as? [Any]) ?? []).compactMap { $0 as? String }
        let known = ToolDefinition.processFilesLibraries
        if let unknown = libraries.first(where: { name in !known.contains { $0.name == name } }) {
            return failure(toolCall, code: "invalid_library", error: "没有名为 \(unknown) 的内置库。",
                           guidance: "libraries 只能填：" + known.map(\.name).joined(separator: "、") + "。")
        }
        request.libraries = libraries
        if !inputFiles.isEmpty {
            request.filesEnabled = true
            request.inputFiles = inputFiles
        }
        request.videoProbe = display != .none

        // 第 94 条：要出画面的记下"正在画"，画好的卡片第一次出来时淡入一次；没画出来拿掉。
        // 第 134 条（10-31 用户："或者干脆不显示 直接就光显示调用工具 思考 调用工具 思考"）：画的时候不再先放框（原来按猜的大小放一个）。
        if display != .none {
            JSWidgetStore.shared.beginDrawing(sessionID: sessionID, callID: toolCall.id)
        }
        let result = await sandbox.run(request)
        if display != .none, !result.ok { JSWidgetStore.shared.endDrawing(sessionID: sessionID, callID: toolCall.id) }

        var payload: [String: Any] = [
            "ok": result.ok,
            "duration_ms": result.durationMS,
            "display": display.rawValue
        ]
        if let timing = result.timing { payload["timing_ms"] = timing }
        let archive = Self.fillOutput(result, into: &payload)
        // 第 338 条（12-14 手机上画画那段：9 次都把画画的代码写成字符串 `return { html, code }`，代码一次没跑，画布全黑，
        // 模型以为用户手机画不出画布）：出画面的这次 return 回来的是代码文字，结果里直说没执行。
        if display != .none, result.ok, Self.returnedSource(result.valueJSON) {
            payload["code_not_run"] = "你 return 回来的对象里有一段代码文字，App 只把它原样交回，没有执行；画面上只有 html 参数里的东西和真正跑了的代码画的。"
                + "要跑的画图、动画、拖动代码直接写在 code 参数里（code 本身就是要执行的函数体），界面写进 html 参数，再做一次。"
        }
        if !result.ok {
            payload["error_code"] = result.errorCode ?? "javascript_error"
            switch result.errorCode {
            case "timeout":
                payload["guidance"] = "请减少计算量或把循环拆小后重试；需要更长时间可把 timeout_ms 提到最多 60000。"
            case "cancelled":
                payload["guidance"] = "用户已停止，不要再重试。"
            default:
                payload["guidance"] = "请根据 error 和 logs 修正代码后重试；注意这里没有联网、没有第三方库。"
            }
        }
        if display != .none {
            let declared = JavaScriptSandbox.clampedSize(width: request.width, height: request.height)
            // 实际用的大小（按渲染出来的内容调整过，10-22 用户定）；卡片以后就是这个大小。
            let size = result.pageSize ?? declared
            let shown = result.ok && (result.snapshot != nil || display == .interactive)
            var widgetInfo: [String: Any] = [
                "shown": shown,
                "width": Int(size.width),
                "height": Int(size.height),
                "kind": display.rawValue,
                "color_scheme": darkMode ? "dark" : "light",
                "height_mode": request.fixedHeight ? "fixed" : "auto"
            ]
            if let video = result.video {
                widgetInfo["video_ok"] = video.ok
                // 第 265 条第二版：读得出的长度告诉模型（循环的一个循环几秒、只播一遍的多长）。
                if video.ok, let loop = video.loopSeconds { widgetInfo["video_loop_seconds"] = loop }
                if video.ok, let full = video.fullSeconds { widgetInfo["video_seconds"] = full }
            }
            if size != declared {
                widgetInfo["size_adjusted"] = true
                widgetInfo["declared_width"] = Int(declared.width)
                widgetInfo["declared_height"] = Int(declared.height)
            }
            if let snapshotError = result.snapshotError { payload["snapshot_error"] = snapshotError }
            if let issues = result.selfCheck {
                // 第 272 条（11-28 用户"12 你看着改吧"）：自查只看排版（溢出、字太小、画布太虚），不看画出来的像素。
                // 没截到图时（App 在后台、等不到画面）原来照样说"没发现问题"，模型就当画面没事；手机上那次第一版打砖块画布全空就是这样。
                // 没截到图时说清楚只查了排版、画面没看到。
                payload["self_check"] = Self.selfCheckPayload(issues, hasPicture: result.snapshot != nil)
            }
            if result.ok {
                var widget = JSWidgetStore.Widget(
                    callID: toolCall.id, sessionID: sessionID, html: html, code: code, display: display.rawValue,
                    width: size.width, height: size.height, title: title, libraries: libraries
                )
                widget.fixedHeight = request.fixedHeight ? true : nil
                widget.videoOK = result.video?.ok
                widget.videoSeconds = result.video?.fullSeconds
                widget.videoLoopSeconds = result.video?.loopSeconds
                widget.videoLoopStart = result.video.flatMap { $0.loopStart > 0 ? $0.loopStart : nil }
                // 第 320 条：给 AI 一行引用，它在正式回答里写在哪，图就出在哪。
                widget.answerRef = true
                widgetInfo["embed"] = WidgetReference.markdown(title: title, callID: toolCall.id)
                JSWidgetStore.shared.save(widget, snapshot: result.snapshot, darkMode: darkMode)
                // 第 118 条：回答还没结束就先扣着，接着放框。
                JSWidgetStore.shared.didFinishDrawing(sessionID: sessionID, callID: toolCall.id)
                // 第 78 条③：改的是之前的哪个，旧卡片换成这个新的。
                // 第 239 条（11-19 用户："不要替换之前已经出现的"）：只换这条回答里画的；前面回答里已经给用户看过的留着，
                // 新版本出在这条回答里。
                var replacedExplicitly = false
                var keptEarlier = false
                if let replacing {
                    if JSWidgetStore.shared.isFromEarlierAnswer(sessionID: sessionID, callID: replacing) {
                        keptEarlier = true
                        widgetInfo["kept_earlier"] = replacing
                    } else {
                        replacedExplicitly = JSWidgetStore.shared.markReplaced(sessionID: sessionID, callID: replacing, by: toolCall.id)
                        if replacedExplicitly { widgetInfo["replaced"] = replacing }
                    }
                }
                // 第 183 条（11-14，手机上那段 3D 对话：改了 10 版，有两次没写 replaces，旧版本没换掉，回答结束一下冒出 4 张）：
                // 这条回答里标题一样、还没被换掉的旧版本，新的出来就自动换掉。
                let autoReplaced = JSWidgetStore.shared.heldWidgets(sessionID: sessionID, titled: title, excluding: toolCall.id)
                    .filter { $0 != replacing && JSWidgetStore.shared.markReplaced(sessionID: sessionID, callID: $0, by: toolCall.id) }
                if !autoReplaced.isEmpty { widgetInfo["auto_replaced"] = autoReplaced }
                if replacing != nil, !replacedExplicitly, !keptEarlier, autoReplaced.isEmpty {
                    payload["replace_error"] = "replaces 指的不是这个对话里做过的小部件，旧卡片没换。"
                }
                // 第 183 条（11-14 用户："多次修改 内置一条提示 就告诉他注意一下……不要破坏原有的上下文缓存"、"不要叫他停下 就叫他注意点就行"）：
                // 同一张图这条回答里第 3、6、9……次改完，在这次结果里带一句提醒。只在这次新结果里，前面的内容和系统提示一个字不动，缓存照中；
                // 键名排在最后（jsonString 按键名排序），模型最后读到。
                let revisions = JSWidgetStore.shared.revisionCount(sessionID: sessionID, callID: toolCall.id)
                if revisions > 0, revisions % 3 == 0 {
                    payload["widget_reminder"] = "这张图这条回答里已经改了 \(revisions) 次。再改之前，先对照截图和自查结果把问题找全，想清楚再动手，尽量一次改好。"
                }
            }
            payload["widget"] = widgetInfo
        }
        var media: ToolMediaPayload?
        if attachesSnapshot, display != .none, result.ok, let snapshot = result.snapshot {
            media = Self.snapshotMedia(snapshot, callID: toolCall.id)
        }
        return ToolResult(toolCallID: toolCall.id, name: toolCall.name, content: Self.jsonString(payload), media: media,
                          archiveContent: archive.map { Self.jsonString(Self.archivePayload(payload, replacing: $0)) })
    }

    /// 给模型看的截图（第 78 条④）：最长边缩到 768 像素、JPEG，省 token。
    static func snapshotMedia(_ image: UIImage, callID: String) -> ToolMediaPayload? {
        let longest = max(image.size.width * image.scale, image.size.height * image.scale)
        guard longest > 0 else { return nil }
        let factor = min(1, 768 / longest)
        let pixels = CGSize(width: (image.size.width * image.scale * factor).rounded(), height: (image.size.height * image.scale * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: pixels, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: pixels))
        }
        guard let data = resized.jpegData(compressionQuality: 0.82) else { return nil }
        return ToolMediaPayload(attachmentID: UUID(), imageRef: "widget_\(callID.suffix(6))", filename: "widget.jpg", mimeType: "image/jpeg",
                                byteCount: data.count, base64Data: data.base64EncodedString(), source: ToolMediaPayload.widgetSource)
    }

    private func failure(_ toolCall: ToolCall, code: String, error: String, guidance: String) -> ToolResult {
        ToolResult(toolCallID: toolCall.id, name: toolCall.name, content: Self.jsonString([
            "ok": false, "error_code": code, "error": error, "guidance": guidance
        ]))
    }

    /// 状态条上"完成"那一行的文案。
    static func completedText(_ object: [String: Any]) -> String {
        let display = (object["display"] as? String) ?? "none"
        let duration = (object["duration_ms"] as? NSNumber)?.intValue ?? 0
        switch display {
        case "static": return "已画好静态图（\(duration) ms）"
        case "interactive": return "已生成可交互小部件（\(duration) ms）"
        default: return "代码运行完成（\(duration) ms）"
        }
    }

    static func currentDarkMode() -> Bool {
        JavaScriptSandbox.hostWindow()?.traitCollection.userInterfaceStyle == .dark
    }

    nonisolated static func jsonString(_ object: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return #"{"ok":false,"error":"invalid tool result"}"#
        }
        return text
    }
}

/// 聊天里要显示的小部件：页面（html + code）和截图，按对话存成文件，重开对话还在。
///
/// 存放：Application Support/JSWidgets/<对话 ID>/<调用 ID 的哈希>.json、.light.png、.dark.png、.state.json（小部件自己存的 localStorage，第 74 条）。
/// 删对话时整个文件夹一起删。
/// 显示规则见 `JSWidgetCard`：卡片先放截图；可交互的出现在屏幕上就自己跑起来（第 74 条，原来要点播放），同一时间最多一个活的。
/// 截图按深浅色各存一张：工具跑的时候截当时那一种；卡片在另一种下出现时，排队在屏幕外重跑一次页面补截（一次只跑一个）。
@MainActor
final class JSWidgetStore: ObservableObject {
    struct Widget: Codable, Equatable, Sendable {
        var callID: String
        var sessionID: UUID
        var html: String
        var code: String
        var display: String
        var width: Double
        var height: Double
        var title: String
        /// 页面要先加载的内置库（③，2026-10-21）；之前存的小部件没有这一项，读成空。
        var libraries: [String]
        /// 被哪次调用的新版本换掉了（第 78 条③，`run_javascript` 的 replaces）；换掉的卡片不显示（第 88 条②）。旧记录没有这一项。
        var replacedBy: String?
        /// 第 183 条（11-14 用户："没有正常结束 包括手动暂停 不要突然出现svg"）：画它的那条回答正常写完了没有。
        /// 回答进行中画的先记 false，回答正常写完改成 true；停下、中断、出错的一直是 false，卡片不放出来（App 关了再开也一样）。
        /// 旧记录、回答结束后才画好的没有这一项，照常显示。
        var answerFinished: Bool?
        /// 第 265 条：能不能录成视频（自己会动、不能操作），工具出画面时查的；旧记录没有这一项（卡片下面不放"导出视频"）。
        var videoOK: Bool?
        /// 只播一遍的动画多长（秒），导出菜单里"完整"用；读不出的没有。
        var videoSeconds: Double?
        /// 第 265 条第二版：循环动画一个循环几秒（几段周期的公倍数）、从第几秒起首尾接得上；不循环、读不出的没有。旧记录也没有。
        var videoLoopSeconds: Double?
        var videoLoopStart: Double?
        /// 第 270 条：高度是 AI 写死的（run_javascript 写了 height）：卡片不跟着内容长高、里面能上下滑。旧记录、自适应的没有这一项。
        var fixedHeight: Bool?
        /// 第 320 条（12-09 用户："ai在正式回答可以通过引用链接直接决定图放到哪里"）：画好时给过 AI 引用（结果里的 widget.embed）。
        /// 有这一项的图不挂在工具那一行下面：正文里写了引用的出在引用的位置，没写的放在回答最后（等字放完）。旧记录没有这一项，照旧挂在工具行下面。
        var answerRef: Bool?

        var kind: JavaScriptSandbox.Display { JavaScriptSandbox.Display(rawValue: display) ?? .none }

        init(callID: String, sessionID: UUID, html: String, code: String, display: String, width: Double, height: Double, title: String,
             libraries: [String] = [], replacedBy: String? = nil) {
            self.callID = callID; self.sessionID = sessionID; self.html = html; self.code = code; self.display = display
            self.width = width; self.height = height; self.title = title; self.libraries = libraries; self.replacedBy = replacedBy
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            callID = try container.decode(String.self, forKey: .callID)
            sessionID = try container.decode(UUID.self, forKey: .sessionID)
            html = try container.decode(String.self, forKey: .html)
            code = try container.decode(String.self, forKey: .code)
            display = try container.decode(String.self, forKey: .display)
            width = try container.decode(Double.self, forKey: .width)
            height = try container.decode(Double.self, forKey: .height)
            title = try container.decode(String.self, forKey: .title)
            libraries = try container.decodeIfPresent([String].self, forKey: .libraries) ?? []
            replacedBy = try container.decodeIfPresent(String.self, forKey: .replacedBy)
            answerFinished = try container.decodeIfPresent(Bool.self, forKey: .answerFinished)
            videoOK = try container.decodeIfPresent(Bool.self, forKey: .videoOK)
            videoSeconds = try container.decodeIfPresent(Double.self, forKey: .videoSeconds)
            videoLoopSeconds = try container.decodeIfPresent(Double.self, forKey: .videoLoopSeconds)
            videoLoopStart = try container.decodeIfPresent(Double.self, forKey: .videoLoopStart)
            fixedHeight = try container.decodeIfPresent(Bool.self, forKey: .fixedHeight)
            answerRef = try container.decodeIfPresent(Bool.self, forKey: .answerRef)
        }
    }

    static let shared = JSWidgetStore()

    /// 存了新的小部件就加一；卡片盯着它刷新。
    @Published private(set) var revision = 0
    /// 正在"活着"（真的跑 WKWebView）的小部件，同一时间最多一个。
    @Published private(set) var liveCallID: String?
    /// 第 74 条（10-23 用户："为啥要点击开始才能交互 … 直接交互呗"）：在屏幕上的可交互卡片，按出现先后。
    /// 没有活的时候，让正在看的对话里最先出现的那个活；它滑走了换下一个。
    private var onScreen: [(sessionID: UUID, callID: String)] = []
    private var pendingStart: Task<Void, Never>?
    /// 正在看的对话（ChatStore 换对话时设）。别的对话留在后面的那层列表里的卡片不自己跑；空 = 不分对话。
    var activeSessionID: UUID? {
        didSet {
            guard activeSessionID != oldValue else { return }
            if let oldValue { releaseSnapshots(leaving: oldValue) }
            if let liveCallID, let live = onScreen.first(where: { $0.callID == liveCallID }),
               let activeSessionID, live.sessionID != activeSessionID {
                self.liveCallID = nil
            }
            startNextIfIdle()
        }
    }
    /// 小部件自己存的 localStorage（第 74 条），按 `key(sessionID:callID:)`；读过一次留在内存。
    private var states: [String: [String: String]] = [:]
    private var unsavedStateKeys: Set<String> = []
    private var stateSaveTask: Task<Void, Never>?
    private var resignActiveObserver: NSObjectProtocol?

    private var widgets: [String: Widget] = [:]
    private var knownMissing: Set<String> = []
    /// 第 166 条（11-03 用户："无论任何时候这个svg的框要留着 哪怕是空白的 2.滑倒了在加载 如果没超过内存就一直放着
    /// 最后一屏的一直留着"；规则是第 78 条①）：内存里的截图按字节记账，每个对话 150MB，超了先扔这个对话里离屏幕最远的，
    /// 最近上屏的几张、对话最底下两屏的不扔。卡片 body 里只查内存，没有就在后台从文件读（`snapshot(...)`）。
    /// 切走的对话只留最底下两屏的，最近切走的 3 个以外全放掉；退到后台、内存紧张只留最近上屏的和最底下两屏的。原来是 `NSCache` 最多 12 张。
    private struct CachedSnapshot { let image: UIImage; let cost: Int; let sessionID: UUID; let card: String }
    private var snapshots: [String: CachedSnapshot] = [:]
    private var sessionSnapshotBytes: [UUID: Int] = [:]
    static let sessionSnapshotByteLimit = 150 * 1_024 * 1_024
#if DEBUG
    /// 回归把限额调小，看超了扔谁。
    static var regressionByteLimit: Int?
    func regressionSnapshotBytes(_ sessionID: UUID) -> Int { sessionSnapshotBytes[sessionID] ?? 0 }
    func regressionCardFlags(_ sessionID: UUID) -> (visible: [String], bottom: [String]) {
        let prefix = sessionID.uuidString + "/"
        func calls(_ keys: Set<String>) -> [String] { keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }.sorted() }
        return (calls(Set(recentCards)), calls(bottomCards))
    }
    func regressionCachedCalls(_ sessionID: UUID) -> Set<String> {
        let prefix = sessionID.uuidString + "/"
        return Set(snapshots.values.filter { $0.sessionID == sessionID }.map { String($0.card.dropFirst(prefix.count)) })
    }
    /// 第 320 条：屏幕上这张图的卡片在"同时只跑一个"里认的名字（正文里的带位置，`JSWidgetCard.liveKey`）。
    func regressionLiveKey(callID: String) -> String? {
        onScreen.first { $0.callID == callID || $0.callID.hasPrefix(callID + "#") }?.callID
    }
#endif
    private var snapshotByteLimit: Int {
#if DEBUG
        if let limit = Self.regressionByteLimit { return limit }
#endif
        return Self.sessionSnapshotByteLimit
    }
    /// 最近上屏的几张卡片（新的在后，键是 `key(sessionID:callID:)`）：当作"屏幕在哪"，离屏幕多远从它们量，它们自己不扔。
    /// 不靠消失时记"在不在屏幕上"：格子重用、行重建时出现和消失的先后靠不住（回归查到的）。
    private var recentCards: [String] = []
    private static let recentCardCount = 4
    /// 在对话最底下两屏里的卡片：图一直留着。
    private var bottomCards: Set<String> = []
    /// 最近切走的对话，后切走的在后。
    private var recentSessions: [UUID] = []
    /// 对话里画图卡片的先后（调用 ID），量"离屏幕多远"用；`ChatStore` 设。
    var cardOrder: ((UUID) -> [String])?
    /// 活的页面进程被系统杀过、还没滑走的卡片：不在原地反复重建，滑回来再跑（第 166 条）。
    private var terminatedCards: Set<String> = []
    private var backgroundObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?
    /// 等着补截的（键带深浅色）；正在跑的也在里面，补完才拿掉。补截失败过的不再排，免得来回跑。
    private var snapshotQueue: [(widget: Widget, darkMode: Bool)] = []
    private var queuedSnapshotKeys: Set<String> = []
    private var failedSnapshotKeys: Set<String> = []
    private var isRenderingSnapshots = false
    private let fileManager = FileManager.default
    /// 截图写盘和删对话的目录排在同一条后台队列上（第 124 条：原来写 PNG 各自在后台跑，刚存了截图就删对话时，
    /// 删目录和写临时文件撞上，目录删不干净）。先来先做：删的时候等前面的写完。
    private let fileQueue = DispatchQueue(label: "wenxia.widget-files", qos: .utility)
    private var memoryWarningObserver: NSObjectProtocol?
    /// 第 94 条：正在画的（画图代码开始跑、要出画面的）。只在内存里；画好的卡片第一次出来时拿掉（顺便淡入一次），没画出来的当场拿掉。
    /// 第 134 条（10-31）：原来还记着猜的大小和标题，好先放一个"正在渲染"的框；框去掉了，只记是不是刚画的。
    private var drawings: Set<String> = []
    /// 第 118 条（10-30 用户："执行完了先不给用户看 先给ai反馈 最终ok了再给用户展示 过程中不必告知用户正在给ai反馈"，
    /// 选 a：这整条回答结束时）：回答还没结束时画好的先扣着，AI 照常拿到自查和截图去改；回答正常写完一起放出来。
    /// 扣着的时候什么都不显示（第 134 条，原来放"正在渲染"的框）。
    /// 第 183 条（11-14）：停下、中断、出错的回答不放出来（记在小部件文件的 `answerFinished` 里，App 关了再开也不放）。
    private var answeringSessions: Set<UUID> = []
    private var held: Set<String> = []
    /// 第 320 条：回答还在写时、在正文引用处已经出现过的图。这条回答结束（写完、停下、出错都算）时记成给用户看过（`answerFinished = true`），
    /// 停下、关了 App 再开也留着；回答还在写时照旧算这条回答画的，新版本能换掉它。
    private var shownInline: Set<String> = []

    init() {
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleMemoryWarning() }
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.writeUnsavedStates() }
        }
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseSnapshotsOffScreen() }
        }
        // 第 183 条：在后台没补完的截图，回到前台接着补。
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderQueuedSnapshotsIfNeeded() }
        }
    }

    // MARK: 读

    func widget(sessionID: UUID, callID: String) -> Widget? {
        let key = Self.key(sessionID: sessionID, callID: callID)
        if let widget = widgets[key] { return widget }
        guard !knownMissing.contains(key) else { return nil }
        let url = fileURL(sessionID: sessionID, callID: callID, extension: "json")
        guard let data = try? Data(contentsOf: url),
              let widget = try? JSONDecoder().decode(Widget.self, from: data) else {
            knownMissing.insert(key)
            return nil
        }
        widgets[key] = widget
        return widget
    }

    /// 回答里要画成卡片的那一个：被新版本换掉的（第 78 条③、第 88 条②）、没画东西的不算。
    /// 卡片本身（`JSWidgetCard`）和回答收起时要不要留这一串（第 106 条）都按它判断。
    /// 第 118 条：换掉它的新版本还扣着没给用户看时，旧的照旧显示（回答结束一起换）。
    /// 第 183 条：画它的回答停下、中断、出错（`answerFinished == false` 且已经不扣着）的不显示；换掉旧卡片的新版本没放出来时，旧的照旧显示。
    /// 还扣着的（回答在写）照旧算有卡片，由 `JSWidgetCard` 按 `isHeld` 先不画——回答那一行排版时就给卡片留好位置，
    /// 写完放出来时不用重排（回归发现：扣着时算没有，写完后那一行没重排，卡片出不来）。
    func cardWidget(sessionID: UUID, callID: String) -> Widget? {
        guard let widget = widget(sessionID: sessionID, callID: callID), widget.kind != .none,
              widget.answerFinished != false || isHeld(sessionID: sessionID, callID: callID),
              widget.replacedBy.map({ self.widget(sessionID: sessionID, callID: $0)?.answerFinished == false }) ?? true else {
            return nil
        }
        return widget
    }

    /// 第 183 条（11-14）：这条回答里画好、还扣着、没被换掉、标题一样的卡片（同一张图的旧版本）。新版本出来时自动换掉它们。
    func heldWidgets(sessionID: UUID, titled title: String, excluding callID: String) -> [String] {
        guard !title.isEmpty else { return [] }
        let prefix = sessionID.uuidString + "/"
        return held.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }.filter { id in
            guard id != callID, let widget = widget(sessionID: sessionID, callID: id) else { return false }
            return widget.title == title && widget.replacedBy == nil && widget.kind != .none
        }.sorted()
    }

    /// 第 183 条（11-14）：这张图在这条回答里改了几次——往回数被它（一层层）换掉、还扣着的旧版本。上一条回答里的不算。
    func revisionCount(sessionID: UUID, callID: String) -> Int {
        let prefix = sessionID.uuidString + "/"
        let ids = held.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        var seen: Set<String> = [callID]
        var current = callID
        while let previous = ids.first(where: { !seen.contains($0) && widget(sessionID: sessionID, callID: $0)?.replacedBy == current }) {
            seen.insert(previous)
            current = previous
        }
        return seen.count - 1
    }

    /// 第 239 条：前面回答里画的（那条回答已经正常写完，或是旧记录、回答结束后才画好的）。新版本不换它，两张都留着。
    /// 这条回答里画的、停下或中断的回答里画的（`answerFinished == false`）不算，照旧能换。
    func isFromEarlierAnswer(sessionID: UUID, callID: String) -> Bool {
        guard let widget = widget(sessionID: sessionID, callID: callID) else { return false }
        return widget.answerFinished != false
    }

    /// 第 118 条：这条回答结束前画好的，还扣着不给看。
    func isHeld(sessionID: UUID, callID: String) -> Bool {
        held.contains(Self.key(sessionID: sessionID, callID: callID))
    }

    /// 第 320 条：挂在工具那一行下面的卡片。给过 AI 引用的（`answerRef`）不挂这里，出在正文引用处或回答最后。
    func toolLineWidget(sessionID: UUID, callID: String) -> Widget? {
        guard let widget = cardWidget(sessionID: sessionID, callID: callID), widget.answerRef != true else { return nil }
        return widget
    }

    /// 第 320 条：正文里引用的那张图要显示哪一版。引用的是被换掉的旧版时顺着往后找最后一版（用户定"显示最后一版"）；
    /// 后面那版是停下、中断的回答里画的（没写完、也不在这条回答里扣着）就停在前一版。引用处不管扣没扣着：写到引用就是正式回答，直接出。
    func referencedWidget(sessionID: UUID, callID: String) -> Widget? {
        guard var current = widget(sessionID: sessionID, callID: callID) else { return nil }
        var seen: Set<String> = [callID]
        while let next = current.replacedBy, !seen.contains(next), let newer = widget(sessionID: sessionID, callID: next),
              newer.kind != .none,
              newer.answerFinished != false || isHeld(sessionID: sessionID, callID: next)
                || shownInline.contains(Self.key(sessionID: sessionID, callID: next)) {
            seen.insert(next)
            current = newer
        }
        return current.kind == .none ? nil : current
    }

    /// 第 320 条：引用处的卡片出现了。回答还在写就先记下，结束时一起记成看过；回答已经结束（停下后、重开 App）直接记。
    func noteShownInline(sessionID: UUID, callID: String) {
        guard var widget = widget(sessionID: sessionID, callID: callID), widget.answerFinished == false else { return }
        if answeringSessions.contains(sessionID) {
            shownInline.insert(Self.key(sessionID: sessionID, callID: callID))
        } else {
            widget.answerFinished = true
            write(widget)
        }
    }

    /// 第 320 条：给过引用、回答正常写完、正文里却没引用到的图，按画的先后放在回答最后。
    /// `referenced` 是正式回答里写到的编号；引用了旧版的，后面换上的那几版也算引用到了。
    /// 停下、中断、出错的回答里画的（`answerFinished` 不是 true）不放（第 183 条）；被这条回答里写完的新版本换掉的不放。
    func unreferencedWidgets(sessionID: UUID, callIDs: [String], referenced: [String]) -> [Widget] {
        var covered: Set<String> = []
        for id in referenced {
            var current: String? = id
            while let next = current, !covered.contains(next) {
                covered.insert(next)
                current = widget(sessionID: sessionID, callID: next)?.replacedBy
            }
        }
        return callIDs.compactMap { id in
            guard !covered.contains(id), let widget = widget(sessionID: sessionID, callID: id),
                  widget.answerRef == true, widget.kind != .none, widget.answerFinished == true,
                  !isHeld(sessionID: sessionID, callID: id),
                  widget.replacedBy.map({ self.widget(sessionID: sessionID, callID: $0)?.answerFinished == false }) ?? true else {
                return nil
            }
            return widget
        }
    }

    /// 内存里有的截图。卡片 body 里只查这个，不读文件。
    func cachedSnapshot(sessionID: UUID, callID: String, darkMode: Bool) -> UIImage? {
        snapshots[Self.snapshotKey(sessionID: sessionID, callID: callID, darkMode: darkMode)]?.image
    }

    /// 内存里没有就在后台从文件读、解好码再记进来（第 166 条，原来在 body 里当场读）；文件没有是 nil。
    func snapshot(sessionID: UUID, callID: String, darkMode: Bool) async -> UIImage? {
        let key = Self.snapshotKey(sessionID: sessionID, callID: callID, darkMode: darkMode)
        if let cached = snapshots[key] { return cached.image }
        let url = fileURL(sessionID: sessionID, callID: callID, extension: Self.snapshotExtension(darkMode: darkMode))
        // 和写截图排在同一条队列上：刚存、还没写完的也读得到。
        let image: UIImage? = await withCheckedContinuation { continuation in
            fileQueue.async { continuation.resume(returning: UIImage(contentsOfFile: url.path)?.preparingForDisplay()) }
        }
        if let cached = snapshots[key] { return cached.image }
        guard let image else { return nil }
        cacheSnapshot(image, sessionID: sessionID, callID: callID, darkMode: darkMode)
        return image
    }

    /// 打开对话时先读进来的（最底下两屏的卡片，加载画面结束前读好，第 166 条）。只读文件，没有的不重画。
    func preloadSnapshots(sessionID: UUID, callIDs: [String], darkMode: Bool) async {
        for callID in callIDs where cardWidget(sessionID: sessionID, callID: callID) != nil {
            _ = await snapshot(sessionID: sessionID, callID: callID, darkMode: darkMode)
        }
    }

    func isSnapshotFailed(sessionID: UUID, callID: String, darkMode: Bool) -> Bool {
        failedSnapshotKeys.contains(Self.snapshotKey(sessionID: sessionID, callID: callID, darkMode: darkMode))
    }

    /// 卡片在没有截图的那种深浅色下出现时叫一下：排队在屏幕外重跑页面补一张。已有、已排的不重复；
    /// 失败过的这次再试（卡片滑回来才叫，第 166 条；原来失败过就再也不补，框一直空着）。
    func requestSnapshot(_ widget: Widget, darkMode: Bool) {
        let key = Self.snapshotKey(sessionID: widget.sessionID, callID: widget.callID, darkMode: darkMode)
        let url = fileURL(sessionID: widget.sessionID, callID: widget.callID, extension: Self.snapshotExtension(darkMode: darkMode))
        guard widget.kind != .none, !queuedSnapshotKeys.contains(key), snapshots[key] == nil,
              !fileManager.fileExists(atPath: url.path) else { return }
        failedSnapshotKeys.remove(key)
        queuedSnapshotKeys.insert(key)
        snapshotQueue.append((widget, darkMode))
        renderQueuedSnapshotsIfNeeded()
    }

    func isSnapshotPending(sessionID: UUID, callID: String, darkMode: Bool) -> Bool {
        queuedSnapshotKeys.contains(Self.snapshotKey(sessionID: sessionID, callID: callID, darkMode: darkMode))
    }

    private func renderQueuedSnapshotsIfNeeded() {
        guard !isRenderingSnapshots else { return }
        isRenderingSnapshots = true
        Task { @MainActor [weak self] in
            while let self, !self.snapshotQueue.isEmpty {
                // 第 183 条：在后台截不了图，先停下，回到前台（`activeObserver`）接着补；排着的卡片照旧转圈。
                guard UIApplication.shared.applicationState == .active else { break }
                let (widget, darkMode) = self.snapshotQueue.removeFirst()
                let key = Self.snapshotKey(sessionID: widget.sessionID, callID: widget.callID, darkMode: darkMode)
                var request = JavaScriptSandbox.RunRequest(code: widget.code)
                request.html = widget.html
                request.display = widget.kind
                request.width = CGFloat(widget.width)
                request.height = CGFloat(widget.height)
                request.darkMode = darkMode
                request.timeout = JavaScriptSandbox.defaultTimeout
                request.libraries = widget.libraries
                request.savedState = self.state(sessionID: widget.sessionID, callID: widget.callID)
                // 补的截图要和记录里的大小一致（卡片大小不变），不再量内容。
                request.fixedSize = true
                let result = await JavaScriptSandbox().run(request)
                if let image = result.snapshot {
                    self.storeSnapshot(image, widget: widget, darkMode: darkMode)
                } else if UIApplication.shared.applicationState != .active {
                    // 补到一半切到了后台：放回去，回到前台再补，不记失败。
                    self.snapshotQueue.insert((widget, darkMode), at: 0)
                    break
                } else {
                    self.failedSnapshotKeys.insert(key)
                }
                self.queuedSnapshotKeys.remove(key)
                self.revision += 1
            }
            self?.isRenderingSnapshots = false
        }
    }

    // MARK: 写

    func save(_ widget: Widget, snapshot: UIImage?, darkMode: Bool) {
        var widget = widget
        // 第 183 条：回答进行中画的，等回答正常写完才算数。
        if answeringSessions.contains(widget.sessionID) { widget.answerFinished = false }
        let key = Self.key(sessionID: widget.sessionID, callID: widget.callID)
        widgets[key] = widget
        knownMissing.remove(key)
        let directory = directoryURL(sessionID: widget.sessionID)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(widget) {
            try? data.write(to: fileURL(sessionID: widget.sessionID, callID: widget.callID, extension: "json"), options: .atomic)
        }
        // 同一个调用 ID 重新保存（重试）时两种截图、存过的 localStorage 都作废。
        states.removeValue(forKey: key)
        unsavedStateKeys.remove(key)
        try? fileManager.removeItem(at: fileURL(sessionID: widget.sessionID, callID: widget.callID, extension: "state.json"))
        for dark in [false, true] {
            removeSnapshot(Self.snapshotKey(sessionID: widget.sessionID, callID: widget.callID, darkMode: dark))
            try? fileManager.removeItem(at: fileURL(sessionID: widget.sessionID, callID: widget.callID, extension: Self.snapshotExtension(darkMode: dark)))
        }
        failedSnapshotKeys.remove(Self.snapshotKey(sessionID: widget.sessionID, callID: widget.callID, darkMode: !darkMode))
        if let snapshot {
            storeSnapshot(snapshot, widget: widget, darkMode: darkMode)
        }
        revision += 1
    }

    func beginDrawing(sessionID: UUID, callID: String) {
        drawings.insert(Self.key(sessionID: sessionID, callID: callID))
    }

    /// 没画出来：记录拿掉。
    func endDrawing(sessionID: UUID, callID: String) {
        drawings.remove(Self.key(sessionID: sessionID, callID: callID))
    }

    /// 第 118 条：画好了。回答还没结束就扣着，结束时由 `answerDidFinish` 放出来。存好之后、换掉旧的之前叫。
    func didFinishDrawing(sessionID: UUID, callID: String) {
        if answeringSessions.contains(sessionID) { held.insert(Self.key(sessionID: sessionID, callID: callID)) }
        revision += 1
    }

    /// 第 118 条：这个对话开始一条回答 / 这条回答结束（写完、停止、出错都走这里，见 `ChatStore.finishSendOperation`）。
    func answerDidStart(sessionID: UUID) {
        answeringSessions.insert(sessionID)
    }

    /// `finishedCallIDs`：这条回答正常写完时，它画过的调用（ChatStore 按回答里的工具记录给；停下、中断、出错给空的）。
    /// 第 183 条（11-14 用户："没有正常结束 包括手动暂停 不要突然出现svg"）：只有这些放出来；其余扣着的一直不显示。
    /// 中断后续上、最后写完的回答，前面那段画的也在里面，一起放出来。
    func answerDidFinish(sessionID: UUID, finishedCallIDs: Set<String> = []) {
        answeringSessions.remove(sessionID)
        let prefix = sessionID.uuidString + "/"
        var changed = false
        // 第 320 条：在正文引用处已经给用户看过的，停下、出错也算数（用户定"图留着"）。
        let shown = shownInline.filter { $0.hasPrefix(prefix) }
        shownInline.subtract(shown)
        for callID in finishedCallIDs.union(shown.map { String($0.dropFirst(prefix.count)) }) {
            guard var widget = widget(sessionID: sessionID, callID: callID), widget.answerFinished == false else { continue }
            widget.answerFinished = true
            write(widget)
            changed = true
        }
        let released = held.filter { $0.hasPrefix(prefix) }
        guard !released.isEmpty else {
            if changed { revision += 1 }
            return
        }
        held.subtract(released)
        // 被换掉、不会再出来的那些，"正在画"的记录一并清掉（要出来的卡片出现时自己拿走）。
        for key in released {
            let callID = String(key.dropFirst(prefix.count))
            if cardWidget(sessionID: sessionID, callID: callID) == nil { drawings.remove(key) }
        }
        revision += 1
    }

    /// 刚画的（卡片第一次出来要淡入）。
    func isDrawing(sessionID: UUID, callID: String) -> Bool {
        drawings.contains(Self.key(sessionID: sessionID, callID: callID))
    }

    /// 画好的卡片出来时拿走（不刷新别的卡片）。
    func takeDrawing(sessionID: UUID, callID: String) {
        drawings.remove(Self.key(sessionID: sessionID, callID: callID))
    }

    /// 新版本换掉旧小部件（第 78 条③）：旧的记下被谁换掉、写回文件；正在跑的停掉。旧的截图和存的东西留着不删。
    @discardableResult
    func markReplaced(sessionID: UUID, callID: String, by newCallID: String) -> Bool {
        guard callID != newCallID, var old = widget(sessionID: sessionID, callID: callID) else { return false }
        old.replacedBy = newCallID
        write(old)
        // 第 118 条：新的还扣着时旧卡片照旧显示、照旧能操作；回答结束旧卡片消失，离开屏幕时自己停。
        if !isHeld(sessionID: sessionID, callID: newCallID) {
            onScreen.removeAll { $0.sessionID == sessionID && $0.callID == callID }
            setLive(callID, false)
            startNextIfIdle()
        }
        revision += 1
        return true
    }

    /// 第 270 条：卡片内容长出来多少以内不加高（量出来差一两点不算，免得一打开就改记录、重截图）。
    static let growSlack: Double = 2

    /// 第 270 条（11-27 用户："这个高度为啥还对不上 … 这个游戏界面很容易上下滑动""我觉得最好高度自适应"）：
    /// 聊天里活的卡片内容长高了（切到更高的页签、点开了什么），卡片跟着长高：只长不缩，最高 1024，记进记录，下次打开也这么高
    /// （聊天列表行高缓存的键里有卡片大小，跟着换）。原来那两张截图是旧大小，扔掉：活页面过一会儿截一张新的（`replaceSnapshot`），另一种深浅色要时再补。
    /// 长了返回新高度，没长返回 nil。
    @discardableResult
    func grow(sessionID: UUID, callID: String, contentHeight: Double) -> Double? {
        guard contentHeight.isFinite, var widget = widget(sessionID: sessionID, callID: callID), widget.fixedHeight != true else { return nil }
        let target = min(Double(JavaScriptSandbox.maxHeight), contentHeight.rounded(.up))
        guard target > widget.height + Self.growSlack else { return nil }
        widget.height = target
        write(widget)
        for darkMode in [false, true] {
            let key = Self.snapshotKey(sessionID: sessionID, callID: callID, darkMode: darkMode)
            guard !queuedSnapshotKeys.contains(key) else { continue }
            removeSnapshot(key)
            failedSnapshotKeys.remove(key)
            try? fileManager.removeItem(at: fileURL(sessionID: sessionID, callID: callID, extension: Self.snapshotExtension(darkMode: darkMode)))
        }
        revision += 1
        return target
    }

    /// 改了一项的小部件记录：内存里换掉，文件写回。
    private func write(_ widget: Widget) {
        widgets[Self.key(sessionID: widget.sessionID, callID: widget.callID)] = widget
        if let data = try? JSONEncoder().encode(widget) {
            try? data.write(to: fileURL(sessionID: widget.sessionID, callID: widget.callID, extension: "json"), options: .atomic)
        }
    }

    private func storeSnapshot(_ snapshot: UIImage, widget: Widget, darkMode: Bool) {
        cacheSnapshot(snapshot, sessionID: widget.sessionID, callID: widget.callID, darkMode: darkMode)
        let pngURL = fileURL(sessionID: widget.sessionID, callID: widget.callID, extension: Self.snapshotExtension(darkMode: darkMode))
        // 编 PNG 几十毫秒，不占主线程。
        fileQueue.async {
            guard let data = snapshot.pngData() else { return }
            try? data.write(to: pngURL, options: .atomic)
        }
    }

    func removeSession(_ sessionID: UUID) {
        let prefix = sessionID.uuidString + "/"
        widgets = widgets.filter { !$0.key.hasPrefix(prefix) }
        for key in snapshots.keys where key.hasPrefix(prefix) { removeSnapshot(key) }
        recentCards.removeAll { $0.hasPrefix(prefix) }
        bottomCards = bottomCards.filter { !$0.hasPrefix(prefix) }
        terminatedCards = terminatedCards.filter { !$0.hasPrefix(prefix) }
        recentSessions.removeAll { $0 == sessionID }
        snapshotQueue.removeAll { $0.widget.sessionID == sessionID }
        queuedSnapshotKeys = queuedSnapshotKeys.filter { !$0.hasPrefix(prefix) }
        failedSnapshotKeys = failedSnapshotKeys.filter { !$0.hasPrefix(prefix) }
        knownMissing = knownMissing.filter { !$0.hasPrefix(prefix) }
        states = states.filter { !$0.key.hasPrefix(prefix) }
        unsavedStateKeys = unsavedStateKeys.filter { !$0.hasPrefix(prefix) }
        drawings = drawings.filter { !$0.hasPrefix(prefix) }
        held = held.filter { !$0.hasPrefix(prefix) }
        shownInline = shownInline.filter { !$0.hasPrefix(prefix) }
        onScreen.removeAll { $0.sessionID == sessionID }
        // 活的那个可能就在被删的对话里；不去分辨，一律停掉（停掉没有代价）。
        liveCallID = nil
        // 等排在前面的截图写完再删（一般没有要等的；有也就几十毫秒），删完返回时目录一定没了。
        let directory = directoryURL(sessionID: sessionID)
        fileQueue.sync { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: 截图占的内存（第 166 条）

    /// 卡片上屏（所有卡片，不只可交互的）。`bottom`：在对话最底下两屏里，图一直留着。
    func cardAppeared(sessionID: UUID, callID: String, bottom: Bool) {
        let key = Self.key(sessionID: sessionID, callID: callID)
        recentCards.removeAll { $0 == key }
        recentCards.append(key)
        if recentCards.count > Self.recentCardCount { recentCards.removeFirst(recentCards.count - Self.recentCardCount) }
        if bottom { bottomCards.insert(key) } else { bottomCards.remove(key) }
    }

    private func cacheSnapshot(_ image: UIImage, sessionID: UUID, callID: String, darkMode: Bool) {
        let key = Self.snapshotKey(sessionID: sessionID, callID: callID, darkMode: darkMode)
        removeSnapshot(key)
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height }
            ?? Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        snapshots[key] = CachedSnapshot(image: image, cost: cost, sessionID: sessionID, card: Self.key(sessionID: sessionID, callID: callID))
        sessionSnapshotBytes[sessionID, default: 0] += cost
        trimSnapshots(sessionID: sessionID)
    }

    private func removeSnapshot(_ key: String) {
        guard let entry = snapshots.removeValue(forKey: key) else { return }
        sessionSnapshotBytes[entry.sessionID, default: 0] -= entry.cost
        if sessionSnapshotBytes[entry.sessionID] == 0 { sessionSnapshotBytes.removeValue(forKey: entry.sessionID) }
    }

    /// 这个对话超了 150MB：按卡片在对话里的先后，离最近上屏的那几张最远的先扔；最近上屏的、最底下两屏的不扔（扔不够就先超着）。
    private func trimSnapshots(sessionID: UUID) {
        guard (sessionSnapshotBytes[sessionID] ?? 0) > snapshotByteLimit else { return }
        let prefix = sessionID.uuidString + "/"
        let order = cardOrder?(sessionID) ?? []
        let position = Dictionary(order.enumerated().map { (prefix + $0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let shown = recentCards.compactMap { position[$0] }
        func distance(_ card: String) -> Int {
            guard let index = position[card] else { return .max }
            return shown.map { abs($0 - index) }.min() ?? .max
        }
        let candidates = snapshots.filter { $0.value.sessionID == sessionID
            && !recentCards.contains($0.value.card) && !bottomCards.contains($0.value.card) }
            .map { (key: $0.key, distance: distance($0.value.card)) }
            .sorted { $0.distance > $1.distance }
        for candidate in candidates {
            guard (sessionSnapshotBytes[sessionID] ?? 0) > snapshotByteLimit else { return }
            removeSnapshot(candidate.key)
        }
    }

    /// 切走的对话只留最底下两屏的图；最近切走的 3 个对话以外的全放掉。
    private func releaseSnapshots(leaving sessionID: UUID) {
        recentSessions.removeAll { $0 == sessionID }
        recentSessions.append(sessionID)
        if recentSessions.count > 3 { recentSessions.removeFirst(recentSessions.count - 3) }
        for (key, entry) in snapshots where entry.sessionID != activeSessionID
            && (!recentSessions.contains(entry.sessionID) || !bottomCards.contains(entry.card)) {
            removeSnapshot(key)
        }
    }

    /// 退到后台、内存紧张：只留正在看的对话最近上屏的那几张和最底下两屏的，别的放掉（文件都在，滑到了再读）。
    private func releaseSnapshotsOffScreen() {
        for (key, entry) in snapshots where (activeSessionID.map { entry.sessionID != $0 } ?? false)
            || !(recentCards.contains(entry.card) || bottomCards.contains(entry.card)) {
            removeSnapshot(key)
        }
    }

    // MARK: 活的小部件

    func setLive(_ callID: String, _ live: Bool) {
        if live {
            liveCallID = callID
        } else if liveCallID == callID {
            liveCallID = nil
        }
    }

    func isLive(_ callID: String) -> Bool { liveCallID == callID }

    /// 可交互卡片出现在屏幕上 / 离开屏幕（第 74 条）。离开的是活的就停掉，换下一个。
    func interactiveCardAppeared(sessionID: UUID, callID: String) {
        terminatedCards.remove(Self.key(sessionID: sessionID, callID: callID))
        if !onScreen.contains(where: { $0.sessionID == sessionID && $0.callID == callID }) {
            onScreen.append((sessionID, callID))
        }
        startNextIfIdle()
    }

    func interactiveCardDisappeared(sessionID: UUID, callID: String) {
        onScreen.removeAll { $0.sessionID == sessionID && $0.callID == callID }
        setLive(callID, false)
        startNextIfIdle()
    }

    /// 第 166 条：活的页面进程被系统杀了（内存紧时会）：停掉、盖回截图；不在原地反复建，滑走再滑回来或点一下才重新跑。
    func liveTerminated(sessionID: UUID, callID: String) {
        terminatedCards.insert(Self.key(sessionID: sessionID, callID: callID))
        setLive(callID, false)
        startNextIfIdle()
    }

    /// 点了一个还没跑的卡片（屏幕上同时有两个时）：换它跑。
    func activate(sessionID: UUID, callID: String) {
        terminatedCards.remove(Self.key(sessionID: sessionID, callID: callID))
        pendingStart?.cancel()
        pendingStart = Task { @MainActor [weak self] in
            // 重启后断网规则可能还没编（工具跑过才会编），先编好再活。
            await JavaScriptSandbox.prepareRules()
            guard !Task.isCancelled else { return }
            self?.liveCallID = callID
        }
    }

    private func startNextIfIdle() {
        guard liveCallID == nil,
              let next = onScreen.first(where: { (activeSessionID == nil || $0.sessionID == activeSessionID)
                  && !terminatedCards.contains(Self.key(sessionID: $0.sessionID, callID: $0.callID)) }) else {
            return
        }
        pendingStart?.cancel()
        pendingStart = Task { @MainActor [weak self] in
            // 等一下再开：滑过去一闪而过的不建 WebView，也不在刚出现那一下建。
            try? await Task.sleep(for: .milliseconds(350))
            await JavaScriptSandbox.prepareRules()
            guard let self, !Task.isCancelled, self.liveCallID == nil,
                  self.onScreen.contains(where: { $0.sessionID == next.sessionID && $0.callID == next.callID }),
                  self.activeSessionID == nil || next.sessionID == self.activeSessionID else { return }
            self.liveCallID = next.callID
        }
    }

    /// 内存紧张：活的停掉、缓存的图放掉（磁盘上都在）。回归也用它模拟"重开对话"。
    func handleMemoryWarning() {
        pendingStart?.cancel()
        liveCallID = nil
        releaseSnapshotsOffScreen()
        widgets.removeAll()
        writeUnsavedStates()
        states.removeAll()
    }

    // MARK: 手指按在小部件里自己处理拖动的地方（第 78 条②）

    /// 活的那个小部件报上来的区域（小部件视图坐标）。同一时间只有一个活的，只记一份。
    private weak var grabWebView: UIView?
    private var grabRegions: [CGRect] = []

    func setGrabRegions(_ regions: [CGRect], webView: UIView) {
        grabWebView = webView
        grabRegions = regions
    }

    func clearGrabRegions(webView: UIView) {
        guard grabWebView === webView else { return }
        grabWebView = nil
        grabRegions = []
    }

    /// 聊天列表要开始滑之前问：手指按下的地方（列表坐标）在不在活小部件自己处理拖动的区域里。
    func grabsTouch(at point: CGPoint, in list: UIView) -> Bool {
        guard let webView = grabWebView, !grabRegions.isEmpty, webView.window != nil, webView.isDescendant(of: list) else {
            return false
        }
        let local = list.convert(point, to: webView)
        return webView.bounds.contains(local) && grabRegions.contains { $0.contains(local) }
    }

    // MARK: 小部件自己存的东西（第 74 条）

    func state(sessionID: UUID, callID: String) -> [String: String] {
        let key = Self.key(sessionID: sessionID, callID: callID)
        if let state = states[key] { return state }
        let url = fileURL(sessionID: sessionID, callID: callID, extension: "state.json")
        let state = (try? Data(contentsOf: url))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
        states[key] = state
        return state
    }

    /// 页面里 localStorage 改了（op：set / remove / clear）。写盘攒 0.5 秒一次，App 退到后台时马上写。
    func updateState(sessionID: UUID, callID: String, op: String, key itemKey: String?, value: String?) {
        let key = Self.key(sessionID: sessionID, callID: callID)
        var state = self.state(sessionID: sessionID, callID: callID)
        switch op {
        case "set":
            guard let itemKey, let value else { return }
            state[itemKey] = value
        case "remove":
            guard let itemKey else { return }
            state.removeValue(forKey: itemKey)
        case "clear":
            state.removeAll()
        default:
            return
        }
        states[key] = state
        unsavedStateKeys.insert(key)
        stateSaveTask?.cancel()
        stateSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.writeUnsavedStates()
        }
    }

    private func writeUnsavedStates() {
        stateSaveTask?.cancel()
        stateSaveTask = nil
        for key in unsavedStateKeys {
            guard let state = states[key], let separator = key.firstIndex(of: "/"),
                  let sessionID = UUID(uuidString: String(key[..<separator])) else { continue }
            let callID = String(key[key.index(after: separator)...])
            let url = fileURL(sessionID: sessionID, callID: callID, extension: "state.json")
            if state.isEmpty {
                try? fileManager.removeItem(at: url)
            } else if let data = try? JSONSerialization.data(withJSONObject: state) {
                try? fileManager.createDirectory(at: directoryURL(sessionID: sessionID), withIntermediateDirectories: true)
                try? data.write(to: url, options: .atomic)
            }
        }
        unsavedStateKeys.removeAll()
    }

    /// 用户在活的小部件上操作过（存了东西）：截一张现在的样子换掉这种深浅色的截图，免得停下来又变回一开始的样子；
    /// 另一种深浅色的那张作废，下次要用时带着存的东西重跑补截。
    func replaceSnapshot(_ image: UIImage, sessionID: UUID, callID: String, darkMode: Bool) {
        guard let widget = widget(sessionID: sessionID, callID: callID) else { return }
        storeSnapshot(image, widget: widget, darkMode: darkMode)
        let otherKey = Self.snapshotKey(sessionID: sessionID, callID: callID, darkMode: !darkMode)
        guard !queuedSnapshotKeys.contains(otherKey) else { return }
        removeSnapshot(otherKey)
        failedSnapshotKeys.remove(otherKey)
        try? fileManager.removeItem(at: fileURL(sessionID: sessionID, callID: callID, extension: Self.snapshotExtension(darkMode: !darkMode)))
    }

    // MARK: 路径

    static func key(sessionID: UUID, callID: String) -> String {
        sessionID.uuidString + "/" + callID
    }

    static func snapshotKey(sessionID: UUID, callID: String, darkMode: Bool) -> String {
        key(sessionID: sessionID, callID: callID) + (darkMode ? "/dark" : "/light")
    }

    static func snapshotExtension(darkMode: Bool) -> String { darkMode ? "dark.png" : "light.png" }

    /// 调用 ID 是模型给的，什么字符都可能有；文件名用它的哈希。
    static func fileStem(callID: String) -> String {
        let digest = SHA256.hash(data: Data(callID.utf8))
        return digest.prefix(16).lowercaseHex
    }

    private var baseDirectory: URL {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return support.appendingPathComponent("JSWidgets", isDirectory: true)
    }

    func directoryURL(sessionID: UUID) -> URL {
        baseDirectory.appendingPathComponent(sessionID.uuidString, isDirectory: true)
    }

    private func fileURL(sessionID: UUID, callID: String, extension ext: String) -> URL {
        directoryURL(sessionID: sessionID).appendingPathComponent(Self.fileStem(callID: callID) + "." + ext)
    }
}

// MARK: - AI 问你问题（2026-10-22 晚，问题清单第 52 条）
// 用户发来 Claude 手机版问答卡的截图："我也想把问题的这个功能也加进去 你看着做吧""提示词 规则啥的看着做吧"。
// 模型调用 ask_user 问 1～4 道选择题；聊天输入框上面出一张卡（ChatInputAccessoryViews.UserQuestionSheet），用户选完交回去。
// 每道题 App 自己加一行"其他"让用户写字；用户关掉卡片 = 跳过，模型按自己的判断继续。跟着 Agent 模式开关，不走权限询问（它本身就是问）。

/// 一道题：问话、卡片顶上的小标签、2～4 个选项（每个一句粗体名字 + 一行说明）、能不能多选。
struct UserQuestion: Equatable, Sendable {
    struct Option: Equatable, Sendable {
        let label: String
        let description: String
    }

    let question: String
    let header: String
    let options: [Option]
    let multiSelect: Bool
}

/// 用户对一道题的回答：选了哪几个（按 label），"其他"里写了什么。
struct UserQuestionAnswer: Equatable, Sendable {
    var selected: [String]
    var other: String?
}

/// 问问题要找聊天那边：出卡片、等用户。由 ChatStore 实现；返回 nil = 用户关掉了卡片（或点了停止）。
@MainActor
protocol UserQuestionHost: AnyObject {
    func askUserQuestions(_ questions: [UserQuestion], sessionID: UUID, toolCallID: String) async -> [UserQuestionAnswer]?
}

extension ToolDefinition {
    static let askUser = ToolDefinition(
        name: "ask_user",
        description: """
        在卡片上问用户 1～4 道选择题，等用户选完再接着做。实在拿不准、或者用户问得太模糊时用，尤其是用户的选择会改变你接下来怎么做的：\
        几种做法各有取舍、要求有歧义、要用户定偏好或范围。能自己合理决定的不要问；不要用它问"可以开始了吗""还有别的吗"。\
        每道题 2～4 个选项：label 简短（几个字），description 一句话说清选它会怎样；推荐的放第一个，label 末尾加"（推荐）"。\
        App 会在每道题最后自动加一行"其他"让用户自己写，你不要再加"其他"。要问的一次问完，不要连着调用好几次。\
        结果 answers 按题目顺序给出用户选的 label 和"其他"里写的话，用户写的话优先于选项；用户也可能直接关掉卡片（skipped），那就按你的判断继续，并告诉用户你是怎么定的。
        """,
        parameters: [
            "type": .string("object"),
            "properties": .object([
                "purpose": .object([
                    "type": .string("string"),
                    "description": .string("必填。本次调用的真实意图，不超过 60 个中文字。"),
                    "maxLength": .number(60)
                ]),
                "user_message": .object([
                    "type": .string("string"),
                    "description": .string("必填。给用户看的一句说明，比如为什么要问。"),
                    "maxLength": .number(120)
                ]),
                "questions": .object([
                    "type": .string("array"),
                    "minItems": .number(1),
                    "maxItems": .number(4),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "question": .object([
                                "type": .string("string"),
                                "description": .string("问话，完整的一句，以问号结尾。"),
                                "maxLength": .number(120)
                            ]),
                            "header": .object([
                                "type": .string("string"),
                                "description": .string("可选。卡片顶上的小标签，几个字，比如“范围”“做法”。"),
                                "maxLength": .number(12)
                            ]),
                            "options": .object([
                                "type": .string("array"),
                                "minItems": .number(2),
                                "maxItems": .number(4),
                                "items": .object([
                                    "type": .string("object"),
                                    "properties": .object([
                                        "label": .object([
                                            "type": .string("string"),
                                            "description": .string("选项的名字，几个字；同一道题里不要重复。"),
                                            "maxLength": .number(30)
                                        ]),
                                        "description": .object([
                                            "type": .string("string"),
                                            "description": .string("一句话说明选它会怎样。"),
                                            "maxLength": .number(120)
                                        ])
                                    ]),
                                    "required": .array([.string("label"), .string("description")]),
                                    "additionalProperties": .bool(false)
                                ])
                            ]),
                            "multi_select": .object([
                                "type": .string("boolean"),
                                "description": .string("可选。能选多个时填 true；默认只能选一个。")
                            ])
                        ]),
                        "required": .array([.string("question"), .string("options")]),
                        "additionalProperties": .bool(false)
                    ])
                ])
            ]),
            "required": .array([.string("purpose"), .string("user_message"), .string("questions")]),
            "additionalProperties": .bool(false)
        ]
    )
}

@MainActor
final class UserQuestionTool {
    static let shared = UserQuestionTool()
    weak var host: UserQuestionHost?

    /// 读出题目：1～4 道，每道 2～4 个选项、名字不重复；模型自己加的"其他"去掉（App 会加）。不合格返回 nil。
    nonisolated static func questions(from toolCall: ToolCall) -> [UserQuestion]? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(toolCall.argumentsJSON.utf8))) as? [String: Any],
              let items = object["questions"] as? [[String: Any]], (1...4).contains(items.count) else { return nil }
        func clean(_ value: Any?, _ limit: Int) -> String {
            String(((value as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
        }
        var questions: [UserQuestion] = []
        for item in items {
            let question = clean(item["question"], 120)
            let options = ((item["options"] as? [[String: Any]]) ?? []).compactMap { option -> UserQuestion.Option? in
                let label = clean(option["label"], 30)
                guard !label.isEmpty, !["其他", "其它", "other"].contains(label.lowercased()) else { return nil }
                return UserQuestion.Option(label: label, description: clean(option["description"], 120))
            }
            guard !question.isEmpty, (2...4).contains(options.count), Set(options.map(\.label)).count == options.count else { return nil }
            questions.append(UserQuestion(question: question, header: clean(item["header"], 12), options: options,
                                          multiSelect: (item["multi_select"] as? Bool) ?? false))
        }
        return questions
    }

    func execute(_ toolCall: ToolCall, sessionID: UUID) async -> ToolResult {
        guard let questions = Self.questions(from: toolCall) else {
            return Self.result(toolCall, [
                "ok": false, "error_code": "invalid_arguments",
                "error": "questions 要 1～4 道题，每道题 2～4 个选项，选项名字不重复，不要自己加“其他”。",
                "guidance": "按工具说明改好题目再调用一次。"
            ])
        }
        guard let host else {
            return Self.result(toolCall, ["ok": false, "error_code": "no_ui", "error": "现在没法给用户出问题卡。", "guidance": "直接在回答里问用户。"])
        }
        let answers = await host.askUserQuestions(questions, sessionID: sessionID, toolCallID: toolCall.id)
        if Task.isCancelled {
            return Self.result(toolCall, ["ok": false, "error_code": "cancelled", "error": "用户已停止。", "guidance": "不要再重试。"])
        }
        guard let answers, answers.count == questions.count else {
            return Self.result(toolCall, [
                "ok": true, "skipped": true, "answers": [] as [Any],
                "note": "用户没有回答就关掉了问题卡。按你自己的判断继续，并告诉用户你是怎么定的；不要马上再问同样的问题。"
            ])
        }
        let rows: [[String: Any]] = zip(questions, answers).map { question, answer in
            var row: [String: Any] = ["question": question.question, "selected": answer.selected]
            if let other = answer.other, !other.isEmpty { row["other"] = other }
            return row
        }
        return Self.result(toolCall, [
            "ok": true, "answers": rows,
            "note": "这是用户在问题卡上的回答，是用户本人的选择；other 是用户自己写的话，和选项冲突时以它为准。按用户选的接着做。"
        ])
    }

    /// 一道题的回答：选的和"其他"里写的用"、"连起来，自己写的照原样（第 71 条起不加引号）；都没有是空串。
    nonisolated private static func answerText(_ row: [String: Any]) -> String {
        let selected = (row["selected"] as? [String]) ?? []
        let other = ((row["other"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (selected + (other.isEmpty ? [] : [other])).joined(separator: "、")
    }

    /// 聊天里那一段做完后的文字：问答卡片没存题目时只显示它，复制整条回答时也是它。
    /// 第 71 条起写"答：…"（几道题用"；"连），没回答是"答：未回复"（原来是"你选了：…""你没回答问题，AI 自己定"）。
    nonisolated static func completedText(_ object: [String: Any]) -> String {
        let rows: [[String: Any]] = object["skipped"] as? Bool == true ? [] : (object["answers"] as? [[String: Any]]) ?? []
        let text = rows.map(answerText).filter { !$0.isEmpty }.joined(separator: "；")
        return "答：" + (text.isEmpty ? AskedQuestion.unanswered : String(text.prefix(60)))
    }

    /// 聊天里那张问答卡片要存的（第 63 条）：每道题和你的回答（第 71 条起不再存选项说明）。
    /// 关掉卡片没回答的，每道题的回答都是 nil。题目读不出来返回 nil（卡片照旧只写上面那句）。
    nonisolated static func askedQuestions(_ toolCall: ToolCall, result object: [String: Any]) -> [AskedQuestion]? {
        guard let questions = questions(from: toolCall) else { return nil }
        let rows = (object["answers"] as? [[String: Any]]) ?? []
        return questions.enumerated().map { index, question in
            let answer = rows.indices.contains(index) ? answerText(rows[index]) : ""
            return AskedQuestion(question: question.question, answer: answer.isEmpty ? nil : answer)
        }
    }

    private static func result(_ toolCall: ToolCall, _ object: [String: Any]) -> ToolResult {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return ToolResult(toolCallID: toolCall.id, name: toolCall.name, content: String(decoding: data, as: UTF8.self))
    }
}

/// 第 183 条（11-14 用户："看看哪里可以优化 让ai用着更顺手"，手机上那段 3D 对话：改了 10 版，每版整段重写 2 万多字，
/// 两次出错都出在重写时；有一次 replaces 指到了失败的那次，旧卡片没换掉）：run_javascript 跑之前先在这里准备好参数。
/// ① replaces / edit_of 里的 tool_ref 换成 call_id；replaces 指到没画出东西的那次（失败了），顺着那次自己的 replaces / edit_of
///    往前找真正要换的卡片（最多 5 层）。
/// ② edit_of + edits：拿上一版的 code / html——有小部件记录的用记录里的（那是实际跑过的全文），没有的从工具记录里的参数还原，
///    参数本身也是 edit_of 的就接着往前还原（最多 10 层）——按 edits 一处处替换（old 必须恰好出现一次），没写的 display、title、
///    大小、libraries 照上一版；出画面的、没写 replaces 时换掉上一版那张卡片。工具记录里留模型发来的原参数，跑的时候用拼好的全文。
@MainActor
enum JSEditResolver {
    enum Prepared: Sendable {
        case ready(ToolCall, replacing: String?)
        case failure(ToolResult)
    }

    struct Source {
        var code: String
        var html: String
        /// 没写就照上一版的参数（display、title、width、height、libraries）。
        var inherited: [String: Any]
        /// 上一版（或顺着往前找到的）画出来的卡片。
        var widget: JSWidgetStore.Widget?
    }

    static let maxEdits = 50
    static let inheritedKeys = ["display", "title", "width", "height", "libraries"]

    static func prepare(_ toolCall: ToolCall, session: ChatSession) -> Prepared {
        guard var object = arguments(toolCall.argumentsJSON) else {
            return .ready(toolCall, replacing: nil) // 参数不是 JSON：交给执行器照常报错。
        }
        var replacing = nonEmpty(object["replaces"]).map { resolveReplaces($0, session: session) }
        guard let rawBase = nonEmpty(object["edit_of"]) else {
            return .ready(toolCall, replacing: replacing)
        }
        guard ((object["code"] as? String) ?? "").isEmpty, ((object["html"] as? String) ?? "").isEmpty else {
            return .failure(failure(toolCall, code: "edit_conflict",
                                    error: "用了 edit_of 就不要再写 code / html（code 填空字符串）：App 用上一版加 edits 拼出全文。",
                                    guidance: "要整段重写就去掉 edit_of 和 edits；只改几处就把改动写进 edits。"))
        }
        guard var source = source(of: callID(for: rawBase, session: session), session: session, depth: 0) else {
            return .failure(failure(toolCall, code: "edit_base_not_found",
                                    error: "edit_of 指的 \(rawBase.prefix(40)) 不是这个对话里能找到的 run_javascript 调用，或者它的改动拼不出来。",
                                    guidance: "edit_of 填之前一次 run_javascript 的 call_id 或 tool_ref；找不到就整段重写 code。"))
        }
        if let error = apply(object["edits"], code: &source.code, html: &source.html) {
            return .failure(failure(toolCall, code: "edit_not_applied", error: error,
                                    guidance: "old 要从上一版原文里原样复制（含空格、换行）；拿不准原文就用 retrieve_tool_history 查上一版，或者整段重写 code。"))
        }
        object["code"] = source.code
        object["html"] = source.html
        for key in inheritedKeys where object[key] == nil {
            if let value = source.inherited[key] { object[key] = value }
        }
        object.removeValue(forKey: "edit_of")
        object.removeValue(forKey: "edits")
        if replacing == nil, let widget = source.widget, widget.kind != .none, (object["display"] as? String ?? "none") != "none" {
            replacing = widget.callID
        }
        var effective = toolCall
        effective.argumentsJSON = JSToolExecutor.jsonString(object)
        return .ready(effective, replacing: replacing)
    }

    /// 按 edits 改：每条的 old 在 code 和 html 里合起来必须恰好出现一次。出错返回给模型看的一句话。
    static func apply(_ value: Any?, code: inout String, html: inout String) -> String? {
        guard let edits = value as? [Any], !edits.isEmpty else {
            return "edits 要是一个非空数组，每条写 old（上一版里的原文）和 new（换成什么）。"
        }
        guard edits.count <= maxEdits else { return "edits 一次最多 \(maxEdits) 条；改动太多就整段重写 code。" }
        for (index, item) in edits.enumerated() {
            guard let edit = item as? [String: Any], let old = edit["old"] as? String, !old.isEmpty,
                  let new = edit["new"] as? String else {
                return "第 \(index + 1) 条 edits 要写 old（上一版里的原文，不能空）和 new（换成什么，可以是空字符串）。"
            }
            let inCode = code.components(separatedBy: old).count - 1
            let inHTML = html.components(separatedBy: old).count - 1
            switch inCode + inHTML {
            case 0:
                return "第 \(index + 1) 条 edits 的 old 在上一版的 code 和 html 里都找不到（要和原文一字不差，含空格和换行；前面几条改过的地方按改过的算）。"
            case 1:
                if inCode == 1 {
                    code = code.replacingOccurrences(of: old, with: new)
                } else {
                    html = html.replacingOccurrences(of: old, with: new)
                }
            default:
                return "第 \(index + 1) 条 edits 的 old 在上一版里出现了 \(inCode + inHTML) 次，多带几行前后文，让它只出现一次。"
            }
        }
        return nil
    }

    /// 上一版的全文：有小部件记录用记录里的；没有就从工具记录的参数还原（参数也是 edit_of 的接着往前还原）。
    static func source(of callID: String, session: ChatSession, depth: Int) -> Source? {
        if let widget = JSWidgetStore.shared.widget(sessionID: session.id, callID: callID) {
            // 第 270 条：高度只有上一版是 AI 写死的才接着用；自适应的不传，这一版照样自适应（传了就成了写死）。
            var inherited: [String: Any] = ["display": widget.display, "title": widget.title, "width": widget.width,
                                            "libraries": widget.libraries]
            if widget.fixedHeight == true { inherited["height"] = widget.height }
            return Source(code: widget.code, html: widget.html, inherited: inherited, widget: widget)
        }
        guard depth < 10, let record = record(callID, session: session), let args = arguments(record.argumentsJSON) else {
            return nil
        }
        let own = args.filter { inheritedKeys.contains($0.key) }
        if let base = nonEmpty(args["edit_of"]) {
            guard var source = source(of: self.callID(for: base, session: session), session: session, depth: depth + 1),
                  apply(args["edits"], code: &source.code, html: &source.html) == nil else {
                return nil
            }
            source.inherited.merge(own) { _, new in new }
            return source
        }
        return Source(code: (args["code"] as? String) ?? "", html: (args["html"] as? String) ?? "", inherited: own, widget: nil)
    }

    /// replaces 指到没画出东西的那次，顺着那次的 replaces / edit_of 往前找有卡片的（最多 5 层）。
    static func resolveReplaces(_ raw: String, session: ChatSession) -> String {
        var id = callID(for: raw, session: session)
        for _ in 0..<5 {
            if JSWidgetStore.shared.widget(sessionID: session.id, callID: id) != nil { return id }
            guard let record = record(id, session: session), let args = arguments(record.argumentsJSON),
                  let next = nonEmpty(args["replaces"]) ?? nonEmpty(args["edit_of"]) else { return id }
            id = callID(for: next, session: session)
        }
        return id
    }

    /// tool_ref（tool_003）换成那次调用的 call_id；本来就是 call_id 的原样。
    static func callID(for raw: String, session: ChatSession) -> String {
        session.referenceLedger.targetUUID(for: raw, type: .tool)
            .flatMap { session.activeBranchToolInteraction(id: $0)?.callID } ?? raw
    }

    private static func record(_ callID: String, session: ChatSession) -> ToolInteractionRecord? {
        session.activeBranchToolInteractions.last { $0.callID == callID && $0.name == ToolDefinition.runJavaScript.name }
    }

    private static func arguments(_ json: String) -> [String: Any]? {
        json.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private static func failure(_ toolCall: ToolCall, code: String, error: String, guidance: String) -> ToolResult {
        ToolResult(toolCallID: toolCall.id, name: toolCall.name, content: JSToolExecutor.jsonString([
            "ok": false, "error_code": code, "error": error, "guidance": guidance
        ]))
    }
}
