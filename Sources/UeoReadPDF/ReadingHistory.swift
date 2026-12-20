import Foundation

struct ReadingRecord: Codable, Identifiable, Equatable {
    let url: URL
    var page: Int
    var count: Int
    var bookmarks: [Int]
    var id: URL { url }
    var title: String { url.deletingPathExtension().lastPathComponent }
    var fraction: Double { count > 0 ? min(1, Double(page + 1) / Double(count)) : 0 }

    mutating func toggleBookmark() {
        if bookmarks.contains(page) { bookmarks.removeAll { $0 == page } }
        else { bookmarks.append(page); bookmarks.sort() }
    }
}

struct ReadingHistory {
    private let defaults: UserDefaults
    private let key = "UeoReadPDF.localHistory.v1"
    private(set) var records: [ReadingRecord]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        records = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([ReadingRecord].self, from: $0) } ?? []
    }

    mutating func open(_ file: URL, count: Int) -> ReadingRecord {
        let url = file.standardizedFileURL
        var record = records.first { $0.url == url } ?? ReadingRecord(url: url, page: 0, count: count, bookmarks: [])
        record.count = count
        record.page = max(0, min(record.page, count - 1))
        record.bookmarks.removeAll { !(0..<count).contains($0) }
        save(record)
        return record
    }

    mutating func save(_ record: ReadingRecord) {
        guard record.url.isFileURL, (0..<record.count).contains(record.page) else { return }
        records.removeAll { $0.id == record.id }
        records.insert(record, at: 0)
        records = Array(records.prefix(50))
        persist()
    }

    mutating func forget(_ url: URL? = nil) {
        if let url { records.removeAll { $0.id == url.standardizedFileURL } }
        else { records.removeAll() }
        persist()
    }

    private func persist() {
        if records.isEmpty { defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: key) }
    }
}
