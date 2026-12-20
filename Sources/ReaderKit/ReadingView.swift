import SwiftUI
import WebKit

private struct DocumentCanvas: NSViewRepresentable {
    let surface: DocumentSurface
    func makeNSView(context: Context) -> WKWebView { surface.webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

@MainActor
struct ReadingView: View {
    @Bindable var tab: ReadingTab
    @Bindable var model: LibraryModel
    @Environment(\.readerPalette) private var colors
    @State private var pageText = ""
    @State private var translate: Fields?
    @State private var rangeSheet = false
    @State private var retranslate = false
    @FocusState private var pageFocused: Bool

    private var currentPage: Int { tab.position.int("page", 1) }
    private var showTranslation: Binding<Bool> {
        Binding(get: { translate != nil }, set: { if !$0 { translate = nil } })
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            colors.line.frame(height: 0.5)
            GeometryReader { size in
              HSplitView {
                if tab.showLeft {
                    ReadingNavigation(tab: tab)
                        .frame(minWidth: 184, idealWidth: 220, maxWidth: 285)
                }
                ZStack {
                    colors.canvas
                    if let surface = tab.surface {
                        DocumentCanvas(surface: surface).id(ObjectIdentifier(surface))
                    }
                    if let failure = tab.failed {
                        ContentUnavailableView {
                            Label("暂时无法打开文档", systemImage: "doc.badge.exclamationmark")
                        } description: {
                            Text(failure)
                        } actions: {
                            Button("重试") { tab.resume() }
                            Button("显示原文件") { model.reveal(tab.document) }
                        }.background(colors.canvas)
                    } else if !tab.ready {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("正在排版…").font(.callout).foregroundStyle(colors.secondary)
                        }
                        .padding(.vertical, 11).padding(.horizontal, 16)
                        .background(colors.raised, in: Capsule())
                        .overlay(Capsule().strokeBorder(colors.line, lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.07), radius: 6, y: 2)
                    }
                }
                .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
                .overlay(alignment: .leading) { if tab.showLeft { SidebarEdge(leading: true) } }
                .overlay(alignment: .trailing) { if tab.inspector.isOpen { SidebarEdge(leading: false) } }
                .overlay {
                    if let anchor = tab.markTarget {
                        AnnotationCard(tab: tab, target: anchor)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let selected = tab.selection, !selected.text("text").isEmpty {
                        selectionTools(selected).padding(.horizontal, 7).padding(.bottom, 23)
                    }
                }
                if tab.inspector.isOpen {
                    let half = model.settings.fields("readerLayout").flag("assistantHalfWidth")
                    let width = min(size.size.width / 2, size.size.width - (tab.showLeft ? 530 : 345))
                    ReadingInspector(tab: tab)
                        .frame(minWidth: 262, idealWidth: 330, maxWidth: half ? .infinity : 640)
                        .frame(width: half ? max(262, width) : nil)
                }
              }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(item: $tab.noteDraft) { draft in MarkEditor(tab: tab, draft: draft) }
        .sheet(item: $tab.preview) { figure in FigureSheet(tab: tab, figure: figure) }
        .sheet(isPresented: showTranslation) {
            if let selected = translate { SelectionTranslation(tab: tab, selection: selected) }
        }
        .sheet(isPresented: $rangeSheet) { TranslationRange(tab: tab) }
        .confirmationDialog("重新翻译这份文档？", isPresented: $retranslate) {
            Button("重新翻译") { assist("retranslate") }
            Button("取消", role: .cancel) {}
        } message: { Text("会使用当前配置的模型重新处理文档，可能产生用量。") }
    }

    private var toolbar: some View {
        HStack(spacing: 5) {
            ToolButton("magnifyingglass", "文档内搜索") {
                tab.left = .search
                tab.showLeft = true
                NotificationCenter.default.post(name: .focusReaderSearch, object: nil)
            }
            if let origin = tab.previousLocation {
                ToolButton("arrow.uturn.backward", "返回跳转前位置") {
                    tab.previousLocation = nil
                    tab.go(origin)
                }
            }
            pageControls
            colors.line.frame(width: 1, height: 17).padding(.horizontal, 4)
            ToolButton("bookmark", "添加书签") { tab.annotate("bookmark") }
            Menu {
                Picker("连续标注", selection: $model.annotationTool) {
                    Label("选择文本", systemImage: "cursorarrow").tag("select")
                    Label("连续高亮", systemImage: "highlighter").tag("highlight")
                    Label("连续下划线", systemImage: "underline").tag("underline")
                    Label("连续笔记", systemImage: "square.and.pencil").tag("note")
                }.pickerStyle(.inline)
                Divider()
                Picker("颜色", selection: $tab.lastColor) {
                    ForEach(HighlightChoice.options(model.settings)) { option in
                        Text(option.label).tag(option.value)
                    }
                }
            } label: {
                Image(systemName: ["underline": "underline", "note": "square.and.pencil"][model.annotationTool] ?? "highlighter")
                    .foregroundStyle(model.annotationTool == "select" ? colors.secondary : Color(readerHex: tab.lastColor))
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 27)
                .tint(model.annotationTool == "select" ? colors.secondary : Color(readerHex: tab.lastColor))
                .help("连续标注，按 Esc 回到选择").accessibilityLabel("连续标注")
            Spacer(minLength: 4)
            ReaderSegments(options: ReadingMode.allCases,
                           selection: Binding(get: { tab.mode }, set: { tab.chooseMode($0) }),
                           title: { $0.name })
                .frame(width: 222)
            translationMenu
            if tab.exporting {
                ProgressView().controlSize(.small)
                ToolButton("xmark", "取消导出") { tab.exportTask?.cancel() }
            }
            Spacer(minLength: 4)
            ToolButton("minus.magnifyingglass", "缩小") { tab.zoom("-") }
            ToolButton("plus.magnifyingglass", "放大") { tab.zoom("+") }
            if tab.document.type == "pdf" { ToolButton("arrow.left.and.right", "适合宽度") { tab.zoom("0") } }
            colors.line.frame(width: 1, height: 17).padding(.horizontal, 4)
            ToolButton("sidebar.right", tab.inspector.isOpen ? "收起右侧栏" : "显示右侧栏（笔记、助手、概要）",
                       active: tab.inspector.isOpen) {
                tab.inspector.toggle()
            }
        }
        .padding(.horizontal, 14).frame(height: 49)
        .background(WindowDragSurface()).background(colors.canvas)
    }

    private var pageControls: some View {
        HStack(spacing: 5) {
            ToolButton("chevron.left", "上一页") { tab.move(-1) }
            if tab.pageCount > 0 {
                TextField("", text: $pageText)
                    .frame(width: 42, height: 23).multilineTextAlignment(.center).textFieldStyle(.plain)
                    .focused($pageFocused).accessibilityLabel("页码")
                    .background(colors.raised, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(pageFocused ? colors.accent : colors.line))
                    .onChange(of: currentPage, initial: true) { _, page in
                        if !pageFocused { pageText = String(page) }
                    }
                    .onChange(of: pageFocused) { _, focused in
                        if !focused { pageText = String(currentPage) }
                    }
                    .onSubmit {
                        if let page = Int(pageText), (1...tab.pageCount).contains(page) { tab.page(page) }
                        pageFocused = false
                    }
                Text("/ \(tab.pageCount)").foregroundStyle(colors.secondary)
            } else {
                Text(tab.percentage, format: .percent.precision(.fractionLength(0))).foregroundStyle(colors.secondary)
            }
            ToolButton("chevron.right", "下一页") { tab.move(1) }
        }
        .font(.system(size: 12.5, weight: .medium, design: .rounded)).monospacedDigit()
        .padding(2).background(colors.well, in: RoundedRectangle(cornerRadius: 10))
    }

    private var translationMenu: some View {
        Menu {
            if !tab.processing.text("detail").isEmpty { Text(tab.processing.text("detail")) }
            if tab.document.type == "epub" {
                Button("翻译当前章节") {
                    let fields = tab.position.filter { ["type", "href", "blockId", "start", "end"].contains($0.key) }
                    model.run {
                        _ = try await tab.api.send("/api/documents/\(tab.id)/translations/chapter", ["location": fields])
                        model.announce("已提交章节翻译")
                    }
                }.disabled(tab.position.text("href").isEmpty)
            } else if tab.document.isBook {
                Button("选择翻译页码…") { rangeSheet = true }
            } else {
                Button("开始翻译") { assist("start") }
                Button("重新翻译…") { retranslate = true }
            }
            if ["running", "queued"].contains(tab.processing.text("status")) {
                Button("暂停翻译") { assist("pause") }
            } else if ["waiting", "paused", "failed"].contains(tab.processing.text("status")) {
                Button("继续翻译") { assist("resume") }
            }
            Divider()
            Button("交换原文与译文") {
                var layout = model.settings.fields("readerLayout")
                layout["swapped"] = .bool(!layout.flag("swapped"))
                model.setSetting("readerLayout", .object(layout))
            }
            Button(model.settings.fields("readerLayout").flag("stacked") ? "左右对照" : "上下对照") {
                var layout = model.settings.fields("readerLayout")
                layout["stacked"] = .bool(!layout.flag("stacked"))
                model.setSetting("readerLayout", .object(layout))
            }
            if tab.document.type == "pdf" {
                Toggle("原文重排", isOn: Binding(
                    get: { model.settings.flag("sourceReflow") },
                    set: { model.setSetting("sourceReflow", .bool($0)) }
                ))
            }
        } label: { Image(systemName: "character.book.closed") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(colors.secondary)
            .frame(width: 29).help("翻译与对照设置").accessibilityLabel("翻译与对照设置")
    }

    private func assist(_ action: String) {
        model.run {
            let data = try await tab.api.send("/api/documents/\(tab.id)/assistance", ["action": action])
            tab.applyProcessing(try JSONDecoder().decode(Fields.self, from: data))
            model.announce(tab.processing.text("detail", "已更新翻译状态"))
        }
    }

    private func selectionTools(_ selection: Fields) -> some View {
        HStack(spacing: 3) {
            ToolButton("doc.on.doc", "复制") { tab.copy(selection.text("text")) }
            Menu {
                ForEach(HighlightChoice.options(model.settings)) { option in
                    Button { tab.annotate("highlight", color: option.value) } label: {
                        Label(option.label, systemImage: "circle.fill").foregroundStyle(Color(readerHex: option.value))
                    }
                }
            } label: { Circle().fill(Color(readerHex: tab.lastColor)).frame(width: 15, height: 15) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 23)
                .tint(Color(readerHex: tab.lastColor)).help("高亮颜色").accessibilityLabel("高亮颜色")
            ToolButton("highlighter", "高亮") { tab.annotate("highlight") }
            ToolButton("underline", "下划线") { tab.annotate("underline") }
            ToolButton("square.and.pencil", "写批注") { tab.annotate("note") }
            ToolButton("questionmark.bubble", "记录问题") { tab.annotate("question") }
            colors.line.frame(width: 1, height: 17).padding(.horizontal, 3)
            ToolButton("character.bubble", "翻译选区") { translate = selection }
            ToolButton("sparkles", "引用到助手") { tab.ask(selection) }
            ToolButton("xmark", "取消选择") { tab.selection = nil; tab.surface?.perform("clear") }
        }
        .padding(.horizontal, 10).padding(.vertical, 6).background(colors.raised, in: Capsule())
        .overlay(Capsule().strokeBorder(colors.line, lineWidth: 0.8))
        .shadow(color: .black.opacity(colors.isDark ? 0.28 : 0.14), radius: 8, y: 3)
    }
}

@MainActor
private struct AnnotationCard: View {
    let tab: ReadingTab
    let target: Fields
    @Environment(\.readerPalette) private var colors
    @State private var index = 0
    var body: some View {
        let items = target.strings("ids").compactMap { key in tab.annotations.first { $0.text("id") == key } }
        if !items.isEmpty {
            let item = items[min(index, items.count - 1)]
            let point = target.fields("anchor")
            GeometryReader { view in
                let width = min(335, view.size.width - 24)
                let x = min(max(10, point.number("x") - width / 2), view.size.width - width - 10)
                let bottom = point.number("bottom") + 10
                let y = bottom + 260 < view.size.height ? bottom : max(8, min(view.size.height - 260, point.number("top") - 270))
                let swatch = Color(readerHex: item.text("color"))
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Circle().fill(swatch).frame(width: 10, height: 10)
                        Text(item.fields("location").readingLabel).font(.callout.weight(.medium))
                            .foregroundStyle(colors.secondary).lineLimit(1)
                        Spacer()
                        if items.count > 1 {
                            ToolButton("chevron.left", "上一条") { index = (index + items.count - 1) % items.count }
                            Text("\(index + 1) / \(items.count)").font(.caption)
                            ToolButton("chevron.right", "下一条") { index = (index + 1) % items.count }
                        }
                        ToolButton("xmark", "关闭批注") { tab.markTarget = nil }
                    }
                    if !item.text("quote").isEmpty {
                        Text(item.text("quote")).lineLimit(3).lineSpacing(3).textSelection(.enabled)
                            .foregroundStyle(colors.secondary).padding(.leading, 10)
                            .overlay(alignment: .leading) { Capsule().fill(swatch).frame(width: 3) }
                    }
                    if !item.text("note").isEmpty {
                        ScrollView { ChatMarkdown(source: ChatText(value: item.text("note")), api: tab.api) }
                            .scrollIndicators(.hidden).frame(maxHeight: 88)
                    }
                    HStack {
                        ToolButton("square.and.pencil", "编辑批注") { tab.edit(item) }
                        ToolButton("doc.on.doc", "复制") { tab.copy(item.text("quote").isEmpty ? item.text("note") : item.text("quote")) }
                        ToolButton("text.bubble", "引用到助手") { tab.askAbout(item) }.disabled(item.text("quote").isEmpty)
                        Spacer()
                        ToolButton("trash", "删除批注") { tab.markTarget = nil; tab.remove(item) }
                    }
                }
                .padding(12).frame(width: width)
                .background(colors.raised, in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(colors.line, lineWidth: 0.8))
                .shadow(color: .black.opacity(0.15), radius: 10, y: 4).offset(x: x, y: y)
            }.id(item.text("id") + String(index))
        }
    }
}

@MainActor
struct MarkEditor: View {
    let tab: ReadingTab
    let choices: [HighlightChoice]
    @State private var draft: NoteDraft
    @FocusState private var editing: Bool
    @Environment(\.readerPalette) private var colors
    @Environment(\.dismiss) private var dismiss

    init(tab: ReadingTab, draft: NoteDraft) {
        self.tab = tab
        choices = HighlightChoice.options(tab.model?.settings ?? [:], including: draft.color)
        _draft = State(initialValue: draft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            let question = draft.kind == "question"
            Label(question ? "记录问题" : "编辑批注", systemImage: question ? "questionmark.bubble" : "square.and.pencil")
                .font(.system(size: 17, weight: .semibold)).foregroundStyle(colors.ink)
            let quote = draft.source.text("text", draft.source.text("quote"))
            if !quote.isEmpty {
                Text(quote).lineLimit(4).lineSpacing(3).textSelection(.enabled)
                    .foregroundStyle(colors.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Capsule().fill(Color(readerHex: draft.color)).frame(width: 3) }
            }
            TextEditor(text: $draft.note).font(.system(size: 14)).foregroundStyle(colors.ink).lineSpacing(5)
                .focused($editing).accessibilityLabel(question ? "问题" : "批注内容")
                .scrollContentBackground(.hidden).scrollIndicators(.hidden)
                .padding(10).background(colors.raised, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(editing ? colors.accent.opacity(0.65) : colors.line))
                .frame(minHeight: 100)
            HStack(spacing: 12) {
                colorPicker
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(question && draft.existingID == nil ? "保存并带入助手" : "保存") { tab.save(draft) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(ReaderActionStyle()).fixedSize()
                    .disabled(tab.writingMark || (draft.existingID == nil && draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }.padding(22).frame(width: 524, height: 336).background(colors.canvas)
            .onAppear { editing = true }
    }

    private var colorPicker: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                ForEach(choices) { option in
                    ReaderSwatch(name: option.label, hex: option.value,
                                 selected: draft.color.lowercased() == option.id, outline: colors.secondary) {
                        draft.color = option.value
                    }.help(option.label)
                }
            }
        }.scrollIndicators(.hidden).frame(height: 32)
    }
}

@MainActor
private struct SelectionTranslation: View {
    let tab: ReadingTab
    let selection: Fields
    @State private var translated = ""
    @State private var failure = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerPalette) private var colors
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("选区翻译", systemImage: "character.bubble").font(.system(size: 17, weight: .semibold))
                .foregroundStyle(colors.ink)
            ScrollView {
                Text(selection.text("text")).textSelection(.enabled).foregroundStyle(colors.secondary)
                    .lineSpacing(4).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(13).background(colors.well, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.bottom, 12)
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
                else if translated.isEmpty { ProgressView().padding() }
                else { ChatMarkdown(source: ChatText(value: translated), api: tab.api) }
            }.scrollIndicators(.hidden)
            HStack {
                Button("复制译文") { tab.copy(translated) }.disabled(translated.isEmpty)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ReaderActionStyle())
            }
        }.padding(22).frame(width: 520, height: 390).background(colors.canvas)
        .task {
            do {
                var input = selection.fields("context")
                input["text"] = selection["text"]
                let data = try await tab.api.send("/api/translate-selection", input)
                translated = try JSONDecoder().decode(Fields.self, from: data).text("text")
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}

@MainActor
private struct TranslationRange: View {
    let tab: ReadingTab
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerPalette) private var colors
    @State private var start = 1
    @State private var end = 1
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("选择翻译页码").font(.system(size: 17, weight: .semibold)).foregroundStyle(colors.ink)
            HStack {
                Text("从")
                TextField("开始页", value: $start, format: .number)
                Text("到")
                TextField("结束页", value: $end, format: .number)
                Text("共 \(tab.pageCount) 页").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("开始翻译") {
                    tab.model?.run {
                        _ = try await tab.api.send("/api/documents/\(tab.id)/translations/range", ["fromPage": start, "toPage": end])
                        tab.model?.announce("已提交页码范围翻译")
                    }
                    dismiss()
                }.keyboardShortcut(.defaultAction).buttonStyle(ReaderActionStyle())
                    .disabled(start < 1 || start > end || end > tab.pageCount)
            }
        }.padding(22).frame(width: 390).background(colors.canvas)
        .onAppear { start = max(1, tab.position.int("page", 1)); end = start }
    }
}
