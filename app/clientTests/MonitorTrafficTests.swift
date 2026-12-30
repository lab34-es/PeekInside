import XCTest
import SwiftUI
import Contracts
@testable import PeekInside

final class MonitorTrafficTests: XCTestCase {
    @MainActor func testTrafficKeepsProcessHeaderInPlace() async throws {
        let app = MonitorFixture()
        defer { app.close() }
        try await app.waitUntil { !descendants(NSSegmentedControl.self, in: app.view).isEmpty }
        func tabFrame() throws -> NSRect {
            let tabs = try app.picker(4)
            return tabs.convert(tabs.bounds, to: app.view)
        }
        for size in [NSSize(width: 1130, height: 730), NSSize(width: 910, height: 510),
                     NSSize(width: 1350, height: 910)] {
            app.window.setContentSize(size)
            try await app.settle()
            try await app.choose(1, of: 4)
            let baseline = try tabFrame()
            for index in [3, 0, 3] {
                try await app.choose(index, of: 4)
                let tabs = try tabFrame()
                XCTAssertEqual(tabs.midY, baseline.midY, accuracy: 1, "Tab \(index) at \(size)")
                XCTAssertEqual(tabs.minX, baseline.minX, accuracy: 1, "Tab \(index) at \(size)")
            }
        }
    }

    @MainActor func testTrafficTabIsOptInAndDisabledOffline() async throws {
        let app = MonitorFixture()
        defer { app.close() }
        try await app.waitUntil { !descendants(NSSegmentedControl.self, in: app.view).isEmpty }
        try await app.choose(3, of: 4)
        XCTAssertEqual(try app.picker(4).selectedSegment, 3)
        XCTAssertFalse(app.session.trafficState.active)
        XCTAssertFalse(app.session.observingConnections)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("features/Activity/fixtures/touch.jsonl")
        try await app.open(fixture)
        try await app.choose(3, of: 4)
        XCTAssertFalse(app.session.data.processes.isEmpty)
        app.session.startTraffic(options: TrafficOptions())
        XCTAssertFalse(app.session.trafficState.active)
        XCTAssertNil(app.session.trafficState.issue)
    }
}
