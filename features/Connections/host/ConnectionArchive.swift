import Foundation
import SQLite3
import Darwin
import Contracts

// Export only the selected branch. No eslogger arguments, environment or
// network payloads are persisted, and opening an archive never starts sampling.
package struct ConnectionArchive: Sendable {
    package let root: UUID
    package let processes: [ProcessRow]
    package let connections: [ConnectionRow]

    package init(root: UUID, processes: [ProcessRow], connections: [ConnectionRow]) {
        self.root = root
        self.processes = processes
        self.connections = connections
    }

    private enum Failure: LocalizedError {
        case invalid, write
        var errorDescription: String? {
            switch self {
            case .invalid: "This file is not a valid PeekInside connections archive."
            case .write: "Unable to write the connections archive. Choose another location or check available space."
            }
        }
    }

    package func write(to url: URL) throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw Failure.write }
        defer { try? FileManager.default.removeItem(at: temp) }
        var database: OpaquePointer?
        let status = sqlite3_open_v2(temp.path, &database, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(database) }
        guard status == SQLITE_OK, let database else { throw Failure.write }
        let schema = """
        PRAGMA application_id = 1163086897;
        PRAGMA user_version = 1;
        BEGIN;
        CREATE TABLE entries (id INTEGER PRIMARY KEY, kind INTEGER NOT NULL, payload BLOB NOT NULL);
        """
        guard sqlite3_exec(database, schema, nil, nil, nil) == SQLITE_OK else { throw Failure.write }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(database, "INSERT INTO entries(kind,payload) VALUES(?,?)", -1, &stmt, nil) == SQLITE_OK
        else { throw Failure.write }
        let encoder = JSONEncoder()
        func insert<T: Encodable>(_ value: T, kind: Int32) throws {
            let bytes = try encoder.encode(value)
            try bytes.withUnsafeBytes { buffer in
                defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
                guard sqlite3_bind_int(stmt, 1, kind) == SQLITE_OK,
                      sqlite3_bind_blob(stmt, 2, buffer.baseAddress, Int32(bytes.count), nil) == SQLITE_OK,
                      sqlite3_step(stmt) == SQLITE_DONE else { throw Failure.write }
            }
        }
        try insert(root, kind: 0)
        for var process in processes {
            process.count = 0
            process.omittedActions = nil
            process.sharedExecCount = 0
            try insert(process, kind: 1)
        }
        for row in connections { try insert(row, kind: 2) }
        guard sqlite3_exec(database, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw Failure.write }
        try Data(contentsOf: temp, options: .mappedIfSafe).write(to: url, options: .atomic)
    }

    package static func read(from url: URL) throws -> ConnectionArchive {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= 256 * 1024 * 1024 else { throw Failure.invalid }
        var database: OpaquePointer?
        guard let canonical = realpath(url.path, nil) else { throw Failure.invalid }
        defer { free(canonical) }
        let status = sqlite3_open_v2(canonical, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil)
        defer { sqlite3_close(database) }
        guard status == SQLITE_OK, let database else { throw Failure.invalid }
        sqlite3_limit(database, SQLITE_LIMIT_LENGTH, 131_072)
        guard sqlite3_exec(database, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;", nil, nil, nil) == SQLITE_OK
        else { throw Failure.invalid }
        func check(_ sql: String, _ expected: Int32) throws {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_int(stmt, 0) == expected
            else { throw Failure.invalid }
        }
        try check("PRAGMA application_id", 1163086897)
        try check("PRAGMA user_version", 1)
        try check("SELECT count(*) FROM sqlite_schema WHERE name='entries' AND type='table' AND sql LIKE 'CREATE TABLE %'", 1)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(database, "SELECT kind,payload FROM entries ORDER BY id", -1, &stmt, nil) == SQLITE_OK
        else { throw Failure.invalid }
        var root: UUID?
        var processes: [UUID: ProcessRow] = [:]
        var rows: [ConnectionRow] = []
        var ids = Set<UUID>()
        let decoder = JSONDecoder()
        while true {
            try Task.checkCancellation()
            let result = sqlite3_step(stmt)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 1),
                  rows.count <= 200_000, processes.count <= 100_000 else { throw Failure.invalid }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1)))
            switch sqlite3_column_int(stmt, 0) {
            case 0 where root == nil:
                root = try decoder.decode(UUID.self, from: data)
            case 1:
                var process = try decoder.decode(ProcessRow.self, from: data)
                guard processes[process.id] == nil, Int32(exactly: process.pid) != nil, process.pid >= 0 else { throw Failure.invalid }
                process.count = 0
                process.omittedActions = nil
                process.sharedExecCount = 0
                processes[process.id] = process
            case 2:
                let row = try decoder.decode(ConnectionRow.self, from: data)
                guard ids.insert(row.id).inserted, processes[row.processID]?.pid == row.pid,
                      row.lastSeen >= row.firstSeen else { throw Failure.invalid }
                rows.append(row)
            default: throw Failure.invalid
            }
        }
        guard let root, processes[root] != nil else { throw Failure.invalid }
        return ConnectionArchive(root: root, processes: Array(processes.values), connections: rows)
    }
}
