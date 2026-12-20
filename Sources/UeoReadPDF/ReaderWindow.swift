import SwiftUI
import PDFKit
import UniformTypeIdentifiers

@main
struct UeoReadPDF: App {
    @StateObject private var reader = PDFReader()
    @StateObject private var shelf = ConnectorShelf()

    var body: some Scene {
        Window("UeoRead PDF", id: "reader") {
            ReaderWindow(reader: reader, shelf: shelf)
                .frame(minWidth: 770, minHeight: 480)
                .onOpenURL { reader.open($0) }
                .onAppear { shelf.start() }
                .onDisappear { reader.close(); shelf.stop() }
                .sheet(isPresented: $shelf.showing) {
                    ConnectorShelfView(shelf: shelf, reader: reader)
                }
        }
        .defaultSize(width: 1150, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开 PDF…", action: reader.chooseFile).keyboardShortcut("o")
                Button("浏览器收录…") { shelf.showing = true }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Menu("最近阅读") {
                    ForEach(reader.history.records) { record in
                        Button(record.title) { reader.open(record.url) }.help(record.url.path)
                    }
                }.disabled(reader.history.records.isEmpty)
                Button("返回书架", action: reader.close).keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(reader.current == nil)
            }
            CommandGroup(after: .textEditing) {
                Button("查找…", action: reader.showSearch).keyboardShortcut("f").disabled(reader.current == nil)
                Button("下一个匹配项") { reader.step(1) }.keyboardShortcut("g").disabled(reader.matches.isEmpty)
                Button("上一个匹配项") { reader.step(-1) }.keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(reader.matches.isEmpty)
            }
            CommandMenu("阅读") {
                Button("切换书签", action: reader.bookmark).keyboardShortcut("d").disabled(reader.current == nil)
                Button("上一页") { reader.go((reader.current?.page ?? 0) - 1) }
                    .keyboardShortcut(.leftArrow, modifiers: .command).disabled(reader.current == nil)
                Button("下一页") { reader.go((reader.current?.page ?? 0) + 1) }
                    .keyboardShortcut(.rightArrow, modifiers: .command).disabled(reader.current == nil)
                Divider()
                Button("放大") { reader.view.zoomIn(nil) }.keyboardShortcut("=").disabled(reader.current == nil)
                Button("缩小") { reader.view.zoomOut(nil) }.keyboardShortcut("-").disabled(reader.current == nil)
                Button("适合窗口") { reader.view.autoScales = true }.keyboardShortcut("0").disabled(reader.current == nil)
            }
        }
    }
}

