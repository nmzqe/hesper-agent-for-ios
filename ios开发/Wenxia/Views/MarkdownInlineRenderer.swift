import SwiftUI
import Combine
@preconcurrency import UIKit
import CoreText

// 第 207 条第 1 步（2026-11-16）：从 MessageBubble.swift 原样搬来——正文一行字怎么画：行内样式、高亮、注音、行内公式、
// 中文旁边加粗/斜体记号的整理和它们的缓存。只去掉了别处要用的几处 private，代码一个字没改。

enum RichMarkdownInlineChunker {
    static func chunks(
        from content: [RichMarkdownInline],
        maximumUTF16: Int,
        maximumMathFormulas: Int = .max
    ) -> [[RichMarkdownInline]] {
        let textLimit = max(256, maximumUTF16)
        let mathLimit = max(1, maximumMathFormulas)
        let pieces = content.flatMap {
            fragments(
                of: $0,
                maximumUTF16: textLimit,
                maximumMathFormulas: mathLimit
            )
        }
        var result: [[RichMarkdownInline]] = []
        var pending: [RichMarkdownInline] = []
        var pendingUTF16 = 0
        var pendingMath = 0

        func flush() {
            guard !pending.isEmpty else { return }
            result.append(pending)
            pending.removeAll(keepingCapacity: true)
            pendingUTF16 = 0
            pendingMath = 0
        }

        for piece in pieces {
            let pieceUTF16 = piece.estimatedUTF16Count
            let pieceMath = piece.inlineMathFormulaCount
            if !pending.isEmpty,
               pendingUTF16 + pieceUTF16 > textLimit
                || pendingMath + pieceMath > mathLimit {
                flush()
            }
            pending.append(piece)
            pendingUTF16 += pieceUTF16
            pendingMath += pieceMath
            if pendingUTF16 >= textLimit || pendingMath >= mathLimit {
                flush()
            }
        }
        flush()
        return result
    }

    private static func fragments(
        of inline: RichMarkdownInline,
        maximumUTF16: Int,
        maximumMathFormulas: Int
    ) -> [RichMarkdownInline] {
        guard inline.estimatedUTF16Count > maximumUTF16
                || inline.inlineMathFormulaCount > maximumMathFormulas else {
            return [inline]
        }

        switch inline {
        case let .text(text):
            return split(text, maximumUTF16: maximumUTF16)
                .map(RichMarkdownInline.text)
        case let .code(code):
            return split(code, maximumUTF16: maximumUTF16)
                .map(RichMarkdownInline.code)
        case let .html(source):
            return split(source, maximumUTF16: maximumUTF16)
                .map(RichMarkdownInline.html)
        case let .emphasis(children):
            return wrappedChunks(
                children,
                maximumUTF16: maximumUTF16,
                maximumMathFormulas: maximumMathFormulas,
                wrap: RichMarkdownInline.emphasis
            )
        case let .strong(children):
            return wrappedChunks(
                children,
                maximumUTF16: maximumUTF16,
                maximumMathFormulas: maximumMathFormulas,
                wrap: RichMarkdownInline.strong
            )
        case let .underline(children):
            return wrappedChunks(
                children,
                maximumUTF16: maximumUTF16,
                maximumMathFormulas: maximumMathFormulas,
                wrap: RichMarkdownInline.underline
            )
        case let .strikethrough(children):
            return wrappedChunks(
                children,
                maximumUTF16: maximumUTF16,
                maximumMathFormulas: maximumMathFormulas,
                wrap: RichMarkdownInline.strikethrough
            )
        case let .highlight(children):
            return wrappedChunks(
                children,
                maximumUTF16: maximumUTF16,
                maximumMathFormulas: maximumMathFormulas,
                wrap: RichMarkdownInline.highlight
            )
        case let .scaled(scale, children):
            return wrappedChunks(
                children,
                maximumUTF16: maximumUTF16,
                maximumMathFormulas: maximumMathFormulas,
                wrap: { .scaled(scale, $0) }
            )
        case .ruby:
            // 注音一般就几个字；真有超长的，照"字(注音)"的文字切开。
            return split(inline.plainTextFallback, maximumUTF16: maximumUTF16)
                .map(RichMarkdownInline.text)
        case let .link(destination, title, children):
            let boundedTitle = title.flatMap {
                $0.utf16.count
                    <= RichTextRenderBudget.maxLinkDestinationUTF16
                    ? $0
                    : nil
            }
            if let destination,
               destination.utf16.count
                    > RichTextRenderBudget.maxLinkDestinationUTF16 {
                if children.isEmpty {
                    // Preserve the visible fallback for an empty label, but do
                    // not duplicate or URL-parse a pathological destination in
                    // every rich chunk.
                    return split(destination, maximumUTF16: maximumUTF16)
                        .map(RichMarkdownInline.text)
                }
                return chunks(
                    from: children,
                    maximumUTF16: maximumUTF16,
                    maximumMathFormulas: maximumMathFormulas
                ).map {
                    RichMarkdownInline.link(
                        destination: nil,
                        title: boundedTitle,
                        children: $0
                    )
                }
            }
            if children.isEmpty, let destination {
                // An enormous empty-label URL is displayed as its source. It
                // is already outside the practical clickable-link budget, so
                // split the copyable fallback instead of creating one giant
                // SwiftUI Text leaf.
                return split(destination, maximumUTF16: maximumUTF16)
                    .map(RichMarkdownInline.text)
            }
            return chunks(
                from: children,
                maximumUTF16: maximumUTF16,
                maximumMathFormulas: maximumMathFormulas
            ).map {
                RichMarkdownInline.link(
                    destination: destination,
                    title: boundedTitle,
                    children: $0
                )
            }
        case let .image(source, _, alt) where alt.isEmpty:
            // 第 266 条：地址不太长的照样留成图片（画成能点的链接，见 `MarkdownInlineRenderer` 的 `.image`）。
            if let source, source.utf16.count <= RichTextRenderBudget.maxLinkDestinationUTF16 {
                return [.image(source: source, title: nil, alt: [])]
            }
            return split(
                "🖼︎ " + (source ?? "图片"),
                maximumUTF16: maximumUTF16
            ).map(RichMarkdownInline.text)
        case let .image(source, title, alt):
            let boundedTitle = title.flatMap {
                $0.utf16.count
                    <= RichTextRenderBudget.maxLinkDestinationUTF16
                    ? $0
                    : nil
            }
            if let source,
               source.utf16.count
                    > RichTextRenderBudget.maxLinkDestinationUTF16 {
                return chunks(
                    from: alt,
                    maximumUTF16: maximumUTF16,
                    maximumMathFormulas: maximumMathFormulas
                ).map {
                    RichMarkdownInline.image(
                        source: nil,
                        title: boundedTitle,
                        alt: $0
                    )
                }
            }
            return chunks(
                from: alt,
                maximumUTF16: maximumUTF16,
                maximumMathFormulas: maximumMathFormulas
            ).map {
                RichMarkdownInline.image(
                    source: source,
                    title: boundedTitle,
                    alt: $0
                )
            }
        case let .math(math):
            // Formulas beyond the renderer's safety budget already fall back
            // to their exact delimiter-preserving source. Split only that
            // fallback so a malformed megabyte-long formula cannot recreate
            // the very allocation this tier is meant to prevent.
            return split(math.source, maximumUTF16: maximumUTF16)
                .map(RichMarkdownInline.text)
        case .softBreak, .lineBreak:
            return [inline]
        }
    }

    private static func wrappedChunks(
        _ children: [RichMarkdownInline],
        maximumUTF16: Int,
        maximumMathFormulas: Int,
        wrap: ([RichMarkdownInline]) -> RichMarkdownInline
    ) -> [RichMarkdownInline] {
        chunks(
            from: children,
            maximumUTF16: maximumUTF16,
            maximumMathFormulas: maximumMathFormulas
        ).map(wrap)
    }

    private static func split(
        _ text: String,
        maximumUTF16: Int
    ) -> [String] {
        guard text.utf16.count > maximumUTF16 else { return [text] }

        var result: [String] = []
        var lowerBound = text.startIndex
        while lowerBound < text.endIndex {
            var cursor = lowerBound
            var preferredBoundary: String.Index?
            var utf16Count = 0

            while cursor < text.endIndex {
                let next = text.index(after: cursor)
                let characterCount = String(text[cursor]).utf16.count
                if utf16Count + characterCount > maximumUTF16 { break }
                utf16Count += characterCount
                cursor = next
                let previous = text.index(before: cursor)
                if text[previous].isWhitespace {
                    preferredBoundary = cursor
                }
            }

            if cursor == text.endIndex {
                result.append(String(text[lowerBound..<cursor]))
                break
            }

            let boundary: String.Index
            if let preferredBoundary,
               text[lowerBound..<preferredBoundary].utf16.count
                    >= maximumUTF16 / 2 {
                boundary = preferredBoundary
            } else if cursor > lowerBound {
                boundary = cursor
            } else {
                boundary = text.index(after: lowerBound)
            }
            result.append(String(text[lowerBound..<boundary]))
            lowerBound = boundary
        }
        return result
    }
}

