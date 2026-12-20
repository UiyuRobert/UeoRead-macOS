import SwiftUI

@MainActor
struct LibrarySidebar: View {
    @Bindable var model: LibraryModel
    @Environment(\.readerPalette) private var colors
    @FocusState private var focused: LibraryFilter?

    private struct Row: Identifiable {
        let id: LibraryFilter
        let icon: String
        let title: String
        let count: Int?
        let indent: Int
        init(_ id: LibraryFilter, _ icon: String, _ title: String? = nil, count: Int? = nil, indent: Int = 0) {
            self.id = id
            self.icon = icon
            self.title = title ?? id.name
            self.count = count
            self.indent = indent
        }
    }

    private struct SectionRows: Identifiable {
        let id: String
        let entries: [Row]
    }

    private var groups: [SectionRows] {
        let index = model.index
        let papers = model.section == .papers
        var groups = [
            SectionRows(id: "", entries: [
                Row(.all, "square.stack", papers ? "全部论文" : "全部图书", count: index.counts[model.section] ?? 0),
                Row(.recent, "clock"),
                Row(.favorite, "star"),
                Row(.annotated, "highlighter"),
                Row(.processing, "arrow.triangle.2.circlepath")
            ]),
            SectionRows(id: "阅读状态", entries: [
                Row(.unfinished, "circle"), Row(.done, "checkmark.circle")
            ])
        ]
        if papers {
            groups.append(SectionRows(id: "分类", entries: [Row(.unfiled, "tray")] + index.folders.keys.sorted().map { name in
                let parts = name.split(separator: "/")
                return Row(.folder(name), "folder", parts.last.map(String.init), count: index.folders[name], indent: max(0, parts.count - 1))
            }))
            if !index.tags.isEmpty {
                groups.append(SectionRows(id: "标签", entries: index.tags.keys.sorted().map {
                    Row(.tag($0), "tag", count: index.tags[$0])
                }))
            }
        } else if !index.categories.isEmpty {
            let names = ["book": "图书", "article": "文章", "paper": "论文"]
            groups.append(SectionRows(id: "类型", entries: index.categories.keys.sorted().map {
                Row(.category($0), "books.vertical", names[$0], count: index.categories[$0])
            }))
        }
        return groups
    }

    var body: some View {
        let sections = groups
        VStack(spacing: 0) {
            if model.tabs.isEmpty {
                // Leave the window buttons and native drag area unobstructed.
                HStack(spacing: 4) {
                    Spacer(minLength: 84)
                    ToolButton("magnifyingglass", "快速查找  ⌘K") { model.showQuickFind = true }
                    ToolButton("sidebar.left", "隐藏侧栏") { model.showSidebar = false }
                }.padding(.trailing, 12).frame(height: 48).background(WindowDragSurface())
            }
            ReaderSegments(options: [.papers, .books],
                           selection: Binding(get: { model.section }, set: { model.select($0) }),
                           title: { $0 == .papers ? "论文" : "图书" },
                           symbol: { $0 == .papers ? "doc.on.doc" : "books.vertical" },
                           hint: { $0 == .papers ? "论文库  ⌘1" : "书库  ⌘2" },
                           height: 28)
            .padding(.horizontal, 12).frame(height: model.tabs.isEmpty ? 44 : 64)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(sections) { section in
                            if !section.id.isEmpty {
                                Text(section.id).font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(colors.muted)
                                    .padding(.top, 15).padding(.bottom, 4).padding(.leading, 12)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            ForEach(section.entries) { row in
                                choice(row).id(row.id)
                            }
                        }
                    }
                    .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 12)
                }
                .onChange(of: focused) { _, entry in
                    if let entry { reader.scrollTo(entry) }
                }
            }
            .onMoveCommand { direction in
                guard direction == .up || direction == .down else { return }
                let keys = sections.flatMap { $0.entries.map(\.id) } + [.trash]
                guard let current = keys.firstIndex(of: focused ?? model.filter) else { return }
                let next = min(max(0, current + (direction == .up ? -1 : 1)), keys.count - 1)
                focused = keys[next]
                model.filter = keys[next]
            }
            VStack(spacing: 10) {
                colors.line.frame(height: 1)
                HStack(spacing: 6) {
                    choice(Row(.trash, "trash"))
                    ToolButton("gearshape", "设置  ⌘,") { model.settingsPane = .appearance }
                }
                HStack(spacing: 5) {
                    Button { model.chooseFiles() } label: {
                        Label(model.section == .papers ? "导入论文" : "导入图书", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(ReaderActionStyle())
                    .disabled(model.importProgress != nil)
                    .help("选择文件  ⌘O")
                    if model.section == .papers {
                        ToolButton("link", "从链接、Zotero 或 EndNote 导入  ⇧⌘O") { model.showReferenceImport = true }
                    }
                }
            }
            .padding(.horizontal, 13).padding(.bottom, 14)
        }
        .background(colors.rail)
    }

    private func choice(_ row: Row) -> some View {
        let selected = row.id == model.filter
        return Button { model.filter = row.id } label: {
            HStack(spacing: 9) {
                Image(systemName: row.icon)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                    .symbolVariant(selected && row.id != .unfinished ? .fill : .none)
                    .frame(width: 18)
                    .foregroundStyle(selected ? colors.selectionInk : colors.secondary)
                Text(row.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(selected ? colors.selectionInk : colors.ink)
                Spacer(minLength: 0)
                if let count = row.count {
                    Text(String(count)).font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .monospacedDigit().foregroundStyle(selected ? colors.selectionInk : colors.muted)
                }
            }
            .padding(.leading, 10 + CGFloat(min(5, row.indent)) * 10).padding(.trailing, 11)
            .frame(height: 32)
        }.buttonStyle(ReaderRowStyle(selected: selected))
        .focused($focused, equals: row.id)
        .help(row.id.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
