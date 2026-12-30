import Foundation
import Combine
import Contracts
import FilePreviewHost

// The selection belongs to this window. Live process snapshots and table
// updates must never restart the read or implicitly approve another file.
@MainActor
package final class FileInspector: ObservableObject {
    @Published package private(set) var preview: FilePreview?
    private var work: Task<Void, Never>?
    private var pages: [FilePreviewRequest] = []
    private var continuation: FilePreviewRequest?

    package init() {}
    deinit { work?.cancel() }

    package var canGoBack: Bool { pages.count > 1 }
    package var mode: PreviewMode { pages.last?.mode ?? .automatic }
    package var canGoForward: Bool {
        guard case .ready = preview?.state else { return false }
        return continuation != nil
    }

    package func select(_ action: ActionRow?) {
        guard let path = action?.filePath else { close(); return }
        start(FilePreviewRequest(path: path))
    }

    package func refresh() {
        guard let path = preview?.path else { return }
        start(FilePreviewRequest(path: path).displaying(mode))
    }

    package func setMode(_ mode: PreviewMode) {
        guard let request = pages.last, request.mode != mode else { return }
        switch preview?.state {
        case .ready, .pdf: start(request.displaying(mode))
        default: break
        }
    }

    package func approve() {
        guard case .approval = preview?.state, let continuation else { return }
        start(continuation)
    }

    package func nextPage() {
        guard case .ready = preview?.state, let continuation else { return }
        pages.append(continuation)
        load(continuation)
    }

    package func previousPage() {
        guard case .ready = preview?.state, canGoBack else { return }
        pages.removeLast()
        if let page = pages.last { load(page) }
    }

    package func close() {
        work?.cancel()
        work = nil
        continuation = nil
        pages.removeAll()
        preview = nil
    }

    private func start(_ request: FilePreviewRequest) {
        pages = [request]
        load(request)
    }

    private func load(_ request: FilePreviewRequest) {
        work?.cancel()
        continuation = nil
        let loading = FilePreview(path: request.path, state: .loading)
        if preview != nil { preview = loading }
        work = Task { [weak self] in
            guard !Task.isCancelled else { return }
            // Avoid flashing an empty sidebar for directories and other
            // non-regular files while still giving feedback on slow volumes.
            let progress = Task { [weak self] in
                try await Task.sleep(for: .milliseconds(180))
                if !Task.isCancelled { self?.preview = loading }
            }
            defer { progress.cancel() }
            let reader = Task.detached(priority: .userInitiated) { try FilePreviewReader.read(request) }
            do {
                let response = try await withTaskCancellationHandler(operation: {
                    try await reader.value
                }, onCancel: {
                    progress.cancel()
                    reader.cancel()
                })
                guard !Task.isCancelled, let self else { return }
                self.continuation = response?.continuation
                self.preview = response?.preview
            } catch {
                guard !Task.isCancelled else { return }
                self?.preview = FilePreview(path: request.path, state: .failed(error.localizedDescription))
            }
        }
    }
}
