import SwiftUI
import XCTest

final class MonitorBackTests: XCTestCase {
    @MainActor func testBackToSubprocesses() async throws {
        let app = MonitorFixture()
        defer { app.close() }
        app.window.setContentSize(NSSize(width: 910, height: 510))
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("features/Activity/fixtures/touch.jsonl")
        try await app.open(url)
        try await app.selectProcess(at: 2)
        try await app.choose(1, of: 4)
        try await app.selectProcess(at: 1)
        XCTAssertEqual(try app.picker(4).selectedSegment, 0)
        let item = try XCTUnwrap(app.window.toolbar?.visibleItems?.first {
            $0.toolTip == "Back to zsh (415) · Subprocesses (⌘[)"
        })
        XCTAssertTrue(item.isEnabled)
        let shortcut = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: app.window.windowNumber, context: nil,
                                                       characters: "[", charactersIgnoringModifiers: "[",
                                                       isARepeat: false, keyCode: 33))
        XCTAssertTrue(app.window.performKeyEquivalent(with: shortcut))
        try await app.settle()
        XCTAssertEqual(try app.picker(4).selectedSegment, 1)
        XCTAssertEqual(try app.table(with: "Actions").numberOfRows, 1)
    }
}
