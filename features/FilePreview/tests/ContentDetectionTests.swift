import Foundation
import XCTest
import Contracts
@testable import FilePreviewHost

final class ContentDetectionTests: XCTestCase {
    private func preview(_ bytes: Data) throws -> PreviewPage {
        try PreviewDecoder.decode(bytes, from: PagePosition(), size: Int64(bytes.count)).page
    }

    func testNamesDoNotDeterminePresentation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = "[info] Test started\n[info] Finished ✅\n"
        let inputs = [(Data(log.utf8), false), (Data([0, 1, 2, 0x7f, 0xff, 0, 0x20, 0x16]), true)]
        for name in ["events.log", "results.txt", "trace.bin", "program.dylib", "no-extension", ".hidden"] {
            let url = directory.appendingPathComponent(name)
            for (bytes, binary) in inputs {
                try bytes.write(to: url)
                let result = try XCTUnwrap(FilePreviewReader.read(.init(path: url.path)))
                guard case .ready(let page) = result.preview.state else { return XCTFail("Missing preview for \(name)") }
                XCTAssertEqual(page.binary, binary, name)
                if !binary { XCTAssertEqual(page.text, log) }
            }
        }
    }

    func testLogsWithTerminalControlsOrIsolatedNullsStayReadable() throws {
        for marker in ["\u{7}", "\u{8}", "\u{1b}[32m", "\u{1e}", "\0"] {
            let log = "2026-12-30 10:15:40 INFO run started\n\(marker)Second record\nEnd\n"
            let page = try preview(Data(log.utf8))
            XCTAssertFalse(page.binary, "Marker \(marker.debugDescription)")
            XCTAssertTrue(page.text.contains("Second record"))
            XCTAssertEqual(page.lineStarts.count, 4)
        }
    }

    func testUTF8WithAnInvalidByteAndTruncatedLastLine() throws {
        var input = Data("Info — café\n".utf8)
        input.append(0xff)
        input.append(contentsOf: "Done ✓\nmessage ".utf8)
        input.append(contentsOf: [0xf0, 0x9f, 0x94])
        let page = try preview(input)
        XCTAssertFalse(page.binary)
        XCTAssertTrue(page.text.hasPrefix("Info — café\n"))
        XCTAssertTrue(page.text.contains("Done ✓\nmessage "))
        XCTAssertEqual(page.lineStarts.count, 3)
    }

    func testSingleUnusualByteFarIntoAnOtherwiseReadableLog() throws {
        let first = Data(String(repeating: "INFO Service ready\n", count: 10_000).utf8)
        let page = try preview(first + Data([0x80]) + Data("Last line\n".utf8))
        XCTAssertFalse(page.binary)
        XCTAssertTrue(page.text.hasSuffix("Last line\n"))
        XCTAssertEqual(page.lineStarts.count, 10_002)
    }

    func testWesternTextWithoutUTF8Marker() throws {
        let input = Data([0x93, 0x43, 0x61, 0x66, 0xe9, 0x94]) + Data(" ready\r\n".utf8)
        let page = try preview(input)
        XCTAssertFalse(page.binary)
        XCTAssertEqual(page.text, "“Café” ready\r\n")
        XCTAssertEqual(page.lineStarts, [0, 14])
    }

    func testUnicodeWithoutByteOrderMark() throws {
        let log = "10:00 INFO — Háblame 😃\r\n12:00 EXIT\n"
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian] {
            let data = try XCTUnwrap(log.data(using: encoding))
            let page = try preview(data)
            XCTAssertFalse(page.binary, "\(encoding)")
            XCTAssertEqual(page.text, log, "\(encoding)")
            XCTAssertEqual(page.lineStarts.count, 3)
        }
    }

    func testWideLogsWithPartialLastCharacterAndPageSplits() throws {
        let line = "10:00 INFO Ready "
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian] {
            let bytes = try XCTUnwrap((line + "😀").data(using: encoding))
            let size = Int64(bytes.count)
            for missing in 1...3 {
                let part = bytes.dropLast(missing)
                let incomplete = try preview(part)
                XCTAssertFalse(incomplete.binary, "\(encoding), missing \(missing)")
                XCTAssertEqual(incomplete.text, line + "\u{fffd}")
                XCTAssertEqual(incomplete.bytes.upperBound, Int64(part.count))

                let a = try PreviewDecoder.decode(part, from: .init(), size: size)
                let position = try XCTUnwrap(a.next)
                XCTAssertEqual(position.offset, size - 4)
                let b = try PreviewDecoder.decode(bytes.suffix(4), from: position, size: size)
                XCTAssertEqual(a.page.text + b.page.text, line + "😀")
                XCTAssertNil(b.next)
            }
        }
    }

    func testBinaryContentAndValidUnicode() throws {
        let examples: [Data] = [
            Data("SQLite format 3\0".utf8) + Data(repeating: 65, count: 200),
            Data("bplist00".utf8) + Data(repeating: 65, count: 100),
            Data([0xcf, 0xfa, 0xed, 0xfe]) + Data(repeating: 65, count: 120),
            Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
            Data(UInt8.min...UInt8.max), Data(repeating: 0xff, count: 32), Data(repeating: 0, count: 200),
            Data([0, 1, 0, 2, 0, 3, 0, 4]), Data([1, 2, 3, 4, 5, 6])
        ]
        for data in examples {
            XCTAssertTrue(try preview(data).binary, "Expected hex for \(data.prefix(8).map { $0 })")
        }
        let text = "日本語ログ\nДанные\n✓🖥️"
        XCTAssertEqual(try preview(Data(text.utf8)).text, text)
    }

    func testRepairedUTF8PreservesSourcePageOffsets() throws {
        let line = Data("Café 😃 ".utf8) + Data([0xff]) + Data(" trace\n".utf8)
        let remainder = Data("next line ✓\n".utf8)
        let input = line + remainder
        let size = Int64(input.count)
        let first = try PreviewDecoder.decode(input.prefix(line.count + 3), from: PagePosition(), size: size)
        XCTAssertFalse(first.page.binary)
        let next = try XCTUnwrap(first.next)
        XCTAssertEqual(next.line, 2)
        XCTAssertEqual(next.offset, Int64(line.count))
        let last = try PreviewDecoder.decode(input.dropFirst(Int(next.offset)), from: next, size: size)
        XCTAssertEqual(last.page.text, "next line ✓\n")
        XCTAssertEqual(last.page.bytes.upperBound, size)
        XCTAssertNil(last.next)
    }

    func testViewOverridesCanAlwaysShowRawBytesOrText() throws {
        for data in [Data(), Data("INFO example\n".utf8), Data([0, 0, 0xff, 0x80, 0x42, 0x43])] {
            let size = Int64(data.count)
            let asHex = try PreviewDecoder.decode(data, from: .init(), size: size, mode: .hex)
            let asText = try PreviewDecoder.decode(data, from: .init(), size: size, mode: .text)
            XCTAssertTrue(asHex.page.binary)
            XCTAssertFalse(asText.page.binary)
            XCTAssertEqual(asText.page.lineStarts.first, 0)
            XCTAssertEqual(asHex.page.lineStarts.first, 0)
            XCTAssertEqual(asText.page.bytes, asHex.page.bytes)
        }
    }
}
