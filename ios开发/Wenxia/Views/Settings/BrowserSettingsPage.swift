// 2026-10-21（问题清单第 52 条，浏览器"你来接手"）：设置里的"浏览器"页。
// 能直接打开浏览器（先登录各网站）、看哪些网站存着登录数据、按站点清 / 全部清、
// 把选过"这一类以后不再问"的动作改回询问、清掉"发过的地址"记录。
// 10-22 下午用户定分两个沙箱：互联网、局域网（家里设备）的登录数据分开列、分开清（11-14 用户：不再说内网外网，改叫局域网和互联网）。

import SwiftUI
import WebKit

struct BrowserSettingsPage: View {
    @ObservedObject var store: ChatStore
    @State private var sites: [WebBrowserPolicy.BrowserSandbox: [WKWebsiteDataRecord]] = [:]
    @State private var isLoadingSites = true
    @State private var confirmingClearAll: WebBrowserPolicy.BrowserSandbox?
    @State private var sentAddressCount = BrowserSentAddressStore.shared.count

    var body: some View {
        List {
            Section {
                Button {
                    WebBrowserTool.shared.openFreeBrowser()
                } label: {
                    Label("打开浏览器", systemImage: "safari")
                }
            } footer: {
                Text("在这里先登录各网站，所有对话共用。顶上能切“互联网”和“局域网”，家里的设备在“局域网”登。AI 拿不到你的密码和 cookie；密码、付款、验证码都由你自己输。")
            }

            // 第 186 条（11-14 用户："能不能加入一个设置 模型可以选择搜索引擎 反正safari可以选择"）。
            Section {
                Picker("搜索引擎", selection: Binding(
                    get: { store.settings.browserSearchEngine },
                    set: { store.updateBrowserSearchEngine($0) }
                )) {
                    ForEach(BrowserSearchEngine.allCases) { engine in
                        Text(engine.title).tag(engine)
                    }
                }
            } footer: {
                Text("AI 上网搜索时先用这一家；搜不到时它可能自己换别家再搜。谷歌要能连上才能用。")
            }

            ForEach(WebBrowserPolicy.BrowserSandbox.allCases, id: \.self) { sandbox in
                Section {
                    let list = sites[sandbox] ?? []
                    if isLoadingSites {
                        HStack { ProgressView(); Text("正在读取……").foregroundStyle(.secondary) }
                    } else if list.isEmpty {
                        Text("没有网站存着数据").foregroundStyle(.secondary)
                    } else {
                        ForEach(list, id: \.displayName) { site in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(site.displayName)
                                    Text(Self.describe(site.dataTypes))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("清除") {
                                    Task {
                                        await WebBrowserTool.removeSite(site, sandbox: sandbox)
                                        await reloadSites()
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        Button("全部清除", role: .destructive) {
                            confirmingClearAll = sandbox
                        }
                    }
                } header: {
                    Text(sandbox == .external ? "互联网沙箱：存着登录数据的网站" : "局域网沙箱：存着登录数据的设备")
                } footer: {
                    Text(sandbox == .external
                         ? "普通网站和公网 IP 在这边。清除会退出这个网站的登录。邮箱网站的网页缓存用完会自动清掉，只留登录。"
                         : "localhost、192.168.x 这类局域网地址、.local 这类名字在这边，和互联网那边互相看不到。清除会退出这个设备的登录。")
                }
            }

            Section {
                let skipped = store.settings.browserSkippedAskCategories.sorted { $0.title < $1.title }
                if skipped.isEmpty {
                    Text("没有；提交、发送、转发、删除、发帖、购买、邮件里的链接都会先问你").foregroundStyle(.secondary)
                } else {
                    ForEach(skipped) { category in
                        HStack {
                            Text(category.title)
                            Spacer()
                            Button("改回询问") {
                                store.updateBrowserSkippedCategory(category, skipped: false)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            } header: {
                Text("选过“这一类以后不再问”的动作")
            } footer: {
                Text("只对登录过的网站有效。发邮件给从没发过的地址，就算选了不再问也会问。")
            }

            Section {
                HStack {
                    Text("发过的收件地址")
                    Spacer()
                    Text("\(sentAddressCount) 个").foregroundStyle(.secondary)
                }
                Button("清除记录", role: .destructive) {
                    BrowserSentAddressStore.shared.clear()
                    sentAddressCount = BrowserSentAddressStore.shared.count
                }
                .disabled(sentAddressCount == 0)
            } footer: {
                Text("只存地址的加盐哈希，不存地址本身，也不存邮件内容。清掉后下次给任何地址发信都会先问。")
            }
        }
        .navigationTitle("浏览器")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reloadSites() }
        .confirmationDialog(confirmingClearAll == .local ? "清除局域网沙箱里所有设备的登录数据？" : "清除互联网沙箱里所有网站的登录数据？",
                            isPresented: Binding(get: { confirmingClearAll != nil }, set: { if !$0 { confirmingClearAll = nil } }), titleVisibility: .visible) {
            Button("全部清除", role: .destructive) {
                let sandbox = confirmingClearAll ?? .external
                Task {
                    await WebBrowserTool.removeAllSites(sandbox: sandbox)
                    await reloadSites()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(confirmingClearAll == .local ? "这边的设备都会退出登录；互联网那边不动。" : "这边的网站都会退出登录；局域网那边不动。")
        }
    }

    private func reloadSites() async {
        isLoadingSites = true
        var loaded: [WebBrowserPolicy.BrowserSandbox: [WKWebsiteDataRecord]] = [:]
        for sandbox in WebBrowserPolicy.BrowserSandbox.allCases {
            loaded[sandbox] = await WebBrowserTool.storedSites(sandbox: sandbox)
        }
        sites = loaded
        isLoadingSites = false
        sentAddressCount = BrowserSentAddressStore.shared.count
    }

    static func describe(_ types: Set<String>) -> String {
        var parts: [String] = []
        if types.contains(WKWebsiteDataTypeCookies) { parts.append("cookie") }
        if types.contains(WKWebsiteDataTypeLocalStorage) || types.contains(WKWebsiteDataTypeSessionStorage) { parts.append("本地存储") }
        if types.contains(WKWebsiteDataTypeIndexedDBDatabases) || types.contains(WKWebsiteDataTypeWebSQLDatabases) { parts.append("数据库") }
        if types.contains(WKWebsiteDataTypeDiskCache) || types.contains(WKWebsiteDataTypeMemoryCache) || types.contains(WKWebsiteDataTypeFetchCache)
            || types.contains(WKWebsiteDataTypeOfflineWebApplicationCache) { parts.append("缓存") }
        if types.contains(WKWebsiteDataTypeServiceWorkerRegistrations) { parts.append("后台脚本") }
        return parts.isEmpty ? "其他数据" : parts.joined(separator: "、")
    }
}
