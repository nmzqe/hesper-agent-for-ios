// 文本附件的编码识别和解码（第 207 条第二轮从 ChatMessage.swift 原样搬来）。

import CryptoKit
import CoreFoundation
import Foundation
import NaturalLanguage
import PDFKit
import UniformTypeIdentifiers
import zlib

enum PendingAttachmentParsingState: Equatable, Sendable {
    case parsing
    /// 图片超了上限或格式不是各家都收的，正在压成 JPEG（第 79 条）。
    case compressing
    /// 开着 Agent 选的文件正在复制到暂存处（第 83 条，大文件要一会儿）。
    case copying
    case ready(TextFileEncoding?)
    case failed(String)

    var blocksSending: Bool {
        switch self {
        case .parsing, .compressing, .copying, .failed:
            return true
        case .ready:
            return false
        }
    }
}

struct DecodedTextAttachment: Equatable, Sendable {
    var encoding: TextFileEncoding
    var text: String
}

enum TextAttachmentDecodingResult: Equatable, Sendable {
    case decoded(DecodedTextAttachment)
    case failed
}

extension TextFileEncoding {
    var foundationEncoding: String.Encoding {
        switch self {
        case .utf8:
            return .utf8
        case .utf16LittleEndian:
            return .utf16LittleEndian
        case .utf16BigEndian:
            return .utf16BigEndian
        case .utf32LittleEndian:
            return .utf32LittleEndian
        case .utf32BigEndian:
            return .utf32BigEndian
        case .gb18030:
            return Self.foundationEncoding(.GB_18030_2000)
        case .gbk:
            return Self.foundationEncoding(.GBK_95)
        case .gb2312:
            // Apple 平台不再单独提供 GB2312 转换器；GBK 完整兼容其字节集。
            return Self.foundationEncoding(.GBK_95)
        case .big5:
            return Self.foundationEncoding(.big5)
        case .big5HKSCS:
            return Self.foundationEncoding(.big5_HKSCS_1999)
        case .shiftJIS:
            return Self.foundationEncoding(.shiftJIS)
        case .eucJP:
            return Self.foundationEncoding(.EUC_JP)
        case .iso2022JP:
            return Self.foundationEncoding(.ISO_2022_JP)
        case .eucKR:
            return Self.foundationEncoding(.EUC_KR)
        case .cp949:
            return Self.foundationEncoding(.dosKorean)
        case .windows1252:
            return .windowsCP1252
        case .iso8859_1:
            return .isoLatin1
        case .macRoman:
            return .macOSRoman
        case .windows1250:
            return .windowsCP1250
        case .iso8859_2:
            return .isoLatin2
        case .windows1257:
            return Self.foundationEncoding(.windowsBalticRim)
        case .windows1251:
            return .windowsCP1251
        case .iso8859_5:
            return Self.foundationEncoding(.isoLatinCyrillic)
        case .koi8R:
            return Self.foundationEncoding(.KOI8_R)
        case .windows1253:
            return .windowsCP1253
        case .iso8859_7:
            return Self.foundationEncoding(.isoLatinGreek)
        case .windows1254:
            return .windowsCP1254
        case .iso8859_9:
            return Self.foundationEncoding(.isoLatin5)
        case .windows1255:
            return Self.foundationEncoding(.windowsHebrew)
        case .iso8859_8:
            return Self.foundationEncoding(.isoLatinHebrew)
        case .windows1256:
            return Self.foundationEncoding(.windowsArabic)
        case .iso8859_6:
            return Self.foundationEncoding(.isoLatinArabic)
        case .windows1258:
            return Self.foundationEncoding(.windowsVietnamese)
        case .iso8859_11:
            return Self.foundationEncoding(.isoLatinThai)
        }
    }

    private static func foundationEncoding(_ encoding: CFStringEncodings) -> String.Encoding {
        let rawValue = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(encoding.rawValue)
        )
        return String.Encoding(rawValue: rawValue)
    }
}

enum TextAttachmentDecoder {
    /// 阈值 N：不超过 N 时用全文比较，超过 N 时从首、中、尾合计抽取 N。
    /// 本机低功耗基准后取 0.5 MiB，在识别余量、速度和内存之间折中。
    static let automaticEvaluationByteLimit = 512 * 1024

