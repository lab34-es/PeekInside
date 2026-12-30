import XCTest
import Darwin
import Contracts
@testable import FilePreviewHost

final class FilePreviewReaderTests: XCTestCase {
    private var directory: URL!
    private var file: URL { directory.appendingPathComponent("script → example.txt") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func read(_ request: FilePreviewRequest? = nil) throws -> FilePreviewResult {
        try XCTUnwrap(FilePreviewReader.read(request ?? FilePreviewRequest(path: file.path)))
    }

    private func page(_ response: FilePreviewResult) throws -> PreviewPage {
        guard case .ready(let page) = response.preview.state else {
            XCTFail("Expected a readable document")
            throw CocoaError(.fileReadUnknown)
        }
        return page
    }

    func testMissingAndNonRegularFiles() throws {
        guard case .missing = try read().preview.state else { return XCTFail("Expected missing file") }
        XCTAssertEqual(mkfifo(file.path, 0o600), 0)
        let socket = directory.appendingPathComponent("device-link")
        try FileManager.default.createSymbolicLink(atPath: socket.path, withDestinationPath: "/dev/null")
        for path in [directory.path, file.path, socket.path, "/dev/null", "/dev/zero", "/dev/fd/0",
                     "/", "relative.txt", "https://example.com", "/tmp/file\0other"] {
            XCTAssertNil(try FilePreviewReader.read(.init(path: path)))
        }
    }

    func testEmptyUTF8AndUTF16DocumentsAndLineNumbers() throws {
        try Data().write(to: file)
        let empty = try page(read())
        XCTAssertEqual(empty.text, "")
        XCTAssertEqual(empty.lineStarts, [0])
        let content = "😀a\r\ne\u{301}\rβ\nλ\u{2028}"
        for encoding in [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian] {
            let bytes = try XCTUnwrap(("\u{feff}" + content).data(using: encoding))
            try bytes.write(to: file)
            let response = try read()
            let preview = try page(response)
            XCTAssertNil(response.continuation)
            XCTAssertEqual(preview.text, content)
            XCTAssertEqual(preview.lineStarts, [0, 5, 8, 10, 12])
            XCTAssertEqual(preview.lineIndex(at: 4), 0)
            XCTAssertEqual(preview.lineIndex(at: 5), 1)
            XCTAssertEqual(preview.lineIndex(at: 9), 2)
            XCTAssertEqual(preview.lineIndex(at: content.utf16.count), 4)
            XCTAssertEqual(preview.bytes, 0..<Int64(bytes.count))
        }
    }

    func testExactlyFiveMillionBytesIsAutomaticAndLargerRequiresApproval() throws {
        let boundary = 5_000_000
        try Data(repeating: 65, count: boundary).write(to: file)
        XCTAssertEqual(try page(read()).text.utf8.count, boundary)
        try Data(repeating: 66, count: boundary + 1).write(to: file)
        let prompt = try read()
        guard case .approval = prompt.preview.state else { return XCTFail("Read too early") }
        XCTAssertEqual(prompt.preview.size, 5_000_001)
        let approved = try XCTUnwrap(prompt.continuation)
        let opened = try page(read(approved))
        XCTAssertEqual(opened.text.utf8.count, boundary + 1)
        XCTAssertEqual(opened.text.first, "B")
        guard case .approval = try read().preview.state else { return XCTFail("Approval must be per selection") }
    }

    func testApprovalCannotTransferToReplacementOrLargerFile() throws {
        let size = 5_000_001
        try Data(repeating: 65, count: size).write(to: file)
        let first = try XCTUnwrap(read().continuation)
        try Data(repeating: 66, count: size).write(to: file, options: .atomic)
        let second = try read(first)
        guard case .approval = second.preview.state else { return XCTFail("Opened a replacement file") }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(size + 10))
        try handle.close()
        guard case .approval = try read(second.continuation).preview.state else { return XCTFail("File grew") }
        try FileManager.default.removeItem(at: file)
        guard case .missing = try read(first).preview.state else { return XCTFail("Expected missing after removal") }
    }

