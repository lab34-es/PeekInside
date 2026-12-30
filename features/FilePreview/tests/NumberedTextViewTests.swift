import AppKit
import SwiftUI
import XCTest
import Contracts
@testable import FilePreviewHost
@testable import FilePreviewUI

final class NumberedTextViewTests: XCTestCase {
    @MainActor func testEditorSelectionWrapScrollAndFind() async throws {
        _ = NSApplication.shared
        let contents = String(repeating: "abc def ghi jkl mno pqr stu vwx yz 0123456789\n", count: 100)
        let input = Data(contents.utf8)
        let page = try PreviewDecoder.decode(input, from: .init(), size: Int64(input.count)).page
        var position = TextPosition(line: 1, column: 1)
        func editor(_ wrap: Bool, find: Int = 0) -> NumberedTextView {
            NumberedTextView(page: page, wrap: wrap, findRequest: find,
                             position: Binding(get: { position }, set: { position = $0 }))
        }

        let host = NSHostingController(rootView: editor(true))
        let window = NSWindow(contentViewController: host)
        defer { window.orderOut(nil) }
        window.setContentSize(NSSize(width: 290, height: 380))
        func settle() async throws {
            try await Task.sleep(for: .milliseconds(130))
            host.view.layoutSubtreeIfNeeded()
        }
        try await settle()
        func scroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews { if let match = scroll(child) { return match } }
            return nil
        }
        let container = try XCTUnwrap(scroll(host.view))
        let text = try XCTUnwrap(container.documentView as? NSTextView)
        XCTAssertTrue(container.verticalRulerView is LineNumberRuler)
        XCTAssertTrue(text.usesFindBar)
        XCTAssertTrue(text.textContainer?.widthTracksTextView == true)
        XCTAssertFalse(container.hasHorizontalScroller)
        let selected = NSRange(location: page.lineStarts[50] + 4, length: 3)
        text.setSelectedRange(selected)
        text.scrollRangeToVisible(selected)
        try await settle()
        XCTAssertEqual(position, TextPosition(line: 51, column: 5))
        XCTAssertGreaterThan(container.contentView.bounds.origin.y, 0)
        host.rootView = editor(false)
        try await settle()
        XCTAssertTrue(container.hasHorizontalScroller)
        XCTAssertTrue(text.isHorizontallyResizable)
        XCTAssertGreaterThan(text.frame.width, container.contentSize.width)
        XCTAssertEqual(text.selectedRange(), selected)
        host.rootView = editor(true)
        try await settle()
        XCTAssertLessThanOrEqual(try XCTUnwrap(text.textContainer).containerSize.width, 290)
        XCTAssertEqual(text.string, contents)
        host.rootView = editor(true, find: 1)
        try await settle()
        XCTAssertTrue(container.isFindBarVisible)
    }
}
