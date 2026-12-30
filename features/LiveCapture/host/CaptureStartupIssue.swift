import Foundation

/// A silent exit, a TCC timeout and a denial are three different conditions.
/// Never show event JSON or use an argument in an event to infer permission.
package enum CaptureStartupIssue: Equatable, Sendable, LocalizedError {
    case fullDiskAccess
    case other(String)

    package var errorDescription: String? {
        switch self {
        case .fullDiskAccess: return "ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED"
        case .other(let text): return text
        }
    }

    package init(diagnostic: String) {
        let lines = diagnostic.split(whereSeparator: \.isNewline).map(String.init)
        let prefix = "PEEKINSIDE_RECORDER_EXIT="
        let status = lines.last.flatMap { $0.hasPrefix(prefix) ? Int($0.dropFirst(prefix.count)) : nil }
        let message = lines.filter { !$0.hasPrefix(prefix) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = message.lowercased()
        if message.contains("{") {
            self = .other("PeekInside couldn’t read the events returned by eslogger.")
        } else if detail.contains("es_new_client_result_err_not_permitted")
                    || detail.contains("needs tcc full disk access")
                    || detail.contains("full disk access is required") {
            self = .fullDiskAccess
        } else if detail.contains("ktccservicesystempolicyallfiles") && detail.contains("timed out") {
            self = .other("macOS took too long to check Full Disk Access. Try starting capture again.")
        } else if message.isEmpty {
            let reason = status.map { " (exit code \($0))" } ?? ""
            self = .other("eslogger stopped before sending any events\(reason). No permission denial was reported.")
        } else {
            self = .other(String(message.prefix(1024)))
        }
    }
}
