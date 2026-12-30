import Foundation
import Contracts
import ConnectionsWire

// All mutations are serialized by the session. A flow has a UUID from
// Network Extension. Socket generation numbers are scoped to a process instance.
package final class ConnectionIndex {
    private struct Owner: Hashable {
        let pid: Int
        let version: Int
    }
    private struct SocketKey: Hashable {
        let generation: UInt64
        let transport: Transport
        let local: NetworkEndpoint
        let remote: NetworkEndpoint?
    }

    package private(set) var processes: [UUID: ProcessRow] = [:]
    package private(set) var dropped = 0
    package private(set) var inaccessible: Set<UUID> = []
    private var current: [Int: UUID] = [:]
    private var versions: [Owner: UUID] = [:]
    private var synthetic: Set<UUID> = []
    private var rows: [UUID: ConnectionRow] = [:]
    private var byProcess: [UUID: Set<UUID>] = [:]
    private var sockets: [UUID: [SocketKey: UUID]] = [:]
    private var completed: [UUID] = []
    private var offset = 0
    private let limit: Int

    package init(limit: Int = 50_000) { self.limit = max(1, limit) }

    package var count: Int { rows.count }

    package func count(in ids: [UUID]) -> Int {
        ids.reduce(0) { $0 + (byProcess[$1]?.count ?? 0) }
    }

    // Attribute each owner's count to its ancestors without walking the
    // entire process list once per visible sidebar row.
    package func counts(includeSubprocesses: Bool) -> [UUID: Int] {
        var counts = byProcess.mapValues(\.count)
        guard includeSubprocesses else { return counts }
        for (owner, events) in byProcess {
            var visited: Set<UUID> = [owner]
            var parent = processes[owner]?.parent
            while let id = parent, visited.insert(id).inserted, let process = processes[id] {
                counts[id, default: 0] += events.count
                parent = process.parent
            }
        }
        return counts
    }

    package func history(for ids: [UUID]) -> [ConnectionRow] {
        ids.flatMap { id in
            (byProcess[id] ?? []).compactMap { rows[$0] }
        }.sorted { a, b in
            if a.firstSeen == b.firstSeen { return a.id.uuidString < b.id.uuidString }
            return a.firstSeen > b.firstSeen
        }
    }

    package func synchronize(_ incoming: [UUID: ProcessRow], retaining owners: Set<UUID> = [], at time: Date = Date()) {
        let old = processes
        processes = incoming
        current = [:]
        for row in incoming.values {
            if !row.exited { current[row.pid] = row.id }
            if let version = row.info.version { versions[Owner(pid: row.pid, version: version)] = row.id }
        }

        // A short-lived flow can arrive before eslogger's next batch.
        for id in Array(synthetic) {
            guard let prior = old[id] else { synthetic.remove(id); continue }
            let known = prior.info.version.flatMap { versions[Owner(pid: prior.pid, version: $0)] }
            let active = current[prior.pid].flatMap { incoming[$0] }
            let real = known.flatMap { incoming[$0] } ?? active.flatMap { row -> ProcessRow? in
                guard let start = prior.info.started, start == row.info.started else { return nil }
                return row
            }
            guard let real else { continue }
            for event in byProcess.removeValue(forKey: id) ?? [] {
                rows[event]?.processID = real.id
                rows[event]?.processName = real.name
                byProcess[real.id, default: []].insert(event)
            }
            synthetic.remove(id)
        }

        // Browsing refreshes contain only live processes. Retain the identity
        // and ancestry of network history owners even after their process exits.
        var keep = Array(byProcess.keys) + owners
        var seen = Set<UUID>()
        while let id = keep.popLast() {
            guard seen.insert(id).inserted else { continue }
            if processes[id] == nil, var prior = old[id] {
                prior.exited = true
                // The original process's action history was pruned.
                if prior.count > 0 { prior.omittedActions = prior.count }
                processes[id] = prior
            }
            if let parent = processes[id]?.parent ?? old[id]?.parent {
                if processes[id]?.parent == nil { processes[id]?.parent = parent }
                keep.append(parent)
            }
        }
        for id in Array(sockets.keys) where processes[id]?.exited != false {
            for event in sockets.removeValue(forKey: id)?.values ?? [:].values {
                close(event, at: time)
            }
            inaccessible.remove(id)
        }
        versions = versions.filter { processes[$0.value] != nil }
        inaccessible = inaccessible.filter { processes[$0]?.exited == false }
    }

    private func process(for info: ProcessInfoRecord) -> ProcessRow {
        let token = info.version.map { Owner(pid: info.pid, version: $0) }
        if let token, let id = versions[token], let known = processes[id] { return known }
        if let id = current[info.pid], let active = processes[id],
           active.info.version == nil || info.version == active.info.version,
           active.info.started == nil || info.started == nil || active.info.started == info.started {
            if let token { versions[token] = id }
            return active
        }
        var process = ProcessRow(info)
        if let parent = info.parentPID, parent != info.pid { process.parent = current[parent] }
        processes[process.id] = process
        synthetic.insert(process.id)
        if let token { versions[token] = process.id }
        return process
    }

    private func store(_ row: ConnectionRow) {
        rows[row.id] = row
        byProcess[row.processID, default: []].insert(row.id)
    }

    private func remove(_ id: UUID) {
        guard let row = rows.removeValue(forKey: id) else { return }
        byProcess[row.processID]?.remove(id)
        if byProcess[row.processID]?.isEmpty == true { byProcess[row.processID] = nil }
    }

    private func close(_ id: UUID, at time: Date) {
        guard var row = rows[id], row.state != .closed else { return }
        row.state = .closed
        row.lastSeen = max(row.lastSeen, time)
        rows[id] = row
        completed.append(id)
        if completed.count - offset > limit {
            remove(completed[offset])
            offset += 1
            dropped += 1
            if offset >= 4096 { completed.removeFirst(offset); offset = 0 }
        }
    }

    private func matches(_ row: ConnectionRow, _ sample: SocketSample) -> Bool {
        guard row.transport == sample.transport, !sample.state.isPort,
              let remote = sample.remote, row.remote == remote else { return false }
        if let local = row.local, local.port != 0, local != sample.local { return false }
        return true
    }

    func apply(_ batch: FlowBatch, restarted: Bool) {
        if restarted || batch.lost > 0 { interruptFlows() }
        dropped += batch.lost
        for record in batch.records { apply(record) }
    }

    func apply(_ event: FlowRecord) {
        if var row = rows[event.id] {
            guard row.state != .closed else { return }
            row.local = event.local ?? row.local
            row.remote = event.remote ?? row.remote
            row.hostname = event.hostname ?? row.hostname
            row.received = event.received ?? row.received
            row.sent = event.sent ?? row.sent
            row.lastSeen = max(event.time, row.lastSeen)
            row.state = .active
            rows[row.id] = row
            if event.phase == .closed { close(event.id, at: event.time) }
            return
        }
        guard let info = event.process else { dropped += 1; return }
        let owner = process(for: info)
        var row = ConnectionRow(id: event.id, process: owner, transport: event.transport,
                                direction: event.direction, local: event.local, remote: event.remote,
                                hostname: event.hostname, state: .active, time: event.time, source: .flow)
        row.received = event.received
        row.sent = event.sent
        // Replace a matching socket observation with the authoritative flow.
        if let candidates = sockets[owner.id], let remote = event.remote {
            let hits = candidates.filter { key, _ in
                key.transport == event.transport && key.remote == remote &&
                    (event.local == nil || event.local?.port == 0 || event.local == key.local)
            }
            if hits.count == 1, let hit = hits.first {
                if row.local == nil || row.local?.port == 0 { row.local = hit.key.local }
                remove(hit.value)
                sockets[owner.id]?[hit.key] = nil
            }
        }
        store(row)
        if event.phase == .closed { close(row.id, at: event.time) }
    }

    package func interruptFlows() {
        for id in Array(rows.keys) where rows[id]?.source == .flow && rows[id]?.state != .closed {
            rows[id]?.state = .unconfirmed
        }
    }

    func apply(_ snapshot: SocketSnapshot, at time: Date) {
        let id = snapshot.processID
        guard let process = processes[id], !process.exited else { return }
        if snapshot.complete { inaccessible.remove(id) } else { inaccessible.insert(id) }
        let listeners = snapshot.samples.filter { $0.state == .listening }
        let flows = (byProcess[id] ?? []).compactMap { rows[$0] }.filter { $0.source == .flow && $0.state.isActive }
        var old = sockets[id] ?? [:]
        var observed: [SocketKey: UUID] = [:]
        for sample in snapshot.samples {
            let key = SocketKey(generation: sample.key, transport: sample.transport,
                                local: sample.local, remote: sample.remote)
            if observed[key] != nil { continue } // dup() can expose the same socket twice.
            if let flow = flows.first(where: { matches($0, sample) }) {
                rows[flow.id]?.local = sample.local
                rows[flow.id]?.lastSeen = max(flow.lastSeen, time)
                if let prior = old.removeValue(forKey: key) { remove(prior) }
                continue
            }
            var direction = sample.direction
            if direction == .unknown, sample.transport == .tcp, !sample.state.isPort {
                let accepting = listeners.contains {
                    $0.local.port == sample.local.port &&
                        ($0.local.host == sample.local.host || $0.local.scope == .all4 || $0.local.scope == .all6)
                }
                if accepting { direction = .likelyInbound }
                else if snapshot.complete { direction = .likelyOutbound }
            }
            if let prior = old.removeValue(forKey: key), var row = rows[prior] {
                row.state = sample.state
                row.lastSeen = time
                if row.direction.inferred || row.direction == .unknown { row.direction = direction }
                rows[prior] = row
                observed[key] = prior
            } else {
                let row = ConnectionRow(process: process, transport: sample.transport, direction: direction,
                                        local: sample.local, remote: sample.remote, state: sample.state,
                                        time: time, source: .socket)
                store(row)
                observed[key] = row.id
            }
        }
        for (key, event) in old {
            if snapshot.complete { close(event, at: time) }
            else {
                rows[event]?.state = .unconfirmed
                observed[key] = event
            }
        }
        sockets[id] = observed.isEmpty ? nil : observed
    }

    @MainActor package func refresh(_ ids: [UUID]) async {
        let selected = ids.compactMap { processes[$0] }.filter { !$0.exited }
        let job = Task.detached(priority: .utility) {
            var results: [SocketSnapshot] = []
            for row in selected {
                if Task.isCancelled { break }
                results.append(SocketInventory.read(row))
            }
            return results
        }
        let snapshots = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
        guard !Task.isCancelled else { return }
        let time = Date()
        for snapshot in snapshots { apply(snapshot, at: time) }
    }
}

extension ConnectionIndex {
    package convenience init(archive: ConnectionArchive) {
        self.init()
        for row in archive.processes { processes[row.id] = row }
        for row in archive.connections { store(row) }
    }
}