struct MarkdownInlineStyle: Hashable {
    var textStyle: MarkdownInlineTextStyle = .body
    var weight: MarkdownInlineWeight = .regular
    var tone: MarkdownInlineTone = .inherited

    var mathUIColor: UIColor {
        tone.uiColor ?? .label
    }

    func font(isCode: Bool = false, isBold: Bool = false, isItalic: Bool = false) -> Font {
        var font = isCode
            ? Font.system(textStyle.fontTextStyle, design: .monospaced)
            : Font.system(textStyle.fontTextStyle)

        if isBold {
            font = font.weight(.bold)
        } else {
            font = font.weight(weight.fontWeight)
        }

        if isItalic {
            font = font.italic()
        }

        return font
    }

    func pointSize(dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let largeTraitCollection = UITraitCollection(preferredContentSizeCategory: .large)
        let targetTraitCollection = UITraitCollection(
            preferredContentSizeCategory: dynamicTypeSize.uiContentSizeCategory
        )
        let descriptor = UIFontDescriptor.preferredFontDescriptor(
            withTextStyle: textStyle.uiTextStyle,
            compatibleWith: largeTraitCollection
        )
        let baseFont = UIFont.systemFont(ofSize: descriptor.pointSize, weight: weight.uiWeight)
        return UIFontMetrics(forTextStyle: textStyle.uiTextStyle)
            .scaledFont(for: baseFont, compatibleWith: targetTraitCollection)
            .pointSize
    }

    /// SwiftUI's `AttributedString.obliqueness` is ignored for CJK glyphs on
    /// physical iOS devices. Applying the same shear to the Core Text font
    /// matrix keeps the SwiftUI `Text` path while also transforming fallback
    /// glyphs such as Chinese, Japanese and Korean system fonts. A positive
    /// `c` moves the top of each glyph to the right in the font coordinate
    /// system, matching the direction of the system's native italic faces.
    func syntheticItalicFont(
        isCode: Bool,
        isBold: Bool,
        dynamicTypeSize: DynamicTypeSize,
        slant: CGFloat
    ) -> Font {
        let baseFont = baseUIFont(
            isCode: isCode,
            isBold: isBold,
            dynamicTypeSize: dynamicTypeSize,
            usesSyntheticItalic: true
        )
        var matrix = CGAffineTransform(
            a: 1,
            b: 0,
            c: slant,
            d: 1,
            tx: 0,
            ty: 0
        )
        let transformedFont = CTFontCreateWithName(
            baseFont.fontName as CFString,
            baseFont.pointSize,
            &matrix
        )
        return Font(transformedFont)
    }

    /// TextKit only understands concrete UIKit font attributes. Foundation's
    /// bridge keeps SwiftUI `Font` as an opaque value on some iOS versions,
    /// so every long-text run receives an explicit UIFont here instead of
    /// depending on that bridge to translate weight, italic or font matrices.
    func textKitFont(
        isCode: Bool,
        isBold: Bool,
        isItalic: Bool,
        dynamicTypeSize: DynamicTypeSize,
        syntheticItalicSlant: CGFloat?
    ) -> UIFont {
        let baseFont = baseUIFont(
            isCode: isCode,
            isBold: isBold,
            dynamicTypeSize: dynamicTypeSize,
            usesSyntheticItalic: syntheticItalicSlant != nil
        )
        if let slant = syntheticItalicSlant {
            let matrix = CGAffineTransform(
                a: 1,
                b: 0,
                c: slant,
                d: 1,
                tx: 0,
                ty: 0
            )
            return UIFont(
                descriptor: baseFont.fontDescriptor.withMatrix(matrix),
                size: baseFont.pointSize
            )
        }
        guard isItalic else {
            return baseFont
        }
        var traits = baseFont.fontDescriptor.symbolicTraits
        traits.insert(.traitItalic)
        guard let descriptor = baseFont.fontDescriptor.withSymbolicTraits(traits) else {
            return baseFont
        }
        return UIFont(descriptor: descriptor, size: baseFont.pointSize)
    }

    private func baseUIFont(
        isCode: Bool,
        isBold: Bool,
        dynamicTypeSize: DynamicTypeSize,
        usesSyntheticItalic: Bool = false
    ) -> UIFont {
        let size = pointSize(dynamicTypeSize: dynamicTypeSize)
        // Shearing CJK outlines makes their strokes look slightly lighter
        // than upright bold at chat size. Compensate only the synthetic CJK
        // bold-italic path; ordinary bold and native Latin italic stay intact.
        let resolvedWeight = if isBold && usesSyntheticItalic {
            UIFont.Weight.heavy
        } else if isBold {
            UIFont.Weight.bold
        } else {
            weight.uiWeight
        }
        return isCode
            ? UIFont.monospacedSystemFont(ofSize: size, weight: resolvedWeight)
            : UIFont.systemFont(ofSize: size, weight: resolvedWeight)
    }
}

enum MarkdownInlineTextStyle: Hashable {
    case body
    case caption1
    case subheadline
    case headline
    case title3
    case title2

    init(_ textStyle: UIFont.TextStyle) {
        switch textStyle {
        case .caption1:
            self = .caption1
        case .subheadline:
            self = .subheadline
        case .headline:
            self = .headline
        case .title3:
            self = .title3
        case .title2:
            self = .title2
        default:
            self = .body
        }
    }

    var fontTextStyle: Font.TextStyle {
        switch self {
        case .body:
            return .body
        case .caption1:
            return .caption
        case .subheadline:
            return .subheadline
        case .headline:
            return .headline
        case .title3:
            return .title3
        case .title2:
            return .title2
        }
    }

    var uiTextStyle: UIFont.TextStyle {
        switch self {
        case .body:
            return .body
        case .caption1:
            return .caption1
        case .subheadline:
            return .subheadline
        case .headline:
            return .headline
        case .title3:
            return .title3
        case .title2:
            return .title2
        }
    }
}

enum MarkdownInlineWeight: Hashable {
    case regular
    case semibold
    case bold

    init(_ weight: UIFont.Weight) {
        if weight == .bold || weight == .heavy || weight == .black {
            self = .bold
        } else if weight == .semibold || weight == .medium {
            self = .semibold
        } else {
            self = .regular
        }
    }

    var fontWeight: Font.Weight {
        switch self {
        case .regular:
            return .regular
        case .semibold:
            return .semibold
        case .bold:
            return .bold
        }
    }

    var uiWeight: UIFont.Weight {
        switch self {
        case .regular:
            return .regular
        case .semibold:
            return .semibold
        case .bold:
            return .bold
        }
    }
}

enum MarkdownInlineTone: Hashable {
    case inherited
    case primary
    case secondary

    init(_ color: UIColor) {
        if color.isEqual(UIColor.secondaryLabel) {
            self = .secondary
        } else if color.isEqual(UIColor.label) {
            self = .inherited
        } else {
            self = .primary
        }
    }

    var color: Color? {
        switch self {
        case .inherited:
            return nil
        case .primary:
            return .primary
        case .secondary:
            return .secondary
        }
    }

    var uiColor: UIColor? {
        switch self {
        case .inherited:
            return nil
        case .primary:
            return .label
        case .secondary:
            return .secondaryLabel
        }
    }
}

extension DynamicTypeSize {
    var uiContentSizeCategory: UIContentSizeCategory {
        switch self {
        case .xSmall:
            return .extraSmall
        case .small:
            return .small
        case .medium:
            return .medium
        case .large:
            return .large
        case .xLarge:
            return .extraLarge
        case .xxLarge:
            return .extraExtraLarge
        case .xxxLarge:
            return .extraExtraExtraLarge
        case .accessibility1:
            return .accessibilityMedium
        case .accessibility2:
            return .accessibilityLarge
        case .accessibility3:
            return .accessibilityExtraLarge
        case .accessibility4:
            return .accessibilityExtraExtraLarge
        case .accessibility5:
            return .accessibilityExtraExtraExtraLarge
        @unknown default:
            return .large
        }
    }
}