    func testModeChangesRespectFileSizeApproval() throws {
        try Data(repeating: 65, count: 5_000_001).write(to: file)
        let hexRequest = FilePreviewRequest(path: file.path).displaying(.hex)
        let prompt = try read(hexRequest)
        guard case .approval = prompt.preview.state else { return XCTFail("Hex needs approval too") }
        let approved = try XCTUnwrap(prompt.continuation)
        let first = try read(approved)
        XCTAssertTrue(try page(first).binary)
        let next = try XCTUnwrap(first.continuation)
        let automatic = next.displaying(.automatic)
        let text = try page(read(automatic))
        XCTAssertFalse(text.binary)
        XCTAssertEqual(text.bytes, 0..<5_000_001)
        try Data(repeating: 66, count: 5_000_002).write(to: file, options: .atomic)
        guard case .approval = try read(next.displaying(.text)).preview.state else {
            return XCTFail("Changing modes must not approve a replacement file")
        }
    }

    func testForcedTextKeepsBinaryPagesBoundedAndPreservesSplitScalars() throws {
        let count = FilePreviewReader.forcedTextPageSize - 2
        let input = Data(repeating: 0, count: count) + Data("😃 end\n".utf8)
        try input.write(to: file)
        XCTAssertTrue(try page(read()).binary)
        let first = try read(FilePreviewRequest(path: file.path).displaying(.text))
        let a = try page(first)
        XCTAssertFalse(a.binary)
        XCTAssertEqual(a.text.first, "␀")
        XCTAssertEqual(a.bytes.upperBound, Int64(count))
        let rest = try read(XCTUnwrap(first.continuation))
        let b = try page(rest)
        XCTAssertEqual(b.text, "😃 end\n")
        XCTAssertEqual(b.bytes, Int64(count)..<Int64(input.count))
        XCTAssertNil(rest.continuation)
    }

    func testApprovedFileCanBeReadToEndWithBoundedPages() throws {
        let count = FilePreviewReader.pageSize
        let first = String(repeating: "abc\n", count: count / 4 - 1)
        let input = first + "last line 😃\r\nend"
        try Data(input.utf8).write(to: file)
        let approval = try XCTUnwrap(read().continuation)
        let initial = try read(approval)
        let a = try page(initial)
        let remaining = try read(XCTUnwrap(initial.continuation))
        let b = try page(remaining)
        XCTAssertEqual(a.text.utf8.count, first.utf8.count)
        XCTAssertEqual(b.text, "last line 😃\r\nend")
        XCTAssertEqual(b.firstLine, count / 4)
        XCTAssertEqual(a.bytes.upperBound, b.bytes.lowerBound)
        XCTAssertEqual(b.bytes.upperBound, Int64(input.utf8.count))
        XCTAssertNil(remaining.continuation)
    }

    func testUnicodeAndCRLFBoundaries() throws {
        for (text, boundary) in [("abc😃xyz", 5), ("abc\r\nxyz", 4), ("αêβ", 5)] {
            let input = Data(text.utf8)
            let a = try PreviewDecoder.decode(Data(input.prefix(boundary)), from: .init(), size: Int64(input.count))
            let start = try XCTUnwrap(a.next)
            let b = try PreviewDecoder.decode(Data(input.dropFirst(Int(start.offset))), from: start, size: Int64(input.count))
            XCTAssertEqual(a.page.text + b.page.text, text)
            XCTAssertFalse(a.page.binary)
            XCTAssertFalse(b.page.binary)
            XCTAssertEqual(start.line, 1)
        }
    }

    func testBinaryHexPreviewAndLastPage() throws {
        let input = Data(repeating: 0, count: PreviewDecoder.hexPageSize) + Data([0x00, 0x7f, 0x41, 0xff])
        try input.write(to: file)
        let first = try read()
        let preview = try page(first)
        XCTAssertTrue(preview.binary)
        XCTAssertEqual(preview.lineStarts.count, PreviewDecoder.hexPageSize / 8)
        let second = try read(XCTUnwrap(first.continuation))
        let remaining = try page(second)
        XCTAssertTrue(remaining.text.hasPrefix("00 7F 41 FF"))
        XCTAssertTrue(remaining.text.hasSuffix("..A."))
        XCTAssertEqual(remaining.firstLine, preview.lineStarts.count + 1)
        XCTAssertNil(second.continuation)
    }
}
