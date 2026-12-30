import Foundation
import Contracts

package enum ActionTimeline {
    package static func history(in snapshot: Snapshot, for id: UUID, includeSubprocesses: Bool) -> ActionHistory {
        guard let root = snapshot.processes[id] else { return ActionHistory() }
        let own = snapshot.actions[id] ?? []
        let direct = ActionHistory(events: own, total: root.count)
        guard includeSubprocesses else { return direct }

        let scope = snapshot.processTree(root: id, includeSubprocesses: true)
        guard scope.count > 1 else { return direct }

        // Walk parents before children so a shared exec keeps the link to its target.
        // UUIDs keep exited processes distinct from later users of the same PID.
        var seenEvents = Set<Int>()
        var events: [ActionRow] = []
        var total = 0
        for current in scope {
            guard let process = snapshot.processes[current] else { continue }
            total += process.count - (current == id ? 0 : process.sharedExecCount)
            guard let actions = snapshot.actions[current] else { continue }
            for event in actions where seenEvents.insert(event.id).inserted {
                events.append(event)
            }
        }
        // The global sequence is stable even when timestamps are equal or absent.
        events.sort { $0.id < $1.id }
        return ActionHistory(events: events[...], total: total)
    }
}
