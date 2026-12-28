// 第 319 条：PDF 转 Word 的"读"那一半。把一页拆成原料：每个字（字体、字号、粗斜体、颜色、位置）、
// 线和底色块（认表格、下划线、底色用）、图片（位置 + 能直接放进 Word 的数据）、复杂图形的范围（图表、公式这类，后面截图）、链接。
// 坐标统一成"左上角是原点、往下是 y 增大"的磅，按页面显示的方向（已经转过页面旋转）。
// 字用系统的 PDFKit 取（它会解码各种字体编码）；线、图片、底色自己扫内容流（带坐标变换 q/Q/cm，进表单对象）。

import Foundation
import PDFKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
typealias PDFWordFont = UIFont
typealias PDFWordColor = UIColor
#else
import AppKit
typealias PDFWordFont = NSFont
typealias PDFWordColor = NSColor
#endif

struct PDFWordGlyph {
    var text: String
    var rect: CGRect
    var fontName: String
    var size: CGFloat
    var bold: Bool
    var italic: Bool
    /// 六位十六进制；黑色 nil。
    var color: String?
    /// 在 PDFKit 字符串里的位置（判断两字之间原来有没有空格）。
    var index: Int
    /// 前面原来有空格（PDFKit 的字符串里，和上一个字之间隔着空格）。
    var spaceBefore: Bool
    var isMath: Bool
    /// 字形本身（墨迹）的框：认上下标用（选区的框是整行高，看不出抬高、压低）。对不上的时候是 nil。
    var ink: CGRect? = nil
    // 排版时补上的：下划线、删除线、文字底色、链接（从页面上的线、底色块、链接区域对出来）。
    var underline = false
    var strike = false
    var shading: String? = nil
    var link: String? = nil
}

struct PDFWordRule {
    /// 线的范围（横线高度很小，竖线宽度很小）。
    var rect: CGRect
    var color: String
    var isHorizontal: Bool { rect.width >= rect.height }
}

struct PDFWordFill {
    var rect: CGRect
    var color: String
}

struct PDFWordPicture {
    var rect: CGRect
    var data: Data
    var format: String
    /// 数据是从页面画面截的（图片本身解不开），压在上面的字也在图里。
    var rendered: Bool
}

struct PDFWordLink {
    var rect: CGRect
    var url: String
}

struct PDFWordPage {
    var index: Int
    var size: CGSize
    var glyphs: [PDFWordGlyph] = []
    var rules: [PDFWordRule] = []
    var fills: [PDFWordFill] = []
    var pictures: [PDFWordPicture] = []
    /// 曲线、斜线、非矩形填充这类"画出来的图"的范围（图表、示意图、公式里的根号分数线）。
    var drawings: [CGRect] = []
    var links: [PDFWordLink] = []
    var scanFailed = false
    /// 扫描页认字以后，原来的整页图留在这里（放在这页文字后面）。
    var scanImages: [PDFWordPicture] = []
}

