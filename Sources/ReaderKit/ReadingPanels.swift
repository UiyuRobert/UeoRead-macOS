import SwiftUI

extension Fields {
    var readingLabel: String {
        if text("type") == "pdf" { return "第 \(int("page", 1)) 页" }
        let href = text("href")
        if href.isEmpty { return "阅读位置" }
        return (href.removingPercentEncoding ?? href).split(separator: "/").last.map(String.init) ?? href
    }
}

@MainActor
struct ReadingNavigation: View {
    @Bindable var tab: ReadingTab
    @Environment(\.readerPalette) private var colors
    @FocusState private var focus: Bool
    @FocusState private var filtering: Bool
    @State private var markQuery = ""

    var body: some View {
        VStack(spacing: 0) {
            ReaderSegments(options: ReadingPanel.allCases, selection: $tab.left, title: { $0.rawValue })
                .padding(.horizontal, 12).frame(height: 55)
            switch tab.left {
            case .contents: contents
            case .marks: marks
            case .search: search
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(colors.rail)
        .onReceive(NotificationCenter.default.publisher(for: .focusReaderSearch)) { _ in focus = true }
    }

    private var contents: some View {
        Group {
            if tab.toc.isEmpty {
                ReaderEmptyState(title: "暂无目录", symbol: "list.bullet.indent")
            } else {
                List { OutlineEntries(entries: tab.toc, tab: tab, level: 0) }
                    .listStyle(.sidebar).scrollContentBackground(.hidden)
            }
        }
    }

    private var search: some View {
        VStack(spacing: 8) {
            ReaderSearchField(prompt: "在文档中搜索", text: $tab.query, focus: $focus, busy: tab.searching)
                .onChange(of: tab.query) { _, _ in tab.find() }
                .onSubmit { if let first = tab.results.first { tab.go(first.fields("location")) } }
                .padding(.horizontal, 12)
            if !tab.query.isEmpty && !tab.searching {
                Text("\(tab.results.count) 个匹配项").font(.caption).foregroundStyle(.secondary)
            }
            List(Array(tab.results.enumerated()), id: \.offset) { _, result in
                Button {
                    tab.go(result.fields("location"))
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(result.fields("location").readingLabel).font(.caption.weight(.medium)).foregroundStyle(colors.accent)
                        Text(result.text("excerpt")).font(.callout).lineLimit(4).multilineTextAlignment(.leading)
                            .lineSpacing(3).foregroundStyle(colors.ink)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).padding(.vertical, 5)
                }.buttonStyle(.plain)
            }.listStyle(.sidebar).scrollContentBackground(.hidden)
        }.onAppear { focus = true }
    }

    private var marks: some View {
        let filtered = tab.annotations.filter { item in
            markQuery.isEmpty || [item.text("quote"), item.text("note"), item.strings("tags").joined(separator: " ")]
                .joined().localizedCaseInsensitiveContains(markQuery)
        }
        return VStack(spacing: 10) {
            ReaderSearchField(prompt: "筛选批注和书签", text: $markQuery, focus: $filtering)
                .padding(.horizontal, 12)
            if filtered.isEmpty {
                ReaderEmptyState(title: markQuery.isEmpty ? "暂无批注和书签" : "没有匹配的批注", symbol: "highlighter")
            } else {
                ScrollViewReader { proxy in
                    List(filtered, id: \.self) { mark in
                        markRow(mark).id(mark.text("id")).listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 3, leading: 11, bottom: 5, trailing: 11))
                    }.listStyle(.plain).scrollContentBackground(.hidden)
                        .onChange(of: tab.highlightedMark, initial: true) { _, id in
                            if let id { proxy.scrollTo(id, anchor: .center) }
                        }
                }
            }
        }
    }

    private func markRow(_ item: Fields) -> some View {
        let location = item.fields("location")
        let kind = ["note": "笔记", "question": "问题", "bookmark": "书签", "underline": "下划线"][item.text("kind")] ?? "高亮"
        let selected = tab.highlightedMark == item.text("id")
        let swatch = Color(readerHex: item.text("color"))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle().fill(swatch).frame(width: 9, height: 9)
                    .overlay(Circle().strokeBorder(colors.line, lineWidth: 0.7))
                Text(kind).fontWeight(.semibold).foregroundStyle(colors.secondary)
                Spacer()
                Text(location.readingLabel).lineLimit(1).foregroundStyle(colors.muted)
            }.font(.system(size: 11.5))
            if !item.text("quote").isEmpty {
                Text(item.text("quote")).font(.system(size: 12.5)).lineLimit(4).lineSpacing(3)
                    .foregroundStyle(colors.secondary)
                    .padding(.leading, 9).overlay(alignment: .leading) { Capsule().fill(swatch).frame(width: 2.5) }
            }
            if !item.text("note").isEmpty {
                Text(item.text("note")).font(.system(size: 13)).lineLimit(5).lineSpacing(3).foregroundStyle(colors.ink)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.raised, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? colors.accent : colors.line,
                                                               lineWidth: selected ? 1.5 : 0.6))
        .contentShape(Rectangle())
        .onTapGesture {
            tab.highlightedMark = item.text("id")
            tab.go(location, focus: item.text("kind") != "bookmark")
        }
        .contextMenu {
            Button("编辑…") { tab.edit(item) }
            Button("引用到对话") { tab.askAbout(item) }.disabled(item.text("quote").isEmpty)
            Button("复制批注链接") { tab.model?.copyLink(tab.document, annotation: item.text("id")) }
            Button("删除批注", role: .destructive) { tab.remove(item) }
        }
    }
}

