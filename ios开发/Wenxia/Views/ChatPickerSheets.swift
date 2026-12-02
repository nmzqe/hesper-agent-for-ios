import SwiftUI

struct FavoritePickerSheet: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var newFolderName = ""

    var body: some View {
        NavigationStack {
            List {
                if let session = store.selectedSession, session.favoriteFolderID != nil {
                    Section {
                        Button(role: .destructive) {
                            store.setFavoriteFolder(nil, for: session)
                            dismiss()
                        } label: {
                            Label("取消收藏", systemImage: "star.slash")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                    }
                }

                Section("收藏夹") {
                    ForEach(store.favoriteFolders) { folder in
                        Button {
                            if let session = store.selectedSession {
                                store.setFavoriteFolder(folder.id, for: session)
                            }
                            dismiss()
                        } label: {
                        HStack {
                            Label(folder.name, systemImage: "folder")
                            Spacer()
                                if store.selectedSession?.favoriteFolderID == folder.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Section("新建收藏夹") {
                    TextField("收藏夹名称", text: $newFolderName)
                    Button {
                        let folder = store.createFavoriteFolder(named: newFolderName)
                        if let session = store.selectedSession {
                            store.setFavoriteFolder(folder.id, for: session)
                        }
                        dismiss()
                    } label: {
                        Label("新建并收藏", systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                }
            }
            .navigationTitle("收藏对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
            }
        }
    }
}

struct ModelPickerSheet: View {
    @ObservedObject var store: ChatStore
    let onDismiss: () -> Void
    @Environment(\.appThemeStyle) private var theme
    @State private var searchText = ""

    var body: some View {
        VStack(spacing: 0) {
            // 第 62 条：标题前面的彩色小方块去掉，说明一行也去掉（下面的搜索框已经说清了）。
            HStack(spacing: 12) {
                Text("选择模型")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(theme.primaryText)

                Spacer()

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(theme.secondaryText)
                        .frame(width: 40, height: 40)
                        .background(theme.controlSurface, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭模型选择")
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 12)

            HStack(spacing: 11) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(theme.secondaryText)

                TextField("搜索模型", text: $searchText)
                    .foregroundStyle(theme.primaryText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background(theme.composerSurface, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(theme.border, lineWidth: 0.5)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            ModelListContent(
                store: store,
                currentProviderOnly: false,
                searchText: searchText,
                dismissOnSelect: onDismiss,
                initialScrollTargetID: store.currentConversationConfiguration.id
            )
            .frame(maxHeight: .infinity)
        }
        .background(theme.screenBackground)
    }

}
