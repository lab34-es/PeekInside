import SwiftUI
import XCTest
import Contracts
import Host

final class MonitorActionTests: XCTestCase {
    @MainActor func testInspectExitedChildFromSubprocesses() async throws {
        let app = MonitorFixture()
        defer { app.close() }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("features/Activity/fixtures/touch.jsonl")
        try await app.open(url)
        try await app.selectProcess(at: 2) // Section, touch, zsh
        try await app.choose(1, of: 4)
        let children = try app.table(with: "Actions")
        XCTAssertEqual(children.numberOfRows, 1)
        let cell = try XCTUnwrap(children.view(atColumn: 3, row: 0, makeIfNecessary: true))
        let actions = try XCTUnwrap(descendants(NSButton.self, in: cell).first)
        actions.performClick(nil)
        try await app.settle()
        XCTAssertEqual(try app.picker(4).selectedSegment, 0)
        XCTAssertEqual(try app.table(with: "Action").numberOfRows, 3)
    }

    @MainActor func testSelectExitedProcessAfterMoreThanFiftyThousandOtherActions() async throws {
        let app = MonitorFixture()
        defer { app.close() }
        let child = """
        {"process":{"pid":21,"executable":{"path":"/bin/abc"}},"event":{"open":{"file":{"path":"/tmp/example"}}}}
        {"process":{"pid":21},"event":{"exit":{"stat":0}}}
        """
        let busy = #"{"process":{"pid":22,"executable":{"path":"/bin/busy"}},"event":{"write":{}}}"#
        let log = child + "\n" + String(repeating: busy + "\n", count: 50_001)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(log.utf8).write(to: url)
        try await app.open(url)
        XCTAssertEqual(app.session.data.total, 50_003)
        XCTAssertEqual(try app.table(with: "Action").numberOfRows, 50_000)
        try await app.selectProcess(at: 1) // Section, abc (exited), busy
        let exited = try XCTUnwrap(app.session.data.processes.values.first { $0.exited })
        XCTAssertEqual(exited.count, 2)
        XCTAssertEqual(try app.picker(4).selectedSegment, 0)
        XCTAssertEqual(try app.table(with: "Action").numberOfRows, exited.count)
        XCTAssertEqual(app.session.actionHistory(for: exited.id, includeSubprocesses: false).events.map(\.kind),
                       ["open", "exit"])
    }
}
