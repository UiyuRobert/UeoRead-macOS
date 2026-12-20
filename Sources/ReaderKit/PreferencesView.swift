import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable {
    case appearance = "外观", reading = "阅读", models = "模型", sync = "同步与解析", storage = "本机"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .appearance: "circle.lefthalf.filled"
        case .reading: "book"
        case .models: "sparkles"
        case .sync: "arrow.triangle.2.circlepath"
        case .storage: "internaldrive"
        }
    }
}

@MainActor
struct PreferencesView: View {
    @Bindable var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerPalette) private var colors
    @State private var tab: SettingsPane
    @State private var visited: Set<SettingsPane>
    @FocusState private var focused: SettingsPane?
    @State private var message = ""
    @State private var busy = false
    @State private var proxy = NetworkPreferences()

    init(model: LibraryModel, initial: SettingsPane = .appearance) {
        self.model = model
        _tab = State(initialValue: initial)
        _visited = State(initialValue: [initial])
    }

    var body: some View {
        HStack(spacing: 0) {
            navigation
            colors.line.frame(width: 0.5)
            VStack(spacing: 0) {
                HStack {
                    Text(tab.rawValue).font(.system(size: 18, weight: .semibold)).foregroundStyle(colors.ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
                        .buttonStyle(ReaderActionStyle()).disabled(busy)
                }.padding(.horizontal, 22).frame(height: 60)
                colors.line.frame(height: 0.5)
                // Mount forms on demand, keeping drafts alive when switching panes.
                ZStack {
                    ForEach(SettingsPane.allCases.filter { visited.contains($0) }) { pane in
                        content(pane)
                            .scrollContentBackground(.hidden).scrollIndicators(.hidden)
                            .disabled(pane != tab).allowsHitTesting(pane == tab)
                            .accessibilityHidden(pane != tab)
                            .opacity(pane == tab ? 1 : 0)
                            .zIndex(pane == tab ? 1 : 0)
                    }
                }
                if !message.isEmpty {
                    colors.line.frame(height: 0.5)
                    Text(message).textSelection(.enabled).font(.callout).foregroundStyle(colors.secondary)
                        .lineLimit(3).help(message).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22).padding(.vertical, 11)
                }
            }.background(colors.canvas).overlay(alignment: .leading) { SidebarEdge(leading: true) }
        }
        .frame(width: 744, height: 600)
        .interactiveDismissDisabled(busy)
        .onAppear {
            if let value = try? model.paths.read(NetworkPreferences.self, name: "proxy-settings.json") {
                proxy = value
            }
        }
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("设置").font(.system(size: 16, weight: .semibold)).foregroundStyle(colors.ink)
                .padding(.leading, 12).frame(height: 59)
            ForEach(SettingsPane.allCases) { pane in
                let selected = pane == tab
                Button { select(pane) } label: {
                    HStack(spacing: 9) {
                        Image(systemName: pane.symbol).frame(width: 18)
                        Text(pane.rawValue)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? colors.selectionInk : colors.ink)
                    .padding(.horizontal, 11).frame(height: 34)
                }
                .buttonStyle(ReaderRowStyle(selected: selected)).disabled(busy)
                .focused($focused, equals: pane)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 10).frame(width: 162).background(colors.rail)
        .onMoveCommand { direction in
            guard !busy, direction == .up || direction == .down,
                  let index = SettingsPane.allCases.firstIndex(of: focused ?? tab) else { return }
            let next = index + (direction == .up ? -1 : 1)
            guard SettingsPane.allCases.indices.contains(next) else { return }
            let pane = SettingsPane.allCases[next]
            select(pane)
            focused = pane
        }
    }

    private func select(_ pane: SettingsPane) {
        guard tab != pane else { return }
        message = ""
        visited.insert(pane)
        tab = pane
    }

    @ViewBuilder private func content(_ pane: SettingsPane) -> some View {
        switch pane {
        case .appearance: appearance
        case .reading: reading
        case .models: AISettings(model: model, busy: $busy, message: $message)
        case .sync: SyncSettings(model: model, busy: $busy, message: $message)
        case .storage: storage
        }
    }

    private var appearance: some View {
        Form {
            Section("主题") {
                AppearanceOptions(model: model)
                if ReaderAppearance(model.settings) == .system {
                    Picker("系统浅色时", selection: string("systemLightMode", "light")) {
                        Text("浅色").tag("light")
                        Text("纸张").tag("sepia")
                    }
                    Picker("系统深色时", selection: string("systemDarkContrast", "soft")) {
                        Text("石墨").tag("soft")
                        Text("纯黑").tag("high")
                    }
                }
                Picker("深色 PDF 插图", selection: string("pdfDarkImageMode", "adaptive")) {
                    Text("自适应").tag("adaptive")
                    Text("保留原色").tag("preserve")
                    Text("反色").tag("invert")
                }
                Toggle("减少动态效果", isOn: flag("reducedMotion"))
            }
            Section("文库") {
                Toggle("在标签页中打开文档", isOn: flag("documentTabs", true))
                Toggle("显示已保存的标题译名", isOn: Binding(
                    get: { model.preferences.flag("showBilingualTitles") },
                    set: { model.setPreference("showBilingualTitles", .bool($0)) }
                ))
                Picker("首选文库", selection: Binding(
                    get: { model.preferences.text("primaryMode", "papers") },
                    set: { model.setPreference("primaryMode", .string($0)) }
                )) {
                    Text("论文库").tag("papers")
                    Text("书库").tag("books")
                }
            }
        }.formStyle(.grouped)
    }

    private var reading: some View {
        Form {
            Section("原文排版") {
                fontPicker("原文字体", "fontFamily")
                slider("字号", "fontSize", 1.15, 0.75...2.2, 0.05)
                slider("行距", "lineHeight", 1.8, 1.1...2.6, 0.1)
                slider("左右边距", "readingMargin", 32, 8...96, 4)
            }
            Section("译文与助手") {
                fontPicker("译文字体", "translationFontFamily")
                slider("译文字号", "translationFontSize", 1, 0.75...2.2, 0.05)
                fontPicker("助手字体", "assistantFontFamily")
                slider("助手字号", "assistantFontScale", 1, 0.8...1.7, 0.05)
                Picker("助手字重", selection: string("assistantFontWeight", "normal")) {
                    Text("常规").tag("normal")
                    Text("加粗").tag("bold")
                }
            }
            Section("选择和批注") {
                Toggle("选中文字或批注时自动复制", isOn: flag("autoCopySelection"))
                Toggle("点击段落时聚焦原文", isOn: flag("blockFocus", true))
                Toggle("关联原文与译文批注", isOn: flag("linkTranslationAnnotations", true))
            }
            Section("翻译与内容处理") {
                Stepper("自动翻译上限  \(model.settings.int("autoTranslateMaxPages")) 页",
                        value: integer("autoTranslateMaxPages", 0), in: 0...150, step: 10)
                Text("设为 0 时仅解析新导入的论文，翻译需手动启动。").font(.caption).foregroundStyle(.secondary)
                Stepper("并行翻译任务  \(model.settings.int("textTranslationConcurrency", 3))",
                        value: integer("textTranslationConcurrency", 3), in: 1...5)
                Stepper("公式与表格处理任务  \(model.settings.int("formulaConcurrency", 4))",
                        value: integer("formulaConcurrency", 4), in: 1...5)
                Toggle("自动生成概要", isOn: flag("autoGenerateOverview"))
                Toggle("使用公式原图", isOn: flag("formulaOriginal"))
                Toggle("使用表格原图", isOn: flag("tableOriginal", true))
            }
        }.formStyle(.grouped)
    }

    private var storage: some View {
        Form {
            Section("本地书库") {
                LabeledContent("位置") { Text(model.library.path).lineLimit(2).textSelection(.enabled) }
                HStack {
                    Button("在 Finder 中显示") { NSWorkspace.shared.open(model.library) }
                    Button("导出诊断日志…", action: exportDiagnostics)
                }
            }
            Section("网络代理") {
                Picker("连接方式", selection: $proxy.mode) {
                    Text("跟随系统").tag("system")
                    Text("不使用代理").tag("direct")
                    Text("手动配置").tag("manual")
                }.pickerStyle(.segmented)
                if proxy.mode == "manual" {
                    TextField("主机", text: Binding(get: { proxy.host ?? "" }, set: { proxy.host = $0 }))
                    TextField("端口", value: $proxy.port, format: .number.grouping(.never))
                }
                Button("保存代理配置") {
                    do {
                        try model.paths.write(proxy.validated(), name: "proxy-settings.json")
                        message = "代理配置将在下次启动后生效。"
                    } catch { message = error.localizedDescription }
                }
            }
            Section("应用") {
                LabeledContent("UeoRead", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                LabeledContent("桌面界面", value: "SwiftUI · AppKit")
                LabeledContent("文档内容", value: "系统 WebKit · PDF.js · epub-web")
            }
        }.formStyle(.grouped)
    }

    private func string(_ key: String, _ fallback: String) -> Binding<String> {
        Binding(get: { model.settings.text(key, fallback) }, set: { model.setSetting(key, .string($0)) })
    }
    private func integer(_ key: String, _ fallback: Int) -> Binding<Int> {
        Binding(get: { model.settings.int(key, fallback) }, set: { model.setSetting(key, .number(Double($0))) })
    }
    private func flag(_ key: String, _ fallback: Bool = false) -> Binding<Bool> {
        Binding(get: { model.settings.flag(key, fallback) }, set: { model.setSetting(key, .bool($0)) })
    }
    private func slider(_ title: String, _ key: String, _ fallback: Double,
                        _ range: ClosedRange<Double>, _ step: Double) -> some View {
        let value = Binding(get: { model.settings.number(key, fallback) }, set: { model.setSetting(key, .number($0)) })
        return LabeledContent(title) {
            Slider(value: value, in: range, step: step).frame(width: 205)
            Text(value.wrappedValue, format: .number.precision(.fractionLength(0...2)))
                .monospacedDigit().frame(width: 46, alignment: .trailing)
        }
    }
    private static let fonts = NSFontManager.shared.availableFontFamilies.sorted()
    private func fontPicker(_ name: String, _ key: String) -> some View {
        Picker(name, selection: string(key, key == "assistantFontFamily" ? "sans-serif" : "serif")) {
            Text("系统无衬线体").tag("sans-serif")
            Text("衬线体").tag("serif")
            Divider()
            ForEach(Self.fonts, id: \.self) { Text($0).tag($0) }
        }
    }
    private func exportDiagnostics() {
        let save = NSSavePanel()
        save.nameFieldStringValue = "UeoRead-diagnostics.zip"
        save.begin { response in
            guard response == .OK, let file = save.url else { return }
            busy = true
            Task {
                defer { busy = false }
                do {
                    let data = try await model.api.data("/api/diagnostics/export")
                    try data.write(to: file, options: .atomic)
                    message = "诊断日志已导出。"
                } catch { message = error.localizedDescription }
            }
        }
    }
}
