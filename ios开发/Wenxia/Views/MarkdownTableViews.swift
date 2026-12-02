import SwiftUI
import Combine
@preconcurrency import UIKit
import CoreText

// 第 207 条第 3 步（2026-11-16）：从 MessageBubble.swift 原样搬来——表格：SwiftUI 表格和它的排版、UIKit 分块画的表格
// （12 行一块、离屏幕远的块扔掉画好的图）、大表格的滑动框、横向滑动提示条。只改了几处可见范围，代码一个字没改。

/// 表格排版（第 50 条，2026-10-18，用户："有些可以不动的就不动了 但是宽度或者啥的必要的话再算"）。
/// 格子不折行：每列宽 = 这一列最宽的格子（至少 88），每行高 = 这一行最高的格子，所以行高和列宽无关。
/// 每行格子的尺寸按这一行的内容量一次记住；表格往下长时只量新的一行。新的一行把某列撑宽时，只重算各列的
/// 左右位置，量过的格子不再量。放得下就把多出来的宽度平分给各列、撑满左右；放不下由外面横向滑。
/// 原来是系统网格（`Grid`），每加一行整张表所有格子都要重新量好几遍。
private struct MarkdownTableLayout: Layout {
    let columns: Int
    /// 每一行（第 0 个是表头）内容的指纹，和子视图一行 `columns` 个一一对应。
    let rowKeys: [Int]
    /// 字号、字重这些会改变格子尺寸的设置。和行指纹一起当跨视图记忆的键。
    let environmentKey: Int
    static let minimumColumnWidth: CGFloat = 88

    /// 量过的行跨视图记住：写的过程中尾巴里量过的行，写完换成封存的表格时不用再量（2026-10-19 iOS 27 模拟器，
    /// 96 行的表写完那一下最长一帧：记着 33、104ms，不记 184、180ms）。只在主线程排版时读写。
    nonisolated(unsafe) private static var measured: [Int: (widths: [CGFloat], height: CGFloat)] = [:]
    /// 回归副本里 `AnswerPathAB.noRowMemo` 关掉跨视图记忆（每个表格视图自己量）。
    static let crossViewMemo = true

    struct Cache {
        var keys: [Int] = []
        var cellWidths: [[CGFloat]] = []
        var heights: [CGFloat] = []
        var columnWidths: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        #if DEBUG
        RichBlockCounters.tableCaches += 1
        #endif
        var cache = Cache()
        refresh(&cache, subviews)
        return cache
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        refresh(&cache, subviews)
    }

    private func refresh(_ cache: inout Cache, _ subviews: Subviews) {
        guard columns > 0, subviews.count == rowKeys.count * columns else {
            cache = Cache()
            return
        }
        var same = 0
        while same < min(cache.keys.count, rowKeys.count), cache.keys[same] == rowKeys[same] { same += 1 }
        if same < cache.keys.count {
            // 中间有行变了（很少：整张表换了）：从这一行起重量，列宽从头算。
            cache.keys.removeSubrange(same...)
            cache.cellWidths.removeSubrange(same...)
            cache.heights.removeSubrange(same...)
            cache.columnWidths = []
        }
        guard same < rowKeys.count else { return }
        if Self.measured.count > 20_000 { Self.measured.removeAll() }
        for row in same..<rowKeys.count {
            var hasher = Hasher()
            hasher.combine(rowKeys[row])
            hasher.combine(row == 0)
            hasher.combine(columns)
            hasher.combine(environmentKey)
            let key = hasher.finalize()
            var widths: [CGFloat] = []
            var height: CGFloat = 0
            if Self.crossViewMemo, let known = Self.measured[key], known.widths.count == columns {
                widths = known.widths
                height = known.height
                #if DEBUG
                RichBlockCounters.tableRowsRemembered += 1
                #endif
            } else {
                #if DEBUG
                RichBlockCounters.tableRowsMeasured += 1
                #endif
                for column in 0..<columns {
                    let size = subviews[row * columns + column].sizeThatFits(.unspecified)
                    // 不取整：和原来的系统网格一样用小数尺寸（取整的话每行高出不到 1 点，长表累积起来明显变高）。
                    widths.append(max(Self.minimumColumnWidth, size.width))
                    height = max(height, size.height)
                }
                if Self.crossViewMemo { Self.measured[key] = (widths, height) }
            }
            cache.keys.append(rowKeys[row])
            cache.cellWidths.append(widths)
            cache.heights.append(height)
        }
        if cache.columnWidths.count == columns {
            for row in same..<rowKeys.count {
                for column in 0..<columns { cache.columnWidths[column] = max(cache.columnWidths[column], cache.cellWidths[row][column]) }
            }
        } else {
            cache.columnWidths = (0..<columns).map { column in
                cache.cellWidths.map { $0[column] }.max() ?? Self.minimumColumnWidth
            }
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        if cache.keys != rowKeys { refresh(&cache, subviews) }
        let natural = cache.columnWidths.reduce(0, +)
        let width = proposal.width.map { $0.isFinite ? max(natural, $0) : natural } ?? natural
        return CGSize(width: width, height: cache.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if cache.keys != rowKeys { refresh(&cache, subviews) }
        guard columns > 0, subviews.count == cache.keys.count * columns else { return }
        let extra = max(0, bounds.width - cache.columnWidths.reduce(0, +)) / CGFloat(columns)
        var y = bounds.minY
        for row in cache.keys.indices {
            var x = bounds.minX
            for column in 0..<columns {
                let width = cache.columnWidths[column] + extra
                subviews[row * columns + column].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                                       proposal: ProposedViewSize(width: width, height: cache.heights[row]))
                x += width
            }
            y += cache.heights[row]
        }
    }
}

struct MarkdownTable: View {
    let table: RichMarkdownTable
    let sessionID: UUID
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    /// 回答最外层的表格才有：按它登记给每个对话的预算（列表、引用里的表格算在外面那一块里）。
    var budgetID: UUID? = nil
    private let columnWidth: CGFloat = 168
    private let boundedViewportHeight: CGFloat = 420

    private var columnCount: Int {
        max(table.headers.count, table.rows.map(\.count).max() ?? 0)
    }

    private var cellCount: Int {
        table.headers.count + table.rows.reduce(0) { count, row in
            count + row.count
        }
    }

    /// A horizontally scrolling table still has an unbounded vertical axis.
    /// Expanding thousands of rows there makes SwiftUI instantiate every cell
    /// (and every formula attachment) just to determine the chat row height.
    /// Keep ordinary tables naturally expanded, but give pathological tables a
    /// bounded two-axis viewport so `LazyVStack` only mounts visible rows. The
    /// complete parsed table remains available by scrolling; nothing is
    /// truncated or converted to plain text.
    private var usesBoundedViewport: Bool {
        // 第 50 条（10-21 用户："那就去掉小框"）：UIKit 表格多大都整张展开。它 12 行一块、离屏幕远的块扔掉画好的图，
        // 1000 行写完约 60MB；小框每来一行把看得见的格子全部重建（采样占主线程忙的 17%），1000 行写的过程丢帧约 20 秒，
        // 整张展开约 13 秒，第 400 行那里也不再换样子（`tests/实验.md` 第 30 项）。
        if Self.uikitTable { return false }
        // 第 50 条（2026-10-18，用户："我也同意完全展开 不要变成一个微缩的小表哥"）：一般的大表完整展开；
        // 只有几百行、几千格的极端表格还放进能上下滑的框，免得一次建出几万个格子。
        return Self.adaptiveLayout ? table.rows.count > Self.boundedRowLimit || cellCount > Self.boundedRowLimit * 10
            : table.rows.count > 80 || cellCount > 600
    }

    /// SwiftUI 表格（回归副本 `AnswerPathAB.swiftUITable`）超过这么多行（或十倍的格子）放进能上下滑的小框。
    /// `AnswerPathAB.uikitNoCap` 放开（第 50 条实验：1000 行整张展开）。UIKit 表格不放小框。
    static let boundedRowLimit = 400

