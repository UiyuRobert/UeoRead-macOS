import AppKit
import UniformTypeIdentifiers

extension LibraryModel {
    func chooseFiles() {
        let destination = section
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = destination == .papers ? [.pdf] : [.pdf, UTType(filenameExtension: "epub") ?? .epub]
        panel.directoryURL = paths.importDirectory(for: destination)
        panel.prompt = "导入"
        panel.message = destination == .papers ? "选择 PDF 论文" : "选择 PDF 或 EPUB 图书"
        let folder = currentFolder
        panel.begin { [weak self] response in
            guard let self, response == .OK else { return }
            if let url = panel.urls.first { try? self.paths.remember(url, in: destination) }
            self.importFiles(panel.urls, into: destination, folder: folder)
        }
    }

    var currentFolder: String {
        if case let .folder(value) = filter { return value }
        return ""
    }

    func importFiles(_ files: [URL], into section: LibrarySection? = nil, folder: String = "",
                     confirmed: Bool = false, openFirst: Bool = false) {
        guard !files.isEmpty else { return }
        guard importProgress == nil else { problem = "正在导入，请稍后再试。"; return }
        importProgress = "准备导入…"
        run {
            defer { self.importProgress = nil }
            var added = [Publication](), errors = [String]()
            for (index, url) in files.enumerated() {
                self.importProgress = "正在导入 \(index + 1) / \(files.count)"
                let destination = section ?? (url.pathExtension.lowercased() == "pdf" ? .papers : .books)
                do {
                    switch try await self.api.importFile(url, section: destination,
                                                        folder: destination == .papers ? folder : "",
                                                        confirmed: confirmed) {
                    case let .added(item): added.append(item)
                    case let .confirmation(item): self.pendingLarge.append(item)
                    }
                } catch { errors.append(url.lastPathComponent + "  " + error.localizedDescription) }
            }
            try await self.refresh()
            if let first = added.first {
                if self.section != first.section || self.filter == .trash { self.select(first.section) }
                self.selected = [first.id]
                if openFirst { self.open(first) }
                self.announce("已处理 \(added.count) 份文档")
            }
            if !errors.isEmpty { self.problem = errors.prefix(6).joined(separator: "\n") }
        }
    }

    func confirmLarge(_ destination: LibrarySection?) {
        let pending = pendingLarge
        pendingLarge = []
        guard let destination else { return }
        importFiles(pending.map(\.file), into: destination, folder: pending.first?.folder ?? "", confirmed: true)
    }

    func reveal(_ doc: Publication, open: Bool = false) {
        do {
            let file = try LibraryPaths.documentFile(in: library, id: doc.id, type: doc.type)
            if open {
                // Avoid reimporting our own file when UeoRead is the default viewer.
                if let app = NSWorkspace.shared.urlForApplication(toOpen: file),
                   Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                } else { NSWorkspace.shared.open(file) }
            } else { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        } catch { problem = error.localizedDescription }
    }

    func exportOriginal(_ doc: Publication) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = doc.fileName
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            self.run {
                let source = try LibraryPaths.documentFile(in: self.library, id: doc.id, type: doc.type)
                guard source.standardizedFileURL != url.standardizedFileURL else { return }
                try await Task.detached(priority: .userInitiated) {
                    let fm = FileManager.default
                    let temp = url.deletingLastPathComponent().appendingPathComponent(".UeoRead-" + UUID().uuidString)
                    try fm.copyItem(at: source, to: temp)
                    defer { try? fm.removeItem(at: temp) }
                    if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: temp) }
                    else { try fm.moveItem(at: temp, to: url) }
                }.value
                self.announce("原文件已导出")
            }
        }
    }

    func copyLink(_ doc: Publication, page: Int? = nil, annotation: String? = nil) {
        var value = "neoread://open?id=" + doc.id
        if let page, page > 0 { value += "&page=\(page)" }
        if let annotation, ReaderLink.validID(annotation) { value += "&annotation=" + annotation }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        announce("阅读链接已复制")
    }

    func follow(_ link: ReaderLink) {
        run {
            if self.index.byID[link.id] == nil { try await self.refresh() }
            guard let doc = self.index.byID[link.id] else { throw ReaderFailure("未在当前书库中找到此文档。") }
            var destination: Fields?
            if let id = link.annotation {
                let items = try await self.api.get("/api/documents/\(doc.id)/annotations", as: [Fields].self)
                destination = items.first { $0.text("id") == id }?.fields("location")
            }
            if destination == nil, let page = link.page, doc.type == "pdf" {
                destination = ["type": .string("pdf"), "page": .number(Double(page))]
            }
            if self.section != doc.section { self.select(doc.section) }
            self.open(doc, target: destination)
        }
    }

    func update(_ doc: Publication, fields: Fields, finishEditing: Bool = false) {
        run {
            _ = try await self.api.patch(doc.id, fields)
            if finishEditing { self.editing = nil }
            try await self.refresh()
        }
    }

    func changeTrash(_ items: [Publication], restore: Bool) {
        run {
            try await self.saves.flush()
            for doc in items {
                _ = try await self.api.data("/api/documents/\(doc.id)/" + (restore ? "restore" : "trash"), method: "POST")
            }
            self.selected.removeAll()
            try await self.refresh()
            self.announce(restore ? "已恢复 \(items.count) 份文档" : "已将 \(items.count) 份文档移到回收站")
        }
    }

    func lookup(_ doc: Publication) {
        run {
            _ = try await self.api.data("/api/documents/\(doc.id)/metadata/lookup", method: "POST")
            try await self.refresh()
            self.announce("已请求补全文献信息")
        }
    }
}
