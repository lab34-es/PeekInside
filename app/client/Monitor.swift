import SwiftUI
import Contracts
import NativeUI
import Host
import ProcessListUI
import ProcessDetailsUI
import ActionsUI
import FilePreviewUI
import ConnectionsUI
import TrafficUI
import SubprocessesUI
import LiveCaptureUI
import FullDiskAccessUI

struct Monitor: View {
    @ObservedObject var session: Session
    @Binding var scope: CaptureScope
    @State private var apps: [Int: NSRunningApplication] = [:]
    @State private var selected: UUID?
    @State private var selectedAction: Int?
    @StateObject var inspector = FileInspector()
    private struct Location {
        let id: UUID
        let tab: ActivityTab
        let filter: String
        let allProcesses: Bool

        var tabName: String {
            switch tab {
            case .actions: "Actions"
            case .subprocesses: "Subprocesses"
            case .connections: "Connections"
            case .traffic: "Traffic"
            }
        }
    }
    @State private var history: [Location] = []
    @State private var processQuery = ""
    @State private var activeOnly = false
    @State private var connectionsOnly = false
    @State private var filter = ""
    @State private var tab = ActivityTab.subprocesses
    @State private var includeSubprocesses = false
    @State private var includeNetworkChildren = true
    @State private var includeTrafficHelpers = true
    @State private var allProcesses = false
    @State private var lastPID: Int?
    @State private var captureAfterSetup: CaptureScope?

