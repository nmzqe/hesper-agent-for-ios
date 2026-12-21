// 2026-10-26（问题清单第 81 条⑤⑥）：AI 写出的文件在聊天里的卡片、对话设置里的"文件夹"页面。
// 点开都用系统的快速查看（QuickLook）：能预览，右上角分享里能存到"文件" App。样子照系统，不加花样。
// 同日晚第 86 条（用户："这个虚拟文件夹 要新加一个在设置里面出现""不管从哪里点进去 都要新增一个保存按键"
// "ai可以引出一个链接 点击一下就跳出来打开虚拟文件夹的位置 然后出一个背景色强调一下 就一下""这样我建议单独拿出来一个保存按键"）：
// 设置里加"文件夹"（`ConversationFoldersPage`）；预览顶上单独一个"保存"（`FilePreviewPage`），文件夹页每个文件也有；
// AI 回答里的文件链接（`wenxia-file:`，`ConversationFileLink`）点了打开那个文件夹、滚到那个文件、那一行闪一下底色。

import ImageIO
import QuickLook
import SafariServices
import SwiftUI
import UniformTypeIdentifiers

/// 聊天里一张文件卡片：图标、名字、大小；点开预览。文件后来被删了就灰着写"已删除"、不能点。
/// 高度固定（技术原则第 64 条：行第一次排版就是真高度），只看文件在不在、多大，不读内容。
struct ConversationFileCard: View {
    let sessionID: UUID
    /// 自己对话的是文件名，别的对话的是"文件夹编号/文件名"（`AssistantProcessSegment.writtenFiles`）。
    let path: String
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        let url = ConversationFiles.fileURL(sessionID: sessionID, path: path)
        let size = url.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        Button {
            // 点的时候再找一次：卡片画好以后文件可能在文件夹页面里被删了（这一行不会因此重画）。
            if let current = ConversationFiles.fileURL(sessionID: sessionID, path: path) { ConversationFilePreview.present(current) }
        } label: {
            HStack(spacing: 10) {
                // 第 144 条：画好的文件图标（聊天里不读缩略图）；删掉了的淡一点。
                FileTypeIcon(name: path, height: 32)
                    .opacity(url == nil ? 0.45 : 1)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(path)
                        .font(.subheadline)
                        .foregroundStyle(url == nil ? theme.secondaryText : theme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(url == nil ? "已删除" : ByteCountFormatter.string(fromByteCount: Int64(size ?? 0), countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(theme.secondaryText)
                }
                Spacer(minLength: 4)
                if url != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme.secondaryText)
                }
            }
            .padding(.horizontal, 12)
            .frame(width: min(JavaScriptSandbox.chatCardWidth(), 340), height: 52, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.elevatedSurface))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(url == nil)
        .padding(.leading, 8)
        .padding(.vertical, 2)
        .accessibilityLabel(url == nil ? "\(path)，已删除" : "\(path)，轻点预览")
        .accessibilityIdentifier("conversation-file-card")
    }
}

/// 对话设置 →"文件夹"：这个对话文件夹里的文件。点一下预览，右边保存到"文件"，左滑删除，右上角"+"从"文件"加进来。
/// `highlight`：从 AI 回答里的文件链接打开时（第 86 条）滚到这个文件，那一行用强调色闪一下底色。
/// 第 98 条（10-31）：能有子文件夹。`directory` 是这一页在哪一层（最上面是空串）；子文件夹排在文件前面，点进去是同样一页；
/// "+"里能新建子文件夹，左滑能改名、删除（文件夹连里面的一起删）。移动文件先不做。
/// 第 122 条：删除时选"移到回收站"或"彻底删除"（用户："自己手动的 两个选项 去回收站或者直接滚蛋"）；最上面一层底下有"回收站"。
struct ConversationFolderPage: View {
    let sessionID: UUID
    var directory: String = ""
    /// 这一层里要闪的那个名字（不带路径）。
    var highlight: String? = nil
    @Environment(\.appThemeStyle) private var theme
    @State private var flashing: String?
    @State private var subfolders: [ConversationSubfolder] = []
    @State private var files: [ConversationFileInfo] = []
    @State private var loaded = false
    @State private var importing = false
    /// 正在把选的文件加进来（大文件复制要一会儿）。
    @State private var adding = false
    @State private var pendingDelete: Item?
    /// 新建文件夹、改名：弹框里输名字。
    @State private var naming: Naming?
    @State private var nameText = ""
    @State private var notice: String?
    /// 回收站里有几项（只在最上面一层显示入口）。
    @State private var trashCount = 0

