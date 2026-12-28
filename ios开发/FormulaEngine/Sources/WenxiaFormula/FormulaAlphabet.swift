import Foundation

/// Unicode Mathematical Alphanumeric Symbols. Platform fonts supply the glyphs;
/// no third-party font file is bundled with the application.
func mathAlphabet(_ text: String, style: FormulaFontStyle) -> String {
    let upper: UInt32
    let lower: UInt32
    let exceptions: [UInt32: UInt32]
    switch style {
    case .blackboard:
        upper = 0x1D538; lower = 0x1D552
        exceptions = [0x43: 0x2102, 0x48: 0x210D, 0x4E: 0x2115, 0x50: 0x2119,
                      0x51: 0x211A, 0x52: 0x211D, 0x5A: 0x2124]
    case .calligraphic:
        upper = 0x1D49C; lower = 0x1D4B6
        exceptions = [0x42: 0x212C, 0x45: 0x2130, 0x46: 0x2131, 0x48: 0x210B,
                      0x49: 0x2110, 0x4C: 0x2112, 0x4D: 0x2133, 0x52: 0x211B,
                      0x65: 0x212F, 0x67: 0x210A, 0x6F: 0x2134]
    case .fraktur:
        upper = 0x1D504; lower = 0x1D51E
        exceptions = [0x43: 0x212D, 0x48: 0x210C, 0x49: 0x2111, 0x52: 0x211C, 0x5A: 0x2128]
    default: return text
    }
    return String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
        if let exception = exceptions[scalar.value] { return UnicodeScalar(exception)! }
        if (65...90).contains(scalar.value) { return UnicodeScalar(upper + scalar.value - 65)! }
        if (97...122).contains(scalar.value) { return UnicodeScalar(lower + scalar.value - 97)! }
        if style == .blackboard && (48...57).contains(scalar.value) {
            return UnicodeScalar(0x1D7D8 + scalar.value - 48)!
        }
        return scalar
    }))
}
