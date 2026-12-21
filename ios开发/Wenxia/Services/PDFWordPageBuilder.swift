// 第 319 条：一页 PDF 排成 Word 的一节（分栏的页是同一页里的几节）。
// 顺序：拿掉页眉页脚 → 有线的表格、三线表（先认结构）→ 画出来的图表（截图）→ 图片 → 下划线、删除线、底色、圆点、填空横线
// → 表格里的字 → 剩下的字拼行 → 公式（截图）→ 单独的横线 → 分栏 → 每栏里拼段落（没线的对齐表格也在这一步认）。

import Foundation
import CoreGraphics
import PDFKit

/// 页面上要放进 Word 的一样东西。
struct PDFWordItem {
    enum Kind {
        case line(PDFWordLine)
        case table(DocxTable)
        case image(DocxImage)
        case rule(DocxBorder)
    }
    var kind: Kind
    var rect: CGRect
}

func pdfWordMedian(_ values: [CGFloat]) -> CGFloat? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    return sorted[sorted.count / 2]
}

/// 把 0..<count 按 connected 分成几群（并查集），按最小下标排好。
func pdfWordClusters(_ count: Int, connected: (Int, Int) -> Bool) -> [[Int]] {
    guard count > 0 else { return [] }
    var parent = Array(0..<count)
    func find(_ value: Int) -> Int {
        var value = value
        while parent[value] != value { parent[value] = parent[parent[value]]; value = parent[value] }
        return value
    }
    for a in 0..<count {
        for b in (a + 1)..<count where connected(a, b) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[ra] = rb }
        }
    }
    var groups: [Int: [Int]] = [:]
    for value in 0..<count { groups[find(value), default: []].append(value) }
    return groups.values.sorted { $0[0] < $1[0] }
}

extension CGRect {
    fileprivate var center: CGPoint { CGPoint(x: midX, y: midY) }
}

/// 拼文字时用：连着同样子的字合成一段（run），同一个链接里的合成一个链接。
struct PDFWordInlineBuilder {
    private var inlines: [DocxInline] = []
    private var text = ""
    private var style: DocxRunStyle?
    private var link: String?
    private var linkParts: [(String, DocxRunStyle)] = []

    mutating func add(_ piece: String, _ newStyle: DocxRunStyle, link newLink: String?) {
        if newLink != link { flushRun(); flushLink(); link = newLink }
        if style != newStyle { flushRun(); style = newStyle }
        text += piece
    }

    mutating func add(_ inline: DocxInline) {
        flushRun(); flushLink(); link = nil
        inlines.append(inline)
    }

    private mutating func flushRun() {
        defer { text = "" }
        guard let style, !text.isEmpty else { return }
        if link != nil { linkParts.append((text, style)) } else { inlines.append(.text(text, style)) }
    }

    private mutating func flushLink() {
        if let link, !linkParts.isEmpty { inlines.append(.link(url: link, linkParts)) }
        linkParts = []
    }

    mutating func finish() -> [DocxInline] {
        flushRun(); flushLink(); link = nil
        return inlines
    }
}

struct PDFWordPageBuilder {
    let page: PDFWordPage
    let pdfPage: PDFPage?
    let stats: PDFWordLayout.DocumentStats
    let removed: [CGRect]
    private(set) var sections: [(blocks: [DocxBlock], section: DocxSection)] = []

    private var glyphs: [PDFWordGlyph] = []
    private var consumed = Set<Int>()
    private var usedRules = Set<Int>()
    private var usedFills = Set<Int>()
    private var usedDrawings = Set<Int>()
    private var items: [PDFWordItem] = []
    private var floats: [DocxImage] = []
    private var boxFills: [PDFWordFill] = []
    /// 表格、图表占的地方（里面的线不再当下划线、分隔线）。
    private var occupied: [CGRect] = []
    private var pageImage: CGImage?
    private var pageImageScale: CGFloat = 1

    init(page: PDFWordPage, pdfPage: PDFPage?, stats: PDFWordLayout.DocumentStats, removed: [CGRect]) {
        self.page = page
        self.pdfPage = pdfPage
        self.stats = stats
        self.removed = removed
    }

    private var pageRect: CGRect { CGRect(origin: .zero, size: page.size) }
    private var pageArea: CGFloat { page.size.width * page.size.height }

    // MARK: - 总流程

    /// 第一步：认出这页上的东西（表格、图、公式、行），定好分栏。第二步 finish 才排成 Word（要等几页的版心都知道）。
    mutating func prepare(report: inout PDFWordReport) {
        let bounds = pageRect.insetBy(dx: -2, dy: -2)
        glyphs = page.glyphs.filter { glyph in
            let center = glyph.rect.center
            return bounds.contains(center) && !removed.contains { $0.insetBy(dx: -1, dy: -1).contains(center) }
        }
        // 页眉页脚里的横线已经放进 Word 的页眉页脚了。
        for (index, rule) in page.rules.enumerated() where removed.contains(where: { $0.insetBy(dx: -1, dy: -1).contains(rule.rect) }) {
            usedRules.insert(index)
        }
        for index in glyphs.indices {
            let center = glyphs[index].rect.center
            if let link = page.links.first(where: { $0.rect.insetBy(dx: -1, dy: -1).contains(center) }) {
                glyphs[index].link = link.url
            }
        }
        if page.scanFailed, glyphs.isEmpty, page.scanImages.isEmpty {
            // 页面内容读不出来：整页截图放上去，不丢东西。
            wholePageImage()
            finished = true
            report.notes.append("第 \(page.index + 1) 页的内容读不出来，整页放成了图片。")
            return
        }
        if page.scanFailed {
            report.notes.append("第 \(page.index + 1) 页的线条和图片没读全，文字照常转了。")
        }
        let grids = findGridTables()
        let openTables = findOpenTables()
        findFigures(report: &report)
        placePictures(report: &report)
        decorate()
        for grid in grids where buildGridTable(grid) { report.tableCount += 1 }
        for table in openTables where buildOpenTable(table) { report.tableCount += 1 }
        let remaining = glyphs.indices.filter { !consumed.contains($0) }.map { glyphs[$0] }
        let lines = PDFWordLayout.buildLines(remaining)
        let formulaLines = findFormulas(lines, report: &report)
        for (index, line) in lines.enumerated() where !formulaLines.contains(index) {
            items.append(PDFWordItem(kind: .line(line), rect: line.rect))
        }
        addStandaloneRules()
        prepareLayout()
    }

    // MARK: - 有线的表格

    private struct Grid {
        var rect: CGRect
        var xs: [CGFloat]
        var ys: [CGFloat]
        var vertical: [PDFWordRule]
        var horizontal: [PDFWordRule]
    }

    private mutating func findGridTables() -> [Grid] {
        let candidates = page.rules.indices.filter { index in
            let rect = page.rules[index].rect
            return min(rect.width, rect.height) <= 3 && max(rect.width, rect.height) >= 4
        }
        let rules = page.rules
        let groups = pdfWordClusters(candidates.count) { a, b in
            rules[candidates[a]].rect.insetBy(dx: -2, dy: -2).intersects(rules[candidates[b]].rect.insetBy(dx: -2, dy: -2))
        }
        var grids: [Grid] = []
        for group in groups {
            let members = group.map { candidates[$0] }
            let groupRules = members.map { rules[$0] }
            let horizontal = groupRules.filter(\.isHorizontal), vertical = groupRules.filter { !$0.isHorizontal }
            guard horizontal.count >= 2, vertical.count >= 2 else { continue }
            let rect = groupRules.dropFirst().reduce(groupRules[0].rect) { $0.union($1.rect) }
            guard rect.width >= 16, rect.height >= 8 else { continue }
            var xs = mergePositions(vertical.map(\.rect.midX)), ys = mergePositions(horizontal.map(\.rect.midY))
            if let first = xs.first, first - rect.minX > 2.5 { xs.insert(rect.minX, at: 0) }
            if let last = xs.last, rect.maxX - last > 2.5 { xs.append(rect.maxX) }
            if let first = ys.first, first - rect.minY > 2.5 { ys.insert(rect.minY, at: 0) }
            if let last = ys.last, rect.maxY - last > 2.5 { ys.append(rect.maxY) }
            guard xs.count >= 2, ys.count >= 2 else { continue }
            // 图表的网格线、坐标轴：里面有曲线、斜线 → 不当表格（留给图表）。
            let inner = rect.insetBy(dx: 1, dy: 1)
            let drawn = page.drawings.reduce(CGFloat(0)) { $0 + $1.intersection(inner).pdfWordArea }
            if drawn > rect.pdfWordArea * 0.03 { continue }
            usedRules.formUnion(members)
            // 只有一格的大框（整页边框、包着一大片字的框）：框不要了，里面的字照常排。
            if xs.count == 2, ys.count == 2 {
                let inside = glyphs.filter { rect.contains($0.rect.center) }.count
                if rect.pdfWordArea > pageArea * 0.25 || inside > 400 { continue }
            }
            grids.append(Grid(rect: rect, xs: xs, ys: ys, vertical: vertical, horizontal: horizontal))
            occupied.append(rect)
        }
        return grids
    }

    private func mergePositions(_ values: [CGFloat], tolerance: CGFloat = 2.5) -> [CGFloat] {
        var groups: [[CGFloat]] = []
        for value in values.sorted() {
            if let last = groups.last?.last, value - last <= tolerance {
                groups[groups.count - 1].append(value)
            } else {
                groups.append([value])
            }
        }
        return groups.map { $0.reduce(0, +) / CGFloat($0.count) }
    }

    /// 在 position 这条线上、start 到 end 这一段，有没有线（盖住六成以上算有）。
    private func edgeRule(_ rules: [PDFWordRule], vertical: Bool, at position: CGFloat, from start: CGFloat, to end: CGFloat) -> PDFWordRule? {
        let length = end - start
        guard length > 0.5 else { return nil }
        var spans: [(CGFloat, CGFloat)] = []
        var sample: PDFWordRule?
        for rule in rules {
            let offset = vertical ? rule.rect.midX : rule.rect.midY
            guard abs(offset - position) <= 3 else { continue }
            let low = max(vertical ? rule.rect.minY : rule.rect.minX, start)
            let high = min(vertical ? rule.rect.maxY : rule.rect.maxX, end)
            guard high > low else { continue }
            spans.append((low, high))
            if sample == nil { sample = rule }
        }
        guard let sample else { return nil }
        spans.sort { $0.0 < $1.0 }
        var covered: CGFloat = 0, reach = start
        for (low, high) in spans where high > reach {
            covered += high - max(low, reach)
            reach = high
        }
        return covered >= length * 0.6 ? sample : nil
    }