struct MarkdownCacheKey: Hashable {
    let content: [RichMarkdownInline]
    let style: MarkdownInlineStyle
    let dynamicTypeSize: DynamicTypeSize

    var estimatedCharacterCount: Int {
        content.estimatedUTF16Count
    }
}

private struct SessionCacheInfo {
    var cache: [MarkdownCacheKey: MarkdownInlineDocument] = [:]
    var accessOrder: [MarkdownCacheKey] = []
    var totalCharacters: Int = 0
}

// MARK: - 数学公式渲染缓存

@MainActor
final class MarkdownAttributedCache {
    static let shared = MarkdownAttributedCache()

    private var sessionCaches: [UUID: SessionCacheInfo] = [:]
    private let maxCharsPerSession = 700_000
    private let maxItemsPerSession = 260

    func document(
        for key: MarkdownCacheKey,
        sessionID: UUID,
        build: () -> MarkdownInlineDocument
    ) -> MarkdownInlineDocument {
        if var info = sessionCaches[sessionID], let value = info.cache[key] {
            if let index = info.accessOrder.firstIndex(of: key) {
                info.accessOrder.remove(at: index)
            }
            info.accessOrder.append(key)
            sessionCaches[sessionID] = info
            return value
        }

        let value = build()
        var info = sessionCaches[sessionID] ?? SessionCacheInfo()
        info.cache[key] = value
        info.totalCharacters += key.estimatedCharacterCount
        info.accessOrder.append(key)

        while info.totalCharacters > maxCharsPerSession || info.accessOrder.count > maxItemsPerSession {
            guard let oldestKey = info.accessOrder.first else { break }
            info.accessOrder.removeFirst()
            if info.cache.removeValue(forKey: oldestKey) != nil {
                info.totalCharacters -= oldestKey.estimatedCharacterCount
            }
        }

        sessionCaches[sessionID] = info
        return value
    }

    func clearSession(_ sessionID: UUID) {
        sessionCaches.removeValue(forKey: sessionID)
    }

    func clearAll() {
        sessionCaches.removeAll()
    }
}

struct MarkdownInlineDocument {
    let fragments: [MarkdownInlineFragment]

    @MainActor
    func text(mathFontSize: CGFloat, mathColor: UIColor) -> Text {
        fragments.reduce(Text("")) { partial, fragment in
            switch fragment {
            case let .text(attributed, _, _):
                return partial + Text(attributed)
            case let .ruby(attributed, _, _, reading):
                // SwiftUI 的 Text 画不了注音，写成"字(注音)"。
                return partial + Text(attributed) + Text("(\(reading))")
            case let .math(latex, fallback):
                let rendered = InlineMathRenderer.render(
                    latex: latex, fontSize: mathFontSize, color: mathColor
                )

                if let rendered {
                    if !rendered.fragments.isEmpty {
                        return partial + rendered.fragments.enumerated().reduce(Text("")) { result, entry in
                            result + (entry.offset == 0 ? Text("") : Text("\u{200B}"))
                                + Text(Image(uiImage: entry.element)).baselineOffset(-rendered.descent)
                        }
                    }
                    return partial + Text(Image(uiImage: rendered.image)).baselineOffset(-rendered.descent)
                }
                return partial + Text(fallback)
            }
        }
    }

    /// `resolvesMath`：没缓存的公式当场画好、按真实大小放（表格格子用，见下面公式那段）。
    /// `rubyAsText`：注音写成"字(注音)"（表格格子用：格子是直接画的，画不出注音）。
    @MainActor
    func attributedString(
        mathFontSize: CGFloat,
        mathColor: UIColor,
        inheritedColor: UIColor,
        lineSpacing: CGFloat,
        resolvesMath: Bool = false,
        rubyAsText: Bool = false
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        /// 有注音时这一段每行至少多高（字高 + 注音高）；0 是没有注音。
        var rubyLineHeight: CGFloat = 0
        for fragment in fragments {
            switch fragment {
            case let .text(attributed, textKitFont, decorations):
                result.append(Self.bridged(attributed, textKitFont: textKitFont, decorations: decorations))
            case let .ruby(attributed, textKitFont, decorations, reading):
                // 第 145 条：TextKit 2 文字框用系统的注音画在字上方（它不给注音留地方，下面把这一段的行高调高）；
                // 表格格子是直接画的，画不出注音，写成"字(注音)"。
                if rubyAsText {
                    var text = attributed
                    text.append(AttributedString("(\(reading))"))
                    result.append(Self.bridged(text, textKitFont: textKitFont, decorations: decorations))
                } else {
                    let bridged = Self.bridged(attributed, textKitFont: textKitFont, decorations: decorations)
                    let annotation = CTRubyAnnotationCreateWithAttributes(
                        .center, .auto, .before, reading as CFString,
                        [kCTRubyAnnotationSizeFactorAttributeName: Self.rubySizeFactor] as CFDictionary
                    )
                    bridged.addAttribute(NSAttributedString.Key(kCTRubyAnnotationAttributeName as String), value: annotation,
                                         range: NSRange(location: 0, length: bridged.length))
                    result.append(bridged)
                    rubyLineHeight = max(rubyLineHeight,
                                         textKitFont.lineHeight + textKitFont.pointSize * Self.rubySizeFactor * 1.25)
                }
            case let .math(latex, fallback):
                let fallbackText = String(fallback.characters)
                if latex.utf16.count > RichTextRenderBudget.maxInlineMathUTF16 {
                    result.append(NSAttributedString(fallback))
                } else if let cached = InlineMathRenderer.cached(latex: latex, fontSize: mathFontSize, color: mathColor),
                          !cached.fragments.isEmpty {
                    for (index, image) in cached.fragments.enumerated() {
                        if index > 0 { result.append(NSAttributedString(string: "\u{200B}")) }
                        let attachment = NSTextAttachment()
                        attachment.image = image
                        attachment.bounds = CGRect(x: 0, y: -cached.descent, width: image.size.width, height: image.size.height)
                        result.append(NSAttributedString(attachment: attachment))
                    }
                } else if resolvesMath,
                          let rendered = InlineMathRenderer.render(latex: latex, fontSize: mathFontSize, color: mathColor) {
                    // 第 107 条①（10-31 用户："这个变形是啥意思"→"仨都做"）：表格格子直接把富文本画上去，没有文本视图来把
                    // `LazyInlineMathTextAttachment` 换成真实大小，于是一直按估的宽度（LaTeX 字数 × 0.56 × 字号）把公式图撑满、横向拉长。
                    // 表格里的字少，当场画好按真实大小放。
                    for (index, image) in (rendered.fragments.isEmpty ? [rendered.image] : rendered.fragments).enumerated() {
                        if index > 0 { result.append(NSAttributedString(string: "\u{200B}")) }
                        let attachment = NSTextAttachment()
                        attachment.image = image
                        attachment.bounds = CGRect(x: 0, y: -rendered.descent, width: image.size.width, height: image.size.height)
                        result.append(NSAttributedString(attachment: attachment))
                    }
                } else {
                    let attachment = LazyInlineMathTextAttachment(
                        latex: latex,
                        fallback: fallbackText,
                        fontSize: mathFontSize,
                        color: mathColor
                    )
                    result.append(
                        NSAttributedString(attachment: attachment)
                    )
                }
            }
        }

        let fullRange = NSRange(location: 0, length: result.length)
        guard fullRange.length > 0 else {
            return result
        }

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        paragraphStyle.lineBreakMode = .byCharWrapping
        // 第 145 条（11-01 实测）：TextKit 2 画注音但不给它留高度，第二行的注音会压到上一行的字上；
        // 有注音的这一段每行都调高，多出来的在字上方，正好放注音。量高度和画走同一份富文本，量的就是真高。
        if rubyLineHeight > 0 {
            paragraphStyle.minimumLineHeight = rubyLineHeight
        }
        result.addAttribute(
            .paragraphStyle,
            value: paragraphStyle,
            range: fullRange
        )
        result.enumerateAttribute(
            .foregroundColor,
            in: fullRange
        ) { value, range, _ in
            if value == nil {
                result.addAttribute(
                    .foregroundColor,
                    value: inheritedColor,
                    range: range
                )
            }
        }
        return result
    }

    /// 注音的字号是正文的一半。
    static let rubySizeFactor: CGFloat = 0.5

