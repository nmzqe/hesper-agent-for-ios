import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 第 144 条（2026-11-01 用户："我觉得只搞这些太生硬了 就像真的电脑一样 有个图标比较好"、"支持的文件格式好像不少 都做了"、
/// "为啥没见到txt 最好支持一下"）：文件夹页、回收站、聊天里的文件卡片和附件用的文件、文件夹图标。
/// 自己画：文件是折了角的纸，中间画这一类的小图，下面一条色条写扩展名；文件夹是实心的（主题色），里面有东西时露出一张纸。
/// 不用别家的商标图案，颜色用系统色（深色模式自己换）。大小固定，不随内容变，不影响所在行的高度。
enum FileTypeKind: Equatable {
    case pdf, document, sheet, slides, archive, database, data, code, text, image, audio, video, other

    init(name: String) {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": self = .pdf
        case "docx", "doc", "rtf", "rtfd", "pages", "odt", "wps": self = .document
        case "xlsx", "xls", "xlsm", "csv", "tsv", "numbers", "ods": self = .sheet
        case "pptx", "ppt", "key", "odp": self = .slides
        case "zip", "gz", "tgz", "tar", "7z", "rar", "bz2", "xz": self = .archive
        case "db", "sqlite", "sqlite3": self = .database
        case "json", "jsonl", "xml", "yaml", "yml", "toml", "ini", "conf", "cfg", "plist": self = .data
        case "txt", "md", "markdown", "log", "text": self = .text
        // 代码直接列出来：css、sql、tsx 这些系统不算"源代码"（11-01 b144e 测出来认成了文字或不认识）。
        case "swift", "kt", "java", "c", "h", "m", "mm", "cpp", "hpp", "cs", "py", "js", "mjs", "ts", "tsx", "jsx", "vue",
             "html", "htm", "css", "scss", "sh", "zsh", "bash", "fish", "rb", "rs", "go", "php", "r", "lua", "dart", "sql", "tex":
            self = .code
        case "svg": self = .image
        default:
            guard let type = UTType(filenameExtension: ext) else { self = .other; return }
            if type.conforms(to: .image) { self = .image }
            else if type.conforms(to: .audio) { self = .audio }
            else if type.conforms(to: .movie) { self = .video }
            else if type.conforms(to: .sourceCode) || type.conforms(to: .html) || type.conforms(to: .script) { self = .code }
            else if type.conforms(to: .text) { self = .text }
            else { self = .other }
        }
    }

    /// 色条的颜色。文字类和不认识的用灰色。
    var tint: Color {
        switch self {
        case .pdf: Color(.systemRed)
        case .document: Color(.systemBlue)
        case .sheet: Color(.systemGreen)
        case .slides: Color(.systemOrange)
        case .archive: Color(.systemBrown)
        case .database: Color(.systemTeal)
        case .data: Color(.systemIndigo)
        case .code: Color(.systemPurple)
        case .image: Color(.systemCyan)
        case .audio: Color(.systemPink)
        case .video: Color(.systemMint)
        case .text, .other: Color(.systemGray)
        }
    }

    /// 色条上的字：扩展名大写，太长的换成常见的短写法。没有扩展名时不画色条。
    static func label(for name: String) -> String? {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "": return nil
        case "markdown": return "MD"
        case "sqlite", "sqlite3": return "DB"
        case "jpeg": return "JPG"
        case "numbers": return "NUM"
        default: return String(ext.uppercased().prefix(5))
        }
    }

    /// 文件夹页显示缩略图的（ImageIO 读得了的位图；svg 不行）。
    static func showsThumbnail(_ name: String) -> Bool {
        FileTypeKind(name: name) == .image && (name as NSString).pathExtension.lowercased() != "svg"
    }
}

/// 一个文件的图标。`thumbnailURL` 只在文件夹页给：图片显示缩略图（读不出来时照旧画图标）；聊天里不读图，免得翻动时现读。
struct FileTypeIcon: View {
    let name: String
    var height: CGFloat = 34
    var thumbnailURL: URL? = nil
    /// 不按名字认的时候给（例如输入框里的图片附件，名字可能没有扩展名）。
    var kind: FileTypeKind? = nil
    @Environment(\.colorScheme) private var colorScheme
    @State private var thumbnail: UIImage?

