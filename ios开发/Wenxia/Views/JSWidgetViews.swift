// 2026-10-21（问题清单第 52 条②）：聊天气泡里的 JS 小部件卡片（run_javascript 的 display 为 static / interactive 时）。
//
// 显示规则（兼顾"列表要提前知道行高"和"滑动不卡"，用户 10-21 同意"先放截图、点了才动"；10-23 第 74 条改成出现就动）：
// - 卡片大小 = 记录里的 width/height（工具跑的时候按实际渲染出来的内容量好的，10-22）等比缩到气泡宽度以内，一开始就固定
//   → 行高第一次排版就是真的（技术原则第 64 条）。可交互的跑起来后内容再长出卡片（切到更高的页签）：第 270 条（11-27）起卡片跟着长高、
//   只长不缩、最高 1024，记进记录；原来是在卡片里上下滑，玩游戏时一碰就上下动。
// - 默认只放一张静态截图（普通 Image，和生成图一样便宜）。
// - display == interactive 的卡片出现在屏幕上就自己换成真的 WKWebView（同样大小，行高不变），不用点（第 74 条，10-23 用户：
//   "为啥要点击开始才能交互 … 直接交互呗"；原来右上角有播放 / 停止按钮）。页面跑好之前截图盖在上面，免得先闪一下白。
// - 同一时间最多一个活的：屏幕上有两个时先出现的那个跑，点另一个换它跑；滑出屏幕（视图销毁）或内存警告时自动停掉，不留 WebView。
// - 页面里的 localStorage 是这个小部件自己的一份，存在手机上，下次打开放回去（第 74 条"记住交互"）；存了东西后截一张现在的样子换掉截图。
// - 截图按深浅色各一张：在没有那一种截图的深浅色下出现时，排队在屏幕外重跑页面补截，补好前先放占位（大小不变）。
// - 第 265 条：能录成视频的（记录里 videoOK），卡片下面多一行"导出视频"（`WidgetVideoBar`）。

import SwiftUI
import UIKit
import WebKit

struct JSWidgetCard: View {
    /// 第 320 条：卡片放在哪。工具那一行下面（老规矩，旧记录）；正文里 AI 写引用的地方 / 回答最后（`slot` 区分同一张图的几个位置）。
    enum Placement: Equatable {
        case toolLine
        case answer(slot: String)
    }

