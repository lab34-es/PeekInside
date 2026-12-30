import Foundation

package struct TrafficOptions: Sendable {
    package var bodyOwner: UUID?
    package var excludedHosts = ""
    package init() {}
}

package struct TrafficCertificate: Sendable {
    package let file: URL
    package let fingerprint: String
    package let expiration: String
    package let trusted: Bool

    package init(file: URL, fingerprint: String, expiration: String, trusted: Bool) {
        self.file = file
        self.fingerprint = fingerprint
        self.expiration = expiration
        self.trusted = trusted
    }
}

package enum CertificateAction: Sendable {
    case refresh, generate, importPEM(URL), remove
}

package struct TrafficMessage: Codable, Sendable {
    package let headers: [String]
    package let size: Int?
    package let body: Data?
    package let truncated: Bool
    package let decodedBody: Data?
    package let decodedTruncated: Bool?
    package let decodeFailed: Bool?
}

package struct TrafficEvent: Codable, Sendable {
    package let time: Double
    package let duration: Double
    package let method: String
    package let url: String
    package let status: Int?
    package let error: String?
    package let version: String
    package let tls: String?
    package let request: TrafficMessage?
    package let response: TrafficMessage?
}

package struct TrafficTransaction: Identifiable, Codable, Sendable {
    package let id: UUID
    package let owner: UUID
    package let name: String
    package let pid: Int
    package let event: TrafficEvent

    package init(process: ProcessRow, event: TrafficEvent) {
        id = UUID()
        owner = process.id
        name = process.name
        pid = process.pid
        self.event = event
    }
}

package struct TrafficState: Sendable {
    package var executable: URL?
    package var certificate: TrafficCertificate?
    package var configuring = false
    package var issue: String?
    package var options = TrafficOptions()
    package var active = false
    package var ready = false
    package var monitored: Set<UUID> = []
    package var skipped = 0
    package var transactions: [TrafficTransaction] = []
    package init() {}
}
