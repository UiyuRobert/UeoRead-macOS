import AppKit
import PDFKit
import WebKit
import XCTest
@testable import ReaderKit

final class DocumentSurfaceTests: XCTestCase {
    @MainActor
    func testReadingEnginesInWebKit() async throws {
        guard let resources = ProcessInfo.processInfo.environment["UEOREAD_TEST_RESOURCES"],
              FileManager.default.fileExists(atPath: resources + "/web/content.html") else {
            throw XCTSkip("A packaged document renderer is needed for the WebKit integration test.")
        }
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = LibraryPaths(profile: root, resources: URL(fileURLWithPath: resources))
        let service = ReaderService()
        let api = try await service.start(paths: paths, library: paths.library(), session: UUID().uuidString,
                                          connector: false, network: NetworkPreferences(mode: "direct").environment())
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            for name in ["reading-notes.pdf", "the-art-of-reading.epub"] {
                let file = paths.web.appendingPathComponent("samples/" + name)
                guard case let .added(document) = try await api.importFile(file, section: .books) else {
                    throw ReaderFailure("Unexpected import result")
                }
                try await checkContent(api, document)
            }
            try await service.stop()
        } catch {
            try? await service.stop()
            throw error
        }
    }

    @MainActor
    private func checkContent(_ api: LocalAPI, _ document: Publication) async throws {
        let surface = DocumentSurface(api: api, document: document, mode: "source", theme: [:],
                                      annotations: [], processing: [:])
        let window = NSWindow(contentRect: surface.webView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // A transparent test window is never foregrounded by the window server.
        surface.webView.configuration.preferences.inactiveSchedulingPolicy = .none
        window.alphaValue = 0
        window.contentView = surface.webView
        window.orderBack(nil)
        defer { surface.close(); window.close() }
        var rendered: Fields?
        var failure: String?
        surface.onEvent = { name, data in
            if name == "ready" { rendered = data.fields }
            if name == "error" { failure = data.text }
        }
        surface.start()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(15))
        while rendered == nil, failure == nil, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let info = try XCTUnwrap(rendered, failure ?? "No document ready event for \(document.type)")
        print(document.type, "engine ready")
        XCTAssertEqual(info.fields("location").text("type"), document.type)
        let context = try await surface.call("context")
        print(document.type, "context ready")
        let word = try XCTUnwrap(context.text?.split(whereSeparator: \.isWhitespace).first(where: { $0.count >= 4 }))
        let found = try await surface.call("search", ["query": .string(String(word))])
        print(document.type, "search ready")
        XCTAssertFalse(found.values.isEmpty, "Expected the sample's own text to be searchable")
        if document.type == "pdf" {
            XCTAssertEqual(info.int("pageCount"), 2)
            let target: Fields = ["page": .number(2), "type": .string("pdf")]
            _ = try await surface.call("go", ["location": .object(target)])
            let position = try await surface.call("position")
            XCTAssertEqual(position.fields?.int("page"), 2)
            let rect: Fields = ["x": .number(0.1), "y": .number(0.2), "width": .number(0.4), "height": .number(0.05)]
            let mark: Fields = [
                "kind": .string("highlight"), "quote": .string("test"), "note": .string("原生导出"),
                "color": .string("#facc15"), "location": .object([
                    "type": .string("pdf"), "page": .number(2), "rects": .array([.object(rect)])
                ])
            ]
            try await api.send("/api/documents/\(document.id)/annotations", mark)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
            defer { try? FileManager.default.removeItem(at: file) }
            try await surface.exportAnnotated(to: file)
            let reopened = try XCTUnwrap(PDFDocument(url: file))
            XCTAssertEqual(reopened.pageCount, 2)
            XCTAssertTrue(reopened.page(at: 1)?.annotations.contains { $0.type == "Highlight" } == true)
        } else {
            let location = try XCTUnwrap(found.values.first?.fields?.fields("location"))
            XCTAssertEqual(location.text("type"), "epub")
            XCTAssertFalse(location.text("href").isEmpty)
            _ = try await surface.call("go", ["location": .object(location)])
            let position = try await surface.call("position")
            XCTAssertEqual(position.fields?.text("href"), location.text("href"))
        }
    }
}
