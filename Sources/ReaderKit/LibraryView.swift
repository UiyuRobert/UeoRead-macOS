import SwiftUI

extension Publication {
    var readingStatus: String {
        switch status {
        case "done": return "已读"
        case "reading": return "在读"
        default: return "未读"
        }
    }
    var symbol: String { type == "pdf" ? "doc.richtext" : "book.closed" }
    var categoryLabel: String {
        switch raw.text("category") {
        case "book": return "图书"
        case "paper": return "论文"
        default: return "文章"
        }
    }
}

@MainActor
struct LibraryView: View {
    @Bindable var model: LibraryModel
    @State private var confirmingTrash: [Publication] = []
    @State private var reparse: ReparseRequest?
    @FocusState private var searching: Bool
    @Environment(\.readerPalette) private var colors

    var body: some View {
        let items = model.visible
        HSplitView {
            if model.showSidebar {
                LibrarySidebar(model: model)
                    .frame(minWidth: 190, idealWidth: 208, maxWidth: 232)
                    .ignoresSafeArea(.container, edges: .top)
            }
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    header(compact: proxy.size.width < 530)
                }.frame(height: 64)
                colors.line.frame(height: 0.5)
                LibraryResults(model: model, items: items, trash: { confirmingTrash = $0 }, reparse: { reparse = $0 })
                colors.line.frame(height: 0.5)
                footer(count: items.count)
            }
            .frame(minWidth: 404, maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .top)
            .background(colors.canvas)
            .overlay(alignment: .leading) { if model.showSidebar { SidebarEdge(leading: true) } }
            .overlay(alignment: .trailing) { if model.showInspector { SidebarEdge(leading: false) } }
            if model.showInspector {
                Group {
                    if let item = model.selectedDocument {
                        LibraryInspector(model: model, item: item)
                    } else {
                        VStack(spacing: 12) {
                            ToolButton("xmark", "关闭详情") { model.showInspector = false }
                                .frame(maxWidth: .infinity, alignment: .trailing)
                            ReaderEmptyState(title: model.selected.isEmpty ? "选择文档以查看详情" : "已选择 \(model.selected.count) 份文档",
                                             symbol: "doc.text.magnifyingglass")
                        }
                        .font(.callout).foregroundStyle(colors.secondary).padding(15)
                    }
                }
                .frame(minWidth: 252, idealWidth: 284, maxWidth: 310, maxHeight: .infinity)
                .ignoresSafeArea(.container, edges: .top)
                .background(colors.chrome)
            }
        }
        .sheet(item: $model.editing) { item in MetadataEditor(model: model, document: item) }
        .alert(item: $reparse) { request in
            Alert(title: Text(request.remote ? "用 MinerU 重新解析？" : "重新解析文档？"),
                  message: Text(request.remote
                    ? "将把这份 PDF 发送给 MinerU。新结果会替换本地版面，翻译和批注可能需要重新匹配。"
                    : "将更新这份文档的版面。已有译文和批注会按原文重新匹配。"),
                  primaryButton: .default(Text("继续")) {
                    model.run {
                        try await model.saves.flush()
                        let path = "/api/documents/\(request.doc.id)/reparse" + (request.remote ? "?parser=mineru" : "")
                        _ = try await model.api.data(path, method: "POST")
                        model.announce("已提交重新解析")
                    }
                  }, secondaryButton: .cancel(Text("取消")))
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusLibrarySearch)) { _ in searching = true }
        .confirmationDialog("将 \(confirmingTrash.count) 份文档移到回收站？", isPresented: Binding(
            get: { !confirmingTrash.isEmpty },
            set: { if !$0 { confirmingTrash.removeAll() } }
        )) {
            Button("移到回收站", role: .destructive) { model.changeTrash(confirmingTrash, restore: false) }
            Button("取消", role: .cancel) {}
        } message: { Text("可以从回收站恢复文档和批注。") }
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 10) {
            let section = model.section == .papers ? "论文库" : "书库"
            Text(model.filter == .all ? section : model.filter.name)
                .font(.system(size: compact ? 18 : 21, weight: .semibold))
                .foregroundStyle(colors.ink).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            Spacer(minLength: 0)
            ReaderSearchField(prompt: "筛选文档", text: $model.query, focus: $searching, shortcut: compact ? nil : "⌘F")
                .frame(minWidth: 100, idealWidth: 192, maxWidth: 242)
            Menu {
                Picker("排序", selection: $model.order) {
                    ForEach(LibraryOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.inline)
                Divider()
                Toggle("升序", isOn: $model.ascending)
                Toggle("显示译名", isOn: Binding(
                    get: { model.preferences.flag("showBilingualTitles") },
                    set: { model.setPreference("showBilingualTitles", .bool($0)) }
                ))
            } label: { Image(systemName: "arrow.up.arrow.down").foregroundStyle(colors.secondary) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(colors.secondary).frame(width: 24).help("排序与显示").accessibilityLabel("排序与显示")
            let graphAvailable = model.section == .papers && model.filter != .trash
            if compact {
                Menu {
                    Picker("布局", selection: $model.layout) {
                        Label("列表", systemImage: "list.bullet").tag("table")
                        Label("封面", systemImage: "square.grid.2x2").tag("card")
                        if graphAvailable { Label("关系图", systemImage: "point.3.connected.trianglepath.dotted").tag("graph") }
                    }.pickerStyle(.inline)
                } label: { Image(systemName: "rectangle.3.group").foregroundStyle(colors.secondary) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(colors.secondary).frame(width: 27).help("切换布局").accessibilityLabel("切换布局")
            } else {
                ReaderSegments(options: graphAvailable ? ["table", "card", "graph"] : ["table", "card"],
                               selection: $model.layout,
                               title: { ["table": "列表", "card": "封面", "graph": "关系图"][$0] ?? $0 },
                               symbol: { ["table": "list.bullet", "card": "square.grid.2x2",
                                          "graph": "point.3.connected.trianglepath.dotted"][$0] },
                               iconsOnly: true, height: 25)
                    .frame(width: graphAvailable ? 103 : 70)
            }
            ToolButton("sidebar.right", "文档详情", active: model.showInspector) { model.showInspector.toggle() }
        }
        .padding(.leading, compact ? 16 : 22).padding(.trailing, compact ? 10 : 16).frame(height: 64)
        .background(WindowDragSurface())
    }

    private func footer(count: Int) -> some View {
        HStack(spacing: 12) {
            Text("\(count) 份文档").monospacedDigit()
            if model.filter != .trash && (model.filter != .all || !model.query.isEmpty) {
                Text("共 \(model.index.counts[model.section] ?? 0) 份").monospacedDigit()
            }
            if !model.selected.isEmpty { Text("已选择 \(model.selected.count) 份") }
            Spacer()
            if let label = model.importProgress {
                ProgressView().controlSize(.small)
                Text(label)
            } else if model.pendingOpenID != nil {
                ProgressView().controlSize(.small)
                Text("等待解析")
                Button("取消打开") { model.pendingOpenID = nil }.buttonStyle(.link)
            }
            ToolButton("arrow.clockwise", "刷新文库") { model.run { try await model.refresh() } }
        }
        .foregroundStyle(colors.muted).font(.system(size: 11.5))
        .padding(.leading, 22).padding(.trailing, 13).frame(height: 33).background(colors.canvas)
    }
}

extension Notification.Name {
    static let focusLibrarySearch = Notification.Name("UeoRead.focusLibrarySearch")
    static let focusReaderSearch = Notification.Name("UeoRead.focusReaderSearch")
}
