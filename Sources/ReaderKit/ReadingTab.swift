import AppKit
import Observation

enum ReadingMode: String, CaseIterable {
    case source, parallel, translation, reflow
    var name: String {
        switch self {
        case .source: return "原文"
        case .parallel: return "对照"
        case .translation: return "译文"
        case .reflow: return "重排"
        }
    }
}

enum ReadingPanel: String, CaseIterable {
    case contents = "目录", search = "搜索", marks = "批注"
}
enum InspectorPanel: String, CaseIterable {
    case notes, assistant, overview

    var title: String {
        switch self {
        case .notes: "笔记"
        case .assistant: "助手"
        case .overview: "概要"
        }
    }
}

/// The toolbar controls visibility. Hiding the inspector keeps its selection.
struct InspectorSelection: Equatable {
    private(set) var isOpen: Bool
    private(set) var panel: InspectorPanel

    init(layout: Fields) {
        isOpen = layout.flag("assistantOpen")
        // 0.14.18 cleared inspectorPanel on close but kept the last document tab.
        panel = InspectorPanel(rawValue: layout.text("inspectorPanel"))
            ?? (layout.text("documentPanel") == "overview" ? .overview : .notes)
    }

    mutating func show(_ next: InspectorPanel) {
        panel = next
        isOpen = true
    }

    mutating func toggle() { isOpen.toggle() }

    func saving(in layout: Fields) -> Fields {
        var result = layout
        result["assistantOpen"] = .bool(isOpen)
        result["inspectorPanel"] = .string(panel.rawValue)
        return result
    }
}

struct HighlightChoice: Identifiable, Equatable {
    let value: String
    let label: String
    var id: String { value.lowercased() }

    static let defaults = [
        HighlightChoice(value: "#facc15", label: "黄色"), HighlightChoice(value: "#86efac", label: "绿色"),
        HighlightChoice(value: "#7dd3fc", label: "蓝色"), HighlightChoice(value: "#fda4af", label: "粉色"),
        HighlightChoice(value: "#c4b5fd", label: "紫色")
    ]

    static func options(_ settings: Fields, including original: String? = nil) -> [Self] {
        func valid(_ hex: String) -> Bool {
            hex.utf8.count == 7 && hex.hasPrefix("#") && hex.dropFirst().allSatisfy(\.isHexDigit)
        }
        var seen = Set<String>()
        var choices = settings.rows("highlightColors").compactMap { row -> Self? in
            let hex = row.text("value"), name = row.text("label")
            guard valid(hex), seen.insert(hex.lowercased()).inserted else { return nil }
            return Self(value: hex, label: name.isEmpty ? hex : name)
        }
        if choices.isEmpty { choices = defaults }
        if let original, valid(original), !choices.contains(where: { $0.id == original.lowercased() }) {
            choices.append(Self(value: original, label: "原批注颜色"))
        }
        return choices
    }
}

struct NoteDraft: Identifiable {
    let id = UUID()
    let source: Fields
    let existingID: String?
    var kind: String
    var note: String
    var color: String
}

@MainActor
@Observable
final class ReadingTab: Identifiable {
    nonisolated let id: String
    var document: Publication
    @ObservationIgnored weak var model: LibraryModel?
    let api: LocalAPI
    let chat: Conversation
    private let saves: SaveQueue
    private(set) var mode: ReadingMode
    private(set) var position: Fields
    private(set) var percentage: Double
    private(set) var pageCount = 0
    private(set) var toc = [Fields]()
    private(set) var annotations = [Fields]()
    private(set) var results = [Fields]()
    private(set) var surface: DocumentSurface?
    private(set) var ready = false
    private(set) var processing: Fields
    private(set) var failed: String?
    private(set) var searching = false
    private(set) var writingMark = false
    @ObservationIgnored private var markQueue: [() async throws -> Void] = []
    var selection: Fields?
    var highlightedMark: String?
    var markTarget: Fields?
    var previousLocation: Fields?
    var noteDraft: NoteDraft?
    var query = ""
    var left: ReadingPanel = .contents
    var inspector: InspectorSelection {
        didSet {
            guard oldValue != inspector, let model else { return }
            let layout = inspector.saving(in: model.settings.fields("readerLayout"))
            model.setSetting("readerLayout", .object(layout))
        }
    }
    var showLeft: Bool
    var note = ""
    var noteLoaded = false
    var lastColor: String
    var prompt = ""
    var exporting = false
    @ObservationIgnored var exportTask: Task<Void, Never>?
    var quote: Fields?
    var preview: FigurePreview?
    var images: [FigurePreview] = []
    @ObservationIgnored private var pendingTarget: Fields?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var annotationsSerial = 0
    @ObservationIgnored private var revision = 0

