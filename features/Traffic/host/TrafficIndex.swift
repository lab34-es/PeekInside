import Foundation
import Contracts
import Darwin

struct TrafficEnvelope: Decodable {
    let kind: String
    let owner: UUID?
    let pid: Int?
    let event: TrafficEvent?
}

struct TrafficStream {
    private static let prefix = "PEEKINSIDE ".utf8
    private var line = Data()
    private var overflowing = false

    mutating func read(_ chunk: Data, receive: (TrafficEnvelope?) -> Void) {
        var start = chunk.startIndex
        while start < chunk.endIndex {
            let end = chunk[start...].firstIndex(of: 10) ?? chunk.endIndex
            if !overflowing {
                if line.count + end - start > 256 * 1024 { overflowing = true }
                else { line.append(chunk[start..<end]) }
            }
            if end < chunk.endIndex {
                if overflowing { receive(nil) }
                else if line.starts(with: Self.prefix) {
                    receive(try? JSONDecoder().decode(TrafficEnvelope.self, from: line.dropFirst(Self.prefix.count)))
                }
                line.removeAll(keepingCapacity: true)
                overflowing = false
            }
            start = end + 1
        }
    }
}

struct TrafficScope {
    private(set) var owners: [Int: ProcessRow] = [:]
    private var starts: [UUID: String] = [:]

    static func start(_ pid: Int) -> String? {
        guard pid > 1, pid != getpid(), let number = Int32(exactly: pid) else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(number, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == geteuid(), info.pbi_status != SZOMB else { return nil }
        return "\(info.pbi_start_tvsec).\(info.pbi_start_tvusec)"
    }

    private func matches(_ row: ProcessRow, _ stamp: String) -> Bool {
        if let prior = starts[row.id] { return prior == stamp }
        guard let recorded = row.info.started else { return true }
        guard recorded.contains("T") else { return recorded == stamp }
        // Some eslogger versions omit fractional seconds. Compare the initial
        // timestamp at second precision, then use the exact kernel stamp.
        let format = ISO8601DateFormatter()
        if recorded.contains(".") { format.formatOptions.insert(.withFractionalSeconds) }
        guard let start = format.date(from: recorded),
              let seconds = stamp.split(separator: ".").first.flatMap({ Int($0) }) else { return false }
        return Int(start.timeIntervalSince1970) == seconds
    }

    mutating func update(_ data: Snapshot, excluding proxyPID: Int? = nil,
                         lookup: (Int) -> String? = start) {
        var live: [Int: ProcessRow] = [:]
        var stamps: [UUID: String] = [:]
        for row in data.processes.values {
            guard !row.exited, row.pid != proxyPID, let stamp = lookup(row.pid),
                  matches(row, stamp) else { continue }
            live[row.pid] = row
            stamps[row.id] = stamp
        }
        owners = live
        // Preserve the first stamp while a process is temporarily inaccessible.
        starts = starts.filter { data.processes[$0.key]?.exited == false }
        starts.merge(stamps) { old, _ in old }
    }

    var mode: String { "local:" + owners.keys.sorted().map(String.init).joined(separator: ",") }
    var identifiers: [String: String] {
        Dictionary(uniqueKeysWithValues: owners.values.map { (String($0.pid), $0.id.uuidString) })
    }

    func transaction(_ envelope: TrafficEnvelope, bodyOwner: UUID?,
                     lookup: (Int) -> String? = start) -> TrafficTransaction? {
        guard let pid = envelope.pid, let owner = owners[pid], owner.id == envelope.owner,
              let stamp = lookup(pid), starts[owner.id] == stamp,
              let event = envelope.event, (0...253402300799).contains(event.time),
              (0...31536000).contains(event.duration),
              !event.url.contains("?"), !event.url.contains("#") else { return nil }
        for part in [event.request, event.response].compactMap({ $0 }) {
            guard (part.size ?? 0) >= 0 else { return nil }
            for preview in [part.body, part.decodedBody].compactMap({ $0 }) {
                guard owner.id == bodyOwner, preview.count <= 16384 else { return nil }
            }
        }
        return TrafficTransaction(process: owner, event: event)
    }
}

// An account-wide PID map can exceed the nonblocking pipe's capacity.
// Finish any partial JSON line, then send only the latest complete snapshot.
struct TrafficUpdates {
    private var pending = Data()
    private var latest: Data?

    mutating func enqueue(_ owners: [String: String]) throws {
        latest = try JSONEncoder().encode(owners) + Data([10])
    }

    mutating func flush(write: (UnsafeRawBufferPointer) -> Int) throws {
        while !pending.isEmpty || latest != nil {
            if pending.isEmpty, let next = latest {
                pending = next
                latest = nil
            }
            let count = pending.withUnsafeBytes(write)
            guard count >= 0 else { throw TrafficFailure("Lost the proxy control channel.") }
            if count == 0 { return }
            pending.removeFirst(count)
        }
    }
}
