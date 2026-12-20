import XCTest
@testable import ReaderKit

final class LibraryIndexTests: XCTestCase {
    func testNestedFoldersTagsAndFilteringUseOneDocumentEach() throws {
        let first = try XCTUnwrap(Publication([
            "id": .string(String(repeating: "a", count: 32)), "type": .string("pdf"),
            "library": .string("papers"), "title": .string("分布式系统"),
            "favorite": .bool(true), "tags": .strings(["DB", "DB"]),
            "folders": .strings(["计算机/数据库", "计算机/网络"]),
            "metadata": .object(["venue": .string("VLDB"), "creators": .array([.object(["family": .string("Chen")])])])
        ]))
        var other = first.raw
        other["id"] = .string(String(repeating: "b", count: 32))
        other["folders"] = .strings([])
        other["tags"] = .strings([])
        let second = try XCTUnwrap(Publication(other))
        let index = LibraryIndex([first, second, first])
        XCTAssertEqual(index.folders["计算机"], 1)
        XCTAssertEqual(index.tags["DB"], 1)
        XCTAssertEqual(index.counts[.papers], 2)
        XCTAssertEqual(index.visible(section: .papers, filter: .folder("计算机"), query: "vldb Chen 分布式",
                                     order: .opened, ascending: false, jobs: [:], trash: []), [first])
        XCTAssertEqual(index.visible(section: .papers, filter: .unfiled, query: "",
                                     order: .opened, ascending: false, jobs: [:], trash: []), [second])
    }

    func testLocationRoundTrip() throws {
        let location: Fields = [
            "type": .string("epub"), "href": .string("书/chap%201.xhtml"),
            "blockId": .string("b"), "start": .number(2), "end": .number(4),
            "quote": .string("😀"), "progression": .number(0.125),
            "order": .object(["chapter": .number(1), "block": .number(9)]),
            "translation": .object(["blockId": .string("b"), "custom": .bool(true)])
        ]
        XCTAssertEqual(try JSONDecoder().decode(Fields.self, from: JSONEncoder().encode(location)), location)
    }
}
