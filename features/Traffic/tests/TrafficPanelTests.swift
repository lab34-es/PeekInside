import XCTest
import SwiftUI
import Contracts
@testable import TrafficUI

@MainActor
final class TrafficPanelTests: XCTestCase {
    func testInspectorExplainsZeroBytesUsingResponseContext() throws {
        let empty = try JSONDecoder().decode(TrafficMessage.self, from: Data("""
        {"headers":["etag: abc"],"size":0,"truncated":false}
        """.utf8))
        XCTAssertTrue(empty.inspectorText(hex: false, responseTo: "GET", status: 304).contains("304 Not Modified"))
        XCTAssertTrue(empty.inspectorText(hex: true, responseTo: "HEAD", status: 200).contains("headers only"))
        XCTAssertTrue(empty.inspectorText(hex: false, responseTo: "POST", status: 204).contains("HTTP 204"))
        XCTAssertTrue(empty.inspectorText(hex: false, responseTo: "GET", status: 200).contains("0 bytes"))
        XCTAssertTrue(empty.inspectorText(hex: false).contains("No request body"))
        let unavailable = try JSONDecoder().decode(TrafficMessage.self, from: Data("""
        {"headers":[],"size":null,"truncated":false}
        """.utf8))
        XCTAssertTrue(unavailable.inspectorText(hex: false, responseTo: "GET", status: 200).contains("streamed"))
    }

    func testTextUsesDecodedHTMLAndHexUsesWireBytes() throws {
        let data = Data("""
        {"headers":["content-encoding: br"],"body":"AP8=","size":2,"truncated":false,
         "decodedBody":"PGgxPkhlbGxvPC9oMT4=","decodedTruncated":false}
        """.utf8)
        let part = try JSONDecoder().decode(TrafficMessage.self, from: data)
        XCTAssertEqual(part.inspectorText(hex: false), "content-encoding: br\n\n<h1>Hello</h1>")
        XCTAssertEqual(part.inspectorText(hex: true), "content-encoding: br\n\n00 FF")
    }

    func testTruncationInMultibyteCharacterKeepsReadableText() throws {
        let data = Data("""
        {"headers":[],"body":"AP8=","size":2,"truncated":false,
         "decodedBody":"aGnigA==","decodedTruncated":true}
        """.utf8)
        let part = try JSONDecoder().decode(TrafficMessage.self, from: data)
        XCTAssertTrue(part.inspectorText(hex: false).contains("hi\n… Preview limited"))
        XCTAssertFalse(part.inspectorText(hex: true).contains("limited"))
    }

