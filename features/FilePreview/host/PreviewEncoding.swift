import Foundation

enum PreviewEncoding: Sendable {
    case utf8, utf16LE, utf16BE, utf32LE, utf32BE, windows1252, binary

    var name: String {
        switch self {
        case .utf8: "UTF-8"
        case .utf16LE: "UTF-16 LE"
        case .utf16BE: "UTF-16 BE"
        case .utf32LE: "UTF-32 LE"
        case .utf32BE: "UTF-32 BE"
        case .windows1252: "Windows-1252"
        case .binary: "Binary · Hex"
        }
    }

    var encoding: String.Encoding {
        switch self {
        case .utf8, .binary: .utf8
        case .utf16LE: .utf16LittleEndian
        case .utf16BE: .utf16BigEndian
        case .utf32LE: .utf32LittleEndian
        case .utf32BE: .utf32BigEndian
        case .windows1252: .windowsCP1252
        }
    }

    static func detect(_ data: Data) -> (PreviewEncoding, Int) {
        if data.starts(with: [0xff, 0xfe, 0, 0]) { return (.utf32LE, 4) }
        if data.starts(with: [0, 0, 0xfe, 0xff]) { return (.utf32BE, 4) }
        if data.starts(with: [0xff, 0xfe]) { return (.utf16LE, 2) }
        if data.starts(with: [0xfe, 0xff]) { return (.utf16BE, 2) }
        if data.starts(with: [0xef, 0xbb, 0xbf]) { return (.utf8, 3) }
        if signatures.contains(where: { data.starts(with: $0) }) { return (.binary, 0) }
        return (wideEncoding(in: data) ?? .utf8, 0)
    }

    // Some binary formats have a printable header, or look like Western
    // single-byte text. These are signatures of file contents, never names.
    private static let signatures: [[UInt8]] = [
        Array("SQLite format 3\0".utf8), Array("bplist00".utf8),
        Array("GIF87a".utf8), Array("GIF89a".utf8),
        [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], [0xff, 0xd8, 0xff],
        [0x50, 0x4b, 0x03, 0x04], [0x1f, 0x8b, 0x08], [0x7f, 0x45, 0x4c, 0x46],
        [0xcf, 0xfa, 0xed, 0xfe], [0xce, 0xfa, 0xed, 0xfe], [0xfe, 0xed, 0xfa, 0xcf],
        [0xfe, 0xed, 0xfa, 0xce], [0xca, 0xfe, 0xba, 0xbe], [0xca, 0xfe, 0xba, 0xbf]
    ]

    // In UTF-16/32 logs without a BOM, the zero bytes of ASCII characters
    // fall in consistent positions within each code unit. Require an actual
    // direction to the pattern so padding or a run of zeros won't match.
    private static func wideEncoding(in data: Data) -> PreviewEncoding? {
        let sample = data.prefix(8192)
        guard sample.count >= 4, sample.contains(0) else { return nil }
        let words = sample.count / 4
        var zeros = [0, 0, 0, 0]
        for (index, byte) in sample.prefix(words * 4).enumerated() where byte == 0 { zeros[index % 4] += 1 }
        if words >= 2 {
            if zeros[3] == words && zeros[2] * 2 >= words && zeros[0] * 2 < words {
                return .utf32LE
            }
            if zeros[0] == words && zeros[1] * 2 >= words && zeros[3] * 2 < words {
                return .utf32BE
            }
        }
        let even = zeros[0] + zeros[2], odd = zeros[1] + zeros[3]
        let needed = max(2, sample.count / 12)
        if odd >= needed, odd > even * 4 { return .utf16LE }
        if even >= needed, even > odd * 4 { return .utf16BE }
        return nil
    }

    // Decide from the balance of readable content and control bytes. A log
    // can contain a record separator, a bell, or a stray NUL between lines.
    static func looksReadable(_ text: String) throws -> Bool {
        let count = text.utf8.count
        let allowance = count >= 6 ? 1 : 0
        let nullLimit = max(allowance, count / 100)
        let controlLimit = max(allowance, count / 20)
        var controls = 0, nulls = 0
        for (index, byte) in text.utf8.enumerated() {
            if index & 0xffff == 0 { try Task.checkCancellation() }
            switch byte {
            case 0:
                nulls += 1
                if nulls > nullLimit { return false }
            case 1...8, 14...26, 28...31, 127:
                controls += 1
                if controls > controlLimit { return false }
            default: break
            }
        }
        return true
    }

    // A single malformed sequence mustn't force a whole log into hex. Prefer
    // keeping existing UTF-8 characters intact. Only use a single-byte fallback
    // when there's substantial evidence of text, since it decodes arbitrary bytes.
    static func recover(_ bytes: Data, preserveUTF8: Bool) throws -> (String, PreviewEncoding)? {
        let repaired = String(decoding: bytes, as: UTF8.self)
        var damaged = 0, unicode = 0
        for (index, scalar) in repaired.unicodeScalars.enumerated() {
            if index & 0xffff == 0 { try Task.checkCancellation() }
            if scalar.value == 0xfffd { damaged += 1 }
            else if !scalar.isASCII { unicode += 1 }
        }
        if !preserveUTF8, unicode == 0, damaged * 3 <= bytes.count,
           let western = String(data: bytes, encoding: .windowsCP1252) {
            return (western, .windows1252)
        }
        let allowance = bytes.count >= 6 ? 1 : 0
        guard damaged <= max(allowance, bytes.count / 10) else { return nil }
        return (repaired, .utf8)
    }
}
