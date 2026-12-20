import AppKit
import Foundation

extension DocumentSurface {
    /// Transfer bounded slices so a long PDF doesn't cross WebKit's IPC boundary
    /// as a single large base64 string. Publish the file only after every slice.
    func exportAnnotated(to url: URL) async throws {
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".ueoread-" + UUID().uuidString)
        guard fm.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw ReaderFailure("无法在导出位置创建临时文件。")
        }
        defer {
            try? fm.removeItem(at: tmp)
            perform("releasePDF")
        }
        let value = try await call("exportPDF")
        guard let count = value.number.flatMap(Int.init(exactly:)), count > 4 else {
            throw ReaderFailure("未能生成带批注 PDF。")
        }
        let file = try FileHandle(forWritingTo: tmp)
        do {
            var offset = 0
            while offset < count {
                try Task.checkCancellation()
                let chunk = try await call("pdfChunk", ["offset": .number(Double(offset))])
                guard let text = chunk.text, let bytes = Data(base64Encoded: text),
                      bytes.count == min(512 * 1024, count - offset) else {
                    throw ReaderFailure("导出的文件不完整。")
                }
                try file.write(contentsOf: bytes)
                offset += bytes.count
            }
            try file.close()
        } catch {
            try? file.close()
            throw error
        }
        try Task.checkCancellation()
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: url)
        }
    }
}

extension ReadingTab {
    func export(annotated: Bool, includeImages: Bool = true) {
        guard !exporting, let model, let surface else { return }
        let panel = NSSavePanel()
        let base = (document.fileName as NSString).deletingPathExtension
        panel.nameFieldStringValue = base + (annotated ? "-批注.pdf" : includeImages ? "-译文.zip" : "-译文.md")
        panel.canCreateDirectories = true
        panel.begin { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            self.exporting = true
            self.exportTask = model.run {
                defer { self.exporting = false; self.exportTask = nil }
                let source = try LibraryPaths.documentFile(in: model.library, id: self.id, type: self.document.type)
                guard source.standardizedFileURL != url.resolvingSymlinksInPath().standardizedFileURL else {
                    throw ReaderFailure("请另选导出位置，保留书库原件。")
                }
                try await model.saves.flush()
                if annotated {
                    try await surface.exportAnnotated(to: url)
                } else {
                    let format = includeImages ? "zip" : "markdown"
                    let path = "/api/documents/\(self.id)/translations/export?format=\(format)&annotations=1"
                    try await self.api.download(path, to: url)
                }
                model.announce("已导出 \(url.lastPathComponent)")
            }
        }
    }
}
