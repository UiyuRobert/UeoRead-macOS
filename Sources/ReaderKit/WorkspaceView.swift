import AppKit
import SwiftUI

@MainActor
struct WorkspaceView: View {
    let model: LibraryModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = ReaderPalette(settings: model.settings, systemDark: scheme == .dark, highContrast: contrast == .increased)
        WorkspaceContent(model: model)
            .environment(\.readerPalette, palette)
            .tint(palette.accent)
            .onChange(of: model.settings.text("appearance"), initial: true) { _, name in
                NSApp.appearance = name == "system" || name.isEmpty ? nil :
                    NSAppearance(named: name == "dark" ? .darkAqua : .aqua)
            }
    }
}

@MainActor
private struct WorkspaceContent: View {
    @Bindable var model: LibraryModel
    @Environment(\.readerPalette) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing: 0) {
            if !model.tabs.isEmpty || !model.showSidebar {
                tabStrip
                colors.line.frame(height: 0.5)
            }
            if let tab = model.current {
                ReadingView(tab: tab, model: model).id(tab.id)
            } else {
                LibraryView(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(colors.canvas)
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                Text(notice).font(.callout).padding(.horizontal, 15).padding(.vertical, 9)
                    .background(.thickMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.09), radius: 5, y: 2).padding(.bottom, 34)
                    .allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(reduced || model.settings.flag("reducedMotion") ? nil : .easeOut(duration: 0.14), value: model.notice)
        .sheet(isPresented: $model.showQuickFind) { QuickOpen(model: model) }
        .sheet(isPresented: $model.showReferenceImport) { ReferenceImport(model: model) }
        .sheet(item: $model.settingsPane) { PreferencesView(model: model, initial: $0) }
        .sheet(isPresented: $model.showHelp) { NativeHelpView() }
        .sheet(isPresented: $model.showRelease, onDismiss: { model.acknowledgeRelease() }) {
            ReleaseView(version: ReleaseInfo.current, items: ReleaseInfo.items)
        }
        .alert("未能完成操作", isPresented: Binding(
            get: { model.problem != nil },
            set: { if !$0 { model.problem = nil } }
        )) { Button("好") { model.problem = nil } } message: { Text(model.problem ?? "") }
        .alert("检测到长篇 PDF", isPresented: Binding(
            get: { !model.pendingLarge.isEmpty }, set: { _ in }
        )) {
            Button("导入书库") { model.confirmLarge(.books) }
            Button("仍作为论文") { model.confirmLarge(.papers) }
            Button("取消", role: .cancel) { model.confirmLarge(nil) }
        } message: {
            Text(model.pendingLarge.prefix(4).map { "\($0.file.lastPathComponent) · \($0.pages) 页" }.joined(separator: "\n")
                 + "\n书库可按章节解析和翻译。论文库将进行全文解析。")
        }
        .environment(\.openURL, OpenURLAction { url in
            if ["https", "http"].contains(url.scheme) { model.openExternal(url); return .handled }
            if let link = ReaderLink(url) { model.follow(link); return .handled }
            return .discarded
        })
        .ignoresSafeArea(.container, edges: .top)
    }

    private var tabStrip: some View {
        HStack(spacing: 5) {
            Color.clear.frame(width: 83).allowsHitTesting(false)
            ToolButton("sidebar.left", "显示或隐藏侧栏") {
                if let tab = model.current {
                    tab.showLeft.toggle()
                    var layout = model.settings.fields("readerLayout")
                    layout["navigationOpen"] = .bool(tab.showLeft)
                    model.setSetting("readerLayout", .object(layout))
                } else { model.showSidebar.toggle() }
            }
            if !model.tabs.isEmpty {
                colors.line.frame(width: 1, height: 17).padding(.horizontal, 5)
                Button { model.showLibrary() } label: {
                    Label("文库", systemImage: "books.vertical")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(model.current == nil ? colors.selectionInk : colors.secondary)
                        .padding(.horizontal, 11).frame(height: 30)
                        .background(model.current == nil ? colors.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(model.current == nil ? .isSelected : [])
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 4) {
                            ForEach(model.tabs) { tab in
                                WorkspaceTab(tab: tab, model: model).id(tab.id)
                            }
                        }.padding(.vertical, 3)
                    }.scrollIndicators(.hidden)
                        .onChange(of: model.current?.id, initial: true) { _, id in
                            if let id { proxy.scrollTo(id, anchor: .center) }
                        }
                }.frame(height: 36)
            }
            Spacer(minLength: 12)
            Button { model.showQuickFind = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                    Text("快速查找")
                    Text("⌘K").font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(colors.muted)
                }.font(.system(size: 12)).foregroundStyle(colors.secondary)
                    .padding(.horizontal, 9).frame(height: 27).background(colors.well, in: RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain).help("快速查找文档  ⌘K")
            if model.current != nil || !model.showSidebar {
                ToolButton("plus", "导入文件  ⌘O") { model.chooseFiles() }
                ToolButton("gearshape", "设置  ⌘,") { model.settingsPane = .appearance }
            }
        }
        .padding(.trailing, 15).frame(height: 46)
        .background(WindowDragSurface()).background(colors.chrome)
    }
}