    /// 一段字转成 TextKit 用的富文本：字体、下划线、删除线、代码灰底、高亮、上下标。
    private static func bridged(
        _ attributed: AttributedString,
        textKitFont: UIFont,
        decorations: MarkdownTextKitDecorations
    ) -> NSMutableAttributedString {
        let bridged = NSMutableAttributedString(attributed)
        if bridged.length > 0 {
            let bridgedRange = NSRange(
                location: 0,
                length: bridged.length
            )
            // Do not rely on Foundation to translate SwiftUI Font
            // into a UIKit font. Supplying the renderer's concrete
            // UIFont preserves ordinary weight, native Latin italics
            // and the CJK shear matrix in the TextKit 2 path.
            bridged.addAttribute(
                .font,
                value: textKitFont,
                range: bridgedRange
            )
            if decorations.contains(.underline) {
                bridged.addAttribute(
                    .underlineStyle,
                    value: NSUnderlineStyle.single.rawValue,
                    range: bridgedRange
                )
            }
            if decorations.contains(.strikethrough) {
                bridged.addAttribute(
                    .strikethroughStyle,
                    value: NSUnderlineStyle.single.rawValue,
                    range: bridgedRange
                )
            }
            // 和 SwiftUI 那条路一样：代码灰底，再有高亮时高亮盖过它。
            if decorations.contains(.code) {
                bridged.addAttribute(
                    .backgroundColor,
                    value: UIColor.secondarySystemFill,
                    range: bridgedRange
                )
            }
            if decorations.contains(.highlight) {
                bridged.addAttribute(
                    .backgroundColor,
                    value: UIColor.systemYellow.withAlphaComponent(0.32),
                    range: bridgedRange
                )
            }
            // 上标抬高、下标压低，按已经缩小的字号算。
            if decorations.contains(.raised) || decorations.contains(.lowered) {
                bridged.addAttribute(
                    .baselineOffset,
                    value: textKitFont.pointSize
                        * (decorations.contains(.raised) ? 0.45 : -0.2),
                    range: bridgedRange
                )
            }
        }
        return bridged
    }
}

/// TextKit 2 requests attachment images as layout fragments enter its viewport.
/// Keeping the formula rasterization behind that request prevents a dense,
/// 1,500-formula paragraph from allocating 1,500 images in one main-thread
/// body pass. The shared LRU still bounds the images that remain resident.
final class LazyInlineMathTextAttachment: NSTextAttachment, @unchecked Sendable {
    private let latex: String
    private let fallback: String
    private let fontSize: CGFloat
    private let color: UIColor
    private let estimatedBounds: CGRect
    private weak var textView: UITextView?
    private var didFailResolution = false
    private var fallbackRendered: InlineMathRenderer.Rendered?

    init(
        latex: String,
        fallback: String,
        fontSize: CGFloat,
        color: UIColor
    ) {
        self.latex = latex
        self.fallback = fallback
        self.fontSize = fontSize
        self.color = color
        // A non-zero estimate lets TextKit lay out distant fragments without
        // forcing formula rasterization to resolve them. Visible fragments ask again via
        // `attachmentBounds`, where the exact rendered size is available.
        let estimatedWidth = min(
            320,
            max(fontSize, CGFloat(max(1, min(latex.count, 40))) * fontSize * 0.56)
        )
        let estimatedBounds = CGRect(
            x: 0,
            y: -fontSize * 0.24,
            width: estimatedWidth,
            height: fontSize * 1.25
        )
        self.estimatedBounds = estimatedBounds
        super.init(data: nil, ofType: nil)
        allowsTextAttachmentView = false
        bounds = estimatedBounds
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func bind(to textView: UITextView) {
        self.textView = textView
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any],
        location: any NSTextLocation,
        textContainer: NSTextContainer?,
        proposedLineFragment: CGRect,
        position: CGPoint
    ) -> CGRect {
        guard shouldResolve(in: proposedLineFragment) else {
            return estimatedBounds
        }
        guard let rendered = resolveIfNeeded() else {
            return estimatedBounds
        }
        return CGRect(
            x: 0,
            y: -rendered.descent,
            width: rendered.image.size.width,
            height: rendered.image.size.height
        )
    }

    override func image(
        for imageBounds: CGRect,
        attributes: [NSAttributedString.Key: Any],
        location: any NSTextLocation,
        textContainer: NSTextContainer?
    ) -> UIImage? {
        // TextKit normally asks for attachment images while UIKit is laying
        // out/drawing on the main thread, but background measurement is not an
        // API contract we should turn into a process trap. Returning nil keeps
        // the estimated attachment bounds for that off-main pass; the visible
        // main-thread pass resolves and caches the native formula image.
        guard Thread.isMainThread else {
            return nil
        }
        return resolveIfNeeded()?.image ?? fallbackImage().image
    }

    private func shouldResolve(in lineFragment: CGRect) -> Bool {
        // `MainActor.assumeIsolated` traps when a framework callback arrives
        // off-main. Distant/background TextKit measurement only needs the
        // estimate installed in `bounds`, so it can safely skip resolution.
        guard Thread.isMainThread else {
            return false
        }
        guard let textView else {
            // During attributed-string assignment TextKit may walk the entire
            // document to estimate its scroll extent. Do not rasterize every
            // distant formula in that pass.
            return false
        }
        return MainActor.assumeIsolated {
            let prefetchDistance = max(240, textView.bounds.height)
            let viewport = textView.bounds.insetBy(
                dx: 0,
                dy: -prefetchDistance
            )
            return viewport.intersects(lineFragment)
        }
    }

    private func resolveIfNeeded() -> InlineMathRenderer.Rendered? {
        guard Thread.isMainThread else {
            return nil
        }
        if didFailResolution {
            return nil
        }
        let formula = latex
        let formulaFontSize = fontSize
        let formulaColor = color
        let rendered: InlineMathRenderer.Rendered? = MainActor.assumeIsolated {
            () -> InlineMathRenderer.Rendered? in
            InlineMathRenderer.render(
                latex: formula, fontSize: formulaFontSize, color: formulaColor
            )
        }

        if rendered == nil {
            didFailResolution = true
        }
        return rendered
    }

    private func fallbackImage() -> InlineMathRenderer.Rendered {
        if let fallbackRendered {
            return fallbackRendered
        }
        let formula = latex
        let fallbackSource = fallback
        let formulaFontSize = fontSize
        let formulaColor = color
        let value = MainActor.assumeIsolated {
            let font = UIFont.monospacedSystemFont(
                ofSize: max(11, formulaFontSize * 0.82),
                weight: .regular
            )
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: formulaColor
            ]
            let source = fallbackSource.isEmpty ? formula : fallbackSource
            let measured = (source as NSString).size(withAttributes: attributes)
            let size = CGSize(
                width: min(640, max(1, ceil(measured.width + 2))),
                height: max(1, ceil(measured.height + 2))
            )
            let format = UIGraphicsImageRendererFormat.preferred()
            format.opaque = false
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                (source as NSString).draw(
                    at: CGPoint(x: 1, y: 1),
                    withAttributes: attributes
                )
            }
            return InlineMathRenderer.Rendered(
                image: image,
                descent: max(1, font.descender.magnitude)
            )
        }
        fallbackRendered = value
        return value
    }
}

struct MarkdownTextKitDecorations: OptionSet, Equatable {
    let rawValue: UInt8

    static let underline = Self(rawValue: 1 << 0)
    static let strikethrough = Self(rawValue: 1 << 1)
    static let highlight = Self(rawValue: 1 << 2)
    /// `<sup>` 上标、`<sub>` 下标。
    static let raised = Self(rawValue: 1 << 3)
    static let lowered = Self(rawValue: 1 << 4)
    /// 行内代码的灰底。SwiftUI 的背景色转不到 TextKit 里，要在这里再加一次。
    static let code = Self(rawValue: 1 << 5)
}

enum MarkdownInlineFragment {
    case text(
        AttributedString,
        textKitFont: UIFont,
        decorations: MarkdownTextKitDecorations
    )
    case math(latex: String, fallback: AttributedString)
    /// 第 145 条：带注音的一段字（不和前后的字并在一起，注音只挂在它身上）。
    case ruby(
        AttributedString,
        textKitFont: UIFont,
        decorations: MarkdownTextKitDecorations,
        reading: String
    )
}

enum MarkdownInlineRenderer {
    /// CJK system fonts generally do not ship an italic face, and physical
    /// iOS devices ignore SwiftUI AttributedString obliqueness for those
    /// glyphs. Keep Latin-only runs on the native italic path and give
    /// CJK-containing emphasis a Core Text font-matrix shear instead.
    private static let cjkSyntheticItalicSlant: CGFloat = 0.28

