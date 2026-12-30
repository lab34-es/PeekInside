import SwiftUI
import Contracts

package struct CaptureControls: View {
    @Binding var scope: CaptureScope
    let recording: Bool
    let waiting: Bool
    let setup: () -> Void
    let toggle: () -> Void
    package init(scope: Binding<CaptureScope>, recording: Bool, waiting: Bool,
                 setup: @escaping () -> Void, toggle: @escaping () -> Void) {
        _scope = scope
        self.recording = recording
        self.waiting = waiting
        self.setup = setup
        self.toggle = toggle
    }
    package var body: some View {
        ControlGroup {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: recording || waiting ? "stop.circle.fill" : "record.circle")
                        .foregroundStyle(.red)
                    Text(recording ? "Stop" : (waiting ? "Cancel" : "Start Capture"))
                }
            }
            .help(recording ? "Stop recording (⌘R)" : "Record new eslogger activity (⌘R)")
            Menu {
                Picker("Capture", selection: $scope) {
                    ForEach(CaptureScope.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }.pickerStyle(.inline)
                Divider()
                Button(action: setup) {
                    Label("Set Up Full Disk Access…", systemImage: "lock.shield")
                }
            } label: { Image(systemName: "chevron.down") }
            .menuIndicator(.hidden).disabled(recording || waiting)
            .help("Capture options")
        }
        .fixedSize()
    }
}
