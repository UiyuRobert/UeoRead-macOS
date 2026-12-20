import Foundation

struct LargePaper: Identifiable {
    let id = UUID()
    let file: URL
    let pages: Int
    let folder: String
}

enum ImportResult {
    case added(Publication)
    case confirmation(LargePaper)
}

extension LocalAPI {
    /// Keep the upload off the main actor. Multipart form data is streamed to
    /// a private, temporary file so a large PDF never needs a second RAM copy.
    func importFile(_ file: URL, section: LibrarySection, folder: String = "",
                    confirmed: Bool = false) async throws -> ImportResult {
        guard section.accepts(file), section == .papers || folder.isEmpty else {
            throw ReaderFailure(section == .papers ? "论文库只支持 PDF。" : "请选择 PDF 或 EPUB 文件。")
        }
        var values = ["library": section.rawValue]
        if confirmed { values["allowLarge"] = "1" }
        if !folder.isEmpty { values["folder"] = folder }
        let (data, response) = try await multipart(file, to: "/api/documents", values: values)
        let fields = try JSONDecoder().decode(Fields.self, from: data)
        if (200...299).contains(response.statusCode), let publication = Publication(fields) {
            return .added(publication)
        }
        if fields.text("code") == "large-paper", !confirmed {
            return .confirmation(LargePaper(file: file, pages: fields.int("pages"), folder: folder))
        }
        throw ReaderFailure(fields.text("error", "无法导入所选文件。"))
    }

    func attach(_ file: URL, document: String) async throws -> Fields {
        guard ReaderLink.validID(document) else { throw ReaderFailure("文档编号无效。") }
        let result = try await multipart(file, to: "/api/documents/\(document)/attachments", values: [:])
        return try JSONDecoder().decode(Fields.self, from: Self.check(result))
    }

    private func multipart(_ file: URL, to path: String, values: [String: String]) async throws -> (Data, HTTPURLResponse) {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let metadata = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard metadata.isRegularFile == true, let size = metadata.fileSize,
              size > 0, size <= 512 * 1024 * 1024 else {
            throw ReaderFailure("原文件为空、无法读取或超过 512 MB。")
        }
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("UeoRead-import-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tmp) }
        let body = tmp.appendingPathComponent("upload")
        guard fm.createFile(atPath: body.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw ReaderFailure("无法创建临时导入文件。")
        }
        let boundary = "UeoRead-" + UUID().uuidString
        do {
            let output = try FileHandle(forWritingTo: body)
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close(); try? output.close() }
            func line(_ value: String) throws {
                try output.write(contentsOf: Data((value + "\r\n").utf8))
            }
            func field(_ name: String, _ value: String) throws {
                try line("--" + boundary)
                try line("Content-Disposition: form-data; name=\"\(name)\"\r\n")
                try line(value)
            }
            for (name, value) in values { try field(name, value) }
            try line("--" + boundary)
            let safeName = file.lastPathComponent.components(separatedBy: CharacterSet(charactersIn: "\"\\\r\n")).joined(separator: "_")
            try line("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"")
            try line("Content-Type: application/octet-stream\r\n")
            var copied = 0
            while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                copied += chunk.count
                guard copied <= size else { throw ReaderFailure("导入期间原文件发生变化，请重试。") }
                try output.write(contentsOf: chunk)
            }
            guard copied == size else { throw ReaderFailure("原文件读取不完整。") }
            try line("\r\n--" + boundary + "--")
        }
        try Task.checkCancellation()
        return try await upload(path: path, file: body, contentType: "multipart/form-data; boundary=" + boundary)
    }

    func documents() async throws -> LibraryIndex {
        let rows = try await get("/api/documents", as: [Fields].self)
        let docs = rows.compactMap(Publication.init)
        guard docs.count == rows.count else { throw ReaderFailure("部分文档数据无效，已保留上次的书库列表。") }
        return LibraryIndex(docs)
    }

    func patch(_ id: String, _ fields: Fields) async throws -> Publication {
        guard ReaderLink.validID(id) else { throw ReaderFailure("无效的文档编号。") }
        let reply = try await send("/api/documents/" + id, fields, method: "PATCH")
        guard let result = Publication(try JSONDecoder().decode(Fields.self, from: reply)) else {
            throw ReaderFailure("无法确认文档的最新状态。")
        }
        return result
    }
}
