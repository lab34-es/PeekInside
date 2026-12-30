import Foundation
import Contracts

// No packets, URLs or arbitrary commands cross this interface.
@objc(PeekInsideFlowService)
package protocol FlowService {
    func read(epoch: String, after: Int64, reply: @escaping (Data) -> Void)
}

package struct FlowRecord: Sendable, Codable {
    package enum Phase: String, Sendable, Codable { case opened, updated, closed }
    package let id: UUID
    package let phase: Phase
    package let time: Date
    package let process: ProcessInfoRecord?
    package let transport: Transport
    package let direction: TrafficDirection
    package let local: NetworkEndpoint?
    package let remote: NetworkEndpoint?
    package let hostname: String?
    package let received: Int?
    package let sent: Int?

    package init(id: UUID, phase: Phase, time: Date, process: ProcessInfoRecord?,
                 transport: Transport, direction: TrafficDirection, local: NetworkEndpoint?,
                 remote: NetworkEndpoint?, hostname: String? = nil, received: Int? = nil, sent: Int? = nil) {
        self.id = id
        self.phase = phase
        self.time = time
        self.process = process
        self.transport = transport
        self.direction = direction
        self.local = local
        self.remote = remote
        self.hostname = hostname
        self.received = received
        self.sent = sent
    }
}

package struct FlowBatch: Codable, Sendable {
    package let epoch: String
    package let cursor: Int64
    package let lost: Int
    package let more: Bool
    package let records: [FlowRecord]

    package init(epoch: String, cursor: Int64, lost: Int, more: Bool, records: [FlowRecord]) {
        self.epoch = epoch
        self.cursor = cursor
        self.lost = lost
        self.more = more
        self.records = records
    }
}

// These values come from the signed app and system extension Info.plists.
package struct NetworkIdentity: Sendable {
    package let app: String
    package let provider: String
    package let team: String
    package var service: String { "\(team).\(app).connections" }

    package init?(bundle: Bundle = .main) {
        guard let settings = bundle.object(forInfoDictionaryKey: "PeekInsideNetwork") as? [String: String] else { return nil }
        self.init(settings: settings)
    }

    package init?(settings: [String: String]) {
        guard let team = settings["Team"], let app = settings["App"], let provider = settings["Provider"],
              team.range(of: #"^[A-Z0-9]{10}\z"#, options: .regularExpression) != nil,
              [app, provider].allSatisfy({
                  $0.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+\z"#, options: .regularExpression) != nil
              }), provider.hasPrefix(app + ".") else { return nil }
        self.team = team
        self.app = app
        self.provider = provider
    }

    package func peerRequirement(forApp: Bool) -> String {
        let identifier = forApp ? app : provider
        return #"anchor apple generic and identifier "\#(identifier)" and certificate leaf[subject.OU] = "\#(team)""#
    }
}
