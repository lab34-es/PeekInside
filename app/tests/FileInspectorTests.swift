import XCTest
import Contracts
@testable import Host

final class FileInspectorTests: XCTestCase {
    private func action(for url: URL, id: Int) -> ActionRow {
        ActionRow(id: id, process: ProcessRow(.init(pid: 7)), time: "12:00", kind: "open",
                  target: url.path, detail: "", related: nil, filePath: url.path)
    }

    @MainActor private func ready(_ inspector: FileInspector) async throws -> PreviewPage {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if case .ready(let page) = inspector.preview?.state { return page }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("No preview after five seconds")
        throw CancellationError()
    }

    @MainActor func testSwitchWhileReadingAndCloseCancelsPendingResult() async throws {
        let inspector = FileInspector()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("first.txt")
        let second = directory.appendingPathComponent("second.txt")
        try Data(repeating: 65, count: 5_000_000).write(to: first)
        try Data("Current selection".utf8).write(to: second)
        inspector.select(action(for: first, id: 1))
        try await Task.sleep(for: .milliseconds(5))
        inspector.select(action(for: second, id: 2))
        let page = try await ready(inspector)
        XCTAssertEqual(page.text, "Current selection")
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(inspector.preview?.path, second.path)
        inspector.select(action(for: first, id: 3))
        inspector.close()
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertNil(inspector.preview)
    }

    @MainActor func testNavigateInBothDirectionsAndRecheckFileIdentity() async throws {
        let inspector = FileInspector()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(repeating: 0, count: 40_000).write(to: url)
        inspector.select(action(for: url, id: 1))
        let page = try await ready(inspector)
        XCTAssertTrue(page.binary)
        XCTAssertFalse(inspector.canGoBack)
        XCTAssertTrue(inspector.canGoForward)
        inspector.nextPage()
        let middle = try await ready(inspector)
        XCTAssertEqual(middle.bytes.lowerBound, page.bytes.upperBound)
        inspector.nextPage()
        let end = try await ready(inspector)
        XCTAssertEqual(end.bytes.upperBound, 40_000)
        XCTAssertFalse(inspector.canGoForward)
        XCTAssertTrue(inspector.canGoBack)
        inspector.previousPage()
        let restored = try await ready(inspector)
        XCTAssertEqual(restored.bytes, middle.bytes)
        try Data(repeating: 66, count: 5_000_100).write(to: url, options: .atomic)
        inspector.previousPage()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if case .approval = inspector.preview?.state { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .approval = inspector.preview?.state else { return XCTFail("Expected a new approval") }
        inspector.select(nil)
        XCTAssertNil(inspector.preview)
    }
}