    let sessionID: UUID
    let callID: String
    var placement: Placement = .toolLine
    @ObservedObject private var store = JSWidgetStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.preparedRowViewport) private var rowViewport
    /// 活的页面跑好了没有；没好之前截图盖在上面。
    @State private var liveReady = false
    /// 第 166 条：后台读好的截图（在屏幕上时卡片自己拿着，缓存扔了也不消失）和它是哪种深浅色的。
    @State private var loaded: UIImage?
    @State private var loadedDarkMode: Bool?
    /// 读了一小会儿还没好就转圈（和聊天里的图一样，第 92 条）。
    @State private var waiting = false
    /// 第 94 条：刚画好的第一次出来淡入一次；翻回旧消息、重新打开对话、开了"减弱动态效果"时直接显示。
    @State private var fadingIn: Bool

    init(sessionID: UUID, callID: String, placement: Placement = .toolLine) {
        self.sessionID = sessionID
        self.callID = callID
        self.placement = placement
        _fadingIn = State(initialValue: !UIAccessibility.isReduceMotionEnabled
            && JSWidgetStore.shared.isDrawing(sessionID: sessionID, callID: callID))
    }

    /// 哪张卡片在显示：工具行下面照老规矩（扣着的、换掉的、给过引用的都不放）；正文里的由引用那一块先找好最后一版，这里只要它还在、画了东西。
    private var shownWidget: JSWidgetStore.Widget? {
        switch placement {
        case .toolLine:
            guard !store.isHeld(sessionID: sessionID, callID: callID) else { return nil }
            return store.toolLineWidget(sessionID: sessionID, callID: callID)
        case .answer:
            guard let widget = store.widget(sessionID: sessionID, callID: callID), widget.kind != .none else { return nil }
            return widget
        }
    }

    /// "同一时间只跑一个"按这个认：同一张图在正文里引用了几处，每处各算一个，不会两处一起跑、一处滑走把另一处停掉。
    private var liveKey: String {
        switch placement {
        case .toolLine: return callID
        case let .answer(slot): return callID + "#" + slot
        }
    }

    var body: some View {
        // 第 118 条：这条回答还没结束，AI 可能还要改——画好了也先不给看，回答结束才出卡片。
        // 第 134 条（10-31 用户："或者干脆不显示 直接就光显示调用工具 思考 调用工具 思考"）：扣着的时候什么都不放（原来放"正在渲染"的框）。
        // 被新版本换掉的（第 78 条③）什么都不显示（第 88 条②，用户："这个已经替换 不用写 直接原来的位置替换就行 不用告知"，
        // 选了"只去掉那行字、新图照旧出在最新那一轮下面"）。原来留一行"已换成下面的新版本"。
        if let widget = shownWidget {
            // 卡片最宽 = 聊天里实际能用的宽度（第 78 条⑤；原来写死 340）。新画的按这个宽度建，正好放下；
            // 比它宽的（旧的、内容撑宽的、换了屏幕）整张等比缩小，截图和活页面一个样子。
            let width = min(CGFloat(widget.width), JavaScriptSandbox.chatCardWidth())
            let scale = width / CGFloat(widget.width)
            let height = (CGFloat(widget.height) * scale).rounded()
            let isLive = store.isLive(liveKey)
            let darkMode = colorScheme == .dark
            VStack(alignment: .leading, spacing: 4) {
                if !widget.title.isEmpty {
                    Text(widget.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ZStack {
                    if isLive {
                        // 活页面按记录里的大小排版（和截图时一样），再整体缩到卡片里；原来直接塞进卡片宽，
                        // 比卡片宽的页面会按卡片宽重新排版、右边被切（第 78 条⑤，手机上那个三维图就是这样）。
                        JSWidgetLiveView(widget: widget, darkMode: darkMode,
                                         savedState: store.state(sessionID: sessionID, callID: callID),
                                         onReady: { liveReady = true },
                                         onTerminate: {
                                             liveReady = false
                                             store.liveTerminated(sessionID: sessionID, callID: liveKey)
                                         })
                            .frame(width: CGFloat(widget.width), height: CGFloat(widget.height))
                            .scaleEffect(scale, anchor: .topLeading)
                            .frame(width: width, height: height, alignment: .topLeading)
                            .accessibilityIdentifier("js-widget-live-\(callID)")
                    }
                    if !isLive || !liveReady {
                        // 第 166 条：框一直按记下的大小留着；图在后台读、或者这种深浅色要重画时框里转圈，好了淡入。
                        let snapshot = store.cachedSnapshot(sessionID: sessionID, callID: callID, darkMode: darkMode)
                            ?? (loadedDarkMode == darkMode ? loaded : nil)
                        ZStack {
                            if let snapshot {
                                Image(uiImage: snapshot)
                                    .resizable()
                                    .transition(.opacity)
                            } else if waiting || store.isSnapshotPending(sessionID: sessionID, callID: callID, darkMode: darkMode) {
                                ProgressView()
                            } else if store.isSnapshotFailed(sessionID: sessionID, callID: callID, darkMode: darkMode) {
                                Text(widget.kind == .interactive ? "点一下运行" : "没有截到图")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: snapshot != nil)
                        .frame(width: width, height: height)
                        .contentShape(Rectangle())
                        // 屏幕上同时有两个可交互的、这个没在跑：点一下换它跑。手势只挂在截图上，不碰活的页面。
                        .onTapGesture {
                            if widget.kind == .interactive {
                                store.activate(sessionID: sessionID, callID: liveKey)
                            }
                        }
                        .allowsHitTesting(!isLive)
                    }
                }
                // 第 94 条：刚画好的图在框的浅底上淡入，中间不空一下（截图本身不透明，平时看不到这层底）。
                .opacity(fadingIn ? 0 : 1)
                .frame(width: width, height: height)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color(.separator).opacity(0.55), lineWidth: 0.5)
                }
                // 第 265 条：自己会动、不能操作的动画，下面一行"导出视频"（高度固定，行高一开始就定）。
                if widget.videoOK == true {
                    WidgetVideoBar(widget: widget, width: width)
                }
            }
            // 正文里的卡片和字左边对齐（正文宽 = 卡片最宽 + 8）。
            .padding(.leading, placement == .toolLine ? 8 : 0)
            .padding(.vertical, 2)
            .task(id: darkMode) {
                waiting = false
                guard store.cachedSnapshot(sessionID: sessionID, callID: callID, darkMode: darkMode) == nil else { return }
                let spinner = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(120))
                    if !Task.isCancelled { waiting = true }
                }
                defer { spinner.cancel() }
                let image = await store.snapshot(sessionID: sessionID, callID: callID, darkMode: darkMode)
                guard !Task.isCancelled else { return }
                if let image {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                        loaded = image; loadedDarkMode = darkMode; waiting = false
                    }
                } else {
                    // 这种深浅色下还没有截图：排队在屏幕外重画一张，等的时候照样转圈（补好了缓存里就有，卡片跟着刷新）。
                    waiting = false
                    store.requestSnapshot(widget, darkMode: darkMode)
                }
            }
            .background {
                // 第 166 条：上屏时报一下在不在对话最底下两屏（那里的图一直留着）。
                GeometryReader { proxy in
                    Color.clear.onAppear {
                        let frame = proxy.frame(in: .named(PreparedRowViewport.coordinateSpace))
                        let bottom = rowViewport?.keep.map { $0.overlaps(frame.minY...max(frame.minY, frame.maxY)) } ?? false
                        store.cardAppeared(sessionID: sessionID, callID: callID, bottom: bottom)
                    }
                }
            }
            .onAppear {
                if widget.kind == .interactive {
                    store.interactiveCardAppeared(sessionID: sessionID, callID: liveKey)
                }
            }
            .onDisappear {
                // 滑出屏幕就停：不让看不见的 WebView 继续跑。
                store.interactiveCardDisappeared(sessionID: sessionID, callID: liveKey)
            }
            .onChange(of: isLive) { _, _ in liveReady = false }
            .onAppear {
                store.takeDrawing(sessionID: sessionID, callID: callID)
                // 第 320 条：正文引用处出现了，就算给用户看过（停下、出错也留着）。
                if placement != .toolLine { store.noteShownInline(sessionID: sessionID, callID: callID) }
                if fadingIn { withAnimation(.easeOut(duration: 0.2)) { fadingIn = false } }
            }
        }
    }
}

