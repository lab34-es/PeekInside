import XCTest
import Foundation
import Contracts
@testable import TrafficHost

final class TrafficTests: XCTestCase {
    private func temp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testGenerateInspectImportAndRemove() throws {
        let directory = try temp()
        let store = CertificateStore(directory: directory.appendingPathComponent("generated"))
        let cert = try XCTUnwrap(store.perform(.generate))
        XCTAssertEqual(cert.fingerprint.split(separator: ":").count, 32)
        XCTAssertFalse(cert.expiration.isEmpty)
        XCTAssertFalse(try String(contentsOf: cert.file).contains("PRIVATE KEY"))
        XCTAssertEqual(try store.perform(.generate)?.fingerprint, cert.fingerprint)
        XCTAssertThrowsError(try store.perform(.importPEM(store.pem)))
        let imported = CertificateStore(directory: directory.appendingPathComponent("imported"))
        XCTAssertThrowsError(try imported.perform(.importPEM(cert.file)))
        XCTAssertEqual(try imported.perform(.importPEM(store.pem))?.fingerprint, cert.fingerprint)
        XCTAssertEqual(try imported.perform(.refresh)?.fingerprint, cert.fingerprint)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: imported.pem.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertNil(try imported.perform(.remove))
        XCTAssertFalse(FileManager.default.fileExists(atPath: imported.pem.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.pem.path))
    }

    func testMissingPublicCopyIsRestoredWithoutRotatingCA() throws {
        let store = CertificateStore(directory: try temp())
        let initial = try XCTUnwrap(store.perform(.generate))
        let original = try Data(contentsOf: initial.file)
        let signingFile = try Data(contentsOf: store.pem)
        for action in [CertificateAction.refresh, .generate] {
            try FileManager.default.removeItem(at: initial.file)
            let restored = try XCTUnwrap(store.perform(action))
            XCTAssertEqual(restored.fingerprint, initial.fingerprint)
            XCTAssertEqual(try Data(contentsOf: restored.file), original)
            XCTAssertFalse(try String(contentsOf: restored.file).contains("PRIVATE KEY"))
            XCTAssertTrue(try Data(contentsOf: store.pem) == signingFile)
        }
    }

    func testScopeTracksNewChildrenAndRejectsRecycledPIDs() throws {
        let root = ProcessRow(.init(pid: 200, started: "23.1"))
        var child = ProcessRow(.init(pid: 300, started: "24.2"))
        child.parent = root.id
        var data = Snapshot()
        data.processes = [root.id: root]
        var scope = TrafficScope()
        var starts = [200: "23.1", 300: "24.2"]
        scope.update(data) { starts[$0] }
        XCTAssertEqual(scope.mode, "local:200")
        data.processes[child.id] = child
        scope.update(data) { starts[$0] }
        XCTAssertEqual(scope.mode, "local:200,300")
        let json = """
        {"kind":"transaction","pid":300,"owner":"\(child.id)","event":{"time":1,"duration":2,"method":"GET","url":"https://example.test/","version":"HTTP/2"}}
        """
        let event = try JSONDecoder().decode(TrafficEnvelope.self, from: Data(json.utf8))
        XCTAssertEqual(scope.transaction(event, bodyOwner: nil, lookup: { starts[$0] })?.owner, child.id)
        starts[300] = "99.2"
        XCTAssertNil(scope.transaction(event, bodyOwner: nil, lookup: { starts[$0] }))
        scope.update(data) { starts[$0] }
        XCTAssertEqual(scope.mode, "local:200")
        XCTAssertNil(scope.transaction(event, bodyOwner: nil, lookup: { starts[$0] }))
        starts[200] = "98.3"
        scope.update(data) { starts[$0] }
        XCTAssertTrue(scope.owners.isEmpty)
    }

    func testAccountWideScopeAndPartialControlWrites() throws {
        var data = Snapshot()
        for pid in 100...1100 {
            let process = ProcessRow(.init(pid: pid, started: "23.1"))
            data.processes[process.id] = process
        }
        var scope = TrafficScope()
        scope.update(data, excluding: 105) { $0 == 106 ? nil : "23.1" }
        XCTAssertEqual(scope.owners.count, 999)
        XCTAssertNil(scope.owners[105])
        XCTAssertNil(scope.owners[106])
        let first = scope.identifiers
        var updates = TrafficUpdates()
        var received = Data()
        try updates.enqueue(first)
        try updates.flush { bytes in
            guard received.isEmpty else { return 0 }
            received.append(contentsOf: bytes.prefix(1024))
            return 1024
        }
        try updates.enqueue(["100": "obsolete"])
        try updates.enqueue(["101": "latest"])
        try updates.flush { bytes in
            received.append(contentsOf: bytes)
            return bytes.count
        }
        let messages = try received.split(separator: 10).map {
            try JSONDecoder().decode([String: String].self, from: $0)
        }
        XCTAssertEqual(messages, [first, ["101": "latest"]])
    }

    func testDecodedPreviewRequiresOptInAndRespectsSizeLimit() throws {
        let root = ProcessRow(.init(pid: 200, started: "23.1"))
        var data = Snapshot()
        data.processes[root.id] = root
        var scope = TrafficScope()
        scope.update(data) { _ in "23.1" }
        for count in [1, 16384, 16385] {
            let encoded = Data(repeating: 65, count: count).base64EncodedString()
            let json = """
            {"kind":"transaction","pid":200,"owner":"\(root.id)","event":{"time":1,"duration":2,
            "method":"GET","url":"https://example.test/","version":"HTTP/2",
            "response":{"headers":[],"size":10,"decodedBody":"\(encoded)","truncated":false}}}
            """
            let event = try JSONDecoder().decode(TrafficEnvelope.self, from: Data(json.utf8))
            XCTAssertNil(scope.transaction(event, bodyOwner: nil, lookup: { _ in "23.1" }))
            XCTAssertNil(scope.transaction(event, bodyOwner: UUID(), lookup: { _ in "23.1" }))
            XCTAssertEqual(scope.transaction(event, bodyOwner: root.id, lookup: { _ in "23.1" }) != nil, count <= 16384)
        }
    }

