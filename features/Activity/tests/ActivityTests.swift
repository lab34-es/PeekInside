import XCTest
import Contracts
@testable import ActivityHost

final class ActivityTests: XCTestCase {
    let parent = #"{"audit_token":{"pid":40,"pidversion":1},"executable":{"path":"/bin/sh"}}"#
    let child = #"{"audit_token":{"pid":41,"pidversion":2},"ppid":40,"executable":{"path":"/bin/sh"}}"#
    let exe = #"{"audit_token":{"pid":41,"pidversion":3},"ppid":40,"executable":{"path":"/bin/ls"}}"#

    func line(_ actor: String, _ event: String) -> String {
        "{\"process\":\(actor),\"event\":{\(event)}}"
    }

    func testForkExecAndExit() throws {
        let index = ActivityIndex()
        let input = [
            line(parent, "\"fork\":{\"child\":\(child)}"),
            line(child, "\"exec\":{\"target\":\(exe),\"args\":[\"ls\",\"-lah\"],\"env\":[\"SECRET\"]}"),
            line(exe, #""open":{"file":{"path":"/tmp/path"}}"#),
            line(exe, #""exit":{"stat":256}"#)
        ].joined(separator: "\n")
        for byte in input.utf8 { index.feed(Data([byte])) }
        index.feed(Data(), final: true)
        let data = index.snapshot
        XCTAssertEqual(data.processes.count, 2)
        let ls = try XCTUnwrap(data.processes.values.first { $0.name == "ls" })
        let shell = try XCTUnwrap(ls.parent)
        XCTAssertEqual(data.processes[shell]?.pid, 40)
        XCTAssertEqual(data.actions[shell]?.first?.related, ls.id)
        XCTAssertTrue(ls.exited)
        let actions = try XCTUnwrap(data.actions[ls.id])
        XCTAssertEqual(actions.map(\.kind), ["exec","open","exit"])
        XCTAssertEqual(actions.first?.detail, "PID 41  ·  ls -lah")
        XCTAssertEqual(actions.dropFirst().first?.target, "/tmp/path")
        XCTAssertEqual(actions.last?.target, "Exit code 1")
    }

    func testReuseAndTruncation() {
        let index = ActivityIndex(limit: 2)
        let rows = ["invalid", line(parent, #""exit":{"stat":0}"#),
                    line(parent, #""write":{}"#), line(parent, #""open":{}"#)]
        index.feed(Data(rows.joined(separator: "\n").utf8), final: true)
        XCTAssertEqual(index.snapshot.processes.count, 2)
        XCTAssertEqual(index.snapshot.processes.values.filter(\.exited).count, 1)
        XCTAssertEqual(index.snapshot.skipped, 1)
        XCTAssertEqual(index.snapshot.total, 3)
        XCTAssertEqual(index.snapshot.actions.values.flatMap { $0 }.count, 2)
    }

    func testChildFirst() throws {
        let index = ActivityIndex()
        index.feed(Data(line(child, #""rename":{"source":{"path":"/a"},"destination":{"new_path":{"dir":{"path":"/tmp"},"filename":"b"}}}"#).utf8), final: true)
        index.feed(Data(line(parent, #""write":{}"#).utf8), final: true)
        let row = try XCTUnwrap(index.snapshot.processes.values.first { $0.pid == 41 })
        XCTAssertEqual(index.snapshot.processes[try XCTUnwrap(row.parent)]?.name, "sh")
        XCTAssertEqual(index.snapshot.actions[row.id]?.first?.target, "/a → /tmp/b")
        XCTAssertEqual(index.snapshot.actions[row.id]?.first?.filePath, "/tmp/b")
    }

    func testStructuredFileTargetsAndSpecialActions() throws {
        let cases: [(String, String?)] = [
            (#""open":{"file":{"path":"/tmp/a → b.txt"}}"#, "/tmp/a → b.txt"),
            (#""write":{"target":{"path":"/tmp/report.txt"}}"#, "/tmp/report.txt"),
            (#""create":{"destination":{"new_path":{"dir":{"path":"/tmp"},"filename":"new.txt"}}}"#, "/tmp/new.txt"),
            (#""rename":{"source":{"path":"/old"},"destination":{"existing_file":{"path":"/new"}}}"#, "/new"),
            (#""link":{"source":{"path":"/old"},"target_dir":{"path":"/tmp"},"target_filename":"linked"}"#, "/tmp/linked"),
            (#""unlink":{"target":{"path":"/tmp/gone"}}"#, "/tmp/gone"),
            (#""exec":{"target":{"pid":40,"executable":{"path":"/bin/sh"}}}"#, "/bin/sh"),
            (#""fork":{"child":{"pid":42,"executable":{"path":"/bin/sh"}}}"#, nil),
            (#""signal":{"target":{"pid":1,"executable":{"path":"/sbin/launchd"}}}"#, nil),
            (#""exit":{"stat":256}"#, nil),
            (#""open":{"file":{"path":"/dev/null"}}"#, nil),
            (#""open":{"file":{"path":"name.txt"}}"#, nil),
            (#""open":{"file":{"path":"/tmp/truncated","path_truncated":true}}"#, nil),
            (#""open":{"file":{"path":"/tmp/invalid\u0000suffix"}}"#, nil),
            (#""chdir":{"target":{"path":"/tmp"}}"#, nil)
        ]
        for (fields, path) in cases {
            let event = try XCTUnwrap(Event(Data(line(parent, fields).utf8)))
            XCTAssertEqual(event.filePath, path, fields)
        }
    }

    func testSnapshotIdentityAndParent() throws {
        let index = ActivityIndex()
        let shell = ProcessInfoRecord(pid: 40, path: "/bin/sh", started: "100.1")
        index.refresh([shell])
        let first = try XCTUnwrap(index.snapshot.processes.keys.first)
        index.refresh([shell, .init(pid: 41, parentPID: 40)])
        XCTAssertEqual(index.snapshot.processes.values.first { $0.pid == 41 }?.parent, first)
        index.refresh([.init(pid: 40, started: "101.1")])
        XCTAssertNil(index.snapshot.processes[first])
    }
}

extension ActivityTests {
    func testFileFixture() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("fixtures/touch.jsonl")
        let bytes = try Data(contentsOf: url)
        let index = ActivityIndex()
        index.feed(bytes, final: true)
        let data = index.snapshot
        let child = try XCTUnwrap(data.processes.values.first { $0.name == "touch" })
        let parentID = try XCTUnwrap(child.parent)
        XCTAssertEqual(data.processes[parentID]?.name, "zsh")
        XCTAssertEqual(data.actions[child.id]?.map(\.kind), ["exec", "create", "exit"])
        XCTAssertEqual(data.actions[child.id]?.dropFirst().first?.target, "/tmp/example.txt")
        XCTAssertEqual(data.skipped, 0)
    }

    func testDifferentPIDExecAndPIDVersionChange() throws {
        let index = ActivityIndex()
        let rows = [line(parent, "\"exec\":{\"target\":\(exe)}"), line(child, #""write":{}"#)]
        index.feed(Data(rows.joined(separator: "\n").utf8), final: true)
        let data = index.snapshot
        let shell = try XCTUnwrap(data.processes.values.first { $0.pid == 40 })
        let ls = try XCTUnwrap(data.processes.values.first { $0.name == "ls" })
        XCTAssertEqual(data.processes.values.filter { $0.pid == 41 }.count, 2)
        XCTAssertTrue(ls.exited)
        XCTAssertEqual(ls.parent, shell.id)
        XCTAssertEqual(data.actions[shell.id]?.first?.related, ls.id)
        XCTAssertEqual(data.actions[ls.id]?.first?.kind, "exec")
    }

    func testRollingHistory() throws {
        let index = ActivityIndex(limit: 100)
        let row = line(parent, #""open":{"file":{"path":"/tmp/example"}}"#) + "\n"
        index.feed(Data(String(repeating: row, count: 5000).utf8))
        let actions = try XCTUnwrap(index.snapshot.actions.values.first)
        XCTAssertEqual(actions.count, 100)
        XCTAssertEqual(actions.first?.id, 4901)
        XCTAssertEqual(actions.last?.id, 5000)
        XCTAssertEqual(index.snapshot.total, 5000)
    }

    func testExitedProcessKeepsActionsAfterUnrelatedTrafficAndPIDReuse() throws {
        let index = ActivityIndex()
        let events = [
            line(parent, "\"fork\":{\"child\":\(child)}"),
            line(child, #""open":{"file":{"path":"/tmp/old.txt"}}"#),
            line(child, #""exit":{"stat":0}"#)
        ]
        index.feed(Data((events.joined(separator: "\n") + "\n").utf8))
        let prior = try XCTUnwrap(index.snapshot.processes.values.first { $0.exited })
        let unrelated = line(parent, #""write":{}"#) + "\n"
        index.feed(Data(String(repeating: unrelated, count: 50_001).utf8))
        index.feed(Data(line(exe, #""write":{}"#).utf8), final: true)
        let snapshot = index.snapshot
        let reused = try XCTUnwrap(snapshot.processes.values.first { $0.pid == prior.pid && !$0.exited })
        XCTAssertNotEqual(prior.id, reused.id)
        XCTAssertEqual(snapshot.processes[prior.id]?.count, 2)
        XCTAssertEqual(snapshot.actions[prior.id]?.map(\.kind), ["open", "exit"])
        XCTAssertEqual(snapshot.actions[prior.id]?.first?.target, "/tmp/old.txt")
        XCTAssertEqual(snapshot.actions[reused.id]?.map(\.kind), ["write"])
    }

    func testSharedBudgetTrimsBusyOwnersAndPreservesShortExitedHistories() throws {
        let index = ActivityIndex(limit: 10, perProcessLimit: 8)
        let older = [line(child, #""open":{}"#), line(child, #""exit":{"stat":0}"#)]
        index.feed(Data((older.joined(separator: "\n") + "\n").utf8))
        let before = index.snapshot
        let exited = try XCTUnwrap(before.processes.values.first { $0.exited })
        let traffic = line(parent, #""write":{}"#) + "\n" + line(exe, #""close":{}"#) + "\n"
        index.feed(Data(String(repeating: traffic, count: 100).utf8))
        let after = index.snapshot
        XCTAssertEqual(before.actions[exited.id]?.map(\.id), [1, 2])
        XCTAssertEqual(after.actions[exited.id]?.map(\.id), [1, 2])
        XCTAssertEqual(after.actions.values.map(\.count).sorted(), [2, 4, 4])
        XCTAssertEqual(after.actions.values.flatMap { $0.map(\.id) }.sorted(), [1, 2] + Array(195...202))
        for row in after.processes.values {
            XCTAssertEqual(row.retainedCount, after.actions[row.id]?.count)
        }
        XCTAssertEqual(after.total, 202)
    }

    func testOnlyRecentRowsOfVeryBusyProcessAreRetainedWhenItExits() throws {
        let index = ActivityIndex(limit: 8, perProcessLimit: 3)
        let writes = String(repeating: line(parent, #""write":{}"#) + "\n", count: 12)
        index.feed(Data((writes + line(parent, #""exit":{"stat":0}"#)).utf8), final: true)
        let process = try XCTUnwrap(index.snapshot.processes.values.first)
        XCTAssertTrue(process.exited)
        XCTAssertEqual(process.count, 13)
        XCTAssertEqual(process.retainedCount, 3)
        XCTAssertEqual(index.snapshot.actions[process.id]?.map(\.id), [11, 12, 13])
        XCTAssertEqual(index.snapshot.actions[process.id]?.last?.kind, "exit")
    }
}
