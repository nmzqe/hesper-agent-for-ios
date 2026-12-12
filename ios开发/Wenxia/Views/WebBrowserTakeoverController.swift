// 2026-10-21（问题清单第 52 条，浏览器"你来接手"）：用户自己操作浏览器的全屏界面。
// 就是模型正在用的那些 WKWebView 搬进来（WebBrowserTool.present），有地址栏（能随便换网址）、前进后退刷新、
// "好了，交还"和"取消"；设置页"打开浏览器"也用它（mode = .free，按钮叫"完成"）；浏览器小窗点开全屏也用它
// （mode = .watch，只有右上角"缩小"，模型照常用；模型这时停下等接手就原地换成接手模式，见 enterHandBack）。
// 10-22 下午用户定"允许同时打开多个网页"：这个对话开着的网页都在顶上的切换条里（"p1 互联网""p2 局域网"），左右点着换；
// 10-26 第 84 条（用户："直接模仿谷歌啥的在这个上面的网页条上加一个x号"）：切换条改成标签页，每格带 ×，只开一个网页也显示；
// 同一条晚上（用户："就像谷歌一样显示就行""最好一个图标让人一眼能看到""可以一个ai一个鼠标"）：标签只写网页标题，
// AI 正在用的那格前面一个"鼠标 + AI"图标，正看着它时网页四周一圈强调色；顶上那行"AI 正在浏览"去掉。
// 一个网页待在它自己的沙箱里，地址栏里输了另一个沙箱的地址只提示一句，不在这个网页里开。
// 接手期间（handBack / free）模型不能读也不能动（WebBrowserTool.execute 直接返回 takeover_in_progress）。
// 弹窗、HTTP 认证、网页想唤起别的 App、网页要摄像头 / 麦克风（10-22 晚加），在这里直接问用户；下载照样不允许，只提示一句。
// 用 UIKit 写：要从聊天页和设置页（fullScreenCover）两处都能弹出来，直接 present 最省事。

import UIKit
import WebKit

@MainActor
final class WebBrowserTakeoverController: UIViewController, UITextFieldDelegate {
    enum Mode {
        /// 模型在等：交还后把页面给模型。
        case handBack(reason: String)
        /// 设置页打开的：自己用，用完点"完成"。
        case free
        /// 小窗点开的全屏：看着模型操作、也能自己点；右上角"缩小"回小窗，模型不停。
        case watch
    }

    /// 切换条上的一个网页。
    struct PageItem {
        let id: Int
        let sandboxTitle: String
        let webView: WKWebView

        /// 标签上写的（第 84 条，照浏览器：不写 p1、互联网 / 局域网）：网页标题；还没有标题写站名，什么都没开写"空白页"。
        @MainActor var title: String {
            if let title = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
            if let host = webView.url?.host(), !host.isEmpty { return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
            return "空白页"
        }
    }

    let sessionID: UUID
    private(set) var pages: [PageItem]
    private(set) var selectedPageID: Int
    private(set) var mode: Mode
    private var onFinish: ((Bool) -> Void)?
    /// 用户点了网页条上的 ×（第 84 条）：由 WebBrowserTool 关掉那个网页，再叫 `pagesDidChange`。
    var onClosePage: ((Int) -> Void)?
    /// AI 正在用的网页（WebBrowserTool.updateAIMarker 给：这次回答还没结束才有）。只在小窗全屏时标出来。
    private(set) var aiPageID: Int?
    /// 标 AI 网页用的颜色：主题强调色。
    var accent: UIColor = .tintColor

    /// 这个界面开着时模型能不能继续用页面：接手、设置页打开的不能；小窗全屏看着的能。
    var blocksModel: Bool {
        if case .watch = mode { return false }
        return true
    }

    /// 现在显示的那个网页。
    var currentWebView: WKWebView? { pages.first { $0.id == selectedPageID }?.webView }

