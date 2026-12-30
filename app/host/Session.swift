import Foundation
import Combine
import Contracts
import ActivityHost
import ActionsHost
import ConnectionsHost
import TrafficHost
import ProcessListHost
import LiveCaptureHost
import LogImportHost

protocol CaptureStream {
    func connect() async throws
    func read() throws -> Data?
    var diagnostic: String { get }
}

extension Capture: CaptureStream {}

@MainActor
package final class Session: ObservableObject {
    package enum CaptureSetup: String, Identifiable {
        case manual, retry
        package var id: String { rawValue }
    }

    package enum Mode: Equatable {
        case browsing, authorizing, recording, stopped, loading, file(String)
        package var busy: Bool { self == .authorizing || self == .recording || self == .loading }
        package var isFile: Bool { if case .file = self { return true }; return false }
    }

    @Published package private(set) var data = Snapshot() {
        didSet { combinedHistory = nil }
    }
    @Published package private(set) var mode: Mode = .browsing
    @Published package var problem: String?
    @Published package var captureSetup: CaptureSetup?
    @Published package private(set) var accessDenied = false
    @Published package private(set) var networkArchiveRoot: UUID?
    @Published package private(set) var observingConnections = false
    @Published package private(set) var socketSample: Date?
    @Published package private(set) var savingConnections = false
    private let traffic = TrafficCapture()
    package var trafficState: TrafficState { traffic.state }
    package func configureTraffic(_ action: CertificateAction) { traffic.configure(action) }
    package func startTraffic(options: TrafficOptions) {
        guard mode == .browsing || mode == .recording else { return }
        traffic.start(data: data, options: options)
    }
    package func stopTraffic() { traffic.stop() }
    package func clearTraffic() { traffic.reset() }

    private let network = NetworkCapture()
    private var socketWork: Task<Void, Never>?
    private var offeredSetup = false
    private var work: Task<Void, Never>?
    private var previous: Mode = .browsing
    private var captureID: UUID?
    private var combinedHistory: (root: UUID, history: ActionHistory)?
    private let makeCapture: @Sendable (CaptureScope) throws -> any CaptureStream

    package convenience init() {
        self.init(makeCapture: { Capture($0) })
    }

    init(makeCapture: @escaping @Sendable (CaptureScope) throws -> any CaptureStream) {
        self.makeCapture = makeCapture
        traffic.onChange = { [weak self] in self?.objectWillChange.send() }
        network.onChange = { [weak self] in
            guard let self else { return }
            if self.network.index.processes.count != self.data.processes.count {
                self.data.processes = self.network.index.processes
            } else {
                self.objectWillChange.send()
            }
        }
        browse()
    }

    deinit { work?.cancel(); socketWork?.cancel() }

    package func actionHistory(for id: UUID, includeSubprocesses: Bool) -> ActionHistory {
        // Typing in either search field should not rebuild a large process tree.
        if includeSubprocesses, let cached = combinedHistory, cached.root == id { return cached.history }
        let history = ActionTimeline.history(in: data, for: id, includeSubprocesses: includeSubprocesses)
        if includeSubprocesses { combinedHistory = (id, history) }
        return history
    }

    package func browse() {
        work?.cancel()
        captureID = nil
        resetNetwork()
        mode = .browsing
        refreshProcesses()
    }

    private func refreshProcesses() {
        work = Task.detached(priority: .utility) { [weak self] in
            let index = ActivityIndex()
            while !Task.isCancelled {
                index.refresh(RunningProcesses.read())
                await self?.publish(index.snapshot)
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    package func open(_ url: URL) {
        guard !mode.busy else { return }
        begin(.loading)
        work = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                if url.pathExtension.lowercased() == "esconnections" {
                    let archive = try ConnectionArchive.read(from: url)
                    await self?.showArchive(archive, name: url.lastPathComponent)
                    return
                }
                let index = ActivityIndex()
                try LogFile.read(url) { index.feed($0) }
                index.feed(Data(), final: true)
                guard index.snapshot.total > 0 else {
                    await self?.failed("No eslogger events were found. Choose a JSON Lines file with one event per line.")
                    return
                }
                await self?.publish(index.snapshot, as: .file(url.lastPathComponent))
            } catch { await self?.failed(error.localizedDescription) }
        }
    }

    package func showCaptureSetup() {
        guard !mode.busy else { return }
        captureSetup = accessDenied ? .retry : .manual
        offeredSetup = true
    }

    package func start(_ scope: CaptureScope) {
        guard !mode.busy, captureSetup == nil else { return }
        begin(.authorizing)
        accessDenied = false
        let id = UUID()
        captureID = id
        work = Task.detached(priority: .userInitiated) { [weak self, makeCapture] in
            do {
                let capture = try makeCapture(scope)
                try await capture.connect()
                let index = ActivityIndex()
                index.refresh(RunningProcesses.read())
                var last = ContinuousClock.now
                var started = false
                while !Task.isCancelled, let chunk = try capture.read() {
                    index.feed(chunk)
                    if index.snapshot.total > 0 && (!started || last.duration(to: .now) >= .milliseconds(350)) {
                        await self?.publish(index.snapshot, as: .recording)
                        started = true
                        last = .now
                    }
                }
                if !Task.isCancelled { index.feed(Data(), final: true) }
                if index.snapshot.total > 0 {
                    await self?.finish(index.snapshot, id: id)
                } else {
                    await self?.captureFailed(.init(diagnostic: capture.diagnostic))
                }
            } catch is CancellationError {
                await self?.failed(nil)
            } catch let issue as CaptureStartupIssue {
                await self?.captureFailed(issue)
            } catch { await self?.failed(error.localizedDescription) }
        }
    }

    private func captureFailed(_ issue: CaptureStartupIssue) {
        guard !Task.isCancelled else { return }
        switch issue {
        case .fullDiskAccess:
            failed(nil)
            accessDenied = true
            // After a retry, keep the specific denial visible without
            // continually reopening the sheet the user just completed.
            if !offeredSetup {
                offeredSetup = true
                captureSetup = .retry
            }
        case .other(let message):
            failed(message)
        }
    }

    package func stop() {
        traffic.stop()
        work?.cancel()
        if mode == .recording { pauseConnections(); mode = .stopped }
        else { captureID = nil; restore() }
    }

    // Flush the final batch on Stop, but never into a different session.
    private func finish(_ snapshot: Snapshot, id: UUID) {
        guard captureID == id else { return }
        traffic.stop()
        if mode == .authorizing { resetNetwork() }
        pauseConnections()
        mergeProcesses(snapshot)
        mode = .stopped
        captureID = nil
        offeredSetup = false
    }

    private func begin(_ next: Mode) {
        traffic.stop()
        work?.cancel()
        captureID = nil
        previous = mode
        mode = next
    }

    private func publish(_ snapshot: Snapshot, as newMode: Mode? = nil) {
        guard !Task.isCancelled else { return }
        if newMode == .recording { offeredSetup = false }
        if let newMode, mode != newMode { resetNetwork() }
        mergeProcesses(snapshot)
        if let newMode, mode != newMode { mode = newMode }
        if newMode == .recording, socketSample == nil, !observingConnections { observeConnections() }
    }

    private func restore() {
        mode = previous
        if previous == .browsing { refreshProcesses() }
    }

    private func failed(_ message: String?) {
        guard !Task.isCancelled else { return }
        traffic.stop()
        if mode == .recording { pauseConnections(); mode = .stopped } else { restore() }
        problem = message
    }

    private func mergeProcesses(_ snapshot: Snapshot) {
        var merged = snapshot
        let trafficOwners = Set(traffic.state.transactions.map(\.owner))
        network.index.synchronize(snapshot.processes, retaining: trafficOwners)
        merged.processes = network.index.processes
        data = merged
        traffic.update(merged)
    }

    private func resetNetwork() {
        traffic.reset()
        pauseConnections()
        network.index = ConnectionIndex()
        networkArchiveRoot = nil
        socketSample = nil
    }

    package var networkStatus: NetworkStatus { network.status }
    package var droppedConnections: Int { network.index.dropped }
    package var totalConnections: Int { network.index.count }
    package func connectionCounts(includeSubprocesses: Bool) -> [UUID: Int] {
        network.index.counts(includeSubprocesses: includeSubprocesses)
    }
    package func connectionCount(in ids: [UUID]) -> Int { network.index.count(in: ids) }

    package func connections(in ids: [UUID]) -> [ConnectionRow] { network.index.history(for: ids) }
    package func incompleteSockets(in ids: [UUID]) -> Int { network.index.inaccessible.intersection(ids).count }
    package func enableNetworkExtension() { network.enable() }
    package func disableNetworkExtension() { network.disable() }

    // Begin with the first visit to Connections or the start of live capture.
    // Sampling continues when the user changes tabs, until paused or stopped.
    package func observeConnections() {
        guard !observingConnections, mode == .browsing || mode == .recording else { return }
        observingConnections = true
        network.setReading(true)
        network.inspect()
        startSocketReader()
    }

    package func refreshConnections() {
        guard mode == .browsing || mode == .recording else { return }
        if observingConnections { startSocketReader() } else { observeConnections() }
    }

    private func startSocketReader() {
        socketWork?.cancel()
        let index = network.index
        socketWork = Task { [weak self] in
            while !Task.isCancelled {
                let ids = Array(index.processes.keys)
                await index.refresh(ids)
                guard !Task.isCancelled, self?.network.index === index else { return }
                self?.socketSample = Date()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    package func pauseConnections() {
        socketWork?.cancel()
        socketWork = nil
        observingConnections = false
        network.setReading(false)
    }

    package func saveConnections(_ url: URL, root: UUID, ids: [UUID], allProcesses: Bool = false) {
        guard !savingConnections, ids.contains(root), data.processes[root] != nil else { return }
        savingConnections = true
        let rows = connections(in: ids)
        var savedIDs = ids
        if allProcesses {
            // Avoid exporting metadata for unrelated idle processes. Keep the
            // selection and the ancestry needed to navigate observed branches.
            var keep = Set<UUID>()
            for id in Set(rows.map(\.processID)).union([root]) {
                var next: UUID? = id
                while let current = next, keep.insert(current).inserted {
                    next = data.processes[current]?.parent
                }
            }
            savedIDs = ids.filter { keep.contains($0) }
        }
        let archive = ConnectionArchive(root: root, processes: savedIDs.compactMap { data.processes[$0] },
                                        connections: rows)
        Task { [weak self] in
            do { try await Task.detached(priority: .utility) { try archive.write(to: url) }.value }
            catch { self?.problem = error.localizedDescription }
            self?.savingConnections = false
        }
    }

    private func showArchive(_ archive: ConnectionArchive, name: String) {
        guard !Task.isCancelled else { return }
        resetNetwork()
        network.index = ConnectionIndex(archive: archive)
        networkArchiveRoot = archive.root
        var snapshot = Snapshot()
        snapshot.processes = network.index.processes
        data = snapshot
        mode = .file(name)
    }
}
