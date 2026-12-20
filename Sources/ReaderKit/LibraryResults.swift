import SwiftUI
import ImageIO

struct ReparseRequest: Identifiable {
    let id = UUID()
    let doc: Publication
    let remote: Bool
}

@MainActor
struct LibraryResults: View {
    @Bindable var model: LibraryModel
    let items: [Publication]
    @Environment(\.readerPalette) private var colors
    let trash: ([Publication]) -> Void
    let reparse: (ReparseRequest) -> Void

    var body: some View {
        Group {
            if items.isEmpty {
                VStack(spacing: 16) {
                    let emptyTrash = model.filter == .trash && model.query.isEmpty
                    ReaderEmptyState(title: emptyTrash ? "回收站为空" : model.query.isEmpty ? "暂无文档" : "没有找到匹配的文档",
                                     symbol: emptyTrash ? "trash" : model.query.isEmpty ? "books.vertical" : "magnifyingglass")
                        .fixedSize(horizontal: false, vertical: true)
                    if !model.query.isEmpty {
                        Button("清除搜索") { model.query = "" }.buttonStyle(.link).foregroundStyle(colors.accent)
                    } else if model.filter == .all {
                        Button("选择文件…") { model.chooseFiles() }.buttonStyle(ReaderActionStyle())
                            .disabled(model.importProgress != nil)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            } else if model.layout == "graph" {
                PaperNetworkView(model: model, documents: items)
            } else if model.layout == "card" {
                cards(items)
            } else {
                GeometryReader { size in
                    table(items, compact: size.size.width < 655)
                }
            }
        }
        .onDeleteCommand {
            if model.filter != .trash { trash(items.filter { model.selected.contains($0.id) }) }
        }
        .onChange(of: items.map(\.id)) { _, ids in model.selected.formIntersection(ids) }
        .dropDestination(for: URL.self) { urls, _ in
            let valid = urls.filter { model.section.accepts($0) }
            if valid.isEmpty { return false }
            model.importFiles(valid, into: model.section, folder: model.currentFolder)
            return true
        }
    }

    private func table(_ items: [Publication], compact: Bool) -> some View {
        let bilingual = model.preferences.flag("showBilingualTitles")
        return Group {
            if compact {
                Table(items, selection: $model.selected) {
                    TableColumn("标题") { doc in
                        PublicationTitle(item: doc, showTranslation: bilingual, compact: true)
                    }.width(min: 148, ideal: 190)
                    TableColumn("批注") { MarkCount(item: $0) }.width(min: 38, ideal: 45, max: 50)
                    TableColumn("状态") { doc in
                        PublicationStatus(item: doc, job: model.jobs[doc.id])
                    }.width(min: 72, ideal: 81, max: 89)
                }
            } else {
                Table(items, selection: $model.selected) {
                    TableColumn("标题") { doc in
                        PublicationTitle(item: doc, showTranslation: bilingual, compact: false)
                    }.width(min: 220, ideal: 258)
                    TableColumn("出版物") { doc in
                        Text(doc.venue.isEmpty ? (doc.isBook ? doc.categoryLabel : "—") : doc.venue)
                            .lineLimit(1).font(.system(size: 12.5)).foregroundStyle(.secondary).help(doc.venue)
                    }.width(min: 66, ideal: 95, max: 154)
                    TableColumn("年份") { doc in
                        Text(doc.year.isEmpty ? "—" : doc.year).monospacedDigit().font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }.width(min: 44, ideal: 55, max: 62)
                    TableColumn("批注") { MarkCount(item: $0) }.width(min: 40, ideal: 52, max: 60)
                    TableColumn("状态") { doc in
                        PublicationStatus(item: doc, job: model.jobs[doc.id])
                    }.width(min: 74, ideal: 85, max: 100)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(colors.canvas)
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .contextMenu(forSelectionType: String.self) { ids in
            let documents = items.filter { ids.contains($0.id) }
            if !documents.isEmpty { actions(documents) }
        } primaryAction: { ids in
            if model.filter != .trash, let id = ids.first, let doc = model.index.byID[id] { model.open(doc) }
        }
    }

    private func cards(_ items: [Publication]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 162, maximum: 221), spacing: 9)], spacing: 15) {
                ForEach(items) { doc in
                    PublicationCard(doc: doc, model: model)
                        .contextMenu { actions([doc]) }
                        .onTapGesture(count: 2) { if model.filter != .trash { model.open(doc) } }
                        .onTapGesture {
                            if NSEvent.modifierFlags.contains(.command) {
                                if !model.selected.insert(doc.id).inserted { model.selected.remove(doc.id) }
                            } else { model.selected = [doc.id] }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAction { if model.filter != .trash { model.open(doc) } }
                }
            }.padding(.horizontal, 15).padding(.vertical, 13)
        }.focusable().onKeyPress(.return) {
            if let doc = model.selectedDocument { model.open(doc); return .handled }
            return .ignored
        }
    }

    @ViewBuilder private func actions(_ docs: [Publication]) -> some View {
        if model.filter == .trash {
            Button("恢复") { model.changeTrash(docs, restore: true) }
        } else {
            if docs.count == 1, let item = docs.first {
                Button("打开") { model.open(item) }
                Button("在 Finder 中显示") { model.reveal(item) }
                Button("用系统应用打开") { model.reveal(item, open: true) }
                Divider()
                Button(item.favorite ? "取消收藏" : "收藏") { model.update(item, fields: ["favorite": .bool(!item.favorite)]) }
                Button("编辑文献信息…") { model.editing = item }
                if !item.isBook {
                    Button("附件和关联文档") { model.selected = [item.id]; model.showInspector = true }
                }
                Button("复制阅读链接") { model.copyLink(item) }
                Button("导出原文件…") { model.exportOriginal(item) }
                if !item.isBook { Button("补全文献信息") { model.lookup(item) } }
                Button("重新解析…") { reparse(ReparseRequest(doc: item, remote: false)) }
                if item.type == "pdf" {
                    Button("使用 MinerU 重新解析…") { reparse(ReparseRequest(doc: item, remote: true)) }
                    Button(item.isBook ? "移到论文库" : "移到书库") {
                        model.update(item, fields: ["library": .string(item.isBook ? "papers" : "books")])
                    }
                }
            } else {
                Button("打开选中的 \(docs.count) 份文档") { model.openBatch(docs) }
            }
            Menu("阅读状态") {
                ForEach(["unread", "reading", "done"], id: \.self) { status in
                    Button(["unread": "未读", "reading": "在读", "done": "已读"][status]!) {
                        model.run {
                            for doc in docs { _ = try await model.api.patch(doc.id, ["readingStatus": .string(status)]) }
                            try await model.refresh()
                        }
                    }
                }
            }
            Divider()
            Button("移到回收站…", role: .destructive) { trash(docs) }
        }
    }
}

@MainActor
struct PublicationCover: View {
    @Environment(\.readerPalette) private var colors
    let api: LocalAPI
    let document: Publication
    @State private var image: NSImage?
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 96
        return cache
    }()

    var body: some View {
        ZStack {
            colors.raised
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                BookplateView(document: document)
            }
        }.task(id: document.id) {
            let key = document.id as NSString
            image = Self.cache.object(forKey: key)
            guard image == nil, let data = try? await api.cover(for: document.id), !Task.isCancelled else { return }
            let thumbnail = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 480,
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary)
            }.value
            guard let thumbnail, !Task.isCancelled else { return }
            let value = NSImage(cgImage: thumbnail, size: .zero)
            Self.cache.setObject(value, forKey: key, cost: thumbnail.height * thumbnail.bytesPerRow)
            image = value
        }
    }
}
