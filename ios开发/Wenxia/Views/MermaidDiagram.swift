import SwiftUI
import UIKit

// MARK: - 第 143 条：自己画的 mermaid 图

/// 2026-11-01 用户："我建议由你来写 不用开源库"、"我建议常见的图就行 然后剩下的记录在册 我们后面搞"。
/// 代码块的语言写 mermaid、第一句是 graph / flowchart（流程图）、sequenceDiagram（时序图）、pie（饼图）的，
/// 在这里解析、摆好位置，得到一张"画什么"的清单（`MermaidScene`），由 `MarkdownMermaidBlock` 画出来。
/// 别的种类、写法不认的返回 nil，照旧显示代码，不瞎画。只照 mermaid 的写法说明自己实现，没用 mermaid.js 的代码。
enum MermaidDiagram {
    @MainActor private static var cache: [String: MermaidScene?] = [:]

    /// 同一段代码只解析、排一次（正文每次刷新都会问）。
    @MainActor static func scene(language: String?, code: String) -> MermaidScene? {
        guard language?.trimmingCharacters(in: .whitespaces).lowercased() == "mermaid" else { return nil }
        if let cached = cache[code] { return cached }
        let scene = build(code)
        if cache.count >= 64 { cache.removeAll() }
        cache[code] = scene
        return scene
    }

    static func build(_ code: String) -> MermaidScene? {
        guard code.utf16.count <= 20_000 else { return nil }
        var lines = code.components(separatedBy: .newlines)
            .map { line -> String in
                // `%%` 起是注释（也包括 `%%{init: …}%%` 这种设置）。
                guard let comment = line.range(of: "%%") else { return line }
                return String(line[..<comment.lowerBound])
            }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        var title: String?
        // 开头 `---` 包着的设置块（里面可能有 title: …）。
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let close = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            for line in lines[1..<close] {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.lowercased().hasPrefix("title:") { title = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
            }
            lines.removeSubrange(0...close)
        }
        guard let header = lines.first?.trimmingCharacters(in: .whitespaces) else { return nil }
        let keyword = header.split(whereSeparator: { $0.isWhitespace || $0 == ";" }).first.map { $0.lowercased() } ?? ""
        let body = Array(lines.dropFirst())
        let scene: MermaidScene?
        switch keyword {
        case "graph", "flowchart", "flowchart-elk":
            scene = MermaidFlowchart.parse(header: header, lines: body).flatMap { MermaidFlowchart.layout($0, title: title) }
        case "sequencediagram":
            scene = MermaidSequence.build(lines: body, title: title)
        case "pie":
            scene = MermaidPie.build(header: header, lines: body, title: title)
        default:
            scene = nil
        }
        // 太大的图手机上看不清，整张画出来也很占内存（3 倍屏 1200×1000 点约 40MB），照旧显示代码。
        guard let scene, scene.size.width <= 3_000, scene.size.height <= 3_000,
              scene.size.width * scene.size.height <= maximumArea else { return nil }
        return scene
    }

    static let maximumArea: CGFloat = 1_200_000
}

/// 画什么：按顺序填色、描边、写字。颜色只给用途，由视图按当前配色和深浅色取。
struct MermaidScene: Equatable {
    enum Kind: String { case flowchart = "流程图", sequence = "时序图", pie = "饼图" }
    enum Paint: Equatable { case nodeFill, nodeStroke, line, text, secondaryText, noteFill, noteStroke, frame, frameFill, background, onSlice, slice(Int) }
    enum Dash: Equatable { case solid, dashed, dotted }
    enum FontRole: Equatable { case body, small, bold }
    enum Item: Equatable {
        case fill(Path, Paint)
        case stroke(Path, Paint, width: CGFloat, dash: Dash)
        case text([String], center: CGPoint, font: FontRole, paint: Paint)
    }

    let kind: Kind
    var size: CGSize
    var items: [Item]
    /// 读屏念的概括。
    var summary: String

    /// 按画出来的实际范围定大小：整体挪到留边以内，标题放最上面居中。
    static func fitted(kind: Kind, items: [Item], title: String?, summary: String, margin: CGFloat = 12) -> MermaidScene {
        var bounds = CGRect.null
        for item in items {
            switch item {
            case let .fill(path, _): bounds = bounds.union(path.boundingRect)
            case let .stroke(path, _, width, _): bounds = bounds.union(path.boundingRect.insetBy(dx: -width, dy: -width))
            case let .text(lines, center, font, _):
                let size = MermaidText.size(lines, font)
                bounds = bounds.union(CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height))
            }
        }
        if bounds.isNull { bounds = .zero }
        let titleLines = title.map { MermaidText.wrap($0, maxWidth: 300, .bold) }
        let titleSize = titleLines.map { MermaidText.size($0, .bold) } ?? .zero
        let titleBand = titleLines == nil ? 0 : titleSize.height + 10
        let width = ceil(max(bounds.width, titleSize.width) + 2 * margin)
        let dx = (width - bounds.width) / 2 - bounds.minX, dy = margin + titleBand - bounds.minY
        var moved = items.map { $0.offsetBy(dx: dx, dy: dy) }
        if let titleLines {
            moved.insert(.text(titleLines, center: CGPoint(x: width / 2, y: margin + titleSize.height / 2), font: .bold, paint: .text), at: 0)
        }
        return MermaidScene(kind: kind, size: CGSize(width: width, height: ceil(bounds.height + titleBand + 2 * margin)), items: moved, summary: summary)
    }
}

extension MermaidScene.Item {
    func offsetBy(dx: CGFloat, dy: CGFloat) -> MermaidScene.Item {
        switch self {
        case let .fill(path, paint): return .fill(path.offsetBy(dx: dx, dy: dy), paint)
        case let .stroke(path, paint, width, dash): return .stroke(path.offsetBy(dx: dx, dy: dy), paint, width: width, dash: dash)
        case let .text(lines, center, font, paint): return .text(lines, center: CGPoint(x: center.x + dx, y: center.y + dy), font: font, paint: paint)
        }
    }
}

// MARK: - 量字、折行、画箭头

enum MermaidText {
    static func font(_ role: MermaidScene.FontRole) -> UIFont {
        switch role {
        case .body: return .systemFont(ofSize: 14)
        case .small: return .systemFont(ofSize: 12)
        case .bold: return .systemFont(ofSize: 13, weight: .semibold)
        }
    }

    static func width(_ text: String, _ role: MermaidScene.FontRole) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font(role)]).width)
    }

    static func lineHeight(_ role: MermaidScene.FontRole) -> CGFloat { ceil(font(role).lineHeight) }

    /// 按 `\n` 分行，太宽的再折：英文按词，中文按字。
    static func wrap(_ text: String, maxWidth: CGFloat, _ role: MermaidScene.FontRole) -> [String] {
        var result: [String] = []
        for paragraph in text.components(separatedBy: "\n") {
            let line = paragraph.trimmingCharacters(in: .whitespaces)
            guard width(line, role) > maxWidth else { result.append(line); continue }
            var tokens: [String] = []
            var word = ""
            for ch in line {
                if ch.isWhitespace { word.append(ch); tokens.append(word); word = "" }
                else if ch.unicodeScalars.first.map({ $0.value >= 0x2E80 }) == true {
                    if !word.isEmpty { tokens.append(word); word = "" }
                    tokens.append(String(ch))
                } else { word.append(ch) }
            }
            if !word.isEmpty { tokens.append(word) }
            var current = ""
            for token in tokens {
                if !current.isEmpty, width(current + token, role) > maxWidth {
                    result.append(current.trimmingCharacters(in: .whitespaces)); current = ""
                }
                current += token
            }
            if !current.isEmpty { result.append(current.trimmingCharacters(in: .whitespaces)) }
        }
        return result.isEmpty ? [""] : result
    }

    static func size(_ lines: [String], _ role: MermaidScene.FontRole) -> CGSize {
        CGSize(width: lines.map { width($0, role) }.max() ?? 0, height: CGFloat(lines.count) * lineHeight(role))
    }

    /// 标签里的 `<br>`、引号、`#quot;` 这类写法换成要显示的字。
    static func clean(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") { text = String(text.dropFirst().dropLast()) }
        if text.count >= 2, text.hasPrefix("`"), text.hasSuffix("`") { text = String(text.dropFirst().dropLast()) }
        text = text.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"</?[a-zA-Z][^>]*>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "**", with: "")
        for (entity, value) in ["#quot;": "\"", "&quot;": "\"", "&lt;": "<", "&gt;": ">", "&amp;": "&", "&nbsp;": " ", "#35;": "#", "#59;": ";"] {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text
    }
}

enum MermaidGeometry {
    /// 实心三角箭头，尖在 `tip`，方向从 `from` 指向 `tip`。
    static func arrowHead(tip: CGPoint, from: CGPoint, length: CGFloat = 9) -> Path {
        let angle = atan2(tip.y - from.y, tip.x - from.x)
        return Path { path in
            path.move(to: tip)
            path.addLine(to: CGPoint(x: tip.x - length * cos(angle - .pi / 7), y: tip.y - length * sin(angle - .pi / 7)))
            path.addLine(to: CGPoint(x: tip.x - length * cos(angle + .pi / 7), y: tip.y - length * sin(angle + .pi / 7)))
            path.closeSubpath()
        }
    }

