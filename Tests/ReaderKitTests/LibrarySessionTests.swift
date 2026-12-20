import AppKit
import XCTest
@testable import ReaderKit

final class LibrarySessionTests: XCTestCase {
    func testSingleInspectorToggleRestoresEveryPanelEvenAfterReload() {
        var state = InspectorSelection(layout: [:])
        XCTAssertFalse(state.isOpen)
        state.toggle()
        XCTAssertTrue(state.isOpen)
        XCTAssertEqual(state.panel, .notes)
        for panel in InspectorPanel.allCases {
            state.show(panel)
            XCTAssertTrue(state.isOpen)
            state.toggle()
            XCTAssertFalse(state.isOpen)
            XCTAssertEqual(state.panel, panel)
            let saved = state.saving(in: [:])
            XCTAssertNil(saved["documentPanel"])
            state = InspectorSelection(layout: saved)
            XCTAssertFalse(state.isOpen)
            state.toggle()
            XCTAssertTrue(state.isOpen)
            XCTAssertEqual(state.panel, panel)
        }
    }

    func testInspectorRestoresTheActualPanelAndKeepsLegacyWidths() {
        let legacy: Fields = ["assistantOpen": .bool(true), "assistantHalfWidth": .bool(true),
                              "navigationOpen": .bool(false), "assistantWidth": .number(26)]
        var state = InspectorSelection(layout: legacy)
        XCTAssertEqual(state.panel, .notes)
        state.show(.overview)
        state.show(.assistant)
        let saved = state.saving(in: legacy)
        for (key, value) in legacy { XCTAssertEqual(saved[key], value) }
        XCTAssertEqual(InspectorSelection(layout: saved), state)
        var restored = InspectorSelection(layout: ["documentPanel": .string("overview")])
        XCTAssertFalse(restored.isOpen)
        restored.toggle()
        XCTAssertEqual(restored.panel, .overview)
        restored.show(.notes)
        let previous = restored.saving(in: ["documentPanel": .string("overview")])
        XCTAssertEqual(InspectorSelection(layout: previous).panel, .notes)
    }

    @MainActor
    func testTabRestorationAndNoteFlushPreserveOpaquePreferences() async throws {
        guard let resources = ProcessInfo.processInfo.environment["UEOREAD_TEST_RESOURCES"],
              FileManager.default.fileExists(atPath: resources + "/web/content.html") else {
            throw XCTSkip("Packaged document resources required.")
        }
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = LibraryPaths(profile: root, resources: URL(fileURLWithPath: resources))
        let service = ReaderService()
        let api = try await service.start(paths: paths, library: paths.library(), session: UUID().uuidString,
                                          connector: false, network: NetworkPreferences(mode: "direct").environment())
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryModel(paths: paths, library: try paths.library(), api: api)
        do {
            let file = paths.web.appendingPathComponent("samples/the-art-of-reading.epub")
            guard case let .added(doc) = try await api.importFile(file, section: .books) else {
                throw ReaderFailure("Missing sample")
            }
            let settings: Fields = [
                "documentTabs": .bool(true), "custom": .object(["keep": .bool(true)]),
                "readingSession": .object([
                    "documentIds": .strings(["removed", doc.id, doc.id]), "activeId": .null
                ])
            ]
            try await api.send("/api/settings", settings, method: "PUT")
            try await model.load()
            XCTAssertEqual(model.tabs.count, 1)
            XCTAssertNil(model.current)
            let tab = try XCTUnwrap(model.tabs.first)
            XCTAssertNil(tab.surface)
            tab.inspector.show(.overview)
            tab.inspector.toggle()
            XCTAssertFalse(tab.inspector.isOpen)
            tab.ask(["text": .string("保留的选区")])
            XCTAssertTrue(tab.inspector.isOpen)
            XCTAssertEqual(tab.inspector.panel, .assistant)
            tab.prompt = "未发送的草稿"
            tab.inspector.toggle()
            tab.inspector.toggle()
            XCTAssertEqual(tab.inspector.panel, .assistant)
            XCTAssertEqual(tab.quote?.text("text"), "保留的选区")
            XCTAssertEqual(tab.prompt, "未发送的草稿")
            tab.inspector.toggle()
            model.switchTo(tab)
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(10))
            while !tab.noteLoaded && clock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertTrue(tab.noteLoaded)
            tab.setNote("旧")
            tab.setNote("新的笔记 😀")
            tab.chooseMode(.parallel)
            model.updateSettings(ReaderAppearance.sepia.settings)
            model.updateSettings(ReaderAppearance.light.settings)
            model.showLibrary()
            try await model.saves.flush()
            XCTAssertNil(tab.surface)
            let note = try await api.get("/api/documents/\(doc.id)/note", as: Fields.self)
            XCTAssertEqual(note.text("body"), "新的笔记 😀")
            let updated = try await api.get("/api/settings", as: Fields.self)
            XCTAssertTrue(updated.fields("custom").flag("keep"))
            XCTAssertEqual(InspectorSelection(layout: updated.fields("readerLayout")), tab.inspector)
            XCTAssertEqual(updated.text("appearance"), "light")
            XCTAssertEqual(updated.text("mode"), "light")
            XCTAssertEqual(updated.fields("documentReadingModes").text(doc.id), "parallel")
            XCTAssertEqual(updated.fields("readingSession").strings("documentIds"), [doc.id])
            XCTAssertEqual(updated.fields("readingSession")["activeId"], .null)
            let paper = paths.web.appendingPathComponent("samples/reading-notes.pdf")
            guard case let .added(pdf) = try await api.importFile(paper, section: .books) else {
                throw ReaderFailure("Missing PDF sample")
            }
            let marking = ReadingTab(pdf, model: model)
            for n in 1...3 {
                let rect: Fields = ["x": .number(0.2), "y": .number(Double(n) / 5),
                                    "width": .number(0.4), "height": .number(0.04)]
                marking.selection = [
                    "text": .string("Selection \(n)"),
                    "location": .object(["type": .string("pdf"), "page": .number(1),
                                         "rects": .array([.object(rect)])])
                ]
                marking.annotate("highlight")
            }
            marking.undo()
            let until = clock.now.advanced(by: .seconds(5))
            while marking.writingMark && clock.now < until { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertFalse(marking.writingMark)
            XCTAssertEqual(Set(marking.annotations.map { $0.text("quote") }.filter { $0.hasPrefix("Selection") }),
                           ["Selection 1", "Selection 2"])
            model.stop()
            try await service.stop()
        } catch {
            model.stop()
            try? await service.stop()
            throw error
        }
    }
}
