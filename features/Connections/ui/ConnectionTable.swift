import SwiftUI
import Contracts

enum ConnectionFilter: String, CaseIterable {
    case all = "All", active = "Active", closed = "Closed", listening = "Listening", external = "External"

    func includes(_ row: ConnectionRow) -> Bool {
        switch self {
        case .all: true
        case .active: row.state.isActive
        case .closed: row.state == .closed
        case .listening: row.state.isPort
        case .external: row.externallyBound
        }
    }
}

extension ConnectionRow {
    var processLabel: String { "\(processName) (\(pid))" }
    var protocolName: String { transport.rawValue }
    var directionName: String {
        if state.isPort { return local?.scope == .local ? "Loopback" : "Local port" }
        return direction.rawValue
    }
    var localAddress: String { local?.display ?? "—" }
    var remoteAddress: String { remote?.display ?? hostname ?? "—" }
    var stateName: String { state.rawValue }
    var explanation: String {
        if state.isPort {
            return "\(local?.scope.rawValue ?? "Unknown scope"). A bound port does not establish internet reachability."
        }
        if direction.inferred {
            return "Estimated from listening sockets in this process. An inherited socket may have a different direction."
        }
        if direction == .unknown { return "The direction was not observed." }
        return source == .flow ? "Direction reported by Network Extension." : "Observed during the TCP handshake."
    }

    func matches(_ text: String) -> Bool {
        guard !text.isEmpty else { return true }
        let inferred = direction.incoming ? "inbound" : direction.outgoing ? "outbound" : ""
        let fields = [processLabel, protocolName, directionName, stateName, localAddress, remoteAddress,
                      hostname ?? "", inferred, local?.scope.rawValue ?? ""]
        return fields.contains { $0.localizedCaseInsensitiveContains(text) }
    }

    var copyText: String {
        [firstSeen.ISO8601Format(), lastSeen.ISO8601Format(), processLabel, protocolName, directionName,
         localAddress, remoteAddress, hostname ?? "", stateName, source.rawValue].joined(separator: "\t")
    }
}

struct ConnectionTable: View {
    let rows: [ConnectionRow]
    let root: UUID?
    let include: Bool
    let message: String
    let emptyButton: String?
    let recover: () -> Void
    let open: (UUID) -> Void
    @State private var selected: UUID?
    @State private var order = [KeyPathComparator(\ConnectionRow.firstSeen, order: .reverse)]
    @State private var compact = false

    @ViewBuilder private func direction(_ row: ConnectionRow) -> some View {
        let symbol = row.state.isPort ? "antenna.radiowaves.left.and.right"
            : row.direction.incoming ? "arrow.down.left" : row.direction.outgoing ? "arrow.up.right" : "minus"
        HStack(spacing: 5) {
            Image(systemName: symbol).foregroundStyle(row.state.isPort ? Color.purple : Color.accentColor)
                .frame(width: 14)
            Text(row.directionName).lineLimit(1)
        }
        .help(row.explanation)
    }

    @TableColumnBuilder<ConnectionRow, KeyPathComparator<ConnectionRow>>
    private var processColumn: some TableColumnContent<ConnectionRow, KeyPathComparator<ConnectionRow>> {
        TableColumn("Process", value: \.processName) { row in
            Text(row.processLabel).lineLimit(1).truncationMode(.middle).help(row.processLabel)
        }.width(min: 85, ideal: 94, max: 205)
    }