    var body: some View {
        let width = height * FileIconGeometry.aspect
        ZStack {
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height * 0.86)
                    .clipShape(RoundedRectangle(cornerRadius: height * 0.08, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: height * 0.08, style: .continuous)
                            .stroke(Color(.separator), lineWidth: 0.5)
                    }
            } else {
                Canvas { context, size in
                    FileIconGeometry.drawFile(kind: kind ?? FileTypeKind(name: name), label: FileTypeKind.label(for: name),
                                              in: &context, size: size, dark: colorScheme == .dark)
                }
            }
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
        .task(id: thumbnailKey) {
            // 聊天里没有地址：什么都不做（不写状态，免得每个图标出现时白重画一次）。
            guard let thumbnailURL, FileTypeKind.showsThumbnail(name) else {
                if thumbnail != nil { thumbnail = nil }
                return
            }
            thumbnail = await FileThumbnails.thumbnail(for: thumbnailURL, maxPoints: height * 1.2)
        }
    }

    private var thumbnailKey: String? { thumbnailURL.map { $0.path + "#\(height)" } }
}

/// 文件夹图标：主题色，里面有东西时露出一张纸。
struct FolderTypeIcon: View {
    var hasItems = false
    var height: CGFloat = 34
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            FileIconGeometry.drawFolder(hasItems: hasItems, color: theme.accent, in: &context, size: size, dark: colorScheme == .dark)
        }
        .frame(width: height * FileIconGeometry.aspect, height: height)
        .accessibilityHidden(true)
    }
}

/// 画法：按 40 × 48 的格子画，再缩放到实际大小。
private enum FileIconGeometry {
    static let aspect: CGFloat = 40.0 / 48.0
    private static let unitWidth: CGFloat = 40

    static func paper(dark: Bool) -> (fill: Color, fold: Color, stroke: Color, line: Color) {
        dark
            ? (Color(white: 0.24), Color(white: 0.34), Color(white: 0.40), Color(white: 0.52))
            : (.white, Color(white: 0.91), Color(white: 0.76), Color(white: 0.74))
    }

    static func drawFile(kind: FileTypeKind, label: String?, in context: inout GraphicsContext, size: CGSize, dark: Bool) {
        let scale = size.width / unitWidth
        context.scaleBy(x: scale, y: scale)
        let colors = paper(dark: dark)
        // 描边按实际大小约 0.7 点（格子缩放后线也跟着缩）。
        let stroke = StrokeStyle(lineWidth: 0.7 / scale, lineJoin: .round)
        // 纸：右上角折起来。
        var page = Path()
        page.move(to: CGPoint(x: 6, y: 2))
        page.addLine(to: CGPoint(x: 26, y: 2))
        page.addLine(to: CGPoint(x: 36, y: 12))
        page.addLine(to: CGPoint(x: 36, y: 44))
        page.addQuadCurve(to: CGPoint(x: 34, y: 46), control: CGPoint(x: 36, y: 46))
        page.addLine(to: CGPoint(x: 6, y: 46))
        page.addQuadCurve(to: CGPoint(x: 4, y: 44), control: CGPoint(x: 4, y: 46))
        page.addLine(to: CGPoint(x: 4, y: 4))
        page.addQuadCurve(to: CGPoint(x: 6, y: 2), control: CGPoint(x: 4, y: 2))
        page.closeSubpath()
        context.fill(page, with: .color(colors.fill))
        context.stroke(page, with: .color(colors.stroke), style: stroke)
        var fold = Path()
        fold.move(to: CGPoint(x: 26, y: 2))
        fold.addLine(to: CGPoint(x: 26, y: 10))
        fold.addQuadCurve(to: CGPoint(x: 28, y: 12), control: CGPoint(x: 26, y: 12))
        fold.addLine(to: CGPoint(x: 36, y: 12))
        fold.closeSubpath()
        context.fill(fold, with: .color(colors.fold))
        context.stroke(fold, with: .color(colors.stroke), style: stroke)

        drawGlyph(kind, in: &context, line: colors.line)

        guard let label else { return }
        let band = Path(roundedRect: CGRect(x: 4, y: 33, width: 32, height: 10), cornerRadius: 2)
        context.fill(band, with: .color(kind.tint))
        let fontSize: CGFloat = label.count <= 3 ? 7.5 : (label.count == 4 ? 6.6 : 5.6)
        context.draw(Text(label).font(.system(size: fontSize, weight: .bold)).foregroundColor(.white),
                     at: CGPoint(x: 20, y: 38.2))
    }

