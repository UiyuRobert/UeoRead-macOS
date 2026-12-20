import SwiftUI

@MainActor
struct LibraryInspector: View {
    @Bindable var model: LibraryModel
    let item: Publication
    @Environment(\.readerPalette) private var colors

    var body: some View {
        let meta = item.raw.fields("metadata")
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("文档详情").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.secondary)
                Spacer()
                if model.filter != .trash {
                    ToolButton(item.favorite ? "star.fill" : "star", item.favorite ? "取消收藏" : "收藏", active: item.favorite) {
                        model.update(item, fields: ["favorite": .bool(!item.favorite)])
                    }
                    ToolButton("square.and.pencil", "编辑文献信息") { model.editing = item }
                }
                ToolButton("xmark", "关闭详情") { model.showInspector = false }
            }
            .padding(.leading, 18).padding(.trailing, 10).frame(height: 50)
            .background(WindowDragSurface())
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    identity(meta)
                    actions
                    if item.progress > 0 {
                        VStack(spacing: 7) {
                            HStack {
                                Text("阅读进度").foregroundStyle(colors.secondary)
                                Spacer()
                                Text(item.progress, format: .percent.precision(.fractionLength(0)))
                                    .fontWeight(.medium).monospacedDigit().foregroundStyle(colors.accent)
                            }.font(.system(size: 12))
                            ReadingProgressLine(progress: item.progress)
                        }
                    }
                    colors.line.frame(height: 1)
                    Grid(alignment: .leading, horizontalSpacing: 17, verticalSpacing: 11) {
                        row("批注", "\(item.highlights) 个标记 · \(item.notes) 条笔记")
                        row("标签", item.tags.joined(separator: "、"))
                        row("分类", item.folders.joined(separator: "、"))
                        row("DOI", meta.text("doi"))
                        row("arXiv", meta.text("arxiv"))
                        row("ISBN", meta.text("isbn"))
                        row("大小", ByteCountFormatter.string(fromByteCount: Int64(item.raw.int("size")), countStyle: .file))
                    }
                    .font(.system(size: 12.5)).textSelection(.enabled)
                    forSection("摘要", meta.text("abstract"))
                    forSection("备注", meta.text("remark"))
                    if model.filter != .trash && !item.isBook {
                        PaperExtras(model: model, paper: item)
                    }
                    if let job = model.jobs[item.id], !job.text("detail").isEmpty {
                        forSection("处理状态", job.text("detail"))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.top, 5).padding(.bottom, 24)
            }.id(item.id)
        }.foregroundStyle(colors.ink).background(colors.chrome)
    }

    private func identity(_ meta: Fields) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 13) {
                PublicationCover(api: model.api, document: item)
                    .frame(width: 63, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(colors.line, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.09), radius: 3, y: 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 7) {
                    Text(item.title).font(.system(size: 16, weight: .semibold))
                        .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    if !item.author.isEmpty {
                        Text(item.author).font(.system(size: 12.5)).lineSpacing(2)
                            .foregroundStyle(colors.secondary)
                    }
                }
            }
            if !meta.text("translatedTitle").isEmpty {
                Text(meta.text("translatedTitle")).font(.callout).foregroundStyle(colors.secondary)
            }
            Text([item.type.uppercased(), item.venue, item.year].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                .font(.system(size: 12)).foregroundStyle(colors.muted)
        }.textSelection(.enabled)
    }

    @ViewBuilder private var actions: some View {
        if model.filter == .trash {
            Button("从回收站恢复") { model.changeTrash([item], restore: true) }.buttonStyle(ReaderActionStyle())
        } else {
            HStack(spacing: 8) {
                Button { model.open(item) } label: {
                    Label("打开阅读", systemImage: "book").frame(maxWidth: .infinity)
                }.buttonStyle(ReaderActionStyle())
                ToolButton("folder", "在 Finder 中显示") { model.reveal(item) }
                    .padding(.horizontal, 3).frame(height: 32)
                    .background(colors.well, in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }

    @ViewBuilder private func row(_ key: String, _ value: String) -> some View {
        if !value.isEmpty {
            GridRow(alignment: .firstTextBaseline) {
                Text(key).foregroundStyle(colors.muted).fixedSize()
                Text(value).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func forSection(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            colors.line.frame(height: 1)
            VStack(alignment: .leading, spacing: 9) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 13)).lineSpacing(5).foregroundStyle(colors.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }
}

@MainActor
struct MetadataEditor: View {
    @Bindable var model: LibraryModel
    let document: Publication
    @Environment(\.readerPalette) private var colors
    @State private var title: String
    @State private var author: String
    @State private var folders: String
    @State private var tags: String
    @State private var metadata: Fields
    @State private var saving = false
    @State private var error: String?

    init(model: LibraryModel, document: Publication) {
        self.model = model
        self.document = document
        _title = State(initialValue: document.title)
        _author = State(initialValue: document.raw.text("author"))
        _folders = State(initialValue: document.folders.joined(separator: "，"))
        _tags = State(initialValue: document.tags.joined(separator: "，"))
        _metadata = State(initialValue: document.raw.fields("metadata"))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                FileEmblem(type: document.type)
                Text("编辑文献信息").font(.system(size: 17, weight: .semibold)).foregroundStyle(colors.ink)
                Spacer()
            }.padding(.horizontal, 22).frame(height: 65)
            colors.line.frame(height: 0.5)
            Form {
                Section {
                    TextField("标题", text: $title, axis: .vertical)
                    TextField("作者", text: $author)
                    TextField("标签", text: $tags, prompt: Text("用逗号分隔"))
                    if !document.isBook {
                        TextField("分类", text: $folders, prompt: Text("上级/子分类，用逗号分隔"))
                    }
                }
                if !document.isBook {
                    Section {
                        field("译名", "translatedTitle")
                        field("出版物", "venue")
                        field("日期", "date")
                        field("DOI", "doi")
                        field("arXiv", "arxiv")
                    }
                    Section {
                        paragraph("摘要", "abstract")
                        paragraph("备注", "remark")
                    }
                }
            }.formStyle(.grouped).scrollContentBackground(.hidden).scrollIndicators(.hidden)
            if let error { Text(error).foregroundStyle(.red).padding(.horizontal) }
            colors.line.frame(height: 0.5)
            HStack {
                Spacer()
                Button("取消") { model.editing = nil }.keyboardShortcut(.cancelAction)
                Button("保存", action: save).keyboardShortcut(.defaultAction)
                    .buttonStyle(ReaderActionStyle())
                    .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(.horizontal, 22).frame(height: 61).background(colors.chrome)
        }.frame(width: 548, height: document.isBook ? 315 : 590).background(colors.canvas)
    }

    private func field(_ title: String, _ key: String) -> some View {
        TextField(title, text: Binding(get: { metadata.text(key) }, set: { metadata[key] = .string($0) }), axis: .vertical)
            .lineLimit(1...6)
    }

    private func paragraph(_ title: String, _ key: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).foregroundStyle(colors.secondary)
            field(title, key).labelsHidden().textFieldStyle(.plain).lineSpacing(3)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func split(_ value: String) -> [String] {
        var seen = Set<String>()
        return value.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func save() {
        var patch = Fields()
        if title != document.title { patch["title"] = .string(title) }
        if author != document.raw.text("author") { patch["author"] = .string(author) }
        if split(tags) != document.tags { patch["tags"] = .strings(split(tags)) }
        if !document.isBook, split(folders) != document.folders {
            patch["folders"] = .strings(split(folders))
            patch["expectedFolders"] = .strings(document.folders)
        }
        let changed = metadata.filter { key, value in document.raw.fields("metadata")[key] != value }
        if !changed.isEmpty { patch["metadata"] = .object(changed) }
        if patch.isEmpty { model.editing = nil; return }
        saving = true
        Task {
            defer { saving = false }
            do {
                _ = try await model.api.patch(document.id, patch)
                try await model.refresh()
                model.editing = nil
            } catch { self.error = error.localizedDescription }
        }
    }
}
