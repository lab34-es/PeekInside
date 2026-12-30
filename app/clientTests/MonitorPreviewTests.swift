import SwiftUI
import XCTest
import Contracts
import Host

final class MonitorPreviewTests: XCTestCase {
    @MainActor func testFileContentsDetermineTheEditorAndManualModeIsPerSelection() async throws {
        let app = MonitorFixture()
        defer { app.close() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("capture.jsonl")
        let text = "[12:45] café\n[12:46] Process exited\n"
        let examples: [(String, Data)] = [
            ("output.log", try XCTUnwrap(text.data(using: .utf16LittleEndian))),
            ("no-extension", Data(text.utf8)),
            ("results.bin", Data(text.utf8)),
            ("database.log", Data("SQLite format 3\0".utf8) + Data(repeating: 0, count: 40))
        ]
        let events = try examples.reversed().map { name, bytes in
            let url = directory.appendingPathComponent(name)
            try bytes.write(to: url)
            let event: [String: Any] = ["process": ["pid": 42, "executable": ["path": "/bin/example"]],
                                        "event": ["write": ["target": ["path": url.path]]]]
            return String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)
        }
        try Data(events.joined(separator: "\n").utf8).write(to: log)
        try await app.open(log)
        func checkEditor(binary: Bool, mode: PreviewMode = .automatic) async throws {
            let label = binary ? "File bytes" : "File contents"
            try await app.waitUntil {
                descendants(NSTextView.self, in: app.view).contains { $0.accessibilityLabel() == label }
            }
            let editor = try XCTUnwrap(descendants(NSTextView.self, in: app.view).first { $0.accessibilityLabel() == label })
            XCTAssertEqual(app.inspector.mode, mode)
            XCTAssertGreaterThan(editor.visibleRect.width, 200)
            if !binary && mode == .automatic { XCTAssertEqual(editor.string, text) }
        }
        for index in examples.indices {
            let table = try app.table(with: "Action")
            table.selectRowIndexes([index], byExtendingSelection: false)
            try await app.waitUntil { app.inspector.preview?.path.hasSuffix(examples[index].0) == true }
            try await checkEditor(binary: index == 3)
            if index == 0 {
                app.inspector.setMode(.hex)
                try await checkEditor(binary: true, mode: .hex)
            }
        }
        app.inspector.setMode(.text)
        try await checkEditor(binary: false, mode: .text)
        app.inspector.setMode(.automatic)
        try await checkEditor(binary: true)
    }

    @MainActor func testSelectFileThenNonFileAndSwitchTabs() async throws {
        let app = MonitorFixture()
        defer { app.close() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Examples.swift")
        let log = directory.appendingPathComponent("capture.jsonl")
        let missing = directory.appendingPathComponent("Deleted file.txt")
        let large = directory.appendingPathComponent("Archive.log")
        let contents = """
        import Foundation

        struct Request {
            let path: String
            let modified: Date

            var description: String {
                "Contents of a file at the selected path, as seen on disk today."
            }
        }
        """ + "\n"
        try Data(contents.utf8).write(to: url)
        try Data(repeating: 65, count: 5_000_001).write(to: large)
        let events = try [directory.path, "/dev/null", large.path, missing.path, url.path].map { path in
            let record: [String: Any] = ["process": ["pid": 37, "executable": ["path": "/bin/example"]],
                                         "event": ["open": ["file": ["path": path]]]]
            return String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self)
        }
        try Data(events.joined(separator: "\n").utf8).write(to: log)
        try await app.open(log)
        let view = try XCTUnwrap(app.window.contentView)
        func select(_ index: Int) async throws {
            let actions = try app.table(with: "Action")
            XCTAssertEqual(actions.numberOfRows, events.count)
            actions.selectRowIndexes([index], byExtendingSelection: false)
            try await app.settle()
            try await app.settle()
        }
        func editor() -> NSTextView? {
            descendants(NSTextView.self, in: view).first { $0.accessibilityLabel() == "File contents" }
        }
        try await select(0)
        let text = try XCTUnwrap(editor())
        XCTAssertFalse(text.isEditable)
        XCTAssertTrue(text.isSelectable)
        XCTAssertEqual(text.string, contents)
        XCTAssertTrue(text.enclosingScrollView?.rulersVisible == true)
        XCTAssertGreaterThan(text.visibleRect.width, 200)
        XCTAssertGreaterThan(text.visibleRect.height, 150)
        app.window.appearance = NSAppearance(named: .darkAqua)
        app.window.setContentSize(NSSize(width: 910, height: 510))
        try await app.settle()
        try await app.settle()
        XCTAssertGreaterThan(text.visibleRect.width, 200)
        XCTAssertGreaterThan(text.visibleRect.height, 100)
        let layout = try XCTUnwrap(text.layoutManager)
        var lastY: CGFloat = -1
        let starts = [0] + contents.utf16.enumerated().compactMap { $0.element == 10 ? $0.offset + 1 : nil }
        for line in starts where line < contents.utf16.count {
            let rect = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: line), effectiveRange: nil)
            XCTAssertGreaterThan(rect.minY, lastY)
            lastY = rect.minY
        }
        try await select(1)
        XCTAssertNil(editor())
        guard case .missing = app.inspector.preview?.state else { return XCTFail("Expected missing file") }
        try Data("Restored file".utf8).write(to: missing)
        app.inspector.refresh()
        try await app.waitUntil { editor()?.string == "Restored file" }
        try await select(2)
        XCTAssertNil(editor())
        guard case .approval = app.inspector.preview?.state else { return XCTFail("Expected approval") }
        XCTAssertFalse(app.inspector.canGoForward)
        app.inspector.nextPage()
        guard case .approval = app.inspector.preview?.state else { return XCTFail("Approval bypassed") }
        app.inspector.approve()
        try await app.waitUntil { editor() != nil }
        XCTAssertEqual(editor()?.string.utf8.count, 5_000_001)
        try await select(3)
        XCTAssertNil(editor())
        XCTAssertNil(app.inspector.preview)
        try await select(2)
        guard case .approval = app.inspector.preview?.state else { return XCTFail("Approval persisted") }
        app.inspector.close()
        try await app.settle()
        XCTAssertNil(editor())
        try await select(4)
        XCTAssertNil(editor())
        XCTAssertNil(app.inspector.preview)
        try await select(0)
        XCTAssertEqual(editor()?.string, contents)
        try await app.choose(1, of: 4)
        XCTAssertNil(editor())
        XCTAssertNil(app.inspector.preview)
    }
}
