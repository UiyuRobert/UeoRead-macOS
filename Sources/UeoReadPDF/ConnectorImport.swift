import Foundation
import CryptoKit
import CoreGraphics

struct ImportFailure: Error {
    let status: Int
    let message: String
    let pages: Int?
    init(_ status: Int, _ message: String, pages: Int? = nil) {
        self.status = status
        self.message = message
        self.pages = pages
    }
    static let malformed = ImportFailure(400, "收录数据格式无效。")
    static let tooLarge = ImportFailure(413, "文档或网页快照超过大小限制。")
}

// Browser FormData is binary. Keep the PDF as a slice of a disk-backed mapping,
// and interpret only the explicitly named, size-limited text parts as UTF-8.
struct ConnectorForm {
    static let maxBody = 524 * 1024 * 1024
    let pdf: Data
    let metadata: [String: Any]
    let source: String
    let snapshot: String
    let tags: [String]
    let folders: [String]
    let library: String
    let confirmed: Bool

    init(type: String, body: Data) throws {
        let parameters = type.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parameters.first?.lowercased() == "multipart/form-data",
              let value = parameters.dropFirst().first(where: { $0.lowercased().hasPrefix("boundary=") })
        else { throw ImportFailure(415, "需要 multipart/form-data。") }
        let boundary = value.dropFirst(9).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard (1...70).contains(boundary.utf8.count), boundary.utf8.allSatisfy({ (33...126).contains($0) }),
              body.count <= Self.maxBody else { throw ImportFailure.malformed }
        let first = Data(("--" + boundary).utf8)
        let marker = Data(("\r\n--" + boundary).utf8)
        let crlf = Data("\r\n".utf8), gap = Data("\r\n\r\n".utf8)
        guard body.starts(with: first) else { throw ImportFailure.malformed }
        var cursor = body.startIndex + first.count
        var parts = [String: Data]()
        let allowed = ["pdf", "metadata", "sourceUrl", "snapshot", "folders", "tags", "library", "allowLarge"]
        while true {
            if body[cursor...].starts(with: [45, 45]) {
                let tail = body[(cursor + 2)...]
                guard tail.isEmpty || tail == crlf else { throw ImportFailure.malformed }
                break
            }
            guard body[cursor...].starts(with: crlf) else { throw ImportFailure.malformed }
            cursor += 2
            guard let end = body.range(of: gap, in: cursor..<min(cursor + 8192, body.endIndex)),
                  let headers = String(data: body[cursor..<end.lowerBound], encoding: .utf8),
                  let line = headers.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("content-disposition: form-data;") }),
                  let nameValue = line.components(separatedBy: ";").map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { $0.hasPrefix("name=\"") && $0.hasSuffix("\"") })
            else { throw ImportFailure.malformed }
            let name = String(nameValue.dropFirst(6).dropLast())
            guard allowed.contains(name), parts[name] == nil else { throw ImportFailure.malformed }
            let start = end.upperBound
            var search = start
            while true {
                guard let next = body.range(of: marker, in: search..<body.endIndex) else { throw ImportFailure.malformed }
                let after = body[next.upperBound...]
                if after.starts(with: crlf) || after.starts(with: [45, 45]) {
                    let limit = name == "pdf" ? 512 << 20 : name == "snapshot" ? 10 << 20 : name == "metadata" ? 1 << 20 : 65536
                    guard next.lowerBound - start <= limit else { throw ImportFailure.tooLarge }
                    parts[name] = body[start..<next.lowerBound]
                    cursor = next.upperBound
                    break
                }
                search = next.upperBound
            }
        }
        func text(_ key: String) throws -> String {
            guard let data = parts[key] else { return "" }
            guard let result = String(data: data, encoding: .utf8) else { throw ImportFailure.malformed }
            return result
        }
        func labels(_ key: String) throws -> [String] {
            guard let data = parts[key] else { return [] }
            guard let values = try? JSONDecoder().decode([String].self, from: data), values.count <= 100,
                  values.allSatisfy({ $0.utf8.count <= 512 }) else { throw ImportFailure.malformed }
            return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        guard let file = parts["pdf"], file.prefix(1024).range(of: Data("%PDF-".utf8)) != nil else {
            throw ImportFailure(422, "未收到有效的 PDF。")
        }
        guard let raw = parts["metadata"], let meta = try? JSONSerialization.jsonObject(with: raw) as? [String: Any]
        else { throw ImportFailure.malformed }
        let location = try text("library")
        guard ["", "books", "papers"].contains(location) else { throw ImportFailure.malformed }
        library = location.isEmpty ? "papers" : location
        confirmed = try text("allowLarge") == "1"
        tags = try labels("tags")
        folders = try labels("folders")
        metadata = meta
        pdf = file
        snapshot = try text("snapshot")
        // A signed download URL can include private query parameters.
        let rawURL = try text("sourceUrl")
        guard rawURL.utf8.count <= 8192, var url = URLComponents(string: rawURL),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { throw ImportFailure.malformed }
        url.query = nil
        url.fragment = nil
        source = url.string ?? ""
    }
}

