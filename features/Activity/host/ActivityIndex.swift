import Foundation
import Contracts

// One writer per recording. A PID remains the same across exec, but can be reused after exit.
package final class ActivityIndex {
    package private(set) var snapshot = Snapshot()
    private var current: [Int: UUID] = [:]
    private var retained = 0
    private let limit: Int
    private let perProcessLimit: Int
    private var partial = Data()
    private var discarding = false
    private static let maxLine = 4 * 1024 * 1024

    package init(limit: Int = 200_000, perProcessLimit: Int = 50_000) {
        self.limit = max(1, limit)
        self.perProcessLimit = max(1, min(perProcessLimit, limit))
    }

    // Only used while browsing the current system, before the first captured event.
    package func refresh(_ processes: [ProcessInfoRecord]) {
        let old = snapshot.processes
        snapshot.processes.removeAll(keepingCapacity: true)
        for process in processes {
            var row = ProcessRow(process)
            if let id = current[process.pid], var previous = old[id], process.started == previous.info.started {
                previous.info = process
                row = previous
            }
            current[process.pid] = row.id
            snapshot.processes[row.id] = row
        }
        current = current.filter { snapshot.processes[$0.value] != nil }
        for id in current.values {
            let parent = snapshot.processes[id]?.info.parentPID.flatMap { current[$0] }
            snapshot.processes[id]?.parent = parent
        }
    }

    package func feed(_ chunk: Data, final: Bool = false) {
        var start = chunk.startIndex
        while start < chunk.endIndex {
            let end = chunk[start...].firstIndex(of: 10) ?? chunk.endIndex
            if !discarding {
                if partial.count + end - start > Self.maxLine {
                    partial.removeAll()
                    discarding = true
                    snapshot.skipped += 1
                } else {
                    partial.append(chunk[start..<end])
                }
            }
            if end < chunk.endIndex { finishLine() }
            start = end + 1
        }
        if final { finishLine() }
    }

    private func finishLine() {
        defer { partial.removeAll(keepingCapacity: true); discarding = false }
        guard !partial.isEmpty else { return }
        guard let event = Event(partial) else { snapshot.skipped += 1; return }
        snapshot.total += 1
        let actor = resolve(event.actor)
        var subject = actor
        if let child = event.child {
            if child.pid == event.actor.pid {
                update(actor, child)
            } else {
                subject = resolve(child, parent: actor)
            }
        }
        append(event, to: actor, related: subject == actor ? nil : subject)
        if event.kind == "exec", subject != actor {
            append(event, to: subject, related: nil)
            snapshot.processes[subject]?.sharedExecCount += 1
        }
        if event.kind == "exit" { snapshot.processes[actor]?.exited = true }
        if snapshot.processes.count > 12_000 { prune(protecting: [actor, subject]) }
    }

    private func resolve(_ info: ProcessInfoRecord, parent: UUID? = nil) -> UUID {
        let existing = current[info.pid].flatMap { snapshot.processes[$0] }
        let previous = existing?.info
        let differentStart = previous?.started.map { old in
            old.contains("T") && info.started != nil && info.started != old
        } ?? false
        let differentVersion = previous?.version.map { info.version != nil && info.version != $0 } ?? false
        let row: ProcessRow
        if let existing, !existing.exited, !differentStart, !differentVersion {
            row = existing
            update(row.id, info)
        } else {
            if let existing { snapshot.processes[existing.id]?.exited = true }
            row = ProcessRow(info)
            current[info.pid] = row.id
            snapshot.processes[row.id] = row
        }
        if let parent {
            snapshot.processes[row.id]?.parent = parent
        } else if row.parent == nil, let pid = info.parentPID, pid > 0, pid != info.pid {
            let parentID = current[pid] ?? resolve(.init(pid: pid))
            snapshot.processes[row.id]?.parent = parentID
        }
        return row.id
    }

    private func update(_ id: UUID, _ info: ProcessInfoRecord) {
        guard var row = snapshot.processes[id] else { return }
        if !info.path.isEmpty { row.info.path = info.path }
        row.info.version = info.version ?? row.info.version
        row.info.started = info.started ?? row.info.started
        row.info.uid = info.uid ?? row.info.uid
        row.info.parentPID = info.parentPID ?? row.info.parentPID
        snapshot.processes[id] = row
    }

    private func append(_ event: Event, to id: UUID, related: UUID?) {
        guard let process = snapshot.processes[id] else { return }
        let item = ActionRow(id: snapshot.total, process: process, time: event.time, kind: event.kind,
                             target: event.target, detail: event.detail, related: related, filePath: event.filePath)
        snapshot.actions[id, default: []].append(item)
        snapshot.processes[id]?.count += 1
        retained += 1
        if let count = snapshot.actions[id]?.count, count > perProcessLimit {
            trim(id, removing: count - perProcessLimit)
        }
        if retained > limit { rebalanceHistory() }
    }

    // Keep short histories intact, including processes that stopped producing
    // events long ago. Only the longest timelines share the remaining space.
    // Reclaim a batch so this pass doesn't run on every event in a busy stream.
    private func rebalanceHistory() {
        let sizes = snapshot.actions.map { (id: $0.key, count: $0.value.count) }
            .sorted { $0.count < $1.count }
        var available = max(sizes.count, limit - limit / 128)
        var owners = sizes.count
        for (id, count) in sizes {
            let keep = min(count, available / owners)
            if keep < count { trim(id, removing: count - keep) }
            available -= keep
            owners -= 1
        }
    }

    private func trim(_ id: UUID, removing count: Int) {
        snapshot.actions[id]?.removeFirst(count)
        retained -= count
        let omitted = snapshot.processes[id]?.omittedActions ?? 0
        snapshot.processes[id]?.omittedActions = omitted + count
        // ArraySlice retains the underlying allocation even after removeFirst.
        if let slice = snapshot.actions[id], slice.startIndex >= max(1024, slice.count) {
            snapshot.actions[id] = ArraySlice(Array(slice))
        }
    }

    private func prune(protecting protected: Set<UUID>) {
        let referenced = Set(snapshot.processes.values.compactMap(\.parent))
        let stale = snapshot.processes.values.filter { !protected.contains($0.id) }
            .sorted {
                let left = referenced.contains($0.id), right = referenced.contains($1.id)
                if left != right { return !left }
                return (snapshot.actions[$0.id]?.last?.id ?? 0) < (snapshot.actions[$1.id]?.last?.id ?? 0)
            }
        for row in stale.prefix(1000) {
            if current[row.pid] == row.id { current[row.pid] = nil }
            snapshot.processes[row.id] = nil
            retained -= snapshot.actions.removeValue(forKey: row.id)?.count ?? 0
        }
    }
}
