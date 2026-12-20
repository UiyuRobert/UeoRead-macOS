import SwiftUI

struct ModelChoiceView: View {
    let use: ModelUse
    let models: [CatalogModel]
    let isAPI: Bool
    @Binding var selection: String
    @State private var showing = false
    @State private var query = ""
    @FocusState private var editing: Bool

    private var automatic: CatalogModel? {
        models.first { $0.recommended.contains(use.rawValue) }
    }
    private var current: CatalogModel? {
        selection.isEmpty ? automatic : models.first { $0.id == selection }
    }
    private var autoLabel: String {
        automatic.map { "自动 · " + $0.name } ?? "自动选择"
    }

    var body: some View {
        LabeledContent(use.title + "模型") {
            Button {
                query = ""
                showing = true
            } label: {
                HStack(spacing: 7) {
                    Text(selection.isEmpty ? autoLabel : current?.name ?? selection)
                        .lineLimit(1).truncationMode(.middle)
                    if isAPI, let current {
                        Text(current.status(for: use))
                            .font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                    Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(current?.id ?? selection)
            .accessibilityLabel(use.title + "模型")
            .accessibilityValue(selection.isEmpty ? autoLabel : selection)
            .popover(isPresented: $showing, arrowEdge: .bottom) { picker }
        }
    }

    private var picker: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = models.filter { $0.matches(term) }
        return VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索名称或输入模型 ID", text: $query)
                    .textFieldStyle(.plain).focused($editing)
                    .onSubmit {
                        if let match = found.first(where: { $0.id == term }) { choose(match.id) }
                        else if found.count == 1 { choose(found[0].id) }
                    }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除搜索")
                }
            }.padding(12)
            Divider()
            ScrollView {
                LazyVStack(spacing: 1) {
                    if term.isEmpty {
                        row(id: "", title: autoLabel, detail: nil, status: nil)
                        if !selection.isEmpty && current == nil {
                            row(id: selection, title: selection, detail: "已选 · 当前列表未返回", status: nil)
                        }
                    }
                    ForEach(found) { item in
                        let details = [
                            item.id == item.name ? nil : item.id,
                            item.recommended.contains(use.rawValue) ? "推荐" : nil,
                            item.custom ? "自定义" : nil,
                            item.context > 0 ? "上下文 " + item.context.formatted() : nil
                        ].compactMap { $0 }
                        row(id: item.id, title: item.name, detail: details.isEmpty ? nil : details.joined(separator: " · "),
                            status: isAPI ? item.status(for: use) : nil)
                    }
                    if !term.isEmpty && !models.contains(where: { $0.id == term }) {
                        row(id: term, title: "使用自定义 ID", detail: term, status: nil)
                            .disabled(term.utf8.count > 200)
                    }
                    if found.isEmpty && term.isEmpty {
                        Text("暂无列表，可在上方输入模型 ID。")
                            .foregroundStyle(.secondary).padding(.vertical, 12)
                    }
                }.padding(5)
            }
            .scrollIndicators(.hidden)
            .frame(height: min(300, CGFloat(found.count + 2) * 47))
        }
        .frame(width: 390)
        .onAppear { editing = true }
    }

    private func choose(_ id: String) {
        selection = id
        showing = false
    }

    private func row(id: String, title: String, detail: String?, status: String?) -> some View {
        Button { choose(id) } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").foregroundStyle(Color.accentColor).opacity(selection == id ? 1 : 0)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(1).truncationMode(.middle)
                    if let detail {
                        Text(detail).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 3)
                if let status { Text(status).font(.caption).foregroundStyle(.secondary).fixedSize() }
            }.padding(.horizontal, 8).frame(minHeight: 42).contentShape(Rectangle())
        }
        .buttonStyle(ReaderRowStyle(selected: selection == id))
        .accessibilityAddTraits(selection == id ? .isSelected : [])
        .help(id.isEmpty ? title : id)
    }
}
