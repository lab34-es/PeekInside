import SwiftUI
import Contracts
import Host
import LogImportUI

let applicationTitle = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "PeekInside"

@main
struct PeekInsideApp: App {
    @StateObject private var session = Session()
    @State private var scope = CaptureScope.standard

    var body: some Scene {
        Window(applicationTitle, id: "monitor") {
            Monitor(session: session, scope: $scope)
                .frame(minWidth: 910, minHeight: 510)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                    if let path = CommandLine.arguments.dropFirst().first, path.hasPrefix("/") {
                        session.open(URL(fileURLWithPath: path))
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    session.stopTraffic()
                }
                .onDisappear {
                    if session.mode.busy { session.stop() }
                    session.stopTraffic()
                    session.pauseConnections()
                }
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1130, height: 730)
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .help) {
                Button("Set Up Full Disk Access…", action: session.showCaptureSetup)
                    .disabled(session.mode.busy || session.captureSetup != nil)
            }
            CommandGroup(replacing: .newItem) {
                OpenLog(session.open).keyboardShortcut("o").disabled(session.mode.busy)
                Button(session.observingConnections ? "Pause Connection Observation" : "Observe Connections") {
                    if session.observingConnections { session.pauseConnections() }
                    else { session.observeConnections() }
                }.disabled(session.mode != .browsing && session.mode != .recording)
                Button("Show Current Processes", action: session.browse)
                    .disabled(session.mode.busy || session.mode == .browsing)
                Divider()
                Button(session.mode.busy ? "Stop Capture" : "Start Capture") {
                    if session.mode.busy { session.stop() } else { session.start(scope) }
                }
                .keyboardShortcut("r").disabled(session.mode == .loading)
            }
        }
    }
}
