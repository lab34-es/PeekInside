import SwiftUI
import Contracts
import AppKit

extension Snapshot {
    // A browser can delegate networking to a helper inside its own app.
    // Both the bundle path and the process ancestry must match this instance.
    func trafficHelpers(for row: ProcessRow) -> Set<UUID> {
        let directory = (row.info.path as NSString).deletingLastPathComponent
        guard directory.hasSuffix(".app/Contents/MacOS") else { return [] }
        let contents = (directory as NSString).deletingLastPathComponent + "/"
        let descendants = processTree(root: row.id, includeSubprocesses: true).dropFirst()
        return Set(descendants.filter { id in
            guard let path = processes[id]?.info.path, path != row.info.path else { return false }
            return path.hasPrefix(contents) && !path.contains("/../")
        })
    }
}

extension TrafficState {
    // Scope retained history before search and protocol filters so Export and
    // the inspector use the same process instances as the table.
    func scoped(to id: UUID, helpers: Set<UUID> = []) -> TrafficState {
        var result = self
        result.transactions = transactions.filter { $0.owner == id || helpers.contains($0.owner) }
        return result
    }
}

package struct TrafficPanel: View {
    private let state: TrafficState
    private let row: ProcessRow
    private let query: String
    private let live: Bool
    private let configure: (CertificateAction) -> Void
    private let start: (TrafficOptions) -> Void
    private let stop: () -> Void
    private let clear: () -> Void
    private let open: (UUID) -> Void
    private let hasHistory: Bool
    private let helpers: Set<UUID>
    private let hasHiddenHelperTraffic: Bool
    @Binding private var includeHelpers: Bool
    @State private var confirmingClear = false
    @State private var setup = false
    @State private var selected: UUID?
    @State private var filter = "All"
    @State private var saveError: String?

    package init(_ state: TrafficState, row: ProcessRow, snapshot: Snapshot, includeHelpers: Binding<Bool>,
                 live: Bool, query: String,
                 configure: @escaping (CertificateAction) -> Void, start: @escaping (TrafficOptions) -> Void,
                 stop: @escaping () -> Void, clear: @escaping () -> Void, open: @escaping (UUID) -> Void) {
        let helpers = snapshot.trafficHelpers(for: row)
        self.helpers = helpers
        _includeHelpers = includeHelpers
        self.state = state.scoped(to: row.id, helpers: includeHelpers.wrappedValue ? helpers : [])
        hasHiddenHelperTraffic = !includeHelpers.wrappedValue && state.transactions.contains { helpers.contains($0.owner) }
        self.row = row
        self.live = live
        self.query = query
        self.configure = configure
        self.start = start
        self.stop = stop
        self.clear = clear
        self.open = open
        hasHistory = !state.transactions.isEmpty
    }

    private var monitoringSelection: Bool {
        state.monitored.contains(row.id) || (includeHelpers && !state.monitored.isDisjoint(with: helpers))
    }

    private var rows: [TrafficTransaction] {
        state.transactions.reversed().filter { item in
            let e = item.event
            switch filter {
            case "Errors" where e.error == nil && (e.status ?? 0) < 400: return false
            case "WebSocket" where e.version != "WebSocket": return false
            case "HTTP", "HTTPS": if !e.url.hasPrefix(filter.lowercased() + "://") { return false }
            default: break
            }
            return query.isEmpty || "\(item.name) \(item.pid) \(e.method) \(e.url) \(e.status ?? 0) \(e.error ?? "")"
                .localizedCaseInsensitiveContains(query)
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Traffic.json"
        let scope = includeHelpers && !helpers.isEmpty ? "\(row.name) and its app helpers" : "\(row.name) (\(row.pid))"
        panel.message = "Export \(state.transactions.count) retained transactions for \(scope), including filtered rows and captured bodies. This file may contain private data."
        let data = state.transactions
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try JSONEncoder().encode(data).write(to: url, options: .atomic) }
            catch { saveError = error.localizedDescription }
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            if state.active {
                Button(action: stop) { Label("Stop", systemImage: "stop.fill") }
            } else {
                Button { setup = true } label: { Label("Set Up Traffic…", systemImage: "lock.shield") }
                    .disabled(!live)
            }
            Spacer()
            Picker("Protocol", selection: $filter) {
                ForEach(["All", "HTTP", "HTTPS", "WebSocket", "Errors"], id: \.self) { Text($0) }
            }.labelsHidden().frame(width: 115)
            Button(action: export) { Label("Export", systemImage: "square.and.arrow.up") }
                .disabled(state.transactions.isEmpty)
            Button("Clear All…") { confirmingClear = true }
                .disabled(state.active || !hasHistory)
                .confirmationDialog("Clear traffic history for all processes?", isPresented: $confirmingClear,
                                    titleVisibility: .visible) {
                    Button("Clear All", role: .destructive, action: clear)
                }
        }.padding(.horizontal, 16).padding(.vertical, 9)
    }

    @ViewBuilder private var summary: some View {
        if state.active || hasHistory {
            HStack(spacing: 6) {
                Circle().fill(state.active ? (state.ready ? Color.green : .orange) : .secondary).frame(width: 8)
                if state.active {
                    Text(state.ready ? "Monitoring" : "Starting…").bold()
                    Text("\(state.monitored.count) processes")
                } else {
                    Text("Last capture").bold()
                }
                if state.options.bodyOwner == row.id {
                    Image(systemName: "doc.text").help("Body previews enabled for this process")
                }
                Spacer()
                if !helpers.isEmpty {
                    Toggle("Include app helpers", isOn: $includeHelpers)
                        .toggleStyle(.switch).controlSize(.small)
                        .help("Include requests from subprocesses inside this app bundle. The Process column shows the actual owner.")
                }
                Text("\(state.transactions.count) retained")
                if state.skipped > 0 {
                    Text("· \(state.skipped) skipped overall").foregroundStyle(.orange)
                        .help("Malformed or unattributed activity was omitted across all processes.")
                }
            }.font(.callout).padding(.horizontal, 16).frame(height: 26)
        }
        if let issue = state.issue {
            Text(issue).foregroundStyle(.orange).textSelection(.enabled).padding(.horizontal, 16).padding(.bottom, 6)
        }
    }

    private func table(_ items: [TrafficTransaction]) -> some View {
        Table(items, selection: $selected) {
            TableColumn("Time") { item in
                Text(Date(timeIntervalSince1970: item.event.time), style: .time).monospacedDigit()
            }.width(min: 60, ideal: 84)
            TableColumn("Process") { item in
                Text("\(item.name) (\(item.pid))").lineLimit(1).truncationMode(.middle)
            }.width(min: 65, ideal: 125)
            TableColumn("Method") { Text($0.event.method) }.width(min: 48, ideal: 65)
            TableColumn("Status") { item in
                Text(item.event.status.map(String.init) ?? (item.event.error == nil ? "—" : "Error"))
                    .foregroundStyle(item.event.error != nil || (item.event.status ?? 0) >= 400 ? Color.orange : .primary)
            }.width(min: 42, ideal: 50)
            TableColumn("URL") { Text($0.event.url).lineLimit(1).truncationMode(.middle) }.width(min: 85, ideal: 290)
            TableColumn("Time (ms)") { Text(($0.event.duration * 1000).formatted(.number.precision(.fractionLength(0)))) }
                .width(min: 55, ideal: 75)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let item = items.first(where: { ids.contains($0.id) }) {
                if item.owner != row.id {
                    Button("Show Process") { open(item.owner) }
                }
                Button("Copy URL") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.event.url, forType: .string)
                }
            }
        }
    }

    package var body: some View {
        let items = rows
        VStack(spacing: 0) {
            controls
            summary
            Divider()
            if items.isEmpty {
                ContentUnavailableView {
                    if !state.transactions.isEmpty {
                        Label("No Matching Requests", systemImage: "network")
                    } else if hasHiddenHelperTraffic {
                        Label("Traffic in App Helpers", systemImage: "network")
                    } else if monitoringSelection {
                        Label("Waiting for Traffic", systemImage: "network")
                    } else {
                        Label("No Traffic for This Process", systemImage: "network")
                    }
                } description: {
                    if !state.transactions.isEmpty {
                        Text("Try a different search or protocol filter.")
                    } else if hasHiddenHelperTraffic {
                        Text("Turn on Include app helpers to see requests from this app’s subprocesses.")
                    } else if !live {
                        Text("Traffic inspection is available for current processes. Logs and connection archives contain no HTTP bodies.")
                    } else if state.active && !monitoringSelection {
                        Text("Only accessible, running processes in your account can be monitored. Select another process to view its traffic.")
                    } else if state.active {
                        Text(state.ready ? "Only new outbound connections are inspected. If requests fail, check certificate trust or excluded hosts."
                             : "Approve mitmproxy’s Network Extension if prompted by macOS.")
                    } else {
                        Text("Set Up Traffic monitors new requests across your account. Select a process in the sidebar to inspect its requests.")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VSplitView {
                    table(items).frame(minHeight: 90)
                    if let item = items.first(where: { $0.id == selected }) {
                        TransactionInspector(item: item).frame(minHeight: 110, idealHeight: 235)
                    }
                }
            }
        }
        .sheet(isPresented: $setup) {
            TrafficSetup(state: state, row: row, configure: configure) { options in
                setup = false
                selected = nil
                filter = "All"
                start(options)
            }
        }
        .alert("Export Failed", isPresented: Binding(get: { saveError != nil }, set: { _ in saveError = nil })) {
            Button("OK") { saveError = nil }
        } message: { Text(saveError ?? "") }
    }
}

extension TrafficMessage {
    func inspectorText(hex: Bool, responseTo method: String? = nil, status: Int? = nil) -> String {
        let prefix = headers.joined(separator: "\n") + "\n\n"
        if size == 0 || size == nil {
            if status == 304 {
                return prefix + "304 Not Modified. The server confirmed the cached version and sent no body. Reload without cache to request a fresh copy."
            }
            if method == "HEAD" { return prefix + "HEAD responses contain headers only." }
            if let status, status == 204 || status == 205 || (100...199).contains(status) {
                return prefix + "HTTP \(status) responses have no body."
            }
            if size == 0 {
                return prefix + (method == nil ? "No request body was sent." : "The response contained 0 bytes.")
            }
        }
        guard let raw = body else {
            return prefix + (size == nil ? "Body streamed or unavailable." :
                "Body previews were off for this process. Enable previews for it in Set Up Traffic and repeat the request.")
        }
        if !hex && decodeFailed == true {
            return prefix + "Couldn’t decode the content encoding. Choose Hex to inspect the original bytes."
        }
        let data = hex ? raw : (decodedBody ?? raw)
        let clipped = hex ? truncated : (decodedTruncated ?? truncated)
        guard !data.isEmpty else { return prefix + "The decoded body contained 0 bytes." }
        let preview: String
        if hex {
            preview = stride(from: 0, to: data.count, by: 16).map { offset in
                data[offset..<min(offset + 16, data.count)].map { String(format: "%02X", $0) }.joined(separator: " ")
            }.joined(separator: "\n")
        } else if !clipped, let json = try? JSONSerialization.jsonObject(with: data),
                  let formatted = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            preview = String(decoding: formatted, as: UTF8.self)
        } else {
            // The preview limit can split the last UTF-8 character.
            let text = (0...(clipped ? 3 : 0)).lazy.compactMap {
                String(data: data.dropLast($0), encoding: .utf8)
            }.first
            preview = text ?? "Binary or non-UTF-8 body. Choose Hex to inspect the original bytes."
        }
        return prefix + preview + (clipped ? "\n… Preview limited to 16 KiB" : "")
    }
}

