// 第 319 条（12-09，用户："我觉得最好一次做彻底 可以搞一个转换器给ai用"）：PDF 转 Word 的写文件那一半。
// 自己写 Word 文件（docx = 一个 zip，里面几份 XML），不加第三方库：段落、文字格式、表格（合并格、底色、边框）、
// 图片（嵌在行里 / 按页面位置浮动）、超链接、分栏、分节（每页纸张和页边距）、页眉页脚（页码用 PAGE 域）。
// 只管"怎么写成 Word"，不管 PDF 怎么认；认 PDF 在 PDFWordLayout / PDFWordReader。

import Foundation
import Compression
import CoreGraphics

/// 一个 Word 文档：一串块（段落、表格、分节）+ 一套页眉页脚 + 用到的图片。长度单位都是磅（pt），写出时再换成 Word 的单位。
struct DocxDocument {
    var blocks: [DocxBlock] = []
    /// 最后一节（body 末尾的 sectPr）。
    var finalSection = DocxSection()
    var header: [DocxParagraph]?
    var footer: [DocxParagraph]?
    var title: String?
    /// 默认字体、字号（styles.xml 的 docDefaults）。
    var defaultFont = "Times New Roman"
    var defaultEastAsiaFont = "SimSun"
    var defaultSize: CGFloat = 10.5
}

enum DocxBlock {
    case paragraph(DocxParagraph)
    case table(DocxTable)
    /// 这一节到这里结束（写成一个只带 sectPr 的空段落）。
    case sectionEnd(DocxSection)
}

struct DocxSection: Equatable {
    var pageWidth: CGFloat = 595.3
    var pageHeight: CGFloat = 841.9
    var marginTop: CGFloat = 72
    var marginBottom: CGFloat = 72
    var marginLeft: CGFloat = 72
    var marginRight: CGFloat = 72
    var headerDistance: CGFloat = 36
    var footerDistance: CGFloat = 36
    /// 分栏：每栏宽、栏间距（只有一栏时空）。
    var columns: [CGFloat] = []
    var columnSpacing: CGFloat = 18
    /// 每栏右边到下一栏的间距（比栏数少一个；空就都用 columnSpacing）。
    var columnGaps: [CGFloat] = []
    /// 从新的一页开始（false = 接着上一节，同一页里换分栏）。
    var startsNewPage = true
}

enum DocxAlignment: String {
    case left, center, right, both
}

enum DocxVerticalAlign: String {
    case superscript, `subscript`
}

struct DocxRunStyle: Equatable {
    var font: String?
    var eastAsiaFont: String?
    var size: CGFloat?
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    /// 六位十六进制，黑色写 nil。
    var color: String?
    /// 文字底色（六位十六进制）。
    var shading: String?
    var verticalAlign: DocxVerticalAlign?
}

enum DocxInline {
    case text(String, DocxRunStyle)
    case link(url: String, [(String, DocxRunStyle)])
    case image(DocxImage)
    case lineBreak
    case pageBreak
    case columnBreak
    case tab
    /// 页码（PAGE 域）。
    case pageNumber(DocxRunStyle)
}

struct DocxImage {
    var data: Data
    /// "png" 或 "jpeg"。
    var format: String
    var width: CGFloat
    var height: CGFloat
    /// 有值就按页面位置浮动（离纸张左上角多少磅），不挤开文字（旁边文字的位置已经按原文用缩进排好）；nil 就嵌在行里。
    var pageOffset: CGPoint?
    /// 浮动时放在文字下面（整页扫描图这类）。
    var behindText = false
    var description = ""
}

struct DocxParagraph {
    var inlines: [DocxInline] = []
    var alignment: DocxAlignment = .left
    var indentLeft: CGFloat = 0
    var indentRight: CGFloat = 0
    /// 正数首行缩进，负数悬挂缩进。
    var firstLine: CGFloat = 0
    var spaceBefore: CGFloat = 0
    var spaceAfter: CGFloat = 0
    /// 固定行距（磅）；nil 就单倍。
    var exactLineHeight: CGFloat?
    /// 至少这么高（磅）。
    var minimumLineHeight: CGFloat?
    /// 1、2、3 = 标题 1～3。
    var headingLevel: Int?
    var keepWithNext = false
    var shading: String?
    /// 段落上下的线（PDF 里单独的一条横线：分隔线、脚注线）。
    var borderTop: DocxBorder?
    var borderBottom: DocxBorder?
    /// 从新的一页开始（同一节里换页用这个，不用分节）。
    var pageBreakBefore = false
    /// 制表位（离栏左边多少磅、怎么对齐）：一行里隔开的几段字用制表符对到原来的位置。
    var tabStops: [(position: CGFloat, alignment: DocxAlignment)] = []

