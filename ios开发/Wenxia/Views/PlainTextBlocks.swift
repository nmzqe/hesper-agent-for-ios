import SwiftUI
import Combine
@preconcurrency import UIKit
import CoreText

// 第 207 条第 2 步（2026-11-16）：从 MessageBubble.swift 原样搬来——纯文本分块和思考区：思考的字按段冻成一块块、
// 只画屏幕附近的、量高度、离屏幕远的扔掉画好的图。只去掉了别处要用的几处 private，代码一个字没改。

/// 思考区“只交新增”的输入（2026-10-01，用户点名照 Codex 做：由输入告诉下游哪些是新的）。
///
/// 上游 `StreamingReasoningPlainText.publish` 本来就知道这一口是“接在后面”还是“整段换掉”。
/// 旧写法把新增的一截拼回全文再交给 `LargePlainTextKitView`，可见视图和测高缓存只好拿全文
/// 与上一次逐字比较，自己再找一遍新增部分（模拟器 4 万字：可见视图约 1.6ms/口，缓存约 0.3ms/口）。
/// 契约做进类型：`append` 只追加，`replace` 必抬 `generation`。同一 `id`、同一 `generation`
/// 下字节数更大，就一定是旧内容加了一截；下游只按字节偏移取新增后缀，不再比较全文。
///
/// 全文只由本对象持有。下游只记 `(id, generation, utf8Count)`，**不保存这份字符串**：
/// 谁多留一份引用，下一次 `append` 就会因为缓冲区不再唯一而把全文整份复制一遍。
@MainActor
final class PlainTextFeed: ObservableObject {
    private static var nextID: UInt64 = 0
    /// 进程内唯一，不用 `ObjectIdentifier`：对象释放后地址可能被新对象复用，会冒充“同一份输入”。
    let id: UInt64
    private(set) var text = ""
    private(set) var generation: UInt64 = 0
    private(set) var revision: UInt64 = 0
    private(set) var utf16Count = 0

    init() {
        Self.nextID &+= 1
        id = Self.nextID
    }

    var utf8Count: Int { text.utf8.count }

    func append(_ delta: String) {
        guard !delta.isEmpty else { return }
        text += delta
        utf16Count += delta.utf16.count
        revision &+= 1
    }

    func replace(with value: String) {
        // 内容逐字节相同不算换代，与旧写法 `displayedText = delta` 在内容未变时不触发更新一致。
        // 整段替换本身就很少见，这里比较一次全文不在每口的路径上。
        guard value.utf8.count != text.utf8.count || !value.utf8.elementsEqual(text.utf8) else { return }
        text = value
        utf16Count = value.utf16.count
        generation &+= 1
        revision &+= 1
    }
}

/// 思考区按段封存（2026-10-01，用户定：把思考看成“正文加底色”，与正文一样一段一段处理）。
///
/// 10-01 实验确认：单个不内滚的文字框装多少字就有多高，系统把整个框都当可视区，框每长高一次
/// 就把框里全部文字重排、重画（模拟器 4 万字约 190ms/口）。这里与正文同理：正在写的一段放在
/// `tail`；`tail` 达到 `minimumBlockUTF8` 后遇到换行，就把换行之前的部分封存成一个只读块，之后
/// 不再排版、不再测量，`tail` 只留换行之后的部分。系统每口只排当前这一段。
///
/// - 仍是纯文本，不解析 Markdown/公式/高亮；块间不加间距，分界处去掉的那个换行由“下一块另起一行”
///   体现，屏幕上与整段连排一样。只在一串换行的第一个处切，且不切 `\r\n`，所以块尾不会是换行。
/// - 长按选字与正文一样按块进行（用户 10-01 接受）。没有换行的超长段不切（“内置换行”用户说先不做）。
/// - 全文 = `committed + tail.text`，`committed` 是已封存各块各自加上被去掉的换行；只在整段替换时
///   用来核对前缀，不在每口的路径上。
@MainActor
final class PlainTextBlocks: ObservableObject {
    struct Block: Identifiable {
        let id: Int
        let feed: PlainTextFeed
    }

