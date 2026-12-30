import XCTest
import Contracts
@testable import Host

final class ConnectionSessionTests: XCTestCase {
    @MainActor
    func testExportAndReopenFromSessionKeepsRootAndStaysOffline() async throws {
        let session = Session()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while session.data.processes.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let root = try XCTUnwrap(session.data.processes.values.first { $0.pid == Int(getpid()) })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".esconnections")
        defer { try? FileManager.default.removeItem(at: url) }
        session.saveConnections(url, root: root.id, ids: [root.id])
        while session.savingConnections, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(session.problem)
        session.open(url)
        while session.mode.busy, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(session.problem)
        XCTAssertEqual(session.mode, .file(url.lastPathComponent))
        XCTAssertEqual(session.networkArchiveRoot, root.id)
        XCTAssertEqual(session.data.processes.count, 1)
        XCTAssertEqual(session.data.processes[root.id]?.name, root.name)
        session.observeConnections()
        XCTAssertFalse(session.observingConnections)
        XCTAssertNil(session.socketSample)
        XCTAssertEqual(session.data.total, 0)
    }
}