    /// 回归副本里 `AnswerPathAB.gridTable` 退回系统网格（`regularGrid`，80 行以上缩进小框）。
    static let adaptiveLayout = true
    /// 第 50 条（10-21 用户："你来决定吧 你做一下实验 选择你认为的最好的结果 然后直接做吧做完传我手机上"）：表格交给 UIKit 画
    /// （`UIKitMarkdownTable`，12 行一块，离屏幕远的块扔掉画好的图，放不下时按"看大多数"折行或左右滑）。
    /// 回归副本 `AnswerPathAB.swiftUITable` 退回 SwiftUI 表格；`uikitTableChunkRows` 一块几行（`AnswerPathAB.uikitChunkRows`）。
    /// 实验见 `tests/实验.md` 第 17～29 项。
    static let uikitTable = true
    static let uikitTableChunkRows = 12

    /// UIKit 表格要的格子：第几行（第 0 行是表头）的内容和左右对齐（同 `cellAlignment`）。
    /// 第 50 条（10-21 用户："好 试一下"）：原来每次刷新把整张表每一格都整理一遍（含正则判断"是不是纯数字"）再递过去，
    /// UIKit 那边认出前面的行没变就扔掉，1000 行的表写到后半段这一步占主线程忙的 7～9%（采样，`tests/实验.md` 第 30 项）。
    /// 现在 UIKit 要哪一行才整理哪一行：写的过程中每次只整理新来的那一行。
    private var uikitCells: (Int) -> [UIKitMarkdownTable.Cell] {
        // 列数先算好：`columnCount` 每次都扫全部行，放进每行里算，1000 行的表就是 1000 × 1000（10-19 采样查到）。
        let columns = columnCount
        return { [self] row in
            let values = row == 0 ? table.headers : table.rows[row - 1]
            return (0..<columns).map { column in
                let content = value(in: values, at: column)
                let alignment = cellAlignment(content, column: column)
                let text: NSTextAlignment = alignment == .center ? .center : alignment == .trailing ? .right : .left
                return UIKitMarkdownTable.Cell(content: content, alignment: text)
            }
        }
    }

    /// 每一行（第 0 个是表头）内容的指纹：内容没变的行，`MarkdownTableLayout` 沿用量好的尺寸。
    private var rowKeys: [Int] { [table.headers.hashValue] + table.rows.map(\.hashValue) }

    private var adaptiveGrid: some View {
        MarkdownTableLayout(columns: columnCount, rowKeys: rowKeys,
                            environmentKey: "\(dynamicTypeSize)-\(String(describing: legibilityWeight))".hashValue) {
            ForEach(0..<columnCount, id: \.self) { columnIndex in
                cell(content: value(in: table.headers, at: columnIndex), column: columnIndex,
                     isHeader: true, usesFixedWidth: false)
            }
            ForEach(table.rows.indices, id: \.self) { rowIndex in
                ForEach(0..<columnCount, id: \.self) { columnIndex in
                    cell(content: value(in: table.rows[rowIndex], at: columnIndex), column: columnIndex,
                         isHeader: false, usesFixedWidth: false)
                }
            }
        }
    }

    var body: some View {
        Group {
            if usesBoundedViewport {
                BoundedMarkdownTableCollectionView(
                    table: table,
                    sessionID: sessionID,
                    columnWidth: columnWidth
                )
                .frame(height: boundedViewportHeight)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    tableBorder
                }
                .accessibilityIdentifier("bounded-rich-markdown-table")
            } else if Self.uikitTable {
                UIKitMarkdownTable(cells: uikitCells, rowKeys: rowKeys, columns: columnCount, sessionID: sessionID,
                                   blockID: budgetID,
                                   dynamicTypeSize: dynamicTypeSize, chunkRows: Self.uikitTableChunkRows)
                    .frame(maxWidth: .infinity)
            } else if Self.adaptiveLayout {
                // 列宽由内容自适应（内容多就宽、内容少就窄）；整体放得下时撑满左右，放不下才横向滑动。
                ViewThatFits(in: .horizontal) {
                    adaptiveGrid
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            tableBorder
                        }
                    ScrollView(.horizontal) {
                        adaptiveGrid
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay {
                                tableBorder
                            }
                    }
                }
            } else {
                // 列宽由内容自适应（内容多就宽、内容少就窄）；整体放得下时撑满左右，
                // 放不下才横向滑动。单元格已改为填满整列，背景铺满不再留黑缝。
                ViewThatFits(in: .horizontal) {
                    regularGrid
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            tableBorder
                        }
                    ScrollView(.horizontal) {
                        regularGrid
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay {
                                tableBorder
                            }
                    }
                }
            }
        }
        .scrollIndicators(.visible)
    }

    private var tableBorder: some View {
        RoundedRectangle(cornerRadius: 8)
            .stroke(Color(.separator).opacity(0.5), lineWidth: 0.5)
    }

    private var regularGrid: some View {
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(0..<columnCount, id: \.self) { columnIndex in
                    cell(
                        content: value(
                            in: table.headers,
                            at: columnIndex
                        ),
                        column: columnIndex,
                        isHeader: true,
                        usesFixedWidth: false
                    )
                }
            }

            ForEach(table.rows.indices, id: \.self) { rowIndex in
                GridRow {
                    ForEach(0..<columnCount, id: \.self) { columnIndex in
                        cell(
                            content: value(
                                in: table.rows[rowIndex],
                                at: columnIndex
                            ),
                            column: columnIndex,
                            isHeader: false,
                            usesFixedWidth: false
                        )
                    }
                }
            }
        }
        // Cached blocks supply a finite height on placement. Keep the grid's
        // vertical proposal identical to its unconstrained preparation pass.
        .fixedSize(horizontal: false, vertical: true)
    }

    private func cell(
        content: [RichMarkdownInline],
        column: Int,
        isHeader: Bool,
        usesFixedWidth: Bool
    ) -> some View {
        Group {
            if usesFixedWidth {
                cellContent(content, isHeader: isHeader)
                    .frame(
                        width: columnWidth,
                        alignment: cellAlignment(content, column: column)
                    )
                    .frame(
                        maxHeight: .infinity,
                        alignment: cellAlignment(content, column: column)
                    )
            } else {
                // maxWidth:.infinity 让单元格铺满 Grid 分配的整列宽度，背景/描边盖满
                // 整列，消除“较窄格子盖不满列”造成的黑缝与列错位。
                cellContent(content, isHeader: isHeader)
                    .frame(
                        minWidth: 88,
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: cellAlignment(content, column: column)
                    )
            }
        }
        .background(
            isHeader
                ? Color(.tertiarySystemGroupedBackground)
                : Color(.secondarySystemGroupedBackground)
        )
        .overlay {
            Rectangle()
                .stroke(Color(.separator).opacity(0.35), lineWidth: 0.5)
        }
    }

    private func cellContent(
        _ content: [RichMarkdownInline],
        isHeader: Bool
    ) -> some View {
        MarkdownInlineText(content: content, sessionID: sessionID)
            .textStyle(.caption1, weight: isHeader ? .bold : .regular)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
    }

    private func value(
        in values: [[RichMarkdownInline]],
        at index: Int
    ) -> [RichMarkdownInline] {
        values.indices.contains(index) ? values[index] : []
    }

    /// 纯数字单元格改为居中（数字右对齐在窄列里偏挤、看着不齐），其余沿用表格声明的对齐。
    func cellAlignment(_ content: [RichMarkdownInline], column: Int) -> Alignment {
        isPurelyNumeric(content) ? .center : alignment(for: column)
    }

    /// 加粗、斜体里的数字也算（模型常把最大值加粗），数学减号"−"（U+2212）也认作负号。
    /// 2026-10-05 用户截图：同一列里加粗的 9.270 和整列用"−"的负数都靠左，与居中的数字错开。
    private func isPurelyNumeric(_ content: [RichMarkdownInline]) -> Bool {
        var text = ""
        func collect(_ fragments: [RichMarkdownInline]) -> Bool {
            for fragment in fragments {
                switch fragment {
                case let .text(string): text += string
                case let .strong(children), let .emphasis(children):
                    guard collect(children) else { return false }
                default: return false
                }
            }
            return true
        }
        guard collect(content) else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.range(
            of: "^[+\\-\u{2212}]?[0-9][0-9_,.\\s%]*$",
            options: .regularExpression
        ) != nil
    }

    private func alignment(for column: Int) -> Alignment {
        guard table.alignments.indices.contains(column) else {
            return .leading
        }
        switch table.alignments[column] {
        case .leading:
            return .leading
        case .center:
            return .center
        case .trailing:
            return .trailing
        }
    }
}

