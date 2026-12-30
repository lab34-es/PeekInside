import SwiftUI
import Contracts
import NativeUI

package struct ActionControls: View {
    let actionCount: Int
    let subprocessCount: Int
    let connectionCount: Int?
    let allProcesses: Bool
    @Binding var tab: ActivityTab
    @Binding var includeSubprocesses: Bool
    @Binding var filter: String

    package init(actionCount: Int, subprocessCount: Int, connectionCount: Int?, tab: Binding<ActivityTab>,
                 includeSubprocesses: Binding<Bool>, filter: Binding<String>, allProcesses: Bool = false) {
        self.actionCount = actionCount
        self.subprocessCount = subprocessCount
        self.connectionCount = connectionCount
        self.allProcesses = allProcesses
        _tab = tab
        _includeSubprocesses = includeSubprocesses
        _filter = filter
    }

    private func picker(counts: Bool) -> some View {
        Picker("Activity", selection: $tab) {
            Text(counts ? "Actions (\(actionCount.formatted()))" : "Actions").tag(ActivityTab.actions)
            Text(counts ? "Subprocesses (\(subprocessCount.formatted()))" : "Subprocesses").tag(ActivityTab.subprocesses)
            Text(counts ? connectionCount.map { "Connections (\($0.formatted()))" } ?? "Connections" : "Connections")
                .tag(ActivityTab.connections)
            Text("Traffic").tag(ActivityTab.traffic)
        }
        .labelsHidden().pickerStyle(.segmented).fixedSize()
    }

    @ViewBuilder private var scope: some View {
        if tab == .actions || (tab == .connections && !allProcesses) {
            Toggle("Include subprocesses", isOn: $includeSubprocesses)
                .toggleStyle(.switch).controlSize(.small).fixedSize()
                .help("Include all descendants at every level, even after they exit.")
        }
    }

    private var search: some View {
        let prompt: String
        let hint: String
        switch tab {
        case .actions:
            prompt = "Filter actions"
            hint = includeSubprocesses ? "Filter by action, path, details, process name, or PID"
                : "Filter by action, path, or details"
        case .subprocesses:
            prompt = "Filter subprocesses"
            hint = "Filter by name or PID"
        case .traffic:
            prompt = "Filter traffic"
            hint = "Filter by URL, method, status, process, or PID"
        case .connections:
            prompt = "Filter connections"
            hint = "Filter by IP address, port, host, protocol, direction, process, or PID"
        }
        return SearchField(prompt, text: $filter).frame(minWidth: 130, maxWidth: 220).help(hint)
    }

    package var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                picker(counts: true)
                scope
                Spacer(minLength: 0)
                search
            }
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    picker(counts: true)
                    picker(counts: false)
                }
                HStack {
                    scope
                    Spacer()
                    search
                }
            }
        }
        .onChange(of: tab) { filter = "" }
        .padding(.horizontal, 20).padding(.bottom, 14)
    }
}
