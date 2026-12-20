import Foundation

enum ModelUse: String, CaseIterable, Identifiable {
    case chat, translation, vision
    var id: Self { self }
    var field: String {
        switch self {
        case .chat: "models"
        case .translation: "translationModels"
        case .vision: "visionModels"
        }
    }
    var title: String {
        switch self {
        case .chat: "对话"
        case .translation: "翻译"
        case .vision: "图片"
        }
    }

    static func available(for provider: String) -> [Self] {
        provider == "api" ? allCases : [.chat, .translation]
    }
}

struct CatalogModel: Identifiable, Equatable {
    let id: String
    let name: String
    let aliases: [String]
    let recommended: [String]
    let context: Int
    let capability: Fields
    let custom: Bool

    init?(_ row: Fields) {
        let key = row.text("id").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        id = key
        let label = row.text("name").trimmingCharacters(in: .whitespacesAndNewlines)
        name = label.isEmpty ? key : label
        aliases = row.strings("aliases")
        recommended = row.strings("recommendedFor")
        context = row.int("contextWindow")
        capability = row.fields("capability")
        custom = row.flag("custom")
    }

    static func catalog(_ rows: [Fields]) -> [Self] {
        var seen = Set<String>()
        return rows.compactMap(Self.init).filter { seen.insert($0.id).inserted }
    }

    func matches(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || ([name, id] + aliases).contains { $0.localizedCaseInsensitiveContains(term) }
    }

    func status(for use: ModelUse) -> String {
        if capability.isEmpty { return "未检测" }
        if !capability.flag("text") { return "文本未通过" }
        if use != .vision { return "文本可用" }
        if capability.flag("vision") { return "识图可用" }
        return capability.flag("pendingVision") ? "待检测图片" : "识图未通过"
    }

    static func resolvedID(_ use: ModelUse, config: Fields, models: [Self]) -> String {
        let value = config.fields(use.field).text(config.text("primary"))
        if !value.isEmpty { return value }
        return models.first { $0.recommended.contains(use.rawValue) }?.id ?? ""
    }
}

// Only a saved endpoint may be queried. Credentials never participate in view identity.
struct CatalogSource: Equatable {
    let provider: String
    let profileID: String
    let url: String
    let proto: String

    init?(provider: String, profile: Fields, saved: Fields, hasDraftKey: Bool, installed: Bool) {
        guard ["api", "codex", "claude", "kimi"].contains(provider) else { return nil }
        self.provider = provider
        if provider == "api" {
            guard !hasDraftKey, !profile.text("url").isEmpty, !profile.text("id").isEmpty,
                  ["id", "url", "protocol"].allSatisfy({ profile.text($0) == saved.text($0) }) else { return nil }
            profileID = profile.text("id")
            url = profile.text("url")
            proto = profile.text("protocol")
        } else {
            guard installed else { return nil }
            profileID = ""
            url = ""
            proto = ""
        }
    }

    func path(reload: Bool) -> String {
        "/api/ai/models?provider=" + provider + (reload ? "&reload=true" : "&refresh=true")
    }

    func probePath(capability: String, model: String) -> String? {
        guard ["text", "vision", "tools"].contains(capability) else { return nil }
        let path = "/api/ai/test/" + provider + "?capability=" + capability
        if provider != "api" { return capability == "tools" ? nil : path }
        guard !model.isEmpty, let encoded = model.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else { return nil }
        return path + "&model=" + encoded
    }
}
