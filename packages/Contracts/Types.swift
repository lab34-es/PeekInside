import Foundation

package struct ProcessInfoRecord: Sendable, Codable {
    package let pid: Int
    package var parentPID: Int?
    package var path: String
    package var started: String?
    package var version: Int?
    package var uid: Int?

    package init(pid: Int, parentPID: Int? = nil, path: String = "", started: String? = nil,
                 version: Int? = nil, uid: Int? = nil) {
        self.pid = pid
        self.parentPID = parentPID
        self.path = path
        self.started = started
        self.version = version
        self.uid = uid
    }

    package var name: String {
        path.isEmpty ? "Process \(pid)" : (path as NSString).lastPathComponent
    }
}

package struct ProcessRow: Identifiable, Sendable, Codable {
    package let id: UUID
    package var info: ProcessInfoRecord
    package var parent: UUID?
    package var exited = false
    package var count = 0
    // Keep the lifetime count separate from the number the user can open.
    // Optional for compatibility with existing connection archives.
    package var omittedActions: Int?
    package var retainedCount: Int { max(0, count - (omittedActions ?? 0)) }
    // Cross-PID exec events are indexed under both this process and its parent.
    package var sharedExecCount = 0

    package init(_ info: ProcessInfoRecord) {
        id = UUID()
        self.info = info
    }
    package var name: String { info.name }
    package var pid: Int { info.pid }
}

package struct ActionRow: Identifiable, Sendable {
    package let id: Int
    package let processID: UUID
    package let processName: String
    package let pid: Int
    package let time: String
    package let kind: String
    package let target: String
    // The target label can combine paths, an exit code, or a process name.
    // Only the event decoder knows which path denotes a file.
    package let filePath: String?
    package let detail: String
    package let related: UUID?

    package init(id: Int, process: ProcessRow, time: String, kind: String, target: String,
                 detail: String, related: UUID?, filePath: String? = nil) {
        self.id = id
        processID = process.id
        processName = process.name
        pid = process.pid
        self.time = time
        self.kind = kind
        self.target = target
        self.filePath = filePath
        self.detail = detail
        self.related = related
    }
}

package struct ActionHistory: Sendable {
    package let events: ArraySlice<ActionRow>
    package let total: Int

    package init(events: ArraySlice<ActionRow> = [], total: Int = 0) {
        self.events = events
        self.total = total
    }
}

package struct Snapshot: Sendable {
    package var processes: [UUID: ProcessRow] = [:]
    package var actions: [UUID: ArraySlice<ActionRow>] = [:]
    package var total = 0
    package var skipped = 0
    package init() {}

    // Both timelines use process instances, including exited children. Parents
    // precede their children and even a malformed cycle is visited only once.
    package func processTree(root: UUID, includeSubprocesses: Bool) -> [UUID] {
        guard processes[root] != nil else { return [] }
        guard includeSubprocesses else { return [root] }
        var children: [UUID: [UUID]] = [:]
        for process in processes.values {
            if let parent = process.parent { children[parent, default: []].append(process.id) }
        }
        var ordered = [root]
        var visited: Set<UUID> = [root]
        var offset = 0
        while offset < ordered.count {
            let id = ordered[offset]
            offset += 1
            for child in children[id] ?? [] where visited.insert(child).inserted {
                ordered.append(child)
            }
        }
        return ordered
    }
}

package enum ActivityTab: Hashable {
    case actions, subprocesses, connections, traffic
}

package enum CaptureScope: String, CaseIterable, Sendable {
    case processes = "Processes"
    case standard = "Processes and file changes"
    case expanded = "Include file opens and closes"
}
