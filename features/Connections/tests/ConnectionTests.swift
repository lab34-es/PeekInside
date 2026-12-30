import XCTest
import Contracts
import Darwin
import ConnectionsWire
@testable import ConnectionsHost
@testable import ConnectionsProvider

final class ConnectionTests: XCTestCase {
    let source = NetworkEndpoint("127.0.0.1", port: 57700)
    let target = NetworkEndpoint("127.0.0.1", port: 8080)
    let t = Date(timeIntervalSince1970: 1_767_299_200)
    let root = ProcessRow(.init(pid: 70, path: "/bin/test", version: 12))

    func event(_ id: UUID, _ phase: FlowRecord.Phase, owner: ProcessInfoRecord? = nil) -> FlowRecord {
        FlowRecord(id: id, phase: phase, time: phase == .opened ? t : t.addingTimeInterval(0.03),
                   process: owner ?? root.info, transport: .tcp, direction: .outbound, local: source, remote: target,
                   hostname: "example.test", received: phase == .closed ? 100 : nil, sent: phase == .closed ? 50 : nil)
    }

    func testRealLoopbackSocketsAndClosure() throws {
        let own = ProcessRow(.init(pid: Int(getpid()), path: "/usr/bin/xctest"))
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        let client = socket(AF_INET, SOCK_STREAM, 0)
        let udp = socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(listener); close(client); close(udp) }
        guard listener >= 0, client >= 0, udp >= 0 else {
            throw XCTSkip("Test environment cannot create loopback sockets: \(String(cString: strerror(errno)))")
        }
        func bindLocal(_ fd: Int32) throws -> sockaddr_in {
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            try withUnsafeMutablePointer(to: &address) { ptr in
                try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in
                    guard Darwin.bind(fd, p, size) == 0 else {
                        if errno == EPERM || errno == EACCES { throw XCTSkip("Sandbox denied loopback bind") }
                        throw POSIXError(.EADDRINUSE)
                    }
                    XCTAssertEqual(getsockname(fd, p, &size), 0)
                }
            }
            return address
        }
        var dest = try bindLocal(listener)
        let port = UInt16(bigEndian: dest.sin_port)
        let udpPort = UInt16(bigEndian: try bindLocal(udp).sin_port)
        XCTAssertEqual(listen(listener, 1), 0)
        let success = withUnsafePointer(to: &dest) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard success == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let accepted = accept(listener, nil, nil)
        XCTAssertGreaterThanOrEqual(accepted, 0)
        let index = ConnectionIndex()
        index.synchronize([own.id: own])
        let first = SocketInventory.read(own)
        index.apply(first, at: t)
        let rows = index.history(for: [own.id])
        XCTAssertTrue(rows.contains { $0.local?.port == port && $0.state == .listening && !$0.externallyBound })
        XCTAssertTrue(rows.contains { $0.local?.port == udpPort && $0.state == .bound && $0.transport == .udp })
        XCTAssertTrue(rows.contains { $0.remote?.port == port && $0.direction.outgoing })
        XCTAssertTrue(rows.contains { $0.local?.port == port && $0.direction.incoming })
        close(accepted)
        index.apply(SocketInventory.read(own), at: t.addingTimeInterval(1))
        XCTAssertTrue(index.history(for: [own.id]).contains { $0.local?.port == port && $0.state == .closed })
    }

    func testSharedSocketAndRapidFlowAreNotDoubleCounted() throws {
        let index = ConnectionIndex()
        index.synchronize([root.id: root])
        let sample = SocketSample(key: 10, transport: .tcp, local: source, remote: target, state: .active, direction: .unknown)
        let sockets = SocketSnapshot(processID: root.id, samples: [sample, sample], complete: true)
        index.apply(sockets, at: t)
        XCTAssertEqual(index.count, 1)
        let id = UUID()
        index.apply(event(id, .opened))
        index.apply(sockets, at: t)
        XCTAssertEqual(index.count, 1)
        index.apply(event(id, .closed))
        index.apply(event(id, .closed))
        let row = try XCTUnwrap(index.history(for: [root.id]).first)
        XCTAssertEqual(row.id, id)
        XCTAssertEqual(row.state, .closed)
        XCTAssertEqual(row.source, .flow)
        XCTAssertEqual(row.direction, .outbound)
        XCTAssertEqual(row.sent, 50)
        XCTAssertEqual(row.received, 100)
        XCTAssertLessThan(row.lastSeen.timeIntervalSince(row.firstSeen), 0.1)
    }

    func testRetainedOwnerKeepsExitedAncestryUntilHistoryClears() {
        let index = ConnectionIndex()
        var child = ProcessRow(.init(pid: 71))
        child.parent = root.id
        index.synchronize([root.id: root, child.id: child])
        index.synchronize([:], retaining: [child.id])
        XCTAssertEqual(index.processes[child.id]?.parent, root.id)
        XCTAssertEqual(index.processes[child.id]?.exited, true)
        XCTAssertEqual(index.processes[root.id]?.exited, true)
        XCTAssertEqual(index.count, 0)
        index.synchronize([:])
        XCTAssertTrue(index.processes.isEmpty)
    }

    func testTreePIDReuseAndArchive() throws {
        let index = ConnectionIndex()
        var child = ProcessRow(.init(pid: 71, parentPID: 70, path: "/bin/child", version: 7))
        child.parent = root.id
        var grandchild = ProcessRow(.init(pid: 72, parentPID: 71, path: "/bin/tool", version: 8))
        grandchild.parent = child.id
        index.synchronize([root.id: root, child.id: child, grandchild.id: grandchild])
        let id = UUID()
        index.apply(event(id, .opened, owner: grandchild.info))
        let replacement = ProcessRow(.init(pid: 72, path: "/bin/unrelated", version: 9))
        index.synchronize([root.id: root, replacement.id: replacement])
        index.apply(event(id, .closed, owner: grandchild.info))
        index.apply(event(UUID(), .opened, owner: replacement.info))
        var snapshot = Snapshot()
        snapshot.processes = index.processes
        let family = snapshot.processTree(root: root.id, includeSubprocesses: true)
        XCTAssertEqual(family, [root.id, child.id, grandchild.id])
        XCTAssertEqual(index.history(for: family).map(\.id), [id])
        XCTAssertTrue(index.history(for: [root.id]).isEmpty)
        let direct = index.counts(includeSubprocesses: false)
        XCTAssertEqual(direct, [grandchild.id: 1, replacement.id: 1])
        let combined = index.counts(includeSubprocesses: true)
        XCTAssertEqual(combined, [root.id: 1, child.id: 1, grandchild.id: 1, replacement.id: 1])
        let archive = ConnectionArchive(root: root.id, processes: family.compactMap { snapshot.processes[$0] },
                                        connections: index.history(for: family))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try archive.write(to: url)
        let opened = try ConnectionArchive.read(from: url)
        XCTAssertEqual(opened.root, root.id)
        XCTAssertEqual(opened.connections, archive.connections)
        XCTAssertEqual(opened.processes.count, 3)
        XCTAssertNil(ConnectionIndex(archive: opened).processes[replacement.id])
        try Data("invalid".utf8).write(to: url)
        XCTAssertThrowsError(try ConnectionArchive.read(from: url))
    }

    func testConnectionOwnerRetainedAfterActivityPruningHasNoPhantomActions() {
        var process = root
        process.count = 5
        process.omittedActions = 1
        let index = ConnectionIndex()
        index.synchronize([process.id: process])
        index.apply(event(UUID(), .closed))
        XCTAssertEqual(index.processes[process.id]?.retainedCount, 4)
        index.synchronize([:])
        XCTAssertEqual(index.counts(includeSubprocesses: true)[process.id], 1)
        XCTAssertEqual(index.processes[process.id]?.retainedCount, 0)
        XCTAssertEqual(index.processes[process.id]?.exited, true)
    }

    func testListenerHistoryAndTemporaryLossOfAccess() {
        let index = ConnectionIndex()
        index.synchronize([root.id: root])
        let listener = SocketSample(key: 1, transport: .tcp, local: NetworkEndpoint("::", port: 443),
                                    remote: nil, state: .listening, direction: .unknown)
        index.apply(.init(processID: root.id, samples: [listener], complete: true), at: t)
        XCTAssertTrue(index.history(for: [root.id])[0].externallyBound)
        index.apply(.init(processID: root.id, samples: [], complete: false), at: t)
        XCTAssertEqual(index.history(for: [root.id]).first?.state, .unconfirmed)
        XCTAssertTrue(index.inaccessible.contains(root.id))
        index.apply(.init(processID: root.id, samples: [], complete: true), at: t.addingTimeInterval(2))
        XCTAssertEqual(index.history(for: [root.id]).first?.state, .closed)
        XCTAssertTrue(index.inaccessible.isEmpty)
    }

    func testBoundedFeedAndDisconnect() throws {
        let buffer = FlowBuffer(capacity: 2)
        let id = UUID()
        buffer.append(event(id, .opened))
        XCTAssertTrue(buffer.batch(epoch: "", after: 0).records.isEmpty)
        buffer.attach(id)
        for _ in 0..<3 { buffer.append(event(UUID(), .opened)) }
        let batch = buffer.batch(epoch: "", after: 0)
        XCTAssertEqual(batch.lost, 1)
        XCTAssertEqual(batch.records.count, 2)
        XCTAssertTrue(buffer.batch(epoch: batch.epoch, after: batch.cursor).records.isEmpty)
        let roundTrip = try JSONDecoder().decode(FlowBatch.self, from: JSONEncoder().encode(batch))
        XCTAssertEqual(roundTrip.records.last?.remote, target)
        buffer.detach(id)
        XCTAssertFalse(buffer.hasSubscriber)
        XCTAssertTrue(buffer.batch(epoch: batch.epoch, after: 0).records.isEmpty)
    }
}

