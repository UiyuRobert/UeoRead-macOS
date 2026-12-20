import XCTest
@testable import ReaderKit

final class LibraryPathsTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var paths: LibraryPaths { LibraryPaths(profile: root, resources: root) }
    private let id = String(repeating: "a", count: 32)

    func testReleaseNotesOnlyShowNewItemsInTheCurrentSeries() {
        let older = ReleaseInfo.Item(title: "older")
        let added = ReleaseInfo.Item(title: "added")
        let notes = ["0.13.9": [added], "0.14.1": [older], "0.14.2": [older, added]]
        XCTAssertEqual(ReleaseInfo.changes("0.14.2", notes), [added])
        XCTAssertEqual(ReleaseInfo.changes("0.14.1", notes), [older])
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
    }

    func testCustomLibraryNeverFallsBackToNewEmptyLibrary() throws {
        XCTAssertEqual(try paths.library(), paths.defaultLibrary)
        let custom = root.appendingPathComponent("文库", isDirectory: true)
        try paths.write(["directory": custom.path], name: "library-location.json")
        XCTAssertThrowsError(try paths.library())
        try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
        XCTAssertThrowsError(try paths.library())
        try Data().write(to: custom.appendingPathComponent("reader.sqlite"))
        XCTAssertEqual(try paths.library().path, custom.path)
        try paths.write(["directory": "../wrong"], name: "library-location.json")
        XCTAssertThrowsError(try paths.library())
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.defaultLibrary.path))
    }

    func testDocumentPathsAndDeepLinks() throws {
        let file = root.appendingPathComponent("papers/\(id).pdf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: file)
        XCTAssertEqual(try LibraryPaths.documentFile(in: root, id: id, type: "pdf").lastPathComponent, id + ".pdf")
        XCTAssertThrowsError(try LibraryPaths.documentFile(in: root, id: "../" + id, type: "pdf"))
        XCTAssertThrowsError(try LibraryPaths.documentFile(in: root, id: id, type: "txt"))
        let link = try XCTUnwrap(ReaderLink(URL(string: "neoread://open?id=\(id)&page=2&annotation=oops")!))
        XCTAssertEqual(link.id, id)
        XCTAssertEqual(link.page, 2)
        XCTAssertNil(link.annotation)
        XCTAssertNil(ReaderLink(URL(string: "neoread://move?id=\(id)")!))
        XCTAssertNil(ReaderLink(URL(string: "https://open?id=\(id)")!))
    }

    func testEndpointRejectsForeignOriginsAndMalformedHandshakes() throws {
        func parse(_ url: String, _ token: String = String(repeating: "0", count: 64)) throws -> LocalEndpoint {
            try LocalEndpoint.parse(JSONEncoder().encode(["url": url, "token": token]))
        }
        let endpoint = try parse("http://127.0.0.1:60000")
        XCTAssertEqual(try endpoint.request("/api/health").url?.port, 60000)
        XCTAssertThrowsError(try endpoint.request("//other.example/api/settings"))
        XCTAssertThrowsError(try endpoint.request("/api/../outside"))
        XCTAssertFalse(endpoint.owns(URL(string: "http://127.0.0.1:50000")!))
        XCTAssertThrowsError(try parse("http://localhost:1"))
        XCTAssertThrowsError(try parse("http://127.0.0.1:1", "invalid"))
        XCTAssertThrowsError(try parse("http://127.0.0.1:1/redirect"))
    }
}