/// 真的跑起来的小部件：同一套加固配置（断网、不留数据、不放行导航），加载同一份 html，再跑同一段 code。
struct JSWidgetLiveView: UIViewRepresentable {
    let widget: JSWidgetStore.Widget
    let darkMode: Bool
    /// 这个小部件存过的 localStorage（第 74 条），建页面时放进去。
    let savedState: [String: String]
    /// 页面加载完、代码跑完（或跑了 1.5 秒还没完）时叫一次。
    let onReady: () -> Void
    /// 页面进程被系统杀了（第 166 条：原来没管，页面变白、框里什么都没有）。
    let onTerminate: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(widget: widget, darkMode: darkMode, onReady: onReady, onTerminate: onTerminate) }

    func makeUIView(context: Context) -> WKWebView {
        let webView = JavaScriptSandbox.makeWebView(
            size: CGSize(width: widget.width, height: widget.height),
            darkMode: darkMode,
            handler: nil,
            libraries: widget.libraries,
            savedState: savedState,
            stateHandler: context.coordinator,
            grabHandler: context.coordinator,
            // 第 270 条：AI 写死高度的不报大小、不长高。
            sizeHandler: widget.fixedHeight == true ? nil : context.coordinator
        )
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        // 第 270 条：自适应的，内容长出卡片时卡片跟着长高（`wxSize` → `JSWidgetStore.grow`），卡片里不再上下滑（原来 10-22 起能滑，
        // 玩游戏时一碰就上下动），只有已经 1024 高、还装不下时才让滑；AI 写死高度的照它的意思，内容超出就在卡片里滑。
        webView.scrollView.isScrollEnabled = widget.fixedHeight == true || widget.height >= Double(JavaScriptSandbox.maxHeight)
        // 没有断网规则就不加载（正常不会发生：▶ 按钮先等规则编好；回归里 setLive 之前工具已经跑过）。
        if JavaScriptSandbox.hasBlockRules {
            webView.loadHTMLString(JavaScriptSandbox.pageHTML(body: widget.html, darkMode: darkMode, scrollable: true), baseURL: nil)
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        // 页面拿着 coordinator（消息接收方），不拆会一直留着。
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "wxState", contentWorld: .page)
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "wxGrab", contentWorld: .page)
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "wxSize", contentWorld: .page)
        JSWidgetStore.shared.clearGrabRegions(webView: uiView)
        coordinator.snapshotTask?.cancel()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let widget: JSWidgetStore.Widget
        let darkMode: Bool
        let onReady: () -> Void
        let onTerminate: () -> Void
        weak var webView: WKWebView?
        var snapshotTask: Task<Void, Never>?
        private var didReportReady = false

        init(widget: JSWidgetStore.Widget, darkMode: Bool, onReady: @escaping () -> Void, onTerminate: @escaping () -> Void) {
            self.widget = widget
            self.darkMode = darkMode
            self.onReady = onReady
            self.onTerminate = onTerminate
        }

        nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            MainActor.assumeIsolated { onTerminate() }
        }

        private func reportReady() {
            guard !didReportReady else { return }
            didReportReady = true
            guard let webView else { onReady(); return }
            // 先和截图时一样把被压窄的 SVG 等比缩好（第 78 条⑤），再拿掉上面的截图，不露出没缩好的那一下；
            // 代码跑完才登记拖动事件的（没改页面结构，MutationObserver 不会叫）：这时再报一次自己处理拖动的地方（第 78 条②）。
            Task { @MainActor in
                _ = await JavaScriptSandbox.evaluate(JavaScriptSandbox.fitScript, in: webView)
                self.onReady()
                webView.evaluateJavaScript("window.__wxReportGrab && window.__wxReportGrab()", completionHandler: nil)
            }
        }

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated {
                let code = widget.code
                guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    // 只有 html：等两帧画出来再拿掉上面的截图。
                    webView.evaluateJavaScript("new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))") { [weak self] _, _ in
                        MainActor.assumeIsolated { self?.reportReady() }
                    }
                    return
                }
                let body = """
                const __wxUser = async () => {
                \(code)
                };
                await __wxUser();
                return null;
                """
                webView.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reportReady() }
                }
                // 代码一直不结束（等用户点、一直在动）也不能一直盖着。
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(1500))
                    self?.reportReady()
                }
            }
        }

        /// 页面里 localStorage 改了（第 74 条）：交给 JSWidgetStore 存；停 0.8 秒后截一张现在的样子换掉截图。
        /// 页面报上来自己处理拖动的地方（第 78 条②，`wxGrab`）：交给 JSWidgetStore，聊天列表开始滑之前问它。
        /// 页面报上来内容多高（第 270 条，`wxSize`）：比卡片高就让卡片长高，长了也截一张新的。
        nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                if message.name == "wxSize" {
                    let numbers = (message.body as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
                    guard let webView, numbers.count == 2 else { return }
                    webView.scrollView.isScrollEnabled = numbers[1] > Double(JavaScriptSandbox.maxHeight) + JSWidgetStore.growSlack
                    if JSWidgetStore.shared.grow(sessionID: widget.sessionID, callID: widget.callID, contentHeight: numbers[1]) != nil {
                        scheduleSnapshot()
                    }
                    return
                }
                if message.name == "wxGrab" {
                    guard let webView, let items = message.body as? [Any] else { return }
                    let regions = items.compactMap { item -> CGRect? in
                        let numbers = (item as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
                        return numbers.count == 4 ? CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]) : nil
                    }
                    JSWidgetStore.shared.setGrabRegions(regions, webView: webView)
                    return
                }
                guard let body = message.body as? [String: Any], let op = body["op"] as? String else { return }
                JSWidgetStore.shared.updateState(sessionID: widget.sessionID, callID: widget.callID, op: op,
                                                 key: body["key"] as? String, value: body["value"] as? String)
                scheduleSnapshot()
            }
        }

        /// 停 0.8 秒后截一张现在的样子换掉截图（存了东西、卡片长高了都叫它；再叫一次就重新计时）。
        private func scheduleSnapshot() {
            snapshotTask?.cancel()
            snapshotTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(800))
                guard let self, !Task.isCancelled, let webView = self.webView else { return }
                let image = try? await webView.takeSnapshot(configuration: nil)
                guard !Task.isCancelled, let image else { return }
                JSWidgetStore.shared.replaceSnapshot(image, sessionID: self.widget.sessionID,
                                                     callID: self.widget.callID, darkMode: self.darkMode)
            }
        }

        nonisolated func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            MainActor.assumeIsolated {
                decisionHandler(JavaScriptSandbox.isOwnPageLoad(navigationAction) ? .allow : .cancel)
            }
        }
    }
}