    private let cancelButton = UIButton(type: .system)
    private let doneButton = UIButton(type: .system)
    private let reasonLabel = UILabel()
    private let addressField = UITextField()
    private let pageStrip = UIStackView()
    /// 第 187 条（11-13）：一个对话最多 6 个网页，一排放不下时网页条能左右滑；3 个以内照旧铺满。
    private let pageStripScroll = UIScrollView()
    private static let minimumPageTabWidth: CGFloat = 96
    private var pageStripMinimumWidth: NSLayoutConstraint?
    private let backButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private let reloadButton = UIButton(type: .system)
    private let noticeLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .bar)
    private let topBar = UIView()
    private let bottomBar = UIView()
    private var webViewConstraints: [NSLayoutConstraint] = []
    private var switcherHeight: NSLayoutConstraint?
    private lazy var addressLeading = addressField.leadingAnchor.constraint(equalTo: cancelButton.trailingAnchor, constant: 10)
    private var progressObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?
    private var noticeTask: Task<Void, Never>?
    /// 网页标题变了，标签跟着改。
    private var titleObservations: [NSKeyValueObservation] = []
    /// AI 正在用的网页正显示着时，网页四周那一圈。
    private let aiBorder = UIView()
    private var reasonTop: NSLayoutConstraint?

    init(pages: [PageItem], selectedID: Int, sessionID: UUID, mode: Mode, onFinish: @escaping (Bool) -> Void) {
        self.pages = pages
        self.selectedPageID = pages.contains { $0.id == selectedID } ? selectedID : (pages.first?.id ?? 0)
        self.sessionID = sessionID
        self.mode = mode
        self.onFinish = onFinish
        super.init(nibName: nil, bundle: nil)
        isModalInPresentation = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        topBar.backgroundColor = .secondarySystemBackground
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)

        cancelButton.setTitle("取消", for: .normal)
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(cancelButton)

        doneButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        doneButton.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(doneButton)
        // 两个按钮按字宽，多出来的地方给地址栏。
        cancelButton.setContentHuggingPriority(.required, for: .horizontal)
        doneButton.setContentHuggingPriority(.required, for: .horizontal)

        addressField.borderStyle = .roundedRect
        addressField.placeholder = "输入网址"
        addressField.keyboardType = .URL
        addressField.autocapitalizationType = .none
        addressField.autocorrectionType = .no
        addressField.returnKeyType = .go
        addressField.clearButtonMode = .whileEditing
        addressField.font = .preferredFont(forTextStyle: .subheadline)
        addressField.delegate = self
        addressField.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(addressField)

        pageStrip.axis = .horizontal
        pageStrip.distribution = .fillEqually
        pageStrip.spacing = 4
        pageStrip.translatesAutoresizingMaskIntoConstraints = false
        pageStripScroll.showsHorizontalScrollIndicator = false
        pageStripScroll.alwaysBounceHorizontal = false
        pageStripScroll.translatesAutoresizingMaskIntoConstraints = false
        pageStripScroll.addSubview(pageStrip)
        topBar.addSubview(pageStripScroll)

        reasonLabel.font = .preferredFont(forTextStyle: .footnote)
        reasonLabel.textColor = .secondaryLabel
        reasonLabel.numberOfLines = 2
        reasonLabel.textAlignment = .center
        reasonLabel.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(reasonLabel)
        applyMode()

        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.progress = 0
        topBar.addSubview(progressView)

