import SwiftUI
import AppKit

package struct FullDiskAccessGuide: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settingsOpened = false
    @State private var settingsUnavailable = false
    @State private var copied = false

    private let retry: Bool
    private let start: () -> Void
    private let application: URL
    private var name: String { application.deletingPathExtension().lastPathComponent }

    package init(retry: Bool, start: @escaping () -> Void) {
        self.retry = retry
        self.start = start
        let bundle = Bundle.main
        application = bundle.bundleURL.pathExtension == "app" ? bundle.bundleURL
            : bundle.executableURL ?? bundle.bundleURL
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 43))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(retry ? "Check Full Disk Access" : "Set Up Live Capture")
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(retry
                         ? "macOS denied this copy of PeekInside access to system-wide activity. Full Disk Access lets the app access all files on your Mac."
                         : "macOS requires Full Disk Access to record system-wide activity. This lets PeekInside access all files on your Mac.")
                        .foregroundStyle(.secondary)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 14) {
                    step(1, "Find Full Disk Access") {
                        Text("Choose **Privacy & Security** → **Full Disk Access**.")
                        Button(action: openSettings) {
                            Label("Open System Settings", systemImage: "gearshape")
                        }
                        .keyboardShortcut(settingsOpened ? nil : .defaultAction)
                        if settingsUnavailable {
                            Text("Open System Settings from the Apple menu .")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                    step(2, "Turn on \(name)") {
                        if retry {
                            Text("Each build has a separate entry. Use **+** to add **\(application.lastPathComponent)** and turn it on. Check the build number in the list.")
                        } else {
                            Text("If it isn’t listed, click **+**, choose **\(application.lastPathComponent)**, then click **Open**.")
                        }
                        HStack(spacing: 10) {
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([application])
                            } label: {
                                Label("Show in Finder", systemImage: "folder")
                            }
                            .help(application.path)
                            Button(action: copyPath) {
                                Label(copied ? "Copied" : "Copy Path", systemImage: copied ? "checkmark" : "doc.on.doc")
                            }
                            .help("In the file picker, press ⇧⌘G and paste this path.\n" + application.path)
                        }
                        if copied {
                            Text("In the file picker, press ⇧⌘G, paste the path, then press Return.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if #available(macOS 27.3, *) {
                            DisclosureGroup("If macOS asks you to choose folders") {
                                Text("Folder access alone won’t allow live capture. To grant full access, choose **Bypass System Protections**, review the permissions, then choose **Turn On Full Disk Access**.")
                                    .font(.callout)
                                    .padding(.top, 3)
                            }
                            .font(.callout)
                        }
                    }
                    Divider()
                    step(3, "Return to PeekInside") {
                        Text("If macOS asks, choose **Quit & Reopen**. Start capture again and approve the administrator prompt.")
                    }
                }
                .padding(12)
            }
            HStack(spacing: 10) {
                Link("About Full Disk Access", destination: URL(string: "https://support.apple.com/149699")!)
                    .font(.callout)
                Spacer()
                Button("Not Now") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(retry ? "Retry Capture" : "Start Capture", action: start)
                    .keyboardShortcut(settingsOpened ? .defaultAction : nil)
            }
        }
        .padding(24)
        .frame(width: 510)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func step<Content: View>(_ number: Int, _ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "\(number).circle.fill")
                .font(.title2).foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.headline)
                    .accessibilityLabel("Step \(number). \(title)")
                    .accessibilityAddTraits(.isHeader)
                content()
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func openSettings() {
        // Recent versions of macOS may stop one level up at Privacy & Security.
        let workspace = NSWorkspace.shared
        let privacy = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!
        settingsOpened = workspace.open(privacy)
            || workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences").map(workspace.open) == true
        settingsUnavailable = !settingsOpened
    }

    private func copyPath() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        copied = pasteboard.setString(application.path, forType: .string)
    }
}
