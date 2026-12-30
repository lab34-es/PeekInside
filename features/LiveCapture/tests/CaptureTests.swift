import XCTest
import Contracts
@testable import LiveCaptureHost

final class CaptureTests: XCTestCase {
    func testScopesSupportedByThisMac() throws {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/eslogger")
        command.arguments = ["--list-events"]
        let output = Pipe()
        command.standardOutput = output
        try command.run()
        let events = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        command.waitUntilExit()
        XCTAssertEqual(command.terminationStatus, 0)
        let processes = ["exec", "fork", "exit", "signal"]
        let files = ["create", "write", "rename", "unlink", "truncate", "link", "chdir", "setmode", "setowner"]
        XCTAssertEqual(Capture.events(.processes), processes)
        XCTAssertEqual(Capture.events(.standard), processes + files)
        XCTAssertEqual(Capture.events(.expanded), processes + files + ["open", "close"])
        for scope in CaptureScope.allCases {
            XCTAssertTrue(Set(Capture.events(scope)).isSubset(of: events.components(separatedBy: .newlines)))
        }
    }

    // Run the production supervisor without authorization. Substitute only
    // the logger and give the process the same bidirectional stdin/stdout.
    private func startSupervisor(_ recorder: String) throws -> (Capture, Process) {
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw POSIXError(.EIO) }
        let child = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
        let app = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        let shell = Capture.supervisor.replacingOccurrences(of: #"/usr/bin/eslogger "$@""#, with: recorder)
        XCTAssertNotEqual(shell, Capture.supervisor)
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/bin/zsh")
        command.arguments = ["-f", "-p", "-c", shell, "capture"] + Capture.events(.standard)
        command.standardInput = child
        command.standardOutput = child
        try command.run()
        try child.close()
        return (Capture(stream: app), command)
    }

    private func drain(_ capture: Capture) throws -> Data {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        var bytes = Data()
        while ContinuousClock.now < deadline {
            guard let next = try capture.read() else { return bytes }
            bytes.append(next)
        }
        throw POSIXError(.ETIMEDOUT)
    }

    func testStopsIdleChildOnDisconnect() throws {
        let command: Process
        do {
            let (capture, supervisor) = try startSupervisor(#"(print -r -- '{"event":{}}'; exec /bin/sleep 5)"#)
            command = supervisor
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            var received = Data()
            while received.isEmpty && ContinuousClock.now < deadline {
                if let bytes = try capture.read() { received.append(bytes) }
            }
            XCTAssertEqual(received, Data("{\"event\":{}}\n".utf8))
        }
        let start = Date()
        command.waitUntilExit()
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testQuickDenialKeepsDiagnosticAndExitCode() throws {
        let (capture, _) = try startSupervisor("(print ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED >&2; exit 7)")
        XCTAssertEqual(try drain(capture), Data())
        XCTAssertTrue(capture.diagnostic.contains("PEEKINSIDE_RECORDER_EXIT=7"))
        XCTAssertEqual(CaptureStartupIssue(diagnostic: capture.diagnostic), .fullDiskAccess)
    }

    func testWarningBeforeEventsIsNotAnAction() throws {
        let (capture, _) = try startSupervisor(#"(print warning >&2; print -r -- '{"event":{}}')"#)
        XCTAssertEqual(try drain(capture), Data("{\"event\":{}}\n".utf8))
        XCTAssertEqual(capture.diagnostic, "")
    }

    func testEventMentioningErrorCodeDoesNotTriggerSetup() throws {
        let (capture, _) = try startSupervisor(
            #"(print -r -- '{"args":["Failed to create ES client: ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED"]}'; exit 0)"#)
        XCTAssertFalse(try drain(capture).isEmpty)
        XCTAssertEqual(capture.diagnostic, "")
    }

    func testSplitStartupFailure() throws {
        let (capture, _) = try startSupervisor(
            "(print -nr -- ES_NEW_CLIENT_RESULT_; /bin/sleep 0.1; print -r -- ERR_NOT_PERMITTED; exit 1)")
        XCTAssertTrue(try drain(capture).isEmpty)
        XCTAssertEqual(CaptureStartupIssue(diagnostic: capture.diagnostic), .fullDiskAccess)
    }
}