    init(_ item: Publication, model: LibraryModel) {
        self.model = model
        api = model.api
        chat = Conversation(model.api, id: item.id)
        saves = model.saves
        id = item.id
        document = item
        lastColor = HighlightChoice.options(model.settings)[0].value
        position = item.raw.fields("progress")
        percentage = item.progress
        mode = ReadingMode(rawValue: model.settings.fields("documentReadingModes").text(item.id)) ?? .source
        let layout = model.settings.fields("readerLayout")
        showLeft = layout.flag("navigationOpen", true)
        inspector = InspectorSelection(layout: layout)
        processing = model.jobs[item.id] ?? [:]
    }

    func resume(target: Fields? = nil) {
        suspend()
        guard let model else { return }
        pendingTarget = target
        failed = nil
        processing = model.jobs[id] ?? processing
        var raw = document.raw
        if !position.isEmpty { raw["progress"] = .object(position) }
        let renderer = DocumentSurface(api: api, document: Publication(raw) ?? document, mode: mode.rawValue,
                                       theme: model.settings, annotations: annotations, processing: processing)
        renderer.onEvent = { [weak self] name, data in self?.receive(name, data) }
        renderer.onExternalURL = { [weak model] url in model?.openExternal(url) }
        surface = renderer
        renderer.start()
        let expected = revision
        opening = model.run { [weak self] in
            guard let self else { return }
            async let marks: Void = self.loadAnnotations()
            if !self.noteLoaded {
                let snapshot = try await self.api.get("/api/documents/\(self.id)/note", as: Fields.self)
                if self.revision == expected && !self.noteLoaded {
                    self.note = snapshot.text("body")
                    self.noteLoaded = true
                }
            }
            try await marks
        }
    }

    func suspend() {
        exportTask?.cancel()
        revision += 1
        opening?.cancel()
        search?.cancel()
        searching = false
        surface?.close()
        surface = nil
        selection = nil
        markTarget = nil
        ready = false
    }

    private func receive(_ event: String, _ value: Value) {
        let data = value.fields ?? [:]
        switch event {
        case "ready":
            ready = true
            failed = nil
            pageCount = data.int("pageCount")
            toc = data.rows("toc")
            if position.isEmpty { position = data.fields("location") }
            if let target = pendingTarget { pendingTarget = nil; go(target) }
            if !query.isEmpty { find() }
        case "location":
            let target = data.fields("location")
            guard ready, target.text("type") == document.type else { return }
            let fraction = min(1, max(0, data.number("percentage", percentage)))
            guard target != position || fraction != percentage else { return }
            markTarget = nil
            position = target
            percentage = fraction
            let api = api, key = id
            saves.schedule("progress:" + key) {
                _ = try await api.patch(key, ["progress": .object(target), "percentage": .number(fraction)])
            }
        case "selection", "picked":
            selection = value.fields
            if selection != nil { markTarget = nil }
            if let text = selection?.text("text"), !text.isEmpty, model?.settings.flag("autoCopySelection") == true {
                copy(text)
            }
            if event == "picked" { applyTool() }
        case "markCommand":
            if value.text == "select" { model?.annotationTool = "select" }
            else if value.text == "apply" { applyTool() }
        case "annotation":
            markTarget = value.fields
            highlightedMark = data.strings("ids").first
            if model?.settings.flag("autoCopySelection") == true,
               let item = annotations.first(where: { $0.text("id") == highlightedMark }) {
                copy(item.text("quote"))
            }
        case "returnPoint": previousLocation = value.fields
        case "zoom":
            guard let model, value.text == "width" || value.number != nil else { return }
            var zooms = model.settings.fields("documentZooms")
            zooms[id] = value
            model.setSetting("documentZooms", .object(zooms))
        case "mode":
            if let raw = value.text, let choice = ReadingMode(rawValue: raw) { chooseMode(choice) }
        case "block":
            if let source = data["figure"]?.fields {
                let figure = FigurePreview(id: data.text("id"), source: source)
                switch data.text("action") {
                case "note": noteDraft = NoteDraft(source: source, existingID: nil, kind: "note", note: "", color: lastColor)
                case "explain", "attach": attach(figure)
                default: preview = figure
                }
                return
            }
            let text = data.fields("translation").text("text", data.text("text"))
            if data.text("action") == "copy" { copy(text) }
            else { ask(["text": .string(text), "location": .object(data["location"]?.fields ?? position)]) }
        case "error":
            failed = value.text ?? "无法显示文档内容。"
            Task { await api.record(.documentFailed) }
        case "warning": if let text = value.text { model?.announce(text) }
        default: break
        }
    }