    /// 一块至少这么多 UTF-8 字节才在换行处封存。第 119 条（2026-11-10 用户："只保留8个12行"、"先算8块
    /// 然后后面的一块一块算"）从 1,800 改成 780：中文约 260 字，手机上 callout 字号约 12 行（按字数近似，
    /// 行数要排完才知道；英文约 17 行）。块小了，显示时只建屏幕附近的块（`ReasoningBlocksContainer`）才省得下来。
    /// 没有换行的超长段照旧不切，一段一块。
    static let minimumBlockUTF8 = 780
    private(set) var frozen: [Block] = []
    let tail = PlainTextFeed()
    private(set) var revision: UInt64 = 0
    private(set) var committed = ""
    private var nextBlockID = 0

    /// 只给回归与探针核对用；拼接全文是 O(n)。
    var fullText: String { committed + tail.text }

    func append(_ delta: String) {
        guard !delta.isEmpty else { return }
        let scanStart = tail.utf8Count
        tail.append(delta)
        splitTail(scanningFrom: scanStart)
        revision &+= 1
    }

    func replace(with value: String) {
        let committedCount = committed.utf8.count
        let tailRevision = tail.revision
        if committedCount > 0, value.utf8.count >= committedCount,
           LargePlainTextKitView.Coordinator.hasUTF8Prefix(value, committed) {
            // 已封存的部分没变：只换正在写的这一段。
            tail.replace(with: String(decoding: value.utf8.dropFirst(committedCount), as: UTF8.self))
            guard tail.revision != tailRevision else { return }
        } else if committedCount == 0 {
            tail.replace(with: value)
            guard tail.revision != tailRevision else { return }
        } else {
            frozen.removeAll()
            committed = ""
            tail.replace(with: value)
        }
        splitTail(scanningFrom: 0)
        revision &+= 1
    }

    /// 只扫 `start` 之后新到的字节（追加时就是这一口的几十个字节）；可切点之前的字节不会因追加而
    /// 改变，所以与从头扫的结果相同。一次扫完再整体搬走，整段替换时也只扫一遍。
    private func splitTail(scanningFrom start: Int) {
        let source = tail.text
        let minimum = Self.minimumBlockUTF8
        var pieces: [String] = []
        var rest: String?
        let scan: (UnsafeBufferPointer<UInt8>) -> Void = { bytes in
            var blockStart = 0
            var index = max(start, 1)
            while index < bytes.count {
                if bytes[index] == 0x0A, index - blockStart >= minimum,
                   bytes[index - 1] != 0x0A, bytes[index - 1] != 0x0D {
                    pieces.append(String(decoding: UnsafeBufferPointer(rebasing: bytes[blockStart..<index]), as: UTF8.self))
                    blockStart = index + 1
                }
                index += 1
            }
            if !pieces.isEmpty {
                rest = String(decoding: UnsafeBufferPointer(rebasing: bytes[blockStart...]), as: UTF8.self)
            }
        }
        if source.utf8.withContiguousStorageIfAvailable(scan) == nil {
            Array(source.utf8).withUnsafeBufferPointer(scan)
        }
        guard let rest else { return }
        for piece in pieces {
            let feed = PlainTextFeed()
            feed.replace(with: piece)
            frozen.append(Block(id: nextBlockID, feed: feed))
            nextBlockID += 1
            committed += piece
            committed += "\n"
        }
        tail.replace(with: rest)
    }
}

/// 思考区的显示：已封存的块交给 `ReasoningBlocksContainer`（只建屏幕附近的、其余是记住高度的空位），
/// 正在写的一段一个文字框（新字淡入）。块间间距为 0，与整段连排一样。`revision` 不参与绘制，只让 SwiftUI 在内容变化时重算。
struct PlainTextBlocksView: View {
    let blocks: PlainTextBlocks
    let revision: UInt64
    let font: UIFont
    let color: UIColor
    let animatesAppend: Bool
    var sessionID: UUID? = nil
    var heightRevision: UInt64 = 0
    var onHeightsChanged: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !blocks.frozen.isEmpty {
                ReasoningFrozenBlocksView(blocks: blocks.frozen, lastBlockID: blocks.frozen.last?.id ?? -1,
                    font: font, color: color, sessionID: sessionID,
                    heightRevision: heightRevision, onHeightsChanged: onHeightsChanged)
            }
            LargePlainTextKitView(text: "", font: font, color: color,
                maximumHeight: .greatestFiniteMagnitude, isScrollEnabled: false,
                showsVerticalScrollIndicator: false, animatesAppendedText: animatesAppend,
                feed: blocks.tail, feedRevision: blocks.tail.revision)
        }
    }
}

