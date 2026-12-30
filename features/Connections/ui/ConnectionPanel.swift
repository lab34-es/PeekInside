import SwiftUI
import Contracts

package struct ConnectionPanel: View {
    private let rows: [ConnectionRow]
    private let root: UUID
    private let include: Bool
    @Binding private var allProcesses: Bool
    @Binding private var query: String
    private let selectedCount: Int
    private let total: Int
    private let status: NetworkStatus
    private let live: Bool
    private let running: Bool
    private let lastSample: Date?
    private let incomplete: Int
    private let dropped: Int
    private let saving: Bool
    private let plainLog: Bool
    private let toggle: () -> Void
    private let refresh: () -> Void
    private let configure: () -> Void
    private let save: (URL) -> Void
    private let open: (UUID) -> Void

    @State private var filter = ConnectionFilter.all
    @State private var information = false

    package init(_ rows: [ConnectionRow], root: UUID, include: Bool, allProcesses: Binding<Bool>,
                 selectedCount: Int, total: Int, query: Binding<String>, status: NetworkStatus,
                 live: Bool, running: Bool, lastSample: Date?, incomplete: Int, dropped: Int, saving: Bool,
                 plainLog: Bool, toggle: @escaping () -> Void, refresh: @escaping () -> Void, configure: @escaping () -> Void,
                 save: @escaping (URL) -> Void, open: @escaping (UUID) -> Void) {
        self.rows = rows
        self.root = root
        self.include = include
        _query = query
        _allProcesses = allProcesses
        self.selectedCount = selectedCount
        self.total = total
        self.status = status
        self.live = live
        self.running = running
        self.lastSample = lastSample
        self.incomplete = incomplete
        self.dropped = dropped
        self.saving = saving
        self.plainLog = plainLog
        self.toggle = toggle
        self.refresh = refresh
        self.configure = configure
        self.save = save
        self.open = open
    }

    private var message: String {
        if plainLog { return "This eslogger file has no connection history. Open a .esconnections archive or return to current processes." }
        if !query.isEmpty || filter != .all { return "Try another filter, IP address, port, or process." }
        if live && lastSample == nil && running { return "Reading local sockets…" }
        if live && !running { return "Connection observation is paused." }
        if incomplete > 0 { return "macOS limited visibility for this selection. Some sockets may not be visible." }
        if !allProcesses && total > 0 { return "No sockets for this selection. Other processes have \(total) recorded connections." }
        if live && running { return "No TCP or UDP sockets observed yet." }
        return "No connections were observed for this selection."
    }

    private var emptyButton: String? {
        if plainLog { return nil }
        if !query.isEmpty || filter != .all { return "Clear Filters" }
        if !allProcesses && total > 0 { return "Show All Connections (\(total))" }
        if live && !running { return "Resume Observation" }
        if live && lastSample != nil { return "Refresh Now" }
        return nil
    }

    private func recover() {
        if !query.isEmpty || filter != .all { query = ""; filter = .all }
        else if !allProcesses && total > 0 { allProcesses = true }
        else if live { refresh() }
    }

    private var summary: String {
        guard live else { return "Recorded state" }
        guard running else { return "Paused" }
        switch status {
        case .monitoring: return "Live flows + ports"
        case .connecting: return "Connecting…"
        case .activating, .needsApproval: return "Approval pending"
        case .disconnected: return "Extension offline"
        default: return lastSample != nil ? "Socket snapshots" : "Reading sockets…"
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.title = "Save Connections"
        panel.nameFieldStringValue = "Connections.esconnections"
        let scope = allProcesses ? "all observed processes" : include ? "this process and its descendants" : "this process"
        panel.message = "Save the full history for \(scope), including IP addresses and hostnames."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            save(url.pathExtension.lowercased() == "esconnections" ? url : url.appendingPathExtension("esconnections"))
        }
    }

    private var scopePicker: some View {
        Picker("Connection scope", selection: $allProcesses) {
            Text("Selected (\(selectedCount))").tag(false)
            Text("All Processes (\(total))").tag(true)
        }
        .labelsHidden().pickerStyle(.segmented).fixedSize()
        .help("Show connections for the selection or all observed processes")
    }

    private var statusPicker: some View {
        Picker("Connection status", selection: $filter) {
            ForEach(ConnectionFilter.allCases, id: \.self) { state in Text(state.rawValue).tag(state) }
        }
        .labelsHidden()
        .help("Listening includes bound UDP ports. External shows non-loopback bindings, regardless of firewall or router rules.")
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            if live {
                if running {
                    Button(action: refresh) { Label("Refresh Now", systemImage: "arrow.clockwise") }
                        .help("Refresh sockets now")
                }
                Button(action: toggle) {
                    Label(running ? "Pause Observation" : "Resume Observation",
                          systemImage: running ? "pause.fill" : "play.fill")
                }
                .help(running ? "Pause connection observation" : "Resume connection observation")
            }
            Button(action: export) { Label("Save Connections…", systemImage: "square.and.arrow.down") }
                .disabled(rows.isEmpty || saving).help("Save Connections…")
            Button { information = true } label: { Label("About Connections", systemImage: "info.circle") }
                .help("How connections are observed and how to set up Network Extension")
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless).fixedSize()
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                scopePicker
                statusPicker.pickerStyle(.segmented).fixedSize()
                Spacer(minLength: 0)
                buttons
            }
            HStack(spacing: 8) {
                scopePicker
                statusPicker.pickerStyle(.menu).frame(width: 97)
                Spacer(minLength: 0)
                buttons
            }
            VStack(alignment: .leading) {
                HStack { scopePicker; Spacer(); buttons }
                statusPicker.pickerStyle(.segmented).fixedSize()
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 16).padding(.vertical, 9)
    }

    package var body: some View {
        let results = rows.filter { filter.includes($0) && $0.matches(query) }
        VStack(spacing: 0) {
            controls
            Divider()
            ConnectionTable(rows: results, root: allProcesses ? nil : root, include: include || allProcesses,
                            message: message, emptyButton: emptyButton, recover: recover, open: open)
            Divider()
            HStack(spacing: 10) {
                Button { information = true } label: {
                    Label(summary, systemImage: status == .monitoring && running ? "waveform.path" : "network")
                }.buttonStyle(.link)
                if let lastSample, live {
                    Text(lastSample, format: .dateTime.hour().minute().second()).monospacedDigit()
                        .help("Last socket snapshot")
                }
                if incomplete > 0 { Text("\(incomplete) limited").foregroundStyle(.orange).help("macOS limited socket access for these processes.") }
                if dropped > 0 { Text("\(dropped) unavailable").foregroundStyle(.orange).help("Some older connections or flow updates could not be retained.") }
                Spacer()
                Text("\(results.count) of \(rows.count)").monospacedDigit()
            }
            .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 30)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $information) {
            ConnectionGuide(status: status, live: live, configure: configure)
        }
    }
}

