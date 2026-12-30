import Foundation
import Contracts

struct PagePosition: Sendable {
    var offset: Int64 = 0
    var line = 1
    var encoding: PreviewEncoding?
}

struct PreviewDecoder {
    static let hexPageSize = 16 * 1024
    let page: PreviewPage
    let next: PagePosition?

    static func decode(_ input: Data, from start: PagePosition, size: Int64,
                       mode: PreviewMode = .automatic) throws -> PreviewDecoder {
        let data = input.startIndex == 0 ? input : Data(input)
        if mode == .hex { return hex(data, from: start, size: size) }
        let (detected, bom) = start.encoding.map { ($0, 0) } ?? PreviewEncoding.detect(data)
        if detected == .binary, mode == .automatic { return hex(data, from: start, size: size) }
        var format = detected == .binary ? PreviewEncoding.utf8 : detected
        let more = start.offset + Int64(data.count) < size
        var count = data.count
        var text: String?
        let byteOriented = format == .utf8 || format == .windows1252
        if byteOriented {
            // Choose the boundary in the original bytes. Re-encoding a repaired
            // string would shift later pages when a replacement is longer.
            if more { count = byteBoundary(data, encoding: format) }
            let bytes = data[bom..<count]
            text = String(data: bytes, encoding: format.encoding)
            if text == nil, let recovered = try PreviewEncoding.recover(bytes, preserveUTF8: bom != 0 || start.encoding == .utf8) {
                (text, format) = recovered
            }
        } else {
            // Foundation can silently ignore part of a code unit. Align the
            // byte offset first, then keep any split surrogate pair together.
            let width = format == .utf16LE || format == .utf16BE ? 2 : 4
            count -= (count - bom) % width
            text = String(data: data[bom..<count], encoding: format.encoding)
            if text == nil, width == 2, count >= bom + 2 {
                count -= 2
                text = String(data: data[bom..<count], encoding: format.encoding)
            }
            if !more, count < data.count {
                // A live log may still be writing its final character.
                text?.append("\u{fffd}")
                count = data.count
            } else if more, count == 0 {
                text = nil
            }
        }
        try Task.checkCancellation()
        if mode == .text && text == nil {
            format = .utf8
            count = more ? byteBoundary(data, encoding: format) : data.count
            text = String(decoding: data[bom..<count], as: UTF8.self)
        }
        guard var value = text else { return hex(data, from: start, size: size) }
        if mode == .automatic, try !PreviewEncoding.looksReadable(value) {
            return hex(data, from: start, size: size)
        }
        if more && !byteOriented && format != .utf8 {
            // Prefer a complete line when possible, but keep progressing even
            // through a single multi-megabyte line.
            let string = value as NSString
            let region = NSRange(location: string.length / 2, length: string.length - string.length / 2)
            let newline = string.rangeOfCharacter(from: .newlines, options: .backwards, range: region)
            if newline.location != NSNotFound {
                var boundary = NSMaxRange(newline)
                if boundary == string.length && string.character(at: boundary - 1) == 13 { boundary -= 1 }
                if boundary > 0 && boundary < string.length {
                    count -= string.substring(from: boundary).lengthOfBytes(using: format.encoding)
                    value = string.substring(to: boundary)
                }
            }
        }
        if value.utf8.contains(0) { value = value.replacingOccurrences(of: "\0", with: "␀") }
        let lines = try lineStarts(in: value)
        let end = start.offset + Int64(count)
        let page = PreviewPage(text: value, encoding: format.name, lineStarts: lines, firstLine: start.line,
                               bytes: start.offset..<end, binary: false)
        let next = PagePosition(offset: end, line: start.line + lines.count - 1, encoding: format)
        return PreviewDecoder(page: page, next: end < size ? next : nil)
    }

    private static func byteBoundary(_ data: Data, encoding: PreviewEncoding) -> Int {
        let count = data.count
        if count > 1, data.last == 13 { return count - 1 }
        if let newline = data[(count / 2)...].lastIndex(where: { $0 == 10 || $0 == 13 }) {
            return newline + 1
        }
        guard encoding == .utf8, count > 1 else { return count }
        // Keep a partial UTF-8 scalar together with its continuation bytes.
        var i = count - 1
        while i > max(0, count - 4), data[i] & 0xc0 == 0x80 { i -= 1 }
        let width: Int
        switch data[i] {
        case 0xc2...0xdf: width = 2
        case 0xe0...0xef: width = 3
        case 0xf0...0xf4: width = 4
        default: return count
        }
        return i > 0 && i + width > count ? i : count
    }

    // Treat CRLF as one line break and keep the editor's empty final line.
    static func lineStarts(in text: String) throws -> [Int] {
        var lines = [0]
        var previousCR = false
        for (index, unit) in text.utf16.enumerated() {
            if index & 0x7fff == 0 { try Task.checkCancellation() }
            if unit == 10 && previousCR { lines[lines.count - 1] = index + 1 }
            else if unit == 10 || unit == 13 || unit == 0x2028 || unit == 0x2029 || unit == 0x85 {
                lines.append(index + 1)
            }
            previousCR = unit == 13
        }
        return lines
    }

    // A compact read-only hex and ASCII representation for non-text files.
    private static func hex(_ data: Data, from start: PagePosition, size: Int64) -> PreviewDecoder {
        let digits = Array("0123456789ABCDEF".utf8)
        let count = min(data.count, hexPageSize)
        var lines: [Int] = []
        var buffer: [UInt8] = []
        buffer.reserveCapacity(count * 5)
        for base in stride(from: 0, to: count, by: 8) {
            if base > 0 { buffer.append(10) }
            lines.append(buffer.count)
            for i in base..<(base + 8) {
                if i < count {
                    let byte = Int(data[i])
                    buffer.append(digits[byte >> 4])
                    buffer.append(digits[byte & 15])
                } else { buffer.append(contentsOf: [32, 32]) }
                buffer.append(32)
            }
            buffer.append(32)
            for byte in data[base..<min(count, base + 8)] {
                buffer.append((32...126).contains(byte) ? byte : 46)
            }
        }
        if lines.isEmpty { lines.append(0) }
        let end = start.offset + Int64(count)
        let page = PreviewPage(text: String(decoding: buffer, as: UTF8.self), encoding: PreviewEncoding.binary.name,
                               lineStarts: lines, firstLine: start.line, bytes: start.offset..<end, binary: true)
        let next = PagePosition(offset: end, line: start.line + lines.count, encoding: .binary)
        return PreviewDecoder(page: page, next: end < size ? next : nil)
    }
}