/// 左右滑提示（10-20 用户："自适应如果太多就左右滑动 记得给个提示 比如滑动条啥的"）：内容下面一条细滑动条
///（长短 = 看得到多少，位置 = 看到哪儿），还能往右滑时右边渐隐、已经往右滑过时左边渐隐。
/// 第 206 条（11-16）从表格里拿出来，表格和代码块共用（用户："就仿照表格搞就行"）。
@MainActor
final class HorizontalScrollHint {
    /// 滑动条占的高度（内容下面留出来的那一截）。
    nonisolated static let space: CGFloat = 10
    private let track = UIView()
    private let thumb = UIView()
    private let fadeMask = CAGradientLayer()

    /// 滑动条加在滚动框最上面，装完内容再调。
    func install(in scrollView: UIScrollView) {
        for (bar, color) in [(track, UIColor.systemGray5), (thumb, UIColor.systemGray2)] {
            bar.backgroundColor = color
            bar.layer.cornerRadius = 1.5
            bar.isHidden = true
            scrollView.addSubview(bar)
        }
        fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
    }

    /// 滚动框排版、滑动时调。`barY`：滑动条在内容坐标里的上沿。
    func update(in scrollView: UIScrollView, barY: CGFloat) {
        let bounds = scrollView.bounds, contentSize = scrollView.contentSize, offsetX = scrollView.contentOffset.x
        let scrolls = contentSize.width > bounds.width + 0.5
        track.isHidden = !scrolls
        thumb.isHidden = !scrolls
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        scrollView.layer.mask = scrolls ? fadeMask : nil
        guard scrolls else { return }
        let trackWidth = bounds.width - 4
        track.frame = CGRect(x: offsetX + 2, y: barY, width: trackWidth, height: 3)
        let thumbWidth = max(24, trackWidth * bounds.width / contentSize.width)
        let progress = min(1, max(0, offsetX / max(1, contentSize.width - bounds.width)))
        thumb.frame = CGRect(x: offsetX + 2 + (trackWidth - thumbWidth) * progress, y: barY, width: thumbWidth, height: 3)
        let fade = min(0.2, 20 / max(1, bounds.width))
        let solid = UIColor.black.cgColor, clear = UIColor.clear.cgColor
        fadeMask.frame = bounds
        fadeMask.colors = [progress > 0.01 ? clear : solid, solid, solid, progress < 0.99 ? clear : solid]
        fadeMask.locations = [0, NSNumber(value: Double(fade)), NSNumber(value: Double(1 - fade)), 1]
    }
}

/// SwiftUI's lazy stacks virtualize one axis at a time. A table with thousands
/// of rows *or* columns can therefore instantiate an entire opposite axis just
/// to measure its content. This collection view uses a fixed extreme-table
/// cell grid and computes layout attributes only for the visible rectangle, so
/// both axes remain bounded. Ordinary tables never use this path.
/// 第 50 条（2026-10-19 起实验，用户："做实验吧 多做点然后记录数据"；10-21 进 App）：表格整张交给 UIKit 画（竞品 OpenMinis 的做法）。
/// - 只建一份：放得下撑满（多出来的宽度按各列内容比例分），放不下按 `MarkdownTableScrollView.foldWidths` 折行或左右滑。
/// - 每 `chunkRows` 行一块，一块一个视图，自己画底色、格线和字；写完一行只重画最后一块，列宽变了才全部重画。
/// - 字用和 SwiftUI 格子同一份富文本（`MarkdownAttributedCache`），量尺寸按行记住（跨视图）。
/// - 还没做：长按复制格子里的字、读屏（用户 10-19："这个长按格子拷贝 可以先放一下 和选字一起做"）。
/// 回归副本 `AnswerPathAB.swiftUITable` 退回 SwiftUI 表格。
private struct UIKitMarkdownTable: UIViewRepresentable {
    struct Cell: Equatable {
        let content: [RichMarkdownInline]
        let alignment: NSTextAlignment
    }

    /// 第几行的格子，第 0 行是表头。只在要用时按行取（`MarkdownTableScrollView.update` 只取新来的行）。
    let cells: (Int) -> [Cell]
    let rowKeys: [Int]
    let columns: Int
    let sessionID: UUID
    /// 回答最外层的表格才有：按它登记给每个对话的预算（列表、引用里的表格算在外面那一块里）。
    let blockID: UUID?
    let dynamicTypeSize: DynamicTypeSize
    let chunkRows: Int

    func makeUIView(context: Context) -> MarkdownTableScrollView { MarkdownTableScrollView() }

    func updateUIView(_ view: MarkdownTableScrollView, context: Context) {
        view.update(self)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MarkdownTableScrollView, context: Context) -> CGSize? {
        let natural = uiView.naturalWidth
        let width = proposal.width.map { $0.isFinite ? $0 : natural } ?? natural
        return CGSize(width: width, height: uiView.height(for: width))
    }
}

/// UIKit 表格：横向能滑的外框，里面是圆角裁切的内容层和若干块。
final class MarkdownTableScrollView: UIScrollView, ChunkedDrawing {
    private(set) var naturalWidth: CGFloat = 0
    /// 哪个对话的。不是正在看的对话不重画，画着的块在共用名额里算最远。
    private(set) var sessionID: UUID?
    private var blockID: UUID?

    private var keys: [Int] = []
    private var styleKey: Int = 0
    private var texts: [[NSAttributedString]] = []
    private var alignments: [[NSTextAlignment]] = []
    private var textSizes: [[CGSize]] = []
    /// 每列最宽的格子（加左右留白）：不折行时就是列宽。
    private var columnWidths: [CGFloat] = []
    /// 内容版本：加了行、换了样式就加一，按宽度记住的排法跟着作废。
    private var version = 0
    private struct Resolution {
        let version: Int
        let widths: [CGFloat]
        let heights: [CGFloat]
        let sizes: [[CGSize]]
    }
    /// 按给的宽度记住的排法（SwiftUI 会拿好几种宽度来问，各记各的）。
    private var resolutions: [Int: Resolution] = [:]
    /// 每格最窄能缩到多少：中文每个字之间都能折，连在一起的英文、数字、符号不拆。
    private var cellMinimums: [[CGFloat]] = []
    /// 按宽度记住一行一行往下走到哪了：各列最宽、最窄、正文格子加起来多宽（算平均），现在的列宽，折还是滑。
    private struct FoldState {
        var rows = 0
        var maximums: [CGFloat] = []
        var minimums: [CGFloat] = []
        var sums: [CGFloat] = []
        var counts: [Int] = []
        var widths: [CGFloat] = []
        /// nil：还放得下、还没定；true：折；false：左右滑。
        var folds: Bool?
        /// 到这一行为止所有行的 key 连起来的哈希（写完换成封存的表格时按它找写的过程算好的结果，不从头重走）。
        var keysHash = 0
    }
    private var foldStates: [Int: FoldState] = [:]
    /// 算好的折行结果按"所有行 + 宽度 + 样式"跨视图记住。
    nonisolated(unsafe) private static var foldMemo: [Int: FoldState] = [:]
    private let hint = HorizontalScrollHint()
    /// 上一次真正排到屏幕上的列宽、行高。
    private var laidOut: (widths: [CGFloat], heights: [CGFloat]) = ([], [])
    private var chunkRows = 12
    /// 从这一行起的块要重画；`redrawAll` 时每块都重画（列宽变了、样式换了）。
    private var dirtyFromRow = Int.max
    private var redrawAll = false
    private var lastLayoutWidth: CGFloat = -1
    private var layoutDirty = false
    let content = UIView()
    private let border = CAShapeLayer()
    var chunks: [MarkdownTableChunkView] = []