    static func document(
        from content: [RichMarkdownInline],
        style: MarkdownInlineStyle,
        dynamicTypeSize: DynamicTypeSize
    ) -> MarkdownInlineDocument {
        var fragments: [MarkdownInlineFragment] = []
        append(
            content,
            traits: InlineTraits(),
            style: style,
            dynamicTypeSize: dynamicTypeSize,
            to: &fragments
        )
        return MarkdownInlineDocument(fragments: fragments)
    }

    private struct InlineTraits {
        var isCode = false
        var isBold = false
        var isItalic = false
        var isUnderlined = false
        var isStrikethrough = false
        var isHighlighted = false
        var scale: RichMarkdownTextScale?
        var linkDestination: String?
    }

    private static func append(
        _ content: [RichMarkdownInline],
        traits: InlineTraits,
        style: MarkdownInlineStyle,
        dynamicTypeSize: DynamicTypeSize,
        to fragments: inout [MarkdownInlineFragment]
    ) {
        for inline in content {
            switch inline {
            case let .text(text):
                appendStyledText(
                    text,
                    traits: traits,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize,
                    to: &fragments
                )
            case .softBreak, .lineBreak:
                appendText(
                    attributedText(
                        from: "\n",
                        traits: traits,
                        style: style,
                        dynamicTypeSize: dynamicTypeSize
                    ),
                    to: &fragments
                )
            case let .code(code):
                var nestedTraits = traits
                nestedTraits.isCode = true
                appendText(
                    attributedText(
                        from: code,
                        traits: nestedTraits,
                        style: style,
                        dynamicTypeSize: dynamicTypeSize
                    ),
                    to: &fragments
                )
            case let .emphasis(children):
                var nestedTraits = traits
                nestedTraits.isItalic = true
                append(
                    children,
                    traits: nestedTraits,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize,
                    to: &fragments
                )
            case let .strong(children):
                var nestedTraits = traits
                nestedTraits.isBold = true
                append(
                    children,
                    traits: nestedTraits,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize,
                    to: &fragments
                )
            case let .underline(children):
                var nestedTraits = traits
                nestedTraits.isUnderlined = true
                append(
                    children,
                    traits: nestedTraits,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize,
                    to: &fragments
                )
            case let .strikethrough(children):
                var nestedTraits = traits
                nestedTraits.isStrikethrough = true
                append(
                    children,
                    traits: nestedTraits,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize,
                    to: &fragments
                )
            case let .highlight(children):
                var nestedTraits = traits
                nestedTraits.isHighlighted = true
                append(
                    children,
                    traits: nestedTraits,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize,
                    to: &fragments
                )
            case let .scaled(scale, children):
                var nestedTraits = traits
                nestedTraits.scale = scale
                append(
                    children,
                    traits: nestedTraits,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize,
                    to: &fragments
                )
            case let .ruby(base, reading):
                // 第 145 条：字照当前样式排（里面的加粗之类不细分），注音挂在这一段上；没配上字的写成"(注音)"。
                let text = base.plainTextFallback
                guard !text.isEmpty else {
                    appendStyledText("(\(reading))", traits: traits, style: style, dynamicTypeSize: dynamicTypeSize, to: &fragments)
                    continue
                }
                let rendered = attributedText(from: text, traits: traits, style: style, dynamicTypeSize: dynamicTypeSize)
                fragments.append(.ruby(rendered.attributed, textKitFont: rendered.textKitFont,
                                       decorations: rendered.textKitDecorations, reading: reading))
            case let .link(destination, _, children):
                var nestedTraits = traits
                nestedTraits.linkDestination = destination
                if children.isEmpty, let destination {
                    appendText(
                        attributedText(
                            from: destination,
                            traits: nestedTraits,
                            style: style,
                            dynamicTypeSize: dynamicTypeSize
                        ),
                        to: &fragments
                    )
                } else {
                    append(
                        children,
                        traits: nestedTraits,
                        style: style,
                        dynamicTypeSize: dynamicTypeSize,
                        to: &fragments
                    )
                }
            case let .image(source, _, alt):
                var nestedTraits = traits
                // 第 266 条：对话文件夹里的图（wenxia-file:）点了直接看图，地址加个记号和普通文件链接分开。
                nestedTraits.linkDestination = ConversationFileLink.imageLinkDestination(source)
                appendText(
                    attributedText(
                        from: "🖼︎ ",
                        traits: nestedTraits,
                        style: style,
                        dynamicTypeSize: dynamicTypeSize
                    ),
                    to: &fragments
                )
                if alt.isEmpty {
                    appendText(
                        attributedText(
                            from: ConversationFileLink.imageLabel(source),
                            traits: nestedTraits,
                            style: style,
                            dynamicTypeSize: dynamicTypeSize
                        ),
                        to: &fragments
                    )
                } else {
                    append(
                        alt,
                        traits: nestedTraits,
                        style: style,
                        dynamicTypeSize: dynamicTypeSize,
                        to: &fragments
                    )
                }
            case let .html(source):
                appendText(
                    attributedText(
                        from: source,
                        traits: traits,
                        style: style,
                        dynamicTypeSize: dynamicTypeSize
                    ),
                    to: &fragments
                )
            case let .math(math):
                fragments.append(
                    .math(
                        latex: math.latex,
                        fallback: attributedText(
                            from: math.source,
                            traits: traits,
                            style: style,
                            dynamicTypeSize: dynamicTypeSize
                        ).attributed
                    )
                )
            }
        }
    }

    /// A Markdown text node may contain both CJK and Latin glyphs. Applying a
    /// CJK fallback font matrix to that entire node can replace Latin glyphs
    /// with the fallback face. Split only italic text into homogeneous runs so
    /// CJK keeps the synthetic shear while Latin keeps its native italic face.
    private static func appendStyledText(
        _ text: String,
        traits: InlineTraits,
        style: MarkdownInlineStyle,
        dynamicTypeSize: DynamicTypeSize,
        to fragments: inout [MarkdownInlineFragment]
    ) {
        guard traits.isItalic, text.usesCJKItalicFont else {
            appendText(
                attributedText(
                    from: text,
                    traits: traits,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize
                ),
                to: &fragments
            )
            return
        }

        var run = ""
        var runUsesCJKFont: Bool?
        for character in text {
            let characterUsesCJKFont = character.usesCJKItalicFont
            if let runUsesCJKFont,
               runUsesCJKFont != characterUsesCJKFont {
                appendText(
                    attributedText(
                        from: run,
                        traits: traits,
                        style: style,
                        dynamicTypeSize: dynamicTypeSize
                    ),
                    to: &fragments
                )
                run.removeAll(keepingCapacity: true)
            }
            runUsesCJKFont = characterUsesCJKFont
            run.append(character)
        }
        if !run.isEmpty {
            appendText(
                attributedText(
                    from: run,
                    traits: traits,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize
                ),
                to: &fragments
            )
        }
    }

    private struct RenderedInlineText {
        let attributed: AttributedString
        let textKitFont: UIFont
        let textKitDecorations: MarkdownTextKitDecorations
    }

    private static func appendText(
        _ rendered: RenderedInlineText,
        to fragments: inout [MarkdownInlineFragment]
    ) {
        let value = rendered.attributed
        guard !value.characters.isEmpty else {
            return
        }
        let textKitFont = rendered.textKitFont
        let decorations = rendered.textKitDecorations
        if case let .text(
            previous,
            previousTextKitFont,
            previousDecorations
        )? = fragments.last,
           previousTextKitFont.isEqual(textKitFont),
           previousDecorations == decorations {
            var merged = previous
            merged.append(value)
            fragments[fragments.count - 1] = .text(
                merged,
                textKitFont: textKitFont,
                decorations: decorations
            )
        } else {
            fragments.append(.text(
                value,
                textKitFont: textKitFont,
                decorations: decorations
            ))
        }
    }