    @TableColumnBuilder<ConnectionRow, KeyPathComparator<ConnectionRow>>
    private var timeColumn: some TableColumnContent<ConnectionRow, KeyPathComparator<ConnectionRow>> {
        TableColumn("Time", value: \.firstSeen) { row in
            Text(row.firstSeen, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                .help(row.firstSeen.formatted(date: .abbreviated, time: .standard))
        }.width(68)
    }

    @TableColumnBuilder<ConnectionRow, KeyPathComparator<ConnectionRow>>
    private var columns: some TableColumnContent<ConnectionRow, KeyPathComparator<ConnectionRow>> {
        TableColumn("Direction", value: \.directionName) { direction($0) }.width(min: 86, ideal: 94, max: 120)
        TableColumn("Type", value: \.protocolName) { Text($0.protocolName).font(.callout) }.width(42)
        TableColumn("Local", value: \.localAddress) { row in
            Text(row.localAddress).monospacedDigit().lineLimit(1).truncationMode(.middle).help(row.localAddress)
        }.width(min: 95, ideal: 115)
        TableColumn("Remote", value: \.remoteAddress) { row in
            Text(row.remoteAddress).monospacedDigit().lineLimit(1).truncationMode(.middle)
                .help(row.hostname ?? row.remoteAddress)
        }.width(min: 95, ideal: 115)
        TableColumn("Status", value: \.stateName) { row in
            Text(row.stateName).lineLimit(1).foregroundStyle(row.state == .closed ? .secondary : .primary)
                .help(row.explanation)
        }.width(min: 74, ideal: 77, max: 105)
    }

    @TableColumnBuilder<ConnectionRow, KeyPathComparator<ConnectionRow>>
    private var narrowColumns: some TableColumnContent<ConnectionRow, KeyPathComparator<ConnectionRow>> {
        TableColumn("Flow", value: \.directionName) { row in
            VStack(alignment: .leading, spacing: 1) {
                direction(row)
                Text("\(row.protocolName) · \(row.stateName)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }.width(min: 102, ideal: 106, max: 140)
        TableColumn("Local", value: \.localAddress) { row in
            Text(row.localAddress).lineLimit(1).truncationMode(.middle).help(row.localAddress)
        }.width(min: 96, ideal: 105)
        TableColumn("Remote", value: \.remoteAddress) { row in
            Text(row.remoteAddress).lineLimit(1).truncationMode(.middle).help(row.remoteAddress)
        }.width(min: 96, ideal: 105)
    }

    @ViewBuilder private func table(_ values: [ConnectionRow]) -> some View {
        if compact {
            if include {
                Table(values, selection: $selected, sortOrder: $order) { processColumn; narrowColumns }
            } else {
                Table(values, selection: $selected, sortOrder: $order) { narrowColumns }
            }
        } else if include {
            Table(values, selection: $selected, sortOrder: $order) { timeColumn; processColumn; columns }
        } else {
            Table(values, selection: $selected, sortOrder: $order) { timeColumn; columns }
        }
    }

    var body: some View {
        let values = order.first?.keyPath == \ConnectionRow.firstSeen && order.first?.order == .reverse
            ? rows : rows.sorted(using: order)
        VStack(spacing: 0) {
            table(values)
                .environment(\.defaultMinListRowHeight, compact ? 38 : 25)
                .alternatingRowBackgrounds(.enabled)
                .onGeometryChange(for: Bool.self) { $0.size.width < (include ? 765 : 655) } action: { compact = $0 }
                .onChange(of: include) {
                    if !include, order.first?.keyPath == \ConnectionRow.processName {
                        order = [KeyPathComparator(\ConnectionRow.firstSeen, order: .reverse)]
                    }
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let row = rows.first(where: { ids.contains($0.id) }) {
                        if row.processID != root { Button("Show Process") { open(row.processID) } }
                        Button("Copy Connection") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(row.copyText, forType: .string)
                        }
                    }
                } primaryAction: { ids in
                    if let row = rows.first(where: { ids.contains($0.id) }), row.processID != root {
                        open(row.processID)
                    }
                }
                .overlay {
                    if values.isEmpty {
                        ContentUnavailableView {
                            Label("No Connections", systemImage: "network")
                        } description: {
                            Text(message)
                        } actions: {
                            if let emptyButton { Button(emptyButton, action: recover).buttonStyle(.borderedProminent) }
                        }
                    }
                }
            if let selected, let row = rows.first(where: { $0.id == selected }) {
                Divider()
                ConnectionDetails(row: row, root: root, open: open)
            }
        }
    }
}

private struct ConnectionDetails: View {
    let row: ConnectionRow
    let root: UUID?
    let open: (UUID) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    if row.processID == root { Text(row.processLabel).bold() }
                    else { Button(row.processLabel) { open(row.processID) }.buttonStyle(.link) }
                    Text("\(row.protocolName) · \(row.directionName) · \(row.stateName)")
                    Spacer()
                    Text(row.source.rawValue).foregroundStyle(.secondary)
                }
                Text("Local  \(row.localAddress)     Remote  \(row.remoteAddress)").font(.callout.monospaced())
                if let hostname = row.hostname { Text("Host  \(hostname)") }
                Text("First seen  \(row.firstSeen.ISO8601Format())     Last seen  \(row.lastSeen.ISO8601Format())")
                    .font(.callout).monospacedDigit()
                if row.state == .closed {
                    Text("Observed for \(row.lastSeen.timeIntervalSince(row.firstSeen).formatted(.number.precision(.fractionLength(0...3)))) s")
                }
                if let received = row.received, let sent = row.sent {
                    Text("Received  \(received.formatted()) B     Sent  \(sent.formatted()) B")
                }
                Text(row.explanation).font(.callout).foregroundStyle(.secondary)
            }
            .textSelection(.enabled).padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(height: 126)
    }
}