    private func border(_ rule: PDFWordRule) -> DocxBorder {
        DocxBorder(width: max(0.25, min(rule.rect.width, rule.rect.height)), color: rule.color)
    }

    /// 格子的底色：一块底色盖住这格八成以上。
    private mutating func cellShading(_ rect: CGRect) -> String? {
        for (index, fill) in page.fills.enumerated() where fill.rect.pdfWordArea < pageArea * 0.5 {
            let overlap = fill.rect.intersection(rect).pdfWordArea
            if overlap >= rect.pdfWordArea * 0.8 {
                usedFills.insert(index)
                return fill.color
            }
        }
        return nil
    }

    private mutating func buildGridTable(_ grid: Grid) -> Bool {
        var xs = grid.xs
        let ys = grid.ys
        let inside = glyphs.indices.filter { !consumed.contains($0) && grid.rect.contains(glyphs[$0].rect.center) }
        // 只有外框和横线、没有中间竖线，字却分成几列：按字的空隙分列。
        var textColumns = false
        if xs.count == 2, inside.count > 0 {
            let rows = textRows(inside.map { glyphs[$0] })
            if rows.filter({ $0.segments.count >= 2 }).count >= 2,
               let columns = columnBoundaries(rows, rect: grid.rect, size: medianSize(inside.map { glyphs[$0] })) {
                xs = columns.boundaries
                textColumns = true
            }
        }
        let rowCount = ys.count - 1, columnCount = xs.count - 1
        guard rowCount >= 1, columnCount >= 1 else { return false }
        func verticalEdge(_ row0: Int, _ row1: Int, _ column: Int) -> PDFWordRule? {
            edgeRule(grid.vertical, vertical: true, at: xs[column], from: ys[row0], to: ys[row1 + 1])
        }
        func horizontalEdge(_ row: Int, _ column0: Int, _ column1: Int) -> PDFWordRule? {
            edgeRule(grid.horizontal, vertical: false, at: ys[row], from: xs[column0], to: xs[column1 + 1])
        }
        func splitsColumns(_ row: Int, _ column: Int) -> Bool {
            column <= 0 || column >= columnCount || textColumns || verticalEdge(row, row, column) != nil
        }
        func splitsRows(_ row: Int, _ column: Int) -> Bool {
            row <= 0 || row >= rowCount || horizontalEdge(row, column, column) != nil
        }
        struct Region { var row0: Int, column0: Int, row1: Int, column1: Int }
        var owner = Array(repeating: Array(repeating: -1, count: columnCount), count: rowCount)
        var regions: [Region] = []
        for row in 0..<rowCount {
            for column in 0..<columnCount where owner[row][column] < 0 {
                var column1 = column
                while column1 + 1 < columnCount, owner[row][column1 + 1] < 0, !splitsColumns(row, column1 + 1) { column1 += 1 }
                var row1 = row
                grow: while row1 + 1 < rowCount {
                    let next = row1 + 1
                    for c in column...column1 where owner[next][c] >= 0 || splitsRows(next, c) { break grow }
                    if column1 > column {
                        for c in (column + 1)...column1 where splitsColumns(next, c) { break grow }
                    }
                    // 下一行往左右还连着别的格：合并出来就不是方的了，停。
                    if !splitsColumns(next, column) || !splitsColumns(next, column1 + 1) { break grow }
                    row1 = next
                }
                for r in row...row1 { for c in column...column1 { owner[r][c] = regions.count } }
                regions.append(Region(row0: row, column0: column, row1: row1, column1: column1))
            }
        }
        var table = DocxTable()
        table.columnWidths = (0..<columnCount).map { xs[$0 + 1] - xs[$0] }
        var contents: [Int: (paragraphs: [DocxParagraph], align: String, shading: String?)] = [:]
        for (number, region) in regions.enumerated() {
            let cellRect = CGRect(x: xs[region.column0], y: ys[region.row0],
                                  width: xs[region.column1 + 1] - xs[region.column0], height: ys[region.row1 + 1] - ys[region.row0])
            let members = inside.filter { !consumed.contains($0) && cellRect.contains(glyphs[$0].rect.center) }
            consumed.formUnion(members)
            let cell = cellParagraphs(members.map { glyphs[$0] }, rect: cellRect, forced: nil)
            contents[number] = (cell.paragraphs, cell.align, cellShading(cellRect))
        }
        for row in 0..<rowCount {
            var tableRow = DocxTableRow()
            tableRow.height = ys[row + 1] - ys[row]
            var column = 0
            while column < columnCount {
                let number = owner[row][column]
                let region = regions[number]
                var cell = DocxTableCell()
                cell.gridSpan = region.column1 - region.column0 + 1
                if region.row1 > region.row0 { cell.verticalMergeStart = row == region.row0 }
                cell.borderLeft = verticalEdge(row, row, region.column0).map(border)
                cell.borderRight = verticalEdge(row, row, region.column1 + 1).map(border)
                if row == region.row0 { cell.borderTop = horizontalEdge(row, region.column0, region.column1).map(border) }
                if row == region.row1 { cell.borderBottom = horizontalEdge(row + 1, region.column0, region.column1).map(border) }
                let content = contents[number]
                cell.shading = content?.shading
                if row == region.row0 {
                    cell.paragraphs = content?.paragraphs ?? []
                    cell.verticalAlign = content?.align ?? "top"
                }
                tableRow.cells.append(cell)
                column = region.column1 + 1
            }
            table.rows.append(tableRow)
        }
        items.append(PDFWordItem(kind: .table(table), rect: grid.rect))
        return true
    }

    /// 一格里的字排成段落，顺便看是靠上、居中还是靠下。
    private mutating func cellParagraphs(_ cellGlyphs: [PDFWordGlyph], rect: CGRect, forced: DocxAlignment?) -> (paragraphs: [DocxParagraph], align: String) {
        guard !cellGlyphs.isEmpty else { return ([], "top") }
        let rows = makeRows(PDFWordLayout.buildLines(cellGlyphs))
        var cursor = rect.minY
        let built = paragraphs(rows, left: rect.minX + 2.85, right: rect.maxX - 2.85, cursor: &cursor, inCell: true, forced: forced)
        var paragraphs = built.paragraphs
        guard let top = built.top, !paragraphs.isEmpty else { return (paragraphs, "top") }
        let topGap = top - rect.minY, bottomGap = rect.maxY - cursor
        if topGap > 2, abs(topGap - bottomGap) <= max(2, (topGap + bottomGap) * 0.3) {
            paragraphs[0].spaceBefore = 0
            return (paragraphs, "center")
        }
        if bottomGap < 1.5, topGap > 4 {
            paragraphs[0].spaceBefore = 0
            return (paragraphs, "bottom")
        }
        return (paragraphs, "top")
    }

    // MARK: - 没有竖线的表格（三线表、对齐的表格）

    private struct TextRow {
        var segments: [[PDFWordGlyph]]
        var rect: CGRect
        var center: CGFloat
    }

    private func segmentRect(_ segment: [PDFWordGlyph]) -> CGRect {
        segment.dropFirst().reduce(segment[0].rect) { $0.union($1.rect) }
    }

    private func medianSize(_ list: [PDFWordGlyph]) -> CGFloat {
        pdfWordMedian(list.map(\.size)) ?? stats.bodySize
    }

    /// 字 → 一行一行，每行按大空隙（1.2 个字以上）拆成几段。
    private func textRows(_ list: [PDFWordGlyph]) -> [TextRow] {
        let rows = makeRows(PDFWordLayout.buildLines(list))
        return rows.map { row in
            let ordered = row.lines.flatMap(\.glyphs).sorted { $0.rect.minX < $1.rect.minX }
            var segments: [[PDFWordGlyph]] = []
            for glyph in ordered {
                if let last = segments.last?.last, glyph.rect.minX - last.rect.maxX <= max(last.size, glyph.size) * 1.2 {
                    segments[segments.count - 1].append(glyph)
                } else {
                    segments.append([glyph])
                }
            }
            return TextRow(segments: segments, rect: row.rect, center: row.center)
        }
    }

    /// 按各行字之间都空着的竖条分列。返回列边界（含左右两边）和每列的对齐。
    private func columnBoundaries(_ rows: [TextRow], rect: CGRect, size: CGFloat) -> (boundaries: [CGFloat], alignments: [DocxAlignment])? {
        let width = rect.width
        guard width > 4 else { return nil }
        let count = Int(width.rounded(.up)) + 2
        var cover = [Int](repeating: 0, count: count)
        let all = rows.flatMap { $0.segments.map { segmentRect($0) } }
        for segment in all where segment.width < width * 0.5 || rows.count <= 2 {
            let a = max(0, Int((segment.minX - rect.minX).rounded(.down)))
            let b = min(count - 1, Int((segment.maxX - rect.minX).rounded(.up)))
            if a <= b { for x in a...b { cover[x] += 1 } }
        }
        guard let first = cover.firstIndex(where: { $0 > 0 }), let last = cover.lastIndex(where: { $0 > 0 }) else { return nil }
        var gaps: [(CGFloat, CGFloat)] = []
        var x = first
        while x <= last {
            if cover[x] == 0 {
                let start = x
                while x <= last, cover[x] == 0 { x += 1 }
                if CGFloat(x - start) >= max(3, size * 0.5) { gaps.append((rect.minX + CGFloat(start), rect.minX + CGFloat(x))) }
            } else {
                x += 1
            }
        }
        guard !gaps.isEmpty else { return nil }
        var boundaries = [rect.minX] + gaps.map { ($0.0 + $0.1) / 2 } + [rect.maxX]
        // 每列的对齐：左边齐、右边齐还是中间齐（看这一列里只占一列的那些段）。
        var alignments: [DocxAlignment] = []
        var lefts: [[CGFloat]] = Array(repeating: [], count: boundaries.count - 1)
        var rights = lefts, middles = lefts
        for segment in all {
            guard let column = boundaries.indices.dropLast().first(where: { segment.midX >= boundaries[$0] && segment.midX < boundaries[$0 + 1] }) else { continue }
            guard segment.maxX <= boundaries[column + 1] + 1, segment.minX >= boundaries[column] - 1 else { continue }
            lefts[column].append(segment.minX); rights[column].append(segment.maxX); middles[column].append(segment.midX)
        }
        for column in 0..<(boundaries.count - 1) {
            func spread(_ values: [CGFloat]) -> CGFloat { (values.max() ?? 0) - (values.min() ?? 0) }
            let l = spread(lefts[column]), r = spread(rights[column]), m = spread(middles[column])
            if lefts[column].count < 2 || l <= 2 || (l <= r && l <= m) { alignments.append(.left) }
            else if r <= m { alignments.append(.right) }
            else { alignments.append(.center) }
        }
        // 边界挪到字边上（留出格子边距），这样 Word 里字的位置和原来一样。
        for (offset, gap) in gaps.enumerated() {
            let index = offset + 1
            if alignments[index] == .left, let minLeft = lefts[index].min() {
                boundaries[index] = min(max(minLeft - 3, gap.0), gap.1)
            } else if alignments[index - 1] == .right, let maxRight = rights[index - 1].max() {
                boundaries[index] = min(max(maxRight + 3, gap.0), gap.1)
            }
        }
        return (boundaries, alignments)
    }