private struct TransactionInspector: View {
    let item: TrafficTransaction
    @State private var page = "Overview"
    @State private var format = "Text"

    private var content: String {
        if page == "Overview" { return overview }
        let event = item.event
        let hex = format == "Hex"
        if page == "Request" { return event.request?.inspectorText(hex: hex) ?? "No request available." }
        return event.response?.inspectorText(hex: hex, responseTo: event.method, status: event.status)
            ?? "No response available."
    }

    private var overview: String {
        let e = item.event
        let sent = e.request?.size.map(String.init) ?? "—"
        let received = e.response?.size.map(String.init) ?? "—"
        let timestamp = Date(timeIntervalSince1970: e.time).formatted(date: .abbreviated, time: .standard)
        return ["\(e.method) \(e.url)", "\(item.name) (PID \(item.pid)) · \(timestamp)",
                "\(e.version)  \(e.tls ?? "")  \(e.status.map(String.init) ?? "")",
                "Sent \(sent) bytes · Received \(received) bytes · \(Int(e.duration * 1000)) ms", e.error ?? ""]
            .joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Details", selection: $page) {
                    ForEach(["Overview", "Request", "Response"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if page != "Overview" {
                    Picker("Format", selection: $format) {
                        Text("Text").tag("Text")
                        Text("Hex").tag("Hex")
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            ScrollView {
                Text(content)
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.padding(12)
    }
}