        bottomBar.backgroundColor = .secondarySystemBackground
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomBar)

        backButton.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        backButton.accessibilityLabel = "后退"
        backButton.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        forwardButton.setImage(UIImage(systemName: "chevron.right"), for: .normal)
        forwardButton.accessibilityLabel = "前进"
        forwardButton.addTarget(self, action: #selector(goForward), for: .touchUpInside)
        reloadButton.setImage(UIImage(systemName: "arrow.clockwise"), for: .normal)
        reloadButton.accessibilityLabel = "刷新"
        reloadButton.addTarget(self, action: #selector(reload), for: .touchUpInside)
        noticeLabel.font = .preferredFont(forTextStyle: .footnote)
        noticeLabel.textColor = .secondaryLabel
        noticeLabel.textAlignment = .center
        noticeLabel.numberOfLines = 2
        noticeLabel.text = ""
        let stack = UIStackView(arrangedSubviews: [backButton, forwardButton, reloadButton, noticeLabel])
        stack.axis = .horizontal
        stack.spacing = 18
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(stack)

        let switcherHeight = pageStripScroll.heightAnchor.constraint(equalToConstant: 0)
        self.switcherHeight = switcherHeight
        let stripMinimumWidth = pageStrip.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
        self.pageStripMinimumWidth = stripMinimumWidth
        let stripFillWidth = pageStrip.widthAnchor.constraint(equalTo: pageStripScroll.frameLayoutGuide.widthAnchor)
        stripFillWidth.priority = .defaultLow
        let reasonTop = reasonLabel.topAnchor.constraint(equalTo: pageStripScroll.bottomAnchor,
                                                         constant: (reasonLabel.text ?? "").isEmpty ? 0 : 6)
        self.reasonTop = reasonTop
        NSLayoutConstraint.activate([
            reasonTop,
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            cancelButton.leadingAnchor.constraint(equalTo: topBar.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            cancelButton.topAnchor.constraint(equalTo: topBar.safeAreaLayoutGuide.topAnchor, constant: 6),
            cancelButton.heightAnchor.constraint(equalToConstant: 36),
            doneButton.trailingAnchor.constraint(equalTo: topBar.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            doneButton.centerYAnchor.constraint(equalTo: cancelButton.centerYAnchor),
            addressField.trailingAnchor.constraint(equalTo: doneButton.leadingAnchor, constant: -10),
            addressField.centerYAnchor.constraint(equalTo: cancelButton.centerYAnchor),
            addressField.heightAnchor.constraint(equalToConstant: 34),
            pageStripScroll.topAnchor.constraint(equalTo: cancelButton.bottomAnchor, constant: 6),
            pageStripScroll.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 14),
            pageStripScroll.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -14),
            switcherHeight,
            pageStrip.topAnchor.constraint(equalTo: pageStripScroll.contentLayoutGuide.topAnchor),
            pageStrip.bottomAnchor.constraint(equalTo: pageStripScroll.contentLayoutGuide.bottomAnchor),
            pageStrip.leadingAnchor.constraint(equalTo: pageStripScroll.contentLayoutGuide.leadingAnchor),
            pageStrip.trailingAnchor.constraint(equalTo: pageStripScroll.contentLayoutGuide.trailingAnchor),
            pageStrip.heightAnchor.constraint(equalTo: pageStripScroll.frameLayoutGuide.heightAnchor),
            pageStrip.widthAnchor.constraint(greaterThanOrEqualTo: pageStripScroll.frameLayoutGuide.widthAnchor),
            stripMinimumWidth,
            stripFillWidth,
            reasonLabel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 14),
            reasonLabel.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -14),
            progressView.topAnchor.constraint(equalTo: reasonLabel.bottomAnchor, constant: 6),
            progressView.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            progressView.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            progressView.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: bottomBar.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: bottomBar.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            backButton.widthAnchor.constraint(equalToConstant: 36),
            forwardButton.widthAnchor.constraint(equalToConstant: 36),
            reloadButton.widthAnchor.constraint(equalToConstant: 36)
        ])
        aiBorder.isUserInteractionEnabled = false
        aiBorder.layer.borderWidth = 3
        aiBorder.isHidden = true
        aiBorder.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(aiBorder)
        NSLayoutConstraint.activate([
            aiBorder.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            aiBorder.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            aiBorder.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            aiBorder.bottomAnchor.constraint(equalTo: bottomBar.topAnchor)
        ])
        // 强调色浅色、深色不一样：边框和图标是按当时的外观画的，外观换了重画。
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.rebuildSwitcher()
            self.updateAIBorder()
        }
        observeTitles()
        rebuildSwitcher()
        attachSelectedWebView()
        updateAIBorder()
    }

    deinit {
        progressObservation?.invalidate()
        urlObservation?.invalidate()
        titleObservations.forEach { $0.invalidate() }
    }

    // MARK: 几个网页之间切换

    /// 网页清单变了（模型开了新的、关了旧的、超上限回收）：重排切换条；选中的没了就换第一个；一个都没了就关掉界面。
    func pagesDidChange(_ pages: [PageItem]) {
        self.pages = pages
        guard !pages.isEmpty else { finish(handedBack: false); return }
        if !pages.contains(where: { $0.id == selectedPageID }) {
            selectedPageID = pages[0].id
            if isViewLoaded { attachSelectedWebView() }
        }
        if isViewLoaded { observeTitles(); rebuildSwitcher() }
    }

    /// AI 换了网页、回答结束（nil）：重画标签上的图标和网页四周那一圈。
    func setAIPage(_ id: Int?) {
        guard id != aiPageID else { return }
        aiPageID = id
        guard isViewLoaded else { return }
        rebuildSwitcher()
        updateAIBorder()
    }

    /// 要标出来的那个网页：只在小窗全屏（看着 AI 用）时有；接手、设置页打开时不标。
    private var markedPageID: Int? {
        if case .watch = mode { return aiPageID }
        return nil
    }

    private func updateAIBorder() {
        aiBorder.layer.borderColor = accent.resolvedColor(with: traitCollection).cgColor
        aiBorder.isHidden = markedPageID == nil || markedPageID != selectedPageID
        view.bringSubviewToFront(aiBorder)
    }

    /// 每个网页的标题变了就重排标签（一个对话最多 6 个，整排重建）。
    private func observeTitles() {
        titleObservations.forEach { $0.invalidate() }
        titleObservations = pages.map { page in
            page.webView.observe(\.title, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.rebuildSwitcher() }
            }
        }
    }

    /// 切到某个网页（模型停下等接手的那个、用户点网页条）。
    func select(pageID: Int) {
        guard pages.contains(where: { $0.id == pageID }), pageID != selectedPageID else { return }
        selectedPageID = pageID
        guard isViewLoaded else { return }
        attachSelectedWebView()
        rebuildSwitcher()
        updateAIBorder()
    }

    private func rebuildSwitcher() {
        pageStrip.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for page in pages {
            pageStrip.addArrangedSubview(PageTab(page: page, selected: page.id == selectedPageID,
                                                 markedAccent: page.id == markedPageID ? accent.resolvedColor(with: traitCollection) : nil,
                                                 onSelect: { [weak self] id in self?.select(pageID: id) },
                                                 onClose: { [weak self] id in self?.onClosePage?(id) }))
        }
        pageStripScroll.isHidden = pages.isEmpty
        switcherHeight?.constant = pages.isEmpty ? 0 : 32
        // 每格至少这么宽，放不下就能滑；滑到选中的那格。
        pageStripMinimumWidth?.constant = CGFloat(pages.count) * Self.minimumPageTabWidth
            + CGFloat(max(0, pages.count - 1)) * pageStrip.spacing
        if let index = pages.firstIndex(where: { $0.id == selectedPageID }),
           pageStrip.arrangedSubviews.indices.contains(index) {
            pageStripScroll.layoutIfNeeded()
            pageStripScroll.scrollRectToVisible(pageStrip.arrangedSubviews[index].frame, animated: false)
        }
    }

    /// 把选中的网页摆进界面（旧的拿掉），地址栏、前进后退跟着换。
    private func attachSelectedWebView() {
        for page in pages where page.webView.superview === view && page.id != selectedPageID {
            page.webView.removeFromSuperview()
        }
        NSLayoutConstraint.deactivate(webViewConstraints)
        webViewConstraints = []
        progressObservation?.invalidate()
        urlObservation?.invalidate()
        guard let webView = currentWebView else { return }
        webView.translatesAutoresizingMaskIntoConstraints = false
        if webView.superview !== view { view.addSubview(webView) }
        webViewConstraints = [
            webView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor)
        ]
        NSLayoutConstraint.activate(webViewConstraints)
        view.bringSubviewToFront(aiBorder)
        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
            MainActor.assumeIsolated {
                self?.progressView.progress = Float(webView.estimatedProgress)
                self?.progressView.isHidden = !webView.isLoading
            }
        }
        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.pageDidChange() }
        }
        pageDidChange()
    }

    /// 按模式摆按钮和说明：接手 = 取消 / 好了，交还；设置页 = 取消 / 完成；小窗全屏 = 只有"缩小"。
    private func applyMode() {
        switch mode {
        case let .handBack(reason):
            cancelButton.isHidden = false
            cancelButton.setTitle("取消", for: .normal)
            doneButton.setTitle("好了，交还", for: .normal)
            doneButton.setImage(nil, for: .normal)
            reasonLabel.text = "这一步要你来：\(reason)。做完点“好了，交还”，这期间 AI 不看也不动这个页面。"
        case .free:
            cancelButton.isHidden = false
            cancelButton.setTitle("取消", for: .normal)
            doneButton.setTitle("完成", for: .normal)
            doneButton.setImage(nil, for: .normal)
            reasonLabel.text = "在这里登录，所有对话共用；AI 拿不到你的密码。互联网和局域网分开登。"
        case .watch:
            cancelButton.isHidden = true
            doneButton.setTitle("缩小", for: .normal)
            doneButton.setImage(UIImage(systemName: "arrow.down.right.and.arrow.up.left"), for: .normal)
            // 第 84 条：原来写"AI 正在浏览"，晚上用户定标签上标 AI 的网页后"原来的就不用显示了"。
            reasonLabel.text = nil
        }
        // 没有说明时那一行不占地方。
        reasonTop?.constant = (reasonLabel.text ?? "").isEmpty ? 0 : 6
        doneButton.accessibilityLabel = doneButton.title(for: .normal)
        // 小窗全屏没有"取消"：地址栏从左边起，别给藏起来的按钮留空。
        addressLeading.isActive = false
        addressLeading = cancelButton.isHidden
            ? addressField.leadingAnchor.constraint(equalTo: topBar.safeAreaLayoutGuide.leadingAnchor, constant: 14)
            : addressField.leadingAnchor.constraint(equalTo: cancelButton.trailingAnchor, constant: 10)
        addressLeading.isActive = true
    }

    /// 小窗全屏看着时模型停下等接手：同一个界面换成接手模式（出现"好了，交还"）。
    func enterHandBack(reason: String) {
        mode = .handBack(reason: reason)
        guard isViewLoaded else { return }
        applyMode()
        rebuildSwitcher()
        updateAIBorder()
    }

    /// 地址栏、前进后退按钮跟着页面走（导航代理在加载开始/结束时也会叫）。
    func pageDidChange() {
        guard isViewLoaded, let webView = currentWebView else { return }
        if !addressField.isFirstResponder {
            let text = webView.url?.absoluteString ?? ""
            addressField.text = text == "about:blank" ? "" : text
        }
        backButton.isEnabled = webView.canGoBack
        forwardButton.isEnabled = webView.canGoForward
        progressView.isHidden = !webView.isLoading
    }

    /// 底部提示一句（下载被拦、地址不允许这类），几秒后消失。
    func showNotice(_ text: String) {
        noticeLabel.text = text
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.noticeLabel.text = ""
        }
    }

    // MARK: 按钮

    @objc private func cancelTapped() {
        finish(handedBack: false)
    }

    @objc private func doneTapped() {
        // 小窗全屏的"缩小"只是关掉界面，不算交还（没有在等的接手）。
        if case .watch = mode { finish(handedBack: false); return }
        finish(handedBack: true)
    }

    @objc private func goBack() { if let webView = currentWebView, webView.canGoBack { webView.goBack() } }
    @objc private func goForward() { if let webView = currentWebView, webView.canGoForward { webView.goForward() } }
    @objc private func reload() {
        guard let webView = currentWebView else { return }
        if webView.url == nil || webView.url?.absoluteString == "about:blank" { return }
        webView.reload()
    }

    private func finish(handedBack: Bool) {
        guard let callback = onFinish else { return }
        addressField.resignFirstResponder()
        currentWebView?.stopLoading()
        onFinish = nil
        callback(handedBack)
    }

    // MARK: 地址栏

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        openAddress(textField.text ?? "")
        return true
    }

    /// 用户输的网址：没写协议就补 https://；只开 http/https，一律不开的地址、带密钥的地址照样不开（和模型一样的规矩）；
    /// 另一个沙箱的地址不在这个网页里开，提示一句换到那边的网页。
    private func openAddress(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let webView = currentWebView, let current = pages.first(where: { $0.id == selectedPageID }) else { return }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text) else { showNotice("网址格式不对"); return }
        if let reason = WebBrowserPolicy.blockedReason(for: url, allowTestScheme: WebBrowserTool.allowTestScheme) {
            showNotice(reason)
            return
        }
        if let target = WebBrowserPolicy.sandbox(for: url), target.title != current.sandboxTitle {
            if let other = pages.first(where: { $0.sandboxTitle == target.title }) {
                select(pageID: other.id)
                showNotice("这个地址属于\(target.title)沙箱，已切到“\(other.title)”")
                other.webView.load(URLRequest(url: url, timeoutInterval: WebBrowserPolicy.loadTimeout))
            } else {
                showNotice("这个地址属于\(target.title)沙箱，这里是\(current.sandboxTitle)沙箱的网页，开不了；让 AI 用 open_web_page 开")
            }
            return
        }
        webView.load(URLRequest(url: url, timeoutInterval: WebBrowserPolicy.loadTimeout))
    }

    // MARK: 网页要问用户的（弹窗、认证、唤起别的 App）

    // 第 237 条第 7 条（11-19 用户定："应该单独放到外面 外面一个框""应该说请谨慎判断"）：网页弹的框原样（网页的字、按钮），
    // 上面单独一个 App 的提醒框写是哪个网站弹的。系统自带的弹框外面加不了东西，所以整块自己画（WebPageDialogController），样子照系统的。
    func showAlert(_ message: String, source: WebPageDialogSource, completion: @escaping @MainActor () -> Void) {
        presentPageDialog(WebPageDialogController(kind: .alert, message: message, defaultText: nil, source: source) { _ in completion() })
    }

    func showConfirm(_ message: String, source: WebPageDialogSource, completion: @escaping @MainActor (Bool) -> Void) {
        presentPageDialog(WebPageDialogController(kind: .confirm, message: message, defaultText: nil, source: source) { result in completion(result != nil) })
    }

    func showPrompt(_ prompt: String, defaultText: String?, source: WebPageDialogSource, completion: @escaping @MainActor (String?) -> Void) {
        presentPageDialog(WebPageDialogController(kind: .prompt, message: prompt, defaultText: defaultText, source: source, completion: completion))
    }

    /// 第 237 条（11-19 红队查出）：没弹出来（界面正在关、不在窗口里）就按"取消"回一次，WebKit 的回调一定要叫到，不然网页卡住。
    private func presentPageDialog(_ dialog: WebPageDialogController) {
        presentOnTop(dialog)
        if dialog.presentingViewController == nil { dialog.cancelWithoutShowing() }
    }

    /// HTTP 认证：用户自己填账号密码，直接交给系统，App 不记、模型拿不到。
    func askForCredentials(host: String, completion: @escaping @MainActor (URLCredential?) -> Void) {
        let alert = UIAlertController(title: "需要登录", message: "\(host) 要求输入账号和密码。只在这次连接里用，App 不保存。", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "账号"; $0.autocapitalizationType = .none }
        alert.addTextField { $0.placeholder = "密码"; $0.isSecureTextEntry = true }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completion(nil) })
        alert.addAction(UIAlertAction(title: "登录", style: .default) { [weak alert] _ in
            let user = alert?.textFields?[0].text ?? ""
            let password = alert?.textFields?[1].text ?? ""
            completion(URLCredential(user: user, password: password, persistence: .forSession))
        })
        presentOnTop(alert)
    }

    /// 网页想唤起别的 App：每次都问，没有"始终"。
    func askToOpenExternalApp(_ url: URL) {
        let shown = String(url.absoluteString.prefix(160))
        let alert = UIAlertController(title: "网页想打开别的 App", message: "要打开 \(shown) 吗？", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "不打开", style: .cancel))
        alert.addAction(UIAlertAction(title: "打开", style: .default) { [weak self] _ in
            UIApplication.shared.open(url, options: [:]) { opened in
                if !opened { self?.showNotice(DeviceWording.local("手机上没有能打开它的 App")) }
            }
        })
        presentOnTop(alert)
    }

    /// 网页要摄像头 / 麦克风（10-22 晚用户："摄像头和麦克风都放"）：只在用户自己操作时才会走到这里，每次都问，没有"始终"。
    func askMediaCapture(host: String, type: WKMediaCaptureType, completion: @escaping @MainActor (Bool) -> Void) {
        let what: String
        switch type {
        case .camera: what = "摄像头"
        case .microphone: what = "麦克风"
        default: what = "摄像头和麦克风"
        }
        let alert = UIAlertController(title: "网页想用\(what)", message: "\(host.isEmpty ? "这个网页" : host) 想用\(what)（比如拍照、视频验证）。点“好了，交还”或关掉这个界面时会关掉。",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "不允许", style: .cancel) { _ in completion(false) })
        alert.addAction(UIAlertAction(title: "允许", style: .default) { _ in completion(true) })
        presentOnTop(alert)
    }

    private func presentOnTop(_ alert: UIViewController) {
        var presenter: UIViewController = self
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        presenter.present(alert, animated: true)
    }
}

