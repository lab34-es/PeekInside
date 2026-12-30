import XCTest
import ProcessListHost
import Contracts

final class RunningProcessesTests: XCTestCase {
    func testIncludesCurrentProcessAndItsParent() throws {
        let processes = RunningProcesses.read()
        let current = try XCTUnwrap(processes.first { $0.pid == Int(getpid()) })
        XCTAssertEqual(current.parentPID, Int(getppid()))
        XCTAssertFalse(current.path.isEmpty)
        XCTAssertTrue(processes.contains { $0.pid == Int(getppid()) })
    }
}