    static func decode(
        data: Data,
        settings: TextEncodingSettings
    ) -> TextAttachmentDecodingResult {
        guard !data.isEmpty else { return .failed }

        switch settings.mode {
        case .automatic:
            return decodeAutomatically(
                data: data,
                candidates: settings.automaticCandidateEncodings
            )
        case .manual:
            guard let text = decode(data: data, using: settings.manualEncoding),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failed
            }
            return .decoded(
                DecodedTextAttachment(
                    encoding: settings.manualEncoding,
                    text: text
                )
            )
        }
    }

    static func decode(data: Data, using encoding: TextFileEncoding) -> String? {
        guard var text = String(data: data, encoding: encoding.foundationEncoding) else {
            return nil
        }
        while text.unicodeScalars.first?.value == 0xFEFF {
            text.removeFirst()
        }
        return text
    }

    private struct EvaluationSegment {
        var data: Data
        var canTrimStart: Bool
        var canTrimEnd: Bool
    }

    private struct EvaluationPlan {
        var segments: [EvaluationSegment]
        var usesFullData: Bool
    }

    private struct CandidateAssessment {
        var encoding: TextFileEncoding
        var text: String
        var languageSample: String
        var score: Double
    }

    private static func decodeAutomatically(
        data: Data,
        candidates: [TextFileEncoding]
    ) -> TextAttachmentDecodingResult {
        if let bomEncoding = byteOrderMarkEncoding(in: data),
           candidates.contains(bomEncoding),
           let text = decode(data: data, using: bomEncoding),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .decoded(DecodedTextAttachment(encoding: bomEncoding, text: text))
        }

        let plan = evaluationPlan(for: data)
        if candidates.contains(.utf8),
           let sampledUTF8Segments = decodeSegments(plan: plan, using: .utf8),
           automaticTextQuality(sampledUTF8Segments) >= 0.72 {
            let sampledUTF8 = sampledUTF8Segments.joined(separator: "\n")
            if let fullUTF8 = plan.usesFullData
                ? sampledUTF8
                : decode(data: data, using: .utf8),
               !fullUTF8.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .decoded(DecodedTextAttachment(encoding: .utf8, text: fullUTF8))
            }
        }

        let remainingCandidates = candidates.filter { $0 != .utf8 }
        let suggestedEncoding = systemSuggestedEncoding(
            for: plan,
            candidates: remainingCandidates
        )

        var assessments: [CandidateAssessment] = []
        assessments.reserveCapacity(remainingCandidates.count)
        for encoding in remainingCandidates {
            // 无 BOM 的 UTF-16/UTF-32 很容易把任意偶数字节文件“强行”解成文字。
            // 只有字节排列本身有 Unicode 特征，或系统检测明确建议时才纳入候选。
            if encoding.isUnicode,
               nullPatternAffinity(of: data, for: encoding) == 0,
               encoding != suggestedEncoding {
                continue
            }

            guard let decodedSegments = decodeSegments(plan: plan, using: encoding) else {
                continue
            }
            let text = decodedSegments.joined(separator: "\n")
            guard
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }

            var score = automaticTextQuality(decodedSegments)
            score += nullPatternAffinity(of: data, for: encoding)
            score += multibyteStructureAffinity(of: data, for: encoding)
            if encoding == suggestedEncoding {
                // 系统检测只作轻量排序依据，最终仍与文字质量、语言和
                // 字节结构共同决定自动回退顺序。
                score += 0.08
            }
            assessments.append(
                CandidateAssessment(
                    encoding: encoding,
                    text: text,
                    languageSample: languageSample(from: decodedSegments),
                    score: score
                )
            )
        }

        var distinctAssessments = deduplicated(assessments)
        distinctAssessments.sort {
            if $0.score == $1.score {
                return encodingPreference($0.encoding) < encodingPreference($1.encoding)
            }
            return $0.score > $1.score
        }
        let languageAssessmentEncodings = Set(
            distinctAssessments.prefix(8).map(\.encoding)
        )
        for index in distinctAssessments.indices
            where languageAssessmentEncodings.contains(distinctAssessments[index].encoding) {
            distinctAssessments[index].score += languageAffinity(
                of: distinctAssessments[index].languageSample,
                for: distinctAssessments[index].encoding.category
            ) * 0.28
        }
        distinctAssessments.sort {
                if $0.score == $1.score {
                    return encodingPreference($0.encoding) < encodingPreference($1.encoding)
                }
                return $0.score > $1.score
        }

        guard distinctAssessments.first?.score ?? 0 >= 0.55 else {
            return .failed
        }

        // 自动模式不会因候选接近而停下来要求用户确认。按综合得分从高到低
        // 尝试全文解码；第一名若只在样本上成立，则自动回退到下一名。
        for assessment in distinctAssessments where assessment.score >= 0.55 {
            let fullText = plan.usesFullData
                ? assessment.text
                : decode(data: data, using: assessment.encoding)
            guard let fullText,
                  !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            return .decoded(
                DecodedTextAttachment(
                    encoding: assessment.encoding,
                    text: fullText
                )
            )
        }
        return .failed
    }

    private static func evaluationPlan(for data: Data) -> EvaluationPlan {
        let limit = automaticEvaluationByteLimit
        guard data.count > limit else {
            return EvaluationPlan(
                segments: [
                    EvaluationSegment(
                        data: data,
                        canTrimStart: false,
                        canTrimEnd: false
                    )
                ],
                usesFullData: true
            )
        }

        let firstCount = limit / 3
        let middleCount = limit / 3
        let lastCount = limit - firstCount - middleCount
        let middleStart = max(firstCount, (data.count - middleCount) / 2)
        let lastStart = data.count - lastCount

        return EvaluationPlan(
            segments: [
                EvaluationSegment(
                    data: data.subdata(in: 0..<firstCount),
                    canTrimStart: false,
                    canTrimEnd: true
                ),
                EvaluationSegment(
                    data: data.subdata(in: middleStart..<(middleStart + middleCount)),
                    canTrimStart: true,
                    canTrimEnd: true
                ),
                EvaluationSegment(
                    data: data.subdata(in: lastStart..<data.count),
                    canTrimStart: true,
                    canTrimEnd: false
                )
            ],
            usesFullData: false
        )
    }

    private static func decodeSegments(
        plan: EvaluationPlan,
        using encoding: TextFileEncoding
    ) -> [String]? {
        let segments = encoding == .iso2022JP && !plan.usesFullData
            ? Array(plan.segments.prefix(1))
            : plan.segments
        var decodedSegments: [String] = []
        decodedSegments.reserveCapacity(segments.count)
        for segment in segments {
            guard let text = decode(segment: segment, using: encoding) else {
                return nil
            }
            decodedSegments.append(text)
        }
        return decodedSegments
    }

    private static func decode(
        segment: EvaluationSegment,
        using encoding: TextFileEncoding
    ) -> String? {
        if let text = decode(data: segment.data, using: encoding) {
            return text
        }

        let maxStartTrim = segment.canTrimStart ? min(4, segment.data.count) : 0
        let maxEndTrim = segment.canTrimEnd ? min(4, segment.data.count) : 0
        guard maxStartTrim + maxEndTrim > 0 else { return nil }
        for totalTrim in 1...(maxStartTrim + maxEndTrim) {
            for startTrim in 0...min(totalTrim, maxStartTrim) {
                let endTrim = totalTrim - startTrim
                guard endTrim <= maxEndTrim,
                      startTrim + endTrim < segment.data.count else {
                    continue
                }
                let lower = segment.data.startIndex + startTrim
                let upper = segment.data.endIndex - endTrim
                if let text = decode(
                    data: Data(segment.data[lower..<upper]),
                    using: encoding
                ) {
                    return text
                }
            }
        }
        return nil
    }

    private static func byteOrderMarkEncoding(in data: Data) -> TextFileEncoding? {
        if data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            return .utf32BigEndian
        }
        if data.starts(with: [0xFF, 0xFE, 0x00, 0x00]) {
            return .utf32LittleEndian
        }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return .utf8
        }
        if data.starts(with: [0xFE, 0xFF]) {
            return .utf16BigEndian
        }
        if data.starts(with: [0xFF, 0xFE]) {
            return .utf16LittleEndian
        }
        return nil
    }

    private static func systemSuggestedEncoding(
        for plan: EvaluationPlan,
        candidates: [TextFileEncoding]
    ) -> TextFileEncoding? {
        var votes: [TextFileEncoding: (count: Int, firstIndex: Int)] = [:]
        for (index, segment) in plan.segments.enumerated() {
            guard let suggestion = systemSuggestedEncoding(
                for: segment.data,
                candidates: candidates
            ) else {
                continue
            }
            if let existing = votes[suggestion] {
                votes[suggestion] = (existing.count + 1, existing.firstIndex)
            } else {
                votes[suggestion] = (1, index)
            }
        }

        return votes.max { lhs, rhs in
            if lhs.value.count == rhs.value.count {
                return lhs.value.firstIndex > rhs.value.firstIndex
            }
            return lhs.value.count < rhs.value.count
        }?.key
    }

    private static func systemSuggestedEncoding(
        for data: Data,
        candidates: [TextFileEncoding]
    ) -> TextFileEncoding? {
        guard !data.isEmpty, !candidates.isEmpty else { return nil }
        let options: [StringEncodingDetectionOptionsKey: Any] = [
            .suggestedEncodingsKey: candidates.map {
                NSNumber(value: $0.foundationEncoding.rawValue)
            },
            .useOnlySuggestedEncodingsKey: true,
            .allowLossyKey: false
        ]

        var convertedString: NSString?
        var usedLossyConversion = ObjCBool(false)
        let rawEncoding = NSString.stringEncoding(
            for: data,
            encodingOptions: options,
            convertedString: &convertedString,
            usedLossyConversion: &usedLossyConversion
        )
        guard !usedLossyConversion.boolValue else { return nil }
        return candidates.first {
            $0.foundationEncoding.rawValue == rawEncoding
        }
    }

    private static func automaticTextQuality(_ segments: [String]) -> Double {
        var scalarCount = 0
        var controlCount = 0
        var nulCount = 0
        var replacementCount = 0
        var letterOrNumberCount = 0
        let perSegmentLimit = max(1, 80_000 / max(1, segments.count))

        for text in segments {
            for scalar in text.unicodeScalars.prefix(perSegmentLimit) {
                scalarCount += 1
                switch scalar.value {
                case 0:
                    nulCount += 1
                case 0xFFFD:
                    replacementCount += 1
                case 0x09, 0x0A, 0x0D:
                    break
                case 0x00...0x1F, 0x7F...0x9F:
                    controlCount += 1
                default:
                    break
                }
                switch scalar.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter,
                     .modifierLetter, .otherLetter, .decimalNumber,
                     .letterNumber, .otherNumber:
                    letterOrNumberCount += 1
                default:
                    break
                }
            }
        }

        guard scalarCount > 0 else { return 0 }
        let count = Double(scalarCount)
        var score = 1.0
        score -= Double(controlCount) / count * 12.0
        score -= Double(nulCount) / count * 24.0
        score -= Double(replacementCount) / count * 24.0
        if scalarCount >= 20, Double(letterOrNumberCount) / count < 0.08 {
            score -= 0.25
        }
        return max(0, min(1, score))
    }

    private static func languageSample(from segments: [String]) -> String {
        guard !segments.isEmpty else { return "" }
        let perSegmentLimit = max(1, 16_000 / segments.count)
        return segments
            .map { String($0.prefix(perSegmentLimit)) }
            .joined(separator: "\n")
    }

    private static func balancedByteSample(
        from data: Data,
        byteLimit: Int
    ) -> Data {
        guard byteLimit > 0, data.count > byteLimit else { return data }
        let firstCount = byteLimit / 3
        let middleCount = byteLimit / 3
        let lastCount = byteLimit - firstCount - middleCount
        let middleStart = max(firstCount, (data.count - middleCount) / 2)
        let lastStart = data.count - lastCount

        var sample = Data()
        sample.reserveCapacity(byteLimit + 2)
        sample.append(data.subdata(in: 0..<firstCount))
        sample.append(0x20)
        sample.append(data.subdata(in: middleStart..<(middleStart + middleCount)))
        sample.append(0x20)
        sample.append(data.subdata(in: lastStart..<data.count))
        return sample
    }

    private static func nullPatternAffinity(
        of data: Data,
        for encoding: TextFileEncoding
    ) -> Double {
        let bytes = data.prefix(4_096)
        guard bytes.count >= 8 else { return 0 }
        let array = Array(bytes)

        func zeroRatio(at positions: Set<Int>, modulo: Int) -> Double {
            var total = 0
            var zeroes = 0
            for (index, byte) in array.enumerated() where positions.contains(index % modulo) {
                total += 1
                if byte == 0 { zeroes += 1 }
            }
            return total == 0 ? 0 : Double(zeroes) / Double(total)
        }

        switch encoding {
        case .utf16LittleEndian:
            return zeroRatio(at: [1], modulo: 2) >= 0.45 ? 0.34 : 0
        case .utf16BigEndian:
            return zeroRatio(at: [0], modulo: 2) >= 0.45 ? 0.34 : 0
        case .utf32LittleEndian:
            return zeroRatio(at: [1, 2, 3], modulo: 4) >= 0.72 ? 0.42 : 0
        case .utf32BigEndian:
            return zeroRatio(at: [0, 1, 2], modulo: 4) >= 0.72 ? 0.42 : 0
        default:
            return 0
        }
    }

    private static func multibyteStructureAffinity(
        of data: Data,
        for encoding: TextFileEncoding
    ) -> Double {
        let bytes = Array(balancedByteSample(from: data, byteLimit: 65_536))
        guard !bytes.isEmpty else { return 0 }

        if encoding == .iso2022JP {
            for index in bytes.indices.dropLast(2)
                where bytes[index] == 0x1B
                    && (bytes[index + 1] == 0x24 || bytes[index + 1] == 0x28) {
                return 0.52
            }
            return 0
        }

        switch encoding {
        case .gb18030, .gbk, .gb2312, .big5, .big5HKSCS,
             .shiftJIS, .eucJP, .eucKR, .cp949:
            break
        default:
            return 0
        }

        let highByteCount = bytes.reduce(into: 0) { count, byte in
            if byte >= 0x80 { count += 1 }
        }
        guard highByteCount > 0 else { return 0 }

        var index = 0
        var recognizedHighBytes = 0
        var gb18030FourByteSequenceCount = 0

        func countHighBytes(in range: Range<Int>) -> Int {
            range.reduce(into: 0) { count, position in
                if bytes[position] >= 0x80 { count += 1 }
            }
        }

        while index < bytes.count {
            let byte = bytes[index]
            guard byte >= 0x80 else {
                index += 1
                continue
            }

            let consumed: Int
            switch encoding {
            case .gb18030:
                if index + 3 < bytes.count,
                   (0x81...0xFE).contains(byte),
                   (0x30...0x39).contains(bytes[index + 1]),
                   (0x81...0xFE).contains(bytes[index + 2]),
                   (0x30...0x39).contains(bytes[index + 3]) {
                    consumed = 4
                    gb18030FourByteSequenceCount += 1
                } else if index + 1 < bytes.count,
                          (0x81...0xFE).contains(byte),
                          ((0x40...0x7E).contains(bytes[index + 1])
                              || (0x80...0xFE).contains(bytes[index + 1])) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            case .gbk, .gb2312:
                if index + 1 < bytes.count,
                   (0x81...0xFE).contains(byte),
                   ((0x40...0x7E).contains(bytes[index + 1])
                       || (0x80...0xFE).contains(bytes[index + 1])) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            case .big5, .big5HKSCS:
                if index + 1 < bytes.count,
                   (0x81...0xFE).contains(byte),
                   ((0x40...0x7E).contains(bytes[index + 1])
                       || (0xA1...0xFE).contains(bytes[index + 1])) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            case .shiftJIS:
                if (0xA1...0xDF).contains(byte) {
                    consumed = 1
                    recognizedHighBytes += 1
                } else if index + 1 < bytes.count,
                          ((0x81...0x9F).contains(byte) || (0xE0...0xFC).contains(byte)),
                          ((0x40...0x7E).contains(bytes[index + 1])
                              || (0x80...0xFC).contains(bytes[index + 1])) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            case .eucJP:
                if index + 2 < bytes.count,
                   byte == 0x8F,
                   (0xA1...0xFE).contains(bytes[index + 1]),
                   (0xA1...0xFE).contains(bytes[index + 2]) {
                    consumed = 3
                } else if index + 1 < bytes.count,
                          byte == 0x8E,
                          (0xA1...0xDF).contains(bytes[index + 1]) {
                    consumed = 2
                } else if index + 1 < bytes.count,
                          (0xA1...0xFE).contains(byte),
                          (0xA1...0xFE).contains(bytes[index + 1]) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            case .eucKR:
                if index + 1 < bytes.count,
                   (0xA1...0xFE).contains(byte),
                   (0xA1...0xFE).contains(bytes[index + 1]) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            case .cp949:
                if index + 1 < bytes.count,
                   (0x81...0xFE).contains(byte),
                   ((0x41...0x5A).contains(bytes[index + 1])
                       || (0x61...0x7A).contains(bytes[index + 1])
                       || (0x81...0xFE).contains(bytes[index + 1])) {
                    consumed = 2
                } else {
                    consumed = 1
                }
            default:
                consumed = 1
            }

            if consumed > 1 {
                recognizedHighBytes += countHighBytes(in: index..<(index + consumed))
            }
            index += consumed
        }

        let coverage = Double(recognizedHighBytes) / Double(highByteCount)
        let density = Double(highByteCount) / Double(bytes.count)
        var affinity = 0.32 * coverage * min(1, density * 4)
        if encoding == .gb18030, gb18030FourByteSequenceCount > 0 {
            affinity += 0.38
        }
        return min(0.70, affinity)
    }

    private static func languageAffinity(
        of text: String,
        for category: TextFileEncodingCategory
    ) -> Double {
        guard category != .unicode else { return 0 }
        let sample = String(text.prefix(16_000))
        guard sample.unicodeScalars.contains(where: { $0.value > 0x7F }) else {
            return 0
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 6)
        let probabilities = Dictionary(
            uniqueKeysWithValues: hypotheses.map { ($0.key.rawValue, $0.value) }
        )

        let languageCodes: [String]
        switch category {
        case .unicode:
            languageCodes = []
        case .simplifiedChinese:
            languageCodes = ["zh-Hans", "zh"]
        case .traditionalChinese:
            languageCodes = ["zh-Hant", "zh"]
        case .japanese:
            languageCodes = ["ja"]
        case .korean:
            languageCodes = ["ko"]
        case .westernEuropean:
            languageCodes = ["en", "fr", "de", "es", "it", "pt", "nl", "sv", "da", "no"]
        case .centralEuropean:
            languageCodes = ["pl", "cs", "sk", "hu", "ro", "hr", "sl", "lt", "lv", "et"]
        case .cyrillic:
            languageCodes = ["ru", "uk", "bg", "sr", "mk"]
        case .greekAndTurkish:
            languageCodes = ["el", "tr"]
        case .middleEastern:
            languageCodes = ["ar", "he", "fa", "ur"]
        case .southeastAsian:
            languageCodes = ["th", "vi"]
        }
        return languageCodes.compactMap { probabilities[$0] }.max() ?? 0
    }

    private static func deduplicated(
        _ assessments: [CandidateAssessment]
    ) -> [CandidateAssessment] {
        var byTextDigest: [String: CandidateAssessment] = [:]
        for assessment in assessments {
            let digest = SHA256.hash(data: Data(assessment.text.utf8)).lowercaseHex
            guard let existing = byTextDigest[digest] else {
                byTextDigest[digest] = assessment
                continue
            }
            if assessment.score > existing.score
                || (assessment.score == existing.score
                    && encodingPreference(assessment.encoding) < encodingPreference(existing.encoding)) {
                byTextDigest[digest] = assessment
            }
        }
        return Array(byTextDigest.values)
    }

    private static func encodingPreference(_ encoding: TextFileEncoding) -> Int {
        TextFileEncoding.allCases.firstIndex(of: encoding) ?? Int.max
    }

}