/// 网页条上的一格（第 84 条，照浏览器的标签页）：点名字切过去，点 × 关掉。选中的那格底色亮一些、字加粗。
/// AI 正在用的那格（`markedAccent` 不是 nil）名字前面一个"鼠标 + AI"图标，用这个颜色画。
@MainActor
private final class PageTab: UIView {
    init(page: WebBrowserTakeoverController.PageItem, selected: Bool, markedAccent: UIColor?,
         onSelect: @escaping (Int) -> Void, onClose: @escaping (Int) -> Void) {
        super.init(frame: .zero)
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        backgroundColor = selected ? .systemBackground : .clear

        let title = page.title
        let titleButton = UIButton(type: .system, primaryAction: UIAction { _ in onSelect(page.id) })
        titleButton.setTitle(title, for: .normal)
        titleButton.setTitleColor(selected ? .label : .secondaryLabel, for: .normal)
        titleButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline).withWeight(selected ? .semibold : .regular)
        titleButton.titleLabel?.lineBreakMode = .byTruncatingTail
        titleButton.contentHorizontalAlignment = .center
        if let markedAccent { titleButton.setImage(Self.aiBadge(markedAccent), for: .normal) }
        titleButton.accessibilityLabel = markedAccent == nil ? title : "\(title)，AI 正在操作"
        if selected { titleButton.accessibilityTraits.insert(.selected) }

