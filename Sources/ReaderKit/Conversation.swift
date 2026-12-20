import Foundation
import Observation

struct AnswerStream {
    private(set) var text = ""
    private(set) var draft = ""
    private(set) var activity = "正在阅读…"
    private(set) var completed = false
    private var visible = false
    var display: String { text.isEmpty ? draft : text }

    mutating func accept(_ event: String, data: Fields) throws -> Bool {
        guard !completed else { throw ReaderFailure("回答完成后仍收到数据。") }
        let invalid = ReaderFailure("回答事件格式不完整。")
        switch event {
        case "activity":
            activity = data.text("message", activity)
        case "tool":
            activity = data.text("title", activity)
        case "draft":
            guard let part = data["text"]?.text, let reset = data["reset"]?.flag else { throw invalid }
            if reset { draft = "" }
            draft.append(part)
            visible = visible || !part.isEmpty
        case "reasoning":
            guard let part = data["text"]?.text else { throw invalid }
            visible = visible || !part.isEmpty
            activity = "正在思考…"
        case "delta":
            guard let part = data["text"]?.text else { throw invalid }
            draft = ""
            text.append(part)
            visible = visible || !part.isEmpty
        case "fallback":
            guard !visible else { throw ReaderFailure("回答已部分显示，无法切换后端继续拼接。") }
            activity = data.text("message", activity)
        case "done":
            guard data["ok"]?.flag == true else { throw invalid }
            completed = true
        case "error":
            throw ReaderFailure(data.text("error", "这次回答未完成。"))
        default: break
        }
        return !completed
    }

    static func confirmed(_ messages: [Fields], question: String) -> Bool {
        guard let index = messages.firstIndex(where: { $0.text("id") == question && $0.text("role") == "user" }),
              index + 1 < messages.count else { return false }
        return messages[index + 1].text("role") == "assistant" && !messages[index + 1].text("content").isEmpty
    }
}

@MainActor
@Observable
final class Conversation {
    let api: LocalAPI
    let documentID: String
    var sessions: [Fields] = []
    var selected = ""
    var messages = [Fields]()
    var partial = ""
    private(set) var liveCitations: LiveCitations?
    var activity = ""
    var pendingQuestion = ""
    var error: String?
    var busy = false
    var loaded = false
    var provider = ""
    var webSearch = false
    var skill = ""
    var skills = [Fields]()
    var stopping = false
    @ObservationIgnored private var activeRun: Fields?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var stream: Task<Void, Never>?
    @ObservationIgnored private var drafts: [String: (String, Fields?, [FigurePreview])] = [:]

    init(_ api: LocalAPI, id: String) {
        self.api = api
        documentID = id
    }

    private var catalogPath: String { "/api/documents/\(documentID)/chat-sessions" }
    private var path: String { catalogPath + "/" + selected }
    var latest: Fields { sessions.first { $0.text("id") == selected }?.fields("latestRun") ?? [:] }
    var incomplete: Bool { messages.last?.text("role") == "user" }
    var canContinue: Bool {
        incomplete && latest.flag("resumable") && latest.text("userMessageId") == messages.last?.text("id")
    }

    private func refreshSessions() async throws {
        sessions = try await api.get(catalogPath, as: [Fields].self).filter {
            ReaderLink.validID($0.text("id")) && $0.text("documentId") == documentID
        }
    }

    func load(_ session: String? = nil) async {
        guard !busy else { return }
        revision += 1
        let serial = revision
        error = nil
        loaded = false
        do {
            async let config = api.get("/api/ai/config", as: Fields.self)
            try await refreshSessions()
            let saved = try await config
            guard serial == revision else { return }
            provider = saved.text("primary")
            let id = session ?? selected
            let key = sessions.contains { $0.text("id") == id } ? id : sessions.first?.text("id") ?? ""
            guard ReaderLink.validID(key) else { throw ReaderFailure("未找到对话，请新建会话。") }
            if selected != key { messages = []; partial = ""; pendingQuestion = "" }
            selected = key
            let rows = try await api.get(path + "/messages", as: [Fields].self)
            guard serial == revision else { return }
            messages = rows
            loaded = true
            if !incomplete { partial = ""; pendingQuestion = "" }
            if latest.text("status") == "running" { connect(run: latest) }
        } catch {
            if serial == revision { self.error = error.localizedDescription }
        }
    }