/// 第 320 条（12-09 用户："ai在正式回答可以通过引用链接直接决定图放到哪里"）：AI 在回答里放图的引用。
/// 写法是 Markdown 图片：单独一行 `![标题](widget:那次调用的 call_id)`；解析时这一行变成一块卡片（`RichMarkdownBlock.widget`）。
/// 同一张图写几次就出几处（用户："真有需要同时引用多次就给他了"）。
enum WidgetReference {
    static let scheme = "widget:"

    /// 一个完整的引用（标题、编号）。
    private static let pattern = try! NSRegularExpression(pattern: #"!\[([^\]\n]*)\]\(widget:([^)\s]+)\)"#)
    /// 单独占一行的引用，后面紧跟着下一行字（中间没空行）。
    private static let lineFollowedByText = try! NSRegularExpression(
        pattern: #"(?m)^([ \t]*!\[[^\]\n]*\]\(widget:[^)\s]+\)[ \t]*)\n(?=[^\n])"#)

    /// 工具结果里给 AI 照抄的那一行。标题里的方括号、圆括号、换行去掉，免得把写法弄坏。
    static func markdown(title: String, callID: String) -> String {
        let clean = String(title.filter { !"[]()\n\r".contains($0) })
        return "![\(clean)](\(scheme)\(callID))"
    }

    /// 图片地址是 `widget:编号` 时取出编号。
    static func callID(fromSource source: String) -> String? {
        guard source.hasPrefix(scheme) else { return nil }
        let id = source.dropFirst(scheme.count).trimmingCharacters(in: .whitespaces)
        return id.isEmpty ? nil : id
    }

    /// 先粗看一眼，没有就不用跑正则。
    static func mightContain(_ text: String) -> Bool {
        text.contains("](widget:")
    }

    /// 文里写到的编号，按出现先后（同一个写几次就有几个）。
    static func callIDs(in text: String) -> [String] {
        guard mightContain(text) else { return [] }
        let ns = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 2)) }
    }

    /// 第 320 条补漏（12-10 用户："可以"）：真的会显示成图的引用的编号，按出现先后——用显示用的同一个解析器算。
    /// 写在表格格子里、标题行里的只显示成一行"🖼︎ 标题"小字，写在代码块里的就是代码：这些不算放过了，图照样接在回答最后，不会丢。
    /// 同一段原文只解析一次（卡片每次刷新都要问）。
    @MainActor static func shownCallIDs(in text: String) -> [String] {
        guard mightContain(text) else { return [] }
        if let cached = shownCache[text] { return cached }
        var result: [String] = []
        func walk(_ blocks: [RichMarkdownBlock]) {
            for block in blocks {
                switch block {
                case let .widget(callID, _): result.append(callID)
                case let .blockquote(children): walk(children)
                case let .unorderedList(items), let .orderedList(_, items): items.forEach { walk($0.blocks) }
                default: break
                }
            }
        }
        walk(RichMarkdownParser.parseSafely(text))
        if shownCache.count >= 32 { shownCache.removeAll() }
        shownCache[text] = result
        return result
    }

    @MainActor private static var shownCache: [String: [String]] = [:]

    /// 给显示用：单独一行的引用后面紧跟着字时补一个空行，让引用自成一块——写到下一段时图就出来，
    /// 不用等后面那段写完（不补的话和后面的字算一段，整段写完图才插进去，把字往下挤）。只在后面的字来了才补，前面的永远是后面的开头。
    static func normalized(_ text: String) -> String {
        guard mightContain(text) else { return text }
        let ns = text as NSString
        return lineFollowedByText.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length),
                                                           withTemplate: "$1\n\n")
    }

    /// 正在写的尾巴（还没成块、按纯文本显示）里不露引用：写完的引用拿掉，末尾写了一半、还可能变成引用的也先藏着。
    static func hidingInTail(_ text: String) -> String {
        guard text.contains("!") else { return text }
        var result = text
        if mightContain(result) {
            let ns = result as NSString
            result = pattern.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        }
        // 行首只写了一个"!"：可能是引用的开头。
        if result.hasSuffix("!"), result.dropLast().last.map({ $0 == "\n" }) ?? true {
            return String(result.dropLast())
        }
        guard let start = result.range(of: "![", options: .backwards) else { return result }
        let tail = result[start.lowerBound...]
        guard !tail.contains("\n") else { return result }
        if isPartialReference(tail) { return String(result[..<start.lowerBound]) }
        return result
    }

    /// `![标题` / `![标题]` / `![标题](wid` / `![标题](widget:编号` 这样还没写完的引用。
    private static func isPartialReference(_ tail: Substring) -> Bool {
        guard let close = tail.firstIndex(of: "]") else { return true }
        let after = tail[tail.index(after: close)...]
        guard let open = after.first else { return true }
        guard open == "(" else { return false }
        let destination = after.dropFirst()
        if destination.count <= scheme.count { return scheme.hasPrefix(destination) }
        return destination.hasPrefix(scheme) && !destination.contains(")") && !destination.contains(" ")
    }

    /// 复制、选择文字时：引用换成"[图：标题]"（没有标题写"[图]"）。
    static func plainText(_ text: String) -> String {
        guard mightContain(text) else { return text }
        let ns = text as NSString
        var result = ""
        var cursor = 0
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let title = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            result += title.isEmpty ? "[图]" : "[图：\(title)]"
            cursor = match.range.location + match.range.length
        }
        result += ns.substring(from: cursor)
        return result
    }
}
