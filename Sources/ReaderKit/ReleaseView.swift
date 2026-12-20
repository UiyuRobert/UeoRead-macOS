import SwiftUI

enum ReleaseInfo {
    struct Item: Hashable, Decodable {
        let title: String
        var body: String?
        var topic: String?
    }

    static let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    static let items: [Item] = {
        guard let file = Bundle.main.url(forResource: "release-notes", withExtension: "json"),
              let data = try? Data(contentsOf: file),
              let entries = try? JSONDecoder().decode([String: [Item]].self, from: data) else { return [] }
        return changes(current, entries)
    }()

    static func changes(_ version: String, _ entries: [String: [Item]]) -> [Item] {
        let current = version.split(separator: ".")
        guard current.count == 3, let patch = Int(current[2]) else { return entries[version] ?? [] }
        var previous = Set<Item>()
        for (key, items) in entries {
            let parts = key.split(separator: ".")
            guard parts.count == 3, parts.prefix(2) == current.prefix(2),
                  let number = Int(parts[2]), number < patch else { continue }
            previous.formUnion(items)
        }
        return (entries[version] ?? []).filter { !previous.contains($0) }
    }
}

extension LibraryModel {
    func checkRelease() async {
        guard !ReleaseInfo.items.isEmpty,
              let saved = try? await api.get("/api/preferences/guide", as: Fields.self) else { return }
        if saved.text("seenVersion") != ReleaseInfo.current,
           settingsPane == nil && !showHelp && !showQuickFind && !showReferenceImport && editing == nil {
            showRelease = true
        }
    }

    func acknowledgeRelease() {
        let api = api
        saves.schedule("release") {
            var guide = try await api.get("/api/preferences/guide", as: Fields.self)
            guard guide.text("seenVersion") != ReleaseInfo.current else { return }
            guide["seenVersion"] = .string(ReleaseInfo.current)
            try await api.send("/api/preferences/guide", guide, method: "PUT")
        }
    }
}

struct ReleaseView: View {
    let version: String
    let items: [ReleaseInfo.Item]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerPalette) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 58, height: 58)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("本次更新").font(.system(size: 20, weight: .semibold)).foregroundStyle(colors.ink)
                    Text("UeoRead \(version)").font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(colors.secondary)
                }
                Spacer()
            }.padding(.horizontal, 22).frame(height: 90).background(colors.chrome)
            colors.line.frame(height: 0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(items, id: \.self) { item in
                        HStack(alignment: .top, spacing: 13) {
                            Circle().fill(colors.accent).frame(width: 7, height: 7)
                                .padding(.top, 6).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(colors.ink)
                                if let body = item.body {
                                    Text(body).foregroundStyle(colors.secondary).lineSpacing(4)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
                    }
                }.padding(.horizontal, 30).padding(.vertical, 22)
            }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
            colors.line.frame(height: 0.5)
            HStack {
                Spacer()
                Button("开始阅读") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(ReaderActionStyle())
            }.padding(.horizontal, 24).frame(height: 63)
        }
        .background(colors.canvas)
        .frame(width: 516, height: min(520, 196 + CGFloat(items.count) * 70))
    }
}
