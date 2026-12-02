import SwiftUI
import UIKit

// MARK: - 开源声明（第 114 条）

/// 2026-10-30 用户："放到设置页 专门用一个开源声明 打开后分别展示用了哪些 点击后展示详细信息和必要的文件 做全一点"；
/// "有要求的就写 没有要求或者注明的就不管"——清单只收许可证要求附声明的，公有领域等不列。
struct OpenSourceNoticesPage: View {
    @State private var query = ""
    private let catalog = OpenSourceNoticeCatalog.shared

    var body: some View {
        List {
            if let catalog {
                Section {
                    Text("本应用使用了以下开源软件，均未经修改。各项的许可证及其要求随附的声明见详情页；依许可无须随附声明的组件（如公有领域软件）未予列出。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    // 第 144 条（11-01 用户问图标"不会涉及到版权问题吧"，又说"不用在文件里面显示"）：写在这里，文件页面里不写。
                    Text("应用里的文件、文件夹图标由本应用自行绘制，未使用其他公司的商标或图案；图标上的“PDF”“DOCX”等字样只用来标明文件格式。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(catalog.groups, id: \.id) { group in
                    let items = filtered(catalog).filter { $0.group == group.id }
                    if !items.isEmpty {
                        Section {
                            ForEach(items) { notice in
                                NavigationLink {
                                    OpenSourceNoticeDetailPage(notice: notice)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(notice.name)
                                        Text("\(notice.version) · \(notice.license)")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } header: {
                            Text("\(group.title)（\(items.count)）")
                        }
                    }
                }
            } else {
                Text("没有找到开源声明文件。")
                    .foregroundStyle(.secondary)
            }
        }
        .searchable(text: $query, prompt: "搜索名称或许可证")
        .navigationTitle("开源声明")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func filtered(_ catalog: OpenSourceNoticeCatalog) -> [OpenSourceNotice] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return catalog.components }
        return catalog.components.filter {
            $0.name.localizedCaseInsensitiveContains(needle) || $0.license.localizedCaseInsensitiveContains(needle)
                || $0.bundledIn.contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }
}

struct OpenSourceNoticeDetailPage: View {
    let notice: OpenSourceNotice

    var body: some View {
        List {
            Section {
                LabeledContent("版本", value: notice.version)
                LabeledContent("许可证", value: notice.license)
                if let copyright = notice.copyright {
                    labeled("版权", copyright)
                }
                if let usage = notice.usage {
                    LabeledContent("用途", value: usage)
                }
                if !notice.bundledIn.isEmpty {
                    LabeledContent("随附于", value: notice.bundledIn.joined(separator: "、"))
                }
                LabeledContent("修改情况", value: "未修改")
                if let url = URL(string: notice.source) {
                    Link(destination: url) {
                        labeled("来源", notice.source)
                    }
                }
            } footer: {
                if let note = notice.versionNote {
                    Text(note)
                }
            }
            ForEach(notice.files, id: \.path) { file in
                let text = OpenSourceNoticeCatalog.text(of: file) ?? "没有找到这个文件。"
                Section {
                    // 长的原文（如 Apache-2.0 全文）切成几段，列表滚到哪段排哪段。
                    ForEach(Array(Self.chunks(text).enumerated()), id: \.offset) { _, chunk in
                        Text(chunk)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                } header: {
                    Text(file.title)
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let note = file.note {
                            Text(note)
                        }
                        Button("复制全文") {
                            UIPasteboard.general.string = text
                        }
                        .font(.footnote)
                    }
                }
            }
            // 第 142 条（11-01 用户："要写出来 截止到此版本发布 是什么许可 如果有变更 欢迎举报"、"信息来源于哪些地方"）。
            Section {
                Text("截至本版本发布时，本应用使用该组件依据的许可证：\(notice.license)。如该组件的许可证有变更，欢迎发邮件到 <联系邮箱> 告诉我们。")
                Text("以上版本、许可证和版权信息取自该组件官方发布的安装包和代码仓库（大多在 npm、GitHub），地址见上方“来源”。")
            } header: {
                Text("许可说明")
            }
            ForEach(notice.translatedLicenseIDs, id: \.self) { id in
                Section {
                    LegalTextBlocks(text: OpenSourceNoticeCatalog.translation(of: id) ?? "没有找到这份译文。")
                } header: {
                    Text("中文参考译文：\(id)")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("非官方译文，仅供理解，不具法律效力；以上方英文原文为准。")
                        if let url = URL(string: "https://spdx.org/licenses/\(id).html") {
                            Link("SPDX 网站上的 \(id) 标准文本", destination: url)
                        }
                    }
                }
            }
        }
        .navigationTitle(notice.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(value)
                .textSelection(.enabled)
        }
    }

    /// 按空行切段，再把小段并到约 1500 字一块。
    static func chunks(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for paragraph in text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n\n") {
            if !current.isEmpty, current.count + paragraph.count > 1500 {
                result.append(current)
                current = ""
            }
            current += current.isEmpty ? paragraph : "\n\n" + paragraph
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

// MARK: - 隐私政策、用户协议、同意（第 115 条）

/// 第一次打开 App 时整页显示；在设置里撤回同意后，ContentView 也用它盖住主界面。不同意不发任何东西。
/// 10-30 用户："应该加一个我已同意各种协议啥的"：先勾"我已阅读并同意"，"同意并继续"才能点；默认不勾。
struct PrivacyConsentView: View {
    let onAgree: () -> Void
    @State private var accepted = false
    @State private var showingDeclineNote = false

    private static let acceptLabel = "我已阅读并同意《用户协议》和《隐私政策》"

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("用户协议与隐私政策")
                        .font(.title2.weight(.semibold))
                    Text("使用本应用前，请您仔细阅读《用户协议》和《隐私政策》，并特别注意以下内容：")
                        .foregroundStyle(.secondary)
                    // 第 144 条（11-01 用户："本app没有后端没有服务器 所有的数据纯本地"）：放最前面、先说白话。
                    // 句号放在加粗外面：收尾的 ** 前面是标点、后面紧跟中文时，Markdown 不认它是收尾，会原样露出星号。
                    // 第 202 条（11-15）：为 App 备案设了网站，"本应用没有服务器"改成"各项功能均不经过我们的服务器"。
                    point("**本应用的各项功能均不经过我们的服务器，您的数据只保存在本设备上**。您的对话、文件、设置、API Key，以及应用内浏览器的登录状态和 Cookie，本应用会保存在本设备上供您使用，但不会收集，也不会上传给我们；我们无法获取这些内容。")
                    point("使用 AI 功能时，您输入的内容及附件、对话上下文、长期记忆（您开启时，默认关闭）和工具取得的结果，将由本设备直接发送至您在设置中选择的 AI 服务提供方，由其按自身隐私政策处理；**该服务提供方可能位于中华人民共和国境外。**")
                    point("您在应用内浏览器中打开网页，或允许 AI 打开、操作网页时，相关网站将收到访问请求及所提交的内容。")
                    // 第 173 条（11-11 用户："我们不提供这个网络信息服务 … 我们只是卖软件的"）。
                    // 第 202 条（11-15）：办了 App 备案、设了网站，不再写"不提供互联网信息服务"；说明网站为备案设立、只放协议、只记必要日志。
                    point("**我们只提供本应用这一软件**：不运营 AI 服务、内容平台或账号系统，不发布、不审核、不存储、不转发您通过本应用产生的任何内容；AI 回复由您自己选择的服务提供方生成。")
                    point("为依照国家关于移动互联网应用程序（App）备案的有关规定办理备案，我们设立了网站 example.com，仅用于发布《用户协议》《隐私政策》的网页版本。仅在您主动打开网页版时，您的设备才会访问该网站；该网站仅记录访问时间、IP 地址及所访问的页面等必要的访问日志，保存六个月后删除。")
                    // 第 202 条（DeepSeek 审核 C9）：同意前 App 会经 Apple 接口查内购状态，"不会发出任何网络请求"说得太满，收窄到服务提供方和网站。
                    point("您可以随时在“设置 → 隐私与协议”中撤回同意。在您同意之前，本应用不会向服务提供方、我们的网站或其他任何网站发送请求。")
                    VStack(spacing: 0) {
                        ForEach(PrivacyConsent.Document.allCases) { document in
                            NavigationLink {
                                LegalDocumentPage(document: document)
                            } label: {
                                HStack {
                                    Text("《\(document.title)》")
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 12)
                                .padding(.horizontal, 16)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if document != PrivacyConsent.Document.allCases.last {
                                Divider().padding(.leading, 16)
                            }
                        }
                    }
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .padding(20)
                .frame(maxWidth: 600, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    Button {
                        accepted.toggle()
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: accepted ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(accepted ? Color.accentColor : Color.secondary)
                                .accessibilityHidden(true)
                            Text(Self.acceptLabel)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .font(.footnote)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.acceptLabel)
                    .accessibilityAddTraits(accepted ? .isSelected : [])
                    Button {
                        onAgree()
                    } label: {
                        Text("同意并继续")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!accepted)
                    Button("不同意") {
                        showingDeclineNote = true
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
            .toolbar(.hidden, for: .navigationBar)
            .alert("需要您的同意", isPresented: $showingDeclineNote) {
                Button("好", role: .cancel) {}
            } message: {
                Text("本应用须在您同意《用户协议》和《隐私政策》后方可使用。在您同意之前，本应用不会向服务提供方、我们的网站或其他任何网站发送请求。您可以随时返回本页面，阅读并同意后继续使用。")
            }
        }
    }

    /// 用 LocalizedStringKey 才认 **加粗**：境外那句要加粗（隐私政策第四节写了"已作出显著提示"）。
    private func point(_ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•")
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 设置 → 隐私与协议：数据在哪（白话）、看两份原文、看同意状态、撤回同意。
struct PrivacySettingsPage: View {
    @ObservedObject var store: ChatStore
    @State private var confirmingWithdraw = false

    var body: some View {
        List {
            // 第 144 条（11-01 用户："最好说明 app本身肯定会保存数据 但是不会后台收集数据啥的 本app没有后端没有服务器"）。
            // 第 173 条（11-11）：定位保活拿掉了；措辞照旧说"不收集、不上传"。
            Section("您的数据在哪") {
                // 第 202 条（11-15）：为 App 备案设了网站，"没有后端，也没有服务器"改成照实的说法，另加一段说明网站。
                Text("本应用的各项功能均不经过我们的服务器。您的对话、文件、设置、API Key，以及应用内浏览器的登录状态，都只保存在这台设备上。")
                Text("本应用会在设备上保存这些内容，这样您才能看到聊天记录、接着使用；但不会收集，也不会上传给我们，我们也看不到。")
                Text("只有在您使用 AI 功能时，您发送的内容才会从这台设备直接发给您自己选择的 AI 服务提供方，不经过我们。")
                Text("为依照国家关于移动互联网应用程序（App）备案的有关规定办理备案，我们设立了网站 \(LegalWebsite.host)，仅用于发布《用户协议》《隐私政策》的网页版本，入口位于“设置”页面底部。仅在您主动打开时，您的设备才会访问该网站；该网站仅记录访问时间、IP 地址及所访问的页面等必要的访问日志，保存六个月后删除，不使用 Cookie，也不进行统计分析。")
            }
            Section {
                ForEach(PrivacyConsent.Document.allCases) { document in
                    NavigationLink(document.title) {
                        LegalDocumentPage(document: document)
                    }
                }
            }
            Section {
                LabeledContent("状态", value: statusText)
                Button("撤回同意", role: .destructive) {
                    confirmingWithdraw = true
                }
            } footer: {
                Text("撤回同意后，本应用将立即停止全部正在进行的请求，并关闭应用内浏览器打开的网页；在您重新同意之前，不会向 AI 服务提供方发送任何内容。本设备上的对话、文件和设置不受影响。")
            }
        }
        .navigationTitle("隐私与协议")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("确定撤回同意吗？", isPresented: $confirmingWithdraw, titleVisibility: .visible) {
            Button("撤回同意", role: .destructive) {
                // 先撤回、再停：停的过程中再要发的请求，过 `ProviderNetwork` 那道门时已经不让发了（第 146 条）。
                PrivacyConsent.withdraw()
                store.stopAllRequestsForPrivacyWithdrawal()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("撤回后，本应用将立即停止全部正在进行的请求，您需要重新同意《用户协议》和《隐私政策》后方可继续使用。本设备上的数据不会被删除。")
        }
    }

    private var statusText: String {
        guard PrivacyConsent.isGranted else { return "未同意" }
        guard let date = PrivacyConsent.agreedAt else { return "已同意" }
        return "已于 \(date.formatted(date: .numeric, time: .shortened)) 同意"
    }
}

/// 《隐私政策》《用户协议》原文。
struct LegalDocumentPage: View {
    let document: PrivacyConsent.Document

    var body: some View {
        ScrollView {
            LegalTextBlocks(text: document.text)
                .padding(20)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        .textSelection(.enabled)
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 协议原文、常见问题的回答共用的排版：只认 # / ## / ### 标题、"- " 列表、**加粗**，其余按段落排。
struct LegalTextBlocks: View {
    let text: String

    private enum Block: Hashable {
        case heading(String)
        case subheading(String)
        case bullet(String)
        case paragraph(String)
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
    }

    @ViewBuilder
    private func view(for block: Block) -> some View {
        switch block {
        case .heading(let text):
            Text(Self.inline(text)).font(.headline).padding(.top, 8)
        case .subheading(let text):
            Text(Self.inline(text)).font(.subheadline.weight(.semibold)).padding(.top, 4)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•")
                Text(Self.inline(text)).fixedSize(horizontal: false, vertical: true)
            }
        case .paragraph(let text):
            Text(Self.inline(text)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    private static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
            } else if line.hasPrefix("# ") {
                flush() // 大标题就是导航栏标题
            } else if line.hasPrefix("## ") {
                flush(); blocks.append(.heading(String(line.dropFirst(3))))
            } else if line.hasPrefix("### ") {
                flush(); blocks.append(.subheading(String(line.dropFirst(4))))
            } else if line.hasPrefix("- ") {
                flush(); blocks.append(.bullet(String(line.dropFirst(2))))
            } else {
                paragraph.append(line)
            }
        }
        flush()
        return blocks
    }
}

// MARK: - 常见问题

/// 设置 → 常见问题：按组列问题，能搜（问题和回答里的字都算），点开看回答。
struct HelpFAQPage: View {
    @State private var query = ""
    private let faq = HelpFAQ.shared

    var body: some View {
        List {
            ForEach(filteredGroups) { group in
                Section(group.title) {
                    ForEach(group.questions) { question in
                        NavigationLink(question.title) {
                            HelpAnswerPage(question: question)
                        }
                    }
                }
            }
        }
        .overlay {
            if faq.groups.isEmpty {
                Text("没有找到 Q&A 文件。")
                    .foregroundStyle(.secondary)
            } else if filteredGroups.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: "搜索问题")
        .navigationTitle("Q&A")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var filteredGroups: [HelpFAQ.Group] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return faq.groups }
        return faq.groups.compactMap { group in
            let matches = group.questions.filter {
                $0.title.localizedCaseInsensitiveContains(needle) || $0.answer.localizedCaseInsensitiveContains(needle)
            }
            return matches.isEmpty ? nil : HelpFAQ.Group(id: group.id, title: group.title, questions: matches)
        }
    }
}

/// 一问的回答：问题当大标题放在正文最上面（太长，导航栏放不下）。
struct HelpAnswerPage: View {
    let question: HelpFAQ.Question

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(question.title)
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                LegalTextBlocks(text: question.answer)
            }
            .padding(20)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .textSelection(.enabled)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 更新日志

/// 设置 → 更新日志（第 189 条）：按版本从新到旧排，每版下面是改了什么；当前装着的那版标"当前版本"。
struct ReleaseChangelogPage: View {
    private let changelog = ReleaseChangelog.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(changelog.entries) { entry in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("版本 \(entry.version)")
                                .font(.title3.weight(.semibold))
                            if entry.version == AboutPage.shortVersion {
                                Text("当前版本")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        LegalTextBlocks(text: entry.notes)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .overlay {
            if changelog.entries.isEmpty {
                Text("没有找到更新日志文件。")
                    .foregroundStyle(.secondary)
            }
        }
        .textSelection(.enabled)
        .navigationTitle("更新日志")
        .navigationBarTitleDisplayMode(.inline)
    }
}