    private struct OpenTable {
        var rect: CGRect
        var rules: [PDFWordRule]
    }

    /// 三线表：几条一样长的横线（左右两头对齐），中间的字每行分成几段。
    private mutating func findOpenTables() -> [OpenTable] {
        let rules = page.rules
        let candidates = rules.indices.filter { index in
            !usedRules.contains(index) && rules[index].isHorizontal && rules[index].rect.height <= 3 && rules[index].rect.width >= 40
                && !occupied.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(rules[index].rect) })
        }
        let groups = pdfWordClusters(candidates.count) { a, b in
            let r = rules[candidates[a]].rect, s = rules[candidates[b]].rect
            return abs(r.minX - s.minX) <= 4 && abs(r.maxX - s.maxX) <= 4
        }
        var result: [OpenTable] = []
        for group in groups {
            let members = group.map { candidates[$0] }.sorted { rules[$0].rect.midY < rules[$1].rect.midY }
            guard members.count >= 2 else { continue }
            var start = 0
            while start < members.count - 1 {
                var best: Int?
                for end in (start + 1)..<members.count {
                    if rules[members[end]].rect.midY - rules[members[end - 1]].rect.midY > page.size.height * 0.45 { break }
                    if openTableValid(members[start...end].map { rules[$0] }) {
                        best = end
                    } else if best != nil {
                        break
                    }
                }
                if let best {
                    let chosen = members[start...best].map { rules[$0] }
                    let rect = openRect(chosen)
                    usedRules.formUnion(members[start...best])
                    // 表里面的短横线（只管几列的分隔线）也算这张表的。
                    var tableRules = chosen
                    for (index, rule) in rules.enumerated() where !usedRules.contains(index) && rule.isHorizontal && rule.rect.height <= 3
                        && rect.insetBy(dx: -2, dy: -2).contains(rule.rect) {
                        usedRules.insert(index)
                        tableRules.append(rule)
                    }
                    result.append(OpenTable(rect: rect, rules: tableRules))
                    occupied.append(rect)
                    start = best + 1
                } else {
                    start += 1
                }
            }
        }
        return result
    }

    private func openRect(_ rules: [PDFWordRule]) -> CGRect {
        let minX = rules.map(\.rect.minX).min() ?? 0, maxX = rules.map(\.rect.maxX).max() ?? 0
        let minY = rules.map(\.rect.midY).min() ?? 0, maxY = rules.map(\.rect.midY).max() ?? 0
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func openTableValid(_ rules: [PDFWordRule]) -> Bool {
        let rect = openRect(rules)
        guard rect.height >= 8 else { return false }
        let inside = glyphs.indices.filter { !consumed.contains($0) && rect.insetBy(dx: -2, dy: 0).contains(glyphs[$0].rect.center) }.map { glyphs[$0] }
        guard inside.count >= 4 else { return false }
        let rows = textRows(inside)
        guard rows.count >= 2 else { return false }
        let multi = rows.filter { $0.segments.count >= 2 }.count
        guard multi >= max(2, (rows.count + 1) / 2) else { return false }
        return columnBoundaries(rows, rect: rect, size: medianSize(inside)) != nil
    }

    private mutating func buildOpenTable(_ open: OpenTable) -> Bool {
        let members = glyphs.indices.filter { !consumed.contains($0) && open.rect.insetBy(dx: -2, dy: 0).contains(glyphs[$0].rect.center) }
        guard let table = makeTextTable(members.map { glyphs[$0] }, rect: open.rect, rules: open.rules) else { return false }
        consumed.formUnion(members)
        items.append(PDFWordItem(kind: .table(table), rect: open.rect))
        return true
    }

    /// 没竖线的表：按字分列分行；横线（有的话）放成格子的上下边框。
    private mutating func makeTextTable(_ list: [PDFWordGlyph], rect: CGRect, rules: [PDFWordRule]) -> DocxTable? {
        guard !list.isEmpty else { return nil }
        let size = medianSize(list)
        var rows = textRows(list)
        guard rows.count >= 1, let columns = columnBoundaries(rows, rect: rect, size: size) else { return nil }
        let xs = columns.boundaries
        let columnCount = xs.count - 1
        func columnSpan(_ segment: CGRect) -> ClosedRange<Int> {
            let touched = (0..<columnCount).filter { min(segment.maxX, xs[$0 + 1]) - max(segment.minX, xs[$0]) > 1 }
            if let first = touched.first, let last = touched.last { return first...last }
            let nearest = (0..<columnCount).min { abs((xs[$0] + xs[$0 + 1]) / 2 - segment.midX) < abs((xs[$1] + xs[$1 + 1]) / 2 - segment.midX) } ?? 0
            return nearest...nearest
        }
        // 一格里折成两行的：下一行第一列空着、挨得很近，并到上一行。
        let gaps = zip(rows.dropFirst(), rows).map { $0.center - $1.center }
        let typicalGap = pdfWordMedian(gaps) ?? size * 2
        var merged: [TextRow] = []
        for row in rows {
            if var last = merged.last, typicalGap > size * 1.6, row.center - last.center < size * 1.35,
               let firstSpan = row.segments.first.map({ columnSpan(segmentRect($0)) }), firstSpan.lowerBound > 0,
               let lastFirst = last.segments.first.map({ columnSpan(segmentRect($0)) }), lastFirst.lowerBound == 0 {
                last.segments += row.segments
                last.rect = last.rect.union(row.rect)
                merged[merged.count - 1] = last
            } else {
                merged.append(row)
            }
        }
        rows = merged
        // 行的边界：两行之间有横线就用线的位置，没有就取中间。
        let horizontal = rules.filter(\.isHorizontal)
        var ys: [CGFloat] = [rect.minY]
        for index in 1..<max(1, rows.count) {
            let above = rows[index - 1].rect.maxY, below = rows[index].rect.minY
            if let rule = horizontal.first(where: { $0.rect.midY >= above - 1 && $0.rect.midY <= below + 1 }) {
                ys.append(rule.rect.midY)
            } else {
                ys.append((above + below) / 2)
            }
        }
        ys.append(max(rect.maxY, (rows.last?.rect.maxY ?? rect.maxY) + 1))
        func ruleAt(_ y: CGFloat, _ column0: Int, _ column1: Int) -> DocxBorder? {
            edgeRule(horizontal, vertical: false, at: y, from: xs[column0], to: xs[column1 + 1]).map(border)
        }
        var table = DocxTable()
        table.columnWidths = (0..<columnCount).map { xs[$0 + 1] - xs[$0] }
        for (index, row) in rows.enumerated() {
            var tableRow = DocxTableRow()
            tableRow.height = ys[index + 1] - ys[index]
            // 每段放进它占的那几列；同一列里有两段就拼在一起。
            var starts: [Int: (span: ClosedRange<Int>, glyphs: [PDFWordGlyph])] = [:]
            var covered = Set<Int>()
            for segment in row.segments {
                var span = columnSpan(segmentRect(segment))
                if let existing = starts.first(where: { $0.value.span.overlaps(span) }) {
                    span = min(existing.value.span.lowerBound, span.lowerBound)...max(existing.value.span.upperBound, span.upperBound)
                    starts[existing.key] = nil
                    starts[span.lowerBound] = (span, existing.value.glyphs + segment)
                } else {
                    starts[span.lowerBound] = (span, segment)
                }
            }
            for entry in starts.values { covered.formUnion(entry.span) }
            var column = 0
            while column < columnCount {
                var cell = DocxTableCell()
                let cellTop = ys[index], cellBottom = ys[index + 1]
                if let entry = starts[column] {
                    cell.gridSpan = entry.span.count
                    let cellRect = CGRect(x: xs[column], y: cellTop, width: xs[entry.span.upperBound + 1] - xs[column], height: cellBottom - cellTop)
                    let forced: DocxAlignment = entry.span.count > 1 ? .center : columns.alignments[column]
                    let content = cellParagraphs(entry.glyphs, rect: cellRect, forced: forced)
                    cell.paragraphs = content.paragraphs
                    cell.verticalAlign = content.align
                    cell.shading = cellShading(cellRect)
                    cell.borderTop = ruleAt(cellTop, column, entry.span.upperBound)
                    cell.borderBottom = ruleAt(cellBottom, column, entry.span.upperBound)
                    column = entry.span.upperBound + 1
                } else {
                    cell.borderTop = ruleAt(cellTop, column, column)
                    cell.borderBottom = ruleAt(cellBottom, column, column)
                    cell.shading = cellShading(CGRect(x: xs[column], y: cellTop, width: xs[column + 1] - xs[column], height: cellBottom - cellTop))
                    column += 1
                }
                tableRow.cells.append(cell)
            }
            table.rows.append(tableRow)
        }
        return table
    }

    // MARK: - 图表（画出来的图）

    private mutating func findFigures(report: inout PDFWordReport) {
        var elements: [(rect: CGRect, isFill: Bool, index: Int)] = []
        for (index, rect) in page.drawings.enumerated()
        where !occupied.contains(where: { $0.insetBy(dx: -1, dy: -1).contains(rect) }) {
            elements.append((rect, false, index))
        }
        for (index, fill) in page.fills.enumerated()
        where fill.rect.pdfWordArea < pageArea * 0.5 && !occupied.contains(where: { $0.intersects(fill.rect) }) {
            // 底下压着字的是文字底色，不是图。
            if !glyphs.contains(where: { fill.rect.contains($0.rect.center) }) { elements.append((fill.rect, true, index)) }
        }
        guard !elements.isEmpty else { return }
        let groups = pdfWordClusters(elements.count) { a, b in
            elements[a].rect.insetBy(dx: -6, dy: -6).intersects(elements[b].rect.insetBy(dx: -6, dy: -6))
        }
        for group in groups {
            var bounds = group.dropFirst().reduce(elements[group[0]].rect) { $0.union(elements[$1].rect) }
            // 太小、太细的（项目符号圆点、装饰小线条）不当图。
            guard bounds.width >= 12, bounds.height >= 12, bounds.pdfWordArea >= 300 else { continue }
            // 碰到的线也算进来（坐标轴、刻度、边框）。
            var ruleMembers: [Int] = []
            var grew = true
            while grew {
                grew = false
                for (index, rule) in page.rules.enumerated() where !usedRules.contains(index) && !ruleMembers.contains(index)
                    && bounds.insetBy(dx: -2, dy: -2).intersects(rule.rect) {
                    ruleMembers.append(index)
                    bounds = bounds.union(rule.rect)
                    grew = true
                }
            }
            let near = glyphs.indices.filter { !consumed.contains($0) && bounds.insetBy(dx: -40, dy: -40).contains(glyphs[$0].rect.center) }
            let nearLines = PDFWordLayout.buildLines(near.map { glyphs[$0] })
            let insideLines = nearLines.filter { bounds.insetBy(dx: -2, dy: -2).contains($0.rect.center) }
            // 框里是一大片正文（圆角框、带底色的说明框）：不当图，字照常排。
            let long = insideLines.filter { $0.rect.width > bounds.width * 0.5 && $0.glyphs.count > 15 }.count
            if insideLines.count >= 3, long * 2 >= insideLines.count {
                for member in group where !elements[member].isFill { usedDrawings.insert(elements[member].index) }
                continue
            }
            // 图外边紧挨着的短标注（刻度数字、图例、轴名）也截进去；长的（图题、正文）不要。
            for line in nearLines where !bounds.contains(line.rect.center) {
                let reach = bounds.insetBy(dx: -line.size * 1.2, dy: -line.size * 1.2)
                if reach.intersects(line.rect), line.rect.width < bounds.width * 0.4, line.glyphs.count <= 25, !isCaption(line) {
                    bounds = bounds.union(line.rect)
                }
            }
            let cropRect = bounds.insetBy(dx: -1.5, dy: -1.5).intersection(pageRect)
            guard !cropRect.isNull, let data = crop(cropRect) else { continue }
            for index in glyphs.indices where !consumed.contains(index) && cropRect.contains(glyphs[index].rect.center) { consumed.insert(index) }
            for member in group {
                if elements[member].isFill { usedFills.insert(elements[member].index) } else { usedDrawings.insert(elements[member].index) }
            }
            usedRules.formUnion(ruleMembers)
            occupied.append(cropRect)
            items.append(PDFWordItem(kind: .image(DocxImage(data: data, format: "png", width: cropRect.width, height: cropRect.height,
                                                            description: "图")), rect: cropRect))
            report.figureImageCount += 1
        }
    }

    private static let captionPattern = try? NSRegularExpression(pattern: "^\\s*(图|表|Figure|Fig\\.|Table|Chart)\\s*[0-9一二三四五六七八九十]", options: [.caseInsensitive])

    /// 图题、表题（"图 1 ……"）：留成文字，不截进图里。
    private func isCaption(_ line: PDFWordLine) -> Bool {
        let text = line.text
        return Self.captionPattern?.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    // MARK: - 图片

    private mutating func placePictures(report: inout PDFWordReport) {
        for picture in page.pictures {
            let rect = picture.rect
            let visible = rect.intersection(pageRect)
            guard !visible.isNull, visible.width >= 2, visible.height >= 2 else { continue }
            // 已经截进图表里的不重复放。
            if occupied.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(visible) }) { continue }
            if picture.rendered {
                for index in glyphs.indices where !consumed.contains(index) && visible.contains(glyphs[index].rect.center) { consumed.insert(index) }
            }
            let image = DocxImage(data: picture.data, format: picture.format, width: rect.width, height: rect.height, description: "图片")
            if visible != rect {
                // 超出纸边的：按原位置浮动（嵌在行里放不下）。
                var floating = image
                floating.pageOffset = rect.origin
                floats.append(floating)
            } else {
                items.append(PDFWordItem(kind: .image(image), rect: rect))
            }
            report.imageCount += 1
        }
    }

    // MARK: - 下划线、删除线、底色、圆点、填空横线

    private mutating func decorate() {
        // 画出来的小圆点、小方块，右边紧挨着字 → "•"。
        var markers: [(rect: CGRect, color: String?, drawing: Int?, fill: Int?)] = []
        for (index, rect) in page.drawings.enumerated() where !usedDrawings.contains(index) { markers.append((rect, nil, index, nil)) }
        for (index, fill) in page.fills.enumerated() where !usedFills.contains(index) { markers.append((fill.rect, fill.color, nil, index)) }
        for marker in markers {
            let rect = marker.rect
            guard rect.width <= 9, rect.height <= 9, rect.width >= 1.5, rect.height >= 1.5,
                  max(rect.width, rect.height) / min(rect.width, rect.height) < 1.8 else { continue }
            let neighbor = glyphs.indices.filter { index in
                guard !consumed.contains(index) else { return false }
                let r = glyphs[index].rect
                return abs(r.midY - rect.midY) < r.height * 0.5 && r.minX > rect.maxX - 0.5 && r.minX - rect.maxX < max(glyphs[index].size * 3, 12)
            }.min { glyphs[$0].rect.minX < glyphs[$1].rect.minX }
            guard let neighbor else { continue }
            let near = glyphs[neighbor]
            glyphs.append(PDFWordGlyph(text: "•", rect: CGRect(x: rect.minX, y: near.rect.minY, width: max(rect.width, near.size * 0.4), height: near.rect.height),
                                       fontName: near.fontName, size: near.size, bold: false, italic: false,
                                       color: marker.color.flatMap { $0 == "000000" ? nil : $0 }, index: -1, spaceBefore: false, isMath: false))
            if let drawing = marker.drawing { usedDrawings.insert(drawing) }
            if let fill = marker.fill { usedFills.insert(fill) }
        }
        // 横线：压在字底下 = 下划线，穿过字中间 = 删除线，挨着字后面空着 = 填空线。
        for (index, rule) in page.rules.enumerated() where !usedRules.contains(index) && rule.isHorizontal && rule.rect.height <= 2.2 {
            if occupied.contains(where: { $0.insetBy(dx: -1, dy: -1).contains(rule.rect) }) { usedRules.insert(index); continue }
            var under: [Int] = [], strike: [Int] = []
            let y = rule.rect.midY
            for g in glyphs.indices where !consumed.contains(g) {
                let r = glyphs[g].rect, size = glyphs[g].size
                // 下划线遇到 g、j、p 这类往下伸的字会断开：两头各放宽 2.5 磅，断口里的字也算。
                guard r.midX >= rule.rect.minX - 2.5, r.midX <= rule.rect.maxX + 2.5 else { continue }
                if y >= r.maxY - 0.38 * size, y <= r.maxY + 0.3 * size {
                    under.append(g)
                } else if y >= r.minY + r.height * 0.3, y <= r.minY + r.height * 0.75 {
                    strike.append(g)
                }
            }
            func span(_ list: [Int]) -> CGFloat {
                guard let a = list.map({ glyphs[$0].rect.minX }).min(), let b = list.map({ glyphs[$0].rect.maxX }).max() else { return 0 }
                return b - a
            }
            if !under.isEmpty, span(under) >= rule.rect.width * 0.4 {
                for g in under { glyphs[g].underline = true }
                usedRules.insert(index)
                continue
            }
            if !strike.isEmpty, span(strike) >= rule.rect.width * 0.4 {
                for g in strike { glyphs[g].strike = true }
                usedRules.insert(index)
                continue
            }
            guard under.isEmpty, strike.isEmpty, rule.rect.width < page.size.width * 0.6, rule.rect.width >= 6 else { continue }
            let neighbor = glyphs.indices.filter { g in
                guard !consumed.contains(g) else { return false }
                let r = glyphs[g].rect, size = glyphs[g].size
                guard y >= r.maxY - 0.5 * size, y <= r.maxY + 0.35 * size else { return false }
                return min(abs(r.minX - rule.rect.maxX), abs(rule.rect.minX - r.maxX)) <= size * 4
            }.first
            if let neighbor {
                let near = glyphs[neighbor]
                // 空格用 Times New Roman（一个空格四分之一个字宽），按线的长短补够。
                let count = max(1, Int((rule.rect.width / (near.size * 0.25)).rounded()))
                var blank = PDFWordGlyph(text: String(repeating: "\u{00A0}", count: count),
                                         rect: CGRect(x: rule.rect.minX, y: near.rect.minY, width: rule.rect.width, height: near.rect.height),
                                         fontName: "Times New Roman", size: near.size, bold: false, italic: false, color: nil,
                                         index: -1, spaceBefore: false, isMath: false)
                blank.underline = true
                glyphs.append(blank)
                usedRules.insert(index)
            }
        }
        // 底色：字底下的小块 = 文字底色；包着几行字的大块 = 段落底色。
        for (index, fill) in page.fills.enumerated() where !usedFills.contains(index) {
            if fill.rect.pdfWordArea > pageArea * 0.5 { usedFills.insert(index); continue }
            if occupied.contains(where: { $0.insetBy(dx: -1, dy: -1).contains(fill.rect) }) { continue }
            let inside = glyphs.indices.filter { !consumed.contains($0) && fill.rect.contains(glyphs[$0].rect.center) }
            guard !inside.isEmpty else { continue }
            let tallest = inside.map { glyphs[$0].rect.height }.max() ?? 0
            if fill.rect.height <= tallest * 2.2 {
                for g in inside { glyphs[g].shading = fill.color }
            } else {
                boxFills.append(fill)
            }
            usedFills.insert(index)
        }
    }

    // MARK: - 公式

    private func mathShare(_ line: PDFWordLine) -> CGFloat {
        let math = line.glyphs.filter { $0.isMath || ["=", "+", "<", ">", "^", "|"].contains($0.text) }.count
        return CGFloat(math) / CGFloat(max(1, line.glyphs.count))
    }

    private func wideShare(_ line: PDFWordLine) -> CGFloat {
        let wide = line.glyphs.filter { $0.text.first.map(PDFWordLayout.isWide) ?? false }.count
        return CGFloat(wide) / CGFloat(max(1, line.glyphs.count))
    }

    /// 单独成行的公式（数学字占一半以上）：连同上下的分子分母、上下标、分数线、根号一起截成图。
    private mutating func findFormulas(_ lines: [PDFWordLine], report: inout PDFWordReport) -> Set<Int> {
        var taken = Set<Int>()
        let contentWidth = lines.reduce(CGRect.null) { $0.union($1.rect) }.width
        // "=====" "-----" 这种一串同样的符号是分隔线，不是公式。
        func varied(_ line: PDFWordLine) -> Bool {
            var counts: [String: Int] = [:]
            for glyph in line.glyphs { counts[glyph.text, default: 0] += 1 }
            return counts.count >= 3 && (counts.values.max() ?? 0) * 10 < line.glyphs.count * 6
        }
        for seed in lines.indices where !taken.contains(seed) && mathShare(lines[seed]) >= 0.5 && wideShare(lines[seed]) < 0.3 && varied(lines[seed]) {
            var group: Set<Int> = [seed]
            var bounds = lines[seed].rect
            var changed = true
            while changed {
                changed = false
                for (index, line) in lines.enumerated() where !group.contains(index) && !taken.contains(index) {
                    let reach = bounds.insetBy(dx: -2, dy: -max(2, line.size * 0.6))
                    guard reach.intersects(line.rect), wideShare(line) < 0.3 else { continue }
                    let small = line.size <= stats.bodySize * 0.85 || line.glyphs.count <= 4
                    let sameRow = line.rect.midY > bounds.minY && line.rect.midY < bounds.maxY
                    guard mathShare(line) >= 0.15 || small || (sameRow && line.glyphs.count <= 8) else { continue }
                    group.insert(index)
                    bounds = bounds.union(line.rect)
                    changed = true
                }
            }
            let glyphCount = group.reduce(0) { $0 + lines[$1].glyphs.count }
            guard glyphCount >= 2 else { continue }
            // 同一行右边的公式编号"(1)"一起截进去（单独留着会跟公式图并排，排不好）。
            for (index, line) in lines.enumerated() where !group.contains(index) && !taken.contains(index)
                && line.rect.midY > bounds.minY && line.rect.midY < bounds.maxY && line.glyphs.count <= 8
                && line.text.range(of: "^[(（][0-9A-Za-z.\\-–]+[)）]$", options: .regularExpression) != nil {
                group.insert(index)
                bounds = bounds.union(line.rect)
            }
            // 正文里夹着的一整行（很宽、数学字不算多）不截。
            if group.count == 1, contentWidth > 0, lines[seed].rect.width > contentWidth * 0.75, mathShare(lines[seed]) < 0.7 { continue }
            var ruleMembers: [Int] = [], drawingMembers: [Int] = []
            for (index, rule) in page.rules.enumerated() where !usedRules.contains(index)
                && bounds.insetBy(dx: -1, dy: -3).intersects(rule.rect) && rule.rect.width < bounds.width + 4 {
                ruleMembers.append(index)
                bounds = bounds.union(rule.rect)
            }
            for (index, rect) in page.drawings.enumerated() where !usedDrawings.contains(index)
                && bounds.insetBy(dx: -1, dy: -3).intersects(rect) && rect.width < bounds.width + 10 {
                drawingMembers.append(index)
                bounds = bounds.union(rect)
            }
            let cropRect = bounds.insetBy(dx: -1.5, dy: -1.5).intersection(pageRect)
            guard !cropRect.isNull, let data = crop(cropRect) else { continue }
            taken.formUnion(group)
            usedRules.formUnion(ruleMembers)
            usedDrawings.formUnion(drawingMembers)
            items.append(PDFWordItem(kind: .image(DocxImage(data: data, format: "png", width: cropRect.width, height: cropRect.height,
                                                            description: "公式")), rect: cropRect))
            report.formulaImageCount += 1
        }
        return taken
    }

    // MARK: - 单独的横线（分隔线、脚注线）

    private mutating func addStandaloneRules() {
        for (index, rule) in page.rules.enumerated() where !usedRules.contains(index) && rule.isHorizontal && rule.rect.width >= 20 {
            if occupied.contains(where: { $0.insetBy(dx: -1, dy: -1).contains(rule.rect) }) { continue }
            usedRules.insert(index)
            items.append(PDFWordItem(kind: .rule(border(rule)), rect: rule.rect))
        }
    }

    // MARK: - 截图

    private mutating func crop(_ rect: CGRect) -> Data? {
        guard let pdfPage else { return nil }
        let clipped = rect.intersection(pageRect)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
        if pageImage == nil {
            pageImageScale = min(220.0 / 72.0, 3_200 / max(page.size.width, page.size.height))
            pageImage = PDFWordRender.render(page: pdfPage, scale: pageImageScale)
        }
        guard let pageImage else { return nil }
        let pixel = CGRect(x: clipped.minX * pageImageScale, y: clipped.minY * pageImageScale,
                           width: clipped.width * pageImageScale, height: clipped.height * pageImageScale).integral
        guard let cropped = pageImage.cropping(to: pixel) else { return nil }
        return PDFWordRender.pngData(cropped)
    }

    private func baseSection() -> DocxSection {
        var section = DocxSection()
        section.pageWidth = page.size.width
        section.pageHeight = page.size.height
        return section
    }

    /// 整页一张图：按页面位置浮动在一个空段落上（不占行，不会多出空白页）。
    private mutating func wholePageImage() {
        var section = baseSection()
        section.marginTop = 36; section.marginBottom = 36; section.marginLeft = 36; section.marginRight = 36
        var paragraph = DocxParagraph()
        paragraph.exactLineHeight = 1
        if let data = crop(pageRect) {
            paragraph.inlines = [.image(DocxImage(data: data, format: "png", width: page.size.width, height: page.size.height,
                                                  pageOffset: .zero, description: "第 \(page.index + 1) 页"))]
        }
        sections = [([.paragraph(paragraph)], section)]
    }

    /// 扫描页：认出来的字在前一页，原来的扫描图放在后面单独一页（位置、大小照原样）。
    private mutating func addScanImages() {
        guard !page.scanImages.isEmpty else { return }
        var section = baseSection()
        section.marginTop = 36; section.marginBottom = 36; section.marginLeft = 36; section.marginRight = 36
        var paragraph = DocxParagraph()
        paragraph.exactLineHeight = 1
        for picture in page.scanImages {
            paragraph.inlines.append(.image(DocxImage(data: picture.data, format: picture.format, width: picture.rect.width,
                                                      height: picture.rect.height, pageOffset: picture.rect.origin,
                                                      description: "第 \(page.index + 1) 页原图")))
        }
        sections.append(([.paragraph(paragraph)], section))
    }

    // MARK: - 排版：版心、分栏、每栏

    private struct Band {
        var items: [PDFWordItem]
        var multi: Bool
    }

    /// 这一页排好的东西（浮动图挑出来以后）、版心、分栏情况：几页共用一套页边距时要先知道。
    private var flow: [PDFWordItem] = []
    private var bands: [Band] = []
    private var gutters: [Gutter] = []
    private(set) var content: CGRect = .null
    /// 整页图、只剩扫描图的页：版面已经定了，不参加共用页边距。
    private var finished = false
    /// 不分栏、有正文：能和前后几页用同一套页边距（中间用分页，不用分节）。
    var sharesFrame: Bool { !finished && !bands.contains(where: \.multi) && !flow.isEmpty }
    /// 页眉页脚离纸边多远（这页有的话）。
    var headerTop: CGFloat? { removed.filter { $0.midY < page.size.height / 2 }.map(\.minY).min() }
    var footerBottom: CGFloat? { removed.filter { $0.midY >= page.size.height / 2 }.map(\.maxY).max().map { page.size.height - $0 } }

    private mutating func prepareLayout() {
        // 旁边有字（或者别的图）、或者字压在上面的图片：按页面位置浮动；其余的单独一段，放在原来的高度。
        for (position, item) in items.enumerated() {
            guard case .image(var image) = item.kind else { flow.append(item); continue }
            let r = item.rect
            var beside = false, under = false
            for (other, neighbor) in items.enumerated() where other != position {
                let o = neighbor.rect
                if case .line = neighbor.kind, r.contains(o.center) { under = true; continue }
                let overlap = min(o.maxY, r.maxY) - max(o.minY, r.minY)
                if overlap > min(o.height, r.height) * 0.5, o.maxX <= r.minX + 1 || o.minX >= r.maxX - 1 { beside = true }
            }
            if beside || under || r.pdfWordArea > pageArea * 0.5 {
                image.pageOffset = r.origin
                image.behindText = under || r.pdfWordArea > pageArea * 0.5
                floats.append(image)
            } else {
                flow.append(item)
            }
        }
        if flow.isEmpty, floats.isEmpty, !page.scanImages.isEmpty { finished = true; return }
        content = flow.reduce(CGRect.null) { $0.union($1.rect) }.intersection(pageRect)
        if content.isNull || content.width < 10 || content.height < 1 {
            content = pageRect.insetBy(dx: min(72, page.size.width * 0.12), dy: min(72, page.size.height * 0.1))
        }
        (bands, gutters) = makeBands(flow, content: content)
    }

    /// 排成 Word。frame：几页共用的版心（nil 就用这页自己的）；页眉页脚距离也是全文统一的。
    mutating func finish(frame shared: CGRect?, headerDistance: CGFloat?, footerDistance: CGFloat?, report: inout PDFWordReport) {
        defer { addScanImages() }
        guard !finished else { return }
        let frame = shared ?? content
        var section = baseSection()
        // 右边留一点余地（不到一个字宽）：Word 的字宽稍有出入也不会提前折行。
        let slack = min(stats.bodySize * 0.6, page.size.width * 0.015)
        section.marginLeft = max(0, frame.minX)
        section.marginRight = max(0, page.size.width - frame.maxX - slack)
        section.marginTop = max(0, frame.minY)
        section.marginBottom = max(0, page.size.height - frame.maxY - stats.bodySize * 1.5)
        if let headerDistance { section.headerDistance = max(0, headerDistance) }
        if let footerDistance { section.footerDistance = max(0, footerDistance) }
        // 这页自己的版心比共用的窄：段落、表格、图片按差值加缩进，位置不变。
        let shiftLeft = content.minX - frame.minX, shiftRight = frame.maxX - content.maxX

        var cursor = frame.minY
        var newSections: [(blocks: [DocxBlock], section: DocxSection)] = []
        for (number, band) in bands.enumerated() {
            var bandSection = section
            bandSection.startsNewPage = number == 0
            var blocks: [DocxBlock] = []
            if band.multi {
                // 栏：第一栏从版心左边起，栏和栏之间是原来的空白，最后一栏到版心右边（加余地）。
                var lefts = [content.minX] + gutters.map(\.upper)
                var rights = gutters.map(\.lower) + [content.maxX]
                for index in lefts.indices where index > 0 { lefts[index] = max(lefts[index], rights[index - 1] + 1) }
                rights[rights.count - 1] = max(rights[rights.count - 1], lefts[lefts.count - 1] + 10)
                var widths: [CGFloat] = [], gaps: [CGFloat] = []
                for index in lefts.indices {
                    if index < lefts.count - 1 {
                        let gap = lefts[index + 1] - rights[index]
                        let extra = min(slack, gap * 0.4)
                        widths.append(rights[index] - lefts[index] + extra)
                        gaps.append(gap - extra)
                    } else {
                        widths.append(content.maxX + slack - lefts[index])
                    }
                }
                bandSection.columns = widths
                bandSection.columnGaps = gaps
                var columns: [[PDFWordItem]] = Array(repeating: [], count: lefts.count)
                for item in band.items {
                    let column = gutters.filter { $0.mid < item.rect.midX }.count
                    columns[min(column, columns.count - 1)].append(item)
                }
                var bottom = cursor
                for (index, columnItems) in columns.enumerated() {
                    if index > 0 { blocks.append(.paragraph(DocxParagraph(inlines: [.columnBreak], exactLineHeight: 1))) }
                    var columnCursor = cursor
                    blocks += columnBlocks(columnItems, left: lefts[index], right: rights[index], cursor: &columnCursor)
                    bottom = max(bottom, columnCursor)
                }
                cursor = bottom
                if !report.columnPages.contains(page.index + 1) { report.columnPages.append(page.index + 1) }
            } else {
                blocks = columnBlocks(band.items, left: content.minX, right: content.maxX, cursor: &cursor)
                if shiftLeft > 0.5 || shiftRight > 0.5 { blocks = shifted(blocks, left: shiftLeft, right: shiftRight) }
            }
            if blocks.isEmpty { blocks = [.paragraph(DocxParagraph(exactLineHeight: 1))] }
            newSections.append((blocks, bandSection))
        }
        if newSections.isEmpty { newSections = [([.paragraph(DocxParagraph(exactLineHeight: 1))], section)] }
        // 浮动的图挂在这页第一段上（位置按页面算，挂哪段都一样，只要在这页）。
        if !floats.isEmpty {
            var blocks = newSections[0].blocks
            if case .paragraph(var first) = blocks[0] {
                first.inlines = floats.map { .image($0) } + first.inlines
                blocks[0] = .paragraph(first)
            } else {
                blocks.insert(.paragraph(DocxParagraph(inlines: floats.map { .image($0) }, exactLineHeight: 1)), at: 0)
            }
            newSections[0].blocks = blocks
        }
        sections = newSections
    }

    private func shifted(_ blocks: [DocxBlock], left: CGFloat, right: CGFloat) -> [DocxBlock] {
        blocks.map { block in
            switch block {
            case .paragraph(var paragraph):
                paragraph.indentLeft += left
                paragraph.indentRight += right
                paragraph.tabStops = paragraph.tabStops.map { ($0.position + left, $0.alignment) }
                return .paragraph(paragraph)
            case .table(var table):
                table.indent += left
                return .table(table)
            case .sectionEnd:
                return block
            }
        }
    }

    private struct Gutter {
        var lower: CGFloat
        var upper: CGFloat
        var mid: CGFloat { (lower + upper) / 2 }
    }

    /// 分栏：版心里上下都空着的竖条（按各行的高度加权，偶尔横跨的标题不算）就是栏缝；横跨栏缝的东西把页面切成几段。
    private func makeBands(_ flow: [PDFWordItem], content: CGRect) -> ([Band], [Gutter]) {
        let sorted = flow.sorted { $0.rect.minY == $1.rect.minY ? $0.rect.minX < $1.rect.minX : $0.rect.minY < $1.rect.minY }
        let single = [Band(items: sorted, multi: false)]
        let width = content.width
        guard width > 40, sorted.count >= 6 else { return (single, []) }
        let count = Int(width.rounded(.up)) + 2
        // 每个横向位置上压着几行（不算几乎通栏的）；栏缝那里只有偶尔横跨的标题。
        var cover = [Int](repeating: 0, count: count)
        for item in sorted where item.rect.width < width * 0.8 {
            let a = max(0, Int((item.rect.minX - content.minX).rounded(.down)))
            let b = min(count - 1, Int((item.rect.maxX - content.minX).rounded(.up)))
            if a <= b { for x in a...b { cover[x] += 1 } }
        }
        let peak = cover.max() ?? 0
        guard peak >= 4 else { return (single, []) }
        let threshold = max(1, Int(Double(peak) * 0.15))
        var gutters: [Gutter] = []
        var x = Int(width * 0.1)
        let end = Int(width * 0.9)
        let minimum = max(6, stats.bodySize * 0.6)
        while x <= end {
            if cover[x] <= threshold {
                let start = x
                while x < count, cover[x] <= threshold { x += 1 }
                if CGFloat(x - start) >= minimum, x <= end + Int(minimum) {
                    gutters.append(Gutter(lower: content.minX + CGFloat(start), upper: content.minX + CGFloat(x)))
                }
            } else {
                x += 1
            }
        }
        // 两边都得有成片的字：各三行以上，高度加起来占版心一成以上。
        gutters = gutters.filter { gutter in
            let left = sorted.filter { $0.rect.maxX <= gutter.lower + 1 }, right = sorted.filter { $0.rect.minX >= gutter.upper - 1 }
            let leftHeight = left.reduce(CGFloat(0)) { $0 + $1.rect.height }, rightHeight = right.reduce(CGFloat(0)) { $0 + $1.rect.height }
            return left.count >= 3 && right.count >= 3 && leftHeight >= content.height * 0.1 && rightHeight >= content.height * 0.1
        }
        guard !gutters.isEmpty else { return (single, []) }
        func crosses(_ item: PDFWordItem) -> Bool {
            gutters.contains { item.rect.minX < $0.lower - 1 && item.rect.maxX > $0.upper + 1 }
        }
        var raw: [Band] = []
        for item in sorted {
            let multi = !crosses(item)
            if var last = raw.last, last.multi == multi {
                last.items.append(item)
                raw[raw.count - 1] = last
            } else {
                raw.append(Band(items: [item], multi: multi))
            }
        }
        // 分栏段要像正文分栏：至少两栏有字、每栏两行以上、行大多写满栏宽（不然多半是表格或零散的字）。
        func valid(_ band: Band) -> Bool {
            var columns: [[PDFWordItem]] = Array(repeating: [], count: gutters.count + 1)
            for item in band.items { columns[min(gutters.filter { $0.mid < item.rect.midX }.count, gutters.count)].append(item) }
            let filled = columns.filter { !$0.isEmpty }
            guard filled.count >= 2, filled.allSatisfy({ $0.count >= 2 }), band.items.count >= 4 else { return false }
            var ratios: [CGFloat] = []
            for (index, column) in columns.enumerated() {
                let left = index == 0 ? content.minX : gutters[index - 1].upper
                let right = index == gutters.count ? content.maxX : gutters[index].lower
                for item in column { if case .line = item.kind { ratios.append(item.rect.width / max(1, right - left)) } }
            }
            if (pdfWordMedian(ratios) ?? 0) >= 0.55 { return true }
            // 行不满的：左右两边的行大多不在同一高度（各排各的，像证书、表单的两栏），也算分栏；行行对齐的多半是表格。
            var aligned = 0, total = 0
            for index in columns.indices.dropFirst() {
                for item in columns[index] {
                    guard case .line = item.kind else { continue }
                    total += 1
                    if columns[index - 1].contains(where: { other in
                        if case .line = other.kind { return abs(other.rect.midY - item.rect.midY) < 1.5 }
                        return false
                    }) { aligned += 1 }
                }
            }
            return total >= 3 && aligned * 10 < total * 7
        }
        var bands: [Band] = []
        for var band in raw {
            if band.multi, !valid(band) { band.multi = false }
            if var last = bands.last, !last.multi, !band.multi {
                last.items += band.items
                bands[bands.count - 1] = last
            } else {
                bands.append(band)
            }
        }
        for index in bands.indices where !bands[index].multi {
            bands[index].items.sort { $0.rect.minY == $1.rect.minY ? $0.rect.minX < $1.rect.minX : $0.rect.minY < $1.rect.minY }
        }
        return (bands, bands.contains(where: \.multi) ? gutters : [])
    }

    /// 一栏（或不分栏的一段）里的东西从上到下放：字拼段落，表格、图片、横线照原来的高度。
    private mutating func columnBlocks(_ columnItems: [PDFWordItem], left: CGFloat, right: CGFloat, cursor: inout CGFloat) -> [DocxBlock] {
        var blocks: [DocxBlock] = []
        var pending: [PDFWordLine] = []
        let sorted = columnItems.sorted { $0.rect.minY == $1.rect.minY ? $0.rect.minX < $1.rect.minX : $0.rect.minY < $1.rect.minY }
        func lastIsTable(_ blocks: [DocxBlock]) -> Bool {
            if case .table = blocks.last { return true }
            return false
        }
        for item in sorted {
            if case .line(let line) = item.kind { pending.append(line); continue }
            if !pending.isEmpty {
                blocks += flowText(pending, left: left, right: right, cursor: &cursor)
                pending = []
            }
            switch item.kind {
            case .table(var table):
                let gap = item.rect.minY - cursor
                if gap > 1.5 || lastIsTable(blocks) { blocks.append(.paragraph(DocxParagraph(exactLineHeight: max(1, gap)))) }
                table.indent = item.rect.minX - left
                blocks.append(.table(table))
                cursor = max(cursor, item.rect.maxY)
            case .image(let image):
                var paragraph = DocxParagraph(inlines: [.image(image)])
                paragraph.spaceBefore = max(0, (item.rect.minY - cursor).rounded())
                let width = right - left
                if abs(item.rect.midX - (left + right) / 2) < max(4, width * 0.04) {
                    paragraph.alignment = .center
                } else if abs(item.rect.maxX - right) < 4, item.rect.minX > left + 20 {
                    paragraph.alignment = .right
                } else {
                    paragraph.indentLeft = max(0, item.rect.minX - left)
                }
                blocks.append(.paragraph(paragraph))
                cursor = max(cursor, item.rect.maxY)
            case .rule(let line):
                var paragraph = DocxParagraph(exactLineHeight: 1)
                paragraph.borderBottom = line
                paragraph.spaceBefore = max(0, item.rect.midY - cursor - 1)
                paragraph.indentLeft = max(0, item.rect.minX - left)
                paragraph.indentRight = max(0, right - item.rect.maxX)
                blocks.append(.paragraph(paragraph))
                cursor = max(cursor, item.rect.midY + 1)
            case .line:
                break
            }
        }
        if !pending.isEmpty { blocks += flowText(pending, left: left, right: right, cursor: &cursor) }
        return blocks
    }

    // MARK: - 行、段落

    private struct Row {
        var lines: [PDFWordLine]
        var rect: CGRect
        var size: CGFloat
        var center: CGFloat
        var allBold: Bool
        var glyphs: [PDFWordGlyph] { lines.flatMap(\.glyphs) }
        var text: String { lines.map(\.text).joined(separator: " ") }
    }

    private func center(of line: PDFWordLine) -> CGFloat {
        let main = line.glyphs.filter { abs($0.size - line.size) < 0.6 }
        return pdfWordMedian(main.map(\.rect.midY)) ?? line.rect.midY
    }

    /// 同一高度的几段（中间隔得远的）算一行。
    private func makeRows(_ lines: [PDFWordLine]) -> [Row] {
        let pairs: [(line: PDFWordLine, middle: CGFloat)] = lines.map { (line: $0, middle: center(of: $0)) }
        let sorted = pairs.sorted { a, b in a.middle == b.middle ? a.line.rect.minX < b.line.rect.minX : a.middle < b.middle }
        var rows: [Row] = []
        for (line, middle) in sorted {
            if var last = rows.last, abs(middle - last.center) < min(line.size, last.size) * 0.45,
               !last.lines.contains(where: { $0.rect.minX < line.rect.maxX - 0.5 && line.rect.minX < $0.rect.maxX - 0.5 }) {
                last.lines.append(line)
                last.lines.sort { $0.rect.minX < $1.rect.minX }
                last.rect = last.rect.union(line.rect)
                if let longest = last.lines.max(by: { $0.glyphs.count < $1.glyphs.count }) { last.size = longest.size }
                last.allBold = last.allBold && line.glyphs.allSatisfy { $0.bold }
                rows[rows.count - 1] = last
            } else {
                rows.append(Row(lines: [line], rect: line.rect, size: line.size, center: middle,
                                allBold: line.glyphs.allSatisfy { $0.bold }))
            }
        }
        // 列表记号和后面的字隔得远（制表位）被拆成两段的：并回一段。
        for index in rows.indices where rows[index].lines.count >= 2 {
            let first = rows[index].lines[0], second = rows[index].lines[1]
            let text = first.text
            guard first.glyphs.count <= 4, second.rect.minX - first.rect.maxX < max(first.size, second.size) * 4,
                  let pattern = Self.listPattern,
                  let match = pattern.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
                  match.range.length == (text as NSString).length || text.trimmingCharacters(in: .whitespaces).count <= 3 else { continue }
            let joined = PDFWordLayout.makeLine(first.glyphs + second.glyphs)
            rows[index].lines.replaceSubrange(0...1, with: [joined])
        }
        return rows
    }

    /// 一栏里的字：先找没线的对齐表格，剩下的拼段落。
    private mutating func flowText(_ lines: [PDFWordLine], left: CGFloat, right: CGFloat, cursor: inout CGFloat) -> [DocxBlock] {
        let rows = makeRows(lines)
        var blocks: [DocxBlock] = []
        var textRows: [Row] = []
        func flushText(_ builder: inout PDFWordPageBuilder, _ cursor: inout CGFloat) {
            guard !textRows.isEmpty else { return }
            blocks += builder.paragraphs(textRows, left: left, right: right, cursor: &cursor, inCell: false, forced: nil).paragraphs.map { .paragraph($0) }
            textRows = []
        }
        var index = 0
        while index < rows.count {
            if let end = alignedRun(rows, from: index, width: right - left) {
                let run = Array(rows[index...end])
                let rect = run.dropFirst().reduce(run[0].rect) { $0.union($1.rect) }.insetBy(dx: -3, dy: -2)
                if let table = makeTextTable(run.flatMap(\.glyphs), rect: rect, rules: []) {
                    flushText(&self, &cursor)
                    let gap = rect.minY - cursor
                    if gap > 1.5 { blocks.append(.paragraph(DocxParagraph(exactLineHeight: gap))) }
                    var placed = table
                    placed.indent = rect.minX - left
                    blocks.append(.table(placed))
                    cursor = max(cursor, rect.maxY)
                    index = end + 1
                    continue
                }
                textRows += run
                index = end + 1
                continue
            }
            textRows.append(rows[index])
            index += 1
        }
        flushText(&self, &cursor)
        return blocks
    }

    /// 从 start 起，连着三行以上、每行都分成几段、各列上下对得齐、每段都不长 → 没画线的表格。
    private func alignedRun(_ rows: [Row], from start: Int, width: CGFloat) -> Int? {
        guard rows[start].lines.count >= 2 else { return nil }
        var end = start
        while end + 1 < rows.count, rows[end + 1].lines.count >= 2,
              rows[end + 1].center - rows[end].center < max(rows[end].size, rows[end + 1].size) * 3 {
            end += 1
        }
        let run = rows[start...end]
        guard run.count >= 3 else { return nil }
        var counts: [Int: Int] = [:]
        for row in run { counts[row.lines.count, default: 0] += 1 }
        guard let mode = counts.max(by: { $0.value < $1.value }), mode.key >= 2, Double(mode.value) >= Double(run.count) * 0.6 else { return nil }
        let segments = run.flatMap(\.lines)
        let chars = segments.map { CGFloat($0.glyphs.count) }
        guard (pdfWordMedian(chars) ?? 0) <= 30, (pdfWordMedian(segments.map(\.rect.width)) ?? 0) <= width * 0.45 else { return nil }
        let typical = run.filter { $0.lines.count == mode.key }
        let size = pdfWordMedian(run.map(\.size)) ?? stats.bodySize
        for column in 0..<mode.key {
            let minimum = typical.map { $0.lines[column].rect.minX }.max() ?? 0
            let maximum = typical.map { $0.lines[column].rect.maxX }.min() ?? 0
            if minimum > maximum + size { return nil }
        }
        return end
    }

    private static let listPattern = try? NSRegularExpression(pattern:
        "^(?:[•●○◦▪■□◆◇►▶➢✓✔·\\-–—*](?=\\s|\\u00A0)|\\d{1,3}[.)、．](?!\\d)|[(（]\\d{1,3}[)）]|[a-zA-Z][.)](?=\\s)|[(（][a-zA-Z][)）]|[ivxIVX]{1,5}[.)](?=\\s)|[一二三四五六七八九十]{1,3}[、.．]|[(（][一二三四五六七八九十]{1,3}[)）]|[①-⑳])")

    /// 段首的列表记号（"1." "（一）" "•" 这类）有几个字；不是列表返回 nil。
    private func listMarkerLength(_ row: Row) -> Int? {
        guard let first = row.lines.first else { return nil }
        let text = PDFWordLayout.text(of: first.glyphs)
        guard let pattern = Self.listPattern,
              let match = pattern.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { return nil }
        guard let range = Range(match.range, in: text) else { return nil }
        let marker = text[range].filter { !$0.isWhitespace }
        return marker.count
    }

    /// 下一行第一个词有多宽（上一行要是还放得下它，就说明上一行是段落最后一行）。
    private func firstWordWidth(_ row: Row) -> CGFloat {
        guard let line = row.lines.first, let first = line.glyphs.first else { return 0 }
        if first.text.first.map(PDFWordLayout.isWide) ?? false {
            // 后面跟着不能放在行首的标点（"，。）"这类）：排版时会连着上一个字一起挪到下一行。
            var end = first.rect.maxX
            for glyph in line.glyphs.dropFirst() {
                guard "，。、；：！？）」』”’》〉】…,.;:!?)".contains(glyph.text) else { break }
                end = glyph.rect.maxX
            }
            return end - first.rect.minX
        }
        var end = first.rect.maxX
        for (offset, glyph) in line.glyphs.enumerated().dropFirst() {
            if PDFWordLayout.needsSpace(line.glyphs[offset - 1], glyph) { break }
            // 中日韩文字在哪个字后面都能折行：碰到第一个就算到它为止。
            if glyph.text.first.map(PDFWordLayout.isWide) ?? false { end = glyph.rect.maxX; break }
            end = glyph.rect.maxX
        }
        return end - first.rect.minX
    }

    private func isCentered(_ row: Row, left: CGFloat, right: CGFloat) -> Bool {
        let width = right - left
        return row.rect.minX > left + row.size * 2 && row.rect.maxX < right - row.size * 2
            && abs(row.rect.midX - (left + right) / 2) < max(3, width * 0.04)
    }

    private func boxFill(for row: Row) -> PDFWordFill? {
        boxFills.first { $0.rect.contains(row.rect.center) }
    }

    private func sizeKey(_ size: CGFloat) -> CGFloat { (size * 2).rounded() / 2 }

    /// 行 → 段落。返回段落和第一段的顶（算格子里上下居中用）；cursor 推到最后一段的底。
    private func paragraphs(_ rows: [Row], left: CGFloat, right: CGFloat, cursor: inout CGFloat, inCell: Bool,
                                     forced: DocxAlignment?) -> (paragraphs: [DocxParagraph], top: CGFloat?) {
        guard !rows.isEmpty else { return ([], nil) }
        // 这几行里各字号的常见行距。
        var gapsBySize: [CGFloat: [CGFloat]] = [:]
        for index in rows.indices.dropFirst() where abs(rows[index].size - rows[index - 1].size) < 0.6 && rows[index].lines.count == 1 && rows[index - 1].lines.count == 1 {
            let gap = rows[index].center - rows[index - 1].center
            if gap > rows[index].size * 0.8, gap < rows[index].size * 2.2 { gapsBySize[sizeKey(rows[index].size), default: []].append(gap) }
        }
        func typical(_ size: CGFloat) -> CGFloat { pdfWordMedian(gapsBySize[sizeKey(size)] ?? []) ?? size * 1.25 }

        var groups: [[Row]] = []
        for row in rows {
            guard var group = groups.last, let previous = group.last else { groups.append([row]); continue }
            if shouldBreak(group: group, next: row, left: left, right: right, inCell: inCell, typical: typical) {
                groups.append([row])
            } else {
                group.append(row)
                groups[groups.count - 1] = group
            }
            _ = previous
        }
        var result: [DocxParagraph] = []
        var firstTop: CGFloat?
        for group in groups {
            let made = makeParagraph(group, left: left, right: right, cursor: &cursor, inCell: inCell, forced: forced, typical: typical)
            if firstTop == nil { firstTop = made.top }
            result.append(made.paragraph)
        }
        return (result, firstTop)
    }

    private func shouldBreak(group: [Row], next: Row, left: CGFloat, right: CGFloat, inCell: Bool, typical: (CGFloat) -> CGFloat) -> Bool {
        guard let previous = group.last else { return true }
        if previous.lines.count > 1 || next.lines.count > 1 { return true }
        if abs(previous.size - next.size) > 0.6 || previous.allBold != next.allBold { return true }
        if boxFill(for: previous)?.rect != boxFill(for: next)?.rect { return true }
        let gap = next.center - previous.center
        let expected: CGFloat
        if group.count >= 2 {
            expected = pdfWordMedian(zip(group.dropFirst(), group).map { $0.center - $1.center }) ?? typical(next.size)
        } else {
            expected = typical(next.size)
        }
        if gap > expected * 1.3 + 1 || gap < next.size * 0.5 { return true }
        if listMarkerLength(next) != nil { return true }
        let tolerance = max(2, next.size * 0.6)
        // 居中的几行（标题、落款）连着放，用换行隔开。
        let previousCentered = isCentered(previous, left: left, right: right), nextCentered = isCentered(next, left: left, right: right)
        if previousCentered || nextCentered { return !(previousCentered && nextCentered) }
        if group.count >= 2 {
            let continuation = group.dropFirst().map(\.rect.minX).min() ?? previous.rect.minX
            if abs(next.rect.minX - continuation) > tolerance { return true }
        } else {
            let hanging = listMarkerLength(previous) != nil
            if next.rect.minX > previous.rect.minX + tolerance, !hanging { return true }
            if next.rect.minX < previous.rect.minX - next.size * 4.5 { return true }
        }
        // 上一行后面还空着、放得下下一行的第一个词 → 上一行是段尾。
        let room = right - previous.rect.maxX
        if room > firstWordWidth(next) + next.size * 0.5 { return true }
        return false
    }

    /// 一行正文字形（墨迹）的中线：认上下标的基准。
    private func inkCenter(of line: PDFWordLine) -> CGFloat? {
        pdfWordMedian(line.glyphs.filter { abs($0.size - line.size) < 0.6 }.compactMap { $0.ink?.midY })
    }

    private func glyphStyle(_ glyph: PDFWordGlyph, line: PDFWordLine, center: CGFloat?) -> DocxRunStyle {
        var style = PDFWordLayout.runStyle(for: glyph)
        style.underline = glyph.underline
        style.strike = glyph.strike
        style.shading = glyph.shading
        if glyph.size <= line.size * 0.8, line.size > 0, let center, let ink = glyph.ink {
            let offset = (ink.midY - center) / line.size
            if offset <= -0.15 { style.verticalAlign = .superscript } else if offset >= 0.22 { style.verticalAlign = .subscript }
            if style.verticalAlign != nil { style.size = min(sizeKey(line.size), sizeKey(glyph.size / 0.66)) }
        }
        return style
    }

    /// 字和字之间补的空格：样子跟前一个字，下划线这类只有两边都有才保留。
    private func spaceStyle(_ previous: PDFWordGlyph, _ next: PDFWordGlyph, line: PDFWordLine, center: CGFloat?) -> DocxRunStyle {
        var style = glyphStyle(previous, line: line, center: center)
        style.verticalAlign = nil
        if !(previous.underline && next.underline) { style.underline = false }
        if !(previous.strike && next.strike) { style.strike = false }
        if previous.shading != next.shading { style.shading = nil }
        if style.size != nil, previous.size <= line.size * 0.8 { style.size = sizeKey(line.size) }
        return style
    }

    private func append(_ line: PDFWordLine, to builder: inout PDFWordInlineBuilder, tabAfter: Int? = nil) {
        let middle = inkCenter(of: line)
        for (offset, glyph) in line.glyphs.enumerated() {
            if offset > 0 {
                let previous = line.glyphs[offset - 1]
                if let tabAfter, offset == tabAfter {
                    builder.add(.tab)
                } else if PDFWordLayout.needsSpace(previous, glyph) {
                    builder.add(" ", spaceStyle(previous, glyph, line: line, center: middle), link: previous.link == glyph.link ? glyph.link : nil)
                }
            }
            builder.add(glyph.text, glyphStyle(glyph, line: line, center: middle), link: glyph.link)
        }
    }

    private func makeParagraph(_ group: [Row], left: CGFloat, right: CGFloat, cursor: inout CGFloat, inCell: Bool,
                                        forced: DocxAlignment?, typical: (CGFloat) -> CGFloat) -> (paragraph: DocxParagraph, top: CGFloat) {
        var paragraph = DocxParagraph()
        let first = group[0]
        let size = first.size
        let spacing = group.count >= 2 ? (pdfWordMedian(zip(group.dropFirst(), group).map { $0.center - $1.center }) ?? typical(size)) : typical(size)
        let lineHeight = (max(spacing, size) * 4).rounded() / 4
        paragraph.exactLineHeight = lineHeight
        let top = first.center - lineHeight / 2
        paragraph.spaceBefore = max(0, ((top - cursor) * 2).rounded() / 2)
        cursor = max(cursor, group[group.count - 1].center + lineHeight / 2)

        let width = right - left
        let tolerance = max(1.5, size * 0.5)
        let centered = group.allSatisfy { isCentered($0, left: left, right: right) }
        let marker = listMarkerLength(first)
        var tabAfter: Int?
        if let forced {
            paragraph.alignment = forced
            if forced == .left { paragraph.indentLeft = max(0, first.rect.minX - left) }
        } else if first.lines.count > 1 {
            // 一行里分开的几段：制表位对到原来的位置（最后一段贴着右边就用右对齐制表位）。
            paragraph.indentLeft = max(0, first.rect.minX - left)
            for (index, line) in first.lines.enumerated().dropFirst() {
                if index == first.lines.count - 1, abs(line.rect.maxX - right) < 3 {
                    paragraph.tabStops.append((right - left, .right))
                } else {
                    paragraph.tabStops.append((line.rect.minX - left, .left))
                }
            }
        } else if centered {
            paragraph.alignment = .center
        } else if group.count == 1, abs(first.rect.maxX - right) < max(2, size * 0.5), first.rect.minX > left + width * 0.35 {
            paragraph.alignment = .right
        } else {
            let continuation = group.count >= 2 ? (group.dropFirst().map(\.rect.minX).min() ?? first.rect.minX) : first.rect.minX
            var indentLeft = continuation - left
            var firstLine = first.rect.minX - continuation
            if let marker, let line = first.lines.first, line.glyphs.count > marker {
                // 列表：记号后面换成制表符，悬挂缩进让后面的字对齐。
                let textStart = line.glyphs[marker].rect.minX
                let gap = textStart - line.glyphs[marker - 1].rect.maxX
                if group.count >= 2 || gap > size * 0.5 {
                    let hang = group.count >= 2 ? continuation : textStart
                    indentLeft = hang - left
                    firstLine = first.rect.minX - hang
                    if firstLine < -1 { tabAfter = marker }
                }
            }
            paragraph.indentLeft = abs(indentLeft) < 2 ? 0 : indentLeft
            paragraph.firstLine = abs(firstLine) < 2 ? 0 : firstLine
            if group.count >= 2 {
                let body = group.dropLast()
                let maxEnd = body.map(\.rect.maxX).max() ?? right
                // 两端对齐：除最后一行外都顶到右边（缩进的引文：三行以上、右边齐在同一处也算）。
                let reachesRight = right - maxEnd < max(size * 1.5, 3)
                if body.allSatisfy({ maxEnd - $0.rect.maxX < tolerance }), reachesRight || body.count >= 2 {
                    paragraph.alignment = .both
                    if right - maxEnd > size { paragraph.indentRight = right - maxEnd }
                }
            }
        }

        var builder = PDFWordInlineBuilder()
        for (index, row) in group.enumerated() {
            if index > 0 {
                if centered || paragraph.alignment == .right {
                    builder.add(.lineBreak)
                } else if let last = group[index - 1].glyphs.last, let next = row.glyphs.first {
                    let wide = (last.text.last.map(PDFWordLayout.isWide) ?? false) || (next.text.first.map(PDFWordLayout.isWide) ?? false)
                    if !wide, !last.text.hasSuffix("-") {
                        var style = PDFWordLayout.runStyle(for: last)
                        if !(last.underline && next.underline) { style.underline = false } else { style.underline = true }
                        builder.add(" ", style, link: last.link == next.link ? last.link : nil)
                    }
                }
            }
            for (segment, line) in row.lines.enumerated() {
                if segment > 0 { builder.add(.tab) }
                append(line, to: &builder, tabAfter: index == 0 && segment == 0 ? tabAfter : nil)
            }
        }
        paragraph.inlines = builder.finish()

        if !inCell {
            let text = group.map(\.text).joined()
            if group.count <= 3, text.count <= 100, group.allSatisfy({ abs($0.size - size) < 0.6 }),
               let level = stats.headingLevel(size: size, bold: first.allBold) {
                paragraph.headingLevel = level
                paragraph.keepWithNext = true
            } else if group.count == 1, first.allBold, abs(size - stats.bodySize) < 0.6, text.count <= 40, marker == nil,
                      first.lines.count == 1, let lastCharacter = text.last, !"。.，,；;：:、".contains(lastCharacter) {
                paragraph.headingLevel = min(3, stats.headingSizes.count + 1)
                paragraph.keepWithNext = true
            }
            if let fill = boxFill(for: first) { paragraph.shading = fill.color }
        }
        return (paragraph, top)
    }
}
