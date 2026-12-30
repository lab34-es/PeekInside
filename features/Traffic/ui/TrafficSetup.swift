import SwiftUI
import AppKit
import Contracts

struct TrafficSetup: View {
    let state: TrafficState
    let row: ProcessRow
    let configure: (CertificateAction) -> Void
    let start: (TrafficOptions) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var options = TrafficOptions()
    @State private var removing = false

    private func choosePEM() {
        let panel = NSOpenPanel()
        panel.message = "Choose a development CA with its unencrypted RSA private key in one PEM. PeekInside stores a private local copy. Never import a production CA."
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { configure(.importPEM(url)) }
    }

    private var certificate: some View {
        Section("Inspection certificate") {
            if let cert = state.certificate {
                LabeledContent("Expires", value: cert.expiration)
                LabeledContent("Keychain check", value: cert.trusted ? "Basic trust verified" : "Trust unconfirmed")
                Text("SHA-256  " + cert.fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                Text("Use the public certificate in your test app’s trust store. For broader trust, open it in Keychain Access and review SSL trust. Remove the matching entry there after testing. Individual apps may still reject it.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Show Certificate") { NSWorkspace.shared.activateFileViewerSelecting([cert.file]) }
                    Button("Open in Keychain Access…") { NSWorkspace.shared.open(cert.file) }
                    Spacer()
                    Button("Remove…", role: .destructive) { removing = true }
                }
            } else {
                Text("Generate a local 90-day CA or import a development PEM. Trust is configured separately.")
                HStack {
                    Button("Generate CA") { configure(.generate) }
                    Button("Import PEM…", action: choosePEM)
                }
            }
        }.disabled(state.configuring)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Traffic Inspection", systemImage: "lock.shield").font(.title2.bold())
                Spacer()
                if state.configuring { ProgressView().controlSize(.small) }
                Button("Refresh") { configure(.refresh) }.disabled(state.configuring)
            }.padding()
            Form {
                Section("Local proxy") {
                    if let path = state.executable {
                        Text(path.path).font(.callout.monospaced()).textSelection(.enabled)
                    } else {
                        Text("Install mitmproxy, then choose Refresh. The first capture may require macOS Network Extension approval.")
                        Text("brew install --cask mitmproxy").font(.body.monospaced()).textSelection(.enabled)
                        Link("Download mitmproxy", destination: URL(string: "https://mitmproxy.org/downloads/")!)
                    }
                }
                certificate
                Section("All processes in your account") {
                    Text("Monitor new HTTP, HTTPS and WebSocket traffic from all accessible apps you’re authorized to test. Selecting a process filters the view only. Apps that reject the certificate may lose connectivity.")
                        .font(.callout)
                    Toggle("Retain body previews only for \(row.name) (PID \(row.pid))", isOn: Binding(
                        get: { options.bodyOwner == row.id },
                        set: { options.bodyOwner = $0 ? row.id : nil }
                    )).disabled(row.exited && options.bodyOwner == nil)
                    TextField("Exclude hosts", text: $options.excludedHosts, prompt: Text("example.com, internal.test"))
                    Text("URLs, headers and optional body previews (up to 16 KiB) can contain private information. Starting replaces traffic history for all processes.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let issue = state.issue { Text(issue).foregroundStyle(.orange).textSelection(.enabled) }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Monitor All Processes") { start(options) }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.configuring || state.executable == nil || state.certificate == nil || (row.exited && options.bodyOwner != nil))
            }.padding()
        }
        .frame(width: 580, height: 610)
        .onAppear { configure(.refresh) }
        .alert("Remove local inspection CA?", isPresented: $removing) {
            Button("Remove", role: .destructive) { configure(.remove) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes PeekInside’s local signing key and certificate. First remove any trust entry you added in Keychain Access or your test app. Imported source files are left in place.")
        }
    }
}