    func applyProcessing(_ job: Fields) {
        if processing == job { return }
        processing = job
        surface?.update(["processing": .object(job)])
    }

    func chooseMode(_ value: ReadingMode) {
        guard let model, value != mode else { return }
        var modes = model.settings.fields("documentReadingModes")
        modes[id] = .string(value.rawValue)
        mode = value
        model.setSetting("documentReadingModes", .object(modes))
    }

    func updateTheme() {
        guard let model else { return }
        surface?.update(["theme": .object(model.settings), "mode": .string(mode.rawValue)])
    }

    func zoom(_ key: String) {
        guard let model else { return }
        if document.type == "pdf" && mode != .reflow && mode != .translation {
            surface?.perform("zoom", ["key": .string(key)])
        } else {
            let field = mode == .translation ? "translationFontSize" : "fontSize"
            let current = model.settings.number(field, 1)
            model.setSetting(field, .number(key == "0" ? 1 : max(0.7, min(2.5, current + (key == "+" ? 0.1 : -0.1)))))
        }
    }

    func move(_ step: Int) { surface?.perform(step < 0 ? "previous" : "next") }

    func go(_ target: Fields, focus: Bool = false) {
        guard target.text("type") == document.type else { return }
        if !ready { pendingTarget = target; return }
        surface?.perform(focus ? "focus" : "go", ["location": .object(target)])
    }

    func page(_ number: Int) {
        guard number > 0, number <= pageCount else { return }
        go(["type": .string("pdf"), "page": .number(Double(number))])
    }

    func find() {
        search?.cancel()
        guard let surface, ready else { return }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { results = [] }
        searching = !term.isEmpty
        search = model?.run { [weak self] in
            defer { if !Task.isCancelled { self?.searching = false } }
            if !term.isEmpty { try await Task.sleep(for: .milliseconds(180)) }
            let found = try await surface.call("search", ["query": .string(term)])
            if !Task.isCancelled { self?.results = found.values.compactMap(\.fields) }
        }
    }

    func setNote(_ value: String) {
        guard noteLoaded else { return }
        note = value
        let api = api, key = id
        saves.schedule("note:" + key) {
            try await api.send("/api/documents/\(key)/note", ["body": value], method: "PUT")
        }
    }

    func reloadImportedContent() async throws {
        let previous = note
        let value = try await api.get("/api/documents/\(id)/note", as: Fields.self)
        if previous == note { note = value.text("body"); noteLoaded = true }
        try await loadAnnotations()
    }

    func loadAnnotations() async throws {
        annotationsSerial += 1
        let serial = annotationsSerial
        let updated = try await api.get("/api/documents/\(id)/annotations", as: [Fields].self)
        guard serial == annotationsSerial, updated != annotations else { return }
        annotations = updated
        surface?.update(["annotations": .array(updated.map(Value.object))])
    }

    func ask(_ selected: Fields? = nil) {
        quote = selected ?? selection
        inspector.show(.assistant)
    }

    private func applyTool() {
        guard let model, model.annotationTool != "select", noteDraft == nil,
              let selection, !selection.text("text").isEmpty else { return }
        annotate(model.annotationTool)
    }

    func attach(_ figure: FigurePreview) {
        if !images.contains(where: { $0.id == figure.id }) {
            guard images.count < 4 else { model?.announce("每次最多附加 4 张图片"); return }
            images.append(figure)
        }
        inspector.show(.assistant)
    }