@MainActor
private struct OutlineEntries: View {
    let entries: [Fields]
    let tab: ReadingTab
    let level: Int

    var body: some View {
        ForEach(Array(entries.enumerated()), id: \.offset) { _, item in
            let children = item.rows("children")
            if children.isEmpty || level > 24 {
                entry(item)
            } else {
                DisclosureGroup {
                    OutlineEntries(entries: children, tab: tab, level: level + 1)
                } label: { entry(item) }
            }
        }
    }

    private func entry(_ item: Fields) -> some View {
        Button { tab.go(item.fields("location")) } label: {
            Text(item.text("label")).lineLimit(3).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

@MainActor
struct ReadingInspector: View {
    @Bindable var tab: ReadingTab
    @Environment(\.readerPalette) private var colors
    @State private var preview = false
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ReaderSegments(options: InspectorPanel.allCases,
                               selection: Binding(get: { tab.inspector.panel }, set: { tab.inspector.show($0) }),
                               title: { $0.title })
                    .frame(maxWidth: 285)
                if let model = tab.model {
                    let half = model.settings.fields("readerLayout").flag("assistantHalfWidth")
                    ToolButton("arrow.left.and.right", half ? "恢复侧栏宽度" : "切换到半宽", active: half) {
                        var layout = model.settings.fields("readerLayout")
                        layout["assistantHalfWidth"] = .bool(!half)
                        model.setSetting("readerLayout", .object(layout))
                    }
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 12).frame(height: 55)
            switch tab.inspector.panel {
            case .assistant: AssistantView(tab: tab, chat: tab.chat)
            case .notes: notes
            case .overview: OverviewView(tab: tab)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(colors.chrome)
    }

    private var notes: some View {
        VStack(spacing: 0) {
            HStack {
                Label("文档笔记", systemImage: "note.text").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.secondary)
                Spacer()
                ToolButton("square.and.arrow.up", "导出 Markdown") {
                    let save = NSSavePanel()
                    save.nameFieldStringValue = tab.document.title.replacingOccurrences(of: "/", with: "-") + ".md"
                    save.begin { reply in
                        guard reply == .OK, let url = save.url else { return }
                        do { try tab.note.write(to: url, atomically: true, encoding: .utf8) }
                        catch { tab.model?.problem = error.localizedDescription }
                    }
                }.disabled(!tab.noteLoaded)
                ToolButton(preview ? "pencil" : "eye", preview ? "编辑" : "预览", active: preview) { preview.toggle() }
            }.padding(.horizontal, 15).padding(.bottom, 7)
            colors.line.frame(height: 0.5)
            if !tab.noteLoaded {
                ProgressView().padding(18)
            } else if preview {
                ScrollView { ChatMarkdown(source: ChatText(value: tab.note), api: tab.api).padding(17) }
                    .background(colors.canvas)
            } else {
                ZStack(alignment: .topLeading) {
                    if tab.note.isEmpty {
                        Text("写下笔记…").foregroundStyle(colors.muted)
                            .padding(.leading, 5).allowsHitTesting(false).accessibilityHidden(true)
                    }
                    TextEditor(text: Binding(get: { tab.note }, set: { tab.setNote($0) }))
                        .foregroundStyle(colors.ink).lineSpacing(6).scrollContentBackground(.hidden)
                        .accessibilityLabel("Markdown 文档笔记")
                }
                .font(.system(size: 14)).padding(.vertical, 16).padding(.horizontal, 12).background(colors.canvas)
            }
            colors.line.frame(height: 0.5)
            HStack {
                Text("Markdown")
                Spacer()
                Text("\(tab.note.count) 字")
            }.font(.system(size: 11.5)).foregroundStyle(colors.muted)
                .padding(.horizontal, 15).frame(height: 33)
        }
    }
}