private struct ConnectionGuide: View {
    let status: NetworkStatus
    let live: Bool
    let configure: () -> Void
    @Environment(\.dismiss) private var dismiss

    @ViewBuilder private var setup: some View {
        switch status {
        case .needsSigning:
            Text("This local build works without an Apple Developer membership. Live flow events require an app and extension signed with the Network Extensions capability.")
            Link("Apple’s signing requirements", destination: URL(string: "https://developer.apple.com/documentation/technotes/tn3134-network-extension-provider-deployment")!)
        case .needsApplicationsFolder:
            Text("Move this signed copy to Applications, then reopen it to enable the network extension.")
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
        case .needsApproval:
            Text("Approve PeekInside under Network Extensions in System Settings, then approve the network filter.")
            Button("Open System Settings") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
            }
        case .restartRequired: Text("macOS needs a restart to finish installing the extension.")
        case .activating, .connecting, .stopping:
            HStack { ProgressView().controlSize(.small); Text("Waiting for macOS…") }
        case .failed(let reason), .disconnected(let reason):
            Text(reason).foregroundStyle(.secondary).textSelection(.enabled)
        case .monitoring: Text("The network extension is enabled.")
        case .ready: Text("Enable the extension and approve both macOS requests to observe new flows.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Connections", systemImage: "network").font(.title2.bold())
            Text("Socket snapshots").font(.headline)
            Text("PeekInside checks visible sockets about once per second while observation is running. Short connections can be missed. “Likely in” and “Likely out” are estimates based on listening ports.")
            Text("Listening includes TCP listeners and bound UDP ports. External means the address is not limited to loopback. A firewall or router can still prevent access.")
            Divider()
            Text("Network Extension").font(.headline)
            Text("The optional system-wide filter allows all flows. It reports connection metadata while PeekInside is observing. It doesn’t read message contents. The filter stays enabled until disabled.")
            setup
            HStack {
                if live && status != .needsSigning && status != .needsApplicationsFolder && status != .restartRequired {
                    Button(status.enabled ? "Disable Network Extension" : "Enable Network Extension", action: configure)
                        .disabled(status.working)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 495).fixedSize(horizontal: false, vertical: true)
    }
}