        let closeButton = UIButton(type: .system, primaryAction: UIAction { _ in onClose(page.id) })
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)),
                             for: .normal)
        closeButton.tintColor = .secondaryLabel
        closeButton.accessibilityLabel = "关掉 \(title)"

        let row = UIStackView(arrangedSubviews: [titleButton, closeButton])
        row.axis = .horizontal
        row.alignment = .fill
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        closeButton.setContentHuggingPriority(.required, for: .horizontal)
        titleButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 30)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// "鼠标 + AI"图标（用户从几版示意图里选的"鼠标带 AI 小牌"，像多人协作时别人的光标）：左上一个实心鼠标，
    /// 右下挂一块写"AI"的小牌；右边留 4 点空当隔开名字。
    static func aiBadge(_ accent: UIColor) -> UIImage {
        let font = UIFont.systemFont(ofSize: 9, weight: .bold)
        let text = NSAttributedString(string: "AI", attributes: [.font: font, .foregroundColor: UIColor.white])
        let tag = CGSize(width: ceil(text.size().width) + 6, height: 12)
        let tagOrigin = CGPoint(x: 7, y: 9)
        let size = CGSize(width: tagOrigin.x + tag.width + 4, height: tagOrigin.y + tag.height)
        let cursor = UIImage(systemName: "cursorarrow", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))?
            .withTintColor(accent, renderingMode: .alwaysOriginal)
        return UIGraphicsImageRenderer(size: size).image { _ in
            cursor?.draw(at: .zero)
            accent.setFill()
            UIBezierPath(roundedRect: CGRect(origin: tagOrigin, size: tag), cornerRadius: 3.5).fill()
            let textSize = text.size()
            text.draw(at: CGPoint(x: tagOrigin.x + (tag.width - textSize.width) / 2, y: tagOrigin.y + (tag.height - textSize.height) / 2))
        }.withRenderingMode(.alwaysOriginal)
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}

