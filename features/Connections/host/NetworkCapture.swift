import Foundation
import Darwin
import Security
import NetworkExtension
import SystemExtensions
import Contracts
import ConnectionsWire

// Installing or enabling a system-wide filter always requires an explicit UI action.
// Local builds never submit an OSSystemExtensionRequest or alter network settings.
@MainActor
package final class NetworkCapture: NSObject, @preconcurrency OSSystemExtensionRequestDelegate {
    private let identity: NetworkIdentity?
    private var request: OSSystemExtensionRequest?
    private var client: NSXPCConnection?
    private var generation = UUID()
    private var cursor: Int64 = 0
    private var epoch = ""
    private var retry: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var reading = false
    private var configured = false
    package var onChange: (() -> Void)?
    package var index = ConnectionIndex()
    package private(set) var status: NetworkStatus {
        didSet { if oldValue != status { onChange?() } }
    }

    override package init() {
        let config = NetworkIdentity()
        let signed: Bool
        if let config, Bundle.main.bundleIdentifier == config.app, let task = SecTaskCreateFromSelf(nil),
           let values = SecTaskCopyValueForEntitlement(task, "com.apple.developer.networking.networkextension" as CFString, nil) as? [String],
           let installer = SecTaskCopyValueForEntitlement(task, "com.apple.developer.system-extension.install" as CFString, nil) as? Bool {
            signed = installer && (values.contains("content-filter-provider") || values.contains("content-filter-provider-systemextension"))
        } else { signed = false }
        identity = signed ? config : nil
        if !signed { status = .needsSigning }
        else if !Bundle.main.bundleURL.standardizedFileURL.path.hasPrefix("/Applications/") {
            status = .needsApplicationsFolder
        } else { status = .ready }
        super.init()
    }

    deinit {
        retry?.cancel()
        timeout?.cancel()
        client?.invalidate()
    }

    package func inspect() {
        guard identity != nil, status == .ready else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let manager = NEFilterManager.shared()
                try await manager.loadFromPreferences()
                guard self.status == .ready, manager.isEnabled,
                      manager.providerConfiguration?.filterDataProviderBundleIdentifier == self.identity?.provider,
                      (manager.providerConfiguration?.vendorConfiguration?["observerUID"] as? NSNumber)?.uint32Value == getuid()
                else { return }
                self.configured = true
                if self.reading { self.connect() }
            } catch { self.status = .failed(error.localizedDescription) }
        }
    }

    package func enable() {
        guard let identity, status != .needsApplicationsFolder, !status.working, !status.enabled else { return }
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: identity.provider, queue: .main)
        self.request = request
        status = .activating
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    package func disable() {
        guard configured || status.enabled else { return }
        status = .stopping
        disconnect()
        configure(enabled: false)
    }

    private func configure(enabled: Bool) {
        guard let identity else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let manager = NEFilterManager.shared()
                try await manager.loadFromPreferences()
                if let existing = manager.providerConfiguration?.filterDataProviderBundleIdentifier,
                   existing != identity.provider {
                    self.status = .failed("A different network filter owns this configuration.")
                    return
                }
                if enabled {
                    let settings = NEFilterProviderConfiguration()
                    settings.filterSockets = true
                    settings.filterPackets = false
                    settings.filterDataProviderBundleIdentifier = identity.provider
                    settings.vendorConfiguration = ["observerUID": NSNumber(value: getuid())]
                    manager.providerConfiguration = settings
                    manager.localizedDescription = "PeekInside Connections"
                    manager.grade = .inspector
                }
                manager.isEnabled = enabled
                try await manager.saveToPreferences()
                self.configured = enabled
                if enabled && self.reading { self.connect() }
                else { self.status = .ready }
            } catch {
                self.status = enabled ? .failed(error.localizedDescription) : .disconnected(error.localizedDescription)
            }
        }
    }

    package func setReading(_ enabled: Bool) {
        guard reading != enabled else { return }
        reading = enabled
        if !enabled { disconnect() }
        else if configured { connect() }
    }

    package func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        if self.request === request { status = .needsApproval }
    }

    package func request(_ request: OSSystemExtensionRequest,
                         actionForReplacingExtension existing: OSSystemExtensionProperties,
                         withExtension replacement: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        existing.bundleVersion.compare(replacement.bundleVersion, options: .numeric) == .orderedDescending ? .cancel : .replace
    }

    package func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        guard self.request === request else { return }
        self.request = nil
        if result == .completed {
            status = .activating
            configure(enabled: true)
        } else { status = .restartRequired }
    }

    package func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        guard self.request === request else { return }
        self.request = nil
        status = .failed(error.localizedDescription)
    }

    private func disconnect() {
        generation = UUID()
        retry?.cancel()
        timeout?.cancel()
        client?.invalidate()
        client = nil
        epoch = ""
        cursor = 0
    }

    private func connect() {
        guard let identity, configured, reading else { return }
        disconnect()
        let id = generation
        let xpc = NSXPCConnection(machServiceName: identity.service, options: .privileged)
        client = xpc
        xpc.setCodeSigningRequirement(identity.peerRequirement(forApp: false))
        xpc.remoteObjectInterface = NSXPCInterface(with: FlowService.self)
        let interrupted: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.lost(id) }
        }
        xpc.invalidationHandler = interrupted
        xpc.interruptionHandler = interrupted
        status = .connecting
        xpc.resume()
        receive(id)
    }

    private func lost(_ id: UUID) {
        guard id == generation, configured, reading else { return }
        disconnect()
        index.interruptFlows()
        status = .disconnected("Waiting for the network extension. Socket snapshots are still available.")
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.connect() }
        }
    }

    private func receive(_ id: UUID) {
        guard id == generation, let client else { return }
        guard let proxy = client.remoteObjectProxyWithErrorHandler({ [weak self] _ in
            Task { @MainActor in self?.lost(id) }
        }) as? FlowService else { lost(id); return }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.lost(id) }
        }
        proxy.read(epoch: epoch, after: cursor) { [weak self] data in
            let batch = try? JSONDecoder().decode(FlowBatch.self, from: data)
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.timeout?.cancel()
                guard let batch else { self.lost(id); return }
                let restarted = !self.epoch.isEmpty && self.epoch != batch.epoch
                self.epoch = batch.epoch
                self.cursor = batch.cursor
                self.status = .monitoring
                if !batch.records.isEmpty || restarted || batch.lost > 0 {
                    self.index.apply(batch, restarted: restarted)
                    self.onChange?()
                }
                self.retry = Task { [weak self] in
                    if !batch.more { try? await Task.sleep(for: .milliseconds(300)) }
                    if !Task.isCancelled { self?.receive(id) }
                }
            }
        }
    }
}
