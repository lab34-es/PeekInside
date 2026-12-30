import SwiftUI
import Contracts

package struct SearchField: NSViewRepresentable {
    @Binding var query: String
    let placeholder: String
    package init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        _query = text
    }
    package func makeCoordinator() -> Coordinator { Coordinator($query) }
    package func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }
    package func updateNSView(_ field: NSSearchField, context: Context) {
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        if field.stringValue != query { field.stringValue = query }
    }
    package final class Coordinator: NSObject, NSSearchFieldDelegate {
        let text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }
        package func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { text.wrappedValue = field.stringValue }
        }
    }
}

package struct ProcessIcon: View {
    let path: String
    let image: NSImage?
    let size: CGFloat
    package init(_ row: ProcessRow, image: NSImage?, size: CGFloat = 22) {
        self.path = row.info.path
        self.image = image
        self.size = size
    }

    private var symbol: String {
        if path.contains(".app/") { return "macwindow" }
        if path.contains("/bin/") || path.contains("/sbin/") { return "terminal.fill" }
        return "gearshape.fill"
    }

    package var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: symbol).resizable().scaledToFit()
                    .foregroundStyle(path.contains(".app/") ? Color.blue : Color.gray)
                    .padding(size * 0.1)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

package struct ProcessStatus: View {
    let state: String
    let color: Color
    package init(_ row: ProcessRow, live: Bool) {
        state = row.exited ? "Exited" : (live ? "Running" : "Observed")
        color = row.exited ? .secondary : (live ? .green : .blue)
    }
    package var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(color)
            Text(state)
        }
    }
}
