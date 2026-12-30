import Foundation
import ConnectionsWire

// Never wait for the UI, IPC or disk from a Network Extension callback.
// A signed subscriber reads batches by cursor. Discard history after disconnect.
final class FlowBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var subscribers = Set<UUID>()
    private var epoch = UUID().uuidString
    private var sequence: Int64 = 0
    private var ring: [FlowRecord?]

    init(capacity: Int = 8192) {
        ring = Array(repeating: nil, count: max(capacity, 1))
    }

    func attach(_ id: UUID) {
        lock.withLock { _ = subscribers.insert(id) }
    }

    func detach(_ id: UUID) {
        lock.withLock {
            subscribers.remove(id)
            if subscribers.isEmpty {
                ring = Array(repeating: nil, count: ring.count)
                epoch = UUID().uuidString
                sequence = 0
            }
        }
    }

    var hasSubscriber: Bool { lock.withLock { !subscribers.isEmpty } }

    func append(_ record: FlowRecord) {
        lock.withLock {
            guard !subscribers.isEmpty else { return }
            ring[Int(sequence % Int64(ring.count))] = record
            sequence += 1
        }
    }

    func batch(epoch requested: String, after cursor: Int64) -> FlowBatch {
        lock.withLock {
            let from = requested == epoch ? min(max(0, cursor), sequence) : 0
            let start = max(from, sequence - Int64(ring.count))
            let end = min(sequence, start + 256)
            let records = (start..<end).compactMap { ring[Int($0 % Int64(ring.count))] }
            return FlowBatch(epoch: epoch, cursor: end, lost: Int(start - from), more: end < sequence, records: records)
        }
    }
}

private final class Reader: NSObject, FlowService {
    private let buffer: FlowBuffer
    private let client: NSXPCConnection

    init(buffer: FlowBuffer, client: NSXPCConnection) {
        self.buffer = buffer
        self.client = client
    }

    func read(epoch: String, after: Int64, reply: @escaping (Data) -> Void) {
        let batch = buffer.batch(epoch: epoch, after: after)
        reply((try? JSONEncoder().encode(batch)) ?? Data())
    }
}

final class FlowListener: NSObject, NSXPCListenerDelegate {
    private let identity: NetworkIdentity
    private let uid: uid_t
    private let listener: NSXPCListener
    let buffer = FlowBuffer()

    init(identity: NetworkIdentity, uid: uid_t) {
        self.identity = identity
        self.uid = uid
        listener = NSXPCListener(machServiceName: identity.service)
        super.init()
        listener.delegate = self
        listener.resume()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection client: NSXPCConnection) -> Bool {
        guard client.effectiveUserIdentifier == uid else { return false }
        client.setCodeSigningRequirement(identity.peerRequirement(forApp: true))
        let id = UUID()
        let buffer = self.buffer
        client.exportedInterface = NSXPCInterface(with: FlowService.self)
        client.exportedObject = Reader(buffer: buffer, client: client)
        client.invalidationHandler = { [weak client] in
            buffer.detach(id)
            client?.exportedObject = nil
        }
        client.interruptionHandler = { [weak client] in client?.invalidate() }
        buffer.attach(id)
        client.resume()
        return true
    }

    func stop() { listener.invalidate() }
}
