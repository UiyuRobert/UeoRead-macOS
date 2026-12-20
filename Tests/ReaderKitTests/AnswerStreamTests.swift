import XCTest
@testable import ReaderKit

final class AnswerStreamTests: XCTestCase {
    func testVerifiedCitationsRequireAnAssistantRecordAndUnambiguousLocations() {
        var record: Fields = ["role": .string("assistant"), "id": .string(String(repeating: "b", count: 32))]
        var reference: Fields = ["sourceId": .string("S337"), "blockId": .string("doc-14"),
                                 "location": .object(["type": .string("pdf"), "page": .number(12)])]
        record["references"] = .array([.object(reference)])
        let saved = ChatCitations.saved(record)
        XCTAssertEqual(saved["S337"], reference)
        XCTAssertEqual(saved["doc-14"], reference)
        XCTAssertNil(saved["S999"])
        let original = reference
        reference["location"] = .object(["page": .number(15)])
        record["references"] = .array([.object(reference), .object(original)])
        XCTAssertTrue(ChatCitations.saved(record).isEmpty)
        record["role"] = .string("user")
        record["references"] = .array([.object(reference)])
        XCTAssertTrue(ChatCitations.saved(record).isEmpty)
    }

    func testStreamingSourcesAreScopedToOneRunAndAttempt() throws {
        let run = String(repeating: "a", count: 32), attempt = String(repeating: "b", count: 32)
        let doc = String(repeating: "3", count: 32), session = String(repeating: "4", count: 32)
        func event(_ attempt: String, _ keys: [String]) -> Fields {
            ["runId": .string(run), "attemptId": .string(attempt), "keys": .strings(keys)]
        }
        let first = try XCTUnwrap(LiveCitations.updated(nil, for: run, event: event(attempt, ["S1", "doc-10", "../S1"])))
        let second = try XCTUnwrap(LiveCitations.updated(first, for: run, event: event(attempt, ["S1", "S9", "S1\n"])))
        XCTAssertEqual(second.keys, ["S1", "doc-10", "S9"])
        XCTAssertEqual(second.path(document: doc, session: session, key: "S9"),
                       "/api/documents/\(doc)/chat-sessions/\(session)/runs/\(run)/read-sources/\(attempt)/S9")
        XCTAssertNil(second.path(document: doc, session: session, key: "S8"))
        XCTAssertNil(second.path(document: doc, session: "../", key: "S1"))
        XCTAssertNil(LiveCitations.updated(nil, for: doc, event: event(attempt, ["S1"])))
        let next = try XCTUnwrap(LiveCitations.updated(second, for: run, event: event(doc, ["S8"])))
        XCTAssertEqual(next.keys, ["S8"])
        XCTAssertNil(next.path(document: doc, session: session, key: "S9"))
    }

    func testPreviewDeltaAndTerminalAreDistinct() throws {
        var stream = AnswerStream()
        XCTAssertTrue(try stream.accept("draft", data: ["text": .string("候选"), "reset": .bool(false)]))
        XCTAssertEqual(stream.display, "候选")
        XCTAssertTrue(stream.text.isEmpty)
        XCTAssertTrue(try stream.accept("draft", data: ["text": .string(""), "reset": .bool(true)]))
        XCTAssertTrue(stream.display.isEmpty)
        XCTAssertTrue(try stream.accept("delta", data: ["text": .string("已返回")]))
        XCTAssertFalse(stream.completed)
        XCTAssertThrowsError(try stream.accept("fallback", data: [:]))
        XCTAssertThrowsError(try stream.accept("done", data: ["ok": .bool(false)]))
        XCTAssertFalse(try stream.accept("done", data: ["ok": .bool(true)]))
        XCTAssertTrue(stream.completed)
        XCTAssertThrowsError(try stream.accept("delta", data: ["text": .string("late")]))
        XCTAssertEqual(stream.text, "已返回")
    }

    func testInterruptedAnswerIsNeverPromotedToHistory() throws {
        var stream = AnswerStream()
        _ = try stream.accept("delta", data: ["text": .string("片段")])
        XCTAssertThrowsError(try stream.accept("error", data: ["error": .string("断开")]))
        XCTAssertEqual(stream.display, "片段")
        XCTAssertFalse(stream.completed)
        let question = ["id": Value.string("q"), "role": .string("user")]
        let answer = ["role": Value.string("assistant"), "content": .string("回答")]
        XCTAssertFalse(AnswerStream.confirmed([question], question: "q"))
        XCTAssertFalse(AnswerStream.confirmed([question, question, answer], question: "q"))
        XCTAssertFalse(AnswerStream.confirmed([question, answer], question: "unknown"))
        XCTAssertTrue(AnswerStream.confirmed([question, answer], question: "q"))
    }
}