// MARK: - 第 119 条：写好的思考块只建屏幕附近的

/// 第 119 条（2026-11-10 用户："思考内容单独搞一个吧 毕竟思考不渲染 纯文本 这样 1.最近的三个对话 2.公用100mb
/// 3.当前的保留的最多 可以挤占别的对话的 4.我觉得光渲染两屏 剩下的都是框框"；"8块得了 然后后面的一块一块算"）。
///
/// 原来每个写好的块一个 SwiftUI 文字框，收起时整个拆掉，再展开时一帧里把每块都重新建、重新量（真机卡顿报告 0.28 秒）。现在：
/// - 屏幕上下各半屏（共约两屏）的块建系统文字框显示真字；离屏幕上下各一屏以外的拆掉，只留记住的高度（空位）。
/// - 每块高度量一次就记住（`ReasoningBlockHeights`，按块的原文、字体、宽度记）：收起再展开、滑走再回来都不重量。
/// - 一段没量过的长思考第一次展开：先量离屏幕最近的 8 块（`firstMeasureCount`），其余先按字数估高度，之后每帧量一块
///   （`CADisplayLink`），由近到远；高度变化攒 0.1 秒交一次。估的块在屏幕外，量准时变的是屏幕外面。
/// - 要显示的块还没量准就当场量，不拿估的高度显示；流式中新封存的块当场量（和以前一样，每块量一次）。
/// - 最近 3 个对话（列表本来就只留 3 层，`ConversationLayers.keptLimit`）的思考块共用 100MB（`ReasoningDrawBudget`）：
///   超了先拆别的对话的，再拆正在看的对话里离屏幕最远的；正在看的对话屏幕上的不拆。
/// 正在写的那一段不归这里管（`PlainTextBlocksView` 里另一个文字框，新字照旧淡入）。
private struct ReasoningFrozenBlocksView: UIViewRepresentable {
    let blocks: [PlainTextBlocks.Block]
    /// 只用来让 SwiftUI 看出块变了；比对在 `ReasoningBlocksContainer.sync` 里，O(1)。
    let lastBlockID: Int
    let font: UIFont
    let color: UIColor
    let sessionID: UUID?
    /// 后来量准、高度变了时加一（`onHeightsChanged`），让 SwiftUI 重新问高度。
    let heightRevision: UInt64
    let onHeightsChanged: () -> Void

    func makeUIView(context: Context) -> ReasoningBlocksContainer { ReasoningBlocksContainer(frame: .zero) }

    func updateUIView(_ container: ReasoningBlocksContainer, context: Context) {
        container.onHeightsChanged = onHeightsChanged
        let changed = container.sync(
            blocks: blocks, font: font, color: color.resolvedColor(with: container.traitCollection),
            sessionID: sessionID, viewport: context.environment.preparedRowViewport)
        if changed { container.invalidateIntrinsicContentSize() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView container: ReasoningBlocksContainer, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: container.height(for: width))
    }
}

/// 量过的思考块高度，全 App 一份。键是块的原文本身（技术原则第 9 条：不能拿长度当键）、字体、宽度（取整到 1pt）。
/// 最多记 4,096 块，满了先扔最早记的。只在内存里，重开 App 后第一次展开再量（先量 8 块、其余一块一块量）。
@MainActor
private enum ReasoningBlockHeights {
    struct Key: Hashable {
        let text: String
        let fontName: String
        let fontSize: CGFloat
        let width: Int
    }

    static let limit = 4_096
    private static var values: [Key: CGFloat] = [:]
    private static var order: [Key] = []
    private static var head = 0

    static func key(_ text: String, font: UIFont, width: CGFloat) -> Key {
        Key(text: text, fontName: font.fontName, fontSize: font.pointSize, width: Int(width.rounded()))
    }

    static func height(_ key: Key) -> CGFloat? { values[key] }

