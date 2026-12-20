import Foundation

struct ReaderFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum LibrarySection: String, Codable {
    case books, papers

    func accepts(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return url.isFileURL && (ext == "pdf" || (self == .books && ext == "epub"))
    }
}

struct LibraryPaths {
    let profile: URL
    let resources: URL
    var logs: URL { profile.appendingPathComponent("logs", isDirectory: true) }
    var server: URL { resources.appendingPathComponent("bin/neoread-server") }
    var node: URL { resources.appendingPathComponent("bin/node") }
    var web: URL { resources.appendingPathComponent("web", isDirectory: true) }
    var defaultLibrary: URL { profile.appendingPathComponent("library", isDirectory: true) }

    static func installed() throws -> Self {
        guard let resources = Bundle.main.resourceURL else {
            throw ReaderFailure("找不到应用资源。")
        }
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        // UeoRead and its predecessor share the same library and preferences.
        return Self(profile: support.appendingPathComponent("NeoRead", isDirectory: true), resources: resources)
    }

    func read<T: Decodable>(_ type: T.Type, name: String, limit: Int = 64 * 1024) throws -> T? {
        let file = profile.appendingPathComponent(name)
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let bytes = try handle.read(upToCount: limit + 1) ?? Data()
            guard bytes.count <= limit else { throw ReaderFailure("本机配置文件过大。") }
            return try JSONDecoder().decode(T.self, from: bytes)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return nil
        }
    }

    func write<T: Encodable>(_ value: T, name: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: profile, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = profile.appendingPathComponent(name)
        let data = try JSONEncoder().encode(value)
        try data.write(to: file, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    func library() throws -> URL {
        guard let saved = try read([String: String].self, name: "library-location.json") else {
            return defaultLibrary
        }
        guard let directory = saved["directory"], directory.hasPrefix("/"),
              !directory.contains("?"), !directory.contains("\0") else {
            throw ReaderFailure("保存的书库位置无效，请检查书库目录。")
        }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        let fm = FileManager.default
        let files = ["neoread.sqlite", "reader.sqlite"].map { url.appendingPathComponent($0) }
        guard fm.isReadableFile(atPath: directory), fm.isWritableFile(atPath: directory),
              let file = files.first(where: { fm.fileExists(atPath: $0.path) }),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              fm.isReadableFile(atPath: file.path), fm.isWritableFile(atPath: file.path) else {
            // Never silently create a new library when removable storage goes away.
            throw ReaderFailure("已设置的书库无法访问。请接入存储设备或重新选择书库。")
        }
        return url
    }

    func remember(_ file: URL, in section: LibrarySection) throws {
        var directories = (try? read([String: String].self, name: "import-directories.json")) ?? [:]
        directories[section.rawValue] = file.deletingLastPathComponent().path
        try write(directories, name: "import-directories.json")
    }

    func importDirectory(for section: LibrarySection) -> URL? {
        guard let directories = try? read([String: String].self, name: "import-directories.json"),
              let path = directories[section.rawValue], path.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? url : nil
    }

    static func documentFile(in library: URL, id: String, type: String) throws -> URL {
        guard ReaderLink.validID(id), type == "pdf" || type == "epub" else {
            throw ReaderFailure("文档编号或类型无效。")
        }
        let base = library.resolvingSymlinksInPath()
        let url = base.appendingPathComponent(type == "pdf" ? "papers" : "books")
            .appendingPathComponent(id + "." + type)
        guard url.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw ReaderFailure("未找到书库中的原文件。")
        }
        return url
    }
}

struct ReaderLink: Codable, Equatable {
    let id: String
    let annotation: String?
    let page: Int?

    static func validID(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "neoread",
              (parts.host?.lowercased() == "open" || (parts.host == nil && parts.path == "open")),
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        func value(_ key: String) -> String? { parts.queryItems?.first { $0.name == key }?.value }
        guard let document = value("id"), Self.validID(document) else { return nil }
        id = document
        annotation = value("annotation").flatMap { Self.validID($0) ? $0 : nil }
        page = value("page").flatMap(Int.init).flatMap { (1..<100_000).contains($0) ? $0 : nil }
    }
}