    /// 只有两条边的空心箭头（时序图的异步消息）。
    static func openHead(tip: CGPoint, from: CGPoint, length: CGFloat = 9) -> Path {
        let angle = atan2(tip.y - from.y, tip.x - from.x)
        return Path { path in
            path.move(to: CGPoint(x: tip.x - length * cos(angle - .pi / 6), y: tip.y - length * sin(angle - .pi / 6)))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: tip.x - length * cos(angle + .pi / 6), y: tip.y - length * sin(angle + .pi / 6)))
        }
    }

    static func cross(at point: CGPoint, size: CGFloat = 5) -> Path {
        Path { path in
            path.move(to: CGPoint(x: point.x - size, y: point.y - size)); path.addLine(to: CGPoint(x: point.x + size, y: point.y + size))
            path.move(to: CGPoint(x: point.x - size, y: point.y + size)); path.addLine(to: CGPoint(x: point.x + size, y: point.y - size))
        }
    }

    /// 沿 `from → to` 往回退 `distance`（线停在箭头后面，箭头尖不被线头盖住）。
    static func back(_ to: CGPoint, from: CGPoint, by distance: CGFloat) -> CGPoint {
        let dx = to.x - from.x, dy = to.y - from.y, length = max(0.001, hypot(dx, dy))
        let step = min(distance, length * 0.5)
        return CGPoint(x: to.x - dx / length * step, y: to.y - dy / length * step)
    }
}

// MARK: - 流程图

enum MermaidFlowchart {
    enum Direction { case down, up, right, left }
    enum Shape { case rect, rounded, stadium, subroutine, cylinder, circle, doubleCircle, asymmetric, rhombus, hexagon,
                      parallelogram, parallelogramAlt, trapezoid, trapezoidAlt }
    enum LineStyle { case solid, dotted, thick, invisible }
    enum Head { case none, arrow, circle, cross }

    struct Node { let id: String; var label: String; var shape: Shape; var subgraph: Int? }
    struct Edge { let from: Int; let to: Int; var label: String?; var style: LineStyle; var start: Head; var end: Head }
    struct Subgraph { var title: String; var parent: Int? }
    struct Graph {
        var direction: Direction
        var nodes: [Node] = []
        var edges: [Edge] = []
        var subgraphs: [Subgraph] = []
    }

    // MARK: 解析

