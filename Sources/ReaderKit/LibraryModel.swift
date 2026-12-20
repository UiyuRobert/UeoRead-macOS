import AppKit
import Observation

@MainActor
@Observable
final class LibraryModel {
    let paths: LibraryPaths
    let api: LocalAPI
    let library: URL
    let saves = SaveQueue()
    private(set) var index = LibraryIndex()
    private(set) var jobs = [String: Fields]()
    private(set) var trash = [Publication]()
    private(set) var settings = Fields()
    private(set) var preferences = Fields()
    private(set) var section: LibrarySection = .papers
    var filter: LibraryFilter = .all { didSet {
        guard filter != oldValue else { return }
        selected.removeAll()
        query = ""
        if filter == .trash { run { try await self.loadTrash() } }
    } }
    var order: LibraryOrder = .opened
    var ascending = false
    var query = ""
    var selected = Set<String>()
    var showInspector = false
    var showSidebar = true
    var annotationTool = "select"
    var layout: String {
        get {
            let value = preferences.fields(section.rawValue).text("layout")
            if section == .papers && value == "graph" && filter != .trash { return "graph" }
            return value == "card" || value == "list" || (value.isEmpty && section == .books) ? "card" : "table"
        }
        set {
            var value = preferences.fields(section.rawValue)
            value["layout"] = .string(newValue)
            setPreference(section.rawValue, .object(value))
        }
    }
    var showQuickFind = false
    var showReferenceImport = false
    var settingsPane: SettingsPane?
    var showHelp = false
    var showRelease = false
    var editing: Publication?
    var pendingLarge: [LargePaper] = []
    var problem: String?
    var notice: String?
    var importProgress: String?
    var pendingOpenID: String?
    private(set) var tabs: [ReadingTab] = []
    private(set) var current: ReadingTab?
    private(set) var hydrated = false
    @ObservationIgnored private var changeTask: Task<Void, Never>?
    @ObservationIgnored private var startupWait: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var startupTimeout: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var hideNotice: Task<Void, Never>?
    @ObservationIgnored private var topics = Set<String>()
    @ObservationIgnored private var refreshID = 0
    @ObservationIgnored private var readingID = 0
    @ObservationIgnored private var lastClosed = [String]()
    @ObservationIgnored var openExternal: (URL) -> Void = { url in NSWorkspace.shared.open(url) }

    init(paths: LibraryPaths, library: URL, api: LocalAPI) {
        self.paths = paths
        self.library = library
        self.api = api
        saves.onError = { [weak self] message in
            self?.problem = "保存失败。\(message)"
            Task { await api.record(.saveFailed) }
        }
    }

    var visible: [Publication] {
        index.visible(section: section, filter: filter, query: query, order: order,
                      ascending: ascending, jobs: jobs, trash: trash)
    }
    var selectedDocument: Publication? {
        guard let id = selected.first, selected.count == 1 else { return nil }
        return filter == .trash ? trash.first { $0.id == id } : index.byID[id]
    }

    func announce(_ message: String) {
        hideNotice?.cancel()
        notice = message
        hideNotice = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    @discardableResult
    func run(_ action: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            do { try await action() }
            catch is CancellationError {}
            catch { if !Task.isCancelled { self?.problem = error.localizedDescription } }
        }
    }