    /// 纸中间的小图（y 14～30 之间）。
    private static func drawGlyph(_ kind: FileTypeKind, in context: inout GraphicsContext, line: Color) {
        let tint = kind.tint
        let thin = StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
        func lines(_ widths: [CGFloat], color: Color) {
            var path = Path()
            for (index, width) in widths.enumerated() {
                let y = 16 + CGFloat(index) * 4
                path.move(to: CGPoint(x: 10, y: y))
                path.addLine(to: CGPoint(x: 10 + width, y: y))
            }
            context.stroke(path, with: .color(color), style: thin)
        }
        switch kind {
        case .text, .document, .pdf, .other:
            lines([16, 20, 20, 12], color: line)
        case .sheet:
            var grid = Path()
            for y in stride(from: CGFloat(15), through: 29, by: 4.67) {
                grid.move(to: CGPoint(x: 9, y: y)); grid.addLine(to: CGPoint(x: 31, y: y))
            }
            for x in stride(from: CGFloat(9), through: 31, by: 7.33) {
                grid.move(to: CGPoint(x: x, y: 15)); grid.addLine(to: CGPoint(x: x, y: 29))
            }
            context.stroke(grid, with: .color(tint.opacity(0.75)), lineWidth: 1)
        case .slides:
            let slide = Path(roundedRect: CGRect(x: 9, y: 15, width: 22, height: 14), cornerRadius: 1.5)
            context.stroke(slide, with: .color(tint.opacity(0.85)), lineWidth: 1.3)
            var title = Path()
            title.move(to: CGPoint(x: 13, y: 19.5)); title.addLine(to: CGPoint(x: 24, y: 19.5))
            title.move(to: CGPoint(x: 13, y: 24)); title.addLine(to: CGPoint(x: 20, y: 24))
            context.stroke(title, with: .color(line), style: thin)
        case .archive:
            for index in 0..<6 {
                let x: CGFloat = index.isMultiple(of: 2) ? 18 : 20.5
                context.fill(Path(CGRect(x: x, y: 3 + CGFloat(index) * 3.6, width: 2.5, height: 2)), with: .color(tint.opacity(0.9)))
            }
            context.fill(Path(roundedRect: CGRect(x: 17.5, y: 24.5, width: 6, height: 6.5), cornerRadius: 1.2), with: .color(tint))
        case .database:
            let top = CGRect(x: 11, y: 14, width: 18, height: 5)
            var body = Path()
            body.addEllipse(in: top)
            body.move(to: CGPoint(x: 11, y: 16.5)); body.addLine(to: CGPoint(x: 11, y: 27.5))
            body.addQuadCurve(to: CGPoint(x: 29, y: 27.5), control: CGPoint(x: 20, y: 32.5))
            body.addLine(to: CGPoint(x: 29, y: 16.5))
            body.move(to: CGPoint(x: 11, y: 22)); body.addQuadCurve(to: CGPoint(x: 29, y: 22), control: CGPoint(x: 20, y: 27))
            context.stroke(body, with: .color(tint), lineWidth: 1.3)
        case .data:
            context.draw(Text("{ }").font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundColor(tint),
                         at: CGPoint(x: 20, y: 22))
        case .code:
            var chevrons = Path()
            chevrons.move(to: CGPoint(x: 15, y: 17)); chevrons.addLine(to: CGPoint(x: 10.5, y: 22)); chevrons.addLine(to: CGPoint(x: 15, y: 27))
            chevrons.move(to: CGPoint(x: 25, y: 17)); chevrons.addLine(to: CGPoint(x: 29.5, y: 22)); chevrons.addLine(to: CGPoint(x: 25, y: 27))
            chevrons.move(to: CGPoint(x: 22, y: 16.5)); chevrons.addLine(to: CGPoint(x: 18, y: 27.5))
            context.stroke(chevrons, with: .color(tint), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        case .image:
            context.fill(Path(ellipseIn: CGRect(x: 23, y: 14.5, width: 5, height: 5)), with: .color(Color(.systemOrange)))
            var hills = Path()
            hills.move(to: CGPoint(x: 9, y: 30)); hills.addLine(to: CGPoint(x: 16, y: 21)); hills.addLine(to: CGPoint(x: 21, y: 26.5))
            hills.addLine(to: CGPoint(x: 24.5, y: 23)); hills.addLine(to: CGPoint(x: 31, y: 30)); hills.closeSubpath()
            context.fill(hills, with: .color(Color(.systemGreen)))
        case .audio:
            var note = Path()
            note.addEllipse(in: CGRect(x: 12, y: 24, width: 6, height: 4.6))
            note.addEllipse(in: CGRect(x: 22, y: 22, width: 6, height: 4.6))
            context.fill(note, with: .color(tint))
            var stems = Path()
            stems.move(to: CGPoint(x: 17.4, y: 26)); stems.addLine(to: CGPoint(x: 17.4, y: 16))
            stems.addLine(to: CGPoint(x: 27.4, y: 14)); stems.addLine(to: CGPoint(x: 27.4, y: 24))
            context.stroke(stems, with: .color(tint), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        case .video:
            var play = Path()
            play.move(to: CGPoint(x: 16, y: 15.5)); play.addLine(to: CGPoint(x: 26, y: 22)); play.addLine(to: CGPoint(x: 16, y: 28.5))
            play.closeSubpath()
            context.fill(play, with: .color(tint))
        }
    }

    static func drawFolder(hasItems: Bool, color: Color, in context: inout GraphicsContext, size: CGSize, dark: Bool) {
        let scale = size.width / unitWidth
        context.scaleBy(x: scale, y: scale)
        // 后片（带左上角的耳朵）。
        var back = Path()
        back.move(to: CGPoint(x: 2, y: 12))
        back.addQuadCurve(to: CGPoint(x: 4.5, y: 9), control: CGPoint(x: 2, y: 9))
        back.addLine(to: CGPoint(x: 14, y: 9))
        back.addLine(to: CGPoint(x: 17, y: 12))
        back.addLine(to: CGPoint(x: 35.5, y: 12))
        back.addQuadCurve(to: CGPoint(x: 38, y: 14.5), control: CGPoint(x: 38, y: 12))
        back.addLine(to: CGPoint(x: 38, y: 36))
        back.addLine(to: CGPoint(x: 2, y: 36))
        back.closeSubpath()
        context.fill(back, with: .color(color.opacity(dark ? 0.80 : 0.88)))
        if hasItems {
            // 露出来的纸深色模式下也用浅色（深灰的纸夹在文件夹里像个洞）。
            let sheet = Path(roundedRect: CGRect(x: 7, y: 13, width: 26, height: 12), cornerRadius: 1)
            context.fill(sheet, with: .color(dark ? Color(white: 0.86) : .white))
            context.stroke(sheet, with: .color(Color(white: dark ? 0.55 : 0.76)), lineWidth: 0.6)
        }
        // 前片：比后片浅一点（叠一层白 / 黑），不用渐变；上沿放低一点，里面有东西时纸露得出来。
        let front = Path(roundedRect: CGRect(x: 2, y: 19, width: 36, height: 21), cornerRadius: 2.5)
        context.fill(front, with: .color(color))
        context.fill(front, with: .color(dark ? Color.black.opacity(0.12) : Color.white.opacity(0.28)))
    }
}

/// 文件夹页的图片缩略图：ImageIO 按需要的大小解出一张小图（不解原图），按路径 + 修改时间记在内存里。
@MainActor
enum FileThumbnails {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 200
        return cache
    }()

    static func thumbnail(for url: URL, maxPoints: CGFloat) async -> UIImage? {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)#\(modified)#\(Int(maxPoints))" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let pixels = maxPoints * 3
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cgImage)
        }.value
        if let image { cache.setObject(image, forKey: key) }
        return image
    }
}
