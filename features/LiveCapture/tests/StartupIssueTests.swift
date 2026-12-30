import XCTest
import LiveCaptureHost

final class StartupIssueTests: XCTestCase {
    func testPermissionDiagnostics() {
        for message in [
            "eslogger: responsible process needs TCC Full Disk Access authorization",
            "eslogger: ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED",
            "full disk access is required\n"
        ] {
            XCTAssertEqual(CaptureStartupIssue(diagnostic: message), .fullDiskAccess)
        }
    }

    func testEmptyOutputAndTimeoutAreNotDenials() {
        for message in ["", "PEEKINSIDE_RECORDER_EXIT=1", "TCC authorization request for kTCCServiceSystemPolicyAllFiles timed out"] {
            guard case .other = CaptureStartupIssue(diagnostic: message) else {
                return XCTFail("Unexpected access guide for \(message)")
            }
        }
    }

    func testOtherErrorsRemainSpecific() {
        for message in [
            "Operation not permitted",
            "ES_NEW_CLIENT_RESULT_ERR_NOT_PRIVILEGED",
            "ES_NEW_CLIENT_RESULT_ERR_NOT_ENTITLED",
            "Invalid event type"
        ] {
            XCTAssertEqual(CaptureStartupIssue(diagnostic: message), .other(message))
        }
    }

    func testEventTextNeverReachesAnAlertOrTriggersSetup() {
        let event = #"{"args":["Full Disk Access","private command"]}"#
        guard case .other(let text) = CaptureStartupIssue(diagnostic: event) else {
            return XCTFail("An event was mistaken for a permission error")
        }
        XCTAssertFalse(text.contains("private command"))
    }
}
