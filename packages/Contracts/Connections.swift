import Foundation

package enum Transport: String, Codable, Sendable, CaseIterable {
    case tcp = "TCP", udp = "UDP"
}

package enum TrafficDirection: String, Codable, Sendable {
    case inbound = "Inbound", outbound = "Outbound", unknown = "Unknown"
    case likelyInbound = "Likely in", likelyOutbound = "Likely out"

    package var inferred: Bool { self == .likelyInbound || self == .likelyOutbound }
    package var incoming: Bool { self == .inbound || self == .likelyInbound }
    package var outgoing: Bool { self == .outbound || self == .likelyOutbound }
}

package enum ConnectionState: String, Codable, Sendable {
    case active = "Active", connecting = "Connecting", listening = "Listening", bound = "Bound"
    case closing = "Closing", closed = "Closed", unconfirmed = "Last seen"

    package var isPort: Bool { self == .listening || self == .bound }
    package var isActive: Bool { self == .active || self == .connecting || self == .closing }
}

package struct NetworkEndpoint: Codable, Hashable, Sendable {
    package let host: String
    package let port: UInt16

    package init(_ host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    package var display: String {
        let address = host.contains(":") ? "[\(host)]" : host
        return port == 0 ? address : "\(address):\(port)"
    }

    package enum Scope: String {
        case local = "Loopback only", all4 = "All IPv4 interfaces", all6 = "All IPv6 interfaces"
        case interface = "Specific interface", unknown = "Unknown"
    }

    package var scope: Scope {
        let value = host.lowercased().split(separator: "%", maxSplits: 1).first.map(String.init) ?? ""
        if value == "0.0.0.0" { return .all4 }
        if value == "::" { return .all6 }
        if value.hasPrefix("127.") || value == "::1" || value.hasPrefix("::ffff:127.") { return .local }
        if value.isEmpty || value == "—" { return .unknown }
        return .interface
    }
}

package struct ConnectionRow: Identifiable, Codable, Sendable, Equatable {
    package let id: UUID
    package var processID: UUID
    package let pid: Int
    package var processName: String
    package let transport: Transport
    package var direction: TrafficDirection
    package var local: NetworkEndpoint?
    package var remote: NetworkEndpoint?
    package var hostname: String?
    package var state: ConnectionState
    package let firstSeen: Date
    package var lastSeen: Date
    package var received: Int?
    package var sent: Int?
    package enum Source: String, Codable, Sendable {
        case flow = "Network Extension", socket = "Socket snapshot"
    }
    package let source: Source

    package init(id: UUID = UUID(), process: ProcessRow, transport: Transport, direction: TrafficDirection,
                 local: NetworkEndpoint?, remote: NetworkEndpoint?, hostname: String? = nil,
                 state: ConnectionState, time: Date, source: Source) {
        self.id = id
        processID = process.id
        pid = process.pid
        processName = process.name
        self.transport = transport
        self.direction = direction
        self.local = local
        self.remote = remote
        self.hostname = hostname
        self.state = state
        firstSeen = time
        lastSeen = time
        self.source = source
    }

    package var externallyBound: Bool {
        guard state.isPort, let scope = local?.scope else { return false }
        return scope == .all4 || scope == .all6 || scope == .interface
    }
}

package enum NetworkStatus: Equatable, Sendable {
    case needsSigning, needsApplicationsFolder, ready, activating, needsApproval, restartRequired
    case connecting, monitoring, stopping, failed(String), disconnected(String)

    package var working: Bool {
        switch self {
        case .activating, .needsApproval, .stopping: true
        default: false
        }
    }
    package var enabled: Bool {
        switch self {
        case .connecting, .monitoring, .disconnected: true
        default: false
        }
    }
}