struct SavedPaper: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let authors: [String]
    let published: String
    let venue: String
    let doi: String
    let abstract: String
    let source: String
    let pages: Int
    let library: String
    let date: Date
    var tags: [String]
    var folders: [String]

    var fileName: String {
        let unsafe = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.illegalCharacters)
        var clean = title.components(separatedBy: unsafe).joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        while clean.utf8.count > 190 { clean.removeLast() }
        return (clean.isEmpty ? "Document" : clean) + ".pdf"
    }

    func matches(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || ([title, venue, doi, published] + authors + tags + folders)
            .contains { $0.localizedCaseInsensitiveContains(term) }
    }
}

// One serial queue owns the library and commits a new import by a single directory rename.
final class ConnectorStore {
    let root: URL
    private let fm = FileManager.default
    private(set) var papers = [SavedPaper]()
    init(root: URL) { self.root = root }

    func directory(_ paper: SavedPaper) -> URL { root.appendingPathComponent(paper.id, isDirectory: true) }
    func file(_ paper: SavedPaper) -> URL { directory(paper).appendingPathComponent(paper.fileName) }
    func snapshot(_ paper: SavedPaper) -> URL { directory(paper).appendingPathComponent("snapshot.txt") }

    func load() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let contents = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])
        papers = contents.compactMap { folder in
            let key = folder.lastPathComponent
            guard key.utf8.count == 64, key.allSatisfy(\.isHexDigit),
                  (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  let bytes = try? Data(contentsOf: folder.appendingPathComponent("record.json")),
                  let paper = try? JSONDecoder().decode(SavedPaper.self, from: bytes), key == paper.id,
                  fm.fileExists(atPath: file(paper).path) else { return nil }
            return paper
        }.sorted { $0.date > $1.date }
    }

    func trash(_ record: SavedPaper) throws {
        guard let index = papers.firstIndex(of: record) else { throw CocoaError(.fileNoSuchFile) }
        try fm.trashItem(at: directory(record), resultingItemURL: nil)
        papers.remove(at: index)
    }

    static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.lowercased()).inserted }
    }

    func labels() -> [String: [String]] {
        ["tags": Self.unique(papers.flatMap(\.tags)).sorted(),
         "folders": Self.unique(papers.flatMap(\.folders)).sorted()]
    }

    func save(_ form: ConnectorForm) throws -> (paper: SavedPaper, duplicate: Bool) {
        let key = SHA256.hash(data: form.pdf).map { String(format: "%02x", $0) }.joined()
        // Recover a record whose PDF was moved outside the app since the last launch.
        let prior = root.appendingPathComponent(key).appendingPathComponent("record.json")
        let index = papers.firstIndex(where: { $0.id == key })
        let previous = index.map { papers[$0] } ?? (try? JSONDecoder().decode(SavedPaper.self, from: Data(contentsOf: prior)))
        if var paper = previous, paper.id == key {
            guard (try directory(paper).resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == false
            else { throw CocoaError(.fileWriteNoPermission) }
            let folder = directory(paper)
            if !fm.fileExists(atPath: file(paper).path) { try form.pdf.write(to: file(paper), options: .atomic) }
            paper.tags = Self.unique(paper.tags + form.tags)
            paper.folders = Self.unique(paper.folders + form.folders)
            try saveSnapshot(form.snapshot, in: folder)
            try write(paper, in: folder)
            if let index { papers[index] = paper } else { papers.insert(paper, at: 0) }
            return (paper, true)
        }
        let stage = root.appendingPathComponent(".new-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let temp = stage.appendingPathComponent(".incoming")
        try form.pdf.write(to: temp, options: .withoutOverwriting)
        guard let document = CGPDFDocument(temp as CFURL), document.isUnlocked, document.numberOfPages > 0,
              document.page(at: 1) != nil else { throw ImportFailure(422, "无法读取 PDF，请确认文件完整且未加密。") }
        let count = document.numberOfPages
        if count > 150 && form.library == "papers" && !form.confirmed {
            throw ImportFailure(409, "请选择收录位置。", pages: count)
        }
        func field(_ name: String, _ max: Int = 500) -> String {
            let value = (form.metadata[name] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return String(value.prefix(max))
        }
        let creators = form.metadata["creators"] as? [[String: Any]] ?? []
        let authors = creators.prefix(150).compactMap { person -> String? in
            let name = (person["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : String(name.prefix(180))
        }
        let title = field("title", 300)
        let paper = SavedPaper(id: key, title: title.isEmpty ? "PDF " + String(key.prefix(8)) : title,
                               authors: authors, published: field("date", 60), venue: field("venue"),
                               doi: field("doi"), abstract: field("abstract", 20000), source: form.source,
                               pages: count, library: form.library, date: Date(),
                               tags: Self.unique(form.tags), folders: Self.unique(form.folders))
        if temp.lastPathComponent != paper.fileName { try fm.moveItem(at: temp, to: stage.appendingPathComponent(paper.fileName)) }
        try saveSnapshot(form.snapshot, in: stage)
        try write(paper, in: stage)
        try fm.moveItem(at: stage, to: directory(paper))
        papers.insert(paper, at: 0)
        return (paper, false)
    }

    private func write(_ paper: SavedPaper, in dir: URL) throws {
        try JSONEncoder().encode(paper).write(to: dir.appendingPathComponent("record.json"), options: .atomic)
    }

    private func saveSnapshot(_ html: String, in dir: URL) throws {
        let destination = dir.appendingPathComponent("snapshot.txt")
        guard !html.isEmpty, !fm.fileExists(atPath: destination.path) else { return }
        let plain = SnapshotText.extract(html)
        if !plain.isEmpty { try Data(plain.utf8).write(to: destination, options: .atomic) }
    }
}

// Convert a page capture to passive text. Never instantiate a web view, evaluate markup,
// retain embedded image URLs, or make a request to the captured site.
enum SnapshotText {
    static func extract(_ html: String) -> String {
        let omitted: Set<String> = ["script", "style", "iframe", "template", "noscript", "svg", "object", "form", "head"]
        let blocks: Set<String> = ["p", "div", "br", "li", "tr", "section", "h1", "h2", "h3", "h4", "h5", "h6", "article"]
        var hidden: String?
        var output = ""
        var rest = html[...]
        while !rest.isEmpty {
            let text = rest.prefix { $0 != "<" }
            if hidden == nil { output.append(contentsOf: text) }
            rest = rest[text.endIndex...]
            guard let end = rest.firstIndex(of: ">") else { break }
            let tag = rest.dropFirst().prefix(while: { $0 != ">" && !$0.isWhitespace }).prefix(24).lowercased()
            if let name = hidden {
                if tag == "/" + name { hidden = nil }
            } else if omitted.contains(tag) { hidden = tag }
            else if blocks.contains(tag) { output.append("\n") }
            else if tag == "td" || tag == "th" { output.append(" ") }
            rest = rest[rest.index(after: end)...]
        }
        for (key, value) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            output = output.replacingOccurrences(of: key, with: value)
        }
        return output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
