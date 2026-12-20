import AppKit
import PDFKit
import XCTest
@testable import UeoReadPDF

final class PDFTests: XCTestCase {
    func testHistoryAndBookmarksAreLocalAndClamped() throws {
        let domain = UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { store.removePersistentDomain(forName: domain) }
        var history = ReadingHistory(defaults: store)
        let a = URL(fileURLWithPath: "/tmp/folder1/paper.pdf")
        let b = URL(fileURLWithPath: "/tmp/folder2/paper.pdf")
        var first = history.open(a, count: 7)
        first.page = 6
        first.toggleBookmark()
        history.save(first)
        XCTAssertEqual(history.open(b, count: 9).page, 0)
        var restored = ReadingHistory(defaults: store)
        XCTAssertEqual(restored.open(a, count: 7).bookmarks, [6])
        XCTAssertEqual(restored.records.first?.fraction, 1)
        XCTAssertEqual(restored.open(a, count: 2).page, 1)
        XCTAssertEqual(restored.records.first?.bookmarks, [])
        restored.forget(a)
        XCTAssertEqual(restored.records.map(\.url), [b])
        restored.forget()
        XCTAssertTrue(ReadingHistory(defaults: store).records.isEmpty)
    }

    // Explicit destinations keep this sample independent of PDFKit's outline writer.
    static func fixture() -> Data {
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R /Outlines 3 0 R >>",
            "<< /Type /Pages /Count 4 /Kids [6 0 R 8 0 R 10 0 R 12 0 R] >>",
            "<< /Type /Outlines /First 4 0 R /Last 4 0 R /Count 1 >>",
            "<< /Title (Start here) /Parent 3 0 R /Dest [8 0 R /Fit] >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
        ]
        for line in ["First chapter", "A searchable phrase", "Another SEARCHABLE phrase", "Final chapter"] {
            let stream = "BT /F1 18 Tf 48 610 Td (\(line)) Tj ET"
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 480 720] /Resources << /Font << /F1 5 0 R >> >> /Contents \(objects.count + 2) 0 R >>")
            objects.append("<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream")
        }
        var pdf = "%PDF-1.4\n"
        var xref = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for (offset, value) in objects.enumerated() {
            xref += String(format: "%010d 00000 n \n", pdf.utf8.count)
            pdf += "\(offset + 1) 0 obj\n\(value)\nendobj\n"
        }
        pdf += xref + "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(pdf.utf8.count)\n%%EOF\n"
        return Data(pdf.utf8)
    }

    @MainActor
    func testOpenSearchOutlineAndResume() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".pdf")
        defer {
            store.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file)
        }
        let data = Self.fixture()
        try data.write(to: file, options: .atomic)
        let reader = PDFReader(history: ReadingHistory(defaults: store))
        reader.view.frame = NSRect(x: 0, y: 0, width: 500, height: 600)
        reader.open(file)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(reader.current?.count, 4)
        let target = try XCTUnwrap(reader.chapters.first)
        XCTAssertEqual(target.label, "Start here")
        XCTAssertEqual(target.page, 1)
        reader.go(target)
        XCTAssertEqual(reader.current?.page, 1)
        reader.showSearch()
        reader.query = "chapter"
        reader.search()
        reader.query = "Searchable"
        reader.search()
        for _ in 0..<100 where reader.finding { try await Task.sleep(for: .milliseconds(40)) }
        XCTAssertFalse(reader.finding)
        XCTAssertEqual(reader.matches.map(\.page), [1, 2])
        XCTAssertEqual(reader.selected, 0)
        reader.step(-1)
        XCTAssertEqual(reader.selected, 1)
        reader.step(1)
        XCTAssertEqual(reader.selected, 0)
        reader.stopSearch()
        XCTAssertTrue(reader.matches.isEmpty)
        reader.go(2)
        reader.bookmark()
        reader.open(file.deletingLastPathComponent().appendingPathComponent("missing-"+suite+".pdf"))
        XCTAssertNotNil(reader.alert)
        XCTAssertEqual(reader.current?.page, 2)
        reader.close()
        reader.open(file)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(reader.current?.page, 2)
        XCTAssertEqual(reader.current?.bookmarks, [2])
        reader.close()
        XCTAssertEqual(try Data(contentsOf: file), data)
    }
}