struct ReaderWindow: View {
    @ObservedObject var reader: PDFReader
    @ObservedObject var shelf: ConnectorShelf
    @State private var visibility: NavigationSplitViewVisibility = .all
    @State private var dropping = false
    @State private var confirmClear = false
    @State private var pageText = ""
    @FocusState private var pageFocus: Bool
    @FocusState private var searchFocus: Bool

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            Group {
                if reader.current == nil { history }
                else if reader.searching { searchPanel }
                else { navigation }
            }
            .navigationSplitViewColumnWidth(min: 226, ideal: 258, max: 390)
        } detail: {
            Group {
                if let record = reader.current {
                    VStack(spacing: 0) {
                        DocumentView(pdf: reader.view)
                        Divider()
                        controls(record)
                    }
                } else { welcome }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(reader.current?.title ?? "UeoRead PDF")
            .toolbar {
                ToolbarItemGroup {
                    if let record = reader.current {
                        Button { reader.close() } label: { Label("书架", systemImage: "books.vertical") }
                            .help("返回书架  ⇧⌘L")
                        Button(action: reader.bookmark) {
                            let marked = record.bookmarks.contains(record.page)
                            Label(marked ? "移除书签" : "添加书签", systemImage: marked ? "bookmark.fill" : "bookmark")
                        }.help("切换本页书签  ⌘D")
                        Button(action: reader.showSearch) { Label("查找", systemImage: "magnifyingglass") }
                            .help("查找  ⌘F")
                    }
                    Button { shelf.showing = true } label: {
                        Label("浏览器收录", systemImage: shelf.papers.isEmpty ? "tray" : "tray.full")
                    }.help("浏览器收录 · " + shelf.summary + "  ⇧⌘I")
                    Button(action: reader.chooseFile) { Label("打开 PDF", systemImage: "folder") }
                        .help("打开 PDF  ⌘O")
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: reader.focusRequest) { _, _ in visibility = .all; searchFocus = true }
        .onChange(of: reader.query) { _, _ in reader.search() }
        .onChange(of: reader.current?.page, initial: true) { _, index in pageText = String((index ?? 0) + 1) }
        .onChange(of: pageFocus) { _, focused in
            if !focused { pageText = String((reader.current?.page ?? 0) + 1) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let first = urls.first, first.isFileURL else { return false }
            reader.open(first)
            return true
        } isTargeted: { dropping = $0 }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 13).strokeBorder(Color.accentColor, lineWidth: 3).padding(6)
                    .allowsHitTesting(false)
            }
        }
        .alert("无法打开 PDF", isPresented: Binding(get: { reader.alert != nil }, set: { if !$0 { reader.alert = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(reader.alert ?? "") }
        .confirmationDialog("清除最近阅读、页码和书签？", isPresented: $confirmClear) {
            Button("清除记录", role: .destructive) { reader.forget() }
            Button("取消", role: .cancel) {}
        } message: { Text("保留磁盘上的所有 PDF。") }
    }

    private var welcome: some View {
        VStack(spacing: 23) {
            Image(systemName: "book.pages.fill").font(.system(size: 54, weight: .medium))
                .symbolRenderingMode(.hierarchical).foregroundStyle(Color(red: 0.78, green: 0.37, blue: 0.22))
            VStack(spacing: 9) {
                Text("UeoRead PDF").font(.system(size: 29, weight: .semibold, design: .rounded))
                Text("将 PDF 拖到窗口，或从本机打开文件。").foregroundStyle(.secondary)
            }
            Button("打开 PDF…", action: reader.chooseFile).controlSize(.large).buttonStyle(.borderedProminent)
            Button { shelf.showing = true } label: {
                Label("浏览器收录 · " + (shelf.papers.isEmpty ? shelf.summary : "\(shelf.papers.count) 份 · " + shelf.summary),
                      systemImage: "tray.and.arrow.down")
            }.buttonStyle(.link)
            if let last = reader.history.records.first {
                Button { reader.open(last.url) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.uturn.right.circle")
                        Text("继续阅读 · " + last.title).lineLimit(1).truncationMode(.middle)
                        Text("第 \(last.page + 1) 页").foregroundStyle(.secondary).fixedSize()
                    }.frame(maxWidth: 375)
                }.buttonStyle(.link).padding(.top, 10)
            }
        }.padding(28)
    }

    private var history: some View {
        VStack(spacing: 0) {
            HStack {
                Text("最近阅读").font(.headline)
                Spacer()
                if !reader.history.records.isEmpty {
                    Button { confirmClear = true } label: { Image(systemName: "ellipsis.circle") }
                        .buttonStyle(.plain).help("清除阅读记录").accessibilityLabel("清除阅读记录")
                }
            }.padding(15)
            if reader.history.records.isEmpty {
                Spacer()
                Text("打开过的 PDF 会显示在这里。").font(.callout).foregroundStyle(.secondary)
                Spacer()
            } else {
                List(reader.history.records) { record in
                    Button { reader.open(record.url) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "doc.richtext").font(.title3).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(record.title).lineLimit(2).truncationMode(.middle)
                                Text("第 \(record.page + 1) 页，共 \(record.count) 页")
                                    .font(.caption).foregroundStyle(.secondary)
                                ProgressView(value: record.fraction).controlSize(.mini)
                            }
                        }.padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(record.url.path)
                    .contextMenu {
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([record.url]) }
                        Button("移除记录和书签", role: .destructive) { reader.forget(record.url) }
                    }
                }.listStyle(.sidebar)
            }
        }
    }

    private var navigation: some View {
        VStack(spacing: 0) {
            Picker("导航", selection: $reader.panel) {
                ForEach(Panel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).padding(12)
            switch reader.panel {
            case .pages: Thumbnails(pdf: reader.view)
            case .outline:
                if reader.chapters.isEmpty { hint("此文档没有目录", "list.bullet.indent") }
                else {
                    List(reader.chapters, children: \.children) { chapter in
                        Button { reader.go(chapter) } label: {
                            HStack {
                                Text(chapter.label).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer()
                                if let page = chapter.page { Text(String(page + 1)).foregroundStyle(.secondary) }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).help(chapter.label)
                    }
                }
            case .bookmarks:
                if let record = reader.current, !record.bookmarks.isEmpty {
                    List(record.bookmarks, id: \.self) { page in
                        Button { reader.go(page) } label: {
                            Label("第 \(page + 1) 页", systemImage: "bookmark.fill")
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                } else { hint("按 ⌘D 添加当前页", "bookmark") }
            }
        }
    }

    private func hint(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.title)
            Text(title).font(.callout).multilineTextAlignment(.center)
        }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity).padding()
    }

    private var searchPanel: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("搜索文档文字", text: $reader.query).focused($searchFocus)
                    .textFieldStyle(.roundedBorder).onSubmit { reader.step(1) }
                Button("完成", action: reader.stopSearch).buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }.padding(12)
            HStack {
                if reader.finding { ProgressView().controlSize(.small) }
                Text(reader.matches.isEmpty ? "0 处匹配" : "\((reader.selected ?? 0) + 1) / \(reader.matches.count)")
                    .monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button { reader.step(-1) } label: { Image(systemName: "chevron.up") }.help("上一处  ⇧⌘G")
                Button { reader.step(1) } label: { Image(systemName: "chevron.down") }.help("下一处  ⌘G")
            }.buttonStyle(.borderless).disabled(reader.matches.isEmpty).padding(.horizontal, 14).padding(.bottom, 7)
            if reader.limited { Text("仅显示前 2,000 处，请缩小搜索范围。").font(.caption).foregroundStyle(.secondary) }
            if reader.matches.isEmpty {
                if reader.finding { Spacer() }
                else { hint(reader.query.isEmpty ? "输入要查找的文字" : "没有匹配项。扫描件可能没有文字层。", "magnifyingglass") }
            } else {
                ScrollViewReader { scroll in
                    List(reader.matches) { match in
                        Button { reader.select(match.id) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("第 \(match.page + 1) 页").font(.caption).foregroundStyle(.secondary)
                                Text(match.text).multilineTextAlignment(.leading).lineLimit(3)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).contentShape(Rectangle())
                        }.buttonStyle(.plain).id(match.id)
                        .listRowBackground(reader.selected == match.id ? Color.accentColor.opacity(0.17) : Color.clear)
                    }
                    .onChange(of: reader.selected) { _, value in if let value { scroll.scrollTo(value) } }
                }
            }
        }.onAppear { searchFocus = true }
    }

    private func controls(_ record: ReadingRecord) -> some View {
        HStack(spacing: 13) {
            Button { reader.go(record.page - 1) } label: { Image(systemName: "chevron.left") }
                .disabled(record.page == 0).help("上一页")
            TextField("页码", text: $pageText).multilineTextAlignment(.center).frame(width: 52)
                .focused($pageFocus).onSubmit {
                    if let page = Int(pageText), (1...record.count).contains(page) { reader.go(page - 1) }
                    pageFocus = false
                }
            Text("/ \(record.count)").foregroundStyle(.secondary)
            Button { reader.go(record.page + 1) } label: { Image(systemName: "chevron.right") }
                .disabled(record.page + 1 >= record.count).help("下一页")
            Spacer()
            Button { reader.view.zoomOut(nil) } label: { Image(systemName: "minus.magnifyingglass") }.help("缩小")
            Button("\(reader.zoom)%") { reader.view.scaleFactor = 1 }.help("实际大小")
            Button { reader.view.zoomIn(nil) } label: { Image(systemName: "plus.magnifyingglass") }.help("放大")
            Divider().frame(height: 16)
            Button { reader.view.autoScales = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .help("适合窗口  ⌘0")
        }.monospacedDigit().buttonStyle(.borderless).padding(.horizontal, 19).frame(height: 42)
    }
}

private struct DocumentView: NSViewRepresentable {
    let pdf: PDFView
    func makeNSView(context: Context) -> PDFView { pdf }
    func updateNSView(_ view: PDFView, context: Context) {}
}

private struct Thumbnails: NSViewRepresentable {
    let pdf: PDFView
    func makeNSView(context: Context) -> PDFThumbnailView {
        let view = PDFThumbnailView()
        view.thumbnailSize = NSSize(width: 145, height: 175)
        view.pdfView = pdf
        return view
    }
    func updateNSView(_ view: PDFThumbnailView, context: Context) {}
    static func dismantleNSView(_ view: PDFThumbnailView, coordinator: ()) { view.pdfView = nil }
}
