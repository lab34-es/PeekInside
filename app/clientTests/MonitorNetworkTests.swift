import SwiftUI
import XCTest
import Contracts
import Host
import ConnectionsHost
import ProcessListUI

final class MonitorNetworkTests: XCTestCase {
    @MainActor func testLiveSocketTab() async throws {
        let app = MonitorFixture()
        defer { app.close() }
        let session = app.session
        try await app.waitUntil { !descendants(NSSegmentedControl.self, in: app.view).isEmpty }
        try await app.choose(2, of: 4)
        try await app.waitUntil { session.socketSample != nil }
        XCTAssertTrue(session.observingConnections)
        let first = session.socketSample
        session.refreshConnections()
        try await app.waitUntil { session.socketSample != first }
        session.pauseConnections()
        try await app.choose(1, of: 2)
        let table = try app.table(with: "Remote")
        if session.totalConnections == 0 { throw XCTSkip("No live network activity on this Mac") }
        XCTAssertEqual(table.numberOfRows, session.totalConnections)
    }

    @MainActor func testSwitchFromAllToSelectedAndIncludeChild() async throws {
        let app = MonitorFixture()
        defer { app.close() }
        let root = ProcessRow(.init(pid: 515, path: "/Applications/Example.app/Contents/MacOS/Example"))
        var helper = ProcessRow(.init(pid: 516, parentPID: 515, path: "/usr/bin/helper"))
        helper.parent = root.id
        let other = ProcessRow(.init(pid: 530, path: "/bin/tool"))
        let idle = ProcessRow(.init(pid: 531, path: "/bin/unused"))
        let data = [helper, other].map {
            ConnectionRow(process: $0, transport: .tcp, direction: .outbound,
                          local: NetworkEndpoint("192.0.2.11", port: 34567),
                          remote: NetworkEndpoint("198.51.100.20", port: 443),
                          state: .active, time: Date(), source: .socket)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".esconnections")
        defer { try? FileManager.default.removeItem(at: url) }
        try ConnectionArchive(root: root.id, processes: [root, helper, other, idle], connections: data).write(to: url)
        try await app.open(url)
        XCTAssertFalse(app.session.observingConnections)
        XCTAssertEqual(try app.picker(2).selectedSegment, 1)
        XCTAssertEqual(try app.table(with: "Remote").numberOfRows, 2)
        try await app.choose(0, of: 2)
        XCTAssertEqual(try app.table(with: "Remote").numberOfRows, 1)
        let childToggle = try XCTUnwrap(descendants(NSSwitch.self, in: app.view).first)
        XCTAssertEqual(childToggle.state, .on)
        childToggle.performClick(nil)
        try await app.settle()
        XCTAssertEqual(try app.table(with: "Remote").numberOfRows, 0)
        try await app.choose(1, of: 2)
        XCTAssertEqual(try app.table(with: "Remote").numberOfRows, 2)
        XCTAssertEqual(app.session.connectionCounts(includeSubprocesses: false).count, 2)
        XCTAssertEqual(app.session.connectionCounts(includeSubprocesses: true)[root.id], 1)
        XCTAssertEqual(app.session.connectionCounts(includeSubprocesses: true).count, 3)
        let export = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".esconnections")
        defer { try? FileManager.default.removeItem(at: export) }
        app.session.saveConnections(export, root: root.id, ids: Array(app.session.data.processes.keys), allProcesses: true)
        try await app.waitUntil { !app.session.savingConnections }
        XCTAssertNil(app.session.problem)
        let reopened = try ConnectionArchive.read(from: export)
        XCTAssertEqual(Set(reopened.processes.map(\.id)), [root.id, helper.id, other.id])
        XCTAssertEqual(Set(reopened.connections.map(\.id)), Set(data.map(\.id)))
        try await app.selectProcess(at: 2) // Section, Example, helper, tool
        XCTAssertEqual(try app.picker(2).selectedSegment, 0)
        XCTAssertEqual(try app.table(with: "Remote").numberOfRows, 1)
    }

    @MainActor func testSidebarFiltersNetworkAndActionsIndependently() async throws {
        _ = NSApplication.shared
        var root = ProcessRow(.init(pid: 1))
        root.count = 1
        let child = ProcessRow(.init(pid: 2))
        let peer = ProcessRow(.init(pid: 3))
        func sidebar(_ counts: [UUID: Int]?, activeOnly: Bool) -> ProcessList {
            ProcessList(rows: [root, child, peer], apps: [:], selected: .constant(nil), query: .constant(""),
                        activeOnly: .constant(activeOnly), connectionCounts: counts)
        }
        let counts = [child.id: 1, peer.id: 3]
        let host = NSHostingController(rootView: sidebar(counts, activeOnly: false))
        let window = NSWindow(contentViewController: host)
        defer { window.orderOut(nil) }
        window.setContentSize(NSSize(width: 268, height: 350))
        func rows() async throws -> Int {
            try await Task.sleep(for: .milliseconds(180))
            host.view.layoutSubtreeIfNeeded()
            return try XCTUnwrap(descendants(NSTableView.self, in: host.view).first).numberOfRows
        }
        let all = try await rows()
        host.rootView = sidebar(counts, activeOnly: true)
        let network = try await rows()
        XCTAssertEqual(network, all - 1)
        host.rootView = sidebar(nil, activeOnly: true)
        let actions = try await rows()
        XCTAssertEqual(actions, all - 2)
    }
}
