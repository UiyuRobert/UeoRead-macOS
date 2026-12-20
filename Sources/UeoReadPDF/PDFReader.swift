import AppKit
import PDFKit
import SwiftUI

struct Chapter: Identifiable {
    let id: String
    let label: String
    let page: Int?
    let destination: PDFDestination?
    let children: [Chapter]?

    static func list(_ document: PDFDocument) -> [Chapter] {
        guard let root = document.outlineRoot else { return [] }
        // Limit work for corrupt or cyclic PDF outlines.
        var remaining = 10000
        func visit(_ node: PDFOutline, _ path: String, _ depth: Int) -> [Chapter] {
            guard depth < 32 else { return [] }
            var result = [Chapter]()
            for index in 0..<min(node.numberOfChildren, remaining) {
                guard remaining > 0 else { break }
                remaining -= 1
                guard let child = node.child(at: index) else { continue }
                let id = path + "." + String(index)
                let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                let page = destination?.page.map { document.index(for: $0) }
                let nested = visit(child, id, depth + 1)
                let name = child.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                result.append(Chapter(id: id, label: name.isEmpty ? "未命名章节" : name,
                                      page: page.flatMap { (0..<document.pageCount).contains($0) ? $0 : nil },
                                      destination: destination, children: nested.isEmpty ? nil : nested))
            }
            return result
        }
        return visit(root, "", 0)
    }
}

struct Match: Identifiable {
    let id: Int
    let page: Int
    let text: String
    let selection: PDFSelection
}

enum Panel: String, CaseIterable {
    case outline = "目录", pages = "缩略图", bookmarks = "书签"
}

// A separate delegate identifies each request, including callbacks queued before cancellation.
private final class SearchDelegate: NSObject, PDFDocumentDelegate {
    weak var owner: PDFReader?
    func didMatchString(_ match: PDFSelection) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            owner?.receive(match, from: self)
        }
    }
    func documentDidEndDocumentFind(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            owner?.finish(self)
        }
    }
}

@MainActor
final class PDFReader: NSObject, ObservableObject, PDFViewDelegate {
    let view = PDFView()
    @Published private(set) var current: ReadingRecord?
    @Published private(set) var history: ReadingHistory
    @Published private(set) var chapters: [Chapter] = []
    @Published var panel: Panel = .outline
    @Published private(set) var zoom = 100
    @Published var alert: String?
    @Published var searching = false
    @Published var query = ""
    @Published private(set) var matches: [Match] = []
    @Published private(set) var finding = false
    @Published private(set) var selected: Int?
    @Published var focusRequest = 0
    private var pendingSearch: Task<Void, Never>?
    private var delegate: SearchDelegate?
    @Published private(set) var limited = false
    private var restoring = false
    private var generation = 0
    private var scope: URL?