    var isEmpty: Bool { inlines.isEmpty }
}

struct DocxTableCell {
    var paragraphs: [DocxParagraph] = []
    var gridSpan = 1
    /// nil 不合并；true 竖着合并的第一格；false 接着上面合并。
    var verticalMergeStart: Bool?
    var shading: String?
    var borderTop: DocxBorder?
    var borderBottom: DocxBorder?
    var borderLeft: DocxBorder?
    var borderRight: DocxBorder?
    var verticalAlign = "top"
}

struct DocxBorder: Equatable {
    var width: CGFloat = 0.5
    var color = "000000"
}

struct DocxTableRow {
    var cells: [DocxTableCell] = []
    var height: CGFloat?
}

struct DocxTable {
    var columnWidths: [CGFloat] = []
    var rows: [DocxTableRow] = []
    /// 表格左边离正文左边多少磅。
    var indent: CGFloat = 0
    var alignment: DocxAlignment = .left
}

enum DocxWriter {
    static func data(for document: DocxDocument) -> Data {
        var media: [(name: String, data: Data)] = []
        var relationships: [(id: String, type: String, target: String, external: Bool)] = []
        var nextRelationship = 10
        var nextDrawingID = 1
        func addRelationship(type: String, target: String, external: Bool) -> String {
            nextRelationship += 1
            let id = "rId\(nextRelationship)"
            relationships.append((id, type, target, external))
            return id
        }
        let imageType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"
        let linkType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink"
        var imageRelationships: [Data: String] = [:]

        func imageXML(_ image: DocxImage) -> String {
            let relationship: String
            if let existing = imageRelationships[image.data] {
                relationship = existing
            } else {
                let name = "image\(media.count + 1).\(image.format == "jpeg" ? "jpeg" : "png")"
                media.append((name, image.data))
                relationship = addRelationship(type: imageType, target: "media/\(name)", external: false)
                imageRelationships[image.data] = relationship
            }
            let id = nextDrawingID
            nextDrawingID += 1
            let cx = emu(image.width), cy = emu(image.height)
            let graphic = """
                <a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">\
                <pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:nvPicPr><pic:cNvPr id="\(id)" name="图片 \(id)"/><pic:cNvPicPr/></pic:nvPicPr>\
                <pic:blipFill><a:blip r:embed="\(relationship)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>\
                <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>\
                </a:graphicData></a:graphic>
                """
            let docPr = "<wp:docPr id=\"\(id)\" name=\"图片 \(id)\" descr=\"\(escape(image.description))\"/>"
            if let offset = image.pageOffset {
                return """
                    <w:r><w:drawing><wp:anchor distT="0" distB="0" distL="0" distR="0" simplePos="0" relativeHeight="\(id + 1000)" \
                    behindDoc="\(image.behindText ? 1 : 0)" locked="0" layoutInCell="1" allowOverlap="1"><wp:simplePos x="0" y="0"/>\
                    <wp:positionH relativeFrom="page"><wp:posOffset>\(emu(offset.x))</wp:posOffset></wp:positionH>\
                    <wp:positionV relativeFrom="page"><wp:posOffset>\(emu(offset.y))</wp:posOffset></wp:positionV>\
                    <wp:extent cx="\(cx)" cy="\(cy)"/><wp:effectExtent l="0" t="0" r="0" b="0"/>\
                    <wp:wrapNone/>\(docPr)<wp:cNvGraphicFramePr/>\(graphic)</wp:anchor></w:drawing></w:r>
                    """
            }
            return """
                <w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="\(cx)" cy="\(cy)"/><wp:effectExtent l="0" t="0" r="0" b="0"/>\
                \(docPr)<wp:cNvGraphicFramePr><a:graphicFrameLocks xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" noChangeAspect="1"/></wp:cNvGraphicFramePr>\
                \(graphic)</wp:inline></w:drawing></w:r>
                """
        }

        func paragraphXML(_ paragraph: DocxParagraph, section: DocxSection? = nil) -> String {
            var properties = ""
            if let level = paragraph.headingLevel { properties += "<w:pStyle w:val=\"Heading\(level)\"/>" }
            if paragraph.keepWithNext { properties += "<w:keepNext/>" }
            if paragraph.pageBreakBefore { properties += "<w:pageBreakBefore/>" }
            if paragraph.borderTop != nil || paragraph.borderBottom != nil {
                properties += "<w:pBdr>"
                for (name, border) in [("top", paragraph.borderTop), ("bottom", paragraph.borderBottom)] {
                    guard let border else { continue }
                    properties += "<w:\(name) w:val=\"single\" w:sz=\"\(max(2, min(96, Int((border.width * 8).rounded()))))\" w:space=\"1\" w:color=\"\(border.color)\"/>"
                }
                properties += "</w:pBdr>"
            }
            if let shading = paragraph.shading { properties += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(shading)\"/>" }
            if !paragraph.tabStops.isEmpty {
                properties += "<w:tabs>" + paragraph.tabStops.map { stop in
                    "<w:tab w:val=\"\(stop.alignment == .both ? "left" : stop.alignment.rawValue)\" w:pos=\"\(twips(max(0, stop.position)))\"/>"
                }.joined() + "</w:tabs>"
            }
            var spacing = "<w:spacing w:before=\"\(twips(paragraph.spaceBefore))\" w:after=\"\(twips(paragraph.spaceAfter))\""
            if let exact = paragraph.exactLineHeight {
                spacing += " w:line=\"\(twips(exact))\" w:lineRule=\"exact\""
            } else if let minimum = paragraph.minimumLineHeight {
                spacing += " w:line=\"\(twips(minimum))\" w:lineRule=\"atLeast\""
            } else {
                spacing += " w:line=\"240\" w:lineRule=\"auto\""
            }
            properties += spacing + "/>"
            if paragraph.indentLeft != 0 || paragraph.indentRight != 0 || paragraph.firstLine != 0 {
                var indent = "<w:ind w:left=\"\(twips(paragraph.indentLeft))\" w:right=\"\(twips(paragraph.indentRight))\""
                if paragraph.firstLine > 0 { indent += " w:firstLine=\"\(twips(paragraph.firstLine))\"" }
                if paragraph.firstLine < 0 { indent += " w:hanging=\"\(twips(-paragraph.firstLine))\"" }
                properties += indent + "/>"
            }
            if paragraph.alignment != .left { properties += "<w:jc w:val=\"\(paragraph.alignment.rawValue)\"/>" }
            if let section { properties += sectionXML(section) }
            var body = ""
            for inline in paragraph.inlines {
                switch inline {
                case .text(let text, let style):
                    body += runXML(text, style)
                case .link(let url, let parts):
                    let id = addRelationship(type: linkType, target: url, external: true)
                    body += "<w:hyperlink r:id=\"\(id)\" w:history=\"1\">" + parts.map { runXML($0.0, $0.1, link: true) }.joined() + "</w:hyperlink>"
                case .image(let image):
                    body += imageXML(image)
                case .lineBreak:
                    body += "<w:r><w:br/></w:r>"
                case .pageBreak:
                    body += "<w:r><w:br w:type=\"page\"/></w:r>"
                case .columnBreak:
                    body += "<w:r><w:br w:type=\"column\"/></w:r>"
                case .tab:
                    body += "<w:r><w:tab/></w:r>"
                case .pageNumber(let style):
                    body += "<w:fldSimple w:instr=\" PAGE \">" + runXML("1", style) + "</w:fldSimple>"
                }
            }
            return "<w:p><w:pPr>\(properties)</w:pPr>\(body)</w:p>"
        }

        func tableXML(_ table: DocxTable) -> String {
            var xml = "<w:tbl><w:tblPr><w:tblW w:w=\"\(twips(table.columnWidths.reduce(0, +)))\" w:type=\"dxa\"/>"
            if table.alignment != .left { xml += "<w:jc w:val=\"\(table.alignment == .both ? "left" : table.alignment.rawValue)\"/>" }
            if table.indent != 0 { xml += "<w:tblInd w:w=\"\(twips(table.indent))\" w:type=\"dxa\"/>" }
            xml += "<w:tblLayout w:type=\"fixed\"/><w:tblCellMar><w:top w:w=\"0\" w:type=\"dxa\"/><w:left w:w=\"57\" w:type=\"dxa\"/>"
            xml += "<w:bottom w:w=\"0\" w:type=\"dxa\"/><w:right w:w=\"57\" w:type=\"dxa\"/></w:tblCellMar><w:tblLook w:val=\"0000\"/></w:tblPr><w:tblGrid>"
            xml += table.columnWidths.map { "<w:gridCol w:w=\"\(twips($0))\"/>" }.joined() + "</w:tblGrid>"
            for row in table.rows {
                xml += "<w:tr>"
                if let height = row.height { xml += "<w:trPr><w:trHeight w:val=\"\(twips(height))\" w:hRule=\"atLeast\"/></w:trPr>" }
                var column = 0
                for cell in row.cells {
                    let width = table.columnWidths[min(column, table.columnWidths.count - 1)..<min(column + cell.gridSpan, table.columnWidths.count)].reduce(0, +)
                    column += cell.gridSpan
                    xml += "<w:tc><w:tcPr><w:tcW w:w=\"\(twips(width))\" w:type=\"dxa\"/>"
                    if cell.gridSpan > 1 { xml += "<w:gridSpan w:val=\"\(cell.gridSpan)\"/>" }
                    if let start = cell.verticalMergeStart { xml += start ? "<w:vMerge w:val=\"restart\"/>" : "<w:vMerge/>" }
                    xml += "<w:tcBorders>"
                    for (name, border) in [("top", cell.borderTop), ("left", cell.borderLeft), ("bottom", cell.borderBottom), ("right", cell.borderRight)] {
                        if let border {
                            xml += "<w:\(name) w:val=\"single\" w:sz=\"\(max(2, min(96, Int((border.width * 8).rounded()))))\" w:space=\"0\" w:color=\"\(border.color)\"/>"
                        } else {
                            xml += "<w:\(name) w:val=\"nil\"/>"
                        }
                    }
                    xml += "</w:tcBorders>"
                    if let shading = cell.shading { xml += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(shading)\"/>" }
                    if cell.verticalAlign != "top" { xml += "<w:vAlign w:val=\"\(cell.verticalAlign)\"/>" }
                    xml += "</w:tcPr>"
                    let paragraphs = cell.paragraphs.isEmpty ? [DocxParagraph()] : cell.paragraphs
                    xml += paragraphs.map { paragraphXML($0) }.joined()
                    xml += "</w:tc>"
                }
                xml += "</w:tr>"
            }
            return xml + "</w:tbl>"
        }

        var headerID: String?
        var footerID: String?
        var headerXMLText: String?
        var footerXMLText: String?

        func sectionXML(_ section: DocxSection) -> String {
            var xml = "<w:sectPr>"
            if let headerID { xml += "<w:headerReference w:type=\"default\" r:id=\"\(headerID)\"/>" }
            if let footerID { xml += "<w:footerReference w:type=\"default\" r:id=\"\(footerID)\"/>" }
            if !section.startsNewPage { xml += "<w:type w:val=\"continuous\"/>" }
            let landscape = section.pageWidth > section.pageHeight
            xml += "<w:pgSz w:w=\"\(twips(section.pageWidth))\" w:h=\"\(twips(section.pageHeight))\"\(landscape ? " w:orient=\"landscape\"" : "")/>"
            xml += "<w:pgMar w:top=\"\(twips(section.marginTop))\" w:right=\"\(twips(section.marginRight))\" w:bottom=\"\(twips(section.marginBottom))\" "
            xml += "w:left=\"\(twips(section.marginLeft))\" w:header=\"\(twips(section.headerDistance))\" w:footer=\"\(twips(section.footerDistance))\" w:gutter=\"0\"/>"
            if section.columns.count > 1 {
                xml += "<w:cols w:num=\"\(section.columns.count)\" w:space=\"\(twips(section.columnSpacing))\" w:equalWidth=\"0\">"
                for (index, width) in section.columns.enumerated() {
                    let gap = index < section.columnGaps.count ? section.columnGaps[index] : (index < section.columns.count - 1 ? section.columnSpacing : 0)
                    xml += "<w:col w:w=\"\(twips(width))\" w:space=\"\(twips(gap))\"/>"
                }
                xml += "</w:cols>"
            } else {
                xml += "<w:cols w:space=\"425\"/>"
            }
            return xml + "</w:sectPr>"
        }