    /// 放不下时折行还是左右滑（第 50 条，10-20 用户："如果以上来就是1.5超过了 然后就滑动 反之如果很久都不超过 中途超过
    /// 那就不滑动了 折行"）：表头加前 `foldWindow` 行之内，各列不折时加起来超过 `scrollRatio` 倍宽就左右滑、以后一直滑；
    /// 过了这几行还没超过，以后不管多宽都折。实验见 `tests/实验.md` 第 25、26 项。
    static let foldWindow = 3
    static let scrollRatio: CGFloat = 1.5
    /// 写的过程中每来一行看一次列宽，有一列要变 `changeCharacters` 个字宽以上才换（换的时候淡入淡出）。
    /// 10-21 用户提的"按百分比"、"满一个框看一次"、"写完再看"都试过（`tests/实验.md` 第 29 项）：按框看、按百分比换，
    /// 前面的行反而动得更多（每次换得晚、换得多）；只在写完时看，写的时候不动，但写完那一下整张表跳一次。
    static let changeCharacters: CGFloat = 2
    /// 左右滑提示（滑动条）占的高度。
    static let hintSpace = HorizontalScrollHint.space
    /// 折行后格子的高度按"这一行内容 + 第几列 + 宽度"记住（跨视图：写完换成封存的表格时不重量）。
    nonisolated(unsafe) private static var wrappedHeights: [Int: CGFloat] = [:]
    static let horizontalPadding: CGFloat = 9
    static let verticalPadding: CGFloat = 7
    /// 量过的行跨视图记住（和 SwiftUI 表格的 `MarkdownTableLayout.measured` 分开，量法不同）。
    nonisolated(unsafe) private static var measured: [Int: [CGSize]] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        DrawnChunkPool.add(self)
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false
        scrollsToTop = false
        backgroundColor = .clear
        content.layer.cornerRadius = 8
        content.layer.masksToBounds = true
        addSubview(content)
        border.fillColor = nil
        border.lineWidth = 0.5
        layer.addSublayer(border)
        hint.install(in: self)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: MarkdownTableScrollView, _) in
            view.border.strokeColor = Self.separator(opacity: 0.5, traits: view.traitCollection).cgColor
            view.chunks.forEach { $0.invalidate() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    fileprivate func update(_ input: UIKitMarkdownTable) {
        sessionID = input.sessionID
        if let id = input.blockID, id != blockID {
            blockID = id
            MarkdownDrawBudget.register(self, id: id)
        }
        var hasher = Hasher()
        hasher.combine(input.sessionID)
        hasher.combine(input.dynamicTypeSize)
        hasher.combine(input.columns)
        hasher.combine(input.chunkRows)
        let style = hasher.finalize()
        var same = 0
        if style == styleKey {
            while same < min(keys.count, input.rowKeys.count), keys[same] == input.rowKeys[same] { same += 1 }
        }
        guard same < input.rowKeys.count || same < keys.count else { return }
        if style != styleKey || same < keys.count {
            // 换了样式，或中间有行变了（很少）：从头来。
            styleKey = style
            chunkRows = max(1, input.chunkRows)
            same = 0
            keys = []; texts = []; alignments = []; textSizes = []; columnWidths = []
            cellMinimums = []; foldStates = [:]
            resolutions = [:]
            laidOut = ([], [])
            dirtyFromRow = 0
            redrawAll = true
        }
        let oldWidths = columnWidths
        if Self.measured.count > 20_000 { Self.measured.removeAll() }
        for row in same..<input.rowKeys.count {
            let isHeader = row == 0
            let cells = input.cells(row)
            let rowTexts = cells.map { cell in
                Self.attributed(cell.content, isHeader: isHeader, sessionID: input.sessionID, typeSize: input.dynamicTypeSize)
            }
            var memo = Hasher()
            memo.combine(input.rowKeys[row]); memo.combine(isHeader); memo.combine(input.columns)
            memo.combine(input.dynamicTypeSize)
            let memoKey = memo.finalize()
            let sizes: [CGSize]
            if let known = Self.measured[memoKey], known.count == rowTexts.count {
                sizes = known
                #if DEBUG
                RichBlockCounters.tableRowsRemembered += 1
                #endif
            } else {
                sizes = rowTexts.map {
                    $0.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                                    options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size
                }
                Self.measured[memoKey] = sizes
                #if DEBUG
                RichBlockCounters.tableRowsMeasured += 1
                #endif
            }
            keys.append(input.rowKeys[row])
            texts.append(rowTexts)
            alignments.append(cells.map(\.alignment))
            textSizes.append(sizes)
            if columnWidths.count != input.columns {
                columnWidths = Array(repeating: 0, count: input.columns)
            }
            var rowMinimums: [CGFloat] = []
            for (column, size) in sizes.enumerated() where column < columnWidths.count {
                columnWidths[column] = max(columnWidths[column], size.width + Self.horizontalPadding * 2)
                rowMinimums.append(Self.minimumWidth(rowTexts[column], natural: size.width) + Self.horizontalPadding * 2)
            }
            cellMinimums.append(rowMinimums)
            dirtyFromRow = min(dirtyFromRow, row)
        }
        if columnWidths != oldWidths { redrawAll = true }
        naturalWidth = columnWidths.reduce(0, +)
        version += 1
        layoutDirty = true
        setNeedsLayout()
    }

    /// 折行时一格最窄能缩到多少：中文每个字之间都能折；连在一起的英文、数字、符号（"+8%"、"A-20"、"claude-opus-5-5"）整段不拆。
    private static func minimumWidth(_ text: NSAttributedString, natural: CGFloat) -> CGFloat {
        let font = (text.length > 0 ? text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont : nil)
            ?? .preferredFont(forTextStyle: .caption1)
        var widest = font.pointSize
        let string = text.string as NSString
        var runStart: Int?
        func close(_ end: Int) {
            defer { runStart = nil }
            guard let start = runStart, end > start else { return }
            widest = max(widest, text.attributedSubstring(from: NSRange(location: start, length: end - start)).boundingRect(
                with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).width)
        }
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length),
                                   options: .byComposedCharacterSequences) { character, range, _, _ in
            guard let scalar = character?.unicodeScalars.first else { return }
            if scalar.properties.isWhitespace || (0x2E80...0xFFEF).contains(scalar.value) {
                close(range.location)
            } else if runStart == nil {
                runStart = range.location
            }
        }
        close(string.length)
        return min(natural, widest)
    }

    func height(for width: CGFloat) -> CGFloat {
        let layout = resolve(width)
        let scrolls = layout.widths.reduce(0, +) > width + 0.5
        return layout.heights.reduce(0, +) + (scrolls ? Self.hintSpace : 0)
    }

    /// 放不下时一行一行往下走：开头 `foldWindow` 行之内超过 `scrollRatio` 倍就左右滑，过了这几行就一直折（列宽见 `foldedWidths`）。
    /// 刚开始折、或者现在的列宽放不下最长的英文单词 / 数字：直接用新算的；否则差得够多（`changes`）才换。
    /// 连最窄都放不下就左右滑、以后一直滑（免得来回变）。写的过程和写完封存走同一个过程，封存时直接拿写的过程记下的结果。
    private func foldWidths(_ available: CGFloat, key: Int) -> [CGFloat] {
        var state = foldStates[key] ?? FoldState()
        let columns = columnWidths.count
        if state.maximums.count != columns {
            let zeros = Array(repeating: CGFloat(0), count: columns)
            state = FoldState(maximums: zeros, minimums: zeros, sums: zeros, counts: Array(repeating: 0, count: columns))
            if !keys.isEmpty {
                // 新建的视图（写完换成封存的表格）：写的过程已经按同样的行算过，直接拿来。
                let chain = keys.reduce(0) { Self.chained($0, $1) }
                if let known = Self.foldMemo[Self.foldMemoKey(chain, width: key, style: styleKey)], known.rows == keys.count {
                    state = known
                }
            }
        }
        while state.rows < keys.count {
            let row = state.rows
            for column in 0..<min(columns, textSizes[row].count) {
                state.maximums[column] = max(state.maximums[column], textSizes[row][column].width + Self.horizontalPadding * 2)
                if column < cellMinimums[row].count { state.minimums[column] = max(state.minimums[column], cellMinimums[row][column]) }
                if row > 0 {
                    state.sums[column] += textSizes[row][column].width + Self.horizontalPadding * 2
                    state.counts[column] += 1
                }
            }
            state.keysHash = Self.chained(state.keysHash, keys[row])
            let total = state.maximums.reduce(0, +)
            if state.folds == nil {
                if total > available * Self.scrollRatio { state.folds = false } else if row >= Self.foldWindow { state.folds = true }
            }
            if state.folds == false || total <= available + 0.5 {
                state.widths = state.maximums
            } else {
                let previous = state.widths
                let settled = previous.count == columns && abs(previous.reduce(0, +) - available) < 1
                    && (0..<columns).allSatisfy { previous[$0] >= min(state.minimums[$0], state.maximums[$0]) - 0.5 }
                if let widths = foldedWidths(available, state: state, rows: row + 1) {
                    if !settled || changes(from: previous, to: widths) { state.widths = widths }
                } else {
                    state.folds = false
                    state.widths = state.maximums
                }
            }
            state.rows += 1
        }
        foldStates[key] = state
        if Self.foldMemo.count > 2_000 { Self.foldMemo.removeAll() }
        Self.foldMemo[Self.foldMemoKey(state.keysHash, width: key, style: styleKey)] = state
        return state.widths
    }

    private static func chained(_ previous: Int, _ key: Int) -> Int {
        var hasher = Hasher()
        hasher.combine(previous)
        hasher.combine(key)
        return hasher.finalize()
    }

    private static func foldMemoKey(_ chain: Int, width: Int, style: Int) -> Int {
        var hasher = Hasher()
        hasher.combine(chain)
        hasher.combine(width)
        hasher.combine(style)
        return hasher.finalize()
    }

    /// 折行时的列宽："看大多数"（第 50 条，10-20 用户："不要出现截屏的那种情况 就因为一句话变得特别宽 其余的都很短
    /// 反之另外一列很宽的却变得很窄"、"有么有什么自己能自我调整的算法"；10-21 "最好是这个宽度想我说的均匀一些"）：
    /// 1. 每列至少让这一列**大多数格子**（中位数）一行放得下；加起来放不下时先压最宽的列（压到一样宽再一起压），
    ///    不低于"英文单词、数字不拆"和"表头放得下就不折"；
    /// 2. 剩下的宽度按每列正文格子的**平均**宽度分（不超过这一列最长的那格），一句特别长的只让平均动一点点；
    /// 3. 特别长的格子在自己列里折行，折的行数尽量不超过这张表大多数行（中位数）的行数；加起来放不下时同样先压最宽的列，
    ///    所以字少的列不会比字多的列宽，字多的列也不会被一句话挤窄。
    /// 没有写死的比例和最少几个字；连最窄都放不下返回 nil（左右滑）。实验见 `tests/实验.md` 第 27、28 项。
    private func foldedWidths(_ available: CGFloat, state: FoldState, rows: Int) -> [CGFloat]? {
        let columns = state.maximums.count
        let pad = Self.horizontalPadding * 2
        let character = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection).pointSize
        let maximums = state.maximums
        var hard = zip(state.minimums, maximums).map { min($0, $1) }
        let header = (0..<columns).map { $0 < textSizes[0].count ? textSizes[0][$0].width + pad : 0 }
        if header.reduce(0, +) <= available {
            for column in 0..<columns { hard[column] = min(maximums[column], max(hard[column], header[column])) }
        }
        guard hard.reduce(0, +) <= available + 0.5 else { return nil }
        // 加起来超过屏宽时，从最宽的往下压到同一条线（不低于 hard）。
        func levelDown(_ wanted: [CGFloat]) -> [CGFloat] {
            guard wanted.reduce(0, +) > available + 0.5 else { return wanted }
            func cut(_ level: CGFloat) -> [CGFloat] { (0..<columns).map { max(hard[$0], min(wanted[$0], level)) } }
            var low: CGFloat = 0, high = wanted.max() ?? 0
            for _ in 0..<40 {
                let middle = (low + high) / 2
                if cut(middle).reduce(0, +) > available { high = middle } else { low = middle }
            }
            return cut(low)
        }
        // 1. 大多数格子一行放得下。
        let body = rows > 1 ? 1..<rows : 0..<rows
        let typical = levelDown((0..<columns).map { column in
            var cells = body.compactMap { column < textSizes[$0].count ? textSizes[$0][column].width + pad : nil }
            cells.sort()
            let median = cells.isEmpty ? header[column] : cells[cells.count / 2]
            return min(maximums[column], max(hard[column], median))
        })
        // 2. 剩下的按平均分：每列 = 平均 × k，夹在下限和最长之间；k 取正好铺满的那个。
        let demand = (0..<columns).map { state.counts[$0] > 0 ? state.sums[$0] / CGFloat(state.counts[$0]) : header[$0] }
        func fill(_ lower: [CGFloat]) -> [CGFloat] {
            func widths(_ k: CGFloat) -> [CGFloat] {
                (0..<columns).map { min(maximums[$0], max(lower[$0], k * demand[$0])) }
            }
            guard widths(0).reduce(0, +) < available else { return widths(0) }
            var low: CGFloat = 0, high: CGFloat = 1
            while widths(high).reduce(0, +) < available, high < 1_000_000 { high *= 2 }
            for _ in 0..<40 {
                let middle = (low + high) / 2
                if widths(middle).reduce(0, +) < available { low = middle } else { high = middle }
            }
            return widths(high)
        }
        var widths = fill(typical)
        // 3. 特别长的格子折的行数不超过大多数行。
        if rows > 1 {
            for _ in 0..<4 {
                var lines: [Int] = []
                lines.reserveCapacity(rows - 1)
                for row in 1..<rows {
                    var tallest = 1
                    for column in 0..<min(columns, textSizes[row].count) {
                        let inner = max(1, widths[column] - pad)
                        tallest = max(tallest, Int(((textSizes[row][column].width - 0.5) / inner).rounded(.up)))
                    }
                    lines.append(tallest)
                }
                lines.sort()
                let limit = CGFloat(max(1, lines[lines.count / 2]))
                // 这一列最长那格折 limit 行要多宽（多留一个字，免得差一点多折一行）。
                let need = (0..<columns).map {
                    min(maximums[$0], max(typical[$0], (maximums[$0] - pad) / limit + character + pad))
                }
                let next = fill(levelDown(need))
                let settled = zip(next, widths).allSatisfy { abs($0 - $1) < 0.5 }
                widths = next
                if settled { break }
            }
        }
        return widths
    }

    /// 写的过程中要不要换成新算的列宽：有一列要变 `changeCharacters` 个字宽以上才换。
    private func changes(from previous: [CGFloat], to widths: [CGFloat]) -> Bool {
        guard previous.count == widths.count else { return true }
        let character = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection).pointSize
        return zip(previous, widths).contains { old, new in abs(new - old) >= character * Self.changeCharacters }
    }

    /// 块的范围：每 `chunkRows` 个横栏一块。
    private func chunkRanges(_ heights: [CGFloat]) -> [Range<Int>] {
        stride(from: 0, to: heights.count, by: chunkRows).map { $0..<min(heights.count, $0 + chunkRows) }
    }

    /// 给定能用的宽度，定下每列多宽、每行多高、每格画多大。
    /// - 放得下：列宽 = 这一列最宽的格子，多出来的按各列内容宽度的比例分。
    /// - 放不下：折行或左右滑，见 `foldWidths`；折行的格子按列宽量高度（记住，写完封存时不重量）。
    /// 宽度没变时只给新加的行算高度；列宽一变整张重算。
    private func resolve(_ available: CGFloat) -> Resolution {
        let key = Int((available * 2).rounded())
        if let known = resolutions[key], known.version == version { return known }
        let maximums = columnWidths
        let total = maximums.reduce(0, +)
        var widths = maximums
        if total > available + 0.5, !maximums.isEmpty {
            widths = foldWidths(available, key: key)
        } else if available > total, total > 0 {
            let extra = available - total
            widths = maximums.map { $0 + extra * $0 / total }
        }
        let previous = resolutions[key]
        let sameWidths = previous.map { $0.widths.count == widths.count
            && zip($0.widths, widths).allSatisfy { abs($0 - $1) < 0.25 } } ?? false
        let start = sameWidths ? min(previous?.heights.count ?? 0, keys.count) : 0
        var heights = sameWidths ? Array(previous?.heights.prefix(start) ?? []) : []
        var sizes = sameWidths ? Array(previous?.sizes.prefix(start) ?? []) : []
        for row in start..<keys.count {
            var rowSizes = textSizes[row]
            for column in rowSizes.indices where column < widths.count {
                let inner = widths[column] - Self.horizontalPadding * 2
                guard rowSizes[column].width > inner + 0.5 else { continue }
                var memo = Hasher()
                memo.combine(keys[row]); memo.combine(row == 0); memo.combine(column)
                memo.combine(Int((inner * 4).rounded())); memo.combine(styleKey)
                let memoKey = memo.finalize()
                let height: CGFloat
                if let known = Self.wrappedHeights[memoKey] {
                    height = known
                } else {
                    height = texts[row][column].boundingRect(
                        with: CGSize(width: inner, height: .greatestFiniteMagnitude),
                        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height
                    if Self.wrappedHeights.count > 20_000 { Self.wrappedHeights.removeAll() }
                    Self.wrappedHeights[memoKey] = height
                }
                // 画的时候宽度再加 1（`MarkdownTableChunkView.draw`），正好是量的宽度。
                rowSizes[column] = CGSize(width: inner - 1, height: height)
            }
            sizes.append(rowSizes)
            heights.append((rowSizes.map(\.height).max() ?? 0) + Self.verticalPadding * 2)
        }
        let resolution = Resolution(version: version, widths: widths, heights: heights, sizes: sizes)
        if resolutions.count > 4, resolutions[key] == nil { resolutions.removeAll() }
        resolutions[key] = resolution
        return resolution
    }

    /// 和 SwiftUI 格子同样的字（`MarkdownInlineText` 默认 `.label`，加 `.textStyle(.caption1, weight:)`）。
    private static func attributed(_ content: [RichMarkdownInline], isHeader: Bool, sessionID: UUID,
                                   typeSize: DynamicTypeSize) -> NSAttributedString {
        var style = MarkdownInlineStyle()
        style.textStyle = .init(.caption1)
        style.weight = .init(isHeader ? .bold : .regular)
        style.tone = .init(.label)
        let key = MarkdownCacheKey(content: content, style: style, dynamicTypeSize: typeSize)
        let document = MarkdownAttributedCache.shared.document(for: key, sessionID: sessionID) {
            MarkdownInlineRenderer.document(from: content, style: style, dynamicTypeSize: typeSize)
        }
        let text = document.attributedString(mathFontSize: style.pointSize(dynamicTypeSize: typeSize),
                                             mathColor: style.mathUIColor, inheritedColor: .label, lineSpacing: 0,
                                             resolvesMath: true, rubyAsText: true)
        guard text.length > 0 else { return text }
        // 正文的富文本按字折行（中文要）；表格格子折行改按词折：中文照样每个字都能折，英文单词不从中间拆。
        let wrapped = NSMutableAttributedString(attributedString: text)
        wrapped.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: wrapped.length)) { value, range, _ in
            let style = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            style.lineBreakMode = .byWordWrapping
            wrapped.addAttribute(.paragraphStyle, value: style, range: range)
        }
        return wrapped
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateScrollHint()
        // 横向滑动时也会进这里：内容和宽度都没变就什么都不做。
        guard layoutDirty || abs(bounds.width - lastLayoutWidth) > 0.5 else { return }
        lastLayoutWidth = bounds.width
        layoutDirty = false
        let layout = resolve(bounds.width)
        let widths = layout.widths, heights = layout.heights
        let width = widths.reduce(0, +)
        // 列宽和上次画的不一样：整张重画（DEBUG 记"列宽变了几次""已经显示的行有几行被挤得变高"）。
        if widths.count != laidOut.widths.count || zip(widths, laidOut.widths).contains(where: { abs($0 - $1) > 0.25 }) {
            redrawAll = true
            // 写的过程中列宽变了：表格内容用一小段淡入淡出换过去，不一下跳（10-20 用户"免得太突兀"）。
            if !laidOut.widths.isEmpty, window != nil {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.2
                content.layer.add(fade, forKey: "columnWidths")
            }
            #if DEBUG
            if !laidOut.widths.isEmpty {
                RichBlockCounters.tableWidthChanges += 1
                for row in 0..<min(laidOut.heights.count, heights.count) where abs(laidOut.heights[row] - heights[row]) > 0.5 {
                    RichBlockCounters.tableRowsReflowed += 1
                }
            }
            #endif
        }
        laidOut = (widths, heights)
        let ranges = chunkRanges(heights)
        let chunkCount = ranges.count
        while chunks.count < chunkCount {
            let chunk = MarkdownTableChunkView()
            content.addSubview(chunk)
            chunks.append(chunk)
        }
        while chunks.count > chunkCount { chunks.removeLast().removeFromSuperview() }
        var y: CGFloat = 0
        for (index, chunk) in chunks.enumerated() {
            let range = ranges[index]
            let chunkHeight = range.reduce(0) { $0 + heights[$1] }
            chunk.frame = CGRect(x: 0, y: y, width: width, height: chunkHeight)
            if redrawAll || range.upperBound > dirtyFromRow {
                chunk.configure(rows: range, firstIsHeader: index == 0, widths: widths, heights: heights,
                                texts: texts, sizes: layout.sizes, alignments: alignments,
                                draw: isNear(chunk.frame) && MarkdownDrawBudget.isCurrent(sessionID))
            }
            y += chunkHeight
        }
        dirtyFromRow = Int.max
        redrawAll = false
        DrawnChunkPool.enforce()
        content.frame = CGRect(x: 0, y: 0, width: width, height: y)
        border.frame = content.frame
        border.path = UIBezierPath(roundedRect: content.bounds, cornerRadius: 8).cgPath
        border.strokeColor = Self.separator(opacity: 0.5, traits: traitCollection).cgColor
        let scrolls = width > bounds.width + 0.5
        contentSize = CGSize(width: width, height: y + (scrolls ? Self.hintSpace : 0))
        isScrollEnabled = scrolls
        updateScrollHint()
        updateResidency()
    }

    #if DEBUG
    /// 探针用（第 50 条实验，10-20）：每列多宽、框多宽、折了行的列一行放几个字、每列最高的格子折几行、要不要左右滑。
    @objc var debugShape: String {
        let widths = laidOut.widths
        guard !widths.isEmpty, bounds.width > 0 else { return "" }
        let layout = resolve(bounds.width)
        let font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        let pad = Self.horizontalPadding * 2
        var perLine: [String] = [], tallest: [String] = []
        for column in widths.indices {
            var lines = 1
            for row in layout.sizes.indices where column < layout.sizes[row].count {
                lines = max(lines, Int((layout.sizes[row][column].height / font.lineHeight).rounded()))
            }
            perLine.append(lines > 1 ? String(format: "%.1f", (widths[column] - pad) / font.pointSize) : "-")
            tallest.append("\(lines)")
        }
        return "宽 " + widths.map { "\(Int($0.rounded()))" }.joined(separator: "/") + " 框 \(Int(bounds.width.rounded()))"
            + " 折行列一行几字 " + perLine.joined(separator: "/") + " 最多折 " + tallest.joined(separator: "/") + " 行"
            + (contentSize.width > bounds.width + 0.5 ? " 左右滑" : "")
    }
    #endif

    /// 左右滑时的提示：表格下面一条细滑动条、两边渐隐（`HorizontalScrollHint`，第 206 条起和代码块共用）。
    private func updateScrollHint() {
        hint.update(in: self, barY: content.frame.maxY + 4)
    }

    // MARK: 离屏幕远的块扔掉画好的图（第 50 条，10-19，用户："假设1000行 …… 再向上滑动会卡顿吗"）

    /// 屏幕上下各一屏以内的块画着；画着图的块和长段落的块共用名额（`DrawnChunkPool`，最多 16 + 2 块），多了清掉离屏幕最远的
    /// （2026-10-21 用户："表格也算进16个12行里面"）。原来是两屏以外的都清、不限块数（1000 行写完约 60MB，`tests/实验.md` 第 20 项）。
    private var listObservation: NSKeyValueObservation?

    /// 屏幕上下各一屏以内。不在窗口里时算在内（进了窗口再按名额管）。
    private func isNear(_ frame: CGRect) -> Bool {
        guard let window else { return true }
        let visible = content.convert(window.bounds, from: window)
        let screen = window.bounds.height
        return frame.maxY >= visible.minY - screen && frame.minY <= visible.maxY + screen
    }

    private func updateResidency() {
        guard window != nil, MarkdownDrawBudget.isCurrent(sessionID) else { return }
        var drew = false
        for chunk in chunks where chunk.isTrimmed && isNear(chunk.frame) {
            chunk.ensureDrawn()
            drew = true
        }
        if drew { DrawnChunkPool.enforce() }
    }

    // MARK: 共用名额、每个对话的预算（`ChunkedDrawing`）

    func refresh() { updateResidency() }

    /// 看得见的块：名额满了也不清。
    private func onScreen(_ frame: CGRect) -> Bool {
        guard let window else { return false }
        return content.convert(frame, to: window).intersects(window.bounds)
    }

    var drawnChunks: [(index: Int, distance: CGFloat, keep: Bool)] {
        chunks.indices.filter { !chunks[$0].isTrimmed }.map { index in
            let frame = chunks[index].frame
            return (index, DrawnChunkPool.distance(of: frame, in: content, sessionID: sessionID), onScreen(frame))
        }
    }

    func clearChunk(_ index: Int) {
        guard chunks.indices.contains(index) else { return }
        chunks[index].trim()
    }

    var drawnBytes: Int {
        let scale = window?.screen.scale ?? traitCollection.displayScale
        let area = chunks.filter { !$0.isTrimmed }.reduce(CGFloat(0)) { $0 + $1.bounds.width * $1.bounds.height }
        return Int(area * scale * scale * 4)
    }

    /// 整张表的图都清了：表格的视图、每行的字还留着，按一个框记（`boxBytes`），预算还超时会被换成占位（第三档）。
    /// 只清了一部分块不另记：清了图的块只剩一个不画东西的视图，比长段落留着的系统文字框小得多。
    var clearedCount: Int { !chunks.isEmpty && chunks.allSatisfy(\.isTrimmed) ? 1 : 0 }

    func clearPictures(keepVisible: Bool) {
        for chunk in chunks where !(keepVisible && onScreen(chunk.frame)) { chunk.trim() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        listObservation = nil
        guard window != nil else { return }
        // 聊天列表滚动时表格自己不重新布局，盯着外面那层列表的滚动位置。
        var ancestor = superview
        while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
        listObservation = (ancestor as? UIScrollView)?.observe(\.contentOffset, options: []) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateResidency() }
        }
        updateResidency()
    }

    /// 同 SwiftUI 的 `Color(.separator).opacity(x)`：在系统分隔线本来的透明度上再乘 x（`withAlphaComponent` 是换掉，会深很多）。
    static func separator(opacity: CGFloat, traits: UITraitCollection) -> UIColor {
        let color = UIColor.separator.resolvedColor(with: traits)
        var alpha: CGFloat = 0
        color.getRed(nil, green: nil, blue: nil, alpha: &alpha)
        return color.withAlphaComponent(alpha * opacity)
    }
}