    static func parse(header: String, lines: [String]) -> Graph? {
        // `graph TD;A-->B` 这种一行写完的：方向后面的分号之后也是语句。
        var headerParts = header.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let words = headerParts[0].split(whereSeparator: \.isWhitespace)
        var direction = Direction.down
        if words.count > 1 {
            switch words[1].uppercased() {
            case "TB", "TD": direction = .down
            case "BT": direction = .up
            case "LR": direction = .right
            case "RL": direction = .left
            default: return nil
            }
        }
        var graph = Graph(direction: direction)
        var index: [String: Int] = [:]
        var stack: [Int] = []
        headerParts.removeFirst()
        for line in headerParts + lines {
            for statement in splitStatements(line) {
                let text = statement.trimmingCharacters(in: .whitespaces)
                if text.isEmpty { continue }
                let first = text.split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() } ?? ""
                if text.lowercased() == "end" { if !stack.isEmpty { stack.removeLast() }; continue }
                if first == "subgraph" {
                    graph.subgraphs.append(Subgraph(title: subgraphTitle(String(text.dropFirst(8))), parent: stack.last))
                    stack.append(graph.subgraphs.count - 1)
                    continue
                }
                if ["classdef", "class", "style", "linkstyle", "click", "direction", "acctitle", "accdescr", "accdescr:", "acctitle:"].contains(first)
                    || first.hasPrefix("acctitle") || first.hasPrefix("accdescr") { continue }
                guard parseChain(text, into: &graph, index: &index, subgraph: stack.last) else { return nil }
            }
        }
        guard !graph.nodes.isEmpty, graph.nodes.count <= 150, graph.edges.count <= 300 else { return nil }
        return graph
    }

    /// 按 `;` 分句（方括号、引号里的不算）。
    static func splitStatements(_ line: String) -> [String] {
        var result: [String] = [], current = "", depth = 0, quoted = false
        for ch in line {
            if ch == "\"" { quoted.toggle() }
            if !quoted {
                if "[({".contains(ch) { depth += 1 } else if "])}".contains(ch) { depth = max(0, depth - 1) }
                if ch == ";", depth == 0 { result.append(current); current = ""; continue }
            }
            current.append(ch)
        }
        result.append(current)
        return result
    }

    static func subgraphTitle(_ rest: String) -> String {
        let text = rest.trimmingCharacters(in: .whitespaces)
        // `subgraph id [标题]` / `subgraph id["标题"]` / `subgraph 标题`
        if let open = text.firstIndex(of: "["), text.hasSuffix("]") {
            return MermaidText.clean(String(text[text.index(after: open)..<text.index(before: text.endIndex)]))
        }
        return MermaidText.clean(text)
    }

    struct Scanner {
        let chars: [Character]
        var index = 0
        var current: Character? { index < chars.count ? chars[index] : nil }
        func peek(_ offset: Int) -> Character? { index + offset < chars.count ? chars[index + offset] : nil }
        mutating func skipSpaces() { while let ch = current, ch.isWhitespace { index += 1 } }
        func hasPrefix(_ text: String) -> Bool { chars[index...].starts(with: Array(text)) }
        var rest: String { String(chars[index...]) }
    }

    static func parseChain(_ statement: String, into graph: inout Graph, index: inout [String: Int], subgraph: Int?) -> Bool {
        var scanner = Scanner(chars: Array(statement))
        guard var left = parseGroup(&scanner, &graph, &index, subgraph), !left.isEmpty else { return false }
        while true {
            scanner.skipSpaces()
            if scanner.current == nil { return true }
            guard let link = parseLink(&scanner) else { return false }
            scanner.skipSpaces()
            guard let right = parseGroup(&scanner, &graph, &index, subgraph), !right.isEmpty else { return false }
            for from in left {
                for to in right {
                    graph.edges.append(Edge(from: from, to: to, label: link.label, style: link.style, start: link.start, end: link.end))
                }
            }
            left = right
        }
    }

    static func parseGroup(_ scanner: inout Scanner, _ graph: inout Graph, _ index: inout [String: Int], _ subgraph: Int?) -> [Int]? {
        var group: [Int] = []
        while true {
            scanner.skipSpaces()
            guard let node = parseNode(&scanner, &graph, &index, subgraph) else { return nil }
            group.append(node)
            scanner.skipSpaces()
            guard scanner.current == "&" else { return group }
            scanner.index += 1
        }
    }

    static func isIDCharacter(_ ch: Character, next: Character?) -> Bool {
        if ch.isLetter || ch.isNumber || ch == "_" { return true }
        // `node-1` 这种中间的单个连字符；`--` `-.` `->` 是连线。
        if ch == "-", let next, next.isLetter || next.isNumber { return true }
        return false
    }

    static func parseNode(_ scanner: inout Scanner, _ graph: inout Graph, _ index: inout [String: Int], _ subgraph: Int?) -> Int? {
        let start = scanner.index
        while let ch = scanner.current, isIDCharacter(ch, next: scanner.peek(1)) { scanner.index += 1 }
        guard scanner.index > start else { return nil }
        let id = String(scanner.chars[start..<scanner.index])
        var shaped: (Shape, String)?
        if let ch = scanner.current, "[({>".contains(ch) {
            guard let parsed = parseShape(&scanner) else { return nil }
            shaped = parsed
        }
        if scanner.hasPrefix(":::") {
            scanner.index += 3
            while let ch = scanner.current, isIDCharacter(ch, next: scanner.peek(1)) { scanner.index += 1 }
        }
        if let existing = index[id] {
            if let shaped { graph.nodes[existing].shape = shaped.0; graph.nodes[existing].label = shaped.1 }
            if graph.nodes[existing].subgraph == nil { graph.nodes[existing].subgraph = subgraph }
            return existing
        }
        graph.nodes.append(Node(id: id, label: shaped?.1 ?? id, shape: shaped?.0 ?? .rect, subgraph: subgraph))
        index[id] = graph.nodes.count - 1
        return graph.nodes.count - 1
    }

    static let shapes: [(open: String, closes: [(String, Shape)])] = [
        ("(((", [(")))", .doubleCircle)]), ("((", [("))", .circle)]), ("([", [("])", .stadium)]), ("[[", [("]]", .subroutine)]),
        ("[(", [(")]", .cylinder)]), ("{{", [("}}", .hexagon)]),
        ("[/", [("/]", .parallelogram), ("\\]", .trapezoid)]), ("[\\", [("\\]", .parallelogramAlt), ("/]", .trapezoidAlt)]),
        ("(", [(")", .rounded)]), ("[", [("]", .rect)]), ("{", [("}", .rhombus)]), (">", [("]", .asymmetric)])
    ]

    static func parseShape(_ scanner: inout Scanner) -> (Shape, String)? {
        for candidate in shapes where scanner.hasPrefix(candidate.open) {
            let contentStart = scanner.index + candidate.open.count
            var searchFrom = contentStart
            // 引号里的字原样要（里面可以有括号）。
            if contentStart < scanner.chars.count, scanner.chars[contentStart] == "\"",
               let close = scanner.chars[(contentStart + 1)...].firstIndex(of: "\"") {
                searchFrom = close + 1
            }
            var best: (end: Int, close: String, shape: Shape)?
            for (close, shape) in candidate.closes {
                var position = searchFrom
                while position + close.count <= scanner.chars.count {
                    if scanner.chars[position..<(position + close.count)].elementsEqual(close) {
                        if best == nil || position < best!.end { best = (position, close, shape) }
                        break
                    }
                    position += 1
                }
            }
            guard let best else { return nil }
            let label = MermaidText.clean(String(scanner.chars[contentStart..<best.end]))
            scanner.index = best.end + best.close.count
            return (best.shape, label)
        }
        return nil
    }

    struct Link { var label: String?; var style: LineStyle; var start: Head; var end: Head }

    static func parseLink(_ scanner: inout Scanner) -> Link? {
        // `-- 文字 -->`、`-. 文字 .->`、`== 文字 ==>` 这种字写在线中间的。
        let inlineLabelLink = #/^(<|o|x)?(--|==|-\.)(?![-=.>])\s*([^|]+?)\s*(-{2,}>|-{2,}[ox]|-{3,}|={2,}>|={2,}[ox]|={3,}|\.-+>|\.-+[ox]|\.-+)/#
        // 普通连线，后面可以跟 `|文字|`。
        let plainLink = #/^(<|o|x)?(-{2,}>|-{2,}[ox](?=[\s|]|$)|-{3,}|={2,}>|={2,}[ox](?=[\s|]|$)|={3,}|-\.+->|-\.+-[ox]?|~{3,})(?:\s*\|([^|]*)\|)?/#
        let rest = scanner.rest
        func heads(_ prefix: Substring?, _ body: Substring) -> (LineStyle, Head, Head) {
            let style: LineStyle = body.contains("~") ? .invisible : body.contains("=") ? .thick : body.contains(".") ? .dotted : .solid
            let start: Head = prefix == "<" ? .arrow : prefix == "o" ? .circle : prefix == "x" ? .cross : .none
            let last = body.last
            let end: Head = last == ">" ? .arrow : last == "o" ? .circle : last == "x" ? .cross : .none
            return (style, start, end)
        }
        if let match = rest.prefixMatch(of: inlineLabelLink) {
            let (style, start, end) = heads(match.1, match.4)
            scanner.index += rest[..<match.range.upperBound].count
            return Link(label: MermaidText.clean(String(match.3)), style: style, start: start, end: end)
        }
        if let match = rest.prefixMatch(of: plainLink) {
            let (style, start, end) = heads(match.1, match.2)
            scanner.index += rest[..<match.range.upperBound].count
            let label = match.3.map { MermaidText.clean(String($0)) }
            return Link(label: label?.isEmpty == true ? nil : label, style: style, start: start, end: end)
        }
        return nil
    }

    // MARK: 排位置（分层：去环、分层、排顺序、定坐标）

    struct LayoutNode {
        var cross: CGFloat
        var along: CGFloat
        var rank: Int
        var real: Int?
    }

    static func nodeSize(_ shape: Shape, text: CGSize) -> CGSize {
        let w = text.width + 28, h = text.height + 18
        switch shape {
        case .rect, .rounded: return CGSize(width: w, height: h)
        case .stadium: return CGSize(width: w + h * 0.5, height: h)
        case .subroutine: return CGSize(width: w + 16, height: h)
        case .cylinder: return CGSize(width: w, height: h + 16)
        case .circle: let d = max(text.width, text.height) + 24; return CGSize(width: d, height: d)
        case .doubleCircle: let d = max(text.width, text.height) + 32; return CGSize(width: d, height: d)
        case .asymmetric: return CGSize(width: w + 14, height: h)
        case .rhombus:
            let width = text.width * 1.5 + 30
            let height = text.height / max(0.2, 1 - text.width / width) + 8
            return CGSize(width: width, height: max(height, text.height + 24))
        case .hexagon: return CGSize(width: w + h * 0.5, height: h)
        case .parallelogram, .parallelogramAlt, .trapezoid, .trapezoidAlt: return CGSize(width: w + h * 0.7, height: h)
        }
    }

    static func layout(_ graph: Graph, title: String?) -> MermaidScene? {
        let horizontal = graph.direction == .right || graph.direction == .left
        let labels = graph.nodes.map { MermaidText.wrap($0.label, maxWidth: 160, .body) }
        let sizes = graph.nodes.indices.map { nodeSize(graph.nodes[$0].shape, text: MermaidText.size(labels[$0], .body)) }
        let edgeLabels = graph.edges.map { edge in edge.label.map { MermaidText.wrap($0, maxWidth: 120, .small) } }
        let n = graph.nodes.count

        // 1. 去环：深度优先，指回栈里的边先反过来排，画的时候再反回去。
        var reversed = [Bool](repeating: false, count: graph.edges.count)
        var outgoing = [[Int]](repeating: [], count: n)
        for (e, edge) in graph.edges.enumerated() where edge.from != edge.to { outgoing[edge.from].append(e) }
        var state = [UInt8](repeating: 0, count: n)
        for root in 0..<n where state[root] == 0 {
            var stack: [(node: Int, next: Int)] = [(root, 0)]
            state[root] = 1
            while let top = stack.last {
                if top.next < outgoing[top.node].count {
                    stack[stack.count - 1].next += 1
                    let e = outgoing[top.node][top.next]
                    let target = graph.edges[e].to
                    if state[target] == 1 { reversed[e] = true }
                    else if state[target] == 0 { state[target] = 1; stack.append((target, 0)) }
                } else { state[top.node] = 2; stack.removeLast() }
            }
        }
        func oriented(_ e: Int) -> (Int, Int) { reversed[e] ? (graph.edges[e].to, graph.edges[e].from) : (graph.edges[e].from, graph.edges[e].to) }
        let layered = graph.edges.indices.filter { graph.edges[$0].from != graph.edges[$0].to }

        // 2. 分层：最长路，每条边跨两层（中间那层放连线上的字）。
        var rank = [Int](repeating: 0, count: n)
        var indegree = [Int](repeating: 0, count: n)
        var successors = [[Int]](repeating: [], count: n)
        for e in layered { let (a, b) = oriented(e); successors[a].append(b); indegree[b] += 1 }
        var queue = (0..<n).filter { indegree[$0] == 0 }
        var order: [Int] = []
        var remaining = indegree
        while !queue.isEmpty {
            let v = queue.removeFirst(); order.append(v)
            for w in successors[v] {
                rank[w] = max(rank[w], rank[v] + 2)
                remaining[w] -= 1
                if remaining[w] == 0 { queue.append(w) }
            }
        }
        // 没有进来的边的点往下贴到它最近的下家上面（不然全挤在第一层，连线拖得很长）。
        for v in order.reversed() where indegree[v] == 0 && !successors[v].isEmpty {
            rank[v] = max(rank[v], (successors[v].map { rank[$0] }.min() ?? 2) - 2)
        }
        let minRank = rank.min() ?? 0
        rank = rank.map { $0 - minRank }

        // 3. 跨多层的边拆成一串点；中间那个点带连线上的字。
        var nodes = (0..<n).map { i in
            LayoutNode(cross: horizontal ? sizes[i].height : sizes[i].width, along: horizontal ? sizes[i].width : sizes[i].height, rank: rank[i], real: i)
        }
        // 每个点在哪几层子图里（外到里）；连线中间的点算两头共同的那几层。排顺序时同一子图的点挨在一起，好画外框。
        var clusterPath = graph.nodes.map { node -> [Int] in
            var path: [Int] = [], current = node.subgraph
            while let value = current { path.insert(value, at: 0); current = graph.subgraphs[value].parent }
            return path
        }
        var chains = [[Int]](repeating: [], count: graph.edges.count)
        var labelNode = [Int?](repeating: nil, count: graph.edges.count)
        for e in layered {
            let (a, b) = oriented(e)
            var chain = [a]
            let shared = Array(zip(clusterPath[a], clusterPath[b]).prefix { $0 == $1 }.map(\.0))
            let span = rank[b] - rank[a]
            let labelRank = rank[a] + 1 + 2 * max(0, (span / 2 - 1) / 2)
            for r in stride(from: rank[a] + 1, to: rank[b], by: 1) {
                var size = CGSize(width: 4, height: 0)
                if r == labelRank, let lines = edgeLabels[e] {
                    let text = MermaidText.size(lines, .small)
                    size = CGSize(width: text.width + 10, height: text.height + 4)
                }
                nodes.append(LayoutNode(cross: horizontal ? size.height : size.width, along: horizontal ? size.width : size.height, rank: r, real: nil))
                clusterPath.append(shared)
                if r == labelRank { labelNode[e] = nodes.count - 1 }
                chain.append(nodes.count - 1)
            }
            chain.append(b)
            chains[e] = chain
        }
        var predecessors = [[Int]](repeating: [], count: nodes.count)
        var nextNodes = [[Int]](repeating: [], count: nodes.count)
        for chain in chains where chain.count > 1 {
            for (a, b) in zip(chain, chain.dropFirst()) { nextNodes[a].append(b); predecessors[b].append(a) }
        }
        let maxRank = nodes.map(\.rank).max() ?? 0
        var layers = [[Int]](repeating: [], count: maxRank + 1)
        for v in nodes.indices { layers[nodes[v].rank].append(v) }

        // 4. 排每层的先后：上下来回按邻居平均位置排，留交叉最少的那次。
        func crossings(_ layers: [[Int]]) -> Int {
            var position = [Int](repeating: 0, count: nodes.count)
            for layer in layers { for (i, v) in layer.enumerated() { position[v] = i } }
            var total = 0
            for layer in layers {
                let pairs = layer.flatMap { v in nextNodes[v].map { (position[v], position[$0]) } }
                for i in pairs.indices { for j in (i + 1)..<pairs.count where (pairs[i].0 - pairs[j].0) * (pairs[i].1 - pairs[j].1) < 0 { total += 1 } }
            }
            return total
        }
        /// 按位置排，同一子图的整组一起按平均位置排（一层层往里）。
        func clustered(_ items: [(node: Int, key: Double)], level: Int = 0) -> [Int] {
            var groups: [(key: Double, members: [(node: Int, key: Double)])] = []
            var groupIndex: [Int: Int] = [:]
            for item in items {
                let path = clusterPath[item.node]
                if level < path.count, let g = groupIndex[path[level]] { groups[g].members.append(item); continue }
                if level < path.count { groupIndex[path[level]] = groups.count }
                groups.append((0, [item]))
            }
            for g in groups.indices { groups[g].key = groups[g].members.map(\.key).reduce(0, +) / Double(groups[g].members.count) }
            return groups.enumerated().sorted { ($0.element.key, $0.offset) < ($1.element.key, $1.offset) }
                .flatMap { $0.element.members.count == 1 ? [$0.element.members[0].node] : clustered($0.element.members, level: level + 1) }
        }
        if !graph.subgraphs.isEmpty {
            for r in layers.indices { layers[r] = clustered(layers[r].enumerated().map { ($0.element, Double($0.offset)) }) }
        }
        var best = layers, bestCrossings = crossings(layers)
        for iteration in 0..<16 where bestCrossings > 0 {
            var position = [Double](repeating: 0, count: nodes.count)
            for layer in layers { for (i, v) in layer.enumerated() { position[v] = Double(i) } }
            let down = iteration % 2 == 0
            let ranks = down ? Array(1..<max(1, layers.count)) : Array((0..<max(0, layers.count - 1)).reversed())
            for r in ranks {
                let keyed = layers[r].map { v -> (node: Int, key: Double) in
                    let neighbors = down ? predecessors[v] : nextNodes[v]
                    return (v, neighbors.isEmpty ? position[v] : neighbors.map { position[$0] }.reduce(0, +) / Double(neighbors.count))
                }
                layers[r] = clustered(keyed)
                for (i, v) in layers[r].enumerated() { position[v] = Double(i) }
            }
            let count = crossings(layers)
            if count < bestCrossings { best = layers; bestCrossings = count }
        }
        layers = best

        // 5. 定每层里的横向位置：先挨着排，再反复往邻居的平均位置靠（保序、不重叠：保序回归）。
        func separation(_ a: Int, _ b: Int) -> CGFloat {
            var gap: CGFloat = nodes[a].real != nil && nodes[b].real != nil ? 28 : (nodes[a].real != nil || nodes[b].real != nil ? 16 : 10)
            // 不在同一组子图里：留出外框和框上标题的地方。
            if clusterPath[a] != clusterPath[b] { gap += nodes[a].real != nil && nodes[b].real != nil ? 34 : 12 }
            return (nodes[a].cross + nodes[b].cross) / 2 + gap
        }
        var x = [CGFloat](repeating: 0, count: nodes.count)
        for layer in layers {
            var cursor: CGFloat = 0
            for (i, v) in layer.enumerated() {
                if i > 0 { cursor += separation(layer[i - 1], v) }
                x[v] = cursor
            }
        }
        for iteration in 0..<12 {
            let down = iteration % 2 == 0
            let ranks = down ? Array(layers.indices) : Array(layers.indices.reversed())
            for r in ranks {
                let layer = layers[r]
                guard !layer.isEmpty else { continue }
                let desired = layer.map { v -> CGFloat in
                    var neighbors = (down ? predecessors[v] : nextNodes[v]) + (iteration >= 8 ? (down ? nextNodes[v] : predecessors[v]) : [])
                    // 在子图里的点先跟同组的邻居对齐，组才不会被拉散。
                    if !clusterPath[v].isEmpty {
                        let same = neighbors.filter { clusterPath[$0] == clusterPath[v] }
                        if !same.isEmpty { neighbors = same }
                    }
                    return neighbors.isEmpty ? x[v] : neighbors.map { x[$0] }.reduce(0, +) / CGFloat(neighbors.count)
                }
                var offsets = [CGFloat](repeating: 0, count: layer.count)
                for i in 1..<max(1, layer.count) { offsets[i] = offsets[i - 1] + separation(layer[i - 1], layer[i]) }
                // 保序回归（相邻违反就合并成一块取平均）。
                var blocks: [(sum: CGFloat, count: CGFloat, end: Int)] = []
                for i in layer.indices {
                    blocks.append((desired[i] - offsets[i], 1, i))
                    while blocks.count > 1, blocks[blocks.count - 2].sum / blocks[blocks.count - 2].count > blocks[blocks.count - 1].sum / blocks[blocks.count - 1].count {
                        let last = blocks.removeLast()
                        blocks[blocks.count - 1].sum += last.sum; blocks[blocks.count - 1].count += last.count; blocks[blocks.count - 1].end = last.end
                    }
                }
                var start = 0
                for block in blocks {
                    for i in start...block.end { x[layer[i]] = block.sum / block.count + offsets[i] }
                    start = block.end + 1
                }
            }
        }
        var rankAlong = [CGFloat](repeating: 0, count: layers.count)
        for v in nodes.indices { rankAlong[nodes[v].rank] = max(rankAlong[nodes[v].rank], nodes[v].along) }
        var rankPosition = [CGFloat](repeating: 0, count: layers.count)
        // 有子图时层间多留：上下排时框顶要放标题，套几层就多几行。
        let nesting = clusterPath.map(\.count).max() ?? 0
        let rankGap: CGFloat = nesting == 0 ? 20 : horizontal ? 24 : 18 + 12 * CGFloat(nesting)
        var cursor: CGFloat = 0
        for r in layers.indices {
            if r > 0 { cursor += rankAlong[r - 1] / 2 + rankGap + rankAlong[r] / 2 }
            rankPosition[r] = cursor
        }

        // 6. 换成画面坐标（从上到下、从下到上、从左到右、从右到左）；全画完再整体挪进留边。
        func point(_ v: Int) -> CGPoint {
            let along = rankPosition[nodes[v].rank], crossValue = x[v]
            switch graph.direction {
            case .down: return CGPoint(x: crossValue, y: along)
            case .up: return CGPoint(x: crossValue, y: -along)
            case .right: return CGPoint(x: along, y: crossValue)
            case .left: return CGPoint(x: -along, y: crossValue)
            }
        }
        var items: [MermaidScene.Item] = []
        let frames = (0..<n).map { i -> CGRect in
            let c = point(i)
            return CGRect(x: c.x - sizes[i].width / 2, y: c.y - sizes[i].height / 2, width: sizes[i].width, height: sizes[i].height)
        }

        // 子图：从里往外框，外框连里框和它的标题一起框进去；框会压到不属于它的点就不画这个框。
        let depths = graph.subgraphs.indices.map { s -> Int in
            var depth = 0, parent = graph.subgraphs[s].parent
            while let value = parent { depth += 1; parent = graph.subgraphs[value].parent }
            return depth
        }
        var boxes = [(rect: CGRect, title: [String], band: CGFloat)?](repeating: nil, count: graph.subgraphs.count)
        for s in graph.subgraphs.indices.sorted(by: { depths[$0] > depths[$1] }) {
            func isMember(_ node: Int) -> Bool {
                var current = graph.nodes[node].subgraph
                while let value = current { if value == s { return true }; current = graph.subgraphs[value].parent }
                return false
            }
            let members = (0..<n).filter(isMember)
            guard let first = members.first else { continue }
            let pad = CGFloat(max(6, 12 - depths[s] * 3))
            let title = graph.subgraphs[s].title
            let titleLines = MermaidText.wrap(title, maxWidth: 200, .small)
            let titleSize = MermaidText.size(titleLines, .small)
            let band = title.isEmpty ? 0 : titleSize.height + 4
            var box = frames[first]
            for member in members { box = box.union(frames[member]) }
            for child in graph.subgraphs.indices where graph.subgraphs[child].parent == s { if let inner = boxes[child] { box = box.union(inner.rect) } }
            box = box.insetBy(dx: -pad, dy: -pad)
            box.origin.y -= band; box.size.height += band
            if box.width < titleSize.width + 16 { box = box.insetBy(dx: (box.width - titleSize.width - 16) / 2, dy: 0) }
            guard !(0..<n).contains(where: { !isMember($0) && frames[$0].intersects(box) }) else { continue }
            boxes[s] = (box, titleLines, band)
        }
        for s in graph.subgraphs.indices.sorted(by: { depths[$0] < depths[$1] }) {
            guard let box = boxes[s] else { continue }
            let shape = Path(roundedRect: box.rect, cornerRadius: 6)
            items.append(.fill(shape, .frameFill))
            items.append(.stroke(shape, .frame, width: 1, dash: .solid))
            if box.band > 0 {
                items.append(.text(box.title, center: CGPoint(x: box.rect.midX, y: box.rect.minY + box.band / 2 + 3), font: .small, paint: .secondaryText))
            }
        }

        // 连线：经过中间那串点，两头切到形状边上；画圆滑一点。
        for e in layered {
            let edge = graph.edges[e]
            guard edge.style != .invisible else { continue }
            var points = chains[e].map(point)
            if reversed[e] { points.reverse() }
            guard points.count >= 2 else { continue }
            points[0] = clip(from: points[1], toward: points[0], frame: frames[edge.from], shape: graph.nodes[edge.from].shape)
            points[points.count - 1] = clip(from: points[points.count - 2], toward: points[points.count - 1],
                                            frame: frames[edge.to], shape: graph.nodes[edge.to].shape)
            var drawn = points
            let arrowBack: CGFloat = edge.style == .thick ? 9 : 6
            if edge.end != .none { drawn[drawn.count - 1] = MermaidGeometry.back(points[points.count - 1], from: points[points.count - 2], by: edge.end == .arrow ? arrowBack : 4) }
            if edge.start != .none { drawn[0] = MermaidGeometry.back(points[0], from: points[1], by: edge.start == .arrow ? arrowBack : 4) }
            let path = Path { path in
                path.move(to: drawn[0])
                if drawn.count > 2 {
                    for i in 1..<(drawn.count - 1) {
                        let middle = CGPoint(x: (drawn[i].x + drawn[i + 1].x) / 2, y: (drawn[i].y + drawn[i + 1].y) / 2)
                        path.addQuadCurve(to: i == drawn.count - 2 ? drawn[i + 1] : middle, control: drawn[i])
                    }
                } else { path.addLine(to: drawn[1]) }
            }
            items.append(.stroke(path, .line, width: edge.style == .thick ? 2.4 : 1.2, dash: edge.style == .dotted ? .dotted : .solid))
            items += heads(edge.end, tip: points[points.count - 1], from: points[points.count - 2], thick: edge.style == .thick)
            items += heads(edge.start, tip: points[0], from: points[1], thick: edge.style == .thick)
            if let lines = edgeLabels[e], let node = labelNode[e] {
                let center = point(node), size = MermaidText.size(lines, .small)
                let patch = CGRect(x: center.x - size.width / 2 - 4, y: center.y - size.height / 2 - 2, width: size.width + 8, height: size.height + 4)
                items.append(.fill(Path(roundedRect: patch, cornerRadius: 3), .background))
                items.append(.text(lines, center: center, font: .small, paint: .secondaryText))
            }
        }
        // 指向自己的线：右边绕一个小圈。
        for edge in graph.edges where edge.from == edge.to {
            let frame = frames[edge.from]
            let start = CGPoint(x: frame.maxX, y: frame.midY - frame.height / 4), end = CGPoint(x: frame.maxX, y: frame.midY + frame.height / 4)
            let path = Path { path in
                path.move(to: start)
                path.addCurve(to: CGPoint(x: end.x + 3, y: end.y), control1: CGPoint(x: frame.maxX + 34, y: start.y - 6),
                              control2: CGPoint(x: frame.maxX + 34, y: end.y + 6))
            }
            items.append(.stroke(path, .line, width: 1.2, dash: edge.style == .dotted ? .dotted : .solid))
            items += heads(.arrow, tip: end, from: CGPoint(x: frame.maxX + 20, y: end.y + 4))
            if let label = edge.label {
                let lines = MermaidText.wrap(label, maxWidth: 120, .small), size = MermaidText.size(lines, .small)
                items.append(.text(lines, center: CGPoint(x: frame.maxX + 38 + size.width / 2, y: frame.midY), font: .small, paint: .secondaryText))
            }
        }
        // 点：形状、文字。
        for i in 0..<n {
            let (fill, strokes) = shapePaths(graph.nodes[i].shape, frames[i])
            items.append(.fill(fill, .nodeFill))
            for stroke in strokes { items.append(.stroke(stroke, .nodeStroke, width: 1.2, dash: .solid)) }
            items.append(.text(labels[i], center: CGPoint(x: frames[i].midX, y: frames[i].midY), font: .body, paint: .text))
        }
        let summary = "流程图，\(n) 个框：" + graph.nodes.prefix(12).map(\.label).joined(separator: "、")
        return MermaidScene.fitted(kind: .flowchart, items: items, title: title, summary: summary)
    }

    static func heads(_ head: Head, tip: CGPoint, from: CGPoint, thick: Bool = false) -> [MermaidScene.Item] {
        switch head {
        case .none: return []
        case .arrow: return [.fill(MermaidGeometry.arrowHead(tip: tip, from: from, length: thick ? 12 : 9), .line)]
        case .cross: return [.stroke(MermaidGeometry.cross(at: MermaidGeometry.back(tip, from: from, by: 5), size: 4), .line, width: 1.4, dash: .solid)]
        case .circle:
            let center = MermaidGeometry.back(tip, from: from, by: 4)
            let circle = Path(ellipseIn: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
            return [.fill(circle, .background), .stroke(circle, .line, width: 1.2, dash: .solid)]
        }
    }

    /// 从框外一点 `outside` 指向框中心 `toward` 的线，切在形状边上的那一点。
    static func clip(from outside: CGPoint, toward center: CGPoint, frame: CGRect, shape: Shape) -> CGPoint {
        let c = CGPoint(x: frame.midX, y: frame.midY)
        let dx = outside.x - c.x, dy = outside.y - c.y
        guard abs(dx) > 0.01 || abs(dy) > 0.01 else { return c }
        let hw = frame.width / 2, hh = frame.height / 2
        let t: CGFloat
        switch shape {
        case .circle, .doubleCircle: t = hw / hypot(dx, dy)
        case .rhombus: t = 1 / (abs(dx) / hw + abs(dy) / hh)
        default: t = min(abs(dx) > 0.01 ? hw / abs(dx) : .infinity, abs(dy) > 0.01 ? hh / abs(dy) : .infinity)
        }
        return CGPoint(x: c.x + dx * min(t, 1), y: c.y + dy * min(t, 1))
    }

    /// 形状的填色路径和描边路径（圆柱、子程序框多描几笔）。
    static func shapePaths(_ shape: Shape, _ r: CGRect) -> (Path, [Path]) {
        func polygon(_ points: [CGPoint]) -> Path { Path { $0.addLines(points); $0.closeSubpath() } }
        let slant = r.height / 3
        switch shape {
        case .rect: let p = Path(roundedRect: r, cornerRadius: 3); return (p, [p])
        case .rounded: let p = Path(roundedRect: r, cornerRadius: 9); return (p, [p])
        case .stadium: let p = Path(roundedRect: r, cornerRadius: r.height / 2); return (p, [p])
        case .subroutine:
            let p = Path(roundedRect: r, cornerRadius: 2)
            let bars = Path { path in
                path.move(to: CGPoint(x: r.minX + 7, y: r.minY)); path.addLine(to: CGPoint(x: r.minX + 7, y: r.maxY))
                path.move(to: CGPoint(x: r.maxX - 7, y: r.minY)); path.addLine(to: CGPoint(x: r.maxX - 7, y: r.maxY))
            }
            return (p, [p, bars])
        case .cylinder:
            let ry: CGFloat = 7, k: CGFloat = 0.5523
            let top = CGRect(x: r.minX, y: r.minY, width: r.width, height: ry * 2)
            let outline = Path { path in
                path.move(to: CGPoint(x: r.minX, y: r.minY + ry))
                path.addLine(to: CGPoint(x: r.minX, y: r.maxY - ry))
                path.addCurve(to: CGPoint(x: r.midX, y: r.maxY), control1: CGPoint(x: r.minX, y: r.maxY - ry + k * ry),
                              control2: CGPoint(x: r.midX - k * r.width / 2, y: r.maxY))
                path.addCurve(to: CGPoint(x: r.maxX, y: r.maxY - ry), control1: CGPoint(x: r.midX + k * r.width / 2, y: r.maxY),
                              control2: CGPoint(x: r.maxX, y: r.maxY - ry + k * ry))
                path.addLine(to: CGPoint(x: r.maxX, y: r.minY + ry))
            }
            var fill = outline
            fill.addCurve(to: CGPoint(x: r.midX, y: r.minY), control1: CGPoint(x: r.maxX, y: r.minY + ry - k * ry),
                          control2: CGPoint(x: r.midX + k * r.width / 2, y: r.minY))
            fill.addCurve(to: CGPoint(x: r.minX, y: r.minY + ry), control1: CGPoint(x: r.midX - k * r.width / 2, y: r.minY),
                          control2: CGPoint(x: r.minX, y: r.minY + ry - k * ry))
            fill.closeSubpath()
            return (fill, [outline, Path(ellipseIn: top)])
        case .circle: let p = Path(ellipseIn: r); return (p, [p])
        case .doubleCircle:
            let outer = Path(ellipseIn: r)
            return (outer, [outer, Path(ellipseIn: r.insetBy(dx: 4, dy: 4))])
        case .asymmetric:
            let p = polygon([CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY),
                             CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX + 12, y: r.midY)])
            return (p, [p])
        case .rhombus:
            let p = polygon([CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)])
            return (p, [p])
        case .hexagon:
            let inset = r.height / 4
            let p = polygon([CGPoint(x: r.minX + inset, y: r.minY), CGPoint(x: r.maxX - inset, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
                             CGPoint(x: r.maxX - inset, y: r.maxY), CGPoint(x: r.minX + inset, y: r.maxY), CGPoint(x: r.minX, y: r.midY)])
            return (p, [p])
        case .parallelogram:
            let p = polygon([CGPoint(x: r.minX + slant, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX - slant, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)])
            return (p, [p])
        case .parallelogramAlt:
            let p = polygon([CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX - slant, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX + slant, y: r.maxY)])
            return (p, [p])
        case .trapezoid:
            let p = polygon([CGPoint(x: r.minX + slant, y: r.minY), CGPoint(x: r.maxX - slant, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)])
            return (p, [p])
        case .trapezoidAlt:
            let p = polygon([CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX - slant, y: r.maxY), CGPoint(x: r.minX + slant, y: r.maxY)])
            return (p, [p])
        }
    }
}

