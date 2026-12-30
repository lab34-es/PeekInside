import Contracts
import XCTest
@testable import Host

private final class SimulatedStream: CaptureStream {
    var chunks: [Data]
    let diagnostic: String
    init(_ chunks: [String], diagnostic: String = "") {
        self.chunks = chunks.map { Data($0.utf8) }
        self.diagnostic = diagnostic
    }
    func connect() throws {}
    func read() throws -> Data? { chunks.isEmpty ? nil : chunks.removeFirst() }
}

final class CaptureSetupTests: XCTestCase {
    @MainActor
    private func waitForResult(_ session: Session) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while session.mode.busy && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(session.mode.busy)
    }

    @MainActor
    func testDeniedCaptureKeepsSavedLogAndCanRetry() async throws {
        let session = Session { scope in
            if scope == .processes {
                return SimulatedStream([], diagnostic: "ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED\n")
            }
            return SimulatedStream([#"{"process":{"audit_token":{"pid":555}},"event":{"write":{}}}"#])
        }
        let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("features/Activity/fixtures/touch.jsonl")
        session.open(example)
        try await waitForResult(session)
        XCTAssertEqual(session.mode, .file("touch.jsonl"))
        session.start(.processes)
        try await waitForResult(session)
        XCTAssertEqual(session.captureSetup, .retry)
        XCTAssertNil(session.problem)
        XCTAssertEqual(session.mode, .file("touch.jsonl"))
        XCTAssertEqual(session.data.total, 4)

        session.captureSetup = nil
        session.start(.standard)
        try await waitForResult(session)
        XCTAssertNil(session.captureSetup)
        XCTAssertNil(session.problem)
        XCTAssertEqual(session.mode, .stopped)
        XCTAssertEqual(session.data.total, 1)
    }

    @MainActor
    func testCancelAndManualGuideNeverStartCapture() async throws {
        let session = Session { _ in throw CancellationError() }
        session.showCaptureSetup()
        XCTAssertEqual(session.captureSetup, .manual)
        session.start(.standard)
        XCTAssertEqual(session.mode, .browsing)
        session.captureSetup = nil
        session.start(.standard)
        try await waitForResult(session)
        XCTAssertNil(session.captureSetup)
        XCTAssertNil(session.problem)
        XCTAssertEqual(session.mode, .browsing)
    }

    @MainActor
    func testOtherCaptureFailureDoesNotShowAccessGuide() async throws {
        let session = Session { _ in SimulatedStream([], diagnostic: "ES_NEW_CLIENT_RESULT_ERR_TOO_MANY_CLIENTS") }
        session.start(.standard)
        try await waitForResult(session)
        XCTAssertNil(session.captureSetup)
        XCTAssertEqual(session.problem, "ES_NEW_CLIENT_RESULT_ERR_TOO_MANY_CLIENTS")
        XCTAssertEqual(session.mode, .browsing)
    }

    @MainActor
    func testSilentExitReturnsToBrowserWithoutSetup() async throws {
        let session = Session { _ in SimulatedStream([]) }
        session.start(.expanded)
        try await waitForResult(session)
        XCTAssertTrue(session.problem?.contains("before sending any events") == true)
        XCTAssertNil(session.captureSetup)
        XCTAssertFalse(session.accessDenied)
        XCTAssertEqual(session.mode, .browsing)
    }

    @MainActor
    func testRepeatedDenialDoesNotReopenSheet() async throws {
        let session = Session { _ in
            SimulatedStream([], diagnostic: "ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED\nPEEKINSIDE_RECORDER_EXIT=1")
        }
        session.start(.standard)
        try await waitForResult(session)
        XCTAssertTrue(session.accessDenied)
        XCTAssertEqual(session.captureSetup, .retry)
        session.captureSetup = nil
        session.start(.standard)
        try await waitForResult(session)
        XCTAssertTrue(session.accessDenied)
        XCTAssertNil(session.captureSetup)
        XCTAssertNil(session.problem)
        session.showCaptureSetup()
        XCTAssertEqual(session.captureSetup, .retry)
    }

    @MainActor
    func testEventContentsCannotOpenSetup() async throws {
        let session = Session { _ in SimulatedStream(["ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED\n"]) }
        session.start(.standard)
        try await waitForResult(session)
        XCTAssertNil(session.captureSetup)
        XCTAssertFalse(session.accessDenied)
    }
}
