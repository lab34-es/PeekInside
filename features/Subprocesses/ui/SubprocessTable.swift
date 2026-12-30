import SwiftUI
import Contracts
import NativeUI

package struct SubprocessTable: View {
    let rows: [ProcessRow]
    let query: String
    let live: Bool
    let apps: [Int: NSRunningApplication]
    let open: (UUID) -> Void
    @State private var selected: UUID?
    @State private var order = [KeyPathComparator(\ProcessRow.name, comparator: .localizedStandard)]

    package init(_ rows: [ProcessRow], query: String, live: Bool, apps: [Int: NSRunningApplication],
                 open: @escaping (UUID) -> Void) {
        self.rows = rows
        self.query = query
        self.live = live
        self.apps = apps
        self.open = open
    }

    package var body: some View {
        let results = rows.filter {
            query.isEmpty || $0.info.path.localizedCaseInsensitiveContains(query) || String($0.pid).contains(query)
        }.sorted(using: order)
        Table(results, selection: $selected, sortOrder: $order) {
            TableColumn("Process", value: \.name) { row in
                HStack(spacing: 7) {
                    ProcessIcon(row, image: apps[row.pid]?.icon)
                    Text(row.name).lineLimit(1).truncationMode(.middle)
                }
            }.width(min: 140, ideal: 220)
            TableColumn("PID", value: \.pid) { Text(String($0.pid)).monospacedDigit() }.width(60)
            TableColumn("Status") { ProcessStatus($0, live: live) }.width(90)
            TableColumn("Actions", value: \.retainedCount) { row in
                if row.retainedCount > 0 {
                    Button(row.retainedCount.formatted()) { open(row.id) }
                        .monospacedDigit().buttonStyle(.link)
                        .accessibilityLabel("Show \(row.retainedCount) actions for \(row.name)")
                        .help(row.retainedCount < row.count
                            ? "Show \(row.retainedCount) of \(row.count) recorded actions"
                            : "Show actions for \(row.name)")
                } else {
                    Text("0").monospacedDigit()
                }
            }.width(75)
            TableColumn("Executable") { row in
                Text(row.info.path).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(row.info.path)
            }.width(min: 80, ideal: 275)
            TableColumn("") { row in
                Button { open(row.id) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.borderless).help("Show \(row.name)")
                    .accessibilityLabel("Show \(row.name)")
            }.width(18)
        }
        .alternatingRowBackgrounds(.enabled)
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first { Button("Show Process") { open(id) } }
        } primaryAction: { ids in
            if let id = ids.first { open(id) }
        }
        .overlay {
            if results.isEmpty {
                ContentUnavailableView(query.isEmpty ? "No Subprocesses" : "No Matches",
                                       systemImage: query.isEmpty ? "point.3.connected.trianglepath.dotted" : "magnifyingglass",
                                       description: Text(query.isEmpty ? "No direct children were observed for this process." : "Try another name or PID."))
            }
        }
    }
}