// MARK: - 时序图

enum MermaidSequence {
    struct Participant { let id: String; var label: String }
    enum Head { case arrow, none, cross, open }
    enum Event {
        case message(from: Int, to: Int, text: String, dotted: Bool, head: Head, both: Bool)
        case note(position: String, targets: [Int], text: String)
        case blockStart(kind: String, label: String)
        case divider(label: String)
        case blockEnd
    }

    static func build(lines: [String], title: String?) -> MermaidScene? {
        let messagePattern = #/^(.+?)\s*(<<-->>|<<->>|-->>|->>|--x|-x|--\)|-\)|-->|->)\s*[+-]?\s*([^:]+?)\s*(?::\s*(.*))?$/#
        let participantPattern = #/^(?:create\s+)?(participant|actor)\s+(.+?)(?:\s+as\s+(.+))?$/#
        let notePattern = #/(?i)^note\s+(left of|right of|over)\s+([^:]+?)\s*:\s*(.*)$/#
        var participants: [Participant] = []
        var index: [String: Int] = [:]
        var events: [Event] = []
        var numbered = false
        var title = title
        var openBlocks: [String] = []
        func participant(_ raw: String) -> Int {
            let id = raw.trimmingCharacters(in: .whitespaces)
            if let existing = index[id] { return existing }
            participants.append(Participant(id: id, label: id)); index[id] = participants.count - 1
            return participants.count - 1
        }
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let first = line.split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() } ?? ""
            if let match = line.wholeMatch(of: participantPattern) {
                let i = participant(String(match.2))
                if let alias = match.3 { participants[i].label = MermaidText.clean(String(alias)) }
                continue
            }
            if let match = line.wholeMatch(of: notePattern) {
                let targets = match.2.split(separator: ",").map { participant(String($0)) }
                events.append(.note(position: match.1.lowercased(), targets: targets, text: MermaidText.clean(String(match.3))))
                continue
            }
            switch first {
            case "autonumber": numbered = true; continue
            case "title", "title:":
                title = String(line.dropFirst(first.count)).trimmingCharacters(in: .whitespaces); continue
            case "activate", "deactivate", "destroy", "link", "links", "properties", "details": continue
            case "loop", "alt", "opt", "par", "critical", "break", "rect", "box":
                openBlocks.append(first)
                if first != "rect" && first != "box" {
                    events.append(.blockStart(kind: first, label: MermaidText.clean(String(line.dropFirst(first.count)))))
                }
                continue
            case "else", "and", "option":
                guard let open = openBlocks.last, open != "rect", open != "box" else { return nil }
                events.append(.divider(label: MermaidText.clean(String(line.dropFirst(first.count)))))
                continue
            case "end":
                guard let open = openBlocks.popLast() else { return nil }
                if open != "rect" && open != "box" { events.append(.blockEnd) }
                continue
            default: break
            }
            guard let match = line.wholeMatch(of: messagePattern) else { return nil }
            let arrow = String(match.2)
            let head: Head = arrow.hasSuffix(">>") ? .arrow : arrow.hasSuffix("x") ? .cross : arrow.hasSuffix(")") ? .open : .none
            events.append(.message(from: participant(String(match.1)), to: participant(String(match.3)),
                                   text: match.4.map { MermaidText.clean(String($0)) } ?? "",
                                   dotted: arrow.hasPrefix("--") || arrow.hasPrefix("<<--"), head: head, both: arrow.hasPrefix("<<")))
        }
        guard openBlocks.isEmpty, !participants.isEmpty, participants.count <= 30, events.count <= 400 else { return nil }
        return layout(participants, events, numbered: numbered, title: title)
    }

    static func layout(_ participants: [Participant], _ events: [Event], numbered: Bool, title: String?) -> MermaidScene {
        let margin: CGFloat = 12
        let labels = participants.map { MermaidText.wrap($0.label, maxWidth: 140, .body) }
        let boxes = labels.map { lines -> CGSize in
            let text = MermaidText.size(lines, .body)
            return CGSize(width: max(text.width + 24, 64), height: text.height + 16)
        }
        let boxHeight = boxes.map(\.height).max() ?? 30
        let count = participants.count
        var gaps = (0..<max(0, count - 1)).map { (boxes[$0].width + boxes[$0 + 1].width) / 2 + 24 }
        var leftExtra: CGFloat = 0, rightExtra: CGFloat = 0
        func widen(_ from: Int, _ to: Int, need: CGFloat) {
            guard from < to else { return }
            let have = gaps[from..<to].reduce(0, +)
            guard have < need else { return }
            let add = (need - have) / CGFloat(to - from)
            for i in from..<to { gaps[i] += add }
        }
        // 每条消息、注释按顺序撑开要的间距。
        var number = 0
        var messageLines: [[String]] = []
        var noteLines: [[String]] = []
        for event in events {
            switch event {
            case let .message(from, to, text, _, _, _):
                number += 1
                let lines = MermaidText.wrap((numbered ? "\(number). " : "") + text, maxWidth: 220, .small)
                messageLines.append(lines)
                let width = MermaidText.size(lines, .small).width
                if from == to {
                    if from < count - 1 { widen(from, from + 1, need: width + 50 + boxes[from + 1].width / 2) }
                    else { rightExtra = max(rightExtra, width + 50 - boxes[from].width / 2) }
                } else { widen(min(from, to), max(from, to), need: width + 30) }
            case let .note(position, targets, text):
                let lines = MermaidText.wrap(text, maxWidth: 180, .small)
                noteLines.append(lines)
                let width = MermaidText.size(lines, .small).width + 16
                guard let first = targets.min(), let last = targets.max() else { continue }
                switch position {
                case "left of":
                    if first > 0 { widen(first - 1, first, need: width + 20 + boxes[first - 1].width / 2) }
                    else { leftExtra = max(leftExtra, width + 10 - boxes[first].width / 2) }
                case "right of":
                    if last < count - 1 { widen(last, last + 1, need: width + 20 + boxes[last + 1].width / 2) }
                    else { rightExtra = max(rightExtra, width + 10 - boxes[last].width / 2) }
                default:
                    if first == last {
                        if first > 0 { widen(first - 1, first, need: width / 2 + boxes[first - 1].width / 2 + 8) }
                        else { leftExtra = max(leftExtra, width / 2 - boxes[first].width / 2) }
                        if first < count - 1 { widen(first, first + 1, need: width / 2 + boxes[first + 1].width / 2 + 8) }
                        else { rightExtra = max(rightExtra, width / 2 - boxes[first].width / 2) }
                    } else { widen(first, last, need: width - 40) }
                }
            default: break
            }
        }
        leftExtra = max(0, leftExtra) + 14
        rightExtra = max(0, rightExtra) + 14
        var centers: [CGFloat] = []
        var x = margin + leftExtra + boxes[0].width / 2
        for i in 0..<count {
            if i > 0 { x += gaps[i - 1] }
            centers.append(x)
        }
        let width = x + boxes[count - 1].width / 2 + rightExtra + margin
        let titleLines = title.map { MermaidText.wrap($0, maxWidth: max(200, width - 2 * margin), .bold) }
        let top = margin + (titleLines.map { MermaidText.size($0, .bold).height + 10 } ?? 0)

        var items: [MermaidScene.Item] = []
        var frames: [MermaidScene.Item] = []
        var foreground: [MermaidScene.Item] = []
        var y = top + boxHeight + 22
        struct OpenBlock { var kind: String; var label: String; var top: CGFloat; var dividers: [(CGFloat, String)]; var touched: Set<Int> }
        var stack: [OpenBlock] = []
        func touch(_ participants: [Int]) { for i in stack.indices { stack[i].touched.formUnion(participants) } }
        var messageIndex = 0, noteIndex = 0
        for event in events {
            switch event {
            case let .message(from, to, _, dotted, head, both):
                let lines = messageLines[messageIndex]; messageIndex += 1
                let textSize = MermaidText.size(lines, .small)
                touch([from, to])
                let dash: MermaidScene.Dash = dotted ? .dashed : .solid
                if from == to {
                    let x0 = centers[from], loopTop = y, loopBottom = y + max(24, textSize.height + 6)
                    let path = Path { path in
                        path.move(to: CGPoint(x: x0, y: loopTop)); path.addLine(to: CGPoint(x: x0 + 34, y: loopTop))
                        path.addLine(to: CGPoint(x: x0 + 34, y: loopBottom)); path.addLine(to: CGPoint(x: x0 + 6, y: loopBottom))
                    }
                    foreground.append(.stroke(path, .line, width: 1.2, dash: dash))
                    foreground += messageHead(head, tip: CGPoint(x: x0 + 1, y: loopBottom), from: CGPoint(x: x0 + 34, y: loopBottom))
                    foreground.append(.text(lines, center: CGPoint(x: x0 + 42 + textSize.width / 2, y: (loopTop + loopBottom) / 2), font: .small, paint: .text))
                    y = loopBottom + 18
                } else {
                    let textCenter = y + textSize.height / 2
                    let lineY = y + textSize.height + 6
                    let start = CGPoint(x: centers[from], y: lineY), end = CGPoint(x: centers[to], y: lineY)
                    let lineStart = both ? MermaidGeometry.back(start, from: end, by: 6) : start
                    let lineEnd = head == .arrow || head == .open ? MermaidGeometry.back(end, from: start, by: 6) : end
                    foreground.append(.stroke(Path { $0.move(to: lineStart); $0.addLine(to: lineEnd) }, .line, width: 1.2, dash: dash))
                    foreground += messageHead(head, tip: end, from: start)
                    if both { foreground += messageHead(head, tip: start, from: end) }
                    if !lines.joined().isEmpty {
                        // 字底下垫一块底色，跨过中间的虚线时不花。
                        let center = CGPoint(x: (start.x + end.x) / 2, y: textCenter)
                        let patch = CGRect(x: center.x - textSize.width / 2 - 3, y: center.y - textSize.height / 2 - 1, width: textSize.width + 6, height: textSize.height + 2)
                        foreground.append(.fill(Path(roundedRect: patch, cornerRadius: 3), .background))
                        foreground.append(.text(lines, center: center, font: .small, paint: .text))
                    }
                    y = lineY + 16
                }
            case let .note(position, targets, _):
                let lines = noteLines[noteIndex]; noteIndex += 1
                let size = MermaidText.size(lines, .small)
                let noteWidth = size.width + 16, noteHeight = size.height + 12
                guard let first = targets.min(), let last = targets.max() else { continue }
                touch(targets)
                let rect: CGRect
                switch position {
                case "left of": rect = CGRect(x: centers[first] - 10 - noteWidth, y: y, width: noteWidth, height: noteHeight)
                case "right of": rect = CGRect(x: centers[last] + 10, y: y, width: noteWidth, height: noteHeight)
                default:
                    let span = max(noteWidth, centers[last] - centers[first] + 40)
                    rect = CGRect(x: (centers[first] + centers[last]) / 2 - span / 2, y: y, width: span, height: noteHeight)
                }
                let shape = Path(roundedRect: rect, cornerRadius: 3)
                foreground.append(.fill(shape, .noteFill))
                foreground.append(.stroke(shape, .noteStroke, width: 1, dash: .solid))
                foreground.append(.text(lines, center: CGPoint(x: rect.midX, y: rect.midY), font: .small, paint: .text))
                y += noteHeight + 14
            case let .blockStart(kind, label):
                stack.append(OpenBlock(kind: kind, label: label, top: y, dividers: [], touched: []))
                y += 26
            case let .divider(label):
                if !stack.isEmpty { stack[stack.count - 1].dividers.append((y, label)) }
                y += 24
            case .blockEnd:
                guard let block = stack.popLast() else { continue }
                let depth = CGFloat(stack.count)
                let involved = block.touched.isEmpty ? Set(0..<count) : block.touched
                let pad = max(8, 26 - depth * 7)
                let left = centers[involved.min()!] - pad - (involved.count == 1 ? 24 : 0)
                let right = centers[involved.max()!] + pad + (involved.count == 1 ? 48 : 0)
                let rect = CGRect(x: left, y: block.top - 6, width: right - left, height: y - block.top)
                frames.append(.stroke(Path(rect), .frame, width: 1, dash: .solid))
                let tagText = [block.kind]
                let tagSize = MermaidText.size(tagText, .bold)
                let tag = CGRect(x: rect.minX, y: rect.minY, width: tagSize.width + 12, height: tagSize.height + 4)
                let tagShape = Path { $0.addLines([CGPoint(x: tag.minX, y: tag.minY), CGPoint(x: tag.maxX, y: tag.minY),
                                                   CGPoint(x: tag.maxX, y: tag.maxY - 5), CGPoint(x: tag.maxX - 5, y: tag.maxY),
                                                   CGPoint(x: tag.minX, y: tag.maxY)]); $0.closeSubpath() }
                frames.append(.fill(tagShape, .background))
                frames.append(.fill(tagShape, .frameFill))
                frames.append(.text(tagText, center: CGPoint(x: tag.midX, y: tag.midY), font: .bold, paint: .secondaryText))
                if !block.label.isEmpty {
                    let text = ["[\(block.label)]"]
                    frames.append(.text(text, center: CGPoint(x: tag.maxX + 6 + MermaidText.width(text[0], .small) / 2, y: tag.midY), font: .small, paint: .secondaryText))
                }
                for (dividerY, label) in block.dividers {
                    frames.append(.stroke(Path { $0.move(to: CGPoint(x: rect.minX, y: dividerY - 2)); $0.addLine(to: CGPoint(x: rect.maxX, y: dividerY - 2)) },
                                          .frame, width: 1, dash: .dashed))
                    if !label.isEmpty {
                        let text = ["[\(label)]"]
                        frames.append(.text(text, center: CGPoint(x: rect.minX + 8 + MermaidText.width(text[0], .small) / 2, y: dividerY + 9), font: .small, paint: .secondaryText))
                    }
                }
                y += 12
                if !stack.isEmpty { stack[stack.count - 1].touched.formUnion(involved) }
            }
        }
        let bottom = y + 4
        if let titleLines {
            items.append(.text(titleLines, center: CGPoint(x: width / 2, y: margin + MermaidText.size(titleLines, .bold).height / 2), font: .bold, paint: .text))
        }
        for i in 0..<count {
            let lifeline = Path { $0.move(to: CGPoint(x: centers[i], y: top + boxHeight)); $0.addLine(to: CGPoint(x: centers[i], y: bottom)) }
            items.append(.stroke(lifeline, .frame, width: 1, dash: .dashed))
        }
        items += frames
        for i in 0..<count {
            let rect = CGRect(x: centers[i] - boxes[i].width / 2, y: top, width: boxes[i].width, height: boxHeight)
            let shape = Path(roundedRect: rect, cornerRadius: 5)
            items.append(.fill(shape, .nodeFill))
            items.append(.stroke(shape, .nodeStroke, width: 1.2, dash: .solid))
            items.append(.text(labels[i], center: CGPoint(x: rect.midX, y: rect.midY), font: .body, paint: .text))
        }
        items += foreground
        let summary = "时序图：" + participants.map(\.label).joined(separator: "、") + "之间的 \(messageLines.count) 条消息"
        return MermaidScene(kind: .sequence, size: CGSize(width: ceil(width), height: ceil(bottom + margin)), items: items, summary: summary)
    }

    static func messageHead(_ head: Head, tip: CGPoint, from: CGPoint) -> [MermaidScene.Item] {
        switch head {
        case .arrow: return [.fill(MermaidGeometry.arrowHead(tip: tip, from: from), .line)]
        case .open: return [.stroke(MermaidGeometry.openHead(tip: tip, from: from), .line, width: 1.2, dash: .solid)]
        case .cross: return [.stroke(MermaidGeometry.cross(at: MermaidGeometry.back(tip, from: from, by: 6)), .line, width: 1.4, dash: .solid)]
        case .none: return []
        }
    }
}

