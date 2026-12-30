import Contracts
import PDFKit
import SwiftUI

struct PDFPreviewPanel: View {
    let file: PreviewPDF
    let sizeLabel: String
    @Binding var mode: PreviewMode
    @StateObject private var reader = PDFReader()
    @State private var password = ""
    @State private var incorrectPassword = false

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            switch reader.status {
            case .loading:
                ProgressView("Opening PDF…").controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .locked:
                unlockPrompt
            case .invalid:
                ContentUnavailableView {
                    Label("Can’t Display PDF", systemImage: "doc.badge.ellipsis")
                } description: {
                    Text("The PDF may be incomplete or damaged. Try refreshing the preview.")
                } actions: {
                    Button("View Hex") { mode = .hex }
                }
            case .ready:
                canvas.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                Divider()
                navigation
            }
        }
        .task { await reader.load(file.data) }
    }

    @ViewBuilder private var canvas: some View {
        if let view = reader.view {
            PDFCanvas(view: view)
                .onAppear(perform: reader.updatePosition)
                .onReceive(NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: view)
                    .merge(with: NotificationCenter.default.publisher(for: .PDFViewScaleChanged, object: view))
                    .receive(on: RunLoop.main)) { _ in reader.updatePosition() }
        } else if let page = reader.currentPage, page.hasDisplayArea {
            let size = page.displaySize
            ScrollView(reader.fitsWidth ? .vertical : [.horizontal, .vertical]) {
                PDFPageImage(page: page)
                    .aspectRatio(size, contentMode: .fit)
                    .frame(width: reader.fitsWidth ? nil : size.width * reader.scale,
                           height: reader.fitsWidth ? nil : size.height * reader.scale)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { reader.didFit(width: $0) }
                    .background(.white).padding(8)
                    .frame(maxWidth: .infinity)
            }
            .id(reader.page)
            .background(Color(nsColor: .underPageBackgroundColor))
        } else {
            ContentUnavailableView("Page Unavailable", systemImage: "doc.badge.ellipsis")
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Text(sizeLabel).lineLimit(1)
            PreviewFormatMenu(format: "PDF", mode: $mode)
            Spacer(minLength: 0)
            if reader.status == .ready {
                Button { reader.zoom(increase: false) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                    .disabled(!reader.canZoomOut).help("Zoom out")
                Button { reader.zoom(increase: true) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                    .disabled(!reader.canZoomIn).help("Zoom in")
                Button(action: reader.fitWidth) { Label("Fit to Width", systemImage: "arrow.left.and.right.square") }
                    .help("Fit to width")
            }
        }
        .buttonStyle(.borderless).controlSize(.small).labelStyle(.iconOnly)
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 14).frame(height: 33)
    }

    private var navigation: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock").accessibilityLabel("Read-only").help("Read-only PDF preview")
            Spacer(minLength: 0)
            Button { reader.navigate(forward: false) } label: {
                Label("Previous Page", systemImage: "chevron.left")
            }.disabled(reader.page <= 1).help("Previous page")
            Text("Page \(reader.page) of \(reader.pageCount)").lineLimit(1).minimumScaleFactor(0.8)
            Button { reader.navigate(forward: true) } label: {
                Label("Next Page", systemImage: "chevron.right")
            }.disabled(reader.page >= reader.pageCount).help("Next page")
            Spacer(minLength: 0)
            Text(reader.scale, format: .percent.precision(.fractionLength(0))).help("Zoom level")
        }
        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        .labelStyle(.iconOnly).buttonStyle(.borderless).controlSize(.small)
        .padding(.horizontal, 14).frame(height: 32)
    }

    private var unlockPrompt: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.doc").font(.largeTitle).foregroundStyle(.secondary)
            Text("Password Required").font(.headline)
            SecureField("PDF password", text: $password)
                .textFieldStyle(.roundedBorder).onSubmit(unlock)
                .onChange(of: password) { if !password.isEmpty { incorrectPassword = false } }
            if incorrectPassword {
                Text("Incorrect password. Try again.").font(.callout).foregroundStyle(.red)
            }
            Button("Unlock PDF", action: unlock)
                .buttonStyle(.borderedProminent).disabled(password.isEmpty)
        }
        .frame(maxWidth: 240).padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        incorrectPassword = !reader.unlock(password)
        password = ""
    }
}

private struct PDFCanvas: NSViewRepresentable {
    let view: PDFView

    func makeNSView(context: Context) -> PDFView { view }
    func updateNSView(_ nsView: PDFView, context: Context) {}
}
