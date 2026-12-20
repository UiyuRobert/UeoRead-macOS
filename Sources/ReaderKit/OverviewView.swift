import SwiftUI

@MainActor
struct OverviewView: View {
    let tab: ReadingTab
    @Environment(\.readerPalette) private var colors
    @State private var snapshot = Fields()
    @State private var error = ""
    @State private var request = 0

    private var path: String { "/api/documents/\(tab.id)/overview" }
    private var processing: Bool { ["queued", "running"].contains(snapshot.text("status")) }
    private var hasContent: Bool { !snapshot.fields("content").text("summary").isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("文档概要", systemImage: "doc.plaintext")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(colors.secondary)
                Spacer()
                if processing {
                    ProgressView().controlSize(.small)
                    Button("停止") {
                        tab.model?.run {
                            _ = try await tab.api.data(path + "/job", method: "DELETE")
                            request += 1
                        }
                    }
                } else {
                    Button(hasContent ? "重新生成" : "生成概要") {
                        tab.model?.run {
                            _ = try await tab.api.send(path, ["regenerate": hasContent])
                            request += 1
                        }
                    }.buttonStyle(ReaderActionStyle()).help("使用已配置的模型生成概要")
                }
            }.padding(.horizontal, 15).padding(.bottom, 7)
            colors.line.frame(height: 0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !error.isEmpty { Text(error).foregroundStyle(.red) }
                    if !snapshot.text("error").isEmpty { Text(snapshot.text("error")).foregroundStyle(.secondary) }
                    if snapshot.flag("stale") { Text("文档内容有变动，建议重新生成。").foregroundStyle(.secondary) }
                    if processing {
                        let done = snapshot.int("compiledPassages"), total = snapshot.int("totalPassages")
                        if total > 0 {
                            ProgressView(value: Double(min(total, max(0, done))), total: Double(total))
                                .progressViewStyle(.linear)
                        }
                        Text("已处理 \(done) / \(total) 段").font(.callout).foregroundStyle(colors.secondary)
                    }
                    if !hasContent && !tab.document.raw.fields("metadata").text("abstract").isEmpty {
                        Text("原文摘要").font(.headline).foregroundStyle(colors.accent)
                        ChatMarkdown(source: ChatText(value: tab.document.raw.fields("metadata").text("abstract")), api: tab.api)
                    }
                    summary(snapshot.fields("content"))
                    ForEach(snapshot.rows("sections"), id: \.self) { item in
                        Divider()
                        Button(item.text("title")) { tab.go(item.fields("location")) }.buttonStyle(.link)
                        summary(item.fields("content"))
                    }
                }.foregroundStyle(colors.ink).padding(17).frame(maxWidth: .infinity, alignment: .leading)
            }.background(colors.canvas)
                .overlay {
                    if !processing && error.isEmpty && snapshot.text("error").isEmpty && !snapshot.flag("stale") &&
                        snapshot.fields("content").isEmpty && snapshot.rows("sections").isEmpty &&
                        tab.document.raw.fields("metadata").text("abstract").isEmpty {
                        ReaderEmptyState(title: "暂无概要", symbol: "doc.plaintext")
                    }
                }
        }
        .task(id: request) {
            do {
                repeat {
                    let info = try await tab.api.get(path, as: Fields.self)
                    try Task.checkCancellation()
                    error = ""
                    snapshot = info
                    if processing { try await Task.sleep(for: .seconds(3)) }
                } while processing && !Task.isCancelled
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func summary(_ content: Fields) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !content.text("summary").isEmpty { ChatMarkdown(source: ChatText(value: content.text("summary")), api: tab.api) }
            ForEach(["findings", "limitations"], id: \.self) { key in
                if !content.rows(key).isEmpty {
                    Text(key == "findings" ? "主要发现" : "局限").font(.headline)
                        .foregroundStyle(colors.accent).padding(.top, 5)
                    ForEach(content.rows(key), id: \.self) { row in
                        ChatMarkdown(source: ChatText(value: "• " + row.text("text")), api: tab.api)
                        if let source = snapshot.rows("sources").first(where: { row.strings("blockIds").contains($0.text("blockId")) }) {
                            Button(source.text("label", "查看原文")) { tab.go(source.fields("location"), focus: true) }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                }
            }
            if !content.strings("terms").isEmpty {
                Text(content.strings("terms").joined(separator: " · ")).foregroundStyle(colors.secondary)
                    .font(.callout).lineSpacing(3)
            }
        }
    }
}
