import SwiftUI
import UniformTypeIdentifiers

/// 第 329 条（2.0，第 82 条 SSH）：设置 → Agent 模式 → SSH。
/// 12-14 用户定：没接受须知时下面全灰，点上面的提示弹出须知，5 秒后才能点"接受"，不接受不给用。
/// 第 333 条（12-15）：照模型配置排——最上面"新建 SSH 配置"，下面服务器（左滑删除），没填完的在最下面"草稿"组（AI 看不到）；
/// 权限挪到"工具权限"页（用户："放到这一页 然后默认不受完全权限影响"）。
struct SSHSettingsPage: View {
    @ObservedObject var store: ChatStore
    @State private var showsNotice = false
    /// 第 346 条（12-15 用户："警告最好可以后续继续浏览"）：接受以后从最下面"SSH 使用须知"点开的只能看。
    @State private var isNoticeReadOnly = false
    @State private var pendingDelete: SSHServer?

    var body: some View {
        Form {
            if !store.settings.sshNoticeAccepted {
                Section {
                    Button {
                        isNoticeReadOnly = false
                        showsNotice = true
                    } label: {
                        Label("阅读 SSH 使用须知", systemImage: "exclamationmark.triangle")
                    }
                } footer: {
                    Text("接受使用须知后，才能添加服务器和使用 SSH。")
                }
            }
            Group {
                Section {
                    NavigationLink(value: SettingsRoute.sshServer(nil)) {
                        SettingsPlainRow(title: "新建 SSH 配置", subtitle: "没填完的会留成草稿，可以接着填", systemImage: "plus")
                    }
                } footer: {
                    Text("AI 按名称选择服务器，可看到名称、用户名、系统和登录方式，看不到地址、密码和私钥。密码和私钥仅保存在本机钥匙串中，不进入聊天记录，不同步到 iCloud，也不会随备份恢复到其他设备。运行命令的权限在“工具权限”中设置。")
                }
                if !store.settings.sshServers.isEmpty {
                    Section("服务器") {
                        ForEach(store.settings.sshServers) { server in
                            row(server, isDraft: false)
                        }
                    }
                }
                if !store.settings.sshServerDrafts.isEmpty {
                    Section {
                        ForEach(store.settings.sshServerDrafts) { server in
                            row(server, isDraft: true)
                        }
                    } header: {
                        Text("草稿")
                    } footer: {
                        Text("草稿不提供给 AI，填写完整并保存后才可使用。")
                    }
                }
            }
            .disabled(!store.settings.sshNoticeAccepted)
            if store.settings.sshNoticeAccepted {
                Section {
                    Button {
                        isNoticeReadOnly = true
                        showsNotice = true
                    } label: {
                        SettingsPlainRow(title: SSHNoticeSheet.rowTitle, subtitle: "接受前显示的须知，可随时查看", systemImage: "doc.text")
                            // 按钮会把字染成主题色；和旁边几行一样用黑字灰字。
                            .foregroundStyle(Color.primary)
                    }
                }
            }
        }
        .navigationTitle("SSH")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsNotice) {
            if isNoticeReadOnly {
                SSHNoticeSheet(onAccept: nil) {
                    showsNotice = false
                }
            } else {
                SSHNoticeSheet {
                    store.acceptSSHNotice()
                    showsNotice = false
                } onDecline: {
                    showsNotice = false
                }
            }
        }
        .confirmationDialog(
            pendingDelete.map { server in store.settings.sshServerDrafts.contains { $0.id == server.id } ? "删除这个草稿？" : "删除这台服务器？" } ?? "",
            isPresented: Binding { pendingDelete != nil } set: { if !$0 { pendingDelete = nil } },
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { server in
            Button("删除", role: .destructive) { store.deleteSSHServer(server.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("密码、私钥也会从这台手机上删除，删除后无法恢复。")
        }
    }

    private func row(_ server: SSHServer, isDraft: Bool) -> some View {
        NavigationLink(value: SettingsRoute.sshServer(server.id)) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.title(server))
                    let summary = Self.summary(server)
                    if !summary.isEmpty {
                        Text(summary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                if isDraft {
                    Spacer(minLength: 8)
                    Text("草稿")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                }
            }
        }
        // 删前先问（私钥删了找不回来）；按钮不用 destructive 角色，免得点了还没确认那一行就先滑走。
        .swipeActions(edge: .trailing) {
            Button {
                pendingDelete = server
            } label: {
                Label("删除", systemImage: "trash")
            }
            .tint(.red)
        }
    }

    private static func title(_ server: SSHServer) -> String {
        let name = server.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "未命名" : name
    }

    private static func summary(_ server: SSHServer) -> String {
        var parts: [String] = []
        let host = server.host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !host.isEmpty {
            let user = server.username.trimmingCharacters(in: .whitespacesAndNewlines)
            parts.append((user.isEmpty ? "" : "\(user)@") + host + (server.port == 22 ? "" : ":\(server.port)"))
        }
        if server.system != .unknown { parts.append(server.system.title) }
        parts.append(server.authMethod.title)
        return parts.joined(separator: " · ")
    }
}

/// SSH 使用须知。12-14 用户："不要写的这么口语化 还有里面也要告知我们目前仅支持哪些 不支持哪些 以及不要出现先不用
/// 要在下面有一个 接受/不接受"；"告诉他我们目前只支持exec"。下拉关不掉，只能点底下"不接受"或"接受"（5 秒后才能点）。
/// 第 346 条（12-15）：`onAccept` 为 nil 是"只看"——同一份内容，底下只有"关闭"（走 `onDecline`），不倒数，能下拉关。
struct SSHNoticeSheet: View {
    let onAccept: (() -> Void)?
    let onDecline: () -> Void
    @State private var secondsLeft = 5

