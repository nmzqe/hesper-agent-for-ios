import Foundation

enum TextEncodingParsingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic:
            return "自动识别"
        case .manual:
            return "指定编码"
        }
    }
}

enum TextEncodingAutomaticScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case common
    case wide
    case broad
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .common:
            return "标准"
        case .wide:
            return "广泛"
        case .broad:
            return "全部"
        case .custom:
            return "自定义"
        }
    }
}

enum TextFileEncodingCategory: String, CaseIterable, Identifiable, Sendable {
    case unicode
    case simplifiedChinese
    case traditionalChinese
    case japanese
    case korean
    case westernEuropean
    case centralEuropean
    case cyrillic
    case greekAndTurkish
    case middleEastern
    case southeastAsian

    var id: String { rawValue }

    var title: String {
        switch self {
        case .unicode:
            return "Unicode"
        case .simplifiedChinese:
            return "简体中文"
        case .traditionalChinese:
            return "繁体中文"
        case .japanese:
            return "日文"
        case .korean:
            return "韩文"
        case .westernEuropean:
            return "西欧"
        case .centralEuropean:
            return "中欧与波罗的海"
        case .cyrillic:
            return "西里尔"
        case .greekAndTurkish:
            return "希腊文与土耳其文"
        case .middleEastern:
            return "阿拉伯文与希伯来文"
        case .southeastAsian:
            return "泰文与越南文"
        }
    }

    var encodings: [TextFileEncoding] {
        TextFileEncoding.allCases.filter { $0.category == self }
    }
}

enum TextFileEncoding: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case utf8
    case utf16LittleEndian
    case utf16BigEndian
    case utf32LittleEndian
    case utf32BigEndian
    case gb18030
    case gbk
    case gb2312
    case big5
    case big5HKSCS
    case shiftJIS
    case eucJP
    case iso2022JP
    case eucKR
    case cp949
    case windows1252
    case iso8859_1
    case macRoman
    case windows1250
    case iso8859_2
    case windows1257
    case windows1251
    case iso8859_5
    case koi8R
    case windows1253
    case iso8859_7
    case windows1254
    case iso8859_9
    case windows1255
    case iso8859_8
    case windows1256
    case iso8859_6
    case windows1258
    case iso8859_11

    var id: String { rawValue }

    var title: String {
        switch self {
        case .utf8:
            return "UTF-8"
        case .utf16LittleEndian:
            return "UTF-16 LE"
        case .utf16BigEndian:
            return "UTF-16 BE"
        case .utf32LittleEndian:
            return "UTF-32 LE"
        case .utf32BigEndian:
            return "UTF-32 BE"
        case .gb18030:
            return "GB18030"
        case .gbk:
            return "GBK"
        case .gb2312:
            return "GB2312"
        case .big5:
            return "Big5"
        case .big5HKSCS:
            return "Big5-HKSCS"
        case .shiftJIS:
            return "Shift-JIS"
        case .eucJP:
            return "EUC-JP"
        case .iso2022JP:
            return "ISO-2022-JP"
        case .eucKR:
            return "EUC-KR"
        case .cp949:
            return "CP949"
        case .windows1252:
            return "Windows-1252"
        case .iso8859_1:
            return "ISO-8859-1"
        case .macRoman:
            return "MacRoman"
        case .windows1250:
            return "Windows-1250"
        case .iso8859_2:
            return "ISO-8859-2"
        case .windows1257:
            return "Windows-1257"
        case .windows1251:
            return "Windows-1251"
        case .iso8859_5:
            return "ISO-8859-5"
        case .koi8R:
            return "KOI8-R"
        case .windows1253:
            return "Windows-1253"
        case .iso8859_7:
            return "ISO-8859-7"
        case .windows1254:
            return "Windows-1254"
        case .iso8859_9:
            return "ISO-8859-9"
        case .windows1255:
            return "Windows-1255"
        case .iso8859_8:
            return "ISO-8859-8"
        case .windows1256:
            return "Windows-1256"
        case .iso8859_6:
            return "ISO-8859-6"
        case .windows1258:
            return "Windows-1258"
        case .iso8859_11:
            return "ISO-8859-11"
        }
    }

    var category: TextFileEncodingCategory {
        switch self {
        case .utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian:
            return .unicode
        case .gb18030, .gbk, .gb2312:
            return .simplifiedChinese
        case .big5, .big5HKSCS:
            return .traditionalChinese
        case .shiftJIS, .eucJP, .iso2022JP:
            return .japanese
        case .eucKR, .cp949:
            return .korean
        case .windows1252, .iso8859_1, .macRoman:
            return .westernEuropean
        case .windows1250, .iso8859_2, .windows1257:
            return .centralEuropean
        case .windows1251, .iso8859_5, .koi8R:
            return .cyrillic
        case .windows1253, .iso8859_7, .windows1254, .iso8859_9:
            return .greekAndTurkish
        case .windows1255, .iso8859_8, .windows1256, .iso8859_6:
            return .middleEastern
        case .windows1258, .iso8859_11:
            return .southeastAsian
        }
    }

    var isUnicode: Bool {
        category == .unicode
    }

    static let unicodeEncodings = Set(allCases.filter(\.isUnicode))
    static let legacyEncodings = Set(allCases.filter { !$0.isUnicode })
    static let commonLegacyEncodings = Set(
        allCases.filter {
            switch $0.category {
            case .simplifiedChinese, .traditionalChinese, .japanese, .korean, .westernEuropean:
                return true
            default:
                return false
            }
        }
    )
    static let wideLegacyEncodings = commonLegacyEncodings.union(
        [
            .windows1250,
            .windows1257,
            .windows1251,
            .windows1253,
            .windows1254,
            .windows1255,
            .windows1256,
            .windows1258,
            .iso8859_11
        ]
    )
}

struct TextEncodingSettings: Codable, Equatable, Sendable {
    var mode: TextEncodingParsingMode
    var automaticScope: TextEncodingAutomaticScope
    var customLegacyEncodings: Set<TextFileEncoding>
    var manualEncoding: TextFileEncoding

    init(
        mode: TextEncodingParsingMode = .automatic,
        automaticScope: TextEncodingAutomaticScope = .broad,
        customLegacyEncodings: Set<TextFileEncoding> = TextFileEncoding.legacyEncodings,
        manualEncoding: TextFileEncoding = .utf8
    ) {
        self.mode = mode
        self.automaticScope = automaticScope
        self.customLegacyEncodings = customLegacyEncodings.filter { !$0.isUnicode }
        self.manualEncoding = manualEncoding
    }

    var automaticCandidateEncodings: [TextFileEncoding] {
        let legacy: Set<TextFileEncoding>
        switch automaticScope {
        case .common:
            legacy = TextFileEncoding.commonLegacyEncodings
        case .wide:
            legacy = TextFileEncoding.wideLegacyEncodings
        case .broad:
            legacy = TextFileEncoding.legacyEncodings
        case .custom:
            legacy = customLegacyEncodings
        }
        return TextFileEncoding.allCases.filter {
            $0.isUnicode || legacy.contains($0)
        }
    }

    static let defaults = TextEncodingSettings()
}
