import SwiftUI

struct FigurePreview: Identifiable {
    let id: String
    let source: Fields
    var caption: String {
        let title = source.text("text")
        return title.isEmpty ? "文档插图" : title
    }
}

@MainActor
struct FigureSheet: View {
    let tab: ReadingTab
    let figure: FigurePreview
    @State private var image: NSImage?
    @State private var bytes: Data?
    @State private var scale: CGFloat = 1
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerPalette) private var colors

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(figure.caption).lineLimit(1).font(.headline).foregroundStyle(colors.ink).help(figure.caption)
                Spacer()
                ToolButton("minus.magnifyingglass", "缩小") { scale = max(0.25, scale / 1.25) }
                Button(Double(scale).formatted(.percent.precision(.fractionLength(0)))) { scale = 1 }
                    .buttonStyle(.plain).monospacedDigit().foregroundStyle(colors.secondary).help("恢复默认大小")
                ToolButton("plus.magnifyingglass", "放大") { scale = min(8, scale * 1.25) }
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(14).background(colors.chrome)
            colors.line.frame(height: 0.5)
            if let image {
                GeometryReader { bounds in
                    let width = bounds.size.width
                    let height = bounds.size.height
                    let fit = min(width / max(1, image.size.width), height / max(1, image.size.height))
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: image).resizable().interpolation(.high)
                            .frame(width: image.size.width * fit * scale, height: image.size.height * fit * scale)
                            .frame(minWidth: width, minHeight: height)
                            .onTapGesture(count: 2) { scale = scale == 1 ? 2 : 1 }
                    }.scrollIndicators(.hidden)
                }.background(Color.white)
            } else if !error.isEmpty {
                ContentUnavailableView("图片无法显示", systemImage: "photo", description: Text(error))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            colors.line.frame(height: 0.5)
            HStack(spacing: 12) {
                Button("复制图片") {
                    guard let image else { return }
                    let clipboard = NSPasteboard.general
                    clipboard.clearContents()
                    clipboard.writeObjects([image])
                }
                Button("存储为…") { save() }
                Spacer()
                if !figure.source.fields("location").isEmpty {
                    Button("添加批注") {
                        dismiss()
                        DispatchQueue.main.async {
                            tab.noteDraft = NoteDraft(source: figure.source, existingID: nil, kind: "note", note: "", color: tab.lastColor)
                        }
                    }
                }
                Button("添加到助手") { tab.attach(figure); dismiss() }.buttonStyle(ReaderActionStyle())
            }.disabled(image == nil).padding(14)
        }.frame(width: 750, height: 555).background(colors.canvas).task {
            do {
                let data = try await tab.api.figure(documentID: tab.id, block: figure.id)
                guard let value = NSImage(data: data) else { throw ReaderFailure("无法读取图片。") }
                bytes = data
                image = value
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func save() {
        guard let bytes else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = figure.id + ".png"
        panel.allowedContentTypes = [.png]
        panel.begin { response in
            guard response == .OK, let file = panel.url else { return }
            do { try bytes.write(to: file, options: .atomic) }
            catch { tab.model?.problem = error.localizedDescription }
        }
    }
}
