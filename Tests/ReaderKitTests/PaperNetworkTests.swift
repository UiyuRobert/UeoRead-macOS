import XCTest
@testable import ReaderKit

final class PaperNetworkTests: XCTestCase {
    func testNetworkLabelsAvoidNodesOtherTitlesAndTheViewportEdges() throws {
        let bounds = CGRect(x: 5, y: 4, width: 398, height: 303)
        let size = CGSize(width: 110, height: 16)
        var labels = NetworkLabels(bounds: bounds)
        let point = CGPoint(x: 18, y: 114)
        let node = CGRect(x: 9, y: 104, width: 18, height: 20)
        labels.reserve(node)
        let a = try XCTUnwrap(labels.place(size, at: point, radius: 10))
        let b = try XCTUnwrap(labels.place(size, at: point, radius: 10))
        XCTAssertTrue(bounds.contains(a) && bounds.contains(b))
        XCTAssertFalse(a.intersects(b) || a.intersects(node) || b.intersects(node))
        XCTAssertNil(labels.place(size, at: point, radius: 10))
        XCTAssertNil(labels.place(size, at: .zero, radius: 10))
        XCTAssertNil(labels.place(CGSize(width: 500, height: 12), at: point, radius: 10))
        let edge = try XCTUnwrap(labels.place(size, at: CGPoint(x: 402, y: 300), radius: 6))
        XCTAssertTrue(bounds.contains(edge))
    }

    func testDeduplicatesManualLinksAndUsesSharedAuthorAndVenueHubs() throws {
        let a = String(repeating: "a", count: 32), b = String(repeating: "b", count: 32)
        func paper(_ key: String, _ links: [String], _ venue: String) throws -> Publication {
            try XCTUnwrap(Publication([
                "id": .string(key), "title": .string(key), "library": .string("papers"),
                "type": .string("pdf"), "author": .string("Example"),
                "metadata": .object(["venue": .string(venue)]), "related": .strings(links)
            ]))
        }
        let documents = try [paper(a, [a,b,"missing"], "ＶＬＤＢ"), paper(b, [a], " vldb ")]
        let all = PaperNetwork(documents)
        XCTAssertEqual(all.nodes.count, 4)
        XCTAssertEqual(all.edges.count, 5)
        XCTAssertTrue(all.nodes.allSatisfy { all.extent.contains($0.point) })
        XCTAssertEqual(all.neighbours.first, [1, 2, 3])
        let manual = PaperNetwork(documents, relations: [.manual])
        XCTAssertEqual(manual.nodes.count, 2)
        XCTAssertEqual(manual.edges.count, 1)
        XCTAssertEqual(PaperNetwork(Array(documents.prefix(1))).nodes.count, 1)
    }
}
