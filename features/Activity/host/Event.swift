import Foundation
import Contracts

private typealias Object = [String: Any]

private extension Dictionary where Key == String, Value == Any {
    func object(_ key: String) -> Object { self[key] as? Object ?? [:] }
    func string(_ key: String) -> String? { self[key] as? String }
    func int(_ key: String) -> Int? { self[key] as? Int }
    var file: String? { string("path") ?? object("executable").string("path") }

    var fileForPreview: String? {
        let value = string("path") == nil ? object("executable") : self
        guard value["path_truncated"] as? Bool != true else { return nil }
        return value.string("path")
    }

    func childPath(_ name: String) -> String? {
        guard let directory = fileForPreview, !name.isEmpty, name != ".", name != "..",
              !name.contains("/") else { return nil }
        return (directory as NSString).appendingPathComponent(name)
    }

    var destinationForPreview: String? {
        if !object("existing_file").isEmpty { return object("existing_file").fileForPreview }
        if file != nil { return fileForPreview }
        let new = object("new_path").isEmpty ? self : object("new_path")
        guard let name = new.string("filename") else { return nil }
        return new.object("dir").childPath(name)
    }

    var process: ProcessInfoRecord? {
        let token = object("audit_token")
        guard let pid = token.int("pid") ?? int("pid"), pid >= 0, pid <= Int(Int32.max) else { return nil }
        return .init(pid: pid, parentPID: int("ppid") ?? object("parent_audit_token").int("pid"),
                     path: String((file ?? "").prefix(4096)), started: string("start_time"),
                     version: token.int("pidversion"), uid: token.int("euid"))
    }

    var destination: String? {
        if let file = object("existing_file").file ?? file { return file }
        let new = object("new_path").isEmpty ? self : object("new_path")
        guard let name = new.string("filename") else { return nil }
        return new.object("dir").file.map { ($0 as NSString).appendingPathComponent(name) } ?? name
    }
}

struct Event {
    let actor: ProcessInfoRecord
    let time: String
    let kind: String
    let child: ProcessInfoRecord?
    let target: String
    let filePath: String?
    let detail: String

    init?(_ line: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? Object,
              let process = json.object("process").process, let key = json.object("event").keys.first,
              !key.isEmpty else { return nil }
        actor = process
        time = String((json.string("time") ?? "—").prefix(64))
        kind = String(key.prefix(80))
        let fields = json.object("event").object(key)
        let subject = fields.object(key == "fork" ? "child" : "target")
        child = (key == "fork" || key == "exec") ? subject.process : nil
        let destination = fields.object("destination").destination
        let source = fields.object("source").file
        filePath = Self.previewPath(kind: key, fields: fields)
        var item = subject.file ?? fields.object("file").file ?? fields.object("target_dir").file
        var summary: [String] = []
        if let pid = subject.process?.pid { summary.append("PID \(pid)") }
        if let sig = fields.int("sig") { summary.append("Signal \(sig)") }
        if let status = fields.int("stat"), key == "exit" {
            item = status & 127 == 0 ? "Exit code \((status >> 8) & 255)" : "Signal \(status & 127)"
        }
        if let source, let destination {
            item = "\(source) → \(destination)"
        } else if let source, let name = fields.string("target_filename") {
            let folder = fields.object("target_dir").file ?? ""
            item = "\(source) → \((folder as NSString).appendingPathComponent(name))"
        } else {
            item = item ?? destination ?? source ?? fields.string("path")
        }
        if let flags = fields.int("fflag") { summary.append("Flags \(flags)") }
        if let modified = fields["modified"] as? Bool { summary.append(modified ? "Modified" : "Unchanged") }
        if let mode = fields.int("mode") { summary.append("Mode " + String(mode, radix: 8)) }
        if let script = fields.object("script").file { summary.append("Script \(script)") }
        if let args = fields["args"] as? [String] { summary.append(args.prefix(64).joined(separator: " ")) }
        if item == nil {
            item = fields.keys.sorted().compactMap { fields.object($0).file }.first
        }
        if item == nil && summary.isEmpty {
            for field in fields.keys.sorted().prefix(12) {
                if let value = fields.string(field) ?? (fields[field] as? NSNumber)?.stringValue {
                    summary.append("\(field) = \(value)")
                }
            }
        }
        target = String((item ?? "—").prefix(4096))
        detail = String(summary.joined(separator: "  ·  ").prefix(4096))
    }

    private static func previewPath(kind: String, fields: Object) -> String? {
        let path: String?
        switch kind {
        case "exit", "fork", "signal", "chdir", "chroot", "mount", "unmount":
            return nil
        case "rename", "create":
            path = fields.object("destination").destinationForPreview
                ?? fields.object("target").fileForPreview ?? fields.fileForPreview
        case "link" where fields.string("target_filename") != nil:
            path = fields.object("target_dir").childPath(fields.string("target_filename") ?? "")
        default:
            path = fields.object("target").fileForPreview ?? fields.object("file").fileForPreview
                ?? fields.object("source").fileForPreview ?? fields.fileForPreview
        }
        guard let path, path.hasPrefix("/"), !path.hasSuffix("/"), path != "/dev",
              !path.hasPrefix("/dev/"), !path.utf8.contains(0), path.utf8.count <= 4096 else { return nil }
        return path
    }
}
