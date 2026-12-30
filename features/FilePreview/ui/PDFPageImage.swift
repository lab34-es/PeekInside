import PDFKit
import SwiftUI

extension PDFPage {
    var hasDisplayArea: Bool {
        let size = displaySize
        return size.width > 0 && size.height > 0 && size.width.isFinite && size.height.isFinite
    }

    var displaySize: CGSize {
        let size = bounds(for: .cropBox).size
        return rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }
}

// Where the window server cannot provide tiles, use AppKit's vector
// drawing handler so a zoomed page can still render at display resolution.
struct PDFPageImage: NSViewRepresentable {
    let page: PDFPage

    func makeNSView(context: Context) -> NSImageView {
        let image = NSImage(size: page.displaySize, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            page.draw(with: .cropBox, to: context)
            return true
        }
        image.cacheMode = .never
        let view = NSImageView(image: image)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.setAccessibilityLabel("PDF preview")
        return view
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: page.displaySize)
    }
}
