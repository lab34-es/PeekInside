import SwiftUI
import Contracts
import NativeUI

package struct ProcessHeader: View {
    let process: ProcessRow
    let parent: ProcessRow?
    let image: NSImage?
    let live: Bool
    let select: (UUID) -> Void
    package init(_ process: ProcessRow, parent: ProcessRow?, image: NSImage?, live: Bool,
                 select: @escaping (UUID) -> Void) {
        self.process = process
        self.parent = parent
        self.image = image
        self.live = live
        self.select = select
    }
    package var body: some View {
        HStack(spacing: 15) {
            ProcessIcon(process, image: image, size: 58)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 12) {
                    Text(process.name).font(.title.bold()).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                    ProcessStatus(process, live: live).font(.callout).foregroundStyle(.secondary)
                        .fixedSize()
                }
                if !process.info.path.isEmpty {
                    Text(process.info.path).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(process.info.path)
                }
                HStack(spacing: 10) {
                    Text("PID \(String(process.pid))").monospacedDigit()
                    if let uid = process.info.uid {
                        Divider()
                        Text("UID \(String(uid))").monospacedDigit()
                    }
                    if let parent {
                        Divider()
                        Text("Parent")
                        Button(parent.name) { select(parent.id) }.buttonStyle(.link)
                            .help("Show \(parent.name) (\(parent.pid))")
                    }
                }
                .lineLimit(1).font(.callout).frame(height: 17)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 21).padding(.top, 14).padding(.bottom, 17)
    }
}
