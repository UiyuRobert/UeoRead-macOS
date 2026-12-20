import SwiftUI

@MainActor
final class ConnectorShelf: ObservableObject {
    @Published private(set) var papers: [SavedPaper] = []
    @Published private(set) var state = ConnectorServer.State.starting
    @Published var showing = false
    @Published var failure = false
    private let setting = "UeoReadPDF.connector.disabled"
    private(set) lazy var root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("UeoRead PDF/Imports", isDirectory: true)
    private lazy var server = ConnectorServer(root: root, status: { [weak self] value in
        DispatchQueue.main.async { self?.state = value }
    }, change: { [weak self] values in
        DispatchQueue.main.async { self?.papers = values }
    })

    var enabled: Bool { !UserDefaults.standard.bool(forKey: setting) }
    var summary: String {
        switch state {
        case .starting: "正在启动…"
        case .listening: "可接收"
        case .occupied: "端口被占用"
        case .failed: "连接不可用"
        case .disabled: "已关闭"
        }
    }

    func start() {
        state = .starting
        server.start(enabled: enabled)
    }

    func stop() { server.stop() }

    func toggle(_ value: Bool) {
        UserDefaults.standard.set(!value, forKey: setting)
        start()
    }

    func folder(_ paper: SavedPaper) -> URL { root.appendingPathComponent(paper.id, isDirectory: true) }
    func file(_ paper: SavedPaper) -> URL { folder(paper).appendingPathComponent(paper.fileName) }

    func trash(_ paper: SavedPaper, reader: PDFReader) {
        let url = file(paper)
        server.remove(paper) { [weak self, weak reader] success in
            DispatchQueue.main.async {
                guard success else { self?.failure = true; return }
                if reader?.current?.url == url.standardizedFileURL { reader?.close() }
                reader?.forget(url)
            }
        }
    }
}

struct ConnectorShelfView: View {
    @ObservedObject var shelf: ConnectorShelf
    let reader: PDFReader
    @State private var query = ""
    @State private var selectedID: String?
    @State private var removing: SavedPaper?
    @State private var showSnapshot = false

    private var filtered: [SavedPaper] { shelf.papers.filter { $0.matches(query) } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("浏览器收录", systemImage: "tray.and.arrow.down").font(.headline)
                Text("\(shelf.papers.count) 份").foregroundStyle(.secondary)
                Spacer()
                Text(shelf.summary).foregroundStyle(.secondary)
                Toggle("接收 UeoRead Connector", isOn: Binding(get: { shelf.enabled }, set: shelf.toggle))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden().disabled(shelf.state == .starting)
                    .help("接收 UeoRead Connector")
                Button("完成") { shelf.showing = false }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 18).frame(height: 56)
            Divider()
            if shelf.state == .occupied || shelf.state == .failed {
                HStack {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(shelf.state == .occupied
                         ? "端口 17841 正在使用。若完整版已打开，扩展会连接到完整版。请先退出占用端口的应用。"
                         : "无法启动收录服务，请检查本机连接和存储权限。")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("重试") { shelf.start() }
                }.padding(12)
                Divider()
            }
            if shelf.papers.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "tray").font(.system(size: 38)).foregroundStyle(.secondary)
                    Text("还没有收录的 PDF").font(.title3.weight(.medium))
                    Text(shelf.enabled ? "在 Chrome 打开论文或在线 PDF，点击 UeoRead Connector 收录。" :
                            "开启右上角的接收开关后，再从 Chrome 收录论文。")
                        .foregroundStyle(.secondary)
                    Link("获取 UeoRead Connector", destination: URL(string: "https://chromewebstore.google.com/detail/acakmaiiopmmdbmoojnipcpnapdfkiii")!)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                collection
            }
            Divider()
            HStack {
                Button("在访达中显示收录目录") { NSWorkspace.shared.open(shelf.root) }
                Spacer()
                Text("仅保存到本机 · 快照以纯文本保留").font(.caption).foregroundStyle(.secondary)
            }.padding(14)
        }
        .frame(width: 748, height: 514)
        .confirmationDialog("将此 PDF、题录和快照移到废纸篓？",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { item in
            Button("移到废纸篓", role: .destructive) { shelf.trash(item, reader: reader) }
            Button("取消", role: .cancel) {}
        } message: { Text($0.title) }
        .alert("无法移除文件，请检查收录目录。", isPresented: $shelf.failure) { Button("好", role: .cancel) {} }
    }

    private var collection: some View {
        let results = filtered
        let selected = results.first(where: { $0.id == selectedID }) ?? results.first
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                TextField("搜索标题、作者、分类或标签", text: $query)
                    .textFieldStyle(.roundedBorder).padding(12)
                List(results, selection: Binding(get: { selected?.id }, set: { selectedID = $0 })) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title).lineLimit(2)
                        Text(([item.library == "books" ? "图书" : "论文", "\(item.pages) 页"] + item.folders)
                            .joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.padding(.vertical, 5).tag(item.id)
                }.listStyle(.sidebar)
            }.frame(width: 285)
            Divider()
            if let item = selected {
                detail(item).id(item.id)
            } else {
                Text("没有匹配的收录").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.onChange(of: selected?.id) { _, _ in showSnapshot = false }
    }

    private func detail(_ item: SavedPaper) -> some View {
        let file = shelf.file(item)
        let snapshot = shelf.folder(item).appendingPathComponent("snapshot.txt")
        return VStack(alignment: .leading, spacing: 13) {
            Text(item.title).font(.title3.weight(.semibold)).lineLimit(3).textSelection(.enabled)
            if FileManager.default.fileExists(atPath: snapshot.path) {
                Picker("内容", selection: $showSnapshot) {
                    Text("论文信息").tag(false)
                    Text("快照文本").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
            }
            if showSnapshot {
                SnapshotPreview(file: snapshot)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 11) {
                        row("作者", item.authors.joined(separator: "、"))
                        row("出版", [item.venue, item.published].filter { !$0.isEmpty }.joined(separator: " · "))
                        row("DOI", item.doi)
                        row("分类", item.folders.joined(separator: "、"))
                        row("标签", item.tags.joined(separator: "、"))
                        row("来源", item.source)
                        row("摘要", item.abstract)
                        row("收录时间", item.date.formatted(date: .abbreviated, time: .shortened))
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
            }
            HStack(spacing: 10) {
                Button("打开 PDF") {
                    shelf.showing = false
                    DispatchQueue.main.async { reader.open(file) }
                }.buttonStyle(.borderedProminent)
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                Spacer()
                Button(role: .destructive) { removing = item } label: { Image(systemName: "trash") }
                    .help("移到废纸篓").accessibilityLabel("移到废纸篓")
            }
        }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func row(_ name: String, _ value: String) -> some View {
        if !value.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value)
            }
        }
    }
}

private struct SnapshotPreview: NSViewRepresentable {
    let file: URL

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isRichText = false
            view.isAutomaticLinkDetectionEnabled = false
            view.drawsBackground = false
            view.font = .systemFont(ofSize: 14)
            view.string = (try? String(contentsOf: file, encoding: .utf8)) ?? "无法读取快照。"
        }
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}
}
