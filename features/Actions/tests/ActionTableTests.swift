import XCTest
import SwiftUI
import Contracts
import ActionsHost
import ActionsUI

final class ActionTableTests: XCTestCase {
    private final class Filters: ObservableObject {
        @Published var include = false
        @Published var query = ""
    }

    private struct Example: View {
        let data: Snapshot
        let root: UUID
        @ObservedObject var filters: Filters
        @State var selected: Int?

        var body: some View {
            let history = ActionTimeline.history(in: data, for: root, includeSubprocesses: filters.include)
            VStack(spacing: 0) {
                ActionControls(actionCount: history.total, subprocessCount: 1, connectionCount: 0, tab: .constant(.actions),
                               includeSubprocesses: $filters.include, filter: $filters.query)
                    .padding(.top, 14)
                Divider()
                ActionTable(history.events, subtreeRoot: filters.include ? root : nil,
                            query: filters.query, emptyMessage: "", selected: $selected, inspect: { _ in }) { _ in }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    @MainActor
    func testNativeColumnsAndRowsChangeWithScopeAndFilter() async throws {
        _ = NSApplication.shared
        var data = Snapshot()
        var root = ProcessRow(.init(pid: 200, path: "/bin/zsh"))
        var child = ProcessRow(.init(pid: 201, path: "/usr/bin/make"))
        root.count = 1
        child.parent = root.id
        child.count = 1
        data.processes = [root.id: root, child.id: child]
        data.actions[root.id] = [ActionRow(id: 1, process: root, time: "12:15:00.002", kind: "fork",
                                          target: "/bin/zsh", detail: "PID 201", related: child.id)]
        data.actions[child.id] = [ActionRow(id: 2, process: child, time: "12:15:00.014", kind: "write",
                                           target: "/tmp/build.log", detail: "Modified", related: nil)]
        let filters = Filters()
        let host = NSHostingController(rootView: Example(data: data, root: root.id, filters: filters))
        let window = NSWindow(contentViewController: host)
        defer { window.orderOut(nil) }

        let steps = [(false, "", 860), (true, "", 860), (true, "make", 510),
                     (false, "", 510), (true, "", 640), (true, "", 860)]
        for (include, query, width) in steps {
            if filters.include != include {
                let toggle = try XCTUnwrap(firstView(of: NSSwitch.self, in: host.view))
                toggle.performClick(nil)
            }
            window.appearance = NSAppearance(named: width < 600 ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: width, height: 310))
            filters.query = query
            try await Task.sleep(for: .milliseconds(80))
            host.view.layoutSubtreeIfNeeded()
            let table = try XCTUnwrap(firstView(of: NSTableView.self, in: host.view))
            XCTAssertEqual(filters.include, include)
            XCTAssertEqual(firstView(of: NSSwitch.self, in: host.view)?.state, include ? .on : .off)
            XCTAssertEqual(table.numberOfColumns, include && width >= 630 ? 5 : 4)
            XCTAssertEqual(table.tableColumns.contains { $0.title == "Process" }, include)
            XCTAssertLessThanOrEqual(table.rect(ofColumn: table.numberOfColumns - 1).maxX,
                                     table.visibleRect.width + 1)
            XCTAssertEqual(table.numberOfRows, include && query.isEmpty ? 2 : 1)
            let filter = try XCTUnwrap(firstView(of: NSSearchField.self, in: host.view))
            XCTAssertEqual(filter.stringValue, query)
            XCTAssertGreaterThanOrEqual(filter.bounds.width, 120)
        }
    }

    @MainActor
    private func firstView<T: NSView>(of type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews {
            if let match = firstView(of: type, in: subview) { return match }
        }
        return nil
    }
}
