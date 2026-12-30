import Foundation
import Darwin
import Contracts

@MainActor
package final class TrafficCapture {
    package private(set) var state = TrafficState() {
        didSet { onChange?() }
    }
    package var onChange: (() -> Void)?
    private let store: CertificateStore
    private let executable: URL?
    private var scope: TrafficScope?
    private var worker: Process?
    private var control: FileHandle?
    private var updates = TrafficUpdates()
    private var watchdog: Task<Void, Never>?
    private var snapshot = Snapshot()
    private var stream = TrafficStream()

    package convenience init() { self.init(store: CertificateStore()) }
    init(store: CertificateStore, executable: URL? = nil) {
        self.store = store
        self.executable = executable
    }

    deinit {
        watchdog?.cancel()
        try? control?.close()
        if let worker, worker.isRunning { worker.terminate() }
    }

    private static func locate() -> URL? {
        ["/opt/homebrew/bin/mitmdump", "/usr/local/bin/mitmdump",
         "/Applications/mitmproxy.app/Contents/MacOS/mitmdump"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    package func configure(_ action: CertificateAction) {
        guard !state.active, !state.configuring else { return }
        state.configuring = true
        state.executable = executable ?? Self.locate()
        Task { [weak self, store] in
            defer { self?.state.configuring = false }
            do {
                let info = try await Task.detached { try store.perform(action) }.value
                self?.state.certificate = info
                self?.state.issue = nil
            } catch { self?.state.issue = error.localizedDescription }
        }
    }

    static func exclusions(_ hosts: String) throws -> [String] {
        try hosts.split(separator: ",").flatMap { item -> [String] in
            let host = item.trimmingCharacters(in: .whitespaces)
            guard host.count <= 253, host.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9.-]*$"#,
                                               options: .regularExpression) != nil else {
                throw TrafficFailure("Enter comma-separated hostnames without schemes, paths or ports.")
            }
            return ["--ignore-hosts", "(?i)^(?:.*\\.)?" + host.replacingOccurrences(of: ".", with: "\\.") + "(?::[0-9]+)?$"]
        }
    }

    package func start(data: Snapshot, options: TrafficOptions) {
        guard !state.active, !state.configuring else { return }
        do {
            guard let executable = state.executable, state.certificate != nil,
                  FileManager.default.isReadableFile(atPath: store.pem.path) else {
                throw TrafficFailure("Set up mitmdump and an inspection CA first.")
            }
            var scope = TrafficScope()
            scope.update(data)
            guard !scope.owners.isEmpty else {
                throw TrafficFailure("No processes are available for inspection in this account.")
            }
            if let id = options.bodyOwner, !scope.owners.values.contains(where: { $0.id == id }) {
                throw TrafficFailure("The process chosen for body previews is unavailable. Turn off previews or select a running process in your account.")
            }
            let addon = Bundle.main.url(forResource: "traffic", withExtension: "py") ??
                URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("proxy/traffic.py")
            guard FileManager.default.isReadableFile(atPath: addon.path) else {
                throw TrafficFailure("Missing traffic.py. Rebuild PeekInside.")
            }
            let process = Process()
            process.executableURL = executable
            process.arguments = ["--mode", scope.mode, "-q", "--set", "flow_detail=0",
                                 "--set", "confdir=" + store.directory.path, "--set", "stream_large_bodies=512k",
                                 "-s", addon.path] + (try Self.exclusions(options.excludedHosts))
            var env = ProcessInfo.processInfo.environment
            env["PEEKINSIDE_OWNERS"] = String(decoding: try JSONEncoder().encode(scope.identifiers), as: UTF8.self)
            env["PEEKINSIDE_BODY_OWNER"] = options.bodyOwner?.uuidString
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            process.environment = env
            let input = Pipe(), output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            let writer = input.fileHandleForWriting
            guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1,
                  fcntl(writer.fileDescriptor, F_SETFL, O_NONBLOCK) != -1 else {
                throw TrafficFailure("Could not establish the proxy control channel.")
            }
            try process.run()
            self.scope = scope
            self.snapshot.processes = data.processes
            self.worker = process
            self.control = writer
            self.stream = TrafficStream()
            state.options = options
            state.issue = nil
            state.active = true
            state.ready = false
            state.monitored = Set(scope.owners.values.map(\.id))
            state.transactions = []
            state.skipped = 0
            read(output.fileHandleForReading, process)
            watchdog = Task { [weak self] in
                let deadline = ContinuousClock.now.advanced(by: .seconds(90))
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self, self.worker === process else { return }
                    if !self.state.ready && ContinuousClock.now >= deadline {
                        self.stop("Proxy startup timed out. Check macOS Network Extension approval and retry.")
                        return
                    }
                    self.update(self.snapshot)
                }
            }
        } catch { state.issue = error.localizedDescription }
    }

    // A single producer waits for the main actor between reads to bound queued data.
    private func read(_ handle: FileHandle, _ process: Process) {
        Task.detached(priority: .utility) { [weak self] in
            // FileHandle.read(upToCount:) can wait for a full buffer on macOS pipes.
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                if count <= 0 { break }
                let chunk = Data(buffer.prefix(count))
                guard await self?.receive(chunk, process: process) == true else { return }
            }
            await self?.ended(process)
        }
    }

    private func ended(_ process: Process) {
        guard worker === process else { return }
        stop("mitmdump stopped unexpectedly. Check the installation, CA and macOS approval for mitmproxy’s Network Extension.")
    }

    private func receive(_ chunk: Data, process: Process) -> Bool {
        guard worker === process else { return false }
        var batch: [TrafficEnvelope?] = []
        stream.read(chunk) { batch.append($0) }
        var accepted: [TrafficTransaction] = []
        var skipped = 0
        for item in batch {
            if item?.kind == "ready" { state.ready = true; continue }
            if item?.kind == "failed" { stop("The proxy could not update the monitored processes."); return false }
            guard let item, item.kind == "transaction",
                  let transaction = scope?.transaction(item, bodyOwner: state.options.bodyOwner) else {
                skipped += 1
                continue
            }
            accepted.append(transaction)
        }
        if skipped > 0 { state.skipped += skipped }
        if !accepted.isEmpty {
            state.transactions.append(contentsOf: accepted)
            if state.transactions.count > 500 { state.transactions.removeFirst(state.transactions.count - 500) }
        }
        return true
    }

    package func update(_ data: Snapshot) {
        guard var scope, let control, let worker else { return }
        snapshot.processes = data.processes
        scope.update(data, excluding: Int(worker.processIdentifier))
        self.scope = scope
        do {
            let monitored = Set(scope.owners.values.map(\.id))
            if monitored != state.monitored {
                try updates.enqueue(scope.identifiers)
                state.monitored = monitored
            }
            try updates.flush { bytes in
                let count = Darwin.write(control.fileDescriptor, bytes.baseAddress, bytes.count)
                if count < 0 && (errno == EAGAIN || errno == EINTR) { return 0 }
                return count
            }
        } catch { stop(error.localizedDescription) }
    }

    package func stop() { stop(nil) }
    private func stop(_ issue: String?) {
        guard let process = worker else { return }
        worker = nil
        watchdog?.cancel()
        watchdog = nil
        try? control?.close()
        control = nil
        updates = TrafficUpdates()
        if process.isRunning { process.terminate() }
        scope = nil
        snapshot = Snapshot()
        stream = TrafficStream()
        state.active = false
        state.ready = false
        state.monitored = []
        state.issue = issue
    }

    package func reset() {
        stop()
        state.transactions = []
        state.skipped = 0
        state.options = TrafficOptions()
        state.issue = nil
    }
}