    private func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews {
            if let table = table(in: child) { return table }
        }
        return nil
    }

    func testTrafficShowsOnlySelectedInstanceDuringAndAfterCapture() throws {
        let root = ProcessRow(.init(pid: 200))
        var child = ProcessRow(.init(pid: 201))
        child.parent = root.id
        var grandchild = ProcessRow(.init(pid: 202))
        grandchild.parent = child.id
        grandchild.exited = true
        var sibling = ProcessRow(.init(pid: 203))
        sibling.parent = root.id
        let replacement = ProcessRow(.init(pid: 202))
        let owners = [root, child, grandchild, sibling]
        let event = try JSONDecoder().decode(TrafficEvent.self, from: Data("""
        {"time":1,"duration":0.1,"method":"GET","url":"https://example.test/","version":"HTTP/2"}
        """.utf8))
        var state = TrafficState()
        state.transactions = owners.map { TrafficTransaction(process: $0, event: event) }
        func visible(_ row: ProcessRow) -> [UUID] {
            state.scoped(to: row.id).transactions.map(\.owner)
        }
        XCTAssertEqual(visible(root), [root.id])
        state.active = true
        XCTAssertEqual(visible(child), [child.id])
        XCTAssertEqual(visible(sibling), [sibling.id])
        XCTAssertTrue(visible(replacement).isEmpty)
        state.active = false
        XCTAssertEqual(visible(grandchild), [grandchild.id])
        XCTAssertEqual(visible(root), [root.id])
        XCTAssertEqual(state.transactions.map(\.owner), owners.map(\.id))
    }

    func testBrowserIncludesOnlyItsOwnBundledHelpers() async throws {
        let bundle = "/Applications/Google Chrome.app/Contents/"
        let browser = ProcessRow(.init(pid: 100, path: bundle + "MacOS/Google Chrome"))
        let otherBrowser = ProcessRow(browser.info)
        let helperPath = bundle + "Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        var helper = ProcessRow(.init(pid: 101, path: helperPath))
        helper.parent = browser.id
        var network = ProcessRow(.init(pid: 102, path: helperPath))
        network.parent = helper.id
        network.exited = true
        var unrelated = ProcessRow(.init(pid: 103, path: "/usr/bin/curl"))
        unrelated.parent = browser.id
        var replacement = ProcessRow(network.info)
        replacement.parent = otherBrowser.id
        var snapshot = Snapshot()
        let processes = [browser, otherBrowser, helper, network, unrelated, replacement]
        for process in processes { snapshot.processes[process.id] = process }
        let helpers = snapshot.trafficHelpers(for: browser)
        XCTAssertEqual(helpers, [helper.id, network.id])
        XCTAssertEqual(snapshot.trafficHelpers(for: otherBrowser), [replacement.id])
        XCTAssertTrue(snapshot.trafficHelpers(for: unrelated).isEmpty)
        let event = try JSONDecoder().decode(TrafficEvent.self, from: Data("""
        {"time":1,"duration":0.1,"method":"GET","url":"https://example.test/","version":"HTTP/2"}
        """.utf8))
        var state = TrafficState()
        state.transactions = [network, unrelated, replacement].map { TrafficTransaction(process: $0, event: event) }
        XCTAssertEqual(state.scoped(to: browser.id, helpers: helpers).transactions.map(\.owner), [network.id])
        XCTAssertTrue(state.scoped(to: browser.id).transactions.isEmpty)
        XCTAssertEqual(state.scoped(to: network.id).transactions.map(\.owner), [network.id])

        struct BrowserPanel: View {
            let state: TrafficState
            let row: ProcessRow
            let snapshot: Snapshot
            @State private var includeHelpers = true
            var body: some View {
                TrafficPanel(state, row: row, snapshot: snapshot, includeHelpers: $includeHelpers,
                             live: true, query: "", configure: { _ in }, start: { _ in },
                             stop: {}, clear: {}, open: { _ in })
            }
        }
        _ = NSApplication.shared
        let controller = NSHostingController(rootView: BrowserPanel(state: state, row: browser, snapshot: snapshot))
        let window = NSWindow(contentViewController: controller)
        defer { window.orderOut(nil) }
        window.setContentSize(NSSize(width: 625, height: 330))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(table(in: controller.view)?.numberOfRows, 1)
        func helperToggle(in view: NSView) -> NSSwitch? {
            if let toggle = view as? NSSwitch { return toggle }
            for child in view.subviews {
                if let toggle = helperToggle(in: child) { return toggle }
            }
            return nil
        }
        let toggle = try XCTUnwrap(helperToggle(in: controller.view))
        toggle.performClick(nil)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(table(in: controller.view))
        toggle.performClick(nil)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(table(in: controller.view)?.numberOfRows, 1)
    }

    func testNativeRequestTableAndFilters() async throws {
        _ = NSApplication.shared
        let process = ProcessRow(.init(pid: 200, path: "/bin/example"))
        let data = Data("""
        {"time":1740000000,"duration":0.1,"method":"GET","url":"https://example.test/items","status":200,"version":"HTTP/2",
         "response":{"headers":["Content-Type: application/json"],"size":2,"body":"e30=","truncated":false}}
        """.utf8)
        let event = try JSONDecoder().decode(TrafficEvent.self, from: data)
        var state = TrafficState()
        let other = ProcessRow(.init(pid: 201, path: "/bin/other"))
        let otherEvent = try JSONDecoder().decode(TrafficEvent.self, from: Data("""
        {"time":1740000001,"duration":0.2,"method":"GET","url":"https://other.test/","status":204,"version":"HTTP/2"}
        """.utf8))
        state.active = true
        state.ready = true
        state.monitored = [process.id, other.id]
        state.transactions = [TrafficTransaction(process: process, event: event),
                              TrafficTransaction(process: other, event: otherEvent)]
        func panel(_ query: String, row: ProcessRow = process) -> TrafficPanel {
            TrafficPanel(state, row: row, snapshot: Snapshot(), includeHelpers: .constant(true),
                         live: true, query: query, configure: { _ in XCTFail() },
                         start: { _ in XCTFail() }, stop: {}, clear: {}, open: { _ in })
        }
        let controller = NSHostingController(rootView: panel("items"))
        let window = NSWindow(contentViewController: controller)
        defer { window.orderOut(nil) }
        window.setContentSize(NSSize(width: 720, height: 410))
        try await Task.sleep(for: .milliseconds(150))
        let list = try XCTUnwrap(table(in: controller.view))
        XCTAssertEqual(list.numberOfRows, 1)
        XCTAssertTrue(list.tableColumns.contains { $0.title == "URL" })
        list.selectRowIndexes([0], byExtendingSelection: false)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(list.selectedRow, 0)
        controller.rootView = panel("items", row: other)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(table(in: controller.view))
        controller.rootView = panel("", row: other)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(table(in: controller.view)?.numberOfRows, 1)
        controller.rootView = panel("")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(table(in: controller.view)?.numberOfRows, 1)
        controller.rootView = panel("other.test")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(table(in: controller.view))
    }
}
