import Foundation

package enum PreviewMode: String, Sendable, CaseIterable {
    case automatic = "Automatic"
    case text = "Text"
    case hex = "Hex"
}

package struct FilePreview: Sendable {
    package enum State: Sendable {
        case loading
        case missing
        case denied
        case failed(String)
        case approval
        case ready(PreviewPage)
        case pdf(PreviewPDF)
    }

    package let path: String
    package let size: Int64?
    package let state: State

    package init(path: String, size: Int64? = nil, state: State) {
        self.path = path
        self.size = size
        self.state = state
    }
}

// PDFKit needs the complete document, including the cross-reference table.
// The UI only sees the bytes read from the checked file descriptor.
package struct PreviewPDF: Sendable, Identifiable {
    package let id = UUID()
    package let data: Data

    package init(data: Data) { self.data = data }
}

// NSTextView uses UTF-16 offsets. Build the line index once on the reader
// task so scrolling only needs to look up the visible lines.
package struct PreviewPage: Sendable, Identifiable {
    package let id = UUID()
    package let text: String
    package let encoding: String
    package let lineStarts: [Int]
    package let firstLine: Int
    package let bytes: Range<Int64>
    package let binary: Bool

    package init(text: String, encoding: String, lineStarts: [Int], firstLine: Int,
                 bytes: Range<Int64>, binary: Bool) {
        self.text = text
        self.encoding = encoding
        self.lineStarts = lineStarts
        self.firstLine = firstLine
        self.bytes = bytes
        self.binary = binary
    }

    package func lineIndex(at offset: Int) -> Int {
        var low = 0, high = lineStarts.count
        while low < high {
            let middle = (low + high) / 2
            if lineStarts[middle] <= offset { low = middle + 1 }
            else { high = middle }
        }
        return max(0, low - 1)
    }
}
