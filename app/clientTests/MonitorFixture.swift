import SwiftUI
import XCTest
import Contracts
import Host
@testable import PeekInside

@MainActor
func descendants<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
    var result: [T] = []
    if let match = root as? T { result.append(match) }
    for child in root.subviews { result.append(contentsOf: descendants(type, in: child)) }
    return result
}

// Mount the actual app view and use its native controls, without opening a
// visible window, starting a privileged capture, or sending global input.
@MainActor
final class MonitorFixture {
    let session: Session
    let inspector: FileInspector
    let window: NSWindow
    let view: NSView

    init() {
        _ = NSApplication.shared
        session = Session()
        let inspector = FileInspector()
        self.inspector = inspector
        let controller = NSHostingController(rootView: Monitor(session: session, scope: .constant(.standard), inspector: inspector)
            .frame(minWidth: 910, minHeight: 510).background(Color(nsColor: .windowBackgroundColor)))
        window = NSWindow(contentViewController: controller)
        window.setContentSize(NSSize(width: 1130, height: 730))
        view = controller.view
    }

    func close() {
        session.pauseConnections()
        window.orderOut(nil)
    }

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(150))
        view.layoutSubtreeIfNeeded()
    }

    func waitUntil(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        repeat { try await settle() } while !ready() && ContinuousClock.now < deadline
        XCTAssertTrue(ready())
    }

    func open(_ url: URL) async throws {
        try await settle()
        session.open(url)
        try await waitUntil { !session.mode.busy }
        XCTAssertNil(session.problem)
        XCTAssertEqual(session.mode, .file(url.lastPathComponent))
        try await settle()
    }

    func table(with column: String) throws -> NSTableView {
        try XCTUnwrap(descendants(NSTableView.self, in: view).first {
            $0.tableColumns.contains { $0.title == column }
        })
    }

    func picker(_ count: Int) throws -> NSSegmentedControl {
        try XCTUnwrap(descendants(NSSegmentedControl.self, in: view).first { $0.segmentCount == count })
    }

    func choose(_ segment: Int, of count: Int) async throws {
        let control = try picker(count)
        control.selectedSegment = segment
        XCTAssertTrue(control.sendAction(control.action, to: control.target))
        try await settle()
    }

    func selectProcess(at index: Int) async throws {
        let list = try XCTUnwrap(descendants(NSTableView.self, in: view).first { $0.numberOfColumns == 1 })
        XCTAssertLessThan(index, list.numberOfRows)
        list.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        try await settle()
    }
}
