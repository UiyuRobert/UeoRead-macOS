import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ReferenceImport: View {
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerPalette) private var colors
    @FocusState private var enteringTerm: Bool
    @State private var source = "reference"
    @State private var term = ""
    @State private var folder = ""
    @State private var directory = ""
    @State private var linkedBase = ""
    @State private var scan = Fields()
    @State private var selected = Set<String>()
    @State private var statuses = [String: String]()
    @State private var translate = false
    @State private var busy = false
    @State private var stopping = false
    @State private var progress = ""
    @State private var failure = ""
    private var papers: [Fields] { scan.rows("entries") }
    private var available: Set<String> {
        Set(papers.filter { $0.text("issue").isEmpty && statuses[$0.text("id")] == nil }.map { $0.text("id") })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Label("导入论文", systemImage: "tray.and.arrow.down")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(colors.ink)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
            ReaderSegments(options: ["reference", "zotero", "endnote"], selection: $source,
                           title: { ["reference": "论文链接", "zotero": "Zotero", "endnote": "EndNote"][$0] ?? $0 },
                           height: 29)
                .disabled(busy)
            if source == "reference" {
                HStack(spacing: 9) {
                    Image(systemName: "link").foregroundStyle(colors.secondary)
                    TextField("arXiv 编号、DOI、论文链接或完整标题", text: $term)
                        .textFieldStyle(.plain).focused($enteringTerm).disabled(busy)
                }
                .padding(.horizontal, 12).frame(height: 38)
                .background(colors.raised, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(enteringTerm ? colors.accent : colors.line))
                .onAppear { enteringTerm = true }
                Picker("分类", selection: $folder) {
                    Text("未分类").tag("")
                    ForEach(model.index.folders.keys.sorted(), id: \.self) { Text($0).tag($0) }
                }.disabled(busy)
                Text("点击导入后会联网查找并下载论文。").font(.callout).foregroundStyle(colors.secondary)
                Spacer()
                HStack {
                    Button("选择本机 PDF…") {
                        dismiss()
                        DispatchQueue.main.async { model.chooseFiles() }
                    }.disabled(busy)
                    Spacer()
                    Button("从网络导入") { submit() }.keyboardShortcut(.defaultAction)
                        .buttonStyle(ReaderActionStyle())
                        .disabled(busy || term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } else {
                migration
            }
            if busy { HStack { ProgressView().controlSize(.small); Text(progress).lineLimit(1) } }
            else if !progress.isEmpty { Text(progress).font(.callout).foregroundStyle(.secondary) }
            if !failure.isEmpty { Text(failure).font(.caption).foregroundStyle(.red).lineLimit(4).textSelection(.enabled) }
        }
        .padding(22).frame(width: 630, height: source == "reference" ? (failure.isEmpty ? 326 : 390) : 550)
        .background(colors.canvas)
        .interactiveDismissDisabled(busy)
        .onAppear { folder = model.currentFolder }
        .onChange(of: source) { _, _ in
            directory = ""
            linkedBase = ""
            resetScan()
        }
    }

    private var migration: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(directory.isEmpty ? "选择文献库，扫描后再导入选中的条目。" : directory)
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                if source == "endnote" { Button("选择文件…") { choose(file: true) } }
                Button("选择目录…") { choose() }
            }.disabled(busy)
            if source == "zotero" {
                HStack {
                    Text(linkedBase.isEmpty ? "链接附件根目录（可选）" : linkedBase)
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer()
                    Button("选择附件目录…") { choose(linked: true) }
                }.disabled(busy)
            }
            HStack {
                Button("扫描文献库") { inspect() }.disabled(busy || directory.isEmpty)
                if !scan.isEmpty {
                    Text("可导入 \(available.count) 条").font(.caption)
                    Spacer()
                    Button(selected == available ? "取消全选" : "全选可导入") {
                        selected = selected == available ? [] : available
                    }.disabled(busy)
                }
            }
            List(papers, id: \.self) { entry in
                let id = entry.text("id")
                HStack {
                    Toggle("", isOn: Binding(
                        get: { selected.contains(id) },
                        set: { if $0 { selected.insert(id) } else { selected.remove(id) } }
                    )).labelsHidden().disabled(busy || !entry.text("issue").isEmpty || statuses[id] != nil)
                    VStack(alignment: .leading) {
                        Text(entry.text("title", entry.text("filename"))).lineLimit(1)
                        Text(statuses[id] ?? (entry.text("issue").isEmpty
                            ? "\(entry.int("notes")) 条笔记 · \(entry.int("annotations")) 处批注" : entry.text("issue")))
                            .font(.caption).lineLimit(2).foregroundStyle(.secondary)
                    }
                }
            }.frame(minHeight: 165).scrollIndicators(.hidden).scrollContentBackground(.hidden)
                .background(colors.well, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Toggle("导入后自动翻译", isOn: $translate).disabled(busy)
                Spacer()
                if busy {
                    Button(stopping ? "正在停止" : "完成当前项后停止") { stopping = true }.disabled(stopping)
                } else {
                    Button("导入选中的 \(selected.count) 条") { importSelected() }
                        .disabled(selected.isEmpty).buttonStyle(ReaderActionStyle())
                }
            }
        }
    }

    private func resetScan() {
        scan = [:]
        statuses = [:]
        selected = []
        failure = ""
        progress = ""
    }

    private func choose(file: Bool = false, linked: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = !file
        panel.canChooseFiles = file
        panel.allowsMultipleSelection = false
        if file {
            panel.allowedContentTypes = ["enl", "enlp"].compactMap { UTType(filenameExtension: $0) }
        }
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            resetScan()
            if linked { linkedBase = url.path } else { directory = url.path }
        }
    }

    private func inspect() {
        resetScan()
        busy = true
        stopping = false
        progress = "正在扫描文献库…"
        Task {
            defer { busy = false; progress = "" }
            do {
                var payload = ["directory": directory]
                if source == "zotero" { payload["linkedBase"] = linkedBase }
                let data = try await model.api.send("/api/import/\(source)/scan", payload)
                scan = try JSONDecoder().decode(Fields.self, from: data)
                selected = available
                failure = scan.strings("warnings").joined(separator: "\n")
            } catch { failure = error.localizedDescription }
        }
    }

    private func request(_ path: String, _ input: Fields) async throws -> Fields {
        do {
            let data = try await model.api.send(path, input)
            return try JSONDecoder().decode(Fields.self, from: data)
        } catch let error as ServiceError where error.code == "large-paper" {
            let alert = NSAlert()
            alert.messageText = "检测到长篇 PDF"
            alert.informativeText = "可作为图书按章节阅读，或作为论文进行全文处理。"
            alert.addButton(withTitle: "导入书库")
            alert.addButton(withTitle: "导入论文库")
            alert.addButton(withTitle: "取消")
            let result = alert.runModal()
            guard result == .alertFirstButtonReturn || result == .alertSecondButtonReturn else { throw CancellationError() }
            var payload = input
            payload["library"] = .string(result == .alertFirstButtonReturn ? "books" : "papers")
            payload["allowLarge"] = .bool(true)
            if result == .alertFirstButtonReturn { payload["folder"] = nil }
            let data = try await model.api.send(path, payload)
            return try JSONDecoder().decode(Fields.self, from: data)
        }
    }

    private func submit() {
        busy = true
        progress = "正在下载论文…"
        failure = ""
        Task {
            defer { busy = false; progress = "" }
            do {
                var payload: Fields = ["ref": .string(term.trimmingCharacters(in: .whitespacesAndNewlines)), "library": .string("papers")]
                if !folder.isEmpty { payload["folder"] = .string(folder) }
                let result = try await request("/api/documents/resolve", payload)
                try await model.refresh()
                if let doc = Publication(result) { model.select(doc.section); model.selected = [doc.id] }
                dismiss()
            } catch is CancellationError {} catch { failure = error.localizedDescription }
        }
    }

    private func importSelected() {
        busy = true
        stopping = false
        failure = ""
        let entries = papers.filter { selected.contains($0.text("id")) }
        Task {
            defer { busy = false }
            var finished = Set<String>()
            do {
                try await model.saves.flush()
                for (i, entry) in entries.enumerated() {
                    if stopping { break }
                    let id = entry.text("id")
                    progress = "\(i + 1) / \(entries.count)   " + entry.text("title")
                    do {
                        let result = try await request("/api/import/" + source, [
                            "scanId": .string(scan.text("id")), "entryId": .string(id), "autoTranslate": .bool(translate)
                        ])
                        let status = ["imported": "已导入", "merged": "已合并", "exists": "已存在"][result.text("status")] ?? "已处理"
                        statuses[id] = status + "  " + result.strings("warnings").joined(separator: " ")
                        selected.remove(id)
                        finished.insert(result.text("documentId"))
                    } catch is CancellationError { break }
                    catch { failure = entry.text("title") + "  " + error.localizedDescription }
                }
                progress = "已处理 \(finished.count) 份文档"
                try await model.refresh()
                for tab in model.tabs where finished.contains(tab.id) { try await tab.reloadImportedContent() }
            } catch { failure = error.localizedDescription }
        }
    }
}