extension ConnectionTests {
    func testReadLiveSocketDescriptorsWithoutTraffic() throws {
        for (family, type) in [(AF_INET, SOCK_STREAM), (AF_INET6, SOCK_DGRAM)] {
            let fd = socket(family, type, 0)
            XCTAssertGreaterThanOrEqual(fd, 0)
            defer { close(fd) }
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.stride)
            XCTAssertEqual(proc_pidfdinfo(getpid(), fd, PROC_PIDFDSOCKETINFO, &info, size), size)
            XCTAssertEqual(info.psi.soi_family, family)
            XCTAssertNil(SocketInventory.sample(info.psi, fd: fd))
            // Exercise the exact kernel layout without binding the socket.
            if family == AF_INET {
                info.psi.soi_proto.pri_tcp.tcpsi_state = TSI_S_LISTEN
                info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport = Int32(UInt16(8123).bigEndian)
                info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4.s_addr = inet_addr("127.0.0.1")
                let captured = try XCTUnwrap(SocketInventory.sample(info.psi, fd: fd))
                XCTAssertEqual(captured.local.display, "127.0.0.1:8123")
                XCTAssertEqual(captured.state, .listening)
            } else {
                info.psi.soi_proto.pri_in.insi_lport = Int32(UInt16(5353).bigEndian)
                let captured = try XCTUnwrap(SocketInventory.sample(info.psi, fd: fd))
                XCTAssertEqual(captured.local.display, "[::]:5353")
                XCTAssertEqual(captured.state, .bound)
            }
        }
    }

    func testSupplementalFlowAttachesToEsloggerChild() {
        let index = ConnectionIndex()
        index.synchronize([root.id: root])
        let child = ProcessInfoRecord(pid: 72, parentPID: root.pid, path: "/bin/tool", version: 5)
        let id = UUID()
        index.apply(event(id, .opened, owner: child))
        var real = ProcessRow(child)
        real.parent = root.id
        index.synchronize([root.id: root, real.id: real])
        XCTAssertEqual(index.history(for: [real.id]).first?.id, id)
        XCTAssertEqual(index.processes.count, 2)
        index.interruptFlows()
        XCTAssertEqual(index.history(for: [real.id]).first?.state, .unconfirmed)
    }
}