    func switchSession(_ id: String, tab: ReadingTab) {
        guard !busy, id != selected else { return }
        drafts[selected] = (tab.prompt, tab.quote, tab.images)
        tab.prompt = drafts[id]?.0 ?? ""
        tab.quote = drafts[id]?.1
        tab.images = drafts[id]?.2 ?? []
        Task { await self.load(id) }
    }

    func create(tab: ReadingTab) {
        guard !busy else { return }
        Task {
            do {
                let input = ["provider": provider.isEmpty ? "api" : provider]
                let data = try await api.send(catalogPath, input)
                let created = try JSONDecoder().decode(Fields.self, from: data)
                switchSession(created.text("id"), tab: tab)
            } catch { self.error = error.localizedDescription }
        }
    }

    func submit(tab: ReadingTab) {
        let prompt = tab.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard loaded, !busy, !prompt.isEmpty else { return }
        guard !provider.isEmpty else { error = "请先在设置中选择可用的 AI 连接。"; return }
        let key = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var references = [Value]()
        var context = ""
        if let quote = tab.quote, !quote.text("text").isEmpty {
            var reference: Fields = ["text": .string(quote.text("text")), "kind": .string("selection"),
                                     "location": .object(quote.fields("location"))]
            if ReaderLink.validID(quote.text("annotationId")) { reference["annotationId"] = quote["annotationId"] }
            references.append(.object(reference))
            context = "[选区 · " + quote.fields("location").readingLabel + "]\n" + quote.text("text")
        }
        guard context.utf8.count <= 256 * 1024 else { error = "引用原文超过 256 KB，请缩短选区。"; return }
        var input: Fields = [
            "provider": .string(provider), "prompt": .string(prompt), "userMessageId": .string(key),
            "context": .string(context), "references": .array(references), "attachments": .strings(tab.images.map(\.id)),
            "webSearch": .bool(webSearch)
        ]
        if !tab.position.isEmpty {
            let keys: Set<String> = tab.document.type == "pdf" ? ["type", "page", "x", "y"] :
                ["type", "href", "progression", "blockId", "start", "end", "endBlockId"]
            input["readingLocation"] = .object(tab.position.filter { keys.contains($0.key) })
        }
        if !skill.isEmpty { input["skill"] = .string(skill) }
        let oldQuote = tab.quote
        let oldImages = tab.images
        tab.prompt = ""
        tab.quote = nil
        tab.images = []
        pendingQuestion = prompt
        start {
            do {
                let data = try await self.api.send(self.path + "/chat", input)
                return try JSONDecoder().decode(Fields.self, from: data)
            } catch {
                // A lost POST response is ambiguous. Reconcile by question ID
                // without automatically resending the user's request.
                if let current = try? await self.lookup(question: key) { return current }
                if tab.prompt.isEmpty && tab.images.isEmpty && tab.quote == nil {
                    tab.prompt = prompt
                    tab.quote = oldQuote
                    tab.images = oldImages
                }
                self.pendingQuestion = ""
                throw error
            }
        }
    }

    private func lookup(question: String) async throws -> Fields? {
        try await refreshSessions()
        return latest.text("userMessageId") == question ? latest : nil
    }

    func reconnect() { Task { await self.load() } }

