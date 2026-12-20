import AppKit
import SQLite3
import SwiftUI
import WebKit
import XCTest
@testable import ReaderKit

final class NativeLibraryTests: XCTestCase {
    @MainActor
    func testLongLibraryUsesNativeRowsAndNoDocumentEngine() async throws {
        guard let resources = ProcessInfo.processInfo.environment["UEOREAD_TEST_RESOURCES"] else {
            throw XCTSkip("Pass a local packaged runtime for the native window test.")
        }
        _ = NSApplication.shared
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = LibraryPaths(profile: temp, resources: URL(fileURLWithPath: resources))
        let library = try paths.library(), service = ReaderService()
        defer { try? FileManager.default.removeItem(at: temp) }

        func start() async throws -> LocalAPI {
            try await service.start(paths: paths, library: library, session: UUID().uuidString,
                                    connector: false, network: NetworkPreferences(mode: "direct").environment())
        }
        _ = try await start()
        try await service.stop()
        try seed(library.appendingPathComponent("neoread.sqlite"))
        let client = try await start()
        let model = LibraryModel(paths: paths, library: library, api: client)
        do {
            let clock = ContinuousClock()
            let started = clock.now
            try await model.load()
            XCTAssertEqual(model.index.counts[.papers], 1000)
            XCTAssertEqual(model.index.folders["Research"], 1000)
            XCTAssertEqual(model.visible.count, 1000)
            XCTAssertTrue(model.tabs.isEmpty)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1250, height: 840),
                                  styleMask: [.titled, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            defer { window.close() }
            let host = NSHostingView(rootView: WorkspaceView(model: model))
            window.contentView = host
            window.orderBack(nil)
            host.layoutSubtreeIfNeeded()
            let timeout = clock.now.advanced(by: .seconds(4))
            while !descendants(host, NSTableView.self).contains(where: { $0.numberOfRows == 1000 }) && clock.now < timeout {
                try await Task.sleep(for: .milliseconds(15))
                host.layoutSubtreeIfNeeded()
            }
            let table = try XCTUnwrap(descendants(host, NSTableView.self).first(where: { $0.numberOfRows == 1000 }))
            let elapsed = started.duration(to: clock.now)
            let active = descendants(table, NSTableRowView.self).count
            print("Native library 1,000 papers: \(elapsed), \(active) attached rows")
            XCTAssertGreaterThan(active, 0)
            XCTAssertLessThan(active, 100)
            XCTAssertTrue(descendants(host, WKWebView.self).isEmpty)
            try await Task.sleep(for: .milliseconds(250))
            let files = try FileManager.default.contentsOfDirectory(at: paths.logs, includingPropertiesForKeys: nil)
            let lines = try files.filter { $0.lastPathComponent.hasPrefix("server-") }.flatMap {
                try String(contentsOf: $0, encoding: .utf8).split(separator: "\n")
            }
            let reads = lines.compactMap { try? JSONDecoder().decode(Fields.self, from: Data($0.utf8)) }
                .filter { $0.text("event") == "http.finish" }
            for route in ["GET /api/documents", "GET /api/processing"] {
                XCTAssertEqual(reads.filter { $0.text("route") == route }.count, 1, route)
            }
            model.query = "paper 0937"
            XCTAssertEqual(model.visible.count, 1)
            XCTAssertEqual(model.visible.first?.highlights, 2)
            XCTAssertEqual(model.visible.first?.notes, 1)
            model.query = ""
            model.filter = .tag("Analysis")
            XCTAssertEqual(model.visible.count, 1000)
            // Opening the inspector changes the available width independently
            // of the window. Keep the selected record and native row reuse.
            let item = try XCTUnwrap(model.visible.first)
            model.selected = [item.id]
            model.showInspector = true
            window.setContentSize(NSSize(width: 1000, height: 660))
            let compactDeadline = clock.now.advanced(by: .seconds(3))
            while clock.now < compactDeadline {
                try await Task.sleep(for: .milliseconds(25))
                host.layoutSubtreeIfNeeded()
                if descendants(host, NSTableView.self).contains(where: { $0.numberOfRows == 1000 && $0.numberOfColumns == 3 }) { break }
            }
            let compact = try XCTUnwrap(descendants(host, NSTableView.self).first(where: { $0.numberOfRows == 1000 }))
            XCTAssertEqual(compact.numberOfColumns, 3)
            XCTAssertEqual(model.selectedDocument?.id, item.id)
            XCTAssertLessThan(descendants(compact, NSTableRowView.self).count, 100)
            let viewport = try XCTUnwrap(compact.enclosingScrollView?.contentView)
            XCTAssertLessThanOrEqual(compact.rect(ofColumn: 2).maxX, viewport.bounds.width + 1)
            model.stop()
            try await service.stop()
        } catch {
            model.stop()
            try? await service.stop()
            throw error
        }
    }

    @MainActor
    private func descendants<T: NSView>(_ root: NSView, _ type: T.Type) -> [T] {
        root.subviews.flatMap { view in
            (view as? T).map { [$0] } ?? descendants(view, type)
        }
    }

    // This test owns its temporary library. Seed it while the service is stopped.
    private func seed(_ file: URL) throws {
        let path = file.resolvingSymlinksInPath()
        guard path.path.hasPrefix(FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/") else {
            throw ReaderFailure("Expected a private test directory.")
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw ReaderFailure("Cannot open temporary library.")
        }
        defer { sqlite3_close(db) }
        let statement = """
        PRAGMA foreign_keys=ON;
        BEGIN;
        DELETE FROM documents;
        WITH RECURSIVE seq(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM seq WHERE i < 1000)
        INSERT INTO documents (id,type,title,author,size,created_at,last_opened_at,library,metadata,tags,folders)
        SELECT printf('%032x',i),'pdf',printf('Paper %04d',i),'Z. Chen, D. Lee',1024,'2026-01-01','2026-01-01','papers',
          json_object('venue','VLDB','date','2026','abstract',hex(zeroblob(192))),
          '["Concurrency","Analysis"]','["Research"]' FROM seq;
        INSERT INTO document_processing SELECT id,'ready','complete',json_object('documentId',id,'phase','ready','status','complete') FROM documents;
        WITH marks(kind) AS (VALUES('note'),('highlight'),('question'),('underline'))
        INSERT INTO annotations SELECT d.id || m.kind,d.id,json_object('id',d.id || m.kind,'documentId',d.id,'kind',m.kind) FROM documents d CROSS JOIN marks m;
        INSERT OR REPLACE INTO settings VALUES('preferences:library','{"mode":"papers","papers":{"layout":"table"}}');
        COMMIT;
        """
        guard sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK else {
            throw ReaderFailure(String(cString: sqlite3_errmsg(db)))
        }
    }
}
