import SwiftUI
import Contracts

extension ActionRow {
    var processLabel: String { "\(processName) (PID \(pid))" }

    func matches(_ query: String, includeProcess: Bool) -> Bool {
        query.isEmpty || kind.localizedCaseInsensitiveContains(query)
            || target.localizedCaseInsensitiveContains(query) || detail.localizedCaseInsensitiveContains(query)
            || (includeProcess && processLabel.localizedCaseInsensitiveContains(query))
    }

    func copyText(includeProcess: Bool) -> String {
        let source = includeProcess ? [processName, String(pid)] : []
        return ([time] + source + [kind, target, detail]).joined(separator: "\t")
    }
}

package struct ActionTable: View {
    let events: ArraySlice<ActionRow>
    let subtreeRoot: UUID?
    let query: String
    let emptyMessage: String
    let clearFilter: () -> Void
    let open: (UUID) -> Void
    @Binding private var selected: Int?
    let inspect: (ActionRow?) -> Void
    @State private var compact = false
    @State private var narrow = false
    @State private var order = [KeyPathComparator(\ActionRow.id, order: .reverse)]

    package init(_ events: ArraySlice<ActionRow>, subtreeRoot: UUID?, query: String, emptyMessage: String,
                 selected: Binding<Int?>, inspect: @escaping (ActionRow?) -> Void,
                 clearFilter: @escaping () -> Void = {}, open: @escaping (UUID) -> Void) {
        self.events = events
        self.subtreeRoot = subtreeRoot
        self.query = query
        self.emptyMessage = emptyMessage
        _selected = selected
        self.inspect = inspect
        self.clearFilter = clearFilter
        self.open = open
    }

    private func label(for kind: String) -> some View {
        let icon: (String, Color)
        switch kind {
        case "fork": icon = ("arrow.triangle.branch", .purple)
        case "exec": icon = ("play.fill", .green)
        case "exit", "signal": icon = ("stop.fill", .orange)
        case "unlink", "truncate": icon = ("trash", .red)
        case "write", "rename", "setmode", "setowner": icon = ("pencil", .orange)
        case "create", "link": icon = ("doc.badge.plus", .teal)
        case "open", "chdir": icon = ("folder", .blue)
        default: icon = ("doc.text", .secondary)
        }
        return HStack(spacing: 7) {
            Image(systemName: icon.0).foregroundStyle(icon.1).frame(width: 17)
            Text(kind.replacingOccurrences(of: "_", with: " ").capitalized)
        }
    }

    private var results: [ActionRow] {
        if query.isEmpty && order.first?.keyPath == \ActionRow.id {
            return order.first?.order == .reverse ? Array(events.reversed()) : Array(events)
        }
        let matching = events.filter { $0.matches(query, includeProcess: subtreeRoot != nil) }
        if order.first?.keyPath == \ActionRow.id {
            return order.first?.order == .reverse ? Array(matching.reversed()) : Array(matching)
        }
        return matching.sorted(using: order)
    }

    @TableColumnBuilder<ActionRow, KeyPathComparator<ActionRow>>
    private var timeColumn: some TableColumnContent<ActionRow, KeyPathComparator<ActionRow>> {
        TableColumn("Time (UTC)", value: \.id) { event in
            let clock = event.time.split(separator: "T").last ?? "—"
            Text(String(clock.prefix(12))).font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary).help(event.time)
        }.width(111)
    }

    @TableColumnBuilder<ActionRow, KeyPathComparator<ActionRow>>
    private var processColumn: some TableColumnContent<ActionRow, KeyPathComparator<ActionRow>> {
        TableColumn("Process", value: \.processName) { event in
            HStack(spacing: 5) {
                Text(event.processName).lineLimit(1).truncationMode(.middle)
                Text(String(event.pid)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            .help(event.processLabel)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(event.processLabel)
        }.width(min: 95, ideal: 100, max: 250)
    }

    @TableColumnBuilder<ActionRow, KeyPathComparator<ActionRow>>
    private var actionColumns: some TableColumnContent<ActionRow, KeyPathComparator<ActionRow>> {
        TableColumn("Action", value: \.kind) { label(for: $0.kind) }.width(min: 80, ideal: 85, max: 125)
        TableColumn("Target", value: \.target) { event in
            Text(event.target == "—" ? event.detail : event.target)
                .lineLimit(1).truncationMode(.middle).help(event.target)
        }.width(min: 110, ideal: 125)
    }

    @TableColumnBuilder<ActionRow, KeyPathComparator<ActionRow>>
    private var detailsColumn: some TableColumnContent<ActionRow, KeyPathComparator<ActionRow>> {
        TableColumn("Details", value: \.detail) { event in
            Text(event.target == "—" ? "" : event.detail)
                .foregroundStyle(.secondary).lineLimit(1).help(event.detail)
        }.width(min: 72, ideal: 80, max: 165)
    }

    // Separate column sets support the original macOS 14 Table API.
    @ViewBuilder private func table(_ rows: [ActionRow]) -> some View {
        if narrow {
            Table(rows, selection: $selected, sortOrder: $order) {
                TableColumn("Action", value: \.kind) { event in
                    VStack(alignment: .leading, spacing: 2) {
                        label(for: event.kind).lineLimit(1)
                        Text(String((event.time.split(separator: "T").last ?? "—").prefix(12)))
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }.width(min: 82, ideal: 96, max: 125)
                TableColumn("Target", value: \.target) { event in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.target == "—" ? event.detail : event.target).truncationMode(.middle)
                        if subtreeRoot != nil {
                            Text(event.processLabel).font(.caption).foregroundStyle(.secondary)
                        }
                    }.lineLimit(1).help(event.target)
                }.width(min: 75, ideal: 135)
            }
        } else if subtreeRoot == nil {
            Table(rows, selection: $selected, sortOrder: $order) {
                timeColumn
                actionColumns
                detailsColumn
            }
        } else if compact {
            Table(rows, selection: $selected, sortOrder: $order) {
                timeColumn
                processColumn
                actionColumns
            }
        } else {
            Table(rows, selection: $selected, sortOrder: $order) {
                timeColumn
                processColumn
                actionColumns
                detailsColumn
            }
        }
    }

    package var body: some View {
        let rows = results
        let current = selected.flatMap { id in rows.first { $0.id == id } }
        VStack(spacing: 0) {
            table(rows)
                .alternatingRowBackgrounds(.enabled)
                .environment(\.defaultMinListRowHeight, narrow ? 38 : 24)
                .onGeometryChange(for: Bool.self) { $0.size.width < 455 } action: { narrow = $0 }
                .onGeometryChange(for: Bool.self) { $0.size.width < 630 } action: { compact = $0 }
                .onChange(of: narrow) { _, isNarrow in
                    if isNarrow && (order.first?.keyPath == \ActionRow.processName || order.first?.keyPath == \ActionRow.detail) {
                        order = [KeyPathComparator(\ActionRow.id, order: .reverse)]
                    }
                }
                .onChange(of: subtreeRoot == nil) { _, single in
                    if single, order.first?.keyPath == \ActionRow.processName {
                        order = [KeyPathComparator(\ActionRow.id, order: .reverse)]
                    }
                }
                .onChange(of: compact && subtreeRoot != nil) { _, hidden in
                    if hidden, order.first?.keyPath == \ActionRow.detail {
                        order = [KeyPathComparator(\ActionRow.id, order: .reverse)]
                    }
                }
                .contextMenu(forSelectionType: Int.self) { ids in
                    if let event = rows.first(where: { ids.contains($0.id) }) {
                        if let subtreeRoot, event.processID != subtreeRoot {
                            Button("Show Process") { open(event.processID) }
                        }
                        if let id = event.related { Button("Show Subprocess") { open(id) } }
                        Button("Copy Action") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(event.copyText(includeProcess: subtreeRoot != nil), forType: .string)
                        }
                    }
                } primaryAction: { ids in
                    guard let event = rows.first(where: { ids.contains($0.id) }) else { return }
                    if let id = event.related { open(id) }
                    else if let subtreeRoot, event.processID != subtreeRoot { open(event.processID) }
                }
                .overlay {
                    if rows.isEmpty {
                        let hint = subtreeRoot == nil ? "Try another action or path." : "Try another action, path, process name, or PID."
                        ContentUnavailableView {
                            Label(query.isEmpty ? "No Actions" : "No Matches",
                                  systemImage: query.isEmpty ? "waveform.path.ecg" : "magnifyingglass")
                        } description: {
                            Text(query.isEmpty ? emptyMessage : hint)
                        } actions: {
                            if !query.isEmpty { Button("Clear Filter", action: clearFilter) }
                        }
                    }
                }
            if let event = current {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            label(for: event.kind).bold()
                            Text(event.time).foregroundStyle(.secondary)
                            if let subtreeRoot {
                                if event.processID == subtreeRoot {
                                    Text(event.processLabel).lineLimit(1).truncationMode(.middle)
                                } else {
                                    Button(event.processLabel) { open(event.processID) }
                                        .buttonStyle(.link).lineLimit(1).truncationMode(.middle)
                                }
                            }
                            Spacer()
                            if let id = event.related {
                                Button("Show Subprocess") { open(id) }.buttonStyle(.link)
                            }
                        }
                        if event.target != "—" { Text(event.target).font(.system(.body, design: .monospaced)) }
                        if !event.detail.isEmpty { Text(event.detail).foregroundStyle(.secondary) }
                    }
                    .textSelection(.enabled).padding(.horizontal, 18).padding(.vertical, 12)
                }
                .frame(height: 106)
            }
        }
        .onChange(of: current?.id) {
            if current == nil { selected = nil }
            inspect(current)
        }
    }
}