@MainActor
private struct WorkspaceTab: View {
    let tab: ReadingTab
    let model: LibraryModel
    @Environment(\.readerPalette) private var colors
    @State private var hovered = false
    @State private var closeHovered = false

    var body: some View {
        let selected = model.current === tab
        return HStack(spacing: 6) {
            Button { model.switchTo(tab) } label: {
                HStack(spacing: 6) {
                    if tab.chat.busy { ProgressView().controlSize(.mini) }
                    else { Image(systemName: tab.document.symbol).foregroundStyle(selected ? colors.accent : colors.muted) }
                    Text(tab.document.title).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(selected ? colors.ink : colors.secondary)
                }.frame(width: 160, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            Button { model.close(tab) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(closeHovered ? colors.ink : colors.muted)
                    .frame(width: 18, height: 18)
                    .background(closeHovered ? colors.hover : .clear, in: Circle())
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("关闭 " + tab.document.title)
                .onHover { closeHovered = $0 }
        }
        .font(.system(size: 12.5, weight: selected ? .medium : .regular))
        .padding(.leading, 10).padding(.trailing, 6).frame(height: 31)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(selected ? colors.raised : hovered ? colors.hover : .clear)
                .shadow(color: .black.opacity(selected ? 0.08 : 0), radius: 2, y: 1)
        }
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? colors.line : .clear, lineWidth: 0.6))
        .onHover { hovered = $0 }
        .help(tab.document.title)
        .contextMenu {
            Button("关闭此标签页") { model.close(tab) }
            Button("关闭其他标签页") { for other in model.tabs where other !== tab { model.close(other) } }
            Divider()
            Button("在 Finder 中显示") { model.reveal(tab.document) }
            Button("复制阅读链接") { model.copyLink(tab.document, page: tab.position["page"]?.number.flatMap(Int.init(exactly:))) }
        }
    }
}

struct WindowDragSurface: NSViewRepresentable {
    final class DragArea: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) }
            else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> DragArea { DragArea() }
    func updateNSView(_ view: DragArea, context: Context) {}
}