    private static func attributedText(
        from text: String,
        traits: InlineTraits,
        style: MarkdownInlineStyle,
        dynamicTypeSize: DynamicTypeSize
    ) -> RenderedInlineText {
        var value = AttributedString(text)
        let usesSyntheticCJKItalic = traits.isItalic
            && text.usesCJKItalicFont
        if usesSyntheticCJKItalic {
            value.font = style.syntheticItalicFont(
                isCode: traits.isCode,
                isBold: traits.isBold,
                dynamicTypeSize: dynamicTypeSize,
                slant: cjkSyntheticItalicSlant
            )
        } else {
            value.font = style.font(
                isCode: traits.isCode,
                isBold: traits.isBold,
                isItalic: traits.isItalic
            )
        }
        if let toneColor = style.tone.color {
            value.foregroundColor = toneColor
        }
        if traits.isCode {
            value.backgroundColor = Color(.secondarySystemFill)
        }
        if traits.isUnderlined {
            value.underlineStyle = Text.LineStyle(
                pattern: .solid,
                color: style.tone.color ?? .primary
            )
        }
        if traits.isStrikethrough {
            value.strikethroughStyle = Text.LineStyle(
                pattern: .solid,
                color: style.tone.color ?? .primary
            )
        }
        if traits.isHighlighted {
            value.backgroundColor = Color(
                uiColor: UIColor.systemYellow.withAlphaComponent(0.32)
            )
        }
        if let destination = traits.linkDestination,
           let url = safeLinkURL(destination) {
            value.link = url
            value.foregroundColor = .accentColor
        }
        var textKitDecorations: MarkdownTextKitDecorations = []
        if traits.isCode {
            textKitDecorations.insert(.code)
        }
        if traits.isUnderlined {
            textKitDecorations.insert(.underline)
        }
        if traits.isStrikethrough {
            textKitDecorations.insert(.strikethrough)
        }
        if traits.isHighlighted {
            textKitDecorations.insert(.highlight)
        }
        var textKitFont = style.textKitFont(
            isCode: traits.isCode,
            isBold: traits.isBold,
            isItalic: traits.isItalic,
            dynamicTypeSize: dynamicTypeSize,
            syntheticItalicSlant: usesSyntheticCJKItalic
                ? cjkSyntheticItalicSlant
                : nil
        )
        // 改字号的文字一律走 TextKit（见 containsTextDecoration），所以只改这里的字体。
        if let scale = traits.scale {
            textKitFont = textKitFont.withSize(textKitFont.pointSize * scale.fontSizeRatio)
            switch scale {
            case .superscript: textKitDecorations.insert(.raised)
            case .subscript: textKitDecorations.insert(.lowered)
            case .smaller, .larger: break
            }
        }
        return RenderedInlineText(
            attributed: value,
            textKitFont: textKitFont,
            textKitDecorations: textKitDecorations
        )
    }

    private static func safeLinkURL(_ destination: String) -> URL? {
        guard destination.utf16.count
                <= RichTextRenderBudget.maxLinkDestinationUTF16,
              let components = URLComponents(string: destination),
              let scheme = components.scheme?.lowercased(),
              ["http", "https", "mailto", ConversationFileLink.scheme].contains(scheme) else {
            return nil
        }
        return components.url
    }
}

private extension RichMarkdownTextScale {
    /// 上标、下标、小字缩到 0.75，大字放到 1.2。
    var fontSizeRatio: CGFloat {
        switch self {
        case .superscript, .subscript, .smaller: 0.75
        case .larger: 1.2
        }
    }
}

extension Array where Element == RichMarkdownInline {
    var estimatedUTF16Count: Int {
        reduce(0) { $0 + $1.estimatedUTF16Count }
    }

    var plainTextFallback: String {
        map(\.plainTextFallback).joined()
    }

    var inlineMathFormulaCount: Int {
        reduce(0) { $0 + $1.inlineMathFormulaCount }
    }

    var containsTextDecoration: Bool {
        contains(where: \.containsTextDecoration)
    }

    func containsSyntheticCJKBoldItalic(inheritedBold: Bool) -> Bool {
        contains {
            $0.containsSyntheticCJKBoldItalic(
                isBold: inheritedBold,
                isItalic: false
            )
        }
    }
}

private extension RichMarkdownInline {
    func containsSyntheticCJKBoldItalic(
        isBold: Bool,
        isItalic: Bool
    ) -> Bool {
        switch self {
        case let .text(text), let .code(text), let .html(text):
            return isBold && isItalic && text.usesCJKItalicFont
        case let .emphasis(children):
            return children.contains {
                $0.containsSyntheticCJKBoldItalic(
                    isBold: isBold,
                    isItalic: true
                )
            }
        case let .strong(children):
            return children.contains {
                $0.containsSyntheticCJKBoldItalic(
                    isBold: true,
                    isItalic: isItalic
                )
            }
        case let .underline(children):
            return children.contains {
                $0.containsSyntheticCJKBoldItalic(
                    isBold: isBold,
                    isItalic: isItalic
                )
            }
        case let .strikethrough(children):
            return children.contains {
                $0.containsSyntheticCJKBoldItalic(
                    isBold: isBold,
                    isItalic: isItalic
                )
            }
        case let .highlight(children), let .scaled(_, children), let .ruby(children, _):
            return children.contains {
                $0.containsSyntheticCJKBoldItalic(
                    isBold: isBold,
                    isItalic: isItalic
                )
            }
        case let .link(_, _, children):
            return children.contains {
                $0.containsSyntheticCJKBoldItalic(
                    isBold: isBold,
                    isItalic: isItalic
                )
            }
        case let .image(_, _, alt):
            return alt.contains {
                $0.containsSyntheticCJKBoldItalic(
                    isBold: isBold,
                    isItalic: isItalic
                )
            }
        case .softBreak, .lineBreak, .math:
            return false
        }
    }

    var containsTextDecoration: Bool {
        switch self {
        // 注音（第 145 条）只有 TextKit 画得出，也走 TextKit。
        case .underline, .strikethrough, .highlight, .scaled, .ruby:
            return true
        case let .emphasis(children), let .strong(children):
            return children.containsTextDecoration
        case let .link(_, _, children):
            return children.containsTextDecoration
        case let .image(_, _, alt):
            return alt.containsTextDecoration
        case .text, .softBreak, .lineBreak, .code, .html, .math:
            return false
        }
    }

    var inlineMathFormulaCount: Int {
        switch self {
        case .math:
            return 1
        case let .emphasis(children),
             let .strong(children),
             let .underline(children),
             let .strikethrough(children),
             let .highlight(children),
             let .scaled(_, children),
             let .ruby(children, _):
            return children.inlineMathFormulaCount
        case let .link(_, _, children):
            return children.inlineMathFormulaCount
        case let .image(_, _, alt):
            return alt.inlineMathFormulaCount
        case .text, .softBreak, .lineBreak, .code, .html:
            return 0
        }
    }

    var estimatedUTF16Count: Int {
        switch self {
        case let .text(text), let .code(text), let .html(text):
            return text.utf16.count
        case .softBreak, .lineBreak:
            return 1
        case let .emphasis(children),
             let .strong(children),
             let .underline(children),
             let .strikethrough(children),
             let .highlight(children),
             let .scaled(_, children):
            return children.estimatedUTF16Count
        case let .ruby(children, reading):
            return children.estimatedUTF16Count + reading.utf16.count + 2
        case let .link(destination, title, children):
            return max(
                children.estimatedUTF16Count,
                destination?.utf16.count ?? 0,
                title?.utf16.count ?? 0
            )
        case let .image(source, title, alt):
            return 3 + max(
                alt.estimatedUTF16Count,
                source?.utf16.count ?? 0,
                title?.utf16.count ?? 0
            )
        case let .math(math):
            return math.source.utf16.count
        }
    }

    var plainTextFallback: String {
        switch self {
        case let .text(text), let .code(text), let .html(text):
            return text
        case .softBreak, .lineBreak:
            return "\n"
        case let .emphasis(children),
             let .strong(children),
             let .underline(children),
             let .strikethrough(children),
             let .highlight(children),
             let .scaled(_, children):
            return children.plainTextFallback
        case let .ruby(children, reading):
            let base = children.plainTextFallback
            return base + "(" + reading + ")"
        case let .link(destination, _, children):
            return children.isEmpty
                ? (destination ?? "")
                : children.plainTextFallback
        case let .image(source, _, alt):
            return "🖼︎ " + (alt.isEmpty ? (source ?? "图片") : alt.plainTextFallback)
        case let .math(math):
            return math.source
        }
    }
}

