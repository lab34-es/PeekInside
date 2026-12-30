import Contracts
import PDFKit
import XCTest
@testable import FilePreviewHost
@testable import FilePreviewUI

final class PDFPreviewTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func sample() throws -> Data {
        let data = NSMutableData()
        let sink = try XCTUnwrap(CGDataConsumer(data: data))
        var bounds = CGRect(x: 0, y: 0, width: 400, height: 600)
        let context = try XCTUnwrap(CGContext(consumer: sink, mediaBox: &bounds, nil))
        for gray in [0.2, 0.6] {
            context.beginPDFPage(nil)
            context.setFillColor(gray: gray, alpha: 1)
            context.fill(CGRect(x: 20, y: 440, width: 360, height: 140))
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    func testDocumentDetectionUsesContentsAndAllowsRawFormats() throws {
        let data = try sample()
        for name in ["notes.pdf", "trace.log", "no-extension"] {
            let url = directory.appendingPathComponent(name)
            try data.write(to: url)
            let request = FilePreviewRequest(path: url.path)
            let document = try XCTUnwrap(FilePreviewReader.read(request))
            guard case .pdf(let pdf) = document.preview.state else { return XCTFail("No PDF for \(name)") }
            XCTAssertEqual(pdf.data, data)
            XCTAssertEqual(PDFDocument(data: pdf.data)?.pageCount, 2)
            XCTAssertNil(document.continuation)
            for mode in [PreviewMode.hex, .text] {
                let raw = try XCTUnwrap(FilePreviewReader.read(request.displaying(mode)))
                guard case .ready(let page) = raw.preview.state else { return XCTFail("No raw preview") }
                XCTAssertEqual(page.binary, mode == .hex)
                XCTAssertTrue(page.text.hasPrefix(mode == .hex ? "25 50 44 46 2D" : "%PDF-"))
            }
        }
        let url = directory.appendingPathComponent("not-really.pdf")
        for text in ["Plain text\n", "Log contains %PDF-1.7\n", "%PDF-export started", "%PDF-1.70 debug"] {
            try Data(text.utf8).write(to: url)
            let file = try XCTUnwrap(FilePreviewReader.read(.init(path: url.path)))
            guard case .ready(let page) = file.preview.state else { return XCTFail("Expected text") }
            XCTAssertFalse(page.binary)
            XCTAssertEqual(page.text, text)
        }
        XCTAssertTrue(PDFSnapshot.hasHeader(Data("\u{feff} \n%PDF-2.0\r\n".utf8)))
    }

    func testLargePDFNeedsApprovalAndKeepsCompleteStableDocument() throws {
        let url = directory.appendingPathComponent("large")
        var data = try sample()
        // Move the entire table past the text preview's page limit.
        let pointer = try XCTUnwrap(data.range(of: Data("startxref".utf8), options: .backwards))
        let table = try XCTUnwrap(data.range(of: Data("xref".utf8), options: .backwards, in: 0..<pointer.lowerBound))
        let padding = FilePreviewReader.pageSize + 123
        let trailer = "startxref\n\(table.lowerBound + padding)\n%%EOF\n"
        data.replaceSubrange(pointer.lowerBound..., with: trailer.utf8)
        data.insert(contentsOf: Data(repeating: 32, count: padding), at: table.lowerBound)
        try data.write(to: url)
        let initial = try XCTUnwrap(FilePreviewReader.read(.init(path: url.path)))
        guard case .approval = initial.preview.state else { return XCTFail("Bypassed approval") }
        let request = try XCTUnwrap(initial.continuation)
        let approved = try XCTUnwrap(FilePreviewReader.read(request))
        guard case .pdf(let pdf) = approved.preview.state else { return XCTFail("Missing approved PDF") }
        XCTAssertNil(approved.continuation)
        XCTAssertEqual(pdf.data.count, data.count)
        let hex = try XCTUnwrap(FilePreviewReader.read(request.displaying(.hex)))
        guard case .ready(let page) = hex.preview.state else { return XCTFail("Lost approval on mode switch") }
        XCTAssertTrue(page.binary)
        let next = try XCTUnwrap(hex.continuation)
        guard case .pdf = try FilePreviewReader.read(next.displaying(.automatic))?.preview.state else {
            return XCTFail("Automatic must reopen the whole approved PDF")
        }
        try Data("Replaced".utf8).write(to: url)
        XCTAssertEqual(pdf.data, data)
        XCTAssertEqual(PDFDocument(data: pdf.data)?.pageCount, 2)
        try data.write(to: url, options: .atomic)
        guard case .approval = try FilePreviewReader.read(request.displaying(.hex))?.preview.state else {
            return XCTFail("Reused approval for replacement file")
        }
    }

    @MainActor func testPageNavigationZoomAndFitWidth() async throws {
        _ = NSApplication.shared
        let reader = PDFReader()
        reader.view?.frame = CGRect(x: 0, y: 0, width: 340, height: 320)
        await reader.load(try sample())
        XCTAssertEqual(reader.status, .ready)
        XCTAssertEqual(reader.pageCount, 2)
        XCTAssertEqual(reader.page, 1)
        let first = try XCTUnwrap(reader.currentPage)
        if reader.view == nil { reader.didFit(width: 320) }
        let fitted = reader.scale
        XCTAssertGreaterThan(fitted, 0)
        reader.zoom(increase: true)
        XCTAssertGreaterThan(reader.scale, fitted)
        reader.zoom(increase: false)
        reader.fitWidth()
        if reader.view == nil { reader.didFit(width: 320) }
        XCTAssertEqual(reader.scale, fitted, accuracy: 0.01)
        reader.navigate(forward: true)
        XCTAssertEqual(reader.page, 2)
        XCTAssertNotEqual(reader.currentPage, first)
        reader.navigate(forward: false)
        XCTAssertEqual(reader.page, 1)
        XCTAssertEqual(reader.currentPage, first)
    }

    @MainActor func testLockedAndIncompleteFiles() async throws {
        _ = NSApplication.shared
        let source = try XCTUnwrap(PDFDocument(data: sample()))
        let options: [PDFDocumentWriteOption: String] = [.ownerPasswordOption: "owner", .userPasswordOption: "sample"]
        let data = try XCTUnwrap(source.dataRepresentation(options: options))
        let locked = PDFReader()
        await locked.load(data)
        XCTAssertEqual(locked.status, .locked)
        XCTAssertNil(locked.view?.document)
        XCTAssertFalse(locked.unlock("wrong"))
        XCTAssertEqual(locked.status, .locked)
        XCTAssertTrue(locked.unlock("sample"))
        XCTAssertEqual(locked.status, .ready)
        XCTAssertEqual(locked.pageCount, 2)

        let invalid = PDFReader()
        await invalid.load(Data("%PDF-1.7\n".utf8))
        XCTAssertEqual(invalid.status, .invalid)
        XCTAssertNil(invalid.view?.document)
    }
}
