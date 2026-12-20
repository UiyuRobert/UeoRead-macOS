import SwiftUI

@MainActor
struct PaperExtras: View {
    let model: LibraryModel
    let paper: Publication
    @Environment(\.readerPalette) private var colors
    @State private var attachments: [Fields] = []
    @State private var action: String?
    @State private var link = ""
    @State private var title = ""
    @State private var removed: Fields?
    @State private var search = ""
    @State private var busy = false

    private var path: String { "/api/documents/\(paper.id)/attachments" }
    private var linked: [Publication] { paper.raw.strings("related").compactMap { model.index.byID[$0] } }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            colors.line.frame(height: 1).padding(.bottom, 2)
            HStack {
                Text("附件").font(.system(size: 13, weight: .semibold))
                Spacer()
                if busy { ProgressView().controlSize(.mini) }
                Menu {
                    Button("添加文件…", action: addFile)
                    Button("添加链接…") { title = ""; link = ""; action = "link" }
                } label: { Image(systemName: "plus").foregroundStyle(colors.secondary) }
                    .menuIndicator(.hidden).menuStyle(.borderlessButton).tint(colors.secondary)
                    .frame(width: 30, height: 29).disabled(busy)
                    .accessibilityLabel("添加附件").help("添加附件")
            }
            ForEach(attachments, id: \.self) { item in
                HStack {
                    Button { open(item) } label: {
                        Label(item.text("title"), systemImage: item.text("kind") == "link" ? "link" : "paperclip").lineLimit(1)
                    }.buttonStyle(.link)
                    Spacer()
                    Menu {
                        Button("重命名…") { title = item.text("title"); action = item.text("id") }
                        Button("删除附件…", role: .destructive) { removed = item }
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22)
                }
            }
            colors.line.frame(height: 1).padding(.vertical, 2)
            HStack {
                Text("关联文档").font(.system(size: 13, weight: .semibold))
                Spacer()
                ToolButton("plus", "添加关联") { search = ""; action = "related" }
            }
            ForEach(linked) { item in
                HStack {
                    Button(item.title) { model.open(item) }.buttonStyle(.link).lineLimit(2)
                    Spacer()
                    ToolButton("minus.circle", "解除关联") { relate(item, remove: true) }
                }
            }
        }
        .task(id: paper.raw.int("attachmentCount")) {
            do { attachments = try await model.api.get(path, as: [Fields].self) }
            catch { if !Task.isCancelled { model.problem = error.localizedDescription } }
        }
        .sheet(isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } })) {
            if action == "related" {
                VStack(alignment: .leading, spacing: 12) {
                    Text("关联文档").font(.headline)
                    TextField("搜索标题、作者或标签", text: $search).textFieldStyle(.roundedBorder)
                    let ids = Set(paper.raw.strings("related"))
                    let options = model.index.all.filter {
                        $0.id != paper.id && !ids.contains($0.id) &&
                        (search.isEmpty || $0.searchIndex.contains(search.lowercased()))
                    }
                    List(options) { item in
                        Button { relate(item, remove: false); action = nil } label: {
                            Label(item.title, systemImage: item.symbol).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                    }
                    Button("取消") { action = nil }.keyboardShortcut(.cancelAction)
                }.frame(width: 480, height: 350).padding(18)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    Text(action == "link" ? "添加链接" : "重命名附件").font(.headline)
                    TextField("名称", text: $title)
                    if action == "link" { TextField("https://", text: $link) }
                    HStack {
                        Spacer()
                        Button("取消") { action = nil }.keyboardShortcut(.cancelAction)
                        Button("保存", action: save).keyboardShortcut(.defaultAction)
                    }
                }.frame(width: 400).padding(20)
            }
        }
        .alert("删除这份附件？", isPresented: Binding(get: { removed != nil }, set: { if !$0 { removed = nil } }),
               presenting: removed) { item in
            Button("删除", role: .destructive) {
                mutate { _ = try await model.api.data(path + "/" + item.text("id"), method: "DELETE") }
            }
            Button("取消", role: .cancel) {}
        } message: { item in Text(item.text("title")) }
    }

    private func relate(_ item: Publication, remove: Bool) {
        model.run {
            _ = try await model.api.data("/api/documents/\(paper.id)/related/" + item.id, method: remove ? "DELETE" : "PUT")
            try await model.refresh()
        }
    }

    private func mutate(_ operation: @escaping @MainActor () async throws -> Void) {
        busy = true
        model.run {
            defer { busy = false }
            try await operation()
            attachments = try await model.api.get(path, as: [Fields].self)
            try await model.refresh()
        }
    }

    private func addFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.begin { response in
            if response == .OK {
                mutate { for file in panel.urls { _ = try await model.api.attach(file, document: paper.id) } }
            }
        }
    }

    private func open(_ item: Fields) {
        if item.text("kind") == "link" {
            if let url = URL(string: item.text("url")), ["http", "https"].contains(url.scheme),
               url.host != nil, url.user == nil, url.password == nil { model.openExternal(url) }
            return
        }
        guard ReaderLink.validID(item.text("id")) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (item.text("filename") as NSString).lastPathComponent
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            model.run { try await model.api.download(path + "/" + item.text("id") + "/file", to: url) }
        }
    }

    private func save() {
        guard let type = action else { return }
        let label = title, target = link
        action = nil
        mutate {
            if type == "link" { try await model.api.send(path, ["title": label, "url": target]) }
            else if ReaderLink.validID(type) { try await model.api.send(path + "/" + type, ["title": label], method: "PATCH") }
        }
    }
}