fileprivate enum CJKFriendlyMarkdownNormalizer {
    private static let invisibleSeparator = "\u{2060}"

    static func normalizeInlineEmphasis(in text: String) -> String {
        guard text.contains("*") || text.contains("_") else {
            return text
        }
        guard text.utf16.count <= RichTextRenderBudget.maxCJKNormalizationUTF16 else {
            return text
        }
        let markerCount = text.reduce(into: 0) { count, character in
            if character == "*" || character == "_" {
                count += 1
            }
        }
        guard markerCount <= RichTextRenderBudget.maxCJKNormalizationMarkers else {
            return text
        }

        var output = text
        output = rewriteOutsideProtectedRanges(in: output) { value in
            normalizeUnderscoreEmphasis(in: value, markerLength: 2)
        }
        output = rewriteOutsideProtectedRanges(in: output) { value in
            normalizeUnderscoreEmphasis(in: value, markerLength: 1)
        }
        output = rewriteOutsideProtectedRanges(in: output) { value in
            normalizeClosingEmphasisBeforeCJK(in: value, marker: "***")
        }
        output = rewriteOutsideProtectedRanges(in: output) { value in
            normalizeClosingEmphasisBeforeCJK(in: value, marker: "**")
        }
        output = rewriteOutsideProtectedRanges(in: output) { value in
            normalizeClosingEmphasisBeforeCJK(in: value, marker: "*")
        }
        return output
    }

    /// Markdown code spans and link destinations are opaque text. Running the
    /// CJK workaround across them can silently change source code or URLs.
    private static func rewriteOutsideProtectedRanges(
        in text: String,
        transform: (String) -> String
    ) -> String {
        let ranges = protectedRanges(in: text)
        guard !ranges.isEmpty else {
            return transform(text)
        }

        var output = ""
        var cursor = text.startIndex
        for range in ranges {
            guard range.lowerBound >= cursor else {
                continue
            }
            output += transform(String(text[cursor..<range.lowerBound]))
            output += String(text[range])
            cursor = range.upperBound
        }
        output += transform(String(text[cursor...]))
        return output
    }

    fileprivate static func protectedRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var index = text.startIndex

        while index < text.endIndex {
            if text[index] == "`" {
                let markerStart = index
                var markerEnd = index
                while markerEnd < text.endIndex, text[markerEnd] == "`" {
                    markerEnd = text.index(after: markerEnd)
                }
                let marker = String(text[markerStart..<markerEnd])
                if let closing = text.range(of: marker, range: markerEnd..<text.endIndex) {
                    ranges.append(markerStart..<closing.upperBound)
                    index = closing.upperBound
                } else {
                    // An unmatched backtick is literal Markdown text. Treating
                    // the rest of the response as code prevented every later
                    // link, emphasis marker and formula from rendering.
                    index = markerEnd
                }
                continue
            }

            if text[index] == "[" || (text[index] == "!"
                && text.index(after: index) < text.endIndex
                && text[text.index(after: index)] == "[") {
                let linkStart = text[index] == "["
                    ? index
                    : text.index(after: index)
                if let linkEnd = linkRange(from: linkStart, in: text) {
                    ranges.append((text[index] == "!" ? index : linkStart)..<linkEnd.upperBound)
                    index = linkEnd.upperBound
                    continue
                }
            }

            if text[index] == "<",
               let close = text[index...].firstIndex(of: ">"),
               close > text.index(after: index) {
                let body = String(text[text.index(after: index)..<close])
                if body.contains("://") || body.hasPrefix("mailto:") || body.contains("@") {
                    ranges.append(index..<text.index(after: close))
                    index = text.index(after: close)
                    continue
                }
            }

            index = text.index(after: index)
        }

        return ranges
    }

    private static func linkRange(
        from start: String.Index,
        in text: String
    ) -> Range<String.Index>? {
        guard start < text.endIndex, text[start] == "[" else {
            return nil
        }

        var labelIndex = text.index(after: start)
        while labelIndex < text.endIndex {
            if text[labelIndex] == "]", !isEscaped(labelIndex, in: text) {
                break
            }
            labelIndex = text.index(after: labelIndex)
        }
        guard labelIndex < text.endIndex else {
            return nil
        }

        var destinationStart = text.index(after: labelIndex)
        while destinationStart < text.endIndex, text[destinationStart].isWhitespace {
            destinationStart = text.index(after: destinationStart)
        }
        guard destinationStart < text.endIndex, text[destinationStart] == "(" else {
            return nil
        }

        var depth = 1
        var destinationIndex = text.index(after: destinationStart)
        while destinationIndex < text.endIndex {
            let character = text[destinationIndex]
            if !isEscaped(destinationIndex, in: text) {
                if character == "(" {
                    depth += 1
                } else if character == ")" {
                    depth -= 1
                    if depth == 0 {
                        return start..<text.index(after: destinationIndex)
                    }
                }
            }
            destinationIndex = text.index(after: destinationIndex)
        }
        return nil
    }

    private static func normalizeUnderscoreEmphasis(in text: String, markerLength: Int) -> String {
        let marker = String(repeating: "_", count: markerLength)
        let replacement = String(repeating: "*", count: markerLength)
        return rewriteDelimitedEmphasis(in: text, marker: marker, replacement: replacement)
    }

    private static func normalizeClosingEmphasisBeforeCJK(in text: String, marker: String) -> String {
        rewriteDelimitedEmphasis(in: text, marker: marker, replacement: marker)
    }

    static func removeInsertedSeparators(from attributedString: inout AttributedString) {
        while let range = attributedString.range(of: " " + invisibleSeparator) {
            attributedString.removeSubrange(range)
        }
        while let range = attributedString.range(of: invisibleSeparator) {
            attributedString.removeSubrange(range)
        }
    }

    private static func rewriteDelimitedEmphasis(
        in text: String,
        marker: String,
        replacement: String
    ) -> String {
        var output = ""
        var index = text.startIndex

        while index < text.endIndex {
            guard text[index...].hasPrefix(marker),
                  !isEscaped(index, in: text),
                  let closeRange = closingMarkerRange(after: text.index(index, offsetBy: marker.count), in: text, marker: marker) else {
                output.append(text[index])
                index = text.index(after: index)
                continue
            }

            let contentStart = text.index(index, offsetBy: marker.count)
            let content = String(text[contentStart..<closeRange.lowerBound])

            guard content.containsCJK else {
                output.append(text[index])
                index = text.index(after: index)
                continue
            }

            output += replacement
            output += content
            output += replacement
            if closeRange.upperBound < text.endIndex,
               String(text[closeRange.upperBound]).containsCJK {
                output += " " + invisibleSeparator
            }
            index = closeRange.upperBound
        }
        return output
    }

    private static func closingMarkerRange(
        after start: String.Index,
        in text: String,
        marker: String
    ) -> Range<String.Index>? {
        var searchStart = start
        while let range = text.range(of: marker, range: searchStart..<text.endIndex) {
            if !isEscaped(range.lowerBound, in: text) {
                return range
            }
            searchStart = range.upperBound
        }
        return nil
    }

    private static func isEscaped(_ index: String.Index, in text: String) -> Bool {
        var slashCount = 0
        var cursor = index
        while cursor > text.startIndex {
            let previous = text.index(before: cursor)
            guard text[previous] == "\\" else {
                break
            }
            slashCount += 1
            cursor = previous
        }
        return slashCount.isMultiple(of: 2) == false
    }

    fileprivate static func isEscapedForMarkdown(_ index: String.Index, in text: String) -> Bool {
        isEscaped(index, in: text)
    }
}

private extension String {
    var containsCJK: Bool {
        unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3400...0x4DBF,
                 0x4E00...0x9FFF,
                 0xF900...0xFAFF,
                 0x20000...0x2A6DF,
                 0x2A700...0x2B73F,
                 0x2B740...0x2B81F,
                 0x2B820...0x2CEAF,
                 0x3040...0x30FF,
                 0xAC00...0xD7AF:
                return true
            default:
                return false
            }
        }
    }

    var usesCJKItalicFont: Bool {
        unicodeScalars.contains { $0.usesCJKItalicFont }
    }
}

private extension Character {
    var usesCJKItalicFont: Bool {
        unicodeScalars.contains { $0.usesCJKItalicFont }
    }
}

private extension Unicode.Scalar {
    var usesCJKItalicFont: Bool {
        switch value {
        case 0x1100...0x11FF,
             0x2E80...0x303F,
             0x3040...0x30FF,
             0x3100...0x318F,
             0x31A0...0x31EF,
             0x3300...0x33FF,
             0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xA960...0xA97F,
             0xAC00...0xD7FF,
             0xF900...0xFAFF,
             0xFE30...0xFE4F,
             0xFF01...0xFF60,
             0xFFE0...0xFFEE,
             0x20000...0x2A6DF,
             0x2A700...0x2B73F,
             0x2B740...0x2B81F,
             0x2B820...0x2CEAF:
            return true
        default:
            return false
        }
    }
}

private enum InlineMathSplitter {
    enum Segment {
        case text(String)
        /// (内部 latex, 原始含定界符文本)
        case math(latex: String, raw: String)
    }

