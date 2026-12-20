import Foundation

/// Citation keys originate in the local service. Never derive a position from
/// a number in the answer or from a Markdown link supplied by the model.
enum ChatCitations {
    static func isKey(_ value: String) -> Bool {
        value.range(of: #"\A(?:S[1-9][0-9]*|[A-Za-z0-9_]+(?:-[A-Za-z0-9_]+)+)\z"#,
                    options: .regularExpression) != nil
    }

    static func saved(_ message: Fields) -> [String: Fields] {
        guard message.text("role") == "assistant", ReaderLink.validID(message.text("id")) else { return [:] }
        var byKey: [String: Fields] = [:]
        var ambiguous = Set<String>()
        for reference in message.rows("references") where !reference.fields("location").isEmpty {
            for key in [reference.text("sourceId"), reference.text("blockId")] where isKey(key) {
                if let existing = byKey[key], existing != reference { ambiguous.insert(key) }
                byKey[key] = reference
            }
        }
        for key in ambiguous { byKey[key] = nil }
        return byKey
    }
}

struct LiveCitations: Equatable {
    let run: String
    let attempt: String
    private(set) var keys: [String]

    static func updated(_ current: Self?, for run: String, event: Fields) -> Self? {
        let attempt = event.text("attemptId")
        guard event.text("runId") == run, ReaderLink.validID(run), ReaderLink.validID(attempt) else { return current }
        let previous = current?.run == run && current?.attempt == attempt ? current?.keys ?? [] : []
        var seen = Set(previous)
        let added = event.strings("keys").filter { ChatCitations.isKey($0) && seen.insert($0).inserted }
        return Self(run: run, attempt: attempt, keys: previous + added)
    }

    func path(document: String, session: String, key: String) -> String? {
        guard ReaderLink.validID(document), ReaderLink.validID(session), keys.contains(key) else { return nil }
        return "/api/documents/\(document)/chat-sessions/\(session)/runs/\(run)/read-sources/\(attempt)/\(key)"
    }
}

extension Conversation {
    func savedLocation(_ key: String, in message: Fields) async throws -> Fields {
        let messageID = message.text("id")
        guard ReaderLink.validID(documentID), let saved = ChatCitations.saved(message)[key] else {
            throw ReaderFailure("此条来源没有可验证的位置。")
        }
        let path = "/api/documents/\(documentID)/messages/\(messageID)/sources/\(key)"
        let verified = try await api.get(path, as: Fields.self)
        guard verified.flag("valid") else { throw ReaderFailure("原文已变化，无法确认这条引用。") }
        return saved.fields("location")
    }

    func liveLocation(_ key: String, in scope: LiveCitations) async throws -> Fields {
        guard let path = scope.path(document: documentID, session: selected, key: key),
              liveCitations?.run == scope.run, liveCitations?.attempt == scope.attempt else {
            throw CancellationError()
        }
        let session = selected
        let reference = try await api.get(path, as: Fields.self)
        guard session == selected, liveCitations?.run == scope.run,
              liveCitations?.attempt == scope.attempt else { throw CancellationError() }
        return reference.fields("location")
    }
}