    func copy(_ text: String) {
        if text.isEmpty { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func annotate(_ kind: String, color: String? = nil) {
        let source = kind == "bookmark" ? ["location": Value.object(position)] : (selection ?? [:])
        guard !source.fields("location").isEmpty else { return }
        let shade = color ?? lastColor
        lastColor = shade
        let draft = NoteDraft(source: source, existingID: nil, kind: kind, note: "", color: shade)
        if kind == "note" || kind == "question" { noteDraft = draft }
        else { save(draft) }
    }

    func edit(_ item: Fields) {
        markTarget = nil
        noteDraft = NoteDraft(source: item, existingID: item.text("id"), kind: item.text("kind"),
                              note: item.text("note"), color: item.text("color", lastColor))
    }

    private func queueMark(_ operation: @escaping () async throws -> Void) {
        markQueue.append(operation)
        guard !writingMark else { return }
        writingMark = true
        Task {
            defer { writingMark = false }
            repeat {
                while !markQueue.isEmpty {
                    let next = markQueue.removeFirst()
                    do { try await next() }
                    catch { model?.problem = error.localizedDescription }
                }
                do { try await loadAnnotations() }
                catch { model?.problem = error.localizedDescription }
            } while !markQueue.isEmpty
        }
    }

    func save(_ draft: NoteDraft) {
        queueMark {
            try await self.write(draft)
            if self.noteDraft?.id == draft.id { self.noteDraft = nil }
        }
    }

    private func write(_ draft: NoteDraft) async throws {
        let path = "/api/documents/\(id)/annotations"
        if let existing = draft.existingID {
            try await api.send(path + "/" + existing, ["note": draft.note, "color": draft.color], method: "PATCH")
        } else {
            let parts = draft.source.rows("parts")
            for part in parts.isEmpty ? [draft.source] : parts {
                // A temporary cross-pane sentence link is not a persistent PDF mark.
                var location = part.fields("location")
                if location.text("type") == "pdf" { location["sentenceLink"] = nil }
                let mark: Fields = [
                    "kind": .string(draft.kind), "location": .object(location),
                    "quote": .string(part.text("text")), "note": .string(draft.note), "color": .string(draft.color)
                ]
                try await api.send(path, mark)
            }
        }
        let selected = draft.source
        if selection == selected {
            surface?.perform("clear")
            selection = nil
        }
        if draft.kind == "question" { ask(selected); prompt = draft.note }
        else { model?.announce(draft.kind == "bookmark" ? "已添加书签" : "批注已保存") }
    }

    func remove(_ mark: Fields) {
        let key = mark.text("id")
        guard ReaderLink.validID(key) else { return }
        queueMark {
            _ = try await self.api.data("/api/documents/\(self.id)/annotations/\(key)", method: "DELETE")
        }
    }

    func undo() {
        queueMark {
            let data = try await self.api.data("/api/documents/\(self.id)/annotations/undo", method: "POST")
            let result = try JSONDecoder().decode(Fields.self, from: data)
            self.model?.announce(result.flag("undone") ? "已撤销上次批注操作" : "没有可以撤销的批注操作")
        }
    }

    func askAbout(_ annotation: Fields) {
        markTarget = nil
        ask(["text": .string(annotation.text("quote")), "location": .object(annotation.fields("location")),
             "annotationId": .string(annotation.text("id"))])
    }

    func hasSavedAnswer(_ id: String) -> Bool {
        annotations.contains { $0.text("answerId") == id || $0.strings("answerIds").contains(id) }
    }

    func saveAnswer(_ answer: Fields, question: Fields, reference: Fields) {
        let key = answer.text("id")
        guard !writingMark, !hasSavedAnswer(key), ReaderLink.validID(key),
              answer.text("role") == "assistant", question.text("role") == "user",
              reference.text("kind") == "selection", !reference.text("text").isEmpty else { return }
        let text = "**Q**  " + question.text("content") + "\n\n**A**\n\n" + answer.text("content")
        let path = "/api/documents/\(id)/annotations"
        queueMark {
            let annotationID = reference.text("annotationId")
            if let item = self.annotations.first(where: { $0.text("id") == annotationID }),
               !["bookmark", "question"].contains(item.text("kind")), ReaderLink.validID(annotationID) {
                try await self.api.send(path + "/" + annotationID,
                                        ["appendAnswer": ["id": key, "text": text]], method: "PATCH")
            } else {
                let fields: Fields = ["kind": .string("note"), "quote": .string(reference.text("text")),
                                      "location": .object(reference.fields("location")), "note": .string(text),
                                      "color": .string(self.lastColor), "answerId": .string(key)]
                try await self.api.send(path, fields)
            }
            self.model?.announce("已将回答保存到原文批注")
        }
    }
}
