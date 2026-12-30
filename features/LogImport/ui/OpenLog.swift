import SwiftUI

package struct OpenLog: View {
    let open: (URL) -> Void
    package init(_ open: @escaping (URL) -> Void) { self.open = open }
    package var body: some View {
        Button {
            let panel = NSOpenPanel()
            panel.title = "Open Log or Connections"
            panel.message = "Choose an eslogger JSON Lines recording or a saved .esconnections file. Opening it replaces the current session."
            panel.begin { response in
                if response == .OK, let url = panel.url { open(url) }
            }
        } label: { Label("Open Log…", systemImage: "folder") }
        .help("Open a log or connections archive (⌘O)")
    }
}