    /// 这一层里的一项：文件或子文件夹（路径）。
    enum Item: Equatable {
        case file(ConversationFileInfo)
        case folder(ConversationSubfolder)

        var path: String {
            switch self {
            case let .file(file): return file.name
            case let .folder(folder): return folder.path
            }
        }

        var isFolder: Bool {
            if case .folder = self { return true }
            return false
        }
    }

    enum Naming: Equatable {
        case newFolder
        case rename(Item)
    }

    var body: some View {
        ScrollViewReader { proxy in
            list
                .onChange(of: loaded) { _, isLoaded in
                    guard isLoaded, let highlight, files.contains(where: { $0.fileName == highlight }) else { return }
                    // 列表排好再滚、再闪：底色先亮，停一下再慢慢退掉，只闪这一次。
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(highlight, anchor: .center) }
                        flashing = highlight
                        try? await Task.sleep(for: .milliseconds(900))
                        withAnimation(.easeOut(duration: 0.8)) { flashing = nil }
                    }
                }
        }
    }

    private var list: some View {
        List {
            if loaded, let highlight, !files.contains(where: { $0.fileName == highlight }) {
                Section {
                    Text("“\(highlight)”已经不在这个文件夹里了。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if loaded, files.isEmpty, subfolders.isEmpty {
                Section {
                    Text(directory.isEmpty
                         ? "还没有文件。开着\(AdvancedTools.displayName)时，发送的附件和 AI 生成/编辑的文件会放在这里；也可以点右上角的 + 从“文件”加，或者新建文件夹。"
                         : "这个文件夹是空的。点右上角的 + 从“文件”加，或者新建文件夹。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if !subfolders.isEmpty {
                Section {
                    ForEach(subfolders) { folder in
                        NavigationLink {
                            ConversationFolderPage(sessionID: sessionID, directory: folder.path)
                        } label: {
                            folderRow(folder)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            itemActions(.folder(folder))
                        }
                    }
                }
            }
            if !files.isEmpty {
                Section {
                    ForEach(files) { file in
                        HStack(spacing: 8) {
                            Button {
                                if let url = ConversationFiles.fileURL(sessionID: sessionID, path: file.name) {
                                    ConversationFilePreview.present(url)
                                }
                            } label: {
                                row(file)
                            }
                            .buttonStyle(.plain)
                            Button {
                                if let url = ConversationFiles.fileURL(sessionID: sessionID, path: file.name) {
                                    ConversationFileSaver.save(url)
                                }
                            } label: {
                                Image(systemName: "square.and.arrow.down")
                                    .font(.body)
                                    .frame(width: 36, height: 36)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("保存 \(file.fileName)")
                        }
                        .id(file.fileName)
                        .listRowBackground(flashing == file.fileName ? theme.accent.opacity(0.22) : nil)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            itemActions(.file(file))
                        }
                    }
                } footer: {
                    Text("这一层共 \(files.count) 个文件，\(ByteCountFormatter.string(fromByteCount: Int64(files.reduce(0) { $0 + $1.byteCount }), countStyle: .file))。点一下预览，右边的按钮存到“文件”。左滑改名、删除。删掉这个对话时文件夹一起删。")
                }
            }
            if let notice {
                Section {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if directory.isEmpty, trashCount > 0 {
                Section {
                    NavigationLink {
                        ConversationTrashPage(sessionID: sessionID)
                    } label: {
                        LabeledContent {
                            Text("\(trashCount) 项")
                        } label: {
                            Label("回收站", systemImage: "trash")
                        }
                    }
                } footer: {
                    Text("删掉的放在这里，\(ConversationFiles.trashDays) 天后自动删掉。")
                }
            }
        }
        .navigationTitle(directory.isEmpty ? "文件夹" : ConversationFiles.lastName(directory))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if adding {
                    ProgressView()
                        .accessibilityLabel("正在加文件")
                } else {
                    Menu {
                        Button {
                            importing = true
                        } label: {
                            Label("从“文件”加", systemImage: "doc.badge.plus")
                        }
                        Button {
                            nameText = ""
                            naming = .newFolder
                        } label: {
                            Label("新建文件夹", systemImage: "folder.badge.plus")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加")
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result else { return }
            Task { await add(urls) }
        }
        .alert(naming == .newFolder ? "新建文件夹" : "改名",
               isPresented: Binding { naming != nil } set: { if !$0 { naming = nil } }) {
            TextField("名字", text: $nameText)
            Button("取消", role: .cancel) { naming = nil }
            Button("好") {
                let action = naming
                naming = nil
                Task { await applyName(action) }
            }
        }
        .confirmationDialog(
            deleteTitle,
            isPresented: Binding { pendingDelete != nil } set: { if !$0 { pendingDelete = nil } },
            titleVisibility: .visible
        ) {
            Button("移到回收站") {
                guard let item = pendingDelete else { return }
                pendingDelete = nil
                Task {
                    _ = try? await ConversationFileStore.shared.moveToTrash(sessionID: sessionID, path: item.path, byAI: false)
                    await reload()
                }
            }
            Button("彻底删除", role: .destructive) {
                guard let item = pendingDelete else { return }
                pendingDelete = nil
                Task {
                    switch item {
                    case let .file(file): try? await ConversationFileStore.shared.delete(sessionID: sessionID, name: file.name)
                    case let .folder(folder): try? await ConversationFileStore.shared.deleteFolder(sessionID: sessionID, path: folder.path)
                    }
                    await reload()
                }
            }
        } message: {
            Text("移到回收站的 \(ConversationFiles.trashDays) 天内能恢复；彻底删除找不回来。聊天里这些文件的卡片会显示“已删除”。")
        }
        .task { await reload() }
    }

    private var deleteTitle: String {
        switch pendingDelete {
        case let .file(file)?: return "删掉“\(file.fileName)”？"
        case let .folder(folder)?: return folder.fileCount == 0 ? "删掉文件夹“\(folder.name)”？" : "删掉文件夹“\(folder.name)”和里面的 \(folder.fileCount) 个文件？"
        case nil: return ""
        }
    }

    /// 左滑：删除、改名。
    @ViewBuilder
    private func itemActions(_ item: Item) -> some View {
        Button(role: .destructive) {
            pendingDelete = item
        } label: {
            Label("删除", systemImage: "trash")
        }
        Button {
            nameText = ConversationFiles.lastName(item.path)
            naming = .rename(item)
        } label: {
            Label("改名", systemImage: "pencil")
        }
    }

    private func folderRow(_ folder: ConversationSubfolder) -> some View {
        HStack(spacing: 12) {
            FolderTypeIcon(hasItems: folder.fileCount > 0, height: 34)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(folder.fileCount == 0 ? "空" : "\(folder.fileCount) 个文件")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func row(_ file: ConversationFileInfo) -> some View {
        HStack(spacing: 12) {
            // 只有图片去找文件地址（读缩略图），别的不碰磁盘。
            FileTypeIcon(name: file.name, height: 34,
                         thumbnailURL: FileTypeKind.showsThumbnail(file.name) ? ConversationFiles.fileURL(sessionID: sessionID, path: file.name) : nil)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.fileName)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text([ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file), file.source.label,
                      file.modifiedAt.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func reload() async {
        subfolders = await ConversationFileStore.shared.subfolders(sessionID: sessionID, directory: directory)
        files = await ConversationFileStore.shared.list(sessionID: sessionID, directory: directory)
        if directory.isEmpty { trashCount = await ConversationFileStore.shared.trashItems(sessionID: sessionID).count }
        loaded = true
    }

    /// 新建文件夹、改名：名字照 AI 写文件的规矩查，不合规、重名的写在下面。
    private func applyName(_ action: Naming?) async {
        guard let action else { return }
        let raw = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            switch action {
            case .newFolder:
                let path = try ConversationFiles.validatedPath(ConversationFiles.joinPath(directory, raw), lastIsFolder: true)
                guard ConversationFiles.parentPath(path) == directory else { throw ConversationFileError.invalidName(raw) }
                try await ConversationFileStore.shared.createFolder(sessionID: sessionID, path: path)
            case let .rename(item):
                let path = try ConversationFiles.validatedPath(ConversationFiles.joinPath(directory, raw), lastIsFolder: item.isFolder)
                guard ConversationFiles.parentPath(path) == directory else { throw ConversationFileError.invalidName(raw) }
                if path != item.path { try await ConversationFileStore.shared.rename(sessionID: sessionID, from: item.path, to: path) }
            }
            notice = nil
        } catch let error as ConversationFileError {
            notice = error.message
        } catch {
            notice = error.localizedDescription
        }
        await reload()
    }

    /// 从"文件"选的加进来：同名不同内容的换成"名字 (2)"；读不出来的写在下面。
    /// 第 83 条起和开着 Agent 发的附件一样：不限大小，先复制到暂存处再放进来，不整个读进内存。第 98 条：放进这一页这一层。
    private func add(_ urls: [URL]) async {
        adding = true
        var problems: [String] = []
        for url in urls {
            let staged: ConversationFiles.StagedFile
            do {
                staged = try await Task.detached(priority: .userInitiated) {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    return try ConversationFiles.stage(from: url)
                }.value
            } catch {
                problems.append("“\(url.lastPathComponent)”读不出来")
                continue
            }
            if (try? await ConversationFileStore.shared.placeStagedFile(staged, sessionID: sessionID, preferredName: url.lastPathComponent,
                                                                      directory: directory)) == nil {
                problems.append("“\(url.lastPathComponent)”放不进来")
            }
            ConversationFiles.removeStaged(staged.url)
        }
        adding = false
        notice = problems.isEmpty ? nil : problems.joined(separator: "；") + "，没有加进来。"
        await reload()
    }
}

/// 第 122 条：对话文件夹的回收站（用户："ai无法绝对删除 只有人可以 7天后自动滚蛋"）。AI 删的、你选"移到回收站"的都在这里；
/// 点文件预览，左滑彻底删除，右滑恢复（放回原处，重名就叫"名字 (2)"），右上角清空。AI 看不到这一页的东西。
struct ConversationTrashPage: View {
    let sessionID: UUID
    @State private var items: [ConversationTrashItem] = []
    @State private var loaded = false
    @State private var pendingDelete: ConversationTrashItem?
    @State private var confirmingEmpty = false
    @State private var notice: String?

    var body: some View {
        List {
            if loaded, items.isEmpty {
                Section {
                    Text("回收站是空的。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if !items.isEmpty {
                Section {
                    ForEach(items) { item in
                        Button {
                            guard !item.isFolder else { return }
                            Task {
                                let url = await ConversationFileStore.shared.trashedURL(sessionID: sessionID, item: item)
                                ConversationFilePreview.present(url)
                            }
                        } label: {
                            row(item)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDelete = item
                            } label: {
                                Label("彻底删除", systemImage: "trash")
                            }
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                Task { await restore(item) }
                            } label: {
                                Label("恢复", systemImage: "arrow.uturn.backward")
                            }
                            .tint(.blue)
                        }
                    }
                } footer: {
                    Text("右滑恢复到原来的位置，左滑彻底删除；放进来 \(ConversationFiles.trashDays) 天后自动删掉。")
                }
            }
            if let notice {
                Section {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("回收站")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !items.isEmpty {
                    Button("清空", role: .destructive) { confirmingEmpty = true }
                }
            }
        }
        .confirmationDialog("彻底删除“\(pendingDelete?.name ?? "")”？",
                            isPresented: Binding { pendingDelete != nil } set: { if !$0 { pendingDelete = nil } },
                            titleVisibility: .visible) {
            Button("彻底删除", role: .destructive) {
                guard let item = pendingDelete else { return }
                pendingDelete = nil
                Task {
                    await ConversationFileStore.shared.deleteFromTrash(sessionID: sessionID, id: item.id)
                    await reload()
                }
            }
        } message: {
            Text("删了找不回来。")
        }
        .confirmationDialog("清空回收站？", isPresented: $confirmingEmpty, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                Task {
                    await ConversationFileStore.shared.deleteFromTrash(sessionID: sessionID, id: nil)
                    await reload()
                }
            }
        } message: {
            Text("里面的 \(items.count) 项都会彻底删掉，找不回来。")
        }
        .task { await reload() }
    }

    private func row(_ item: ConversationTrashItem) -> some View {
        HStack(spacing: 12) {
            Group {
                if item.isFolder {
                    FolderTypeIcon(hasItems: true, height: 34)
                } else {
                    FileTypeIcon(name: item.name, height: 34)
                }
            }
            .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .lineLimit(2)
                    .truncationMode(.middle)
                let place = ConversationFiles.parentPath(item.originalPath)
                Text([place.isEmpty ? nil : "原来在 \(place)", item.byAI ? (item.replaced == true ? "AI 覆盖前的旧版" : "AI 删除") : nil, "还剩 \(item.daysLeft) 天"].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func reload() async {
        items = await ConversationFileStore.shared.trashItems(sessionID: sessionID)
        loaded = true
    }

    private func restore(_ item: ConversationTrashItem) async {
        do {
            let path = try await ConversationFileStore.shared.restore(sessionID: sessionID, id: item.id)
            notice = "已恢复到“\(path)”。"
        } catch let error as ConversationFileError {
            notice = error.message
        } catch {
            notice = error.localizedDescription
        }
        await reload()
    }
}

/// 用系统的快速查看打开一个文件（从最上面那一层弹出，对话设置这种已经弹出的页面上也能开）。
enum ConversationFilePreview {
    @MainActor
    static func present(_ url: URL) {
        guard let presenter = topPresenter() else { return }
        let navigation = UINavigationController(rootViewController: FilePreviewPage(url: url))
        navigation.modalPresentationStyle = .fullScreen
        presenter.present(navigation, animated: true)
    }

    @MainActor
    static func topPresenter() -> UIViewController? {
        guard let window = JavaScriptSandbox.hostWindow(), var presenter = window.rootViewController else { return nil }
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        return presenter
    }
}

/// 把一个文件存到"文件" App（第 86 条）：系统的"存储到"选位置，存一份副本，文件夹里的不动。
enum ConversationFileSaver {
    @MainActor
    static func save(_ url: URL, from presenter: UIViewController? = nil) {
        guard let presenter = presenter ?? ConversationFilePreview.topPresenter() else { return }
        presenter.present(UIDocumentPickerViewController(forExporting: [url], asCopy: true), animated: true)
    }
}

/// 分享一个文件（系统分享面板），去掉"存储图像 / 存储视频"：App 不要相册权限（第 265 条 11-26 用户定视频只存对话文件夹，
/// "去掉吧"），没写相册权限说明时点那一项系统会让 App 闪退（推测，没在真机上试；第 91 条看大图的分享也这样去掉）。
enum ConversationFileShare {
    @MainActor
    static func present(_ url: URL, from presenter: UIViewController? = nil, barButtonItem: UIBarButtonItem? = nil) {
        guard let presenter = presenter ?? ConversationFilePreview.topPresenter() else { return }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.excludedActivityTypes = [.saveToCameraRoll]
        if let popover = sheet.popoverPresentationController {
            if let barButtonItem {
                popover.barButtonItem = barButtonItem
            } else {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
            }
        }
        presenter.present(sheet, animated: true)
    }
}

/// 预览一个文件（第 86 条，用户看到分享里才有"存储到文件"后："这样我建议单独拿出来一个保存按键"）：
/// 系统的快速查看嵌在里面，顶上左边"完成"、中间文件名，右边单独一个"保存"和分享。
final class FilePreviewPage: UIViewController, QLPreviewControllerDataSource {
    private let url: URL

    init(url: URL) {
        self.url = url
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = url.lastPathComponent
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let save = UIBarButtonItem(title: "保存", primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            ConversationFileSaver.save(self.url, from: self)
        })
        let share = UIBarButtonItem(systemItem: .action, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            ConversationFileShare.present(self.url, from: self, barButtonItem: self.navigationItem.rightBarButtonItems?.last)
        })
        share.accessibilityLabel = "分享"
        navigationItem.rightBarButtonItems = [save, share]

        let preview = QLPreviewController()
        preview.dataSource = self
        addChild(preview)
        preview.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(preview.view)
        NSLayoutConstraint.activate([
            preview.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            preview.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            preview.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            preview.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        preview.didMove(toParent: self)
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        url as NSURL
    }
}

/// 设置 →"文件夹"（第 86 条，用户："这个虚拟文件夹 要新加一个在设置里面出现"）：有文件的对话一个一行
///（对话名、几个文件、多大），最近改过的在上面；点进去和对话设置里的文件夹页一样。
struct ConversationFoldersPage: View {
    @ObservedObject var store: ChatStore
    @State private var folders: [ConversationFolderSummary] = []
    @State private var loaded = false

    var body: some View {
        List {
            if loaded, folders.isEmpty {
                Section {
                    Text("还没有文件。开着\(AdvancedTools.displayName)时，发送的附件和 AI 生成/编辑的文件会放进各个对话自己的文件夹。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if !folders.isEmpty {
                Section {
                    ForEach(folders) { folder in
                        NavigationLink(value: SettingsRoute.conversationFolder(folder.id)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title(folder.id))
                                    .lineLimit(1)
                                Text("\(folder.fileCount) 个文件 · \(ByteCountFormatter.string(fromByteCount: Int64(folder.byteCount), countStyle: .file))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("删掉对话时，它的文件夹一起删。高级设置或\(AdvancedTools.displayName)设置里打开“" + AdvancedTools.crossConversationFoldersTitle + "”后，可以跨对话读写。")
                }
            }
        }
        .navigationTitle("文件夹")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let known = Set(store.sessions.map(\.id))
            folders = await Task.detached(priority: .userInitiated) { ConversationFiles.folderSummaries() }.value
                .filter { known.contains($0.id) }
            loaded = true
        }
    }

    private func title(_ id: UUID) -> String {
        let title = store.sessions.first { $0.id == id }?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? "新对话" : title
    }
}

/// AI 回答里的文件链接（第 86 条，用户："ai可以引出一个链接 点击一下就跳出来打开虚拟文件夹的位置"，"3这个 可以叫ai选择是否引出来"）。
/// 写法 `[文字](wenxia-file:文件名)`，别的对话的 `wenxia-file:文件夹编号/文件名`（规则在文件技能里告诉模型）。
/// 点了记下要去哪个文件，聊天页弹出那个对话的文件夹页（`ConversationFileLinkSheet`）。
@MainActor
final class ConversationFileLink: ObservableObject {
    static let shared = ConversationFileLink()
    nonisolated static let scheme = "wenxia-file"

    struct Target: Identifiable {
        let id = UUID()
        /// 链接里写的：文件名，或"文件夹编号/文件名"。
        let path: String
    }

    @Published var target: Target?
    /// 网页链接用什么打开（第 103 条，设置里选；聊天页跟着设置改它）。
    var linkOpenMode: LinkOpenMode = .safari
    /// 聊天页现在是哪个对话（聊天页跟着改）：图片链接没写文件夹编号时在它的文件夹里找。
    var currentSessionID: UUID?
    /// 图片链接找到文件以后怎么打开（全屏快速查看；测试里换成记下是哪个文件）。
    var presentImage: @MainActor (URL) -> Void = { ConversationFilePreview.present($0) }

    /// 第 266 条（11-26 用户："agent模式下 图片是否能被引用 用户点击就能显示"）：回答里的图片写法 `![说明](wenxia-file:图.png)`
    /// 画成链接时，地址后面加 `#view`，点了直接全屏看那个文件（系统的快速查看），不打开文件夹；
    /// 普通文件链接 `[文字](wenxia-file:…)` 照旧打开文件夹、闪一下。别的地址（网上的图）不动，点了照网页链接打开。
    nonisolated static let viewFragment = "view"

    nonisolated static func imageLinkDestination(_ source: String?) -> String? {
        guard let source, source.lowercased().hasPrefix(scheme + ":"), !source.contains("#") else { return source }
        return source + "#" + viewFragment
    }

    /// 没写 alt 的图片显示什么：文件链接写文件名（解出 %20 这类），别的照写地址。
    nonisolated static func imageLabel(_ source: String?) -> String {
        guard let source, !source.isEmpty else { return "图片" }
        guard source.lowercased().hasPrefix(scheme + ":") else { return source }
        let path = String(source.dropFirst(scheme.count + 1))
        let name = (path.removingPercentEncoding ?? path).split(separator: "/").last.map(String.init) ?? ""
        return name.isEmpty ? "图片" : name
    }

    /// 图片链接要看的那个文件：写了文件夹编号的按编号找，没写的在当前对话的文件夹里找；找不到给 nil。
    func imageFileURL(path: String) -> URL? {
        let folderID = ConversationFiles.splitPath(path).folderID
        guard let sessionID = folderID.flatMap(ConversationFiles.sessionID(forFolderID:)) ?? currentSessionID else { return nil }
        return ConversationFiles.fileURL(sessionID: sessionID, path: path)
    }

    /// 消息里文字上的链接都交给它（聊天的每一行、写完封存的页各在自己的宿主里，环境不会自己传进去，要一处处带）：
    /// 文件链接接下来，网页链接按设置在 App 内打开，别的照旧交给系统。
    static let openURLAction = OpenURLAction { url in
        MainActor.assumeIsolated { shared.open(url) } ? .handled : .systemAction
    }

    /// 是文件链接、或要在 App 内打开的网页链接就接下来（返回 true），别的链接照旧交给系统。
    @discardableResult
    func open(_ url: URL) -> Bool {
        if linkOpenMode == .inApp, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           let presenter = ConversationFilePreview.topPresenter() {
            // 第 103 条：在当前页面上弹出系统的网页页（SFSafariViewController），点"完成"回到对话。
            presenter.present(SFSafariViewController(url: url), animated: true)
            return true
        }
        guard url.scheme?.lowercased() == Self.scheme else { return false }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = (components?.path ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return true }
        // 第 266 条：图片链接直接看图；文件不在了（删了、AI 写错名字）就照普通文件链接打开文件夹。
        if components?.fragment == Self.viewFragment, let file = imageFileURL(path: path) {
            presentImage(file)
            return true
        }
        target = Target(path: path)
        return true
    }
}

/// 文件链接点开的那一页：找到是哪个对话的文件夹（别的对话的按编号找），打开文件夹页并闪一下那个文件。
struct ConversationFileLinkSheet: View {
    let sessionID: UUID?
    let path: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let split = ConversationFiles.splitPath(path)
        let folderSession = split.folderID.flatMap(ConversationFiles.sessionID(forFolderID:)) ?? sessionID
        NavigationStack {
            Group {
                if let folderSession {
                    // 第 98 条：子文件夹里的文件直接打开它那一层（路径不合规就开最上面一层）。
                    let valid = try? ConversationFiles.validatedPath(split.name)
                    ConversationFolderPage(sessionID: folderSession, directory: valid.map(ConversationFiles.parentPath) ?? "",
                                           highlight: ConversationFiles.lastName(valid ?? split.name))
                } else {
                    Text("找不到这个文件夹。")
                        .foregroundStyle(.secondary)
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

/// 系统文字框里的链接（带下划线、删除线这类段落走它）：文件链接、要在 App 内打开的网页链接交给 `ConversationFileLink`，别的照旧。
@MainActor
final class MarkdownFileLinkDelegate: NSObject, UITextViewDelegate {
    static let shared = MarkdownFileLinkDelegate()

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case let .link(url) = textItem.content else { return defaultAction }
        let scheme = url.scheme?.lowercased() ?? ""
        let handled = scheme == ConversationFileLink.scheme
            || (ConversationFileLink.shared.linkOpenMode == .inApp && (scheme == "http" || scheme == "https"))
        guard handled else { return defaultAction }
        return UIAction { _ in ConversationFileLink.shared.open(url) }
    }

    /// 第 157 条：聊天里的文字框长按选了字，菜单和长按消息别处一样（"选择"，自己的消息另有编辑、重试），不出复制、分享。
    /// 不在聊天列表里的文字框照旧用系统的菜单。
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                  suggestedActions: [UIMenuElement]) -> UIMenu? {
        var view = textView.superview
        while let current = view, !(current is PreparedMessageCell) { view = current.superview }
        guard let cell = view as? PreparedMessageCell, let items = cell.messageMenu?(), !items.isEmpty else { return nil }
        return UIMenu(children: items)
    }
}

/// 第 91 条（2026-10-27 用户："发过去的图片可以预览"）：点聊天里自己发的图片，全屏看大图。
/// 双指放大、双击放大 / 还原，没放大时往下拖关掉；点一下藏起 / 露出顶上的"关闭"和"分享"。样子照系统相册，黑底、不加花样。
/// 分享的是原图文件（带原名），分享里去掉"存储图像"（用户没要存到相册，不加相册权限）。
/// 图从附件文件读（第 46 条，消息上不常驻），按屏幕最多放大 3 倍需要的大小解出来；解好之前先放缩略图。
final class ChatImageViewer: UIViewController, UIScrollViewDelegate {
    private let attachment: ChatAttachment
    private let placeholder: UIImage?
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let bar = UIStackView()
    private var shareFile: URL?

    @MainActor
    static func present(_ attachment: ChatAttachment, placeholder: UIImage?) {
        guard let presenter = ConversationFilePreview.topPresenter() else { return }
        let viewer = ChatImageViewer(attachment: attachment, placeholder: placeholder)
        viewer.modalPresentationStyle = .overFullScreen
        viewer.modalPresentationCapturesStatusBarAppearance = true
        viewer.modalTransitionStyle = .crossDissolve
        presenter.present(viewer, animated: true)
    }

    init(attachment: ChatAttachment, placeholder: UIImage?) {
        self.attachment = attachment
        self.placeholder = placeholder
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var prefersStatusBarHidden: Bool { bar.alpha == 0 }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.maximumZoomScale = 4
        view.addSubview(scrollView)
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = attachment.displayName
        imageView.accessibilityTraits = .image
        scrollView.addSubview(imageView)
        show(placeholder)

        func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> UIButton {
            var configuration = UIButton.Configuration.plain()
            configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .body, scale: .large))
            configuration.baseForegroundColor = .white
            let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
            button.accessibilityLabel = label
            return button
        }
        let close = button("xmark", "关闭") { [weak self] in self?.dismiss(animated: true) }
        let share = button("square.and.arrow.up", "分享") { [weak self] in self?.share() }
        bar.axis = .horizontal
        bar.addArrangedSubview(close)
        bar.addArrangedSubview(UIView())
        bar.addArrangedSubview(share)
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            bar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 8),
            bar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8)
        ])

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(singleTapped))
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.delegate = self
        scrollView.addGestureRecognizer(pan)

        let maximumPixel = Self.maximumPixel(for: view.window?.windowScene?.screen ?? UIScreen.main)
        let source = attachment
        Task.detached(priority: .userInitiated) { [weak self] in
            let image = source.rawData.flatMap { Self.decode($0, maximumPixel: maximumPixel) }
            await MainActor.run { if let image { self?.show(image) } }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        fit()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { removeShareFile() }
    }

    /// 放大到 3 倍时一个点一个像素就够，再大也看不出来；最多 4096。
    private static func maximumPixel(for screen: UIScreen) -> Int {
        let side = max(screen.bounds.width, screen.bounds.height) * screen.scale * 3
        return Int(min(4096, side))
    }

    nonisolated private static func decode(_ data: Data, maximumPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixel,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    private func show(_ image: UIImage?) {
        imageView.image = image
        fit()
    }

    /// 整张图放进屏幕：最小倍数就是"刚好放下"，居中。
    private func fit() {
        guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else { return }
        let bounds = scrollView.bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        guard imageView.bounds.size != size else { center(); return }
        scrollView.zoomScale = 1
        imageView.frame = CGRect(origin: .zero, size: size)
        scrollView.contentSize = size
        center()
    }

    private func center() {
        let bounds = scrollView.bounds.size, content = scrollView.contentSize
        scrollView.contentInset = UIEdgeInsets(top: max(0, (bounds.height - content.height) / 2),
                                               left: max(0, (bounds.width - content.width) / 2), bottom: 0, right: 0)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let size = CGSize(width: scrollView.bounds.width / 2.5, height: scrollView.bounds.height / 2.5)
            scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                       width: size.width, height: size.height), animated: true)
        }
    }

    @objc private func singleTapped() {
        UIView.animate(withDuration: 0.2) {
            self.bar.alpha = self.bar.alpha == 0 ? 1 : 0
            self.setNeedsStatusBarAppearanceUpdate()
        }
    }

    /// 没放大时往下拖：图跟着手走、底色变淡；拖得够远或甩得够快就关掉，否则弹回去。
    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let offset = gesture.translation(in: view).y
        switch gesture.state {
        case .changed:
            let moved = max(0, offset)
            imageView.transform = CGAffineTransform(translationX: 0, y: moved)
            view.backgroundColor = UIColor.black.withAlphaComponent(1 - min(0.8, moved / 400))
            bar.alpha = moved > 0 ? 0 : 1
        case .ended, .cancelled:
            if gesture.state == .ended, offset > 120 || gesture.velocity(in: view).y > 900 {
                dismiss(animated: true)
            } else {
                UIView.animate(withDuration: 0.25) {
                    self.imageView.transform = .identity
                    self.view.backgroundColor = .black
                    self.bar.alpha = 1
                }
            }
        default:
            break
        }
    }

    /// 分享原图文件：先写一份带原名的临时副本，关掉看图时删掉。分享里不放"存储图像"。
    private func share() {
        let source = attachment
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let data = source.rawData else { return }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("图片分享-\(UUID().uuidString)", isDirectory: true)
            let name = source.displayName.replacingOccurrences(of: "/", with: "／")
            let file = folder.appendingPathComponent(name.isEmpty ? "图片" : name)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
            } catch { return }
            await MainActor.run { self?.presentShare(file) }
        }
    }

    private func presentShare(_ file: URL) {
        removeShareFile()
        shareFile = file
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.excludedActivityTypes = [.saveToCameraRoll]
        sheet.popoverPresentationController?.sourceView = bar.arrangedSubviews.last
        present(sheet, animated: true)
    }

    private func removeShareFile() {
        guard let shareFile else { return }
        try? FileManager.default.removeItem(at: shareFile.deletingLastPathComponent())
        self.shareFile = nil
    }

    #if DEBUG
    /// 回归用：现在显示的图多大（像素）、放大倍数、分享出去的临时文件；程序里点"分享"。
    var regressionImagePixels: CGSize? { imageView.image.map { CGSize(width: $0.size.width * $0.scale, height: $0.size.height * $0.scale) } }
    var regressionScrollView: UIScrollView { scrollView }
    var regressionShareFile: URL? { shareFile }
    func regressionShare() { share() }
    #endif
}

extension ChatImageViewer: UIGestureRecognizerDelegate {
    /// 往下拖关掉只在没放大、竖着往下拖时接手，别的交给放大后的滑动。
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, pan.view === scrollView,
              pan !== scrollView.panGestureRecognizer else { return true }
        let velocity = pan.velocity(in: view)
        return scrollView.zoomScale <= 1.01 && velocity.y > abs(velocity.x)
    }

    /// 图没放大时滚动视图自己的拖动挪不动（图放得下），和往下拖一起认，不然可能被它先吃掉。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other === scrollView.panGestureRecognizer
    }
}
