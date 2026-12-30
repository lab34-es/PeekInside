import Darwin
import Contracts

package enum RunningProcesses {
    // Enumerate twice, leaving room for new processes while the buffer is allocated.
    package static func read() -> [ProcessInfoRecord] {
        let capacity = max(1024, Int(proc_listallpids(nil, 0)) + 512)
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride))
        var path = [CChar](repeating: 0, count: 4096)
        var result: [ProcessInfoRecord] = []
        for pid in pids.prefix(max(0, Int(count))) where pid > 0 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            let parent: UInt32
            let uid: uid_t
            let started: String?
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size {
                parent = info.pbi_ppid
                uid = info.pbi_uid
                started = "\(info.pbi_start_tvsec).\(info.pbi_start_tvusec)"
            } else {
                // A user may see another user's process without access to its full BSD info.
                var brief = proc_bsdshortinfo()
                let length = Int32(MemoryLayout<proc_bsdshortinfo>.size)
                guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &brief, length) == length else { continue }
                parent = brief.pbsi_ppid
                uid = brief.pbsi_uid
                started = nil
            }
            if proc_pidpath(pid, &path, UInt32(path.count)) <= 0 {
                guard proc_name(pid, &path, UInt32(path.count)) > 0 else { continue }
            }
            result.append(.init(pid: Int(pid), parentPID: Int(parent), path: String(cString: path),
                                started: started, uid: Int(uid)))
        }
        return result
    }
}
