import Contracts
import PDFKit
import XCTest

final class MonitorPDFTests: XCTestCase {
    @MainActor func testActionOpensNativePDFAndReturnsToText() async throws {
        let app = MonitorFixture()
        defer { app.close() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("events.jsonl")
        let report = directory.appendingPathComponent("report.data")
        let text = directory.appendingPathComponent("plain.pdf")
        let document = PDFDocument()
        for index in 0..<2 {
            let page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: 430, height: 760), for: .mediaBox)
            document.insert(page, at: index)
        }
        try XCTUnwrap(document.dataRepresentation()).write(to: report)
        try Data("Plain text".utf8).write(to: text)
        let events = try [text, report].map { file in
            let event: [String: Any] = ["process": ["pid": 42, "executable": ["path": "/bin/example"]],
                                        "event": ["open": ["file": ["path": file.path]]]]
            return String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)
        }
        try Data(events.joined(separator: "\n").utf8).write(to: log)
        try await app.open(log)
        func select(_ index: Int) throws {
            try app.table(with: "Action").selectRowIndexes([index], byExtendingSelection: false)
        }
        func canvas() -> NSView? {
            if let viewer = descendants(PDFView.self, in: app.view).first { return viewer }
            return descendants(NSImageView.self, in: app.view).first { $0.accessibilityLabel() == "PDF preview" }
        }
        func editor(_ label: String) -> NSTextView? {
            descendants(NSTextView.self, in: app.view).first { $0.accessibilityLabel() == label }
        }
        try select(0)
        try await app.waitUntil { canvas() != nil }
        let surface = try XCTUnwrap(canvas())
        XCTAssertFalse(app.inspector.canGoForward)
        XCTAssertGreaterThan(surface.visibleRect.width, 200)
        XCTAssertGreaterThan(surface.visibleRect.height, 150)
        XCTAssertNil(editor("File bytes"))
        if let viewer = surface as? PDFView {
            XCTAssertFalse(viewer.acceptsDraggedFiles)
            XCTAssertTrue(viewer.autoScales)
            XCTAssertEqual(viewer.document?.pageCount, 2)
            let page = try XCTUnwrap(viewer.document?.page(at: 0))
            XCTAssertEqual(viewer.currentPage, page)
            let width = viewer.convert(page.bounds(for: .mediaBox), from: page).width
            XCTAssertGreaterThan(width, viewer.bounds.width * 0.8)
            XCTAssertLessThanOrEqual(width, viewer.bounds.width + 1)
            viewer.goToNextPage(nil)
            try await app.waitUntil { viewer.currentPage == viewer.document?.page(at: 1) }
        } else {
            let image = try XCTUnwrap(surface as? NSImageView)
            XCTAssertEqual(image.image?.size, CGSize(width: 430, height: 760))
            XCTAssertLessThanOrEqual(image.bounds.width, image.visibleRect.width + 1)
        }
        app.window.setContentSize(NSSize(width: 910, height: 510))
        try await app.settle()
        XCTAssertTrue(canvas() === surface)
        if let viewer = surface as? PDFView {
            XCTAssertEqual(viewer.currentPage, viewer.document?.page(at: 1))
        } else {
            XCTAssertLessThanOrEqual(surface.bounds.width, surface.visibleRect.width + 1)
        }
        app.inspector.setMode(.hex)
        try await app.waitUntil { canvas() == nil && editor("File bytes") != nil }
        XCTAssertTrue(editor("File bytes")?.string.hasPrefix("25 50 44 46 2D") == true)
        app.inspector.setMode(.automatic)
        try await app.waitUntil { canvas() != nil }
        try select(1)
        try await app.waitUntil { canvas() == nil && editor("File contents")?.string == "Plain text" }
    }
}
