import XCTest
import Contracts
import ActionsHost
@testable import ActionsUI

final class ActionTimelineTests: XCTestCase {
    private func action(_ id: Int, _ process: ProcessRow, related: UUID? = nil) -> ActionRow {
        ActionRow(id: id, process: process, time: "12:00", kind: related == nil ? "write" : "exec",
                  target: "/tmp/example", detail: "Modified", related: related)
    }

    func testHierarchyThroughInactiveParentsAndNewEvents() {
        var snapshot = Snapshot()
        let root = ProcessRow(.init(pid: 40))
        var child = ProcessRow(.init(pid: 41))
        child.parent = root.id
        child.exited = true
        var grandchild = ProcessRow(.init(pid: 42))
        grandchild.parent = child.id
        grandchild.count = 1
        snapshot.processes = [root.id: root, child.id: child, grandchild.id: grandchild]
        snapshot.actions[grandchild.id] = [action(2, grandchild)]

        let direct = ActionTimeline.history(in: snapshot, for: root.id, includeSubprocesses: false)
        XCTAssertTrue(direct.events.isEmpty)
        XCTAssertEqual(direct.total, 0)
        let before = ActionTimeline.history(in: snapshot, for: root.id, includeSubprocesses: true)
        XCTAssertEqual(before.events.map(\.id), [2])
        var greatGrandchild = ProcessRow(.init(pid: 43))
        greatGrandchild.parent = grandchild.id
        greatGrandchild.count = 1
        snapshot.processes[greatGrandchild.id] = greatGrandchild
        snapshot.actions[greatGrandchild.id] = [action(4, greatGrandchild)]
        let after = ActionTimeline.history(in: snapshot, for: root.id, includeSubprocesses: true)
        XCTAssertEqual(after.events.map(\.id), [2, 4])
        XCTAssertEqual(after.total, 2)
        XCTAssertEqual(before.events.map(\.id), [2])
    }

    func testSharedExecAndRollingHistory() {
        var snapshot = Snapshot()
        var root = ProcessRow(.init(pid: 40))
        root.count = 3
        var child = ProcessRow(.init(pid: 41))
        child.parent = root.id
        child.count = 2
        child.sharedExecCount = 1
        snapshot.processes = [root.id: root, child.id: child]
        snapshot.actions[root.id] = [action(2, root, related: child.id), action(4, root)]
        snapshot.actions[child.id] = [action(2, child), action(3, child)]
        let combined = ActionTimeline.history(in: snapshot, for: root.id, includeSubprocesses: true)
        XCTAssertEqual(combined.total, 4)
        XCTAssertEqual(combined.events.map(\.id), [2, 3, 4])
        XCTAssertEqual(combined.events.first?.related, child.id)
        XCTAssertEqual(combined.events.first?.processID, root.id)
        let branch = ActionTimeline.history(in: snapshot, for: child.id, includeSubprocesses: true)
        XCTAssertEqual(branch.total, 2)
        XCTAssertEqual(branch.events.map(\.id), [2, 3])
        snapshot.actions[root.id]?.removeFirst()
        let oneCopy = ActionTimeline.history(in: snapshot, for: root.id, includeSubprocesses: true)
        XCTAssertEqual(oneCopy.events.map(\.id), [2, 3, 4])
        snapshot.actions[child.id]?.removeFirst()
        let expired = ActionTimeline.history(in: snapshot, for: root.id, includeSubprocesses: true)
        XCTAssertEqual(expired.total, 4)
        XCTAssertEqual(expired.events.map(\.id), [3, 4])
    }

    func testDeepTreeAndMalformedCycleVisitEachInstanceOnce() {
        var snapshot = Snapshot()
        var root = ProcessRow(.init(pid: 1))
        root.count = 1
        snapshot.actions[root.id] = [action(1, root)]
        var parent = root
        for pid in 2...10_000 {
            var process = ProcessRow(.init(pid: pid))
            process.parent = parent.id
            snapshot.processes[process.id] = process
            parent = process
        }
        snapshot.processes[parent.id]?.count = 1
        snapshot.actions[parent.id] = [action(2, parent)]
        root.parent = parent.id
        snapshot.processes[root.id] = root
        let history = ActionTimeline.history(in: snapshot, for: root.id, includeSubprocesses: true)
        XCTAssertEqual(history.total, 2)
        XCTAssertEqual(history.events.map(\.id), [1, 2])
        XCTAssertTrue(ActionTimeline.history(in: snapshot, for: UUID(), includeSubprocesses: true).events.isEmpty)
    }

    func testInterleavedEventsAtHistoryLimitKeepCaptureOrder() {
        var snapshot = Snapshot()
        var processes: [ProcessRow] = []
        for pid in 1...100 {
            var process = ProcessRow(.init(pid: pid, path: "/bin/sh"))
            process.parent = processes.first?.id
            process.count = 500
            processes.append(process)
            snapshot.processes[process.id] = process
        }
        for id in 1...50_000 {
            let process = processes[id % processes.count]
            snapshot.actions[process.id, default: []].append(action(id, process))
        }
        let history = ActionTimeline.history(in: snapshot, for: processes[0].id, includeSubprocesses: true)
        XCTAssertEqual(history.total, 50_000)
        XCTAssertTrue(history.events.lazy.map(\.id).elementsEqual(1...50_000))
    }

    func testProcessDetailsAreSearchableAndCopiedInTreeMode() {
        var process = ProcessRow(.init(pid: 456, path: "/bin/zsh"))
        let row = action(88, process)
        process.info.path = "/usr/bin/ls"
        XCTAssertTrue(row.matches("ZSH", includeProcess: true))
        XCTAssertTrue(row.matches("456", includeProcess: true))
        XCTAssertFalse(row.matches("ls", includeProcess: true))
        XCTAssertFalse(row.matches("456", includeProcess: false))
        XCTAssertTrue(row.matches("exam", includeProcess: false))
        XCTAssertEqual(row.copyText(includeProcess: true), "12:00\tzsh\t456\twrite\t/tmp/example\tModified")
        XCTAssertEqual(row.copyText(includeProcess: false), "12:00\twrite\t/tmp/example\tModified")
    }
}