// MARK: - 饼图

enum MermaidPie {
    static func build(header: String, lines: [String], title: String?) -> MermaidScene? {
        let slicePattern = #/^\s*(?:"(.+)"|([^:]+?))\s*:\s*([0-9]+(?:\.[0-9]+)?)\s*$/#
        var title = title
        var showData = false
        // `pie showData title 标题` 也可以写在第一行。
        var rest = header.dropFirst(3).trimmingCharacters(in: .whitespaces)
        if rest.lowercased().hasPrefix("showdata") { showData = true; rest = rest.dropFirst(8).trimmingCharacters(in: .whitespaces) }
        if rest.lowercased().hasPrefix("title") { title = String(rest.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
        else if !rest.isEmpty { return nil }
        var slices: [(label: String, value: Double)] = []
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let lower = line.lowercased()
            if lower.hasPrefix("title") { title = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces); continue }
            if lower == "showdata" { showData = true; continue }
            if lower.hasPrefix("acctitle") || lower.hasPrefix("accdescr") { continue }
            guard let match = line.wholeMatch(of: slicePattern), let value = Double(match.3) else { return nil }
            if value > 0 { slices.append((MermaidText.clean(String(match.1 ?? match.2 ?? "")), value)) }
        }
        let total = slices.reduce(0) { $0 + $1.value }
        guard !slices.isEmpty, slices.count <= 40, total > 0 else { return nil }

        let margin: CGFloat = 12, radius: CGFloat = 84
        let titleLines = title.map { MermaidText.wrap($0, maxWidth: 280, .bold) }
        let titleHeight = titleLines.map { MermaidText.size($0, .bold).height + 10 } ?? 0
        func percent(_ value: Double) -> String {
            let p = value / total * 100
            return p >= 10 || p == p.rounded() ? String(format: "%.0f%%", p) : String(format: "%.1f%%", p)
        }
        func number(_ value: Double) -> String { value == value.rounded() ? String(Int(value)) : String(value) }
        let legend = slices.map { slice -> [String] in
            MermaidText.wrap(slice.label + "  " + percent(slice.value) + (showData ? "（\(number(slice.value))）" : ""), maxWidth: 240, .small)
        }
        let legendSizes = legend.map { MermaidText.size($0, .small) }
        let legendWidth = (legendSizes.map(\.width).max() ?? 0) + 18
        let width = max(radius * 2, legendWidth, titleLines.map { MermaidText.size($0, .bold).width } ?? 0) + 2 * margin
        let center = CGPoint(x: width / 2, y: margin + titleHeight + radius)
        var items: [MermaidScene.Item] = []
        if let titleLines {
            items.append(.text(titleLines, center: CGPoint(x: width / 2, y: margin + MermaidText.size(titleLines, .bold).height / 2), font: .bold, paint: .text))
        }
        var angle = -Double.pi / 2
        for (i, slice) in slices.enumerated() {
            let sweep = slice.value / total * 2 * .pi
            let path = Path { path in
                path.move(to: center)
                path.addArc(center: center, radius: radius, startAngle: .radians(angle), endAngle: .radians(angle + sweep), clockwise: false)
                path.closeSubpath()
            }
            items.append(.fill(path, .slice(i)))
            if slices.count > 1 { items.append(.stroke(path, .background, width: 1.5, dash: .solid)) }
            if sweep >= 0.4 {
                let middle = angle + sweep / 2
                items.append(.text([percent(slice.value)], center: CGPoint(x: center.x + cos(middle) * radius * 0.64, y: center.y + sin(middle) * radius * 0.64),
                                   font: .small, paint: .onSlice))
            }
            angle += sweep
        }
        var y = center.y + radius + 16
        let left = (width - legendWidth) / 2
        for (i, lines) in legend.enumerated() {
            let size = legendSizes[i]
            items.append(.fill(Path(roundedRect: CGRect(x: left, y: y + 3, width: 10, height: 10), cornerRadius: 2), .slice(i)))
            items.append(.text(lines, center: CGPoint(x: left + 18 + size.width / 2, y: y + size.height / 2), font: .small, paint: .text))
            y += size.height + 6
        }
        let summary = "饼图" + (title.map { "：\($0)" } ?? "") + "。" + slices.map { "\($0.label) \(percent($0.value))" }.joined(separator: "，")
        return MermaidScene(kind: .pie, size: CGSize(width: ceil(width), height: ceil(y + margin - 6)), items: items, summary: summary)
    }
}

