// 第 319 条：PDF 转 Word 的入口（给 AI 的转换工具用）。在手机上算，不联网；扫描页用系统自带的认字（Vision）。

import Foundation
import CoreGraphics
import PDFKit
import Vision

enum PDFWordConverter {
    struct Output {
        var data: Data
        var report: PDFWordReport
    }

    enum Failure: Error, LocalizedError {
        case unreadable, locked, empty, cancelled

        var errorDescription: String? {
            switch self {
            case .unreadable: return "这个 PDF 打不开（文件坏了或者不是 PDF）。"
            case .locked: return "这个 PDF 有打开密码，转不了。"
            case .empty: return "这个 PDF 里没有页面。"
            case .cancelled: return "转换停了。"
            }
        }
    }

    static func convert(data: Data, title: String?, cancelled: () -> Bool = { false }) throws -> Output {
        guard let document = PDFDocument(data: data) else { throw Failure.unreadable }
        if document.isLocked, !document.unlock(withPassword: "") { throw Failure.locked }
        guard document.pageCount > 0 else { throw Failure.empty }
        var report = PDFWordReport()
        var options = PDFWordOptions()
        options.recognizeText = recognizeText
        guard let docx = PDFWordLayout.convert(document: document, options: options, title: title, report: &report, cancelled: cancelled) else {
            throw cancelled() ? Failure.cancelled : Failure.empty
        }
        if report.formulaImageCount > 0 {
            report.notes.append("\(report.formulaImageCount) 处公式转成了图片（样子和原来一样，但不能直接改里面的字）。")
        }
        if report.figureImageCount > 0 {
            report.notes.append("\(report.figureImageCount) 张画出来的图表转成了图片。")
        }
        if !report.scannedPages.isEmpty {
            report.notes.append("第 \(pageList(report.scannedPages)) 页是扫描的，字是认出来的（可能有认错的地方），原来的扫描图放在后面一页。")
        }
        if !report.columnPages.isEmpty {
            report.notes.append("第 \(pageList(report.columnPages)) 页按原样分栏。")
        }
        return Output(data: DocxWriter.data(for: docx), report: report)
    }

    static func pageList(_ pages: [Int]) -> String {
        // 连着的页写成"3-5"。
        var parts: [String] = []
        var start: Int?
        var previous: Int?
        for page in pages.sorted() {
            if let p = previous, page == p + 1 { previous = page; continue }
            if let s = start, let p = previous { parts.append(s == p ? "\(s)" : "\(s)-\(p)") }
            start = page; previous = page
        }
        if let s = start, let p = previous { parts.append(s == p ? "\(s)" : "\(s)-\(p)") }
        return parts.joined(separator: "、")
    }

    /// 系统认字：中文、英文，一行一段，位置换成页面上的磅（左上角原点）。
    static func recognizeText(_ image: CGImage, _ pageSize: CGSize) -> [(text: String, rect: CGRect)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return [] }
        var lines: [(text: String, rect: CGRect)] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let box = observation.boundingBox
            let rect = CGRect(x: box.minX * pageSize.width, y: (1 - box.maxY) * pageSize.height,
                              width: box.width * pageSize.width, height: box.height * pageSize.height)
            lines.append((candidate.string, rect))
        }
        return lines
    }
}
