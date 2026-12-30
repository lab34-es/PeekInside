import XCTest
import Contracts
@testable import Host

private final class StagedCapture: CaptureStream, @unchecked Sendable {
    let resume = DispatchSemaphore(value: 0)
    let awaitingSecondBatch = XCTestExpectation(description: "Reader requested the next capture batch")
    let diagnostic = ""
    private var batch = 0 // Accessed only by the single capture reader.
    private let events: [Data]

    init(_ first: String, _ last: String) {
        events = [first, last].map { Data(($0 + "\n").utf8) }
    }
    func connect() async throws {}
    func read() throws -> Data? {
        guard batch < events.count else { return nil }
        defer { batch += 1 }
        if batch == 1 {
            awaitingSecondBatch.fulfill()
            guard resume.wait(timeout: .now() + 10) == .success else { return nil }
        }
        return events[batch]
    }
}

final class SubprocessHistoryTests: XCTestCase {
    @MainActor
    func testCombinedHistoryUpdatesWhenNewDescendantsArriveDuringCapture() async throws {
        let feed = StagedCapture(#"{"process":{"pid":2000200},"event":{"fork":{"child":{"pid":2000201}}}}"#, """
        {"process":{"pid":2000201},"event":{"fork":{"child":{"pid":2000202}}}}
        {"process":{"pid":2000202},"event":{"write":{"target":{"path":"/tmp/new"}}}}
        """)
        let session = Session { _ in feed }
        session.start(.standard)
        defer { feed.resume.signal() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while session.mode == .authorizing && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.mode, .recording)
        let root = try XCTUnwrap(session.data.processes.values.first { $0.pid == 2000200 })
        let first = session.actionHistory(for: root.id, includeSubprocesses: true)
        XCTAssertEqual(first.events.map(\.kind), ["fork"])
        feed.resume.signal()
        while session.mode.busy && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.mode, .stopped)
        let updated = session.actionHistory(for: root.id, includeSubprocesses: true)
        XCTAssertEqual(updated.events.map(\.kind), ["fork", "fork", "write"])
        XCTAssertEqual(updated.events.last?.pid, 2000202)
        XCTAssertEqual(session.actionHistory(for: root.id, includeSubprocesses: false).total, 1)
    }

    @MainActor
    func testStopKeepsExitedChildInDirectAndCombinedHistoryAfterLastBatch() async throws {
        let first = """
        {"process":{"pid":2000200},"event":{"fork":{"child":{"pid":2000201}}}}
        {"process":{"pid":2000201},"event":{"open":{"file":{"path":"/tmp/example"}}}}
        {"process":{"pid":2000201},"event":{"exit":{"stat":0}}}
        """
        let other = #"{"process":{"pid":2000202},"event":{"write":{}}}"#
        let feed = StagedCapture(first, String(repeating: other + "\n", count: 50_001))
        let session = Session { _ in feed }
        session.start(.standard)
        defer { feed.resume.signal() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        await fulfillment(of: [feed.awaitingSecondBatch], timeout: 5)
        XCTAssertEqual(session.mode, .recording)
        let child = try XCTUnwrap(session.data.processes.values.first { $0.pid == 2000201 })
        let parent = try XCTUnwrap(child.parent)
        XCTAssertTrue(child.exited)
        XCTAssertEqual(session.actionHistory(for: parent, includeSubprocesses: true).events.map(\.id), [1, 2, 3])
        session.stop()
        feed.resume.signal()
        while session.data.total < 50_004 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.data.total, 50_004)
        XCTAssertEqual(session.mode, .stopped)
        XCTAssertFalse(session.observingConnections)
        let direct = session.actionHistory(for: child.id, includeSubprocesses: false)
        XCTAssertEqual(direct.events.map(\.kind), ["open", "exit"])
        XCTAssertEqual(direct.events.count, direct.total)
        XCTAssertEqual(session.actionHistory(for: parent, includeSubprocesses: true).events.map(\.id), [1, 2, 3])
    }

    @MainActor
    func testImportAndSwitchBetweenProcessAndSubtree() async throws {
        let session = Session()
        let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("features/Actions/fixtures/subprocesses.jsonl")
        session.open(example)
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while session.mode.busy && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.mode, .file("subprocesses.jsonl"))
        XCTAssertEqual(session.data.total, 18)
        XCTAssertEqual(session.data.skipped, 0)
        let processes = session.data.processes.values
        let shell = try XCTUnwrap(processes.first { $0.pid == 200 })
        let compiler = try XCTUnwrap(processes.first { $0.pid == 202 })
        let linker = try XCTUnwrap(processes.first { $0.name == "ld" })
        XCTAssertTrue(linker.exited)
        XCTAssertEqual(processes.filter { $0.pid == linker.pid }.count, 2)

        let direct = session.actionHistory(for: shell.id, includeSubprocesses: false)
        XCTAssertEqual(direct.events.map(\.id), [1, 2, 13, 16, 18])
        XCTAssertEqual(direct.total, 5)
        let all = session.actionHistory(for: shell.id, includeSubprocesses: true)
        XCTAssertEqual(all.events.map(\.id), (1...18).filter { $0 != 6 && $0 != 17 })
        XCTAssertEqual(all.total, 16)
        XCTAssertEqual(all.events.first { $0.id == 4 }?.related, compiler.id)
        XCTAssertEqual(all.events.first { $0.id == 9 }?.processID, linker.id)
        XCTAssertEqual(all.events.first { $0.id == 9 }?.processName, "ld")
        let branch = session.actionHistory(for: compiler.id, includeSubprocesses: true)
        XCTAssertEqual(branch.events.map(\.id), [4, 5, 7, 8, 9, 10, 11])
        XCTAssertEqual(branch.total, 7)
        let restored = session.actionHistory(for: shell.id, includeSubprocesses: false)
        XCTAssertEqual(restored.events.map(\.id), direct.events.map(\.id))
    }
}
