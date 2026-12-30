import AppKit
import SwiftUI
import Contracts

struct TextPosition: Equatable {
    let line: Int
    let column: Int
}

// Use AppKit's text selection, copy, find bar, scrolling and keyboard navigation.
// The parent gives each page its own identity so ordinary capture updates never
// reset the document, scroll position or selection.
struct NumberedTextView: NSViewRepresentable {
    let page: PreviewPage
    let wrap: Bool
    let findRequest: Int
    @Binding var position: TextPosition

    func makeCoordinator() -> Coordinator { Coordinator(page, position: $position) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.clipsToBounds = true
        scroll.contentView.clipsToBounds = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor

        let text = NSTextView(usingTextLayoutManager: false)
        text.setAccessibilityLabel(page.binary ? "File bytes" : "File contents")
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.importsGraphics = false
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.isGrammarCheckingEnabled = false
        text.allowsUndo = false
        text.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        text.textColor = .textColor
        text.backgroundColor = .textBackgroundColor
        text.textContainerInset = NSSize(width: 6, height: 10)
        text.isVerticallyResizable = true
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.minSize = .zero
        text.layoutManager?.allowsNonContiguousLayout = false
        scroll.documentView = text
        configureWrapping(text, in: scroll)
        text.string = page.text
        text.setSelectedRange(NSRange(location: 0, length: 0))
        text.delegate = context.coordinator
        scroll.hasVerticalRuler = true
        scroll.hasHorizontalRuler = false
        scroll.verticalRulerView = LineNumberRuler(scroll: scroll, text: text, page: page)
        scroll.rulersVisible = true
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.lastSearch = findRequest
        return scroll
    }

    private func configureWrapping(_ text: NSTextView, in scroll: NSScrollView) {
        scroll.hasHorizontalScroller = !wrap
        text.isHorizontallyResizable = !wrap
        text.autoresizingMask = wrap ? [.width] : []
        let width = max(1, scroll.contentSize.width)
        // TextKit only synchronizes widthTracksTextView on a future frame
        // change. Restore a finite width immediately when re-enabling wrap.
        text.textContainer?.widthTracksTextView = false
        let lineWidth = wrap ? max(1, width - 2 * text.textContainerInset.width) : CGFloat.greatestFiniteMagnitude
        text.textContainer?.containerSize = NSSize(width: lineWidth, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = wrap
        text.setFrameSize(NSSize(width: width, height: max(1, text.frame.height)))
        if !text.string.isEmpty { text.sizeToFit() }
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        if text.isHorizontallyResizable == wrap {
            configureWrapping(text, in: scroll)
            text.scrollRangeToVisible(text.selectedRange())
            scroll.verticalRulerView?.needsDisplay = true
        }
        if context.coordinator.lastSearch != findRequest {
            context.coordinator.lastSearch = findRequest
            scroll.window?.makeFirstResponder(text)
            let item = NSMenuItem()
            item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
            text.performFindPanelAction(item)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let page: PreviewPage
        let position: Binding<TextPosition>
        var lastSearch = 0

        init(_ page: PreviewPage, position: Binding<TextPosition>) {
            self.page = page
            self.position = position
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let text = notification.object as? NSTextView else { return }
            let offset = text.selectedRange().location
            guard offset != NSNotFound else { return }
            let line = page.lineIndex(at: offset)
            let current = TextPosition(line: page.firstLine + line, column: offset - page.lineStarts[line] + 1)
            if position.wrappedValue != current { position.wrappedValue = current }
            text.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }
    }
}

// Ask TextKit for the visible fragments rather than creating a view for every
// line. Only the first fragment of a wrapped line receives a number.
final class LineNumberRuler: NSRulerView {
    private let page: PreviewPage
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    init(scroll: NSScrollView, text: NSTextView, page: PreviewPage) {
        self.page = page
        super.init(scrollView: scroll, orientation: .verticalRuler)
        clipsToBounds = true
        clientView = text
        let widest = String(page.firstLine + page.lineStarts.count - 1) as NSString
        ruleThickness = max(34, ceil(widest.size(withAttributes: [.font: font]).width) + 18)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    required init(coder: NSCoder) { fatalError("LineNumberRuler is created programmatically") }
    override var isFlipped: Bool { true }
    @objc private func scrolled() { needsDisplay = true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let text = clientView as? NSTextView, let layout = text.layoutManager,
              let container = text.textContainer else { return }
        NSColor.controlBackgroundColor.setFill()
        rect.intersection(bounds).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: rect.minY, width: 1, height: rect.height).fill()
        let origin = text.textContainerOrigin
        let visible = text.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let active = page.lineIndex(at: text.selectedRange().location)

        func drawNumber(_ index: Int, at fragment: NSRect) {
            let number = String(page.firstLine + index) as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: index == active ? NSColor.labelColor : NSColor.secondaryLabelColor
            ]
            let size = number.size(withAttributes: attributes)
            let center = convert(NSPoint(x: 0, y: fragment.midY + origin.y), from: text)
            number.draw(at: NSPoint(x: bounds.maxX - size.width - 9, y: floor(center.y - size.height / 2)),
                        withAttributes: attributes)
        }

        layout.enumerateLineFragments(forGlyphRange: glyphs) { [self] fragment, _, _, range, _ in
            let offset = layout.characterIndexForGlyph(at: range.location)
            let line = page.lineIndex(at: offset)
            if page.lineStarts[line] == offset { drawNumber(line, at: fragment) }
        }
        if layout.extraLineFragmentTextContainer === container, !layout.extraLineFragmentRect.isEmpty {
            drawNumber(page.lineStarts.count - 1, at: layout.extraLineFragmentRect)
        }
    }
}