    init(history: ReadingHistory = ReadingHistory()) {
        self.history = history
        super.init()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.backgroundColor = .underPageBackgroundColor
        view.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: view)
        NotificationCenter.default.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: view)
    }

    func chooseFile() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.pdf]
        picker.allowsMultipleSelection = false
        picker.canChooseDirectories = false
        if picker.runModal() == .OK, let file = picker.url { open(file) }
    }

    func open(_ url: URL) {
        guard url.isFileURL else { alert = "请打开本机 PDF 文件。"; return }
        let access = url.startAccessingSecurityScopedResource()
        var keep = false
        defer { if access && !keep { url.stopAccessingSecurityScopedResource() } }
        guard let document = PDFDocument(url: url) else {
            alert = "无法读取「\(url.lastPathComponent)」。请检查文件位置、访问权限及 PDF 格式。"
            return
        }
        if document.isLocked {
            let prompt = NSAlert()
            prompt.messageText = "输入密码以打开 PDF"
            prompt.informativeText = url.lastPathComponent
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            prompt.accessoryView = field
            prompt.addButton(withTitle: "打开")
            prompt.addButton(withTitle: "取消")
            prompt.window.initialFirstResponder = field
            guard prompt.runModal() == .alertFirstButtonReturn else { return }
            guard document.unlock(withPassword: field.stringValue) else { alert = "PDF 密码不正确。"; return }
        }
        guard document.pageCount > 0 else { alert = "这份 PDF 没有可阅读的页面。"; return }
        close()
        keep = access
        scope = access ? url : nil
        let record = history.open(url, count: document.pageCount)
        current = record
        chapters = Chapter.list(document)
        panel = chapters.isEmpty ? .pages : .outline
        restoring = true
        view.document = document
        view.autoScales = true
        let ticket = generation
        // Defer the initial scroll until the window's split view has laid out PDFKit.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == ticket else { return }
            self.view.layoutSubtreeIfNeeded()
            self.go(record.page)
            self.scaleChanged()
            self.restoring = false
        }
    }

    func close() {
        generation += 1
        restoring = false
        stopSearch()
        view.document?.delegate = nil
        view.document = nil
        current = nil
        chapters = []
        scope?.stopAccessingSecurityScopedResource()
        scope = nil
    }

    func forget(_ url: URL? = nil) { history.forget(url) }

    func go(_ page: Int) {
        guard let document = view.document, (0..<document.pageCount).contains(page),
              let target = document.page(at: page) else { return }
        view.go(to: target)
        remember(page)
    }

    func go(_ chapter: Chapter) {
        guard let dest = chapter.destination, let index = chapter.page else { return }
        view.go(to: dest)
        remember(index)
    }

    private func remember(_ page: Int) {
        guard var record = current, record.page != page, (0..<record.count).contains(page) else { return }
        record.page = page
        current = record
        history.save(record)
    }

    func bookmark() {
        guard var record = current else { return }
        record.toggleBookmark()
        current = record
        history.save(record)
    }

    @objc private func pageChanged() {
        guard !restoring, let document = view.document, let page = view.currentPage else { return }
        remember(document.index(for: page))
    }

    @objc private func scaleChanged() { zoom = Int((view.scaleFactor * 100).rounded()) }

    func showSearch() {
        guard current != nil else { return }
        searching = true
        focusRequest += 1
    }

    func stopSearch() {
        searching = false
        query = ""
        resetMatches()
    }

    private func resetMatches() {
        pendingSearch?.cancel()
        pendingSearch = nil
        delegate = nil
        view.document?.delegate = nil
        limited = false
        if view.document?.isFinding == true { view.document?.cancelFindString() }
        finding = false
        matches = []
        selected = nil
        view.clearSelection()
        view.highlightedSelections = nil
    }

    func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        resetMatches()
        guard searching, !text.isEmpty, let document = view.document else { return }
        finding = true
        pendingSearch = Task { [weak self, weak document] in
            do {
                try await Task.sleep(for: .milliseconds(220))
                while document?.isFinding == true { try await Task.sleep(for: .milliseconds(30)) }
            } catch { return }
            guard let self, let document, self.view.document === document, !Task.isCancelled else { return }
            let handler = SearchDelegate()
            handler.owner = self
            self.delegate = handler
            document.delegate = handler
            document.beginFindString(text, withOptions: .caseInsensitive)
        }
    }

    fileprivate func receive(_ instance: PDFSelection, from request: SearchDelegate) {
        guard delegate === request, let doc = view.document, let page = instance.pages.first, page.document === doc else { return }
        guard matches.count < 2000 else {
            limited = true
            finish(request)
            doc.cancelFindString()
            return
        }
        let hit = Match(id: matches.count, page: doc.index(for: page), text: Self.excerpt(instance), selection: instance)
        matches.append(hit)
        if hit.id == 0 { select(0) }
    }

    static func excerpt(_ selection: PDFSelection) -> String {
        let context = selection.copy() as? PDFSelection
        context?.extendForLineBoundaries()
        return String((context?.string ?? selection.string ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(180))
    }

    fileprivate func finish(_ request: SearchDelegate) {
        guard delegate === request else { return }
        delegate = nil
        view.document?.delegate = nil
        finding = false
    }

    func step(_ direction: Int) {
        guard !matches.isEmpty else { return }
        select(((selected ?? 0) + direction + matches.count) % matches.count)
    }

    func select(_ index: Int) {
        guard matches.indices.contains(index) else { return }
        let result = matches[index]
        selected = index
        result.selection.color = .systemYellow.withAlphaComponent(0.55)
        view.highlightedSelections = [result.selection]
        view.go(to: result.selection)
        remember(result.page)
    }

    nonisolated func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        DispatchQueue.main.async { [weak self] in self?.confirmLink(url) }
    }

    private func confirmLink(_ url: URL) {
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), let host = url.host else { return }
        let message = NSAlert()
        message.messageText = "在浏览器中打开链接？"
        message.informativeText = host
        message.addButton(withTitle: "打开")
        message.addButton(withTitle: "取消")
        if message.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
    }
}