        // 页眉页脚先写（关系编号要先有，sectPr 里引用）。
        let headerType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/header"
        let footerType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer"
        if let header = document.header, !header.isEmpty {
            headerID = addRelationship(type: headerType, target: "header1.xml", external: false)
            headerXMLText = header.map { paragraphXML($0) }.joined()
        }
        if let footer = document.footer, !footer.isEmpty {
            footerID = addRelationship(type: footerType, target: "footer1.xml", external: false)
            footerXMLText = footer.map { paragraphXML($0) }.joined()
        }

        var body = ""
        let blocks = document.blocks
        var index = 0
        while index < blocks.count {
            switch blocks[index] {
            case .paragraph(let paragraph):
                // 分节信息挂在这一节最后一段上，不另起一个空段（预览里空段会显示成一个小方框）。
                if index + 1 < blocks.count, case .sectionEnd(let section) = blocks[index + 1] {
                    body += paragraphXML(paragraph, section: section)
                    index += 1
                } else {
                    body += paragraphXML(paragraph)
                }
            case .table(let table): body += tableXML(table)
            case .sectionEnd(let section):
                body += paragraphXML(DocxParagraph(inlines: [], exactLineHeight: 1), section: section)
            }
            index += 1
        }
        body += sectionXML(document.finalSection)