/// UIKit 表格的一块（若干行）：自己画底色、每格的细线和字。
final class MarkdownTableChunkView: UIView {
    private var rows: Range<Int> = 0..<0
    private var firstIsHeader = false
    private var widths: [CGFloat] = []
    private var heights: [CGFloat] = []
    private var texts: [[NSAttributedString]] = []
    private var sizes: [[CGSize]] = []
    private var alignments: [[NSTextAlignment]] = []
    /// 画好的图扔掉了（共用名额满了被清，`DrawnChunkPool`）；回到屏幕附近再画。
    private(set) var isTrimmed = false
    #if DEBUG
    /// 这一块画好的图有多少像素（记账用：`RichBlockCounters.tableResidentPixels`）。
    private var residentPixels = 0
    #endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    #if DEBUG
    deinit {
        RichBlockCounters.tableResidentPixels -= residentPixels
    }
    #endif

    /// `draw` 为假：离屏幕远，只记下内容、不画（回到附近 `ensureDrawn` 再画）。
    func configure(rows: Range<Int>, firstIsHeader: Bool, widths: [CGFloat], heights: [CGFloat],
                   texts: [[NSAttributedString]], sizes: [[CGSize]], alignments: [[NSTextAlignment]], draw: Bool) {
        self.rows = rows
        self.firstIsHeader = firstIsHeader
        self.widths = widths
        self.heights = Array(heights[rows])
        self.texts = Array(texts[rows])
        self.sizes = Array(sizes[rows])
        self.alignments = Array(alignments[rows])
        if draw {
            isTrimmed = false
            setNeedsDisplay()
        } else {
            isTrimmed = false
            trim()
        }
    }