    func load() async throws {
        async let saved = api.get("/api/settings", as: Fields.self)
        async let prefs = api.get("/api/preferences/library", as: Fields.self)
        // The first event is a snapshot marker. Start data reads after it so
        // a change cannot fall into a gap or cause a second full library read.
        await withCheckedContinuation { continuation in
            startupWait = continuation
            startupTimeout = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                if !Task.isCancelled { self?.releaseInitialReads() }
            }
            monitor()
        }
        async let documents = api.documents()
        async let progress = api.get("/api/processing", as: [Fields].self)
        let initial: (LibraryIndex, Fields, Fields, [Fields])
        do { initial = try await (documents, saved, prefs, progress) }
        catch { stop(); throw error }
        index = initial.0
        settings = initial.1
        preferences = initial.2
        jobs = Self.jobIndex(initial.3)
        section = LibrarySection(rawValue: preferences.text("mode", preferences.text("primaryMode"))) ?? .papers
        if settings.flag("documentTabs", true) {
            let state = settings.fields("readingSession")
            var seen = Set<String>()
            tabs = state.strings("documentIds").compactMap { id in
                guard let item = index.byID[id], seen.insert(id).inserted else { return nil }
                return ReadingTab(item, model: self)
            }
            if let restored = tabs.first(where: { $0.id == state.text("activeId") }) {
                current = restored
                restored.resume()
            }
        }
        hydrated = true
        if !topics.isEmpty { enqueue([]) }
    }

    @discardableResult private func releaseInitialReads() -> Bool {
        guard let continuation = startupWait else { return false }
        startupWait = nil
        startupTimeout?.cancel()
        startupTimeout = nil
        continuation.resume()
        return true
    }

    private static func jobIndex(_ rows: [Fields]) -> [String: Fields] {
        var jobs = [String: Fields]()
        for row in rows { jobs[row.text("documentId")] = row }
        return jobs
    }

    private func monitor() {
        changeTask?.cancel()
        let api = api
        changeTask = Task { [weak self] in
            var delay = 1
            while !Task.isCancelled && self != nil {
                do {
                    try await api.events("/api/changes") { [weak self] _, bytes in
                        guard let self else { return false }
                        delay = 1
                        let topics = try JSONDecoder().decode([String].self, from: bytes)
                        if !self.releaseInitialReads() { self.enqueue(topics) }
                        return true
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.releaseInitialReads()
                    if delay == 1 { await api.record(.streamInterrupted) }
                    try? await Task.sleep(for: .seconds(delay))
                    delay = min(15, delay * 2)
                }
            }
        }
    }

    private func enqueue(_ changes: [String]) {
        topics.formUnion(changes)
        guard hydrated, refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            guard let self else { return }
            defer { self.refreshTask = nil }
            while !self.topics.isEmpty && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(160))
                if Task.isCancelled { break }
                let changes = self.topics
                self.topics.removeAll()
                do {
                    if changes.contains("processing") {
                        let updated = Self.jobIndex(try await self.api.get("/api/processing", as: [Fields].self))
                        if updated != self.jobs {
                            self.jobs = updated
                            if let tab = self.current { tab.applyProcessing(updated[tab.id] ?? [:]) }
                        }
                        if let id = self.pendingOpenID, let job = updated[id],
                           job.text("phase") != "learning" || ["failed", "waiting", "paused"].contains(job.text("status")) {
                            self.pendingOpenID = nil
                            if let item = self.index.byID[id] { self.open(item) }
                        }
                    }
                    if changes.contains("library"), self.current == nil { try await self.refresh() }
                    if changes.contains("annotations") { try await self.current?.loadAnnotations() }
                } catch { if !Task.isCancelled { self.announce("书库刷新失败，请重试。") } }
            }
        }
    }

    func refresh() async throws {
        refreshID += 1
        let revision = refreshID
        let next = try await api.documents()
        guard revision == refreshID else { return }
        if next.all != index.all {
            index = next
            if filter != .trash { selected = selected.filter { next.byID[$0] != nil } }
            if let current, next.byID[current.id] == nil {
                current.suspend()
                self.current = nil
            }
            let oldCount = tabs.count
            tabs.removeAll { next.byID[$0.id] == nil }
            if oldCount != tabs.count { persistTabs() }
            for tab in tabs {
                if let document = next.byID[tab.id], document != tab.document { tab.document = document }
            }
        }
        if filter == .trash { try await loadTrash() }
    }

    func loadTrash() async throws {
        let target = section
        let rows = try await api.get("/api/trash?library=" + target.rawValue, as: [Fields].self)
        if target == section && filter == .trash {
            trash = rows.compactMap(Publication.init)
            selected.formIntersection(Set(trash.map(\.id)))
        }
    }

    func setPreference(_ key: String, _ value: Value) {
        guard hydrated, preferences[key] != value else { return }
        preferences[key] = value
        let snapshot = preferences, api = api
        saves.schedule("preferences") { try await api.send("/api/preferences/library", snapshot, method: "PUT") }
    }

    func setSetting(_ key: String, _ value: Value) {
        updateSettings([key: value])
    }

    // Publish the appearance, document mode and contrast as one theme change.
    func updateSettings(_ changes: Fields) {
        guard hydrated, changes.contains(where: { settings[$0.key] != $0.value }) else { return }
        settings.merge(changes) { _, new in new }
        let snapshot = settings, api = api
        saves.schedule("settings") { try await api.send("/api/settings", snapshot, method: "PUT") }
        if changes.keys.contains(where: { $0 != "readingSession" }) { current?.updateTheme() }
    }

    func select(_ library: LibrarySection, _ route: LibraryFilter = .all) {
        if current != nil { showLibrary() }
        if section != library {
            selected.removeAll()
            query = ""
            trash = []
            section = library
            setPreference("mode", .string(section.rawValue))
            if filter == .trash && route == .trash { run { try await self.loadTrash() } }
        }
        filter = route
    }

    func open(_ item: Publication, target: Fields? = nil) {
        guard item.raw.text("deletedAt").isEmpty else { return }
        pendingOpenID = nil
        readingID += 1
        let serial = readingID
        run {
            if item.section == .papers {
                let stage = try await self.api.get("/api/documents/\(item.id)/assistance", as: Fields.self)
                guard self.readingID == serial, stage.text("documentId") == item.id else { return }
                if stage.text("phase") == "learning" {
                    if ["failed", "paused", "waiting"].contains(stage.text("status")) {
                        throw ReaderFailure(stage.text("detail", "论文还没有完成解析。"))
                    }
                    self.pendingOpenID = item.id
                    self.announce("论文解析完成后会自动打开。")
                    return
                }
                if stage.flag("incomplete") { throw ReaderFailure("论文解析不完整，请重新解析后再打开。") }
            }
            guard self.readingID == serial else { return }
            if let tab = self.tabs.first(where: { $0.id == item.id }) {
                self.switchTo(tab, target: target)
                return
            }
            if !self.settings.flag("documentTabs", true) {
                self.current?.suspend()
                self.current = nil
                self.tabs.removeAll()
            }
            let tab = ReadingTab(item, model: self)
            self.tabs.append(tab)
            self.switchTo(tab, target: target)
            _ = try await self.api.patch(item.id, [:])
        }
    }

    func switchTo(_ tab: ReadingTab, target: Fields? = nil) {
        readingID += 1
        pendingOpenID = nil
        guard current !== tab else {
            if let target { tab.go(target) }
            return
        }
        current?.suspend()
        current = tab
        tab.resume(target: target)
        persistTabs()
    }

    func openBatch(_ items: [Publication]) {
        let available = items.filter { item in
            guard !item.isBook else { return true }
            guard let job = jobs[item.id] else { return false }
            return job.text("phase") != "learning" && !job.flag("incomplete")
        }
        guard let first = available.first else { announce("选中的论文尚未完成解析"); return }
        if !settings.flag("documentTabs", true) { open(first); return }
        var known = Set(tabs.map(\.id))
        for item in available where known.insert(item.id).inserted {
            tabs.append(ReadingTab(item, model: self))
        }
        if let tab = tabs.first(where: { $0.id == first.id }) { switchTo(tab) }
        persistTabs()
        if available.count < items.count { announce("已跳过未完成解析的论文") }
    }

    func showLibrary() {
        pendingOpenID = nil
        readingID += 1
        current?.suspend()
        current = nil
        Task { await ChatTypesetter.shared.releaseResources() }
        if !settings.flag("documentTabs", true) { tabs.removeAll() }
        persistTabs()
        run { try await self.saves.flush(); try await self.refresh() }
    }

    func close(_ tab: ReadingTab) {
        guard let pos = tabs.firstIndex(where: { $0 === tab }) else { return }
        if tab.writingMark || tab.exporting {
            announce("文档正在保存或导出，请稍后再关闭。")
            return
        }
        if tab.chat.busy {
            announce("此文档还在生成回答，请先停止或等它完成。")
            return
        }
        let selected = current === tab
        tab.suspend()
        tabs.remove(at: pos)
        lastClosed = Array((lastClosed.filter { $0 != tab.id } + [tab.id]).suffix(25))
        if selected {
            current = nil
            if tabs.isEmpty { showLibrary() }
            else { switchTo(tabs[min(pos, tabs.count - 1)]) }
        } else { persistTabs() }
    }

    func reopen() {
        while let id = lastClosed.popLast() {
            if let item = index.byID[id] { open(item); return }
        }
    }

    func cycle(_ direction: Int) {
        guard !tabs.isEmpty else { return }
        let i = current.flatMap { tab in tabs.firstIndex { $0 === tab } } ?? -1
        switchTo(tabs[(i + direction + tabs.count) % tabs.count])
    }

    private func persistTabs() {
        setSetting("readingSession", .object([
            "documentIds": .strings(tabs.map(\.id)),
            "activeId": current.map { .string($0.id) } ?? .null,
        ]))
    }

    func stop() {
        releaseInitialReads()
        changeTask?.cancel()
        refreshTask?.cancel()
        hideNotice?.cancel()
        for tab in tabs { tab.suspend() }
    }
}
