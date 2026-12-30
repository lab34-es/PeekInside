import Foundation
import Darwin
import Network
import NetworkExtension
import ConnectionsWire
import Contracts

@objc(PeekInsideConnectionProvider)
package final class ConnectionProvider: NEFilterDataProvider {
    private var service: FlowListener?

    package static func run() {
        NEProvider.startSystemExtensionMode()
    }

    override package func startFilter(completionHandler: @escaping (Error?) -> Void) {
        guard let identity = NetworkIdentity(), Bundle.main.bundleIdentifier == identity.provider,
              let uid = filterConfiguration.vendorConfiguration?["observerUID"] as? NSNumber else {
            completionHandler(CocoaError(.fileReadCorruptFile))
            return
        }
        let listener = FlowListener(identity: identity, uid: uid.uint32Value)
        service = listener
        // Request new-flow callbacks in both directions. Each verdict allows
        // the flow immediately, without requesting any bytes from the socket.
        apply(NEFilterSettings(rules: [], defaultAction: .filterData)) { error in
            if error != nil { listener.stop() }
            completionHandler(error)
        }
    }

    override package func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        service?.stop()
        service = nil
        completionHandler()
    }

    override package func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        let verdict = NEFilterNewFlowVerdict.allow()
        guard let buffer = service?.buffer, buffer.hasSubscriber,
              let socket = flow as? NEFilterSocketFlow,
              let record = Self.record(socket, phase: .opened) else { return verdict }
        buffer.append(record)
        verdict.shouldReport = true
        if record.remote == nil || record.local == nil || record.local?.port == 0 {
            verdict.statisticsReportFrequency = .low
        }
        return verdict
    }

    override package func handle(_ report: NEFilterReport) {
        guard let buffer = service?.buffer, buffer.hasSubscriber,
              let socket = report.flow as? NEFilterSocketFlow else { return }
        let phase: FlowRecord.Phase
        switch report.event {
        case .flowClosed: phase = .closed
        case .statistics: phase = .updated
        default: return
        }
        if let record = Self.record(socket, phase: phase, report: report) { buffer.append(record) }
    }

    private static func record(_ flow: NEFilterSocketFlow, phase: FlowRecord.Phase,
                               report: NEFilterReport? = nil) -> FlowRecord? {
        guard flow.socketFamily == AF_INET || flow.socketFamily == AF_INET6 else { return nil }
        let transport: Transport
        switch flow.socketProtocol {
        case IPPROTO_TCP: transport = .tcp
        case IPPROTO_UDP: transport = .udp
        case 0 where flow.socketType == SOCK_STREAM: transport = .tcp
        case 0 where flow.socketType == SOCK_DGRAM: transport = .udp
        default: return nil
        }
        let direction: TrafficDirection
        switch flow.direction {
        case .inbound: direction = .inbound
        case .outbound: direction = .outbound
        default: direction = .unknown
        }
        let local: NetworkEndpoint?
        let remote: NetworkEndpoint?
        if #available(macOS 15, *) {
            local = endpoint(flow.localFlowEndpoint)
            remote = endpoint(flow.remoteFlowEndpoint)
        } else {
            local = legacyEndpoint(flow.localEndpoint)
            remote = legacyEndpoint(flow.remoteEndpoint)
        }
        let process = owner(flow.sourceProcessAuditToken, details: phase == .opened)
        return FlowRecord(id: flow.identifier, phase: phase, time: Date(), process: process,
                          transport: transport, direction: direction, local: local, remote: remote,
                          hostname: flow.remoteHostname.map { String($0.prefix(255)) },
                          received: report?.bytesInboundCount, sent: report?.bytesOutboundCount)
    }

    static func endpoint(_ endpoint: Network.NWEndpoint?) -> NetworkEndpoint? {
        guard case let .hostPort(host, port) = endpoint else { return nil }
        return NetworkEndpoint(String(describing: host), port: port.rawValue)
    }

    @available(macOS, introduced: 14, obsoleted: 15)
    private static func legacyEndpoint(_ endpoint: Any?) -> NetworkEndpoint? {
        guard let host = endpoint as? NWHostEndpoint, let port = UInt16(host.port) else { return nil }
        return NetworkEndpoint(host.hostname, port: port)
    }

    static func owner(_ bytes: Data?, details: Bool) -> ProcessInfoRecord? {
        guard let bytes, bytes.count == MemoryLayout<audit_token_t>.size else { return nil }
        var token = bytes.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }
        let pid = audit_token_to_pid(token)
        guard pid > 0 else { return nil }
        var process = ProcessInfoRecord(pid: Int(pid), version: Int(audit_token_to_pidversion(token)),
                                        uid: Int(audit_token_to_euid(token)))
        guard details else { return process }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let hasInfo = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size
        var path = [CChar](repeating: 0, count: 4096)
        // The token check also protects against a PID being recycled between calls.
        if proc_pidpath_audittoken(&token, &path, UInt32(path.count)) > 0 {
            process.path = String(cString: path)
            if hasInfo {
                process.parentPID = Int(info.pbi_ppid)
                process.started = "\(info.pbi_start_tvsec).\(info.pbi_start_tvusec)"
            }
        }
        return process
    }
}