// MARK: - 画

/// 代码框一样的卡片：上面一条写"流程图"等、看代码、复制代码；下面是图，比可用宽度宽就左右滑（同公式块）。
/// 卡片高度只由图定（列表事先量好的高度不变）；代码在弹出的一页里看，不在原地展开。
struct MarkdownMermaidBlock: View {
    let scene: MermaidScene
    let code: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeStyle) private var theme
    @State private var showsCode = false

    private var border: Color { Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.07) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(scene.kind.rawValue)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.secondaryText)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                Spacer(minLength: 8)
                Button {
                    showsCode = true
                } label: {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.secondaryText)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("看代码")
                CopyFeedbackButton(accessibilityLabel: "复制代码", normalColor: theme.secondaryText, frameSize: 32) {
                    AppClipboard.copy(code)
                }
                .padding(.trailing, 6)
            }
            .background(theme.controlSurface)
            border.frame(height: 0.5)
            GeometryReader { proxy in
                if scene.size.width + 24 <= proxy.size.width {
                    canvas.padding(.vertical, 12).frame(maxWidth: .infinity)
                } else {
                    ScrollView(.horizontal, showsIndicators: true) {
                        canvas.padding(12)
                    }
                }
            }
            .frame(height: scene.size.height + 24)
        }
        .background(theme.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(border, lineWidth: 0.5)
        }
        .sheet(isPresented: $showsCode) {
            NavigationStack {
                ScrollView([.vertical, .horizontal]) {
                    Text(code.trimmingCharacters(in: .newlines))
                        .font(.system(size: 14, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .navigationTitle(scene.kind.rawValue + "代码")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成") { showsCode = false }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        CopyFeedbackButton(accessibilityLabel: "复制代码", normalColor: .accentColor, frameSize: 32) {
                            AppClipboard.copy(code)
                        }
                    }
                }
            }
        }
    }

    private var canvas: some View {
        let colors = palette
        return Canvas { context, _ in
            for item in scene.items {
                switch item {
                case let .fill(path, paint):
                    context.fill(path, with: .color(colors(paint)))
                case let .stroke(path, paint, width, dash):
                    let pattern: [CGFloat] = dash == .dashed ? [5, 4] : dash == .dotted ? [2, 3] : []
                    context.stroke(path, with: .color(colors(paint)),
                                   style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: pattern))
                case let .text(lines, center, font, paint):
                    let lineHeight = MermaidText.lineHeight(font)
                    let swiftFont: Font = font == .body ? .system(size: 14) : font == .small ? .system(size: 12) : .system(size: 13, weight: .semibold)
                    for (i, line) in lines.enumerated() {
                        let y = center.y - CGFloat(lines.count) * lineHeight / 2 + lineHeight * (CGFloat(i) + 0.5)
                        context.draw(Text(line).font(swiftFont).foregroundColor(colors(paint)), at: CGPoint(x: center.x, y: y), anchor: .center)
                    }
                }
            }
        }
        .frame(width: scene.size.width, height: scene.size.height)
        .accessibilityElement()
        .accessibilityLabel(scene.summary)
    }

    /// 用途 → 颜色：框用强调色淡底，线和次要字用次要文字色，注释用淡黄，饼图用系统色。
    private var palette: (MermaidScene.Paint) -> Color {
        let dark = colorScheme == .dark
        let theme = theme
        let slices: [Color] = [Color(.systemBlue), Color(.systemOrange), Color(.systemGreen), Color(.systemPurple), Color(.systemRed),
                               Color(.systemTeal), Color(.systemYellow), Color(.systemPink), Color(.systemIndigo), Color(.systemBrown)]
        return { paint in
            switch paint {
            case .nodeFill: return theme.accent.opacity(dark ? 0.2 : 0.11)
            case .nodeStroke: return theme.accent.opacity(0.75)
            case .line: return theme.secondaryText
            case .text: return theme.primaryText
            case .secondaryText: return theme.secondaryText
            case .noteFill: return Color(.systemYellow).opacity(dark ? 0.22 : 0.2)
            case .noteStroke: return Color(.systemYellow).opacity(0.75)
            case .frame: return theme.secondaryText.opacity(0.55)
            case .frameFill: return theme.secondaryText.opacity(dark ? 0.1 : 0.07)
            case .background: return theme.elevatedSurface
            case .onSlice: return .white
            case .slice(let i): return slices[i % slices.count].opacity(dark ? 0.85 : 0.9)
            }
        }
    }
}