/// 第 237 条第 7 条：接手时网页弹的框。上面一个 App 的提醒框（"下面的弹框是网页 X 弹的，不是 App 的。请谨慎判断。"），
/// 下面是网页的弹框原样：网页的字、要输入时的输入框、按钮（提示框"好"，确认框和输入框"取消 / 确定"）。样子照系统弹框，不另外设计。
/// 结果：提示框和确认框按"确定 / 好"给空串、"取消"给 nil；输入框给输入的字或 nil。关掉界面没点按钮按"取消"算，WebKit 的回调一定会被叫一次。
@MainActor
final class WebPageDialogController: UIViewController {
    enum Kind { case alert, confirm, prompt }

    private let kind: Kind
    private let message: String
    private let defaultText: String?
    private let source: WebPageDialogSource
    private var completion: (@MainActor (String?) -> Void)?
    private let textField = UITextField()

    init(kind: Kind, message: String, defaultText: String?, source: WebPageDialogSource, completion: @escaping @MainActor (String?) -> Void) {
        self.kind = kind
        // 第 237 条（11-19 红队查出）：网页给的字太长（几千万个字）会把界面卡死，只显示前面一段。
        self.message = message.count > Self.maxMessageLength ? String(message.prefix(Self.maxMessageLength)) + "……" : message
        self.defaultText = defaultText.map { String($0.prefix(Self.maxMessageLength)) }
        self.source = source
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.4)