@MainActor
struct QuickOpen: View {
    let model: LibraryModel
    @State private var query = ""
    @State private var selected: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerPalette) private var colors

    var body: some View {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let results = terms.isEmpty ? model.index.all : model.index.all.filter { item in
            terms.allSatisfy { item.searchIndex.contains($0) }
        }
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium))
                    .foregroundStyle(colors.accent)
                TextField("", text: $query, prompt: Text("搜索标题、作者或标签").foregroundColor(colors.muted))
                    .font(.system(size: 16)).foregroundStyle(colors.ink)
                    .textFieldStyle(.plain).focused($focused).accessibilityLabel("快速查找")
                    .onSubmit { open(results) }
                    .onKeyPress(.downArrow) { step(1, results); return .handled }
                    .onKeyPress(.upArrow) { step(-1, results); return .handled }
                    .onChange(of: query) { _, _ in selected = results.first?.id }
                if !query.isEmpty {
                    ToolButton("xmark.circle.fill", "清空搜索") { query = ""; focused = true }
                }
                Button { dismiss() } label: {
                    Text("esc").font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(colors.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(colors.well, in: RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("关闭查找")
            }.padding(.horizontal, 21).frame(height: 60)
            colors.line.frame(height: 0.5)
            if results.isEmpty {
                ReaderEmptyState(title: query.isEmpty ? "暂无文档" : "没有找到匹配的文档", symbol: "magnifyingglass")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(results) { doc in
                                Button { choose(doc) } label: {
                                    HStack(spacing: 12) {
                                        FileEmblem(type: doc.type)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(doc.title).font(.system(size: 13.5, weight: .medium))
                                                .foregroundStyle(colors.ink).lineLimit(1)
                                            if !doc.subtitle.isEmpty {
                                                Text(doc.subtitle).font(.callout).foregroundStyle(colors.secondary).lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                        Text(doc.isBook ? "书库" : "论文库")
                                            .font(.callout).foregroundStyle(colors.muted).fixedSize()
                                    }.padding(.horizontal, 12).frame(height: 55)
                                }
                                .buttonStyle(ReaderRowStyle(selected: selected == doc.id))
                                .accessibilityAddTraits(selected == doc.id ? .isSelected : [])
                                .id(doc.id).help(doc.title)
                            }
                        }.padding(9)
                    }.scrollIndicators(.hidden)
                        .onChange(of: selected) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
            colors.line.frame(height: 0.5)
            HStack(spacing: 13) {
                Text("\(results.count) 个结果").monospacedDigit().foregroundStyle(colors.secondary)
                if results.count > 1 { Text("↑↓  选择").foregroundStyle(colors.muted) }
                Spacer()
                ToolButton("gearshape", "设置") { dismiss(); DispatchQueue.main.async { model.settingsPane = .appearance } }
                Button { open(results) } label: {
                    HStack(spacing: 6) { Text("打开"); Image(systemName: "return").font(.caption) }
                }.buttonStyle(ReaderActionStyle()).keyboardShortcut(.defaultAction).disabled(results.isEmpty)
            }.font(.callout).padding(.horizontal, 19).frame(height: 54).background(colors.chrome)
        }.frame(width: 610, height: 472).background(colors.canvas)
        .onAppear { focused = true; selected = results.first?.id }
    }

    private func step(_ delta: Int, _ results: [Publication]) {
        guard !results.isEmpty else { return }
        let next = (results.firstIndex { $0.id == selected } ?? -1) + delta
        selected = results[min(max(0, next), results.count - 1)].id
    }

    private func open(_ results: [Publication]) {
        if let doc = results.first(where: { $0.id == selected }) ?? results.first { choose(doc) }
    }

    private func choose(_ item: Publication) {
        dismiss()
        if item.section != model.section { model.select(item.section) }
        model.open(item)
    }
}

struct NativeHelpView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerPalette) private var colors
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("UeoRead 阅读指南", systemImage: "books.vertical").font(.system(size: 18, weight: .semibold))
                .foregroundStyle(colors.ink)
            Text("双击文档开始阅读。选中文字后可在底部工具栏添加批注，或把选区带入助手。")
                .lineSpacing(4).foregroundStyle(colors.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                ForEach([["导入文件", "⌘O"], ["快速查找", "⌘K"], ["搜索当前文档", "⌘F"],
                         ["添加书签", "⌘D"], ["放大、缩小和适合宽度", "⌘+    ⌘−    ⌘0"],
                         ["关闭标签页、恢复刚关闭的标签页", "⌘W    ⇧⌘T"], ["设置", "⌘,"]], id: \.first) { item in
                    HStack {
                        Text(item[0]).foregroundStyle(colors.ink)
                        Spacer()
                        ForEach(item[1].split(separator: " "), id: \.self) { key in
                            Text(String(key)).font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(colors.secondary).padding(.horizontal, 7).frame(minWidth: 35, minHeight: 23)
                                .background(colors.raised, in: RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(colors.line, lineWidth: 0.5))
                        }
                    }
                }
            }.padding(16).background(colors.rail, in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(ReaderActionStyle())
            }
        }.padding(23).frame(width: 480).background(colors.canvas)
    }
}
