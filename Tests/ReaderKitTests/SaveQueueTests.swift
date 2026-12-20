import XCTest
@testable import ReaderKit

final class SaveQueueTests: XCTestCase {
    @MainActor
    func testCoalescesPerKeyAndAcceptsNewWritesDuringFlush() async throws {
        let queue = SaveQueue()
        var values: [String] = []
        queue.schedule("a") { values.append("stale") }
        queue.schedule("b") { values.append("b") }
        queue.schedule("a") {
            values.append("a")
            queue.schedule("a") { values.append("new") }
        }
        try await queue.flush()
        XCTAssertEqual(Set(values), ["a", "b", "new"])
        XCTAssertEqual(values.last, "new")
        XCTAssertFalse(queue.pending)
    }

    @MainActor
    func testRetainsOnlyFailedEditsForRetry() async throws {
        let queue = SaveQueue()
        var attempts = 0
        var saved = 0
        queue.schedule("note") {
            attempts += 1
            if attempts == 1 { throw ReaderFailure("offline") }
        }
        queue.schedule("progress") { saved += 1 }
        do {
            try await queue.flush()
            XCTFail("Expected failed write")
        } catch {
            XCTAssertTrue(queue.pending)
        }
        try await queue.flush()
        XCTAssertFalse(queue.pending)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(saved, 1)
    }
}