    static func insert(_ height: CGFloat, for key: Key) {
        guard height.isFinite, height > 0 else { return }
        if values.updateValue(height, forKey: key) == nil { order.append(key) }
        while values.count > limit, head < order.count {
            values.removeValue(forKey: order[head])
            head += 1
        }
        if head >= limit {
            order.removeFirst(head)
            head = 0
        }
    }
}

/// 量思考块：和 `LargePlainTextKitView.Coordinator.MeasureMirror` 一样的离屏文字框（不进窗口、容器宽度钉死、高度不限），
/// 量出来的和以前每块自己量的一样。一次整块载入（块封存后不再变）。
@MainActor
private enum ReasoningBlockMeasurer {
    private static var mirror: UITextView?
    private static var mirrorWidth: CGFloat = 0

    static func measure(_ text: String, font: UIFont, color: UIColor, width: CGFloat) -> CGFloat? {
        guard width.isFinite, width > 0 else { return nil }
        let view: UITextView
        if let mirror, mirrorWidth == width {
            view = mirror
        } else {
            view = UITextView(frame: .zero, textContainer: nil)
            view.isEditable = false
            view.isSelectable = false
            view.isScrollEnabled = false
            view.backgroundColor = .clear
            view.contentInset = .zero
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            view.textContainer.lineBreakMode = .byCharWrapping
            view.textContainer.widthTracksTextView = false
            view.textContainer.heightTracksTextView = false
            view.textContainer.size = CGSize(width: width, height: .greatestFiniteMagnitude)
            mirror = view
            mirrorWidth = width
        }
        view.font = font
        view.textColor = color
        view.attributedText = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let size = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        guard size.height.isFinite, size.height > 0 else { return nil }
        return size.height
    }

    /// 没量过的块先按字数估：汉字等全角按一个字号宽，其余按 0.55 个；每个换行另起一行。只用在屏幕外的块上。
    static func estimate(_ text: String, font: UIFont, width: CGFloat) -> CGFloat {
        guard width > 0 else { return font.lineHeight }
        let em = font.pointSize
        var lines = 0
        var lineWidth: CGFloat = 0
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                lines += max(1, Int((lineWidth / width).rounded(.up)))
                lineWidth = 0
            } else {
                lineWidth += scalar.value < 0x2E80 ? em * 0.55 : em
            }
        }
        lines += max(1, Int((lineWidth / width).rounded(.up)))
        return (CGFloat(lines) * font.lineHeight).rounded(.up)
    }
}

/// 写好的思考块共用的内存额度（第 119 条，用户："公用100mb""当前的保留的最多 可以挤占别的对话的"）。
/// 按建着的块估算图的大小（块高 × 宽 × 倍数² × 4，和第 43 条正文同一个算法）。超了先拆别的对话的块（离屏幕远的先拆），
/// 再拆正在看的对话里离屏幕最远的；正在看的对话屏幕上的不拆。内存警告：别的对话的全拆，正在看的只留屏幕上的。
@MainActor
enum ReasoningDrawBudget {
    static let limitBytes = 100 * 1_048_576
    private static let containers = NSHashTable<ReasoningBlocksContainer>.weakObjects()
    private static var warningObserver: NSObjectProtocol?

    fileprivate static func add(_ container: ReasoningBlocksContainer) {
        containers.add(container)
        guard warningObserver == nil else { return }
        warningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                for container in containers.allObjects {
                    container.dropBlocks(keepVisible: MarkdownDrawBudget.isCurrent(container.sessionID))
                }
            }
        }
    }

    /// 这个对话又显示出来了：它藏在后面时没建新块，按现在的屏幕位置补上。
    static func noteShown(_ id: UUID) {
        for container in containers.allObjects where container.sessionID == id { container.refresh() }
    }

    static func enforce() {
        var total = 0
        var candidates: [(container: ReasoningBlocksContainer, index: Int, current: Bool, distance: CGFloat, bytes: Int)] = []
        for container in containers.allObjects {
            let current = MarkdownDrawBudget.isCurrent(container.sessionID)
            for block in container.drawnBlocks {
                total += block.bytes
                if !(current && block.visible) {
                    candidates.append((container, block.index, current, block.distance, block.bytes))
                }
            }
        }
        guard total > limitBytes else { return }
        candidates.sort { $0.current != $1.current ? !$0.current : $0.distance > $1.distance }
        for item in candidates {
            guard total > limitBytes else { break }
            item.container.dropBlock(item.index)
            total -= item.bytes
        }
        #if DEBUG
        ReasoningMeasureLog.record("思考块超过 100MB，拆到 \(total / 1_048_576)MB")
        #endif
    }
}