    private var data: Snapshot { session.data }
    private var live: Bool { session.mode == .browsing || session.mode == .recording }
    private var rows: [ProcessRow] {
        data.processes.values.sorted {
            if $0.name == $1.name { return $0.pid < $1.pid }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        NavigationSplitView {
            ProcessList(rows: rows, apps: apps, selected: Binding(get: { selected }, set: { id in
                if let id { show(id, fromList: true) }
            }), query: $processQuery, activeOnly: tab == .connections ? $connectionsOnly : $activeOnly,
                        connectionCounts: tab == .connections
                            ? session.connectionCounts(includeSubprocesses: includeNetworkChildren && !allProcesses) : nil)
                .navigationSplitViewColumnWidth(min: 218, ideal: 268, max: 400)
        } detail: {
            let actions = selected.map {
                session.actionHistory(for: $0, includeSubprocesses: includeSubprocesses)
            } ?? ActionHistory()
            VStack(spacing: 0) {
                if let selected, let row = data.processes[selected] {
                    detail(row, actions: actions).id(selected)
                } else if data.processes.isEmpty {
                    ProgressView("Reading processes…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("Select a Process", systemImage: "sidebar.left")
                }
                if session.accessDenied {
                    Divider()
                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield").foregroundStyle(.orange).font(.title2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("macOS denied live capture").font(.headline)
                            Text("ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED")
                                .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Spacer()
                        Button("Review Access…", action: session.showCaptureSetup)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 9)
                }
                Divider()
                status(actions)
            }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    backButton
                }
                ToolbarItem { Spacer() }
                ToolbarItemGroup(placement: .primaryAction) {
                    if session.mode == .stopped || session.mode.isFile {
                        Button(action: session.browse) {
                            Label("Show Current Processes", systemImage: "arrow.clockwise")
                        }.help("Return to current processes and clear this session")
                    }
                    CaptureControls(scope: $scope, recording: session.mode == .recording,
                                    waiting: session.mode == .authorizing, setup: session.showCaptureSetup) {
                        if session.mode.busy { session.stop() } else { session.start(scope) }
                    }.disabled(session.mode == .loading)
                }
            }
        }
        .onChange(of: selected) { closePreview() }
        .onChange(of: tab) { closePreview() }
        .onDisappear { closePreview() }
        .onReceive(session.$data) { latest in
            if session.mode == .browsing || session.mode == .authorizing {
                apps = Dictionary(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
                    .map { (Int($0.processIdentifier), $0) }, uniquingKeysWith: { first, _ in first })
            }
            if let selected, latest.processes[selected] != nil { return }
            if !latest.processes.isEmpty { resetSelection(latest) }
        }
        .onChange(of: session.mode) { _, mode in
            if mode.isFile {
                allProcesses = false
                connectionsOnly = false
                apps = [:]
                processQuery = ""
                activeOnly = false
                tab = session.networkArchiveRoot == nil ? .actions : .connections
                if let root = session.networkArchiveRoot {
                    includeNetworkChildren = true
                    selected = root
                    allProcesses = data.processTree(root: root, includeSubprocesses: true).count < data.processes.count
                }
            }
            if mode == .recording && tab != .connections { tab = .actions }
            if mode == .browsing {
                activeOnly = false
                connectionsOnly = false
                allProcesses = false
                tab = .subprocesses
            }
        }
        .sheet(item: $session.captureSetup, onDismiss: {
            if let requested = captureAfterSetup {
                captureAfterSetup = nil
                session.start(requested)
            }
        }) { setup in
            FullDiskAccessGuide(retry: setup == .retry) {
                captureAfterSetup = scope
                session.captureSetup = nil
            }
        }
        .alert(applicationTitle, isPresented: Binding(get: { session.problem != nil },
                                                 set: { if !$0 { session.problem = nil } })) {
            Button("OK") { session.problem = nil }
        } message: { Text(session.problem ?? "") }
    }

    @ViewBuilder private func detail(_ row: ProcessRow, actions: ActionHistory) -> some View {
        let children = data.processes.values.filter { $0.parent == row.id }
        let scope = data.processTree(root: row.id, includeSubprocesses: includeNetworkChildren)
        let selectedCount = session.connectionCount(in: scope)
        ProcessHeader(row, parent: row.parent.flatMap { data.processes[$0] }, image: apps[row.pid]?.icon,
                      live: live) { show($0) }
        let networkCount = tab == .connections && allProcesses ? session.totalConnections : selectedCount
        ActionControls(actionCount: actions.events.count, subprocessCount: children.count,
                       connectionCount: live && session.socketSample == nil && session.totalConnections == 0 ? nil : networkCount,
                       tab: $tab, includeSubprocesses: tab == .connections ? $includeNetworkChildren : $includeSubprocesses,
                       filter: $filter, allProcesses: allProcesses)
        Divider()
        switch tab {
        case .subprocesses:
            SubprocessTable(children, query: filter, live: live, apps: apps) { show($0) }
        case .actions:
            GeometryReader { area in
                let maximum = max(285, area.size.width - 330)
                HSplitView {
                    ActionTable(actions.events, subtreeRoot: includeSubprocesses ? row.id : nil,
                                query: filter, emptyMessage: emptyMessage(for: row, actions: actions),
                                selected: $selectedAction, inspect: inspector.select,
                                clearFilter: { filter = "" }) { show($0) }
                        .frame(minWidth: 225, idealWidth: 460, maxWidth: .infinity)
                    if let preview = inspector.preview {
                        FilePreviewPanel(preview, mode: Binding(get: { inspector.mode }, set: inspector.setMode),
                                         canGoBack: inspector.canGoBack, canGoForward: inspector.canGoForward,
                                         close: closePreview, refresh: inspector.refresh, approve: inspector.approve,
                                         previous: inspector.previousPage, next: inspector.nextPage)
                            .frame(minWidth: min(375, maximum), idealWidth: min(405, maximum), maxWidth: maximum)
                    }
                }
            }
        case .traffic:
            TrafficPanel(session.trafficState, row: row, snapshot: data, includeHelpers: $includeTrafficHelpers,
                         live: live, query: filter,
                         configure: session.configureTraffic,
                         start: session.startTraffic,
                         stop: session.stopTraffic, clear: session.clearTraffic, open: { show($0) })
        case .connections:
            let ids = allProcesses ? Array(data.processes.keys) : scope
            ConnectionPanel(session.connections(in: ids), root: row.id, include: includeNetworkChildren,
                            allProcesses: $allProcesses, selectedCount: selectedCount, total: session.totalConnections,
                            query: $filter, status: session.networkStatus, live: live, running: session.observingConnections,
                            lastSample: session.socketSample, incomplete: session.incompleteSockets(in: ids),
                            dropped: session.droppedConnections, saving: session.savingConnections,
                            plainLog: session.mode.isFile && session.networkArchiveRoot == nil,
                            toggle: {
                                if session.observingConnections { session.pauseConnections() }
                                else { session.observeConnections() }
                            }, refresh: session.refreshConnections, configure: {
                                if session.networkStatus.enabled { session.disableNetworkExtension() }
                                else { session.enableNetworkExtension() }
                            }, save: { session.saveConnections($0, root: row.id, ids: ids, allProcesses: allProcesses) },
                            open: { show($0) })
                .onAppear { if session.socketSample == nil { session.observeConnections() } }
        }
    }

    private func closePreview() {
        inspector.close()
        selectedAction = nil
    }

    private func emptyMessage(for row: ProcessRow, actions: ActionHistory) -> String {
        if actions.total > 0 {
            return "These actions are outside the retained history for this session."
        }
        if session.networkArchiveRoot != nil {
            return "Connection archives contain network activity only. Open an eslogger log to see recorded actions."
        }
        if row.exited && !includeSubprocesses {
            return "This process exited without any recorded actions in this session."
        }
        switch session.mode {
        case .browsing: return "Start a capture to see new activity for this process."
        case .recording: return "Waiting for activity matching the capture options."
        default: return includeSubprocesses
            ? "No actions for this process or its descendants are available in this session."
            : "No actions for this process are available in this session."
        }
    }

    private func status(_ actions: ActionHistory) -> some View {
        HStack(spacing: 7) {
            switch session.mode {
            case .browsing:
                Label("Current processes", systemImage: "desktopcomputer")
                Text(session.observingConnections ? "·  Observing connections" : "·  Capture off")
            case .authorizing:
                ProgressView().controlSize(.small)
                Text("Waiting for authorization and the first event…")
            case .loading:
                ProgressView().controlSize(.small)
                Text("Opening log…")
                Button("Cancel", action: session.stop).buttonStyle(.link)
            case .recording:
                Image(systemName: "record.circle.fill").foregroundStyle(.red)
                Text("Recording  ·  \(scope.rawValue)")
            case .stopped:
                Label("Capture stopped", systemImage: "stop.circle")
            case .file(let name):
                Label(name, systemImage: "doc.text").lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if session.trafficState.active {
                Button(action: session.stopTraffic) {
                    Label("Stop Traffic", systemImage: "stop.circle.fill").foregroundStyle(.red)
                }.buttonStyle(.link)
            }
            if data.skipped > 0 { Text("\(data.skipped) skipped").foregroundStyle(.orange) }
            if data.total > 0 {
                Text("\(data.total) events").monospacedDigit()
                if tab == .actions, actions.total > actions.events.count {
                    Text("·  \(actions.events.count) of \(actions.total) actions retained")
                        .help("Older actions were removed to keep the session’s memory use bounded.")
                }
            }
        }
        .foregroundStyle(.secondary).font(.callout).padding(.horizontal, 15).frame(height: 32)
    }

    private func resetSelection(_ latest: Snapshot) {
        let rows = latest.processes.values
        let counts = Dictionary(grouping: rows.compactMap(\.parent), by: { $0 }).mapValues(\.count)
        let chosen: ProcessRow?
        if let root = session.networkArchiveRoot, let process = latest.processes[root] {
            chosen = process
        } else if session.mode == .loading {
            chosen = rows.max { $0.count < $1.count }
        } else if let lastPID, let previous = rows.first(where: { $0.pid == lastPID }) {
            chosen = previous
        } else {
            chosen = rows.filter { apps[$0.pid] != nil && counts[$0.id] != nil }
                .max { counts[$0.id, default: 0] < counts[$1.id, default: 0] }
                ?? rows.max { counts[$0.id, default: 0] < counts[$1.id, default: 0] }
        }
        history = []
        filter = ""
        selected = chosen?.id
        lastPID = chosen?.pid
    }

    private func show(_ id: UUID, fromList: Bool = false) {
        guard id != selected || (tab == .connections && allProcesses), let row = data.processes[id] else { return }
        if let selected {
            history.append(Location(id: selected, tab: tab, filter: filter, allProcesses: allProcesses))
            if history.count > 100 { history.removeFirst() }
        }
        if !fromList { processQuery = ""; activeOnly = false; connectionsOnly = false }
        allProcesses = false
        filter = ""
        selected = id
        lastPID = row.pid
        if tab != .connections && tab != .traffic {
            let showChildren = session.mode == .browsing
                || (!includeSubprocesses && row.retainedCount == 0 && data.processes.values.contains { $0.parent == id })
            tab = showChildren ? .subprocesses : .actions
        }
    }

    @ViewBuilder private var backButton: some View {
        // A browsing refresh may have removed the most recent process.
        if let index = history.lastIndex(where: { data.processes[$0.id] != nil }),
           let row = data.processes[history[index].id] {
            let location = history[index]
            let all = location.tab == .connections && location.allProcesses
            let destination = all ? "All Processes" : "\(row.name) (\(row.pid))"
            let label = "Back to \(destination) · \(location.tabName)"
            Button {
                history.removeSubrange(index...)
                processQuery = ""
                activeOnly = false
                connectionsOnly = false
                allProcesses = location.allProcesses
                selected = location.id
                lastPID = row.pid
                tab = location.tab
                filter = location.filter
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                    Text("Back to \(destination)").truncationMode(.middle).frame(maxWidth: 205)
                    Text("· \(location.tabName)").foregroundStyle(.secondary).fixedSize()
                }.lineLimit(1)
            }
            .accessibilityLabel(label)
            .keyboardShortcut("[", modifiers: .command)
            .help("\(label) (⌘[)")
        }
    }
}
