import IOSurface
import PDFKit
import SwiftUI

// An action may point at an arbitrary document. Keep navigation inside
// the selected PDF, even if an annotation links to a URL or another file.
private final class InspectorPDFView: PDFView {
    override func perform(_ action: PDFAction) {
        if action is PDFActionGoTo { super.perform(action) }
    }
}

// One native view per selection. Process updates and SwiftUI layout passes
// must preserve the current page, selection and magnification.
@MainActor
final class PDFReader: NSObject, ObservableObject, PDFViewDelegate {
    enum Status { case loading, locked, invalid, ready }

    // PDFView requires IOSurface for tiling. In a restricted environment
    // PDFKit can crash when releasing a tile it couldn't allocate.
    private static let supportsTiles = IOSurface(properties: [.width: 64, .height: 64, .bytesPerElement: 4]) != nil
    let view: PDFView?
    @Published private(set) var status = Status.loading
    @Published private(set) var page = 1
    @Published private(set) var scale: CGFloat = 1
    @Published private(set) var fitsWidth = true
    private var document: PDFDocument?

    var pageCount: Int { status == .ready ? document?.pageCount ?? 0 : 0 }
    var currentPage: PDFPage? { status == .ready ? document?.page(at: page - 1) : nil }
    var canZoomIn: Bool { view?.canZoomIn ?? (scale < 8) }
    var canZoomOut: Bool { view?.canZoomOut ?? (scale > 0.1) }

    override init() {
        view = Self.supportsTiles ? InspectorPDFView() : nil
        super.init()
        guard let view else { return }
        view.setAccessibilityLabel("PDF preview")
        view.delegate = self
        view.acceptsDraggedFiles = false
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.backgroundColor = .underPageBackgroundColor
    }

    nonisolated func pdfViewWillClick(onLink sender: PDFView, with url: URL) {}
    nonisolated func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) {}

    func load(_ data: Data) async {
        guard status == .loading else { return }
        let document = await Task.detached(priority: .userInitiated) { PDFDocument(data: data) }.value
        guard !Task.isCancelled else { return }
        self.document = document
        if document?.isLocked == true { status = .locked }
        else { display() }
    }

    func unlock(_ password: String) -> Bool {
        guard status == .locked, document?.unlock(withPassword: password) == true else { return false }
        display()
        return true
    }

    private func display() {
        guard let document, document.pageCount > 0, document.page(at: 0)?.hasDisplayArea == true else {
            status = .invalid
            return
        }
        view?.document = document
        view?.autoScales = true
        status = .ready
        updatePosition()
    }

    func updatePosition() {
        guard let view, let document = view.document, let current = view.currentPage else { return }
        let index = document.index(for: current)
        if index < document.pageCount, page != index + 1 { page = index + 1 }
        let value = view.scaleFactor
        if value.isFinite, value > 0, scale != value { scale = value }
    }

    func navigate(forward: Bool) {
        guard status == .ready else { return }
        if let view {
            if forward { view.goToNextPage(nil) }
            else { view.goToPreviousPage(nil) }
            updatePosition()
        } else {
            page = min(pageCount, max(1, page + (forward ? 1 : -1)))
        }
    }

    func zoom(increase: Bool) {
        if let view {
            view.autoScales = false
            if increase { view.zoomIn(nil) }
            else { view.zoomOut(nil) }
            updatePosition()
        } else {
            fitsWidth = false
            scale = min(8, max(0.1, scale * (increase ? 1.25 : 0.8)))
        }
    }

    func fitWidth() {
        fitsWidth = true
        if let view {
            view.autoScales = true
            updatePosition()
        }
    }

    func didFit(width: CGFloat) {
        guard fitsWidth, let original = currentPage?.displaySize.width, original > 0, width > 0 else { return }
        scale = width / original
    }
}