enum PDFWordReader {
    /// 页面转成"左上角原点"的坐标变换（PDF 用户空间 → 显示坐标）。
    static func displayTransform(for page: PDFPage) -> (transform: CGAffineTransform, size: CGSize) {
        let box = page.bounds(for: .cropBox)
        let rotation = ((page.rotation % 360) + 360) % 360
        let size = rotation == 90 || rotation == 270 ? CGSize(width: box.height, height: box.width) : box.size
        // 先挪到裁剪框原点，再按旋转转，最后翻成 y 往下。
        var transform = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        switch rotation {
        case 90: transform = transform.concatenating(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: box.width))
        case 180: transform = transform.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: box.width, ty: box.height))
        case 270: transform = transform.concatenating(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: box.height, ty: 0))
        default: break
        }
        transform = transform.concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height))
        return (transform, size)
    }

    static func read(page: PDFPage, index: Int) -> PDFWordPage {
        let (transform, size) = displayTransform(for: page)
        var result = PDFWordPage(index: index, size: size)
        result.glyphs = glyphs(of: page, transform: transform)
        let scan = GraphicsScan(page: page, transform: transform, pageSize: size)
        scan.run()
        result.rules = scan.rules
        result.fills = scan.fills
        result.pictures = scan.pictures
        result.drawings = scan.drawings
        result.scanFailed = scan.failed
        for annotation in page.annotations {
            guard let url = annotation.url ?? (annotation.action as? PDFActionURL)?.url,
                  ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { continue }
            result.links.append(PDFWordLink(rect: annotation.bounds.applying(transform).standardized, url: url.absoluteString))
        }
        return result
    }

    // MARK: - 字

    private static func glyphs(of page: PDFPage, transform: CGAffineTransform) -> [PDFWordGlyph] {
        guard let attributed = page.attributedString, attributed.length > 0 else { return [] }
        let string = attributed.string as NSString
        var glyphs: [PDFWordGlyph] = []
        var styleCache: [String: (family: String, bold: Bool, italic: Bool, math: Bool)] = [:]
        var sawSpace = false
        // characterBounds(at:) 的下标不算 PDFKit 补的换行（有的文件也不算补的空格）：数着换行换算，再核对位置，对不上就往后找两个。
        var newlinesBefore = [Int](repeating: 0, count: string.length + 1)
        for index in 0..<string.length {
            let unit = string.character(at: index)
            newlinesBefore[index + 1] = newlinesBefore[index] + (unit == 0x0A || unit == 0x0D ? 1 : 0)
        }
        var drift = 0
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length)) { attributes, range, _ in
            let font = attributes[.font] as? PDFWordFont
            let name = font?.fontName ?? ""
            let size = font?.pointSize ?? 0
            let style: (family: String, bold: Bool, italic: Bool, math: Bool)
            if let cached = styleCache[name] {
                style = cached
            } else {
                style = fontStyle(name: name, font: font)
                styleCache[name] = style
            }
            let color = hexColor(attributes[.foregroundColor])
            // 按字（含组合字符、emoji）走，不按 UTF-16。
            string.enumerateSubstrings(in: range, options: .byComposedCharacterSequences) { substring, subrange, _, _ in
                guard let substring else { return }
                if substring.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) {
                    sawSpace = true
                    return
                }
                // characterBounds(at:) 的下标不算 PDFKit 自己补的换行，几行以后就错位了；按字取选区的框才准（框是整行高，不是字形的墨迹）。
                guard let selection = page.selection(for: subrange) else { return }
                let bounds = selection.bounds(for: page)
                guard bounds.width > 0 || bounds.height > 0 else { return }
                let rect = bounds.applying(transform).standardized
                var ink: CGRect?
                for extra in 0...3 {
                    let index = subrange.location - newlinesBefore[subrange.location] - drift - extra
                    guard index >= 0 else { break }
                    let candidate = page.characterBounds(at: index).applying(transform).standardized
                    if candidate.width > 0 || candidate.height > 0, abs(candidate.midX - rect.midX) <= max(1.5, rect.width * 0.6) {
                        ink = candidate
                        drift += extra
                        break
                    }
                }
                let math = style.math || substring.unicodeScalars.contains { isMathScalar($0) }
                glyphs.append(PDFWordGlyph(text: normalizedRadicals(substring), rect: rect, fontName: style.family, size: size,
                                           bold: style.bold, italic: style.italic, color: color,
                                           index: subrange.location, spaceBefore: sawSpace, isMath: math, ink: ink))
                sawSpace = false
            }
        }
        return glyphs
    }

    /// 有的 PDF 把"工""文"这类字记成长得一样的康熙部首（⼯ U+2F2F），复制出来搜不到；换回普通汉字（只换部首这两段）。
    static func normalizedRadicals(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { (0x2E80...0x2FDF).contains($0.value) }) else { return text }
        var out = ""
        for scalar in text.unicodeScalars {
            if (0x2E80...0x2FDF).contains(scalar.value) {
                out += String(scalar).precomposedStringWithCompatibilityMapping
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// 字体的家族名、粗、斜、是不是数学字体。PDF 里的字体名常是 PostScript 名（"ABCDEF+TimesNewRomanPS-BoldMT"），
    /// 去掉子集前缀和样式尾巴、拆开驼峰，得到 Word 认识的家族名；系统里装着这个字体时直接用系统给的家族名。
    static func fontStyle(name rawName: String, font: PDFWordFont?) -> (family: String, bold: Bool, italic: Bool, math: Bool) {
        var name = rawName
        if let plus = name.firstIndex(of: "+"), name.distance(from: name.startIndex, to: plus) == 6 {
            name = String(name[name.index(after: plus)...])
        }
        let lower = name.lowercased()
        let bold = ["bold", "black", "heavy", "semibold", "demi", "-w6", "-w7", "-w8", "-w9", "medium"].contains { lower.contains($0) }
            && !lower.contains("semilight")
        let italic = lower.contains("italic") || lower.contains("oblique") || lower.hasSuffix("-it") || lower.contains("-it,")
        let math = ["cmmi", "cmsy", "cmex", "msam", "msbm", "math", "stix", "symbol", "mtextra", "esint", "rsfs", "eufm", "lmmath", "cmbsy"]
            .contains { lower.contains($0) }
        var family = familyName(fromPostScript: name)
        if let font {
            #if canImport(UIKit)
            let systemFamily = font.familyName
            #else
            let systemFamily = font.familyName ?? ""
            #endif
            let fontPS = font.fontName.lowercased()
            // 系统里真有这个字体（PostScript 名对得上）才信它的家族名；不然是替身字体。
            if !systemFamily.isEmpty, fontPS == lower || fontPS == name.lowercased() {
                family = systemFamily
            }
        }
        return (family, bold, italic, math)
    }

    private static let knownFamilies: [String: String] = [
        "simsun": "SimSun", "nsimsun": "NSimSun", "simhei": "SimHei", "kaiti": "KaiTi", "kaiti_gb2312": "KaiTi_GB2312",
        "fangsong": "FangSong", "fangsong_gb2312": "FangSong_GB2312", "microsoftyahei": "Microsoft YaHei", "microsoftyaheiui": "Microsoft YaHei UI",
        "dengxian": "DengXian", "stsong": "STSong", "stkaiti": "STKaiti", "stheiti": "STHeiti", "stfangsong": "STFangsong",
        "songti": "Songti SC", "songtisc": "Songti SC", "pingfangsc": "PingFang SC", "hiraginosansgb": "Hiragino Sans GB",
        "sourcehansanscn": "Source Han Sans CN", "sourcehanserifcn": "Source Han Serif CN", "notosanscjksc": "Noto Sans CJK SC",
        "notoserifcjksc": "Noto Serif CJK SC", "timesnewroman": "Times New Roman", "timesnewromanps": "Times New Roman",
        "arial": "Arial", "arialmt": "Arial", "arialnarrow": "Arial Narrow", "couriernew": "Courier New", "couriernewps": "Courier New",
        "calibri": "Calibri", "cambria": "Cambria", "cambriamath": "Cambria Math", "georgia": "Georgia", "verdana": "Verdana",
        "tahoma": "Tahoma", "helvetica": "Helvetica", "helveticaneue": "Helvetica Neue", "times": "Times New Roman", "courier": "Courier New",
        "symbolmt": "Symbol", "wingdings": "Wingdings", "garamond": "Garamond", "palatino": "Palatino Linotype", "bookantiqua": "Book Antiqua",
        "segoeui": "Segoe UI", "consolas": "Consolas", "menlo": "Menlo", "monaco": "Monaco"
    ]

    static func familyName(fromPostScript name: String) -> String {
        var base = name
        for separator in ["-", ","] {
            if let range = base.range(of: separator) { base = String(base[..<range.lowerBound]) }
        }
        let key = base.lowercased()
        if let known = knownFamilies[key] { return known }
        var trimmed = base
        for suffix in ["PSMT", "PS", "MT"] where trimmed.hasSuffix(suffix) && trimmed.count > suffix.count + 2 {
            trimmed = String(trimmed.dropLast(suffix.count))
            break
        }
        if let known = knownFamilies[trimmed.lowercased()] { return known }
        // 驼峰拆开："TimesNewRoman" → "Times New Roman"；中文名、全大写的不动。
        guard trimmed.unicodeScalars.allSatisfy({ $0.isASCII }) else { return trimmed }
        var out = ""
        var previous: Character?
        for character in trimmed {
            if let previous, character.isUppercase, previous.isLowercase { out.append(" ") }
            out.append(character)
            previous = character
        }
        return out.isEmpty ? "Times New Roman" : out
    }

    static func isMathScalar(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (0x2200...0x22FF).contains(value) || (0x27C0...0x27EF).contains(value) || (0x2980...0x2AFF).contains(value)
            || (0x1D400...0x1D7FF).contains(value) || value == 0x221A || value == 0x2211 || value == 0x222B
    }

    static func hexColor(_ value: Any?) -> String? {
        let cgColor: CGColor?
        if let color = value as? PDFWordColor {
            cgColor = color.cgColor
        } else if let value, CFGetTypeID(value as CFTypeRef) == CGColor.typeID {
            cgColor = (value as! CGColor)
        } else {
            cgColor = nil
        }
        guard let cgColor, let rgb = rgbComponents(cgColor) else { return nil }
        return hex(rgb)
    }

    static func rgbComponents(_ color: CGColor) -> (CGFloat, CGFloat, CGFloat)? {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = color.converted(to: srgb, intent: .defaultIntent, options: nil),
              let components = converted.components, components.count >= 3 else { return nil }
        return (components[0], components[1], components[2])
    }

    /// 接近黑色的写 nil（Word 默认黑）。
    static func hex(_ rgb: (CGFloat, CGFloat, CGFloat), blackIsNil: Bool = true) -> String? {
        let r = Int((max(0, min(1, rgb.0)) * 255).rounded()), g = Int((max(0, min(1, rgb.1)) * 255).rounded())
        let b = Int((max(0, min(1, rgb.2)) * 255).rounded())
        if blackIsNil, r < 24, g < 24, b < 24 { return nil }
        return String(format: "%02X%02X%02X", r, g, b)
    }
}

// MARK: - 内容流扫描（线、底色、图片、图形）

private final class GraphicsScan {
    struct State {
        var ctm: CGAffineTransform
        var lineWidth: CGFloat = 1
        var strokeRGB: (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        var fillRGB: (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        var strokeComponents = 1
        var fillComponents = 1
    }
    enum Segment {
        case line(CGPoint, CGPoint)
        case curve(CGPoint, CGPoint)
        case rect(CGRect)
    }

    let page: PDFPage
    let display: CGAffineTransform
    let pageSize: CGSize
    var state: State
    var stack: [State] = []
    var path: [Segment] = []
    var current: CGPoint?
    var subpathStart: CGPoint?
    var streams: [CGPDFContentStreamRef] = []
    var depth = 0
    var failed = false

    var rules: [PDFWordRule] = []
    var fills: [PDFWordFill] = []
    var pictures: [PDFWordPicture] = []
    var drawings: [CGRect] = []
    private var renderedPage: CGImage?
    private var renderScale: CGFloat = 1

    init(page: PDFPage, transform: CGAffineTransform, pageSize: CGSize) {
        self.page = page
        self.display = transform
        self.pageSize = pageSize
        self.state = State(ctm: .identity)
    }

    func run() {
        guard let pageRef = page.pageRef else { failed = true; return }
        let stream = CGPDFContentStreamCreateWithPage(pageRef)
        defer { CGPDFContentStreamRelease(stream) }
        scan(stream)
    }

    private func scan(_ stream: CGPDFContentStreamRef) {
        guard let table = CGPDFOperatorTableCreate() else { failed = true; return }
        defer { CGPDFOperatorTableRelease(table) }
        GraphicsScan.install(on: table)
        streams.append(stream)
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
        if !CGPDFScannerScan(scanner) { failed = true }
        CGPDFScannerRelease(scanner)
        streams.removeLast()
    }

    // 用户空间的点 → 显示坐标。
    func toDisplay(_ point: CGPoint) -> CGPoint { point.applying(state.ctm).applying(display) }

    func displayRect(_ rect: CGRect) -> CGRect {
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)].map(toDisplay)
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    var lineWidthOnPage: CGFloat {
        let scale = sqrt(abs(state.ctm.a * state.ctm.d - state.ctm.b * state.ctm.c))
        return max(0.1, state.lineWidth * (scale > 0 ? scale : 1))
    }

    func paint(stroke: Bool, fill: Bool) {
        defer { path.removeAll(); current = nil; subpathStart = nil }
        guard !path.isEmpty else { return }
        let strokeColor = PDFWordReader.hex(state.strokeRGB, blackIsNil: false) ?? "000000"
        let fillColor = PDFWordReader.hex(state.fillRGB, blackIsNil: false) ?? "000000"
        let width = lineWidthOnPage
        var complexBounds: CGRect?
        func addComplex(_ rect: CGRect) { complexBounds = complexBounds.map { $0.union(rect) } ?? rect }
        let onlyRects = path.allSatisfy { if case .rect = $0 { return true } else { return false } }
        for segment in path {
            switch segment {
            case .rect(let userRect):
                let rect = displayRect(userRect)
                let thin = min(rect.width, rect.height)
                if fill, thin <= 2.5, max(rect.width, rect.height) >= 3 {
                    rules.append(PDFWordRule(rect: rect, color: fillColor))
                } else if fill, onlyRects {
                    if !isWhite(state.fillRGB) { fills.append(PDFWordFill(rect: rect, color: fillColor)) }
                } else if fill {
                    addComplex(rect)
                }
                if stroke {
                    let half = width / 2
                    rules.append(PDFWordRule(rect: CGRect(x: rect.minX - half, y: rect.minY - half, width: rect.width + width, height: width), color: strokeColor))
                    rules.append(PDFWordRule(rect: CGRect(x: rect.minX - half, y: rect.maxY - half, width: rect.width + width, height: width), color: strokeColor))
                    rules.append(PDFWordRule(rect: CGRect(x: rect.minX - half, y: rect.minY - half, width: width, height: rect.height + width), color: strokeColor))
                    rules.append(PDFWordRule(rect: CGRect(x: rect.maxX - half, y: rect.minY - half, width: width, height: rect.height + width), color: strokeColor))
                }
            case .line(let a, let b):
                let p = toDisplay(a), q = toDisplay(b)
                let dx = abs(p.x - q.x), dy = abs(p.y - q.y)
                let bounds = CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: dx, height: dy)
                if stroke, dy < 0.6, dx >= 2 {
                    rules.append(PDFWordRule(rect: CGRect(x: bounds.minX, y: bounds.midY - width / 2, width: dx, height: width), color: strokeColor))
                } else if stroke, dx < 0.6, dy >= 2 {
                    rules.append(PDFWordRule(rect: CGRect(x: bounds.midX - width / 2, y: bounds.minY, width: width, height: dy), color: strokeColor))
                } else if stroke || fill {
                    if dx >= 0.6 || dy >= 0.6 { addComplex(bounds.insetBy(dx: -width / 2, dy: -width / 2)) }
                }
            case .curve(let a, let b):
                let p = toDisplay(a), q = toDisplay(b)
                addComplex(CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y)).insetBy(dx: -1, dy: -1))
            }
        }
        // 直线围成的填充（多边形）：只有横竖线组成又是填充的，多半是一块底色（有的软件不用 re 画矩形）。
        if fill, !onlyRects, path.allSatisfy({ if case .line = $0 { return true } else { return false } }), let bounds = complexBounds {
            let axisAligned = path.allSatisfy { segment in
                guard case .line(let a, let b) = segment else { return false }
                let p = toDisplay(a), q = toDisplay(b)
                return abs(p.x - q.x) < 0.6 || abs(p.y - q.y) < 0.6
            }
            if axisAligned, path.count <= 5 {
                if min(bounds.width, bounds.height) <= 2.5 {
                    rules.append(PDFWordRule(rect: bounds, color: fillColor))
                } else if !isWhite(state.fillRGB) {
                    fills.append(PDFWordFill(rect: bounds, color: fillColor))
                }
                return
            }
        }
        if let complexBounds, complexBounds.width > 0.5 || complexBounds.height > 0.5 {
            drawings.append(complexBounds)
        }
    }

    func isWhite(_ rgb: (CGFloat, CGFloat, CGFloat)) -> Bool { rgb.0 > 0.97 && rgb.1 > 0.97 && rgb.2 > 0.97 }

    // MARK: 图片

    func drawXObject(named name: String) {
        guard let stream = streams.last,
              let object = CGPDFContentStreamGetResource(stream, "XObject", name) else { return }
        var xstream: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .stream, &xstream), let xstream, let dictionary = CGPDFStreamGetDictionary(xstream) else { return }
        var subtypePointer: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtypePointer), let subtypePointer else { return }
        let subtype = String(cString: subtypePointer)
        if subtype == "Form" {
            guard depth < 8 else { return }
            let saved = state
            if let matrix = matrix(in: dictionary, key: "Matrix") { state.ctm = matrix.concatenating(state.ctm) }
            var resources: CGPDFDictionaryRef?
            _ = CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
            // 没写自己的资源表的表单，用页面的资源表。
            if resources == nil, let pageDictionary = page.pageRef?.dictionary {
                _ = CGPDFDictionaryGetDictionary(pageDictionary, "Resources", &resources)
            }
            guard let resources else { state = saved; return }
            let child = CGPDFContentStreamCreateWithStream(xstream, resources, stream)
            depth += 1
            let savedPath = path
            path = []
            scan(child)
            path = savedPath
            depth -= 1
            CGPDFContentStreamRelease(child)
            state = saved
            return
        }
        guard subtype == "Image" else { return }
        let rect = displayRect(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard rect.width >= 2, rect.height >= 2 else { return }
        if let image = imageData(stream: xstream, dictionary: dictionary) {
            pictures.append(PDFWordPicture(rect: rect, data: image.data, format: image.format, rendered: false))
        } else if let crop = renderedCrop(rect) {
            pictures.append(PDFWordPicture(rect: rect, data: crop, format: "png", rendered: true))
        }
    }

    func inlineImage() {
        // 内联图片拿不到位置以外的东西：按当前变换截页面那一块。
        let rect = displayRect(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard rect.width >= 2, rect.height >= 2, let crop = renderedCrop(rect) else { return }
        pictures.append(PDFWordPicture(rect: rect, data: crop, format: "png", rendered: true))
    }

    private func matrix(in dictionary: CGPDFDictionaryRef, key: String) -> CGAffineTransform? {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, key, &array), let array, CGPDFArrayGetCount(array) == 6 else { return nil }
        var values: [CGFloat] = []
        for index in 0..<6 {
            var number: CGPDFReal = 0
            guard CGPDFArrayGetNumber(array, index, &number) else { return nil }
            values.append(CGFloat(number))
        }
        return CGAffineTransform(a: values[0], b: values[1], c: values[2], d: values[3], tx: values[4], ty: values[5])
    }

    /// 能原样放进 Word 的：JPEG（不带透明、不是 CMYK）直接用；8 位灰度 / RGB（可带 SMask 透明）、索引色自己拼成 PNG。别的返回 nil 走截图。
    private func imageData(stream: CGPDFStreamRef, dictionary: CGPDFDictionaryRef) -> (data: Data, format: String)? {
        var isMask: CGPDFBoolean = 0
        if CGPDFDictionaryGetBoolean(dictionary, "ImageMask", &isMask), isMask != 0 { return nil }
        var maskObject: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(dictionary, "Mask", &maskObject) { return nil }
        var width: CGPDFInteger = 0, height: CGPDFInteger = 0, bits: CGPDFInteger = 8
        guard CGPDFDictionaryGetInteger(dictionary, "Width", &width), CGPDFDictionaryGetInteger(dictionary, "Height", &height),
              width > 0, height > 0, Int(width) * Int(height) <= 40_000_000 else { return nil }
        _ = CGPDFDictionaryGetInteger(dictionary, "BitsPerComponent", &bits)
        var decodeArray: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(dictionary, "Decode", &decodeArray) { return nil }
        let space = colorSpace(in: dictionary)
        var smaskStream: CGPDFStreamRef?
        let hasSMask = CGPDFDictionaryGetStream(dictionary, "SMask", &smaskStream)
        var format = CGPDFDataFormat.raw
        guard let cfData = CGPDFStreamCopyData(stream, &format) else { return nil }
        let data = cfData as Data
        if format == .jpegEncoded {
            if !hasSMask, let space, space.components == 1 || space.components == 3, space.indexed == nil { return (data, "jpeg") }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            if space?.components == 4 { return nil }
            return png(withMask: image, smask: hasSMask ? smaskStream : nil)
        }
        guard format == .raw, bits == 8, let space else { return nil }
        let components = space.indexed == nil ? space.components : 1
        guard data.count >= Int(width) * Int(height) * components else { return nil }
        let cgSpace: CGColorSpace
        if let indexed = space.indexed {
            guard let made = indexed else { return nil }
            cgSpace = made
        } else {
            switch space.components {
            case 1: cgSpace = CGColorSpaceCreateDeviceGray()
            case 3: cgSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            default: return nil
            }
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: Int(width), height: Int(height), bitsPerComponent: 8, bitsPerPixel: 8 * components,
                                  bytesPerRow: Int(width) * components, space: cgSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return png(withMask: image, smask: hasSMask ? smaskStream : nil)
    }

    private func png(withMask image: CGImage, smask: CGPDFStreamRef?) -> (data: Data, format: String)? {
        var output = image
        if let smask, let maskDictionary = CGPDFStreamGetDictionary(smask) {
            var width: CGPDFInteger = 0, height: CGPDFInteger = 0, bits: CGPDFInteger = 8
            var format = CGPDFDataFormat.raw
            guard CGPDFDictionaryGetInteger(maskDictionary, "Width", &width), CGPDFDictionaryGetInteger(maskDictionary, "Height", &height),
                  CGPDFDictionaryGetInteger(maskDictionary, "BitsPerComponent", &bits), bits == 8,
                  let cfMask = CGPDFStreamCopyData(smask, &format), format == .raw,
                  (cfMask as Data).count >= Int(width) * Int(height),
                  let provider = CGDataProvider(data: cfMask),
                  // 软蒙版 1 = 不透明；CGImage 的蒙版是反过来的，用 decode [1 0] 翻过来。
                  let mask = CGImage(maskWidth: Int(width), height: Int(height), bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: Int(width),
                                     provider: provider, decode: [1, 0], shouldInterpolate: true),
                  let masked = image.masking(mask) else { return nil }
            output = masked
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, output, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return (data as Data, "png")
    }

    private struct SpaceInfo {
        var components: Int
        /// 索引色：建好的 CGColorSpace（建不了时里面是 nil）。
        var indexed: CGColorSpace??
    }

    private func colorSpace(in dictionary: CGPDFDictionaryRef) -> SpaceInfo? {
        var namePointer: UnsafePointer<CChar>?
        if CGPDFDictionaryGetName(dictionary, "ColorSpace", &namePointer), let namePointer {
            return spaceInfo(named: String(cString: namePointer))
        }
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, "ColorSpace", &array), let array else { return nil }
        return spaceInfo(array: array)
    }

    private func spaceInfo(named name: String) -> SpaceInfo? {
        switch name {
        case "DeviceGray", "CalGray", "G": return SpaceInfo(components: 1)
        case "DeviceRGB", "CalRGB", "RGB": return SpaceInfo(components: 3)
        case "DeviceCMYK", "CMYK": return SpaceInfo(components: 4)
        default:
            // 资源里命名的色彩空间。
            guard let stream = streams.last, let object = CGPDFContentStreamGetResource(stream, "ColorSpace", name) else { return nil }
            var array: CGPDFArrayRef?
            if CGPDFObjectGetValue(object, .array, &array), let array { return spaceInfo(array: array) }
            var inner: UnsafePointer<CChar>?
            if CGPDFObjectGetValue(object, .name, &inner), let inner { return spaceInfo(named: String(cString: inner)) }
            return nil
        }
    }

    private func spaceInfo(array: CGPDFArrayRef) -> SpaceInfo? {
        var familyPointer: UnsafePointer<CChar>?
        guard CGPDFArrayGetName(array, 0, &familyPointer), let familyPointer else { return nil }
        switch String(cString: familyPointer) {
        case "ICCBased":
            var stream: CGPDFStreamRef?
            guard CGPDFArrayGetStream(array, 1, &stream), let stream, let dictionary = CGPDFStreamGetDictionary(stream) else { return nil }
            var count: CGPDFInteger = 0
            guard CGPDFDictionaryGetInteger(dictionary, "N", &count) else { return nil }
            return SpaceInfo(components: Int(count))
        case "CalRGB", "Lab": return SpaceInfo(components: 3)
        case "CalGray": return SpaceInfo(components: 1)
        case "Indexed", "I":
            // [/Indexed 基础色彩空间 最大索引 查找表]
            var hival: CGPDFInteger = 0
            guard CGPDFArrayGetInteger(array, 2, &hival), hival >= 0, hival < 256 else { return nil }
            var baseComponents = 0
            var basePointer: UnsafePointer<CChar>?
            var baseArray: CGPDFArrayRef?
            if CGPDFArrayGetName(array, 1, &basePointer), let basePointer {
                baseComponents = spaceInfo(named: String(cString: basePointer))?.components ?? 0
            } else if CGPDFArrayGetArray(array, 1, &baseArray), let baseArray {
                baseComponents = spaceInfo(array: baseArray)?.components ?? 0
            }
            guard baseComponents == 1 || baseComponents == 3 else { return SpaceInfo(components: 1, indexed: .some(nil)) }
            var lookup: Data?
            var stringRef: CGPDFStringRef?
            var stream: CGPDFStreamRef?
            if CGPDFArrayGetString(array, 3, &stringRef), let stringRef, let bytes = CGPDFStringGetBytePtr(stringRef) {
                lookup = Data(bytes: bytes, count: CGPDFStringGetLength(stringRef))
            } else if CGPDFArrayGetStream(array, 3, &stream), let stream {
                var format = CGPDFDataFormat.raw
                lookup = CGPDFStreamCopyData(stream, &format) as Data?
            }
            let needed = (Int(hival) + 1) * baseComponents
            guard let lookup, lookup.count >= needed else { return SpaceInfo(components: 1, indexed: .some(nil)) }
            let base: CGColorSpace = baseComponents == 1 ? CGColorSpaceCreateDeviceGray() : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
            let made = lookup.withUnsafeBytes { buffer -> CGColorSpace? in
                CGColorSpace(indexedBaseSpace: base, last: Int(hival), colorTable: buffer.bindMemory(to: UInt8.self).baseAddress!)
            }
            return SpaceInfo(components: 1, indexed: .some(made))
        default:
            return nil
        }
    }

    /// 截页面上这一块（图片解不开时的兜底），按 200 DPI 左右、最长边不超过 2400 像素。
    func renderedCrop(_ rect: CGRect) -> Data? {
        let clipped = rect.intersection(CGRect(origin: .zero, size: pageSize))
        guard !clipped.isNull, clipped.width >= 2, clipped.height >= 2 else { return nil }
        if renderedPage == nil {
            renderScale = min(200.0 / 72.0, 3_000 / max(pageSize.width, pageSize.height))
            renderedPage = PDFWordRender.render(page: page, scale: renderScale)
        }
        guard let renderedPage else { return nil }
        let pixelRect = CGRect(x: clipped.minX * renderScale, y: clipped.minY * renderScale,
                               width: clipped.width * renderScale, height: clipped.height * renderScale).integral
        guard let cropped = renderedPage.cropping(to: pixelRect) else { return nil }
        return PDFWordRender.pngData(cropped)
    }

    // MARK: 颜色

    func setColor(stroke: Bool, components: [CGFloat]) {
        let rgb: (CGFloat, CGFloat, CGFloat)
        switch components.count {
        case 1: rgb = (components[0], components[0], components[0])
        case 3: rgb = (components[0], components[1], components[2])
        case 4:
            let k = components[3]
            rgb = ((1 - components[0]) * (1 - k), (1 - components[1]) * (1 - k), (1 - components[2]) * (1 - k))
        default: return
        }
        if stroke { state.strokeRGB = rgb } else { state.fillRGB = rgb }
    }

    // MARK: 回调

    static func install(on table: CGPDFOperatorTableRef) {
        func me(_ info: UnsafeMutableRawPointer?) -> GraphicsScan { Unmanaged<GraphicsScan>.fromOpaque(info!).takeUnretainedValue() }
        func number(_ scanner: CGPDFScannerRef) -> CGFloat? {
            var value: CGPDFReal = 0
            return CGPDFScannerPopNumber(scanner, &value) ? CGFloat(value) : nil
        }
        func numbers(_ scanner: CGPDFScannerRef, _ count: Int) -> [CGFloat]? {
            var values: [CGFloat] = []
            for _ in 0..<count { guard let value = number(scanner) else { return nil }; values.insert(value, at: 0) }
            return values
        }
        /// 栈里的数字全弹出来（SC/SCN 个数不定，末尾可能是图案名）。
        func allNumbers(_ scanner: CGPDFScannerRef) -> [CGFloat] {
            var values: [CGFloat] = []
            while let value = number(scanner) { values.insert(value, at: 0) }
            return values
        }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in let s = me(info); s.stack.append(s.state) }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in let s = me(info); if let last = s.stack.popLast() { s.state = last } }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            let s = me(info)
            guard let v = numbers(scanner, 6) else { return }
            s.state.ctm = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(s.state.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "w") { scanner, info in if let v = number(scanner) { me(info).state.lineWidth = v } }
        CGPDFOperatorTableSetCallback(table, "m") { scanner, info in
            let s = me(info)
            guard let v = numbers(scanner, 2) else { return }
            s.current = CGPoint(x: v[0], y: v[1]); s.subpathStart = s.current
        }
        CGPDFOperatorTableSetCallback(table, "l") { scanner, info in
            let s = me(info)
            guard let v = numbers(scanner, 2) else { return }
            let point = CGPoint(x: v[0], y: v[1])
            if let current = s.current { s.path.append(.line(current, point)) }
            s.current = point
        }
        for name in ["c", "v", "y"] {
            CGPDFOperatorTableSetCallback(table, name) { scanner, info in
                let s = me(info)
                // c 有 6 个数，v、y 有 4 个；终点都是最后两个。
                let values = allNumbers(scanner)
                guard values.count >= 4 else { return }
                let point = CGPoint(x: values[values.count - 2], y: values[values.count - 1])
                if let current = s.current { s.path.append(.curve(current, point)) }
                // 控制点也算进范围。
                for index in stride(from: 0, to: values.count - 2, by: 2) {
                    let control = CGPoint(x: values[index], y: values[index + 1])
                    if let current = s.current { s.path.append(.curve(current, control)) }
                }
                s.current = point
            }
        }
        CGPDFOperatorTableSetCallback(table, "re") { scanner, info in
            let s = me(info)
            guard let v = numbers(scanner, 4) else { return }
            s.path.append(.rect(CGRect(x: v[0], y: v[1], width: v[2], height: v[3]).standardized))
            s.current = CGPoint(x: v[0], y: v[1]); s.subpathStart = s.current
        }
        CGPDFOperatorTableSetCallback(table, "h") { _, info in
            let s = me(info)
            if let current = s.current, let start = s.subpathStart, current != start { s.path.append(.line(current, start)) }
            s.current = s.subpathStart
        }
        for name in ["S"] { CGPDFOperatorTableSetCallback(table, name) { _, info in me(info).paint(stroke: true, fill: false) } }
        CGPDFOperatorTableSetCallback(table, "s") { _, info in
            let s = me(info)
            if let current = s.current, let start = s.subpathStart, current != start { s.path.append(.line(current, start)) }
            s.paint(stroke: true, fill: false)
        }
        for name in ["f", "F", "f*"] { CGPDFOperatorTableSetCallback(table, name) { _, info in me(info).paint(stroke: false, fill: true) } }
        for name in ["B", "B*", "b", "b*"] { CGPDFOperatorTableSetCallback(table, name) { _, info in me(info).paint(stroke: true, fill: true) } }
        CGPDFOperatorTableSetCallback(table, "n") { _, info in let s = me(info); s.path.removeAll(); s.current = nil }
        CGPDFOperatorTableSetCallback(table, "G") { scanner, info in if let v = numbers(scanner, 1) { me(info).setColor(stroke: true, components: v) } }
        CGPDFOperatorTableSetCallback(table, "g") { scanner, info in if let v = numbers(scanner, 1) { me(info).setColor(stroke: false, components: v) } }
        CGPDFOperatorTableSetCallback(table, "RG") { scanner, info in if let v = numbers(scanner, 3) { me(info).setColor(stroke: true, components: v) } }
        CGPDFOperatorTableSetCallback(table, "rg") { scanner, info in if let v = numbers(scanner, 3) { me(info).setColor(stroke: false, components: v) } }
        CGPDFOperatorTableSetCallback(table, "K") { scanner, info in if let v = numbers(scanner, 4) { me(info).setColor(stroke: true, components: v) } }
        CGPDFOperatorTableSetCallback(table, "k") { scanner, info in if let v = numbers(scanner, 4) { me(info).setColor(stroke: false, components: v) } }
        for name in ["SC", "SCN"] {
            CGPDFOperatorTableSetCallback(table, name) { scanner, info in me(info).setColor(stroke: true, components: allNumbers(scanner)) }
        }
        for name in ["sc", "scn"] {
            CGPDFOperatorTableSetCallback(table, name) { scanner, info in me(info).setColor(stroke: false, components: allNumbers(scanner)) }
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            var pointer: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &pointer), let pointer else { return }
            me(info).drawXObject(named: String(cString: pointer))
        }
        CGPDFOperatorTableSetCallback(table, "BI") { _, info in me(info).inlineImage() }
        CGPDFOperatorTableSetCallback(table, "sh") { _, info in
            // 渐变铺满当前裁剪区：范围不知道，当作一块图形，后面按附近的东西取范围。
            let s = me(info)
            s.drawings.append(s.displayRect(CGRect(x: 0, y: 0, width: 1, height: 1)))
        }
    }
}

/// 画页面、编码图片（截图、认字、图表都用）。
enum PDFWordRender {
    static func render(page: PDFPage, scale: CGFloat) -> CGImage? {
        guard let pageRef = page.pageRef else { return nil }
        let size = PDFWordReader.displayTransform(for: page).size
        let width = max(1, Int((size.width * scale).rounded())), height = max(1, Int((size.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(target)
        context.interpolationQuality = .high
        // 不用 getDrawingTransform：它只缩小不放大，放大画（认字、截图要 200 多 DPI）时整页缩在中间。
        // 自己算：PDF 坐标 → 显示坐标（裁切框、旋转，左上角原点）→ 位图（左下角原点，乘倍数）。
        let display = PDFWordReader.displayTransform(for: page).transform
        let toBitmap = CGAffineTransform(a: CGFloat(width) / size.width, b: 0, c: 0, d: -CGFloat(height) / size.height,
                                         tx: 0, ty: CGFloat(height))
        context.concatenate(toBitmap)
        context.concatenate(display)
        context.drawPDFPage(pageRef)
        return context.makeImage()
    }

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static func jpegData(_ image: CGImage, quality: CGFloat = 0.85) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
