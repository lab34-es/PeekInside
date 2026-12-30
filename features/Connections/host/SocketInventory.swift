import Foundation
import Darwin
import Contracts

// Passive inventory for listening ports, bound UDP sockets, and connections
// already open when observation began. Never infer direction from a port number.
struct SocketSample: Sendable {
    let key: UInt64
    let transport: Transport
    let local: NetworkEndpoint
    let remote: NetworkEndpoint?
    let state: ConnectionState
    let direction: TrafficDirection
}

struct SocketSnapshot: Sendable {
    let processID: UUID
    let samples: [SocketSample]
    let complete: Bool
}

enum SocketInventory {
    static func read(_ process: ProcessRow) -> SocketSnapshot {
        func result(_ samples: [SocketSample], complete: Bool) -> SocketSnapshot {
            SocketSnapshot(processID: process.id, samples: samples, complete: complete)
        }
        guard let pid = Int32(exactly: process.pid), pid > 0, !process.exited else { return result([], complete: false) }
        let start = started(pid)
        if let expected = process.info.started, !expected.contains("T"), start != expected {
            return result([], complete: false)
        }
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return result([], complete: false) }
        var entries = [proc_fdinfo](repeating: proc_fdinfo(), count: min(131_072, Int(needed) / stride + 32))
        let capacity = Int32(entries.count * stride)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &entries, capacity)
        guard bytes > 0 else { return result([], complete: false) }
        var complete = bytes < capacity
        var samples: [SocketSample] = []
        let size = Int32(MemoryLayout<socket_fdinfo>.stride)
        var info = socket_fdinfo()
        for fd in entries.prefix(Int(bytes) / stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            if Task.isCancelled { return result([], complete: false) }
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size else {
                if errno != EBADF && errno != ENOENT { complete = false }
                continue
            }
            if let sample = sample(info.psi, fd: fd.proc_fd) { samples.append(sample) }
        }
        guard started(pid) == start else { return result([], complete: false) }
        return result(samples, complete: complete)
    }

    private static func started(_ pid: pid_t) -> String? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return "\(info.pbi_start_tvsec).\(info.pbi_start_tvusec)"
    }

    static func sample(_ socket: socket_info, fd: Int32) -> SocketSample? {
        guard socket.soi_family == AF_INET || socket.soi_family == AF_INET6 else { return nil }
        let transport: Transport
        let ip: in_sockinfo
        var state: ConnectionState
        var direction = TrafficDirection.unknown
        if socket.soi_protocol == IPPROTO_TCP, socket.soi_kind == SOCKINFO_TCP {
            transport = .tcp
            let tcp = socket.soi_proto.pri_tcp
            ip = tcp.tcpsi_ini
            switch tcp.tcpsi_state {
            case TSI_S_LISTEN: state = .listening
            case TSI_S_SYN_SENT: state = .connecting; direction = .outbound
            case TSI_S_SYN_RECEIVED: state = .connecting; direction = .inbound
            case TSI_S_ESTABLISHED: state = .active
            case TSI_S_CLOSED, TSI_S_RESERVED: return nil
            default: state = .closing
            }
        } else if socket.soi_protocol == IPPROTO_UDP, socket.soi_kind == SOCKINFO_IN {
            transport = .udp
            ip = socket.soi_proto.pri_in
            state = ip.insi_fport == 0 ? .bound : .active
        } else {
            return nil
        }
        let localPort = UInt16(bigEndian: UInt16(truncatingIfNeeded: ip.insi_lport))
        let remotePort = UInt16(bigEndian: UInt16(truncatingIfNeeded: ip.insi_fport))
        guard localPort != 0 else { return nil }
        let ipv4 = socket.soi_family == AF_INET || ip.insi_vflag == INI_IPV4
        func address(local: Bool) -> String {
            var output = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            let size = socklen_t(output.count)
            if ipv4 {
                var ip4 = local ? ip.insi_laddr.ina_46.i46a_addr4 : ip.insi_faddr.ina_46.i46a_addr4
                guard inet_ntop(AF_INET, &ip4, &output, size) != nil else { return "—" }
            } else {
                var ip6 = local ? ip.insi_laddr.ina_6 : ip.insi_faddr.ina_6
                guard inet_ntop(AF_INET6, &ip6, &output, size) != nil else { return "—" }
            }
            return String(cString: output)
        }
        let key = ip.insi_gencnt != 0 ? ip.insi_gencnt : (socket.soi_so != 0 ? socket.soi_so : UInt64(UInt32(bitPattern: fd)))
        return SocketSample(key: key, transport: transport,
                            local: NetworkEndpoint(address(local: true), port: localPort),
                            remote: remotePort == 0 ? nil : NetworkEndpoint(address(local: false), port: remotePort),
                            state: state, direction: direction)
    }
}
