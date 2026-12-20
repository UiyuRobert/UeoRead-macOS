import Foundation
import PDFKit
import XCTest
@testable import UeoReadPDF

final class ConnectorTests: XCTestCase {
    private let origin = "chrome-extension://acakmaiiopmmdbmoojnipcpnapdfkiii"
    private let boundary = "----WebKitFormBoundary0thedemo"
    private var type: String { "multipart/form-data; boundary=" + boundary }
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    private func form(pdf: Data = PDFTests.fixture(), tags: String = #"["数学","Read"]"#,
                      extra: [(String, String)] = []) -> Data {
        var bytes = Data()
        func add(_ string: String) { bytes.append(Data(string.utf8)) }
        func part(_ name: String, _ text: String) {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(text)\r\n")
        }
        part("library", "papers")
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"pdf\"; filename=\"paper.pdf\"\r\nContent-Type: application/pdf\r\n\r\n")
        bytes.append(pdf)
        add("\r\n")
        part("metadata", #"{"title":"../A: Real Paper","creators":[{"name":"Example"}],"doi":"10.1000/example"}"#)
        part("sourceUrl", "https://example.test/article?signature=secret#download")
        part("snapshot", "<main><p>Example &amp; result</p><img src=\"https://example.test/a\"><script>bad()</script></main>")
        part("tags", tags)
        part("folders", #"["Reading/2026"]"#)
        for (key, value) in extra { part(key, value) }
        add("--\(boundary)--\r\n")
        return bytes
    }

    func testRejectMalformedOrUntrustedRequests() throws {
        let token = UUID().uuidString
        func request(_ url: String, _ host: String, _ extra: String) throws -> ConnectorRequest {
            let data = Data("\(url) HTTP/1.1\r\nHost: \(host)\r\n\(extra)".utf8)
            return try ConnectorRequest(head: data, port: 17841, secret: token)
        }
        let host = "127.0.0.1:17841"
        let good = "Origin: " + origin
        XCTAssertThrowsError(try request("POST /v1/session", "example.test:17841", good))
        XCTAssertThrowsError(try request("POST /v1/session", host, "Content-Length: 0"))
        XCTAssertThrowsError(try request("POST /v1/session", host, "Origin: https://example.test"))
        XCTAssertThrowsError(try request("POST /v1/session", host, good + "\r\nContent-Length: 0\r\nContent-Length: 1"))
        XCTAssertThrowsError(try request("POST /v1/import", host, good + "\r\nTransfer-Encoding: chunked"))
        XCTAssertThrowsError(try request("POST /v1/import", host, good + "\r\nContent-Length: 9999999999"))
        XCTAssertThrowsError(try request("GET /v1/labels", host, good))
        XCTAssertNoThrow(try request("GET /v1/labels", host, "Authorization: Bearer " + token))
        XCTAssertThrowsError(try request("GET /v1/labels", host, "Origin: null\r\nAuthorization: Bearer " + token))
        XCTAssertThrowsError(try ConnectorForm(type: type, body: form().dropLast(8)))
        XCTAssertThrowsError(try ConnectorForm(type: type, body: form(extra: [("tags", "[]")])))
        XCTAssertThrowsError(try ConnectorForm(type: type, body: form(tags: "broken")))
        XCTAssertThrowsError(try ConnectorForm(type: type, body: form(pdf: Data("<html>nothing</html>".utf8))))
        let storage = ConnectorStore(root: root)
        try storage.load()
        let fake = try ConnectorForm(type: type, body: form(pdf: Data("%PDF-1.4\nbad".utf8)))
        XCTAssertThrowsError(try storage.save(fake))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testStoredPaperDeduplicatesMergesLabelsAndSurvivesRestart() throws {
        let storage = ConnectorStore(root: root)
        try storage.load()
        let first = try storage.save(ConnectorForm(type: type, body: form()))
        XCTAssertFalse(first.duplicate)
        let paper = first.paper
        XCTAssertEqual(paper.pages, 4)
        XCTAssertEqual(paper.authors, ["Example"])
        XCTAssertEqual(paper.source, "https://example.test/article")
        XCTAssertFalse(paper.fileName.contains("/"))
        XCTAssertEqual(try Data(contentsOf: storage.file(paper)), PDFTests.fixture())
        XCTAssertEqual(try String(contentsOf: storage.snapshot(paper), encoding: .utf8), "Example & result")
        let second = try storage.save(ConnectorForm(type: type, body: form(tags: #"["read","PDF"]"#)))
        XCTAssertTrue(second.duplicate)
        let next = ConnectorStore(root: root)
        try next.load()
        XCTAssertEqual(next.papers.count, 1)
        XCTAssertEqual(next.papers[0].tags, ["数学", "Read", "PDF"])
        XCTAssertEqual(next.labels()["folders"], ["Reading/2026"])
        XCTAssertEqual(next.papers[0].id, paper.id)
    }

    func testLongDocumentRequiresExplicitConfirmation() throws {
        let document = PDFDocument()
        for page in 0...150 {
            let blank = PDFPage()
            blank.setBounds(CGRect(x: 0, y: 0, width: 640, height: 800), for: .mediaBox)
            document.insert(blank, at: page)
        }
        let file = try XCTUnwrap(document.dataRepresentation())
        let storage = ConnectorStore(root: root)
        try storage.load()
        let pending = try ConnectorForm(type: type, body: form(pdf: file))
        XCTAssertThrowsError(try storage.save(pending)) { error in
            let result = ConnectorReply(error: error)
            XCTAssertEqual(result.status, 409)
            XCTAssertEqual(result.json["code"] as? String, "large-paper")
            XCTAssertEqual(result.json["pages"] as? Int, 151)
        }
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).isEmpty)
        let accepted = try ConnectorForm(type: type, body: form(pdf: file, extra: [("allowLarge", "1")]))
        XCTAssertEqual(try storage.save(accepted).paper.pages, 151)
    }

    func testLargeSnapshotAndRecoveryAfterFileMove() throws {
        let storage = ConnectorStore(root: root)
        try storage.load()
        let data = PDFTests.fixture()
        var body = form(pdf: data)
        body.replaceSubrange(try XCTUnwrap(body.range(of: Data("Example &amp; result".utf8))),
                             with: Data(String(repeating: "Read ", count: 40000).utf8))
        let item = try storage.save(ConnectorForm(type: type, body: body)).paper
        XCTAssertFalse(item.matches("math"))
        XCTAssertTrue(item.matches("数学"))
        XCTAssertTrue(item.matches("example"))
        let moved = root.appendingPathComponent("moved.pdf")
        try fm.moveItem(at: storage.file(item), to: moved)
        let reopened = ConnectorStore(root: root)
        try reopened.load()
        XCTAssertTrue(reopened.papers.isEmpty)
        let restored = try reopened.save(ConnectorForm(type: type, body: form(tags: "[]"))).paper
        XCTAssertEqual(restored.tags, item.tags)
        XCTAssertEqual(try Data(contentsOf: reopened.file(restored)), data)
        XCTAssertEqual(try Data(contentsOf: moved), data)
    }

    func testAuthenticatedLoopbackImportAndConflict() async throws {
        let listening = expectation(description: "server listening")
        var port: UInt16 = 0
        let server = ConnectorServer(root: root, port: 0, status: { state in
            if case let .listening(value) = state { port = value; listening.fulfill() }
        }, change: { _ in })
        server.start()
        defer { server.stop() }
        await fulfillment(of: [listening], timeout: 5)
        guard port > 0 else { return XCTFail("No port assigned") }
        let occupied = expectation(description: "second client cannot claim same port")
        let second = ConnectorServer(root: root, port: port, status: { state in
            if state == .occupied { occupied.fulfill() }
        }, change: { _ in })
        second.start()
        defer { second.stop() }
        await fulfillment(of: [occupied], timeout: 5)
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 5
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        func call(_ path: String, _ method: String, _ code: Int, auth: String? = nil,
                  data: Data? = nil, foreign: Bool = false) async throws -> [String: Any] {
            let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/v1/" + path))
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue(foreign ? "https://example.test" : origin, forHTTPHeaderField: "Origin")
            if let auth { request.setValue("Bearer " + auth, forHTTPHeaderField: "Authorization") }
            if let data { request.httpBody = data; request.setValue(type, forHTTPHeaderField: "Content-Type") }
            let (content, raw) = try await session.data(for: request)
            let response = try XCTUnwrap(raw as? HTTPURLResponse)
            XCTAssertEqual(response.statusCode, code)
            XCTAssertEqual(response.value(forHTTPHeaderField: "Access-Control-Allow-Origin"), origin)
            if content.isEmpty { return [:] }
            return try XCTUnwrap(JSONSerialization.jsonObject(with: content) as? [String: Any])
        }
        _ = try await call("session", "POST", 403, foreign: true)
        _ = try await call("import", "OPTIONS", 204)
        _ = try await call("labels", "GET", 401, auth: "invalid")
        let credential = try await call("session", "POST", 200)
        let token = try XCTUnwrap(credential["secret"] as? String)
        let result = try await call("import", "POST", 201, auth: token, data: form())
        XCTAssertEqual((result["document"] as? [String: String])?["title"], "../A: Real Paper")
        _ = try await call("import", "POST", 200, auth: token, data: form())
        let labels = try await call("labels", "GET", 200, auth: token)
        XCTAssertEqual(labels["folders"] as? [String], ["Reading/2026"])
    }
}
