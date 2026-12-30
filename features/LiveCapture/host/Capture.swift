import Foundation
import Darwin
import Security
import Contracts
import LiveCaptureNative

package final class Capture {
    private let scope: CaptureScope
    private var stream: FileHandle?
    private var prefix = Data()
    private var readingEvents = false
    package private(set) var diagnostic = ""

    package init(_ scope: CaptureScope) {
        self.scope = scope
    }

    // Exercise the same stream reader with a local, unprivileged test process.
    init(stream: FileHandle) {
        self.scope = .standard
        self.stream = stream
    }

    static func scopeID(_ scope: CaptureScope) -> Int32 {
        switch scope {
        case .processes: return 0
        case .standard: return 1
        case .expanded: return 2
        }
    }

    static var supervisor: String { String(cString: PeekInsideRecorderSupervisor()) }

    static func events(_ scope: CaptureScope) -> [String] {
        var names: [String] = []
        while let event = PeekInsideRecorderEvent(scopeID(scope), Int32(names.count)) {
            names.append(String(cString: event))
        }
        return names
    }

    package func connect() async throws {
        try Task.checkCancellation()
        var fd: Int32 = -1
        let status = PeekInsideStartRecorder(Self.scopeID(scope), &fd)
        if status == errAuthorizationCanceled { throw CancellationError() }
        guard status == errAuthorizationSuccess, fd >= 0 else {
            let description = SecCopyErrorMessageString(status, nil) as String?
            throw CaptureStartupIssue.other("macOS couldn’t start eslogger (\(status)). " + (description ?? ""))
        }
        stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try Task.checkCancellation()
    }

    // The launcher sends startup diagnostics before the first JSON object.
    // Once JSON begins, never copy a record into an error or permission prompt.
    package func read() throws -> Data? {
        guard let fd = stream?.fileDescriptor else { throw POSIXError(.ENOTCONN) }
        var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&poller, 1, 150)
        if ready < 0 && errno != EINTR { throw POSIXError(.EIO) }
        if ready <= 0 { return Data() }

        var bytes = Data(count: 128 * 1024)
        let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if count < 0 && (errno == EINTR || errno == EAGAIN) { return Data() }
        guard count >= 0 else { throw POSIXError(.EIO) }
        if count == 0 {
            if !readingEvents && !prefix.isEmpty { recordDiagnostic(prefix) }
            return nil
        }
        bytes.count = count
        if readingEvents { return bytes }

        var start = bytes.startIndex
        while start < bytes.endIndex {
            if prefix.isEmpty && bytes[start] == 123 {
                readingEvents = true
                diagnostic = ""
                return bytes[start...]
            }
            let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
            if end - start + prefix.count > 8192 {
                throw CaptureStartupIssue.other("eslogger returned an unrecognized event format.")
            }
            prefix.append(bytes[start..<end])
            if end < bytes.endIndex {
                recordDiagnostic(prefix)
                prefix.removeAll(keepingCapacity: true)
            }
            start = end + 1
        }
        return Data()
    }

    private func recordDiagnostic(_ line: Data) {
        let message = String(decoding: line, as: UTF8.self)
        if !message.isEmpty && !message.contains("{") {
            diagnostic = String((diagnostic + message + "\n").suffix(8192))
        }
    }

    deinit {
        if let stream {
            shutdown(stream.fileDescriptor, SHUT_RDWR)
            try? stream.close()
        }
    }
}