    func testInitialEsloggerStartTimeIsChecked() throws {
        let root = ProcessRow(.init(pid: 200, started: "2025-01-01T00:00:00.123Z"))
        var data = Snapshot()
        data.processes[root.id] = root
        var scope = TrafficScope()
        scope.update(data) { _ in "1735689601.123000" }
        XCTAssertTrue(scope.owners.isEmpty)
        scope.update(data) { _ in "1735689600.123000" }
        XCTAssertEqual(scope.owners[200]?.id, root.id)
        scope.update(data) { _ in "1735689600.123001" }
        XCTAssertTrue(scope.owners.isEmpty)
    }

    func testParserHandlesFragmentedMalformedAndOversizedRows() {
        var stream = TrafficStream()
        var received: [String] = []
        func feed(_ text: String) {
            stream.read(Data(text.utf8)) { received.append($0?.kind ?? "skipped") }
        }
        feed("other logs\nPEEKINSIDE {\"ki")
        feed("nd\":\"ready\"}\nPEEKINSIDE bad\nPEEKINSIDE " + String(repeating: "a", count: 300000))
        feed("\nPEEKINSIDE {\"kind\":\"failed\"}\n")
        XCTAssertEqual(received, ["ready", "skipped", "skipped", "failed"])
    }

    @MainActor func testHostExclusionsAreLiteral() throws {
        let patterns = try TrafficCapture.exclusions("example.test, localhost")
        XCTAssertEqual(patterns.count, 4)
        XCTAssertNotNil("cdn.example.test:443".range(of: patterns[1], options: .regularExpression))
        XCTAssertNil("examplextest".range(of: patterns[1], options: .regularExpression))
        XCTAssertThrowsError(try TrafficCapture.exclusions(".*"))
    }

    @MainActor func testManagedProxyFollowsUnrelatedProcessesAcrossExit() async throws {
        let dir = try temp()
        let store = CertificateStore(directory: dir.appendingPathComponent("ca"))
        _ = try store.perform(.generate)
        let target = Process()
        target.executableURL = URL(fileURLWithPath: "/bin/sleep")
        target.arguments = ["30"]
        try target.run()
        defer { if target.isRunning { target.terminate() } }
        let pid = Int(target.processIdentifier)
        let root = ProcessRow(.init(pid: pid, path: "/bin/sleep", started: try XCTUnwrap(TrafficScope.start(pid))))
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/sleep")
        other.arguments = ["30"]
        try other.run()
        defer { if other.isRunning { other.terminate() } }
        let otherPID = Int(other.processIdentifier)
        let peer = ProcessRow(.init(pid: otherPID, started: try XCTUnwrap(TrafficScope.start(otherPID))))
        var snapshot = Snapshot()
        snapshot.processes[root.id] = root
        let stub = dir.appendingPathComponent("mitmdump")
        let script = """
        #!/bin/sh
        test "$1" = "--mode" && test "$2" = "local:\(pid)" && test -z "$PEEKINSIDE_BODY_OWNER" || exit 1
        echo 'PEEKINSIDE {"kind":"ready"}'
        echo 'PEEKINSIDE {"kind":"transaction","pid":\(pid),"owner":"\(root.id)","event":{"time":1,"duration":0.2,"method":"GET","url":"https://example.test/","status":200,"version":"HTTP/2"}}'
        while read -r line; do
            case "$line" in
                *\(peer.id)*)
                    echo 'PEEKINSIDE {"kind":"transaction","pid":\(otherPID),"owner":"\(peer.id)","event":{"time":2,"duration":0.2,"method":"GET","url":"https://other.test/","status":200,"version":"HTTP/2"}}'
                    ;;
            esac
        done
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let capture = TrafficCapture(store: store, executable: stub)
        defer { capture.stop() }
        capture.configure(.refresh)
        for _ in 0..<100 where capture.state.configuring { try await Task.sleep(for: .milliseconds(50)) }
        capture.start(data: snapshot, options: TrafficOptions())
        for _ in 0..<100 where capture.state.active && capture.state.transactions.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(capture.state.issue)
        XCTAssertTrue(capture.state.ready)
        XCTAssertEqual(capture.state.monitored, [root.id])
        XCTAssertEqual(capture.state.transactions.first?.event.status, 200)
        snapshot.processes[peer.id] = peer
        capture.update(snapshot)
        XCTAssertEqual(capture.state.monitored, [root.id, peer.id])
        for _ in 0..<100 where capture.state.transactions.count < 2 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(capture.state.transactions.map(\.owner), [root.id, peer.id])
        target.terminate()
        target.waitUntilExit()
        capture.update(snapshot)
        XCTAssertTrue(capture.state.active)
        XCTAssertEqual(capture.state.monitored, [peer.id])
        for _ in 0..<100 where capture.state.transactions.count < 3 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(capture.state.transactions.map(\.owner), [root.id, peer.id, peer.id])
        capture.stop()
        XCTAssertFalse(capture.state.active)
        XCTAssertTrue(capture.state.monitored.isEmpty)
        XCTAssertEqual(capture.state.transactions.count, 3)
        capture.reset()
        XCTAssertTrue(capture.state.transactions.isEmpty)
    }
}