    /// 把文本切成「文字段 / 公式段」交替序列。
    ///
    /// 数学只能从普通文本中切出。代码跨度、链接（尤其是 URL）和
    /// 自动链接都作为不透明区间保留，避免 `$` 或反斜线被误解释。
    static func segments(from text: String) -> [Segment] {
        var result: [Segment] = []
        let ns = text as NSString
        let mathRanges = collectMathRanges(in: text)

        var cursor = 0
        for item in mathRanges {
            let range = item.range
            if range.location > cursor {
                let textPart = ns.substring(with: NSRange(location: cursor, length: range.location - cursor))
                if !textPart.isEmpty { result.append(.text(textPart)) }
            }
            result.append(.math(latex: item.latex, raw: ns.substring(with: range)))
            cursor = range.location + range.length
        }
        if cursor < ns.length {
            let tail = ns.substring(from: cursor)
            if !tail.isEmpty { result.append(.text(tail)) }
        }
        return result
    }

    /// 匹配 $...$ 的区间，返回 (整段含定界符的 NSRange, 内部 latex)。
    static func containsLikelyInlineMath(in text: String) -> Bool {
        if !collectMathRanges(in: text).isEmpty {
            return true
        }
        // Do not run the dollar scanner a second time here. This path is hit
        // from SwiftUI body evaluation while a response is streaming.
        return hasLikelyInlineMarker(in: text)
    }

    static func inlineDollarRanges(in text: String) -> [(range: NSRange, latex: String)] {
        collectMathRanges(in: text, dollarsOnly: true)
    }

    /// 粗判一段 $...$ 内容是否像数学，过滤 "$5 和 $10" 这类货币/普通文本误匹配。
    static func looksLikeMath(_ inner: String) -> Bool {
        let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return false
        }

        // A closing dollar preceded by whitespace is overwhelmingly a price
        // or prose delimiter (for example "$5 < $10"), not inline math.
        guard let last = trimmed.last, !last.isWhitespace else {
            return false
        }

        if trimmed.first?.isNumber == true,
           (trimmed.contains("<") || trimmed.contains(">")),
           !trimmed.contains("\\") {
            return false
        }

        // 含 LaTeX 命令一定是数学
        if trimmed.contains("\\") { return true }
        // 含典型数学算符/上下标记号
        let mathChars = CharacterSet(charactersIn: "^_=+*/<>(){}[]|≤≥≠√∑∫πθλμναβγ")
        if trimmed.unicodeScalars.contains(where: { mathChars.contains($0) }) {
            return true
        }

        if trimmed.count == 1 {
            return trimmed.unicodeScalars.allSatisfy { scalar in
                CharacterSet.letters.contains(scalar)
                    || CharacterSet.decimalDigits.contains(scalar)
            }
        }

        if trimmed.count == 2 {
            let scalars = Array(trimmed.unicodeScalars)
            let allLettersOrDigits = scalars.allSatisfy {
                CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
            }
            if allLettersOrDigits, scalars.contains(where: { CharacterSet.decimalDigits.contains($0) }) {
                return true
            }
        }

        // 纯文字（含中日韩或普通词语）不当作公式。
        return false
    }

    private static func hasLikelyInlineMarker(in text: String) -> Bool {
        let ns = text as NSString
        let protected = protectedNSRanges(in: text)
        var protectedIndex = 0
        var singleDollarCount = 0
        var offset = 0

        while offset < ns.length {
            while protectedIndex < protected.count,
                  protected[protectedIndex].location + protected[protectedIndex].length <= offset {
                protectedIndex += 1
            }
            if protectedIndex < protected.count,
               protected[protectedIndex].location <= offset {
                offset = protected[protectedIndex].location + protected[protectedIndex].length
                continue
            }

            if !isEscaped(offset, in: ns), ns.character(at: offset) == 92,
               offset + 1 < ns.length,
               (ns.character(at: offset + 1) == 40 || ns.character(at: offset + 1) == 91) {
                return true
            }

            guard ns.character(at: offset) == 36,
                  !isEscaped(offset, in: ns) else {
                offset += 1
                continue
            }

            if offset + 1 < ns.length, ns.character(at: offset + 1) == 36 {
                return true
            }
            singleDollarCount += 1
            offset += 1
        }

        return singleDollarCount % 2 == 1
    }

    private static func collectMathRanges(
        in text: String,
        dollarsOnly: Bool = false
    ) -> [(range: NSRange, latex: String)] {
        let ns = text as NSString
        let protected = protectedNSRanges(in: text)
        var protectedIndex = 0
        var ranges: [(range: NSRange, latex: String)] = []
        var pendingDollar: Int?
        var pendingBracket: Int?
        var offset = 0

        while offset < ns.length {
            if ranges.count >= RichTextRenderBudget.maxInlineMathFormulasPerBlock {
                break
            }
            while protectedIndex < protected.count,
                  protected[protectedIndex].location + protected[protectedIndex].length <= offset {
                protectedIndex += 1
            }
            if protectedIndex < protected.count,
               protected[protectedIndex].location <= offset {
                // A formula cannot cross an opaque Markdown token. Besides
                // being the correct boundary, resetting the pending opener
                // keeps the scan linear when a protected region is large.
                pendingDollar = nil
                pendingBracket = nil
                offset = protected[protectedIndex].location + protected[protectedIndex].length
                continue
            }

            if !dollarsOnly, pendingBracket == nil,
               offset + 1 < ns.length,
               ns.character(at: offset) == 92,
               ns.character(at: offset + 1) == 40,
               !isEscaped(offset, in: ns) {
                pendingBracket = offset
                offset += 2
                continue
            }

            if !dollarsOnly, let opening = pendingBracket,
               offset + 1 < ns.length,
               ns.character(at: offset) == 92,
               ns.character(at: offset + 1) == 41,
               !isEscaped(offset, in: ns) {
                let innerRange = NSRange(
                    location: opening + 2,
                    length: offset - (opening + 2)
                )
                let inner = ns.substring(with: innerRange)
                if !inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ranges.append((
                        NSRange(location: opening, length: offset + 2 - opening),
                        inner
                    ))
                }
                pendingBracket = nil
                offset += 2
                continue
            }

            guard ns.character(at: offset) == 36,
                  !isEscaped(offset, in: ns),
                  (offset == 0 || ns.character(at: offset - 1) != 36),
                  (offset + 1 >= ns.length || ns.character(at: offset + 1) != 36) else {
                offset += 1
                continue
            }

            if let opening = pendingDollar {
                let innerRange = NSRange(location: opening + 1, length: offset - opening - 1)
                let inner = ns.substring(with: innerRange)
                if !inner.contains("\n"), looksLikeMath(inner), isValidDollarPair(
                    opening: opening,
                    closing: offset,
                    inner: inner,
                    in: ns
                ) {
                    ranges.append((
                        NSRange(location: opening, length: offset + 1 - opening),
                        inner
                    ))
                    pendingDollar = nil
                    offset += 1
                    continue
                }

                // The old implementation kept searching after an invalid
                // closer, but that made every later `$` rescan the suffix.
                // Treating the newest delimiter as the next opener preserves
                // normal prose/currency behavior while keeping this pass O(n).
                pendingDollar = offset
            } else {
                pendingDollar = offset
            }
            offset += 1
        }

        return ranges
    }

    private static func protectedNSRanges(in text: String) -> [NSRange] {
        CJKFriendlyMarkdownNormalizer.protectedRanges(in: text).compactMap {
            NSRange($0, in: text)
        }
    }

    private static func isValidDollarPair(
        opening: Int,
        closing: Int,
        inner: String,
        in text: NSString
    ) -> Bool {
        guard let first = inner.first, !first.isWhitespace,
              let last = inner.last, !last.isWhitespace else {
            return false
        }

        if first.isNumber,
           closing + 1 < text.length,
           (48...57).contains(text.character(at: closing + 1)) {
            return false
        }

        // Do not turn a currency comparison into a one-sided formula.
        if first.isNumber,
           (inner.contains("<") || inner.contains(">")),
           !inner.contains("\\") {
            return false
        }
        return true
    }

    private static func isEscaped(_ offset: Int, in text: NSString) -> Bool {
        var slashCount = 0
        var cursor = offset - 1
        while cursor >= 0, text.character(at: cursor) == 92 {
            slashCount += 1
            cursor -= 1
        }
        return slashCount.isMultiple(of: 2) == false
    }

}

extension UIColor {
    var resolvedColorHash: Int {
        resolvedColor(with: UITraitCollection.current).cgColor.hashValue
    }
}

private extension UIImage {
    var estimatedRenderCost: Int {
        if let cgImage {
            return cgImage.bytesPerRow * cgImage.height
        }
        let scale = max(self.scale, 1)
        return max(1, Int(size.width * size.height * scale * scale * 4))
    }
}