    func resumeOrRetry() {
        guard let question = messages.last, incomplete, !busy, loaded else { return }
        let id = question.text("id")
        start {
            let latest = try await self.lookup(question: id)
            let history = try await self.api.get(self.path + "/messages", as: [Fields].self)
            self.messages = history
            if AnswerStream.confirmed(history, question: id) { return nil }
            guard history.last?.text("id") == id else { throw ReaderFailure("会话已更新，请重新加载。") }
            if let latest, latest.text("status") == "running" { return latest }
            if let latest, latest.flag("resumable"), ReaderLink.validID(latest.text("id")) {
                let data = try await self.api.data(self.path + "/runs/" + latest.text("id") + "/continue", method: "POST")
                return try JSONDecoder().decode(Fields.self, from: data)
            }
            var input: Fields = [
                "userMessageId": .string(id), "provider": .string(self.provider),
                "prompt": .string(question.text("content")), "context": .string(question.text("context")),
                "references": question["references"] ?? .array([]),
                "attachments": .strings(question.rows("attachments").map { $0.text("id") })
            ]
            for key in ["readingLocation", "skill", "webSearch"] { input[key] = question[key] }
            let data = try await self.api.send(self.path + "/chat", input)
            return try JSONDecoder().decode(Fields.self, from: data)
        }
    }

    private func connect(run: Fields) { start { run } }

    private func start(_ accept: @escaping @MainActor () async throws -> Fields?) {
        guard !busy else { return }
        busy = true
        stopping = false
        error = nil
        activity = "正在连接…"
        stream = Task { [self] in
            defer {
                activeRun = nil
                liveCitations = nil
                busy = false
                stopping = false
                stream = nil
            }
            do {
                guard let run = try await accept() else { partial = ""; pendingQuestion = ""; return }
                guard run.text("documentId") == documentID, run.text("sessionId") == selected,
                      ReaderLink.validID(run.text("id")) else { throw ReaderFailure("当前回答与会话不匹配。") }
                activeRun = run
                if stopping { try await cancelRun(run) }
                try await watch(run)
            } catch {
                self.error = error.localizedDescription
                if let run = activeRun {
                    try? await reconcile(question: run.text("userMessageId"))
                }
            }
        }
    }

    private func watch(_ run: Fields) async throws {
        let key = run.text("id")
        var buffer = AnswerStream()
        let clock = ContinuousClock()
        var last = clock.now
        partial = ""
        defer { if !buffer.completed { partial = buffer.display } }
        try await api.events(path + "/runs/" + key + "/events") { [weak self] event, data in
            guard let self else { return false }
            let fields = try JSONDecoder().decode(Fields.self, from: data)
            if event == "read_sources" {
                self.liveCitations = LiveCitations.updated(self.liveCitations, for: key, event: fields)
                return true
            }
            if event == "fallback" || event == "error" { self.liveCitations = nil }
            let more = try buffer.accept(event, data: fields)
            if !more || self.partial.isEmpty || last.duration(to: clock.now) >= .milliseconds(35) {
                self.partial = buffer.display
                self.activity = buffer.activity
                last = clock.now
            }
            return more
        }
        guard buffer.completed else { throw ReaderFailure("回答尚未确认。") }
        try await reconcile(question: run.text("userMessageId"))
        if incomplete { throw ReaderFailure("已收到完成通知，正在等待保存的回答。请重新加载。") }
    }

    private func reconcile(question: String) async throws {
        let history = try await api.get(path + "/messages", as: [Fields].self)
        messages = history
        if history.contains(where: { $0.text("id") == question }) { pendingQuestion = "" }
        if AnswerStream.confirmed(history, question: question) {
            partial = ""
            error = nil
        }
        try await refreshSessions()
    }

    private func cancelRun(_ run: Fields) async throws {
        _ = try await api.data(path + "/runs/" + run.text("id") + "/cancel", method: "POST")
    }

    func stop() {
        guard busy, !stopping else { return }
        stopping = true
        if let run = activeRun {
            Task {
                do { try await cancelRun(run) }
                catch { self.error = error.localizedDescription; self.stopping = false }
            }
        }
    }
}