        let stack = UIStackView(arrangedSubviews: [makeBanner(), makeDialog()])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            // 平时居中；键盘出来（输入框那种）时整块往上让开键盘。
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor).withPriority(.defaultHigh - 1),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
            stack.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stack.widthAnchor.constraint(equalToConstant: 290)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 弹不出来时已经按"取消"回掉了（cancelWithoutShowing）；万一系统稍后又把它显示出来，一出来就自己关掉。
        if completion == nil {
            if !isBeingDismissed { dismiss(animated: false) }
            return
        }
        if kind == .prompt { textField.becomeFirstResponder() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        finish(nil)
    }

    /// App 的提醒框：单独一块，在网页弹框上面。
    private func makeBanner() -> UIView {
        let icon = UIImageView(image: UIImage(systemName: "exclamationmark.triangle.fill"))
        icon.tintColor = .systemOrange
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        let title = UILabel()
        title.text = source.bannerTitle
        title.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        let detail = UILabel()
        detail.text = WebPageDialogSource.bannerDetail
        detail.font = .preferredFont(forTextStyle: .subheadline)
        detail.adjustsFontForContentSizeCategory = true
        detail.numberOfLines = 0
        let texts = UIStackView(arrangedSubviews: [title, detail])
        texts.axis = .vertical
        texts.spacing = 2
        let row = UIStackView(arrangedSubviews: [icon, texts])
        row.alignment = .top
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        let banner = UIView()
        banner.backgroundColor = .secondarySystemBackground
        banner.layer.cornerRadius = 12
        banner.layer.cornerCurve = .continuous
        banner.layer.borderWidth = 1
        banner.layer.borderColor = UIColor.systemOrange.cgColor
        banner.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: banner.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -12)
        ])
        banner.isAccessibilityElement = true
        banner.accessibilityLabel = source.bannerTitle + WebPageDialogSource.bannerDetail
        return banner
    }

    /// 网页的弹框：照系统弹框的样子，字是网页写的。
    private func makeDialog() -> UIView {
        let label = UILabel()
        label.text = message
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(label)
        let fitHeight = scroll.heightAnchor.constraint(equalTo: label.heightAnchor)
        fitHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            label.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            label.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            fitHeight,
            scroll.heightAnchor.constraint(lessThanOrEqualToConstant: 260)
        ])
        let body = UIStackView(arrangedSubviews: [scroll])
        body.axis = .vertical
        body.spacing = 12
        body.isLayoutMarginsRelativeArrangement = true
        body.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 18, leading: 16, bottom: 16, trailing: 16)
        if kind == .prompt {
            textField.text = defaultText
            textField.borderStyle = .roundedRect
            textField.autocapitalizationType = .none
            textField.autocorrectionType = .no
            textField.returnKeyType = .done
            textField.addAction(UIAction { [weak self] _ in self?.finish(self?.textField.text ?? "") }, for: .editingDidEndOnExit)
            textField.accessibilityLabel = "网页要你输入的内容"
            body.addArrangedSubview(textField)
        }

        let buttons = UIStackView()
        buttons.axis = .horizontal
        buttons.distribution = .fillEqually
        if kind == .alert {
            buttons.addArrangedSubview(makeButton("好", bold: true) { [weak self] in self?.finish("") })
        } else {
            buttons.addArrangedSubview(makeButton("取消", bold: false) { [weak self] in self?.finish(nil) })
            buttons.addArrangedSubview(makeButton("确定", bold: true) { [weak self] in
                guard let self else { return }
                self.finish(self.kind == .prompt ? (self.textField.text ?? "") : "")
            })
        }
        let topLine = UIView()
        topLine.backgroundColor = .separator
        topLine.heightAnchor.constraint(equalToConstant: hairline).isActive = true

        let card = UIStackView(arrangedSubviews: [body, topLine, buttons])
        card.axis = .vertical
        card.backgroundColor = .systemBackground
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        if kind != .alert, buttons.arrangedSubviews.count == 2 {
            let divider = UIView()
            divider.backgroundColor = .separator
            divider.translatesAutoresizingMaskIntoConstraints = false
            buttons.addSubview(divider)
            NSLayoutConstraint.activate([
                divider.widthAnchor.constraint(equalToConstant: hairline),
                divider.topAnchor.constraint(equalTo: buttons.topAnchor),
                divider.bottomAnchor.constraint(equalTo: buttons.bottomAnchor),
                divider.centerXAnchor.constraint(equalTo: buttons.centerXAnchor)
            ])
        }
        return card
    }

    private var hairline: CGFloat { 1 / max(view.traitCollection.displayScale, 1) }

    private func makeButton(_ title: String, bold: Bool, action: @escaping @MainActor () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var updated = attributes
            updated.font = UIFont.preferredFont(forTextStyle: .body).withWeight(bold ? .semibold : .regular)
            return updated
        }
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    static let maxMessageLength = 2_000

    /// 弹不出来时由上面按"取消"回掉。
    func cancelWithoutShowing() { finish(nil) }

    /// 只回一次：点了按钮、按了键盘上的完成，或者界面被关掉。
    private func finish(_ result: String?) {
        if let completion {
            self.completion = nil
            completion(result)
        }
        if presentingViewController != nil, !isBeingDismissed { dismiss(animated: true) }
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: UILayoutPriority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}

