import XCTest
@testable import ReaderKit

final class ServiceTests: XCTestCase {
    func testProxyEnvironment() throws {
        let manual = NetworkPreferences(mode: "manual", host: "[::1]", port: 8081)
        let env = try manual.environment()
        XCTAssertEqual(env["HTTPS_PROXY"], "http://[::1]:8081")
        XCTAssertEqual(env["https_proxy"], env["HTTPS_PROXY"])
        XCTAssertEqual(env["NO_PROXY"], "localhost,127.0.0.1,::1")
        XCTAssertNil(try NetworkPreferences(mode: "direct").environment()["HTTP_PROXY"])
        let inherited = try NetworkPreferences().environment(system: [
            "HTTPEnable": 1, "HTTPProxy": "localhost", "HTTPPort": 8080, "ExceptionsList": ["*.test", "a*"]
        ])
        XCTAssertEqual(inherited["http_proxy"], "http://localhost:8080")
        XCTAssertEqual(inherited["no_proxy"], "localhost,127.0.0.1,::1,.test")
        XCTAssertThrowsError(try NetworkPreferences(mode: "manual", host: "http://private", port: 80).validated())
        XCTAssertThrowsError(try NetworkPreferences(mode: "manual", host: "127.0.0.1", port: 0).validated())
        XCTAssertThrowsError(try NetworkPreferences().environment(system: ["ProxyAutoConfigEnable": 1]))
    }

    @MainActor
    func testPrivateServiceStartupAndShutdown() async throws {
        guard let resources = ProcessInfo.processInfo.environment["UEOREAD_TEST_RESOURCES"] else {
            throw XCTSkip("Build the local service and pass UEOREAD_TEST_RESOURCES for this integration test.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = LibraryPaths(profile: root, resources: URL(fileURLWithPath: resources))
        let service = ReaderService()
        let env = ReaderService.environment(paths: paths)
        XCTAssertNil(env["NEOREAD_TOKEN"])
        XCTAssertNil(env["NODE_OPTIONS"])
        XCTAssertNil(env["OPENAI_API_KEY"])
        let library = try paths.library()
        let api = try await service.start(paths: paths, library: library, session: UUID().uuidString,
                                          connector: false, network: NetworkPreferences(mode: "direct").environment())
        do {
            let status = try await api.get("/api/health", as: [String: String].self)
            XCTAssertEqual(status["status"], "ok")
            let discovery = library.appendingPathComponent("server.json")
            XCTAssertTrue(FileManager.default.fileExists(atPath: discovery.path))
            let (_, response) = try await URLSession.shared.data(from: api.endpoint.url.appendingPathComponent("api/documents"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 401)
            let data = try await api.data("/api/documents")
            XCTAssertNotNil(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            let baseline = try await api.documents()
            var topics = [String]()
            try await api.events("/api/changes") { _, data in
                topics = try JSONDecoder().decode([String].self, from: data)
                return false
            }
            XCTAssertTrue(topics.contains("library"))
            for name in ["reading-notes.pdf", "the-art-of-reading.epub"] {
                let sample = paths.web.appendingPathComponent("samples/" + name)
                guard case let .added(first) = try await api.importFile(sample, section: .books),
                      case let .added(second) = try await api.importFile(sample, section: .books) else {
                    throw ReaderFailure("Unexpected long document")
                }
                XCTAssertEqual(first.id, second.id)
                if first.type == "pdf" {
                    let attachment = try await api.attach(sample, document: first.id)
                    let again = try await api.attach(sample, document: first.id)
                    XCTAssertEqual(attachment.text("id"), again.text("id"))
                    let destination = root.appendingPathComponent("导出样例.pdf")
                    try Data("old".utf8).write(to: destination)
                    try await api.download("/api/documents/\(first.id)/attachments/\(attachment.text("id"))/file", to: destination)
                    XCTAssertEqual(try Data(contentsOf: destination), try Data(contentsOf: sample))
                    let location: Fields = ["type": .string("pdf"), "page": .number(2)]
                    _ = try await api.patch(first.id, ["progress": .object(location), "percentage": .number(0.75)])
                    let bookmark: Fields = ["kind": .string("bookmark"), "location": .object(location),
                                            "quote": .string(""), "note": .string("第二页"), "color": .string("#facc15")]
                    try await api.send("/api/documents/\(first.id)/annotations", bookmark)
                    let annotations = try await api.get("/api/documents/\(first.id)/annotations", as: [Fields].self)
                    XCTAssertTrue(annotations.contains { $0.text("note") == "第二页" })
                    let undone = try await api.data("/api/documents/\(first.id)/annotations/undo", method: "POST")
                    XCTAssertTrue(try JSONDecoder().decode(Fields.self, from: undone).flag("undone"))
                    try await api.send("/api/documents/\(first.id)/annotations", bookmark)
                    let saved = try await api.documents()
                    XCTAssertEqual(saved.byID[first.id]?.raw.fields("progress")["page"], .number(2))
                }
            }
            let imported = try await api.documents()
            XCTAssertLessThanOrEqual(imported.all.count, baseline.all.count + 2)
            try await service.stop()
            XCTAssertFalse(service.didStart)
            XCTAssertFalse(FileManager.default.fileExists(atPath: discovery.path))
            let reopened = try await service.start(paths: paths, library: library, session: UUID().uuidString,
                                                   connector: false, network: NetworkPreferences(mode: "direct").environment())
            let restored = try await reopened.documents()
            XCTAssertEqual(Set(restored.byID.keys), Set(imported.byID.keys))
            XCTAssertTrue(restored.all.contains { $0.type == "pdf" && $0.raw.fields("progress").int("page") == 2 })
            let restoredPDF = try XCTUnwrap(restored.all.first { $0.type == "pdf" && $0.raw.fields("progress").int("page") == 2 })
            let bookmarks = try await reopened.get("/api/documents/\(restoredPDF.id)/annotations", as: [Fields].self)
            XCTAssertTrue(bookmarks.contains { $0.text("note") == "第二页" })
            try await service.stop()
            try FileManager.default.removeItem(at: root)
        } catch {
            try? await service.stop()
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }
}
