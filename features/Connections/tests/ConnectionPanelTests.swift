import XCTest
import SwiftUI
import Contracts
@testable import ConnectionsUI

final class ConnectionPanelTests: XCTestCase {
    let owner = ProcessRow(.init(pid: 415, path: "/usr/bin/helper"))
    var rows: [ConnectionRow] {
        let local = NetworkEndpoint("192.0.2.11", port: 8510)
        let remote = NetworkEndpoint("198.51.100.20", port: 443)
        return [
            ConnectionRow(process: owner, transport: .tcp, direction: .likelyOutbound, local: local, remote: remote,
                          state: .active, time: Date(), source: .socket),
            ConnectionRow(process: owner, transport: .tcp, direction: .unknown,
                          local: NetworkEndpoint("0.0.0.0", port: 3000), remote: nil,
                          state: .listening, time: Date(), source: .socket),
            ConnectionRow(process: owner, transport: .tcp, direction: .inbound, local: local, remote: remote,
                          hostname: "example.test", state: .closed, time: Date(), source: .flow),
            ConnectionRow(process: owner, transport: .udp, direction: .unknown,
                          local: NetworkEndpoint("::1", port: 54321), remote: nil,
                          state: .bound, time: Date(), source: .socket)
        ]
    }

    func testConnectionFiltersAndSearch() {
        let data = rows
        XCTAssertEqual(data.filter(ConnectionFilter.active.includes).count, 1)
        XCTAssertEqual(data.filter(ConnectionFilter.listening.includes).count, 2)
        XCTAssertEqual(data.filter(ConnectionFilter.external.includes).map(\.localAddress), ["0.0.0.0:3000"])
        XCTAssertEqual(data.filter(ConnectionFilter.closed.includes).count, 1)
        XCTAssertEqual(data.filter { $0.matches("helper") }.count, 4)
        XCTAssertEqual(data.filter { $0.matches("outbound") }.count, 1)
        XCTAssertEqual(data.filter { $0.matches("EXAMPLE") }.count, 1)
        XCTAssertEqual(data.filter { $0.matches("198.51") }.count, 2)
        XCTAssertEqual(data.filter { $0.matches("415") }.count, 4)
        XCTAssertEqual(data.filter { $0.matches("54321") }.first?.localAddress, "[::1]:54321")
        XCTAssertTrue(data[0].copyText.contains("Likely out"))
    }

    @MainActor
    func testNativeConnectionPanel() async throws {
        _ = NSApplication.shared
        let data = rows
        func panel(include: Bool, query: String) -> ConnectionPanel {
            ConnectionPanel(data, root: owner.id, include: include, allProcesses: .constant(false),
                            selectedCount: data.count, total: data.count, query: .constant(query), status: .needsSigning, live: true,
                            running: true, lastSample: Date(), incomplete: 0, dropped: 0, saving: false, plainLog: false,
                            toggle: {}, refresh: {}, configure: {}, save: { _ in }, open: { _ in })
        }
        let host = NSHostingController(rootView: panel(include: true, query: ""))
        let window = NSWindow(contentViewController: host)
        defer { window.orderOut(nil) }
        let steps = [(true, "", 860), (true, "", 510), (false, "example", 680), (false, "no results", 510)]
        for step in steps {
            let (include, query, width) = step
            host.rootView = panel(include: include, query: query)
            window.appearance = NSAppearance(named: width < 600 ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: width, height: 310))
            try await Task.sleep(for: .milliseconds(130))
            host.view.layoutSubtreeIfNeeded()
            var views = [host.view]
            while let view = views.first, !(view is NSTableView) {
                views.removeFirst()
                views.append(contentsOf: view.subviews)
            }
            let table = try XCTUnwrap(views.first as? NSTableView)
            XCTAssertEqual(table.numberOfRows, data.filter { $0.matches(query) }.count)
            XCTAssertEqual(table.tableColumns.contains { $0.title == "Process" }, include)
            XCTAssertLessThanOrEqual(table.rect(ofColumn: table.numberOfColumns - 1).maxX, table.visibleRect.width + 1)
        }
    }
}
