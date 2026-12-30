import Darwin
import Foundation

enum PDFSnapshot {
    // Check the header only at the beginning of the file. Logs may quote
    // PDF signatures in the middle of a line or in an HTTP response.
    static func hasHeader(_ bytes: Data) -> Bool {
        let start = bytes.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
        let prefix = bytes.dropFirst(start).prefix(1024)
            .drop(while: { $0 == 9 || $0 == 10 || $0 == 13 || $0 == 32 })
        guard prefix.starts(with: "%PDF-".utf8) else { return false }
        let version = prefix.dropFirst(5)
        guard version.count >= 3 else { return false }
        let i = version.startIndex
        return (48...57).contains(version[i]) && version[i + 1] == 46 &&
            (48...57).contains(version[i + 2]) &&
            (version.count == 3 || version[i + 3] <= 32)
    }

    // For documents bigger than the normal read buffer, map a private,
    // anonymous copy. Mapping the live file would let a later truncation
    // crash PDFKit as it lazily reads a page. Never reopen the source path.
    static func complete(_ prefix: Data, from descriptor: Int32, size: Int64) throws -> Data? {
        guard size > prefix.count else { return prefix }
        guard let temporary = tmpfile() else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { fclose(temporary) }
        let output = FileHandle(fileDescriptor: fileno(temporary), closeOnDealloc: false)
        let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        try output.write(contentsOf: prefix)
        try input.seek(toOffset: UInt64(prefix.count))
        var offset = Int64(prefix.count)
        while offset < size {
            try Task.checkCancellation()
            let count = Int(min(512 * 1024, size - offset))
            guard let chunk = try input.read(upToCount: count), !chunk.isEmpty else { return nil }
            try output.write(contentsOf: chunk)
            offset += Int64(chunk.count)
        }
        let address = mmap(nil, Int(size), PROT_READ, MAP_PRIVATE, output.fileDescriptor, 0)
        guard let address, address != MAP_FAILED else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return Data(bytesNoCopy: address, count: Int(size), deallocator: .unmap)
    }
}