    /// 扔掉画好的图（框和位置留着）。
    func trim() {
        guard !isTrimmed else { return }
        isTrimmed = true
        layer.contents = nil
        #if DEBUG
        RichBlockCounters.tableResidentPixels -= residentPixels
        RichBlockCounters.tableChunkTrims += 1
        residentPixels = 0
        #endif
    }

    func ensureDrawn() {
        guard isTrimmed else { return }
        isTrimmed = false
        setNeedsDisplay()
    }

    /// 深浅色变了：在的重画，扔掉的回来时自然会画。
    func invalidate() {
        if !isTrimmed { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        #if DEBUG
        let started = CACurrentMediaTime()
        defer {
            RichBlockCounters.tableChunkDraws += 1
            RichBlockCounters.tableDrawMS += (CACurrentMediaTime() - started) * 1000
            let pixels = Int(bounds.width * bounds.height * layer.contentsScale * layer.contentsScale)
            RichBlockCounters.tableResidentPixels += pixels - residentPixels
            residentPixels = pixels
        }
        #endif
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let line = MarkdownTableScrollView.separator(opacity: 0.35, traits: traitCollection)
        var y: CGFloat = 0
        for local in texts.indices {
            let isHeader = firstIsHeader && local == 0
            let height = heights[local]
            var x: CGFloat = 0
            for column in widths.indices {
                let cell = CGRect(x: x, y: y, width: widths[column], height: height)
                (isHeader ? UIColor.tertiarySystemGroupedBackground : UIColor.secondarySystemGroupedBackground).setFill()
                context.fill(cell)
                if column < texts[local].count {
                    let size = sizes[local][column]
                    let inner = cell.insetBy(dx: MarkdownTableScrollView.horizontalPadding, dy: 0)
                    let textX: CGFloat
                    switch alignments[local][column] {
                    case .center: textX = cell.midX - size.width / 2
                    case .right: textX = inner.maxX - size.width
                    default: textX = inner.minX
                    }
                    texts[local][column].draw(with: CGRect(x: textX, y: cell.midY - size.height / 2,
                                                           width: size.width + 1, height: size.height),
                                              options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                }
                line.setStroke()
                context.setLineWidth(0.5)
                context.stroke(cell)
                x += widths[column]
            }
            y += height
        }
    }
}

private struct BoundedMarkdownTableCollectionView: UIViewRepresentable {
    let table: RichMarkdownTable
    let sessionID: UUID
    let columnWidth: CGFloat

    private let rowHeight: CGFloat = 72

    func makeCoordinator() -> Coordinator {
        Coordinator(table: table, sessionID: sessionID)
    }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = BoundedMarkdownGridLayout(
            columnWidth: columnWidth,
            rowHeight: rowHeight
        )
        layout.updateDimensions(
            rows: table.rows.count + 1,
            columns: columnCount
        )

        let collectionView = UICollectionView(
            frame: .zero,
            collectionViewLayout: layout
        )
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceHorizontal = false
        collectionView.alwaysBounceVertical = false
        collectionView.showsHorizontalScrollIndicator = true
        collectionView.showsVerticalScrollIndicator = true
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.dataSource = context.coordinator
        collectionView.register(
            UICollectionViewCell.self,
            forCellWithReuseIdentifier: Coordinator.reuseIdentifier
        )
        return collectionView
    }

    func updateUIView(
        _ collectionView: UICollectionView,
        context: Context
    ) {
        context.coordinator.update(
            table: table,
            sessionID: sessionID,
            collectionView: collectionView
        )
        guard let layout = collectionView.collectionViewLayout
                as? BoundedMarkdownGridLayout else {
            return
        }
        layout.updateDimensions(
            rows: table.rows.count + 1,
            columns: columnCount
        )
    }

    private var columnCount: Int {
        max(table.headers.count, table.rows.map(\.count).max() ?? 0)
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDataSource {
        static let reuseIdentifier = "bounded-markdown-table-cell"

        private var table: RichMarkdownTable
        private var sessionID: UUID

        init(table: RichMarkdownTable, sessionID: UUID) {
            self.table = table
            self.sessionID = sessionID
        }

        func update(
            table: RichMarkdownTable,
            sessionID: UUID,
            collectionView: UICollectionView
        ) {
            guard self.table != table || self.sessionID != sessionID else {
                return
            }
            self.table = table
            self.sessionID = sessionID
            collectionView.reloadData()
        }

        func collectionView(
            _ collectionView: UICollectionView,
            numberOfItemsInSection section: Int
        ) -> Int {
            let columns = columnCount
            guard columns > 0 else { return 0 }
            let rows = table.rows.count + 1
            guard rows <= Int.max / columns else { return Int.max }
            return rows * columns
        }

        func collectionView(
            _ collectionView: UICollectionView,
            cellForItemAt indexPath: IndexPath
        ) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: Self.reuseIdentifier,
                for: indexPath
            )
            let columns = max(1, columnCount)
            let row = indexPath.item / columns
            let column = indexPath.item % columns
            let isHeader = row == 0
            let values = isHeader
                ? table.headers
                : valueRow(at: row - 1)
            let content = values.indices.contains(column)
                ? values[column]
                : []
            let alignment = alignment(for: column)

            cell.contentConfiguration = UIHostingConfiguration {
                BoundedMarkdownTableCell(
                    content: content,
                    sessionID: sessionID,
                    isHeader: isHeader,
                    alignment: alignment
                )
            }
            .margins(.all, 0)
            cell.backgroundColor = .clear
            return cell
        }

        private var columnCount: Int {
            max(
                table.headers.count,
                table.rows.map(\.count).max() ?? 0
            )
        }

        private func valueRow(
            at index: Int
        ) -> [[RichMarkdownInline]] {
            table.rows.indices.contains(index) ? table.rows[index] : []
        }

        private func alignment(for column: Int) -> Alignment {
            guard table.alignments.indices.contains(column) else {
                return .leading
            }
            switch table.alignments[column] {
            case .leading:
                return .leading
            case .center:
                return .center
            case .trailing:
                return .trailing
            }
        }
    }
}