    static let rowTitle = "SSH 使用须知"

    struct Part: Identifiable {
        let title: String
        let lines: [String]
        var id: String { title }
    }

    static let parts: [Part] = [
        Part(title: "使用范围", lines: [
            "1. 仅可连接您本人拥有或已获授权管理的服务器。未经授权连接或尝试登录他人服务器，可能违反法律法规。",
            "2. 启用后，AI 可在服务器上执行命令，可能修改文件、安装软件或重启服务。默认每条命令执行前需您确认（明显只读的查看命令除外）；开启“完全权限”后不再确认，但删除整个目录、格式化、关机重启等高危命令仍需确认，除非您在工具权限中将“SSH 高危命令”设为“始终”。服务器指纹发生变化时，始终需要您确认。"
        ]),
        Part(title: "数据与隐私", lines: [
            "3. 密码和私钥仅保存在本机钥匙串中，不会发送给 AI，不会同步到 iCloud，也不会随备份恢复到其他设备。AI 能看到服务器名称、用户名、系统类型和登录方式，看不到地址、端口、密码和私钥。",
            "4. 命令及其输出会发送给您使用的模型服务。明显只读的查看命令执行前不询问，其输出可能包含配置、密钥等内容，同样会发送。"
        ]),
        Part(title: "登录保护", lines: [
            "5. 同一服务器 IP 在 5 分钟内登录失败 25 次，本应用将暂停所有新登录。暂停时长依次为 1 小时、2 小时、1 天，此后每次 1 周，按 IP 分别累计。已建立的连接，以及此前登录成功且登录信息未变更的服务器，不受影响。该 IP 登录成功一次后，记录清零。",
            "6. 许多服务器自身也设有登录保护，常见为 10 分钟内失败 5 次即封禁来源 IP，封禁期间您的其他设备也可能无法连接。建议先在电脑上确认密码无误后再填写。"
        ]),
        Part(title: "目前支持", lines: [
            "• 运行方式：仅支持 exec，即逐条执行命令，执行完成后返回结果；不分配终端，不保持会话，上一条命令中的 cd、环境变量等不会保留到下一条",
            "• 系统：Linux、macOS、Windows（需开启 OpenSSH 服务）及其他类 Unix 系统",
            "• 登录：密码；私钥 ed25519、ECDSA",
            "• 服务器：主机密钥为 ed25519 或 ECDSA，加密方式为 AES-GCM",
            "• 操作：执行命令、后台运行任务、查看任务状态和日志、停止任务",
            "• 第一次连接某台服务器时，本应用会自动运行识别系统类型的命令，并在该账号的用户目录下创建 hesper 文件夹，用于存放后台任务日志和临时文件"
        ]),
        Part(title: "目前不支持", lines: [
            "• RSA 私钥、设有口令的私钥",
            "• 需要输入密码的 sudo（可改用 root 登录或免密 sudo）",
            "• 交互式终端（shell，如 vim、top、需要中途输入的命令）、文件上传下载（sftp）、跳板机、端口转发",
            "• 仅支持 RSA 主机密钥或旧加密方式的服务器（常见于老旧服务器、路由器、NAS）"
        ])
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(Self.parts) { part in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(part.title)
                                .font(.headline)
                            ForEach(part.lines, id: \.self) { line in
                                Text(line)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding()
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    if let onAccept {
                        Button(action: onDecline) {
                            Text("不接受")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        Button(action: onAccept) {
                            Text(secondsLeft > 0 ? "接受（\(secondsLeft)）" : "接受")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(secondsLeft > 0)
                    } else {
                        Button(action: onDecline) {
                            Text("关闭")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .controlSize(.large)
                .padding()
                .background(.bar)
            }
            .navigationTitle(Self.rowTitle)
            .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled(onAccept != nil)
        .task {
            guard onAccept != nil else { return }
            while secondsLeft > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                secondsLeft -= 1
            }
        }
    }
}

/// 点进某一台或某个草稿（`serverID` 为 nil 是新建）。
/// 第 333 条（12-15 用户："这个交互做的好烂""要像apikey一样 躺在哪默认不明文 然后可以选择添加 可以选择删除"）：
/// 照模型配置——顶上左"取消"（这次改的都不存）、右"保存"（没填完叫"保存草稿"，存成草稿、AI 看不到），右滑当"保存"；
/// 密码、私钥照 API Key：默认圆点，点小眼睛才显示；私钥从文件选、从剪贴板粘贴（粘完清空剪贴板）、手动输入，也能删。
struct SSHServerEditPage: View {
    @ObservedObject var store: ChatStore
    let serverID: UUID?
    @Environment(\.dismiss) private var dismiss

    @State private var draft = SSHServer()
    /// 进来时的样子（服务器或草稿）；新建是 nil。
    @State private var original: SSHServer?
    @State private var portText = "22"
    @State private var password = ""
    @State private var passwordChanged = false
    @State private var keyText = ""
    @State private var keyLine: String?
    @State private var keyChanged = false
    @State private var showsSecret = false
    @State private var loaded = false
    @State private var isImporting = false
    @State private var isEnteringKey = false
    @State private var alert: AlertItem?
    /// 手动输入那页还开着时先记下，关了再弹（同时只能有一个弹出的东西）。
    @State private var alertAfterSheet: AlertItem?
    @State private var isConfirmingDelete = false
    @State private var isConfirmingKeyDelete = false
    @State private var isConfirmingMismatch = false

    private struct AlertItem: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    private var isNew: Bool { original == nil }
    private var isDraftEntry: Bool { original.map { entry in store.settings.sshServerDrafts.contains { $0.id == entry.id } } ?? false }

    var body: some View {
        Form {
            Section {
                LabeledContent("名字") {
                    TextField("例如：家里的服务器", text: $draft.name)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("地址") {
                    TextField("域名或 IP", text: $draft.host)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
                LabeledContent("端口") {
                    TextField("22", text: $portText)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                }
                LabeledContent("用户名") {
                    TextField("例如：root", text: $draft.username)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            } header: {
                Text("服务器")
            } footer: {
                Text("地址可填写域名、IPv4 或 IPv6，每次连接时重新解析。AI 按名称选择服务器。")
            }

            Section {
                Picker("登录方式", selection: $draft.authMethod) {
                    ForEach(SSHServer.AuthMethod.allCases) { method in
                        Text(method.title).tag(method)
                    }
                }
                .pickerStyle(.segmented)
                if draft.authMethod == .password {
                    HStack(spacing: 12) {
                        Group {
                            if showsSecret {
                                TextField("密码", text: passwordBinding)
                            } else {
                                SecureField("密码", text: passwordBinding)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        // 和 API Key 那栏一样：告诉系统这不是登录密码，别问要不要存进系统密码。
                        .textContentType(.oneTimeCode)
                        eyeButton(what: "密码")
                    }
                } else {
                    privateKeyRows
                }
            } header: {
                Text("登录")
            } footer: {
                Text(loginFooter)
            }

            Section {
                if draft.authMethod == .privateKey {
                    TextField("公钥（选填）", text: $draft.publicKey, axis: .vertical)
                        .font(.system(.caption, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Picker("系统", selection: Binding {
                    draft.systemChosenByUser ? draft.system : .unknown
                } set: { system in
                    draft.system = system
                    draft.systemChosenByUser = system != .unknown
                }) {
                    ForEach(SSHServerSystem.allCases) { system in
                        Text(system.title).tag(system)
                    }
                }
                TextField("服务器指纹（选填）", text: $draft.hostFingerprint, axis: .vertical)
                    .font(.system(.caption, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("高级")
            } footer: {
                Text(advancedFooter)
            }

            if !isNew {
                Section {
                    Button(isDraftEntry ? "删除这个草稿" : "删除这台服务器", role: .destructive) {
                        isConfirmingDelete = true
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        // 返回箭头换成"取消 / 保存"以后系统右滑没了：右滑当"保存"（和模型配置一样，第 303 条）。
        .edgeSwipeBack { save(acceptMismatch: false) }
        .navigationTitle(isNew ? "新建 SSH 配置" : (draft.name.isEmpty ? "SSH 配置" : draft.name))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isComplete ? "保存" : "保存草稿") { save(acceptMismatch: false) }
            }
        }
        .onAppear(perform: load)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.item]) { result in
            importKey(result)
        }
        .sheet(isPresented: $isEnteringKey, onDismiss: {
            alert = alertAfterSheet
            alertAfterSheet = nil
        }) {
            SSHPrivateKeyEntrySheet { text in
                do {
                    if try setKey(text) { alertAfterSheet = Self.alteredKeyAlert }
                    return nil
                } catch {
                    return SSHKeyError.describe(error)
                }
            }
        }
        .alert(item: $alert) { item in
            Alert(title: Text(item.title), message: Text(item.message), dismissButton: .default(Text("好")))
        }
        .confirmationDialog("公钥与私钥不匹配，仍然保存吗？", isPresented: $isConfirmingMismatch, titleVisibility: .visible) {
            Button("仍然保存") { save(acceptMismatch: true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("登录使用私钥，公钥仅用于核对。选择保存后不再提示。")
        }
        .confirmationDialog("删除私钥？", isPresented: $isConfirmingKeyDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                keyText = ""
                keyLine = nil
                keyChanged = true
                showsSecret = false
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("保存后生效。没有添加新私钥时，这台服务器将存为草稿，AI 无法使用。")
        }
        .confirmationDialog(isDraftEntry ? "删除这个草稿？" : "删除这台服务器？", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let id = original?.id { store.deleteSSHServer(id) }
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("密码、私钥也会从这台手机上删除，删除后无法恢复。")
        }
    }

    // MARK: - 私钥

    @ViewBuilder private var privateKeyRows: some View {
        if keyText.isEmpty {
            addKeyMenu(title: "添加私钥", systemImage: "plus")
        } else {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(keyLine.map { "私钥 · " + Self.keyType($0) } ?? "私钥")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if showsSecret {
                        Text(keyText)
                            .font(.system(.caption2, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(String(repeating: "•", count: 16))
                            .accessibilityLabel("已隐藏")
                    }
                }
                Spacer(minLength: 0)
                eyeButton(what: "私钥")
            }
            addKeyMenu(title: "更换私钥", systemImage: "arrow.triangle.2.circlepath")
            if let keyLine {
                Button {
                    UIPasteboard.general.string = keyLine
                } label: {
                    Label("复制公钥", systemImage: "doc.on.doc")
                }
            }
            Button(role: .destructive) {
                isConfirmingKeyDelete = true
            } label: {
                Label("删除私钥", systemImage: "trash")
            }
        }
    }

    private func addKeyMenu(title: String, systemImage: String) -> some View {
        Menu {
            Button {
                isImporting = true
            } label: {
                Label("从“文件”里选", systemImage: "folder")
            }
            Button {
                pasteKey()
            } label: {
                Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
            }
            Button {
                isEnteringKey = true
            } label: {
                Label("手动输入", systemImage: "keyboard")
            }
        } label: {
            Label(title, systemImage: systemImage)
        }
    }

    private func eyeButton(what: String) -> some View {
        Button {
            showsSecret.toggle()
        } label: {
            Image(systemName: showsSecret ? "eye.slash" : "eye")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.10), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showsSecret ? "隐藏\(what)" : "显示\(what)")
    }

    /// 换上一把新私钥（文件、剪贴板、手动输入都走这里）：先整理格式、读得出来才换，读不出来抛错，原来的不动。
    /// 返回文件里记的公钥和私钥对不对不上（对不上照样换上，调用的地方弹窗提醒）。
    private func setKey(_ text: String) throws -> Bool {
        let normalized = SSHKeys.normalizedPrivateKeyText(text)
        let key = try SSHKeys.parsePrivateKey(normalized)
        keyText = normalized
        keyLine = SSHKeys.publicKeyLine(of: key)
        keyChanged = true
        showsSecret = false
        return SSHKeys.privateKeyLooksAltered(normalized)
    }

    /// 第 333 条（12-15 用户："就提示他就行 可以存 出错不管""我觉得可以一个悬浮窗"）：只提醒，不拦。
    private static let alteredKeyAlert = AlertItem(
        title: "私钥可能有误",
        message: "私钥与文件中记录的公钥不一致，可能未复制完整或已被改动，登录可能失败。私钥已添加，仍可保存。"
    )

    private func pasteKey() {
        guard let text = UIPasteboard.general.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            alert = AlertItem(title: "剪贴板为空", message: "请先复制整段私钥。")
            return
        }
        do {
            let altered = try setKey(text)
            // 12-15 用户同意：粘完把剪贴板清空，私钥不留在剪贴板里。
            UIPasteboard.general.items = []
            if altered { alert = Self.alteredKeyAlert }
        } catch {
            alert = AlertItem(title: "无法使用这个私钥", message: SSHKeyError.describe(error))
        }
    }

    private func importKey(_ result: Result<URL, Error>) {
        guard case let .success(url) = result else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count < 64 * 1024, let text = String(data: data, encoding: .utf8) else {
            alert = AlertItem(title: "无法读取这个文件", message: "私钥文件应为几 KB 的文本文件。")
            return
        }
        do {
            if try setKey(text) { alert = Self.alteredKeyAlert }
        } catch {
            alert = AlertItem(title: "无法使用这个私钥", message: SSHKeyError.describe(error))
        }
    }

    // MARK: - 说明

    private var loginFooter: String {
        var text = draft.authMethod == .password
            ? "密码仅保存在本机钥匙串中，AI 无法读取。"
            : "私钥仅保存在本机钥匙串中，AI 无法读取。支持 ed25519、ECDSA（OpenSSH 或 PEM 格式），不支持 RSA 和设有口令的私钥。公钥需添加到服务器的 ~/.ssh/authorized_keys。"
        if draft.system == .windows {
            text += draft.authMethod == .password
                ? "\nWindows：用户名填写本地账户名（C:\\Users 下的文件夹名）。"
                : "\nWindows：用户名填写本地账户名（C:\\Users 下的文件夹名）；管理员账户的公钥需添加到 C:\\ProgramData\\ssh\\administrators_authorized_keys。"
        }
        return text
    }

    private var advancedFooter: String {
        var parts: [String] = []
        if !draft.systemChosenByUser {
            parts.append(draft.system == .unknown ? "系统类型在首次连接时自动识别。" : "已自动识别为 \(draft.system.title)。")
        }
        if draft.authMethod == .privateKey { parts.append("填写公钥后，保存时核对与私钥是否匹配。") }
        parts.append("指纹留空时，首次连接成功后自动记录；此后每次连接都会核对，不一致时先询问。")
        return parts.joined()
    }

    private static func keyType(_ line: String) -> String {
        let type = line.split(separator: " ").first.map(String.init) ?? ""
        switch type {
        case "ssh-ed25519": return "ed25519"
        case let value where value.hasPrefix("ecdsa-sha2-"): return "ECDSA " + value.replacingOccurrences(of: "ecdsa-sha2-", with: "")
        default: return type
        }
    }

    // MARK: - 读、存

    private var passwordBinding: Binding<String> {
        Binding {
            password
        } set: { value in
            password = value
            passwordChanged = true
        }
    }

    private var portValue: Int? {
        Int(portText).flatMap { (1...65_535).contains($0) ? $0 : nil }
    }

    /// 名字、地址、用户名、端口、密码或私钥都有了才算填完；没填完的存成草稿。
    private var isComplete: Bool {
        var server = draft
        server.port = portValue ?? 0
        let hasSecret = draft.authMethod == .password ? !password.isEmpty : !keyText.isEmpty
        return server.isComplete && hasSecret
    }

    /// 新建的动过没有（一个字都没填就退出，不留草稿）。
    private var isTouched: Bool {
        guard isNew else { return true }
        return [draft.name, draft.host, draft.username, draft.publicKey, draft.hostFingerprint]
            .contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            || portText != "22" || !password.isEmpty || !keyText.isEmpty || draft.systemChosenByUser
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let serverID,
              let server = store.settings.sshServers.first(where: { $0.id == serverID })
                ?? store.settings.sshServerDrafts.first(where: { $0.id == serverID }) else { return }
        draft = server
        original = server
        portText = String(server.port)
        password = SSHKeychain.read(.password, for: server.id)
        keyText = SSHKeychain.read(.privateKey, for: server.id)
        keyLine = keyText.isEmpty ? nil : SSHKeys.publicKeyLine(ofPrivateKeyText: keyText)
    }

    private func save(acceptMismatch: Bool) {
        var server = draft
        server.name = server.name.trimmingCharacters(in: .whitespacesAndNewlines)
        server.host = server.host.trimmingCharacters(in: .whitespacesAndNewlines)
        server.username = server.username.trimmingCharacters(in: .whitespacesAndNewlines)
        server.publicKey = server.publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        server.hostFingerprint = server.hostFingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        server.port = portValue ?? server.port
        // 用哪种登录就留哪种，另一种从钥匙串删掉（原来就这样）。
        let passwordToSave: String?
        let keyToSave: String?
        switch server.authMethod {
        case .password:
            passwordToSave = passwordChanged ? password : nil
            keyToSave = ""
        case .privateKey:
            passwordToSave = ""
            keyToSave = keyChanged ? keyText : nil
        }
        guard isComplete else {
            if isTouched { store.saveSSHServerDraft(server, password: passwordToSave, privateKey: keyToSave) }
            dismiss()
            return
        }
        if store.settings.sshServers.contains(where: { $0.id != server.id && $0.name == server.name }) {
            alert = AlertItem(title: "名称重复", message: "已有一台名为“\(server.name)”的服务器。AI 按名称选择服务器，请换一个名称。")
            return
        }
        // 公钥核对：对不上问一次"仍然保存吗"，选了保存以后（公钥、私钥都没再改）不再问。
        if server.authMethod == .privateKey, !server.publicKey.isEmpty {
            guard let given = SSHKeys.normalizedPublicKeyLine(server.publicKey) else {
                alert = AlertItem(title: "公钥格式不正确", message: "应为 ssh-ed25519 或 ecdsa-sha2-… 开头的一行。不需要核对时请留空。")
                return
            }
            let unchanged = !keyChanged && original?.publicKey == server.publicKey
            if let keyLine, given != keyLine {
                if acceptMismatch {
                    server.publicKeyMismatchAccepted = true
                } else if !(unchanged && server.publicKeyMismatchAccepted) {
                    isConfirmingMismatch = true
                    return
                }
            } else {
                server.publicKeyMismatchAccepted = false
            }
        }
        store.saveSSHServer(server, password: passwordToSave, privateKey: keyToSave)
        dismiss()
    }
}

/// 第 333 条：手动输入私钥（单独一页）。输入框和 API Key 一样默认显示圆点，点小眼睛才看得见；
/// 单行框粘进来的换行会没掉，`SSHKeys.normalizedPrivateKeyText` 会按 BEGIN / END 重新排好。
private struct SSHPrivateKeyEntrySheet: View {
    /// 返回读不出来的原因；nil 是换好了。
    let onSubmit: (String) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var showsText = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Group {
                            if showsText {
                                TextField("粘贴或输入私钥", text: $text)
                            } else {
                                SecureField("粘贴或输入私钥", text: $text)
                            }
                        }
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.oneTimeCode)
                        Button {
                            showsText.toggle()
                        } label: {
                            Image(systemName: showsText ? "eye.slash" : "eye")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 44, height: 44)
                                .background(Color.accentColor.opacity(0.10), in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showsText ? "隐藏私钥" : "显示私钥")
                    }
                } footer: {
                    Text(errorMessage ?? "整段私钥，包括 -----BEGIN … PRIVATE KEY----- 和 -----END … PRIVATE KEY----- 两行。")
                }
            }
            .navigationTitle("手动输入私钥")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        if let message = onSubmit(text) {
                            errorMessage = message
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