#if DEBUG
/// 开发版：思考块量了多久，记进 Documents/reasoning-measure-log.txt（最多 200 行），真机试完从手机读回来看
/// （用户 11-10："8块得了"——一帧量 8 块要是超过一帧的时间，就退成先量看得见的几块）。发布版没有。
@MainActor
private enum ReasoningMeasureLog {
    private static var lines: [String] = []

    static func record(_ text: String) {
        guard !AppEdition.isRelease else { return }
        lines.append("\(Date().formatted(date: .omitted, time: .standard)) \(text)")
        if lines.count > 200 { lines.removeFirst(lines.count - 200) }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("reasoning-measure-log.txt")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
#endif

/// 一帧量一块用的计时器转接：计时器强引用目标，这里只弱引用容器，容器没了就停。
@MainActor
private final class ReasoningDisplayLinkProxy: NSObject {
    weak var owner: ReasoningBlocksContainer?

    init(owner: ReasoningBlocksContainer) { self.owner = owner }

    @objc func tick(_ link: CADisplayLink) {
        guard let owner else { link.invalidate(); return }
        owner.measureNextPending()
    }
}

/// 一个思考框里写好的块，见 `ReasoningFrozenBlocksView`。坐标都是本视图里的（第 0 块顶在 0）。
@MainActor
private final class ReasoningBlocksContainer: UIView, PreparedRowViewportObserver {
    /// 用户 11-10："8块得了 然后后面的一块一块算"。
    static let firstMeasureCount = 8
    /// 后台慢慢量时，高度变化攒多久交一次。
    static let commitInterval: CFTimeInterval = 0.1

    private struct Entry {
        let id: Int
        let text: String
        var height: CGFloat
        var measured: Bool
    }

    private var entries: [Entry] = []
    private var tops: [CGFloat] = []
    private var total: CGFloat = 0
    /// 现在的高度是按哪个宽度算的；0 = 还没算（下一次问高度时整份重算）。
    private var laidWidth: CGFloat = 0
    private var font = UIFont.preferredFont(forTextStyle: .callout)
    private var color = UIColor.secondaryLabel
    private(set) var sessionID: UUID?
    private weak var viewport: PreparedRowViewport?
    /// 建着的块：第几块 → 文字框。
    private var views: [Int: UITextView] = [:]
    /// 还没量准的块，按离屏幕的远近排好；`pendingCursor` 之前的都处理过了。
    private var pending: [Int] = []
    private var pendingCursor = 0
    private var displayLink: CADisplayLink?
    private var heightsDirty = false
    private var lastCommit: CFTimeInterval = 0
    private var commitScheduled = false
    var onHeightsChanged: (() -> Void)?
    #if DEBUG
    private var progressiveStart: CFTimeInterval = 0
    private var progressiveCount = 0
    private var progressiveMS: Double = 0
    #endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        accessibilityIdentifier = "reasoning-blocks"
        ReasoningDrawBudget.add(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: 内容

    /// 对上 SwiftUI 交来的块。后面多了几块（流式中封存）就接上、当场量；不是这样就整份重来，下一次问高度时重算。
    /// 返回总高度有没有可能变。比对只看头尾两块的身份，O(1)。
    func sync(blocks: [PlainTextBlocks.Block], font: UIFont, color: UIColor, sessionID: UUID?,
              viewport: PreparedRowViewport?) -> Bool {
        self.sessionID = sessionID
        if viewport !== self.viewport {
            self.viewport?.remove(self)
            self.viewport = viewport
            viewport?.observe(self)
        }
        var changed = false
        if font.pointSize != self.font.pointSize || font.fontName != self.font.fontName {
            self.font = font
            resetLayout()
            changed = true
        }
        if !color.isEqual(self.color) {
            self.color = color
            for (index, view) in views { view.attributedText = attributed(entries[index].text) }
        }
        let known = entries.count
        let appends = blocks.count >= known
            && (known == 0 || (blocks[0].id == entries[0].id && blocks[known - 1].id == entries[known - 1].id))
        guard appends else {
            entries = blocks.map { Entry(id: $0.id, text: $0.feed.text, height: 0, measured: false) }
            resetLayout()
            return true
        }
        guard blocks.count > known else { return changed }
        for block in blocks[known...] {
            entries.append(Entry(id: block.id, text: block.feed.text, height: 0, measured: false))
        }
        if known == 0 || laidWidth == 0 {
            // 头一回拿到块（展开、重建）：下一次问高度时整份算（先量 8 块、其余估）。
            resetLayout()
        } else {
            // 流式中新封存的块：在最底下，挨着正在写的那段，当场量准，不让正在出字的地方跳。
            for index in known..<entries.count { measure(index) }
            recomputeTops(from: known)
            setNeedsLayout()
        }
        return true
    }

    /// SwiftUI 问高度。宽度差 2pt 以内当同一个（布局时会在几个相近宽度间来回问）；换了宽度整份重算。
    func height(for width: CGFloat) -> CGFloat {
        if laidWidth > 0, abs(width - laidWidth) <= 2 { return total }
        plan(width: width)
        return total
    }

    private func resetLayout() {
        laidWidth = 0
        removeAllViews()
        pending = []
        pendingCursor = 0
        stopDisplayLink()
        setNeedsLayout()
    }

    /// 整份算一遍：记住的直接用；离屏幕最近的 8 块当场量；其余估，交给计时器一帧一块地量。
    private func plan(width: CGFloat) {
        removeAllViews()
        laidWidth = width
        #if DEBUG
        let started = CACurrentMediaTime()
        var cached = 0
        #endif
        for index in entries.indices {
            if let height = ReasoningBlockHeights.height(ReasoningBlockHeights.key(entries[index].text, font: font, width: width)) {
                entries[index].height = height
                entries[index].measured = true
                #if DEBUG
                cached += 1
                #endif
            } else {
                entries[index].height = ReasoningBlockMeasurer.estimate(entries[index].text, font: font, width: width)
                entries[index].measured = false
            }
        }
        recomputeTops(from: 0)
        // 展开时屏幕上是思考的开头（标题行钉住不动）；还没摆好位置（不在窗口里、框还是零）就按开头算。
        let focus = bounds.width > 0 ? (visibleRect?.midY ?? 0) : 0
        let order = entries.indices.sorted {
            abs(tops[$0] + entries[$0].height / 2 - focus) < abs(tops[$1] + entries[$1].height / 2 - focus)
        }
        #if DEBUG
        let measureStarted = CACurrentMediaTime()
        var measuredNow = 0
        #endif
        for index in order.prefix(Self.firstMeasureCount) where !entries[index].measured {
            measure(index)
            #if DEBUG
            measuredNow += 1
            #endif
        }
        recomputeTops(from: 0)
        pending = order.filter { !entries[$0].measured }
        pendingCursor = 0
        #if DEBUG
        let now = CACurrentMediaTime()
        ReasoningMeasureLog.record("展开思考：共 \(entries.count) 块，记住的 \(cached) 块，当场量 \(measuredNow) 块 "
            + "\(String(format: "%.1f", (now - measureStarted) * 1000))ms，整份 \(String(format: "%.1f", (now - started) * 1000))ms，"
            + "估的 \(pending.count) 块，宽 \(Int(width))")
        progressiveStart = now
        progressiveCount = 0
        progressiveMS = 0
        #endif
        if !pending.isEmpty { startDisplayLink() }
        setNeedsLayout()
    }

    private func measure(_ index: Int) {
        let text = entries[index].text
        let key = ReasoningBlockHeights.key(text, font: font, width: laidWidth)
        if let height = ReasoningBlockHeights.height(key) {
            entries[index].height = height
        } else if let height = ReasoningBlockMeasurer.measure(text, font: font, color: color, width: laidWidth) {
            ReasoningBlockHeights.insert(height, for: key)
            entries[index].height = height
        }
        // 量不出来（宽度不对）就把估的当最终的，不反复量。
        entries[index].measured = true
    }

    private func recomputeTops(from start: Int) {
        var first = start
        if tops.count != entries.count {
            tops = Array(repeating: 0, count: entries.count)
            first = 0
        }
        guard first < entries.count else {
            total = entries.isEmpty ? 0 : tops[entries.count - 1] + entries[entries.count - 1].height
            return
        }
        var y: CGFloat = first == 0 ? 0 : tops[first - 1] + entries[first - 1].height
        for index in first..<entries.count {
            tops[index] = y
            y += entries[index].height
        }
        total = y
    }

    // MARK: 计时器：一帧量一块

    private func startDisplayLink() {
        guard displayLink == nil, pendingCursor < pending.count else { return }
        let link = CADisplayLink(target: ReasoningDisplayLinkProxy(owner: self),
                                 selector: #selector(ReasoningDisplayLinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    /// 计时器每帧调一次：量下一块还没量准的（由近到远），攒够 0.1 秒交一次高度；量完了停。
    /// 不在窗口里、或不是正在看的对话就先停，回来时（`refresh`）接着量。
    func measureNextPending() {
        guard window != nil, laidWidth > 0, MarkdownDrawBudget.isCurrent(sessionID) else {
            stopDisplayLink()
            return
        }
        while pendingCursor < pending.count, entries.indices.contains(pending[pendingCursor]),
              entries[pending[pendingCursor]].measured {
            pendingCursor += 1
        }
        if pendingCursor < pending.count, entries.indices.contains(pending[pendingCursor]) {
            let index = pending[pendingCursor]
            pendingCursor += 1
            let before = entries[index].height
            #if DEBUG
            let started = CACurrentMediaTime()
            #endif
            measure(index)
            #if DEBUG
            progressiveMS += (CACurrentMediaTime() - started) * 1000
            progressiveCount += 1
            #endif
            if entries[index].height != before {
                recomputeTops(from: index)
                layoutBlockViews()
                heightsDirty = true
            }
        } else {
            pendingCursor = pending.count
        }
        let finished = pendingCursor >= pending.count
        let now = CACurrentMediaTime()
        if heightsDirty, finished || now - lastCommit >= Self.commitInterval { commitHeights() }
        if finished {
            stopDisplayLink()
            pending = []
            pendingCursor = 0
            #if DEBUG
            if progressiveCount > 0 {
                ReasoningMeasureLog.record("一块一块量完 \(progressiveCount) 块，平均 "
                    + "\(String(format: "%.2f", progressiveMS / Double(progressiveCount)))ms/块，"
                    + "用时 \(String(format: "%.2f", now - progressiveStart))s")
            }
            #endif
        }
    }

    /// 把变了的高度交给 SwiftUI。不在计时器里时（布局当中）放到下一轮再交，免得在 SwiftUI 更新当中改它的状态。
    private func commitHeights() {
        heightsDirty = false
        lastCommit = CACurrentMediaTime()
        invalidateIntrinsicContentSize()
        onHeightsChanged?()
    }

    private func scheduleCommit() {
        heightsDirty = true
        guard !commitScheduled else { return }
        commitScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.commitScheduled = false
            if self.heightsDirty { self.commitHeights() }
        }
    }

    // MARK: 建块、拆块

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        if laidWidth == 0 || abs(bounds.width - laidWidth) > 2 {
            plan(width: bounds.width)
            scheduleCommit()
        }
        refresh()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopDisplayLink() } else { refresh() }
    }

    func preparedRowViewportDidChange(_ viewport: PreparedRowViewport) { refresh() }

    /// 本视图里屏幕看得见的范围。不在窗口里没有；不在聊天列表里（没有视口）就当整个都看得见。
    private var visibleRect: CGRect? {
        guard window != nil else { return nil }
        guard let scroll = viewport?.scrollView else { return CGRect(x: 0, y: 0, width: max(laidWidth, 1), height: max(total, 1)) }
        return convert(scroll.bounds, from: scroll)
    }

    /// 和 `low...high` 有交集的块。
    private func indexes(_ low: CGFloat, _ high: CGFloat) -> [Int] {
        var lo = 0, hi = entries.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tops[mid] + entries[mid].height <= low { lo = mid + 1 } else { hi = mid }
        }
        var out: [Int] = []
        while lo < entries.count, tops[lo] < high {
            out.append(lo)
            lo += 1
        }
        return out
    }

    /// 按屏幕在哪建块、拆块：屏幕上下各半屏内的建（没量准的当场量），上下各一屏外的拆。滑动时由行的视口通知调用。
    /// 藏在后面的对话不建新块（看不见），切回来时 `ReasoningDrawBudget.noteShown` 再叫一次。
    func refresh() {
        guard laidWidth > 0, !entries.isEmpty, tops.count == entries.count,
              MarkdownDrawBudget.isCurrent(sessionID), let visible = visibleRect else { return }
        let span = max(visible.height, 1)
        // 要显示的块先量准（量准后下面的块往下挪，可能又有块挪进范围，最多再来两轮）。
        var shown: [Int] = []
        for _ in 0..<3 {
            shown = indexes(visible.minY - span / 2, visible.maxY + span / 2)
            var firstChanged: Int?
            for index in shown where !entries[index].measured {
                let before = entries[index].height
                measure(index)
                if entries[index].height != before { firstChanged = min(firstChanged ?? index, index) }
            }
            guard let firstChanged else { break }
            recomputeTops(from: firstChanged)
            layoutBlockViews()
            scheduleCommit()
        }
        #if DEBUG
        let started = CACurrentMediaTime()
        #endif
        var added = 0
        for index in shown where views[index] == nil {
            addBlockView(index)
            added += 1
        }
        #if DEBUG
        if added >= 4 {
            ReasoningMeasureLog.record("建 \(added) 个文字框 \(String(format: "%.1f", (CACurrentMediaTime() - started) * 1000))ms")
        }
        #endif
        let keepLow = visible.minY - span, keepHigh = visible.maxY + span
        for index in Array(views.keys) where tops[index] + entries[index].height < keepLow || tops[index] > keepHigh {
            dropBlock(index)
        }
        if added > 0 { ReasoningDrawBudget.enforce() }
        if pendingCursor < pending.count { startDisplayLink() }
    }

    private func attributed(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    }

    /// 和 `LargePlainTextKitView.makeUIView` 同样设置的系统文字框（能选字，长按菜单和正文一样）。
    private func addBlockView(_ index: Int) {
        let view = StreamingPlainTextView(frame: blockFrame(index), textContainer: nil)
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = true
        view.delegate = MarkdownFileLinkDelegate.shared
        view.isScrollEnabled = false
        view.alwaysBounceVertical = false
        view.showsVerticalScrollIndicator = false
        view.showsHorizontalScrollIndicator = false
        view.contentInset = .zero
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.widthTracksTextView = true
        view.textContainer.lineBreakMode = .byCharWrapping
        view.dataDetectorTypes = []
        view.accessibilityIdentifier = "reasoning-block"
        view.attributedText = attributed(entries[index].text)
        addSubview(view)
        views[index] = view
    }

    private func blockFrame(_ index: Int) -> CGRect {
        CGRect(x: 0, y: tops[index], width: laidWidth, height: entries[index].height)
    }

    private func layoutBlockViews() {
        for (index, view) in views where index < entries.count {
            let frame = blockFrame(index)
            if view.frame != frame { view.frame = frame }
        }
    }

    func dropBlock(_ index: Int) {
        views.removeValue(forKey: index)?.removeFromSuperview()
    }

    private func removeAllViews() {
        for view in views.values { view.removeFromSuperview() }
        views = [:]
    }

    /// 内存警告：`keepVisible` 时屏幕上的留着，其余都拆。
    func dropBlocks(keepVisible: Bool) {
        let visible = keepVisible ? visibleRect : nil
        for index in Array(views.keys) {
            if let visible, index < entries.count, blockFrame(index).intersects(visible) { continue }
            dropBlock(index)
        }
    }

    /// 建着的块：第几块、估算的图多大、离屏幕中间多远（不在窗口里算无穷远）、在不在屏幕上。
    var drawnBlocks: [(index: Int, bytes: Int, distance: CGFloat, visible: Bool)] {
        let scale = traitCollection.displayScale
        let visible = visibleRect
        return views.keys.compactMap { index in
            guard index < entries.count else { return nil }
            let frame = blockFrame(index)
            let bytes = Int(frame.width * frame.height * scale * scale * 4)
            return (index, bytes, visible.map { abs(frame.midY - $0.midY) } ?? .infinity,
                    visible?.intersects(frame) ?? false)
        }
    }
}
