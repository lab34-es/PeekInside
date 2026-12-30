import Foundation
import Darwin
import Contracts

// Approval belongs to one version of the selected file. Replacing the file,
// editing it, or selecting the same path again requires a fresh decision.
private struct FileVersion: Sendable, Equatable {
    let device: dev_t
    let inode: ino_t
    let size: Int64
    let modified: Int
    let modifiedNanos: Int
    let changed: Int
    let changedNanos: Int

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        modified = info.st_mtimespec.tv_sec
        modifiedNanos = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changedNanos = info.st_ctimespec.tv_nsec
    }
}

package struct FilePreviewRequest: Sendable {
    package let path: String
    package private(set) var mode: PreviewMode = .automatic
    fileprivate var version: FileVersion?
    fileprivate var position = PagePosition()

    package init(path: String) {
        self.path = path
    }

    // Text and hex use different page sizes. Keep any existing approval
    // bound to this exact file version and restart at byte zero.
    package func displaying(_ mode: PreviewMode) -> Self {
        var request = self
        request.mode = mode
        request.position = PagePosition()
        return request
    }
}

package struct FilePreviewResult: Sendable {
    package let preview: FilePreview
    // A follow-up request is either explicit approval or the next page.
    package let continuation: FilePreviewRequest?
}

package enum FilePreviewReader {
    static let automaticLimit: Int64 = 5_000_000
    static let pageSize = 8 * 1024 * 1024
    // Forced text can expand every byte of a binary file into a replacement
    // character, often without a single line break for the editor to use.
    static let forcedTextPageSize = 256 * 1024

    // A nil result means there is no file inspector for this action (e.g. a
    // directory, FIFO, device or socket). A missing path has its own view.
    package static func read(_ request: FilePreviewRequest) throws -> FilePreviewResult? {
        let path = request.path
        guard path.hasPrefix("/"), !path.hasSuffix("/"), !path.utf8.contains(0),
              path != "/dev", !path.hasPrefix("/dev/") else { return nil }

        func result(_ state: FilePreview.State, size: Int64? = nil,
                    continuation: FilePreviewRequest? = nil) -> FilePreviewResult {
            FilePreviewResult(preview: FilePreview(path: path, size: size, state: state), continuation: continuation)
        }
        func failure(_ code: Int32) -> FilePreviewResult {
            switch code {
            case ENOENT, ENOTDIR: return result(.missing)
            case EACCES, EPERM: return result(.denied)
            default: return result(.failed(NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription))
            }
        }
        func needsApproval(_ version: FileVersion) -> FilePreviewResult {
            var approved = request.displaying(request.mode)
            approved.version = version
            return result(.approval, size: version.size, continuation: approved)
        }
        func changed(_ version: FileVersion) -> FilePreviewResult {
            if version.size > automaticLimit { return needsApproval(version) }
            return result(.failed("The file changed while it was being read. Refresh to see the current version."))
        }

        try Task.checkCancellation()
        var info = stat()
        guard stat(path, &info) == 0 else { return failure(errno) }
        guard info.st_mode & S_IFMT == S_IFREG else { return nil }
        let version = FileVersion(info)
        if version.size > automaticLimit && request.version != version {
            return needsApproval(version)
        }
        if let prior = request.version, prior != version { return changed(version) }

        // Recheck the descriptor before reading any bytes. O_NONBLOCK also
        // prevents a FIFO substituted between stat and open from hanging us.
        try Task.checkCancellation()
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY)
        guard fd >= 0 else { return failure(errno) }
        defer { close(fd) }
        guard fstat(fd, &info) == 0 else { return failure(errno) }
        guard info.st_mode & S_IFMT == S_IFREG else { return nil }
        guard FileVersion(info) == version else { return changed(FileVersion(info)) }

        let position = request.position
        let capacity = switch request.mode {
        case .automatic: position.encoding == .binary ? PreviewDecoder.hexPageSize : pageSize
        case .text: forcedTextPageSize
        case .hex: PreviewDecoder.hexPageSize
        }
        let count = Int(min(Int64(capacity), version.size - position.offset))
        guard count >= 0 else { return changed(version) }
        var data = Data(count: count)
        var filled = 0
        while filled < count {
            try Task.checkCancellation()
            let length = min(count - filled, 128 * 1024)
            let n = data.withUnsafeMutableBytes { raw in
                pread(fd, raw.baseAddress!.advanced(by: filled), length, position.offset + Int64(filled))
            }
            if n < 0 && errno == EINTR { continue }
            if n < 0 { return failure(errno) }
            if n == 0 { break }
            filled += n
        }
        guard fstat(fd, &info) == 0 else { return failure(errno) }
        guard FileVersion(info) == version, filled == count else { return changed(FileVersion(info)) }
        try Task.checkCancellation()
        if request.mode == .automatic, position.offset == 0, PDFSnapshot.hasHeader(data) {
            guard let document = try PDFSnapshot.complete(data, from: fd, size: version.size) else {
                return changed(version)
            }
            guard fstat(fd, &info) == 0 else { return failure(errno) }
            guard FileVersion(info) == version else { return changed(FileVersion(info)) }
            try Task.checkCancellation()
            return result(.pdf(PreviewPDF(data: document)), size: version.size)
        }
        let decoded = try PreviewDecoder.decode(data, from: position, size: version.size, mode: request.mode)
        var next: FilePreviewRequest?
        if let position = decoded.next {
            var page = request
            page.position = position
            page.version = version
            next = page
        }
        return result(.ready(decoded.page), size: version.size, continuation: next)
    }
}
