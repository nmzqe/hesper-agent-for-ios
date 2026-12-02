import SwiftUI

struct SessionListView: View {
    @ObservedObject var store: ChatStore
    @State private var pendingDeletion: ChatSession?

    var body: some View {
        List {
            ForEach(store.sessions) { session in
                Button {
                    store.selectSession(session)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "bubble.left")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 22)

                        VStack(alignment: .leading, spacing: 5) {
                            Text(store.displayTitle(for: session))
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)

                            SessionRelativeTimeText(date: session.updatedAt)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if store.isSending(sessionID: session.id) {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel("正在生成回复")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        pendingDeletion = session
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
            // 第 157 条：iPad 左栏也能长按拖动排顺序。
            .onMove { source, destination in
                store.moveSessions(fromOffsets: source, toOffset: destination)
            }
        }
        .sessionDeletionConfirmation(
            store: store,
            pendingSession: $pendingDeletion
        )
    }
}

extension View {
    func sessionDeletionConfirmation(
        store: ChatStore,
        pendingSession: Binding<ChatSession?>
    ) -> some View {
        modifier(
            SessionDeletionConfirmationModifier(
                store: store,
                pendingSession: pendingSession
            )
        )
    }
}

private struct SessionDeletionConfirmationModifier: ViewModifier {
    @ObservedObject var store: ChatStore
    @Binding var pendingSession: ChatSession?

    func body(content: Content) -> some View {
        content.alert(
            "删除对话？",
            isPresented: Binding(
                get: { pendingSession != nil },
                set: { isPresented in
                    if !isPresented {
                        pendingSession = nil
                    }
                }
            ),
            presenting: pendingSession
        ) { session in
            Button("取消", role: .cancel) {
                pendingSession = nil
            }
            Button("删除", role: .destructive) {
                pendingSession = nil
                store.deleteSession(session)
            }
        } message: { session in
            Text("要删除“\(store.displayTitle(for: session))”吗？此操作无法撤销。")
        }
    }
}

struct SessionRelativeTimeText: View {
    let date: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Text(Self.format(date, relativeTo: context.date))
        }
    }

    private static func format(_ date: Date, relativeTo now: Date) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))

        if elapsed < 60 {
            return "刚刚"
        }

        if elapsed < 3_600 {
            let minutes = max(1, Int(elapsed / 60))
            return "\(minutes) 分钟前"
        }

        if elapsed < 86_400 {
            let hours = max(1, Int(elapsed / 3_600))
            return "\(hours) 小时前"
        }

        let days = max(1, Int(elapsed / 86_400))
        return "\(days) 天前"
    }
}
