import SwiftUI
import Contracts

package struct FilePreviewPanel: View {
    private let preview: FilePreview
    @Binding private var mode: PreviewMode
    private let canGoBack: Bool
    private let canGoForward: Bool
    private let close: () -> Void
    private let refresh: () -> Void
    private let approve: () -> Void
    private let previous: () -> Void
    private let next: () -> Void
    @State private var wrap = true

    package init(_ preview: FilePreview, mode: Binding<PreviewMode>, canGoBack: Bool, canGoForward: Bool,
                 close: @escaping () -> Void, refresh: @escaping () -> Void, approve: @escaping () -> Void,
                 previous: @escaping () -> Void, next: @escaping () -> Void) {
        self.preview = preview
        _mode = mode
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.close = close
        self.refresh = refresh
        self.approve = approve
        self.previous = previous
        self.next = next
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: documentSymbol).foregroundStyle(.secondary)
                Text((preview.path as NSString).lastPathComponent)
                    .font(.headline).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer(minLength: 4)
                Button(action: refresh) { Label("Refresh File", systemImage: "arrow.clockwise") }
                    .disabled(isLoading).help("Read the current file from disk")
                Button(action: close) { Label("Close Preview", systemImage: "xmark") }
                    .help("Close file preview")
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            Text(preview.path)
                .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled).help(preview.path)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    private var isLoading: Bool {
        if case .loading = preview.state { return true }
        return false
    }

    private var documentSymbol: String {
        if case .pdf = preview.state { return "doc.richtext" }
        return "doc.text"
    }

    private var sizeLabel: String {
        guard let size = preview.size else { return "" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    @ViewBuilder private var content: some View {
        switch preview.state {
        case .loading:
            ProgressView("Reading file…").controlSize(.small)
        case .missing:
            ContentUnavailableView {
                Label("File Not Found", systemImage: "doc.badge.ellipsis")
            } description: {
                Text("This file no longer exists at the recorded path. It may have been moved or deleted.")
            } actions: {
                Button("Check Again", action: refresh)
            }
        case .denied:
            ContentUnavailableView {
                Label("Access Denied", systemImage: "lock")
            } description: {
                Text("macOS denied read access to this file. Check its permissions and try again.")
            } actions: {
                Button("Try Again", action: refresh)
            }
        case .failed(let reason):
            ContentUnavailableView {
                Label("Can’t Read File", systemImage: "exclamationmark.triangle")
            } description: {
                Text(reason)
            } actions: {
                Button("Try Again", action: refresh)
            }
        case .approval:
            ContentUnavailableView {
                Label("Open Large File?", systemImage: "doc.badge.clock")
            } description: {
                Text("This file exceeds the 5 MB automatic preview limit. Open it read-only in this sidebar?")
                if let size = preview.size {
                    Text("\(sizeLabel) (\(size.formatted()) bytes)").font(.callout.monospacedDigit())
                }
            } actions: {
                HStack {
                    Button("Cancel", action: close)
                    Button("Open Preview", action: approve).buttonStyle(.borderedProminent).fixedSize()
                }
            }
        case .pdf(let file):
            PDFPreviewPanel(file: file, sizeLabel: sizeLabel, mode: $mode)
                .id(file.id)
        case .ready(let page):
            PreviewEditor(page: page, sizeLabel: sizeLabel, mode: $mode, wrap: $wrap)
                .id(page.id)
            if canGoBack || canGoForward {
                Divider()
                HStack(spacing: 8) {
                    Button(action: previous) { Label("Previous Page", systemImage: "chevron.left") }
                        .disabled(!canGoBack).help("Previous page")
                    Spacer(minLength: 0)
                    Text("Bytes \((page.bytes.lowerBound + 1).formatted())–\(page.bytes.upperBound.formatted())")
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Button(action: next) { Label("Next Page", systemImage: "chevron.right") }
                        .disabled(!canGoForward).help("Next page")
                }
                .font(.callout).labelStyle(.iconOnly).controlSize(.small)
                .padding(.horizontal, 12).frame(height: 32)
            }
        }
    }

    package var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct PreviewFormatMenu: View {
    let format: String
    @Binding var mode: PreviewMode

    var body: some View {
        Menu {
            Picker("View As", selection: $mode) {
                ForEach(PreviewMode.allCases, id: \.self) { choice in
                    Text(choice.rawValue).tag(choice)
                }
            }.pickerStyle(.inline)
        } label: { Text(mode == .hex ? "Hex" : format) }
            .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
            .accessibilityLabel("Preview format")
            .accessibilityValue("\(mode.rawValue), \(format)")
            .help("View this file as text or hex, or detect the format automatically")
    }
}

private struct PreviewEditor: View {
    let page: PreviewPage
    let sizeLabel: String
    @Binding var mode: PreviewMode
    @Binding var wrap: Bool
    @State private var findRequest = 0
    @State private var position: TextPosition?

    var body: some View {
        HStack(spacing: 10) {
            Text(sizeLabel).help("\(page.bytes.count.formatted()) bytes on this page")
            PreviewFormatMenu(format: page.encoding, mode: $mode)
            Spacer(minLength: 0)
            if !page.binary {
                Toggle(isOn: $wrap) { Label("Wrap Lines", systemImage: "return") }
                    .toggleStyle(.button).help("Wrap lines")
            }
            Button { findRequest += 1 } label: { Label("Find", systemImage: "magnifyingglass") }
                .buttonStyle(.borderless).help("Find in this page")
        }
        .controlSize(.small).labelStyle(.iconOnly).font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 14).frame(height: 33)
        Divider()
        NumberedTextView(page: page, wrap: wrap && !page.binary, findRequest: findRequest,
                         position: Binding(get: { position ?? TextPosition(line: page.firstLine, column: 1) },
                                           set: { position = $0 }))
            .clipped()
        Divider()
        HStack(spacing: 10) {
            Image(systemName: "lock").help("Read-only preview of the current file on disk")
                .accessibilityLabel("Read-only")
            if page.binary {
                Text("8 bytes per row")
            } else {
                Text(page.lineStarts.count == 1 ? "1 line" : "\(page.lineStarts.count.formatted()) lines")
            }
            Spacer(minLength: 0)
            Text("Ln \((position?.line ?? page.firstLine).formatted()), Col \((position?.column ?? 1).formatted())")
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        .padding(.horizontal, 14).frame(height: 30)
    }
}