private struct BoundedMarkdownTableCell: View {
    let content: [RichMarkdownInline]
    let sessionID: UUID
    let isHeader: Bool
    let alignment: Alignment

    var body: some View {
        ViewThatFits(in: .vertical) {
            inlineContent
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.vertical) {
                inlineContent
                    .fixedSize(horizontal: false, vertical: true)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.visible)
        }
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: alignment
        )
        .background(
            isHeader
                ? Color(.tertiarySystemGroupedBackground)
                : Color(.secondarySystemGroupedBackground)
        )
        .overlay {
            Rectangle()
                .stroke(Color(.separator).opacity(0.35), lineWidth: 0.5)
        }
    }

    private var inlineContent: some View {
        MarkdownInlineText(content: content, sessionID: sessionID)
            .textStyle(.caption1, weight: isHeader ? .bold : .regular)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: alignment)
    }
}

private final class BoundedMarkdownGridLayout: UICollectionViewLayout {
    private let columnWidth: CGFloat
    private let rowHeight: CGFloat
    private var rowCount = 0
    private var columnCount = 0

    init(columnWidth: CGFloat, rowHeight: CGFloat) {
        self.columnWidth = columnWidth
        self.rowHeight = rowHeight
        super.init()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func updateDimensions(rows: Int, columns: Int) {
        let rows = max(0, rows)
        let columns = max(0, columns)
        guard rowCount != rows || columnCount != columns else { return }
        rowCount = rows
        columnCount = columns
        invalidateLayout()
    }

    override var collectionViewContentSize: CGSize {
        CGSize(
            width: CGFloat(columnCount) * columnWidth,
            height: CGFloat(rowCount) * rowHeight
        )
    }

    override func layoutAttributesForElements(
        in rect: CGRect
    ) -> [UICollectionViewLayoutAttributes]? {
        guard rowCount > 0, columnCount > 0 else { return [] }
        let expanded = rect.insetBy(dx: -columnWidth, dy: -rowHeight)
        let minimumColumn = clampedColumn(
            Int(floor(expanded.minX / columnWidth))
        )
        let maximumColumn = clampedColumn(
            Int(floor(max(0, expanded.maxX - 0.5) / columnWidth))
        )
        let minimumRow = clampedRow(
            Int(floor(expanded.minY / rowHeight))
        )
        let maximumRow = clampedRow(
            Int(floor(max(0, expanded.maxY - 0.5) / rowHeight))
        )

        var result: [UICollectionViewLayoutAttributes] = []
        result.reserveCapacity(
            (maximumRow - minimumRow + 1)
                * (maximumColumn - minimumColumn + 1)
        )
        for row in minimumRow...maximumRow {
            for column in minimumColumn...maximumColumn {
                let item = row * columnCount + column
                let attributes = UICollectionViewLayoutAttributes(
                    forCellWith: IndexPath(item: item, section: 0)
                )
                attributes.frame = CGRect(
                    x: CGFloat(column) * columnWidth,
                    y: CGFloat(row) * rowHeight,
                    width: columnWidth,
                    height: rowHeight
                )
                result.append(attributes)
            }
        }
        return result
    }

    override func layoutAttributesForItem(
        at indexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        guard columnCount > 0 else { return nil }
        let row = indexPath.item / columnCount
        let column = indexPath.item % columnCount
        guard row < rowCount, column < columnCount else { return nil }
        let attributes = UICollectionViewLayoutAttributes(
            forCellWith: indexPath
        )
        attributes.frame = CGRect(
            x: CGFloat(column) * columnWidth,
            y: CGFloat(row) * rowHeight,
            width: columnWidth,
            height: rowHeight
        )
        return attributes
    }

    override func shouldInvalidateLayout(
        forBoundsChange newBounds: CGRect
    ) -> Bool {
        guard let oldBounds = collectionView?.bounds else { return true }
        return oldBounds.size != newBounds.size
    }

    private func clampedColumn(_ value: Int) -> Int {
        min(max(0, value), columnCount - 1)
    }

    private func clampedRow(_ value: Int) -> Int {
        min(max(0, value), rowCount - 1)
    }
}
