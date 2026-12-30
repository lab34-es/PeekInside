import SwiftUI
import NativeUI
import Contracts

package struct ProcessList: View {
    let rows: [ProcessRow]
    let apps: [Int: NSRunningApplication]
    @Binding var selected: UUID?
    @Binding var query: String
    @Binding var activeOnly: Bool
    let connectionCounts: [UUID: Int]?

    package init(rows: [ProcessRow], apps: [Int: NSRunningApplication], selected: Binding<UUID?>,
                 query: Binding<String>, activeOnly: Binding<Bool>, connectionCounts: [UUID: Int]? = nil) {
        self.rows = rows
        self.apps = apps
        _selected = selected
        _query = query
        _activeOnly = activeOnly
        self.connectionCounts = connectionCounts
    }

    private func group(_ name: String, _ items: [ProcessRow]) -> some View {
        Section(name) {
            ForEach(items) { row in
                HStack(spacing: 8) {
                    ProcessIcon(row, image: apps[row.pid]?.icon, size: 23)
                    Text(row.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 3)
                    if let connectionCounts {
                        if let count = connectionCounts[row.id], count > 0 {
                            Label(count.formatted(), systemImage: "network")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .fixedSize().accessibilityLabel("\(count) connections")
                        }
                    } else if row.retainedCount > 0 {
                        Image(systemName: "waveform").foregroundStyle(.secondary).font(.caption2)
                            .accessibilityLabel("Recorded actions")
                    }
                    Text(String(row.pid)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                .opacity(row.exited ? 0.65 : 1)
                .padding(.vertical, 3)
                .help("\(row.info.path) • PID \(row.pid) • " + (connectionCounts.map {
                    "\($0[row.id] ?? 0) connections"
                } ?? (row.retainedCount < row.count
                    ? "\(row.retainedCount) of \(row.count) actions retained" : "\(row.count) actions")))
                .tag(row.id)
            }
        }
    }

    package var body: some View {
        let filtered = rows.filter { row in
            let count = connectionCounts.map { $0[row.id] ?? 0 } ?? row.retainedCount
            return (!activeOnly || count > 0) && (query.isEmpty || row.info.path.localizedCaseInsensitiveContains(query)
                || String(row.pid).contains(query))
        }
        let applications = filtered.filter { apps[$0.pid] != nil }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SearchField("Search name or PID", text: $query)
                Button { activeOnly.toggle() } label: {
                    Image(systemName: activeOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .foregroundStyle(activeOnly ? Color.accentColor : .secondary)
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .help(activeOnly ? "Show all processes" : (connectionCounts != nil
                    ? "Only show processes with connections" : "Only show processes with recorded actions"))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            ScrollViewReader { reader in
                List(selection: $selected) {
                    if !applications.isEmpty { group("Applications", applications) }
                    group(applications.isEmpty ? "Processes" : "Other Processes", filtered.filter { apps[$0.pid] == nil })
                }
                .overlay {
                    if filtered.isEmpty {
                        ContentUnavailableView("No Matches", systemImage: "magnifyingglass",
                                               description: Text(activeOnly ? "Turn off the activity filter to see all processes." : "Try another name or PID."))
                    }
                }
                .onChange(of: selected, initial: true) { _, id in
                    if let id { reader.scrollTo(id) }
                }
            }
            Divider()
            Text("\(filtered.count) processes")
                .foregroundStyle(.secondary).font(.callout)
                .frame(maxWidth: .infinity).frame(height: 32)
        }
        .navigationTitle("Processes")
    }
}
