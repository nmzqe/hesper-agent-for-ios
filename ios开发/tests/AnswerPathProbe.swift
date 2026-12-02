// Appended only to the isolated simulator app (prepare-streaming-regressions.mjs). Measurement only.
//
// 2026-10-05 正文越写越卡（本机 SSE 压测：10 万字 Markdown 正文每口从 16ms 涨到 230ms，同样长的思考持平）。
// 用户问"思考和正文不应该是一样的吗"。这里数每一层每口被重算几次：消息气泡、整篇正文、每页、每块、
// 块里的 Markdown 视图、正在写的尾巴，页/块的测高与摆放，列表的每轮提交，以及新建了多少个块。
// 尺子按采样间隔取差值、除以发布次数，看哪一项随正文长度增长。只在回归副本里注入，正式 App 不带。
enum AnswerPathProbe {
    enum Point: Int, CaseIterable {
        case bubbleBody, documentBody, pageBody, blockBody, markdownBlockBody, tailBody
        case pageMeasure, pagePlaceMeasure, blockMeasure, blockPlace, listApply, blockCreated
        // 2026-10-06 封存页：新建宿主、宿主当场量高（缓存未命中）、页里报回的自然高度和存的不一样。
        case sealedHostCreated, sealedMeasure, sealedReport

        var name: String {
            switch self {
            case .bubbleBody: return "bubbleBody"
            case .documentBody: return "documentBody"
            case .pageBody: return "pageBody"
            case .blockBody: return "blockBody"
            case .markdownBlockBody: return "markdownBlockBody"
            case .tailBody: return "tailBody"
            case .pageMeasure: return "pageMeasure"
            case .pagePlaceMeasure: return "pagePlaceMeasure"
            case .blockMeasure: return "blockMeasure"
            case .blockPlace: return "blockPlace"
            case .listApply: return "listApply"
            case .blockCreated: return "blockCreated"
            case .sealedHostCreated: return "sealedHostCreated"
            case .sealedMeasure: return "sealedMeasure"
            case .sealedReport: return "sealedReport"
            }
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var counts = [Int](repeating: 0, count: Point.allCases.count)

    /// 视图的 body 里用 `let _ = AnswerPathProbe.note(...)`，所以有返回值。
    @discardableResult
    static func note(_ point: Point) -> Bool {
        lock.lock()
        counts[point.rawValue] &+= 1
        lock.unlock()
        return true
    }

    /// 2026-10-06：封存页宿主当场量高时用的宽度（最多 200 个），看同一页为什么量两次。
    nonisolated(unsafe) static var sealedMeasureWidths: [Double] = []
    /// 2026-10-06：宿主当场量高花的总毫秒、新建宿主花的总毫秒。
    nonisolated(unsafe) static var sealedMeasureMS: Double = 0
    nonisolated(unsafe) static var sealedCreateMS: Double = 0
    static func noteSealedMeasure(width: CGFloat) {
        lock.lock()
        counts[Point.sealedMeasure.rawValue] &+= 1
        if sealedMeasureWidths.count < 200 { sealedMeasureWidths.append(Double(width)) }
        lock.unlock()
    }

    /// 2026-10-06：封存页的 Key 变了是哪几项变了（最多 200 条）。
    nonisolated(unsafe) static var sealedKeyChanges: [String] = []
    static func noteSealedKeyChange(_ parts: [String]) {
        lock.lock()
        if sealedKeyChanges.count < 200 { sealedKeyChanges.append(parts.joined(separator: "+")) }
        lock.unlock()
    }

    static func snapshot() -> [Int] {
        lock.lock(); defer { lock.unlock() }
        return counts
    }
}
