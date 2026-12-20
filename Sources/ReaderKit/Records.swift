import Foundation

// Readers must round-trip mixed PDF coordinates, EPUB UTF-16 ranges and
// fields contributed by newer workers without rewriting the locator.
typealias Fields = [String: Value]

enum Value: Codable, Hashable, Sendable {
    case object(Fields), array([Value]), string(String), number(Double), bool(Bool), null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let text = try? container.decode(String.self) { self = .string(text) }
        else if let flag = try? container.decode(Bool.self) { self = .bool(flag) }
        else if let number = try? container.decode(Double.self) { self = .number(number) }
        else if let dictionary = try? container.decode(Fields.self) { self = .object(dictionary) }
        else { self = .array(try container.decode([Value].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .object(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        }
    }

    var fields: Fields? { if case let .object(v) = self { return v }; return nil }
    var values: [Value] { if case let .array(v) = self { return v }; return [] }
    var text: String? { if case let .string(v) = self { return v }; return nil }
    var number: Double? { if case let .number(v) = self { return v }; return nil }
    var flag: Bool? { if case let .bool(v) = self { return v }; return nil }
    static func strings(_ values: [String]) -> Self { .array(values.map(Self.string)) }
}

extension Dictionary where Key == String, Value == ReaderKit.Value {
    func text(_ key: String, _ fallback: String = "") -> String { self[key]?.text ?? fallback }
    func number(_ key: String, _ fallback: Double = 0) -> Double { self[key]?.number ?? fallback }
    func int(_ key: String, _ fallback: Int = 0) -> Int { Int(exactly: number(key, Double(fallback))) ?? fallback }
    func flag(_ key: String, _ fallback: Bool = false) -> Bool { self[key]?.flag ?? fallback }
    func fields(_ key: String) -> Fields { self[key]?.fields ?? [:] }
    func rows(_ key: String) -> [Fields] { self[key]?.values.compactMap(\.fields) ?? [] }
    func strings(_ key: String) -> [String] { self[key]?.values.compactMap(\.text) ?? [] }
}

struct Publication: Identifiable, Equatable, Sendable {
    let id: String
    let type: String
    let section: LibrarySection
    let title: String
    let author: String
    let venue: String
    let year: String
    let tags: [String]
    let folders: [String]
    let favorite: Bool
    let status: String
    let progress: Double
    let highlights: Int
    let notes: Int
    let raw: Fields
    let searchIndex: String

    init?(_ fields: Fields) {
        let key = fields.text("id")
        let type = fields.text("type")
        guard ReaderLink.validID(key), ["pdf", "epub"].contains(type),
              let section = LibrarySection(rawValue: fields.text("library")) else { return nil }
        self.id = key
        self.type = type
        self.section = section
        self.raw = fields
        let metadata = fields.fields("metadata")
        title = fields.text("title")
        let authors = metadata.rows("creators").map { person in
            let name = person.text("name")
            return name.isEmpty ? [person.text("given"), person.text("family")].filter { !$0.isEmpty }.joined(separator: " ") : name
        }.filter { !$0.isEmpty }.joined(separator: ", ")
        author = authors.isEmpty ? fields.text("author") : authors
        venue = metadata.text("venue")
        year = String(metadata.text("date").prefix(4))
        tags = fields.strings("tags")
        folders = fields.strings("folders")
        favorite = fields.flag("favorite")
        status = fields.text("readingStatus", "unread")
        progress = min(1, max(0, fields.number("percentage")))
        highlights = fields.int("highlightCount")
        notes = fields.int("noteCount")
        let names = [title, author, venue, year, fields.text("category"), metadata.text("translatedTitle")]
        let identifiers = ["doi", "arxiv", "isbn", "remark"].map { metadata.text($0) }
        searchIndex = (names + identifiers + tags + folders).joined(separator: "\n").lowercased()
    }

    var fileName: String {
        let cleaned = title.components(separatedBy: CharacterSet(charactersIn: "/:\n")).joined(separator: "-")
        return String(cleaned.prefix(90)) + "." + type
    }
    var isBook: Bool { section == .books }
    var subtitle: String { [author, venue, year].filter { !$0.isEmpty }.joined(separator: " · ") }
}

enum LibraryFilter: Hashable {
    case all, recent, favorite, annotated, unfinished, done, processing, unfiled, trash
    case folder(String), tag(String), category(String)

    var name: String {
        switch self {
        case .all: return "全部"
        case .recent: return "最近阅读"
        case .favorite: return "收藏"
        case .annotated: return "有批注"
        case .unfinished: return "未读"
        case .done: return "已读"
        case .processing: return "处理中"
        case .unfiled: return "未分类"
        case .trash: return "回收站"
        case let .folder(name), let .tag(name), let .category(name): return name
        }
    }

    func matches(_ item: Publication, jobs: [String: Fields]) -> Bool {
        switch self {
        case .all, .trash: return true
        case .recent: return !item.raw.text("lastOpenedAt").isEmpty
        case .favorite: return item.favorite
        case .annotated: return item.highlights + item.notes + item.raw.int("openQuestionCount") > 0
        case .unfinished: return item.status == "unread"
        case .done: return item.status == "done"
        case .processing: return ["queued", "running", "waiting"].contains(jobs[item.id]?.text("status") ?? "")
        case .unfiled: return item.folders.isEmpty
        case let .folder(path): return item.folders.contains { $0 == path || $0.hasPrefix(path + "/") }
        case let .tag(tag): return item.tags.contains(tag)
        case let .category(category): return item.raw.text("category") == category
        }
    }
}

enum LibraryOrder: String, CaseIterable {
    case opened = "最近阅读", added = "添加日期", title = "标题", author = "作者", year = "发表年份", progress = "阅读进度"
}

struct LibraryIndex {
    private(set) var all: [Publication] = []
    private(set) var byID: [String: Publication] = [:]
    private(set) var folders: [String: Int] = [:]
    private(set) var tags: [String: Int] = [:]
    private(set) var categories: [String: Int] = [:]
    private(set) var counts: [LibrarySection: Int] = [:]

    init(_ rows: [Publication] = []) {
        for row in rows where byID[row.id] == nil {
            all.append(row)
            byID[row.id] = row
            counts[row.section, default: 0] += 1
            if row.isBook {
                let category = row.raw.text("category")
                if !category.isEmpty { categories[category, default: 0] += 1 }
                continue
            }
            for tag in Set(row.tags) { tags[tag, default: 0] += 1 }
            var ancestors = Set<String>()
            for folder in row.folders {
                var path = ""
                for name in folder.split(separator: "/") {
                    path += (path.isEmpty ? "" : "/") + name
                    ancestors.insert(path)
                }
            }
            for path in ancestors { folders[path, default: 0] += 1 }
        }
    }

    func visible(section: LibrarySection, filter: LibraryFilter, query: String, order: LibraryOrder,
                 ascending: Bool, jobs: [String: Fields], trash: [Publication]) -> [Publication] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        var list = (filter == .trash ? trash : all).filter { item in
            item.section == section && filter.matches(item, jobs: jobs) &&
            terms.allSatisfy { item.searchIndex.contains($0) }
        }
        if filter == .trash { return list }
        if order == .opened && !ascending { return list }
        list.sort { left, right in
            let (a, b) = ascending ? (left, right) : (right, left)
            switch order {
            case .opened: return a.raw.text("lastOpenedAt") < b.raw.text("lastOpenedAt")
            case .added: return a.raw.text("createdAt") < b.raw.text("createdAt")
            case .title: return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case .author: return a.author.localizedStandardCompare(b.author) == .orderedAscending
            case .year: return a.year < b.year
            case .progress: return a.progress < b.progress
            }
        }
        return list
    }
}