        let namespaces = """
            xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
            xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
            xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
            xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
            xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"
            """
        let xmlHead = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        let documentXML = xmlHead + "<w:document \(namespaces)><w:body>\(body)</w:body></w:document>"

        var parts: [(String, Data)] = []
        var contentOverrides = [
            "<Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/>",
            "<Override PartName=\"/word/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml\"/>",
            "<Override PartName=\"/word/settings.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml\"/>",
            "<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/>",
            "<Override PartName=\"/docProps/app.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.extended-properties+xml\"/>"
        ]
        if let headerXMLText {
            parts.append(("word/header1.xml", Data((xmlHead + "<w:hdr \(namespaces)>\(headerXMLText)</w:hdr>").utf8)))
            contentOverrides.append("<Override PartName=\"/word/header1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml\"/>")
        }
        if let footerXMLText {
            parts.append(("word/footer1.xml", Data((xmlHead + "<w:ftr \(namespaces)>\(footerXMLText)</w:ftr>").utf8)))
            contentOverrides.append("<Override PartName=\"/word/footer1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml\"/>")
        }
        // 页眉页脚里也可能有链接、图片：它们的关系要写在各自的 rels 里。这里页眉页脚只放文字和页码，不会有。
        let contentTypes = xmlHead + """
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
            <Default Extension="xml" ContentType="application/xml"/>\
            <Default Extension="png" ContentType="image/png"/>\
            <Default Extension="jpeg" ContentType="image/jpeg"/>\
            \(contentOverrides.joined())</Types>
            """
        let rootRelationships = xmlHead + """
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
            <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>\
            <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>\
            <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>\
            </Relationships>
            """
        var documentRelationships = xmlHead + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        documentRelationships += "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
        documentRelationships += "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings\" Target=\"settings.xml\"/>"
        for relationship in relationships {
            documentRelationships += "<Relationship Id=\"\(relationship.id)\" Type=\"\(relationship.type)\" Target=\"\(escape(relationship.target))\"\(relationship.external ? " TargetMode=\"External\"" : "")/>"
        }
        documentRelationships += "</Relationships>"

        let stamp = ISO8601DateFormatter().string(from: Date())
        let core = xmlHead + """
            <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" \
            xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">\
            <dc:title>\(escape(document.title ?? ""))</dc:title><dcterms:created xsi:type="dcterms:W3CDTF">\(stamp)</dcterms:created>\
            <dcterms:modified xsi:type="dcterms:W3CDTF">\(stamp)</dcterms:modified></cp:coreProperties>
            """
        let app = xmlHead + "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\"><Application>Hesper</Application></Properties>"
        let settings = xmlHead + """
            <w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:defaultTabStop w:val="420"/>\
            <w:characterSpacingControl w:val="doNotCompress"/><w:compat><w:compatSetting w:name="compatibilityMode" w:uri="http://schemas.microsoft.com/office/word" w:val="15"/></w:compat></w:settings>
            """
        parts = [("[Content_Types].xml", Data(contentTypes.utf8)), ("_rels/.rels", Data(rootRelationships.utf8)),
                 ("docProps/core.xml", Data(core.utf8)), ("docProps/app.xml", Data(app.utf8)),
                 ("word/document.xml", Data(documentXML.utf8)), ("word/styles.xml", Data(stylesXML(document).utf8)),
                 ("word/settings.xml", Data(settings.utf8)),
                 ("word/_rels/document.xml.rels", Data(documentRelationships.utf8))] + parts
        for item in media { parts.append(("word/media/\(item.name)", item.data)) }
        return DocxZipWriter.archive(parts)
    }

    private static func runXML(_ text: String, _ style: DocxRunStyle, link: Bool = false) -> String {
        var properties = ""
        if link { properties += "<w:rStyle w:val=\"Hyperlink\"/>" }
        if style.font != nil || style.eastAsiaFont != nil {
            let latin = escape(style.font ?? style.eastAsiaFont ?? "")
            let eastAsia = escape(style.eastAsiaFont ?? style.font ?? "")
            properties += "<w:rFonts w:ascii=\"\(latin)\" w:hAnsi=\"\(latin)\" w:eastAsia=\"\(eastAsia)\" w:cs=\"\(latin)\"/>"
        }
        if style.bold { properties += "<w:b/><w:bCs/>" }
        if style.italic { properties += "<w:i/><w:iCs/>" }
        if style.strike { properties += "<w:strike/>" }
        // 链接照原样子：原文是黑字不带下划线的，不让"超链接"样式改成蓝字下划线。
        if let color = style.color ?? (link ? "000000" : nil) { properties += "<w:color w:val=\"\(color)\"/>" }
        if let size = style.size {
            let half = max(2, Int((size * 2).rounded()))
            properties += "<w:sz w:val=\"\(half)\"/><w:szCs w:val=\"\(half)\"/>"
        }
        if style.underline { properties += "<w:u w:val=\"single\"/>" } else if link { properties += "<w:u w:val=\"none\"/>" }
        if let shading = style.shading { properties += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(shading)\"/>" }
        if let vertical = style.verticalAlign { properties += "<w:vertAlign w:val=\"\(vertical.rawValue)\"/>" }
        // 制表符单独写，其余照原文（保留空格）。
        var xml = ""
        let pieces = text.components(separatedBy: "\t")
        for (index, piece) in pieces.enumerated() {
            if index > 0 { xml += "<w:tab/>" }
            if !piece.isEmpty { xml += "<w:t xml:space=\"preserve\">\(escape(piece))</w:t>" }
        }
        return "<w:r>\(properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>")\(xml)</w:r>"
    }

    private static func stylesXML(_ document: DocxDocument) -> String {
        let font = escape(document.defaultFont), eastAsia = escape(document.defaultEastAsiaFont)
        let size = Int((document.defaultSize * 2).rounded())
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        xml += "<w:styles xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:docDefaults><w:rPrDefault><w:rPr>"
        xml += "<w:rFonts w:ascii=\"\(font)\" w:hAnsi=\"\(font)\" w:eastAsia=\"\(eastAsia)\" w:cs=\"\(font)\"/><w:sz w:val=\"\(size)\"/><w:szCs w:val=\"\(size)\"/>"
        xml += "<w:lang w:val=\"en-US\" w:eastAsia=\"zh-CN\"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after=\"0\" w:line=\"240\" w:lineRule=\"auto\"/></w:pPr></w:pPrDefault></w:docDefaults>"
        xml += "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:qFormat/></w:style>"
        for level in 1...3 {
            xml += "<w:style w:type=\"paragraph\" w:styleId=\"Heading\(level)\"><w:name w:val=\"heading \(level)\"/><w:basedOn w:val=\"Normal\"/>"
            xml += "<w:next w:val=\"Normal\"/><w:uiPriority w:val=\"9\"/><w:qFormat/><w:pPr><w:keepNext/><w:outlineLvl w:val=\"\(level - 1)\"/></w:pPr></w:style>"
        }
        xml += "<w:style w:type=\"character\" w:styleId=\"Hyperlink\"><w:name w:val=\"Hyperlink\"/><w:rPr><w:color w:val=\"0563C1\"/><w:u w:val=\"single\"/></w:rPr></w:style>"
        xml += "<w:style w:type=\"table\" w:default=\"1\" w:styleId=\"TableNormal\"><w:name w:val=\"Normal Table\"/><w:tblPr><w:tblInd w:w=\"0\" w:type=\"dxa\"/>"
        xml += "<w:tblCellMar><w:top w:w=\"0\" w:type=\"dxa\"/><w:left w:w=\"108\" w:type=\"dxa\"/><w:bottom w:w=\"0\" w:type=\"dxa\"/><w:right w:w=\"108\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr></w:style>"
        return xml + "</w:styles>"
    }

    /// 磅 → 二十分之一磅（Word 的 twip）。
    static func twips(_ points: CGFloat) -> Int { Int((points * 20).rounded()) }
    /// 磅 → EMU（12700 一磅）。
    static func emu(_ points: CGFloat) -> Int { Int((points * 12_700).rounded()) }

    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default:
                // XML 1.0 不许的控制字符去掉（PDF 里偶尔有）。
                let value = scalar.value
                if value < 0x20, value != 0x09, value != 0x0A, value != 0x0D { continue }
                if value == 0xFFFE || value == 0xFFFF || (0xD800...0xDFFF).contains(value) { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

/// 最简单的 zip 写法（docx 用）：文字部分用 deflate 压，图片原样存。不用 zip64（单个 docx 超过 4GB 不现实）。
enum DocxZipWriter {
    static func archive(_ entries: [(name: String, data: Data)]) -> Data {
        var output = Data()
        var central = Data()
        let (dosTime, dosDate) = dosStamp(Date())
        for entry in entries {
            let nameBytes = Data(entry.name.utf8)
            let crc = DocxCRC32.checksum(entry.data)
            let isMedia = entry.name.hasPrefix("word/media/")
            let compressed = isMedia ? nil : deflate(entry.data)
            let method: UInt16 = compressed == nil ? 0 : 8
            let stored = compressed ?? entry.data
            let offset = UInt32(output.count)
            output.append(le32(0x0403_4B50))
            output.append(le16(20)); output.append(le16(0x0800)); output.append(le16(method))
            output.append(le16(dosTime)); output.append(le16(dosDate))
            output.append(le32(crc)); output.append(le32(UInt32(stored.count))); output.append(le32(UInt32(entry.data.count)))
            output.append(le16(UInt16(nameBytes.count))); output.append(le16(0))
            output.append(nameBytes)
            output.append(stored)

            central.append(le32(0x0201_4B50))
            central.append(le16(20)); central.append(le16(20)); central.append(le16(0x0800)); central.append(le16(method))
            central.append(le16(dosTime)); central.append(le16(dosDate))
            central.append(le32(crc)); central.append(le32(UInt32(stored.count))); central.append(le32(UInt32(entry.data.count)))
            central.append(le16(UInt16(nameBytes.count))); central.append(le16(0)); central.append(le16(0))
            central.append(le16(0)); central.append(le16(0)); central.append(le32(0)); central.append(le32(offset))
            central.append(nameBytes)
        }
        let centralOffset = UInt32(output.count)
        output.append(central)
        output.append(le32(0x0605_4B50))
        output.append(le16(0)); output.append(le16(0))
        output.append(le16(UInt16(entries.count))); output.append(le16(UInt16(entries.count)))
        output.append(le32(UInt32(central.count))); output.append(le32(centralOffset))
        output.append(le16(0))
        return output
    }

    /// 原始 deflate（Compression 的 ZLIB 就是不带头的 deflate，正好是 zip 要的）；压不成就返回 nil 原样存。
    private static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count + data.count / 8 + 1024
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                compression_encode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0, written < data.count else { return nil }
        output.count = written
        return output
    }

    private static func dosStamp(_ date: Date) -> (UInt16, UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let time = UInt16((parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2)
        let date = UInt16(max(0, (parts.year ?? 1980) - 1980) << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
        return (time, date)
    }

    private static func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private static func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
}

enum DocxCRC32 {
    private static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            for byte in buffer { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
