import AppKit
import SwiftUI

struct MessageTypography: Equatable {
    var size: CGFloat = 14
    var family = "sans-serif"
    var semibold = false

    init(size: CGFloat = 14) { self.size = size }

    init(settings: Fields) {
        family = settings.text("assistantFontFamily", "sans-serif")
        size = 14 * max(0.7, min(2, settings.number("assistantFontScale", 1)))
        semibold = settings.text("assistantFontWeight") == "bold"
    }

    func font(_ points: CGFloat, strong: Bool = false, code: Bool = false) -> Font {
        let weight: Font.Weight = strong || semibold ? .semibold : .regular
        if code { return .system(size: points * 0.92, weight: weight, design: .monospaced) }
        if family == "sans-serif" { return .system(size: points, weight: weight) }
        if family == "serif" { return .system(size: points, weight: weight, design: .serif) }
        return .custom(family, size: points).weight(weight)
    }
}

private struct ChatTypesetterKey: EnvironmentKey {
    static let defaultValue = ChatTypesetter.shared
}

extension EnvironmentValues {
    var chatTypesetter: ChatTypesetter {
        get { self[ChatTypesetterKey.self] }
        set { self[ChatTypesetterKey.self] = newValue }
    }
}

@MainActor
struct MessageLayout {
    struct Equation {
        let drawing: ChatPage.Drawing
        let image: NSImage

        func size(_ points: CGFloat) -> CGSize {
            CGSize(width: drawing.width * points, height: drawing.height * points)
        }

        func inline(_ points: CGFloat) -> Text {
            let sized = (image.copy() as? NSImage) ?? image
            sized.size = size(points)
            return Text(Image(nsImage: sized).renderingMode(.template))
                .baselineOffset(-drawing.descent * points)
        }
    }

    let blocks: [ChatPage.Block]
    let equations: [ChatPage.Formula: Equation]

    init(_ page: ChatPage, previous: Self? = nil) {
        blocks = page.blocks
        var images = [ChatPage.Formula: Equation]()
        for (key, drawing) in page.drawings {
            if let existing = previous?.equations[key] { images[key] = existing }
            else if let image = NSImage(data: Data(drawing.svg.utf8)) {
                image.accessibilityDescription = key.tex
                images[key] = Equation(drawing: drawing, image: image)
            }
        }
        equations = images
    }

    // A math attachment cannot wrap within a cell. Grow just that column
    // and scroll the table horizontally instead of clipping a subexpression.
    func columnWidths(_ rows: [[[ChatPage.Run]]], available: CGFloat, size: CGFloat) -> [CGFloat] {
        let count = max(1, rows.map(\.count).max() ?? 0)
        let ideal = max(96, min(242, floor(available / CGFloat(count))))
        var widths = Array(repeating: ideal, count: count)
        for row in rows {
            for (column, cell) in row.enumerated() {
                for run in cell {
                    if let mode = run.math, let image = equations[.init(run.text, mode)] {
                        widths[column] = max(widths[column], ceil(image.size(size * 1.08).width) + 24)
                    }
                }
            }
        }
        return widths
    }
}

/// Coalesce bursts of deltas while a render is in flight. A replacement draft
/// or a completed message cancels queued work from the previous version.
@MainActor
@Observable
final class MessagePresentation {
    private(set) var layout: MessageLayout?
    @ObservationIgnored private var latest: ChatText?
    @ObservationIgnored private var worker: Task<Void, Never>?

    func update(_ next: ChatText, using engine: ChatTypesetter, api: LocalAPI?) {
        if latest == next && (layout != nil || worker != nil) { return }
        let appending = next.streaming && latest?.streaming == true && next.value.hasPrefix(latest?.value ?? "")
        if !appending {
            cancel()
            layout = nil
        }
        latest = next
        guard worker == nil else { return }
        worker = Task {
            while let request = latest {
                do {
                    let page = try await engine.typeset(request)
                    guard !Task.isCancelled else { return }
                    layout = page.blocks.isEmpty ? nil : MessageLayout(page, previous: layout)
                } catch {
                    guard !Task.isCancelled else { return }
                    layout = nil
                    if let api { await engine.reportFailureOnce(to: api) }
                }
                if request.streaming { try? await Task.sleep(for: .milliseconds(65)) }
                guard !Task.isCancelled else { return }
                if latest == request { break }
            }
            worker = nil
        }
    }

    func cancel() {
        worker?.cancel()
        worker = nil
        latest = nil
    }
}

@MainActor
struct ChatMarkdown: View {
    let source: ChatText
    var typography = MessageTypography()
    var api: LocalAPI?
    var follow: ((String) -> Void)?
    @Environment(\.chatTypesetter) private var engine
    @Environment(\.readerPalette) private var colors
    @Environment(\.openURL) private var openURL
    @State private var state = MessagePresentation()
    @State private var width: CGFloat = 240

    var body: some View {
        Group {
            if let layout = state.layout {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(layout.blocks.indices, id: \.self) { index in
                        let block = layout.blocks[index]
                        MessageBlockView(block: block, layout: layout, typography: typography, width: width)
                            .padding(.top, index == 0 ? 0 : gap(before: block))
                    }
                }
            } else {
                // Preserve all delimiters while the engine is loading or unavailable.
                Text(verbatim: source.value).font(typography.font(typography.size))
                    .lineSpacing(4).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { floor($0.size.width) } action: { if $0 > 0 { width = $0 } }
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "ueoread-citation", url.host == "source",
               source.sources.contains(url.lastPathComponent), let follow {
                follow(url.lastPathComponent)
                return .handled
            }
            if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                openURL(url)
                return .handled
            }
            return .discarded
        })
        .onChange(of: source, initial: true) { _, request in
            state.update(request, using: engine, api: api)
        }
        .onDisappear { state.cancel() }
    }

    private func gap(before block: ChatPage.Block) -> CGFloat {
        if block.type == .heading { return typography.size * 1.28 }
        return typography.size * (block.indent > 0 ? 0.4 : 0.78)
    }
}

@MainActor
private struct MessageBlockView: View {
    let block: ChatPage.Block
    let layout: MessageLayout
    let typography: MessageTypography
    let width: CGFloat
    @Environment(\.readerPalette) private var colors

    private var size: CGFloat {
        guard let level = block.level else { return typography.size }
        let factor: CGFloat = switch level {
        case 1: 1.44
        case 2: 1.3
        case 3: 1.18
        default: 1.06
        }
        return typography.size * factor
    }

    private var indent: CGFloat { CGFloat(min(block.indent, 6)) * 16 }
    private var available: CGFloat {
        max(64, width - indent - (block.indent > 0 ? 8 : 0) - (block.quoted ? 12 : 0))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if block.indent > 0 {
                Text(block.marker ?? "").font(typography.font(typography.size, strong: true))
                    .foregroundStyle(colors.secondary).lineLimit(1).frame(minWidth: 15, alignment: .trailing)
                    .padding(.leading, max(0, indent - 16)).padding(.trailing, 6)
            }
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, block.quoted ? 12 : 0)
        .overlay(alignment: .leading) {
            if block.quoted { Capsule().fill(colors.accent.opacity(0.55)).frame(width: 3) }
        }
        .accessibilityAddTraits(block.type == .heading ? .isHeader : [])
    }

    @ViewBuilder private var content: some View {
        switch block.type {
        case .paragraph, .heading:
            let parts = flow(block.runs ?? [])
            VStack(alignment: .leading, spacing: 7) {
                ForEach(parts.indices, id: \.self) { index in
                    switch parts[index] {
                    case .words(let runs):
                        inline(runs, strong: block.type == .heading)
                    case .equation(let key):
                        equation(key)
                    }
                }
            }
        case .math:
            equation(.init(block.value ?? "", .display))
        case .code:
            ChatCodeBlock(code: ChatCode(value: block.value ?? "", language: block.language ?? ""),
                          typography: typography)
        case .table:
            table(block.rows ?? [])
        case .divider:
            colors.line.frame(height: 1).padding(.vertical, 3)
        }
    }

    private enum Part {
        case words([ChatPage.Run])
        case equation(ChatPage.Formula)
    }

    // Very wide inline expressions must not enlarge a narrow sidebar.
    private func flow(_ runs: [ChatPage.Run]) -> [Part] {
        var parts: [Part] = []
        var text: [ChatPage.Run] = []
        for run in runs {
            if let mode = run.math, let image = layout.equations[.init(run.text, mode)],
               image.drawing.display || image.size(size * 1.08).width > available {
                if !text.isEmpty { parts.append(.words(text)); text = [] }
                parts.append(.equation(.init(run.text, mode)))
            } else { text.append(run) }
        }
        if !text.isEmpty { parts.append(.words(text)) }
        return parts
    }

    private func inline(_ runs: [ChatPage.Run], strong: Bool = false, align: TextAlignment = .leading) -> some View {
        let content = runs.reduce(Text("")) { result, run in
            if let mode = run.math, let image = layout.equations[.init(run.text, mode)] {
                return result + image.inline(size * 1.08)
            }
            var text = AttributedString(run.text)
            let literal = run.code == true || run.math != nil
            let font = typography.font(size, strong: strong || run.bold == true, code: literal)
            text.font = run.italic == true ? font.italic() : font
            if run.strike == true { text.strikethroughStyle = .single }
            if literal { text.backgroundColor = colors.well }
            if let source = run.source {
                text.link = URL(string: "ueoread-citation://source/" + source)
                text.font = Font.system(size: size * 0.84, weight: .medium, design: .rounded)
                text.foregroundColor = colors.selectionInk
                text.backgroundColor = colors.selection
            } else if let href = run.href { text.link = URL(string: href) }
            return result + Text(text)
        }
        return content.lineSpacing(size * 0.33).textSelection(.enabled)
            .multilineTextAlignment(align)
            .foregroundStyle(block.quoted ? colors.secondary : colors.ink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: align == .trailing ? .trailing : align == .center ? .center : .leading)
    }

    @ViewBuilder private func equation(_ key: ChatPage.Formula) -> some View {
        if let picture = layout.equations[key] {
            ChatEquation(tex: key.tex, picture: picture, size: size, available: available)
        } else {
            Text(verbatim: key.tex).font(typography.font(size, code: true))
                .lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func table(_ rows: [[[ChatPage.Run]]]) -> some View {
        let widths = layout.columnWidths(rows, available: available, size: size)
        return ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows.indices, id: \.self) { i in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(rows[i].indices, id: \.self) { j in
                            inline(rows[i][j], strong: i == 0, align: alignment(j))
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .frame(width: widths[j], alignment: .leading)
                        }
                    }
                    .background(i == 0 ? colors.well : .clear)
                    if i + 1 < rows.count { colors.line.frame(height: 0.5) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(colors.line, lineWidth: 0.7))
        }.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func alignment(_ column: Int) -> TextAlignment {
        guard let align = block.align, align.indices.contains(column) else { return .leading }
        switch align[column] {
        case "right": return .trailing
        case "center": return .center
        default: return .leading
        }
    }

}

@MainActor
private struct ChatCodeBlock: View {
    let code: ChatCode
    let typography: MessageTypography
    @Environment(\.readerPalette) private var colors
    @Environment(\.chatTypesetter) private var engine
    @State private var wrapped = false
    @State private var result: (source: ChatCode, light: AttributedString, dark: AttributedString)?

    private var text: some View {
        Group {
            if let result, result.source == code {
                Text(colors.isDark ? result.dark : result.light)
            } else {
                Text(verbatim: code.value)
            }
        }
        .font(typography.font(typography.size, code: true)).textSelection(.enabled)
        .fixedSize(horizontal: !wrapped, vertical: true).lineSpacing(3).padding(12)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Text(code.language.isEmpty ? "代码" : code.language).font(.callout.weight(.medium))
                    .foregroundStyle(colors.secondary).lineLimit(1)
                Spacer()
                ToolButton("arrow.turn.down.left", wrapped ? "取消自动换行" : "自动换行", active: wrapped) { wrapped.toggle() }
                ToolButton("doc.on.doc", "复制代码") { copy(code.value) }
            }.padding(.leading, 12).padding(.trailing, 5).frame(height: 32)
            colors.line.frame(height: 0.5)
            if wrapped { text }
            else {
                ScrollView(.horizontal) { text }.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        }
        .background(colors.well, in: RoundedRectangle(cornerRadius: 10))
        .task(id: code) {
            // Show source immediately. Coalesce deltas before running the grammar.
            guard !code.language.isEmpty, result?.source != code else { return }
            try? await Task.sleep(for: .milliseconds(100))
            guard let spans = try? await engine.highlight(code), !Task.isCancelled, !spans.isEmpty else { return }
            let light = NSMutableAttributedString(string: code.value)
            let dark = NSMutableAttributedString(string: code.value)
            for span in spans where span.start >= 0 && span.length > 0 && span.length <= light.length - span.start {
                let range = NSRange(location: span.start, length: span.length)
                light.addAttribute(.foregroundColor, value: NSColor(Color(readerHex: span.day)), range: range)
                dark.addAttribute(.foregroundColor, value: NSColor(Color(readerHex: span.night)), range: range)
            }
            result = (code, AttributedString(light), AttributedString(dark))
        }
    }
}

@MainActor
private struct ChatEquation: View {
    let tex: String
    let picture: MessageLayout.Equation
    let size: CGFloat
    let available: CGFloat
    @Environment(\.readerPalette) private var colors
    @State private var expanded = false

    var body: some View {
        let points = size * 1.1
        let ratio = min(1, available / max(1, picture.size(points).width))
        HStack(spacing: 4) {
            if ratio < 0.84 {
                ScrollView(.horizontal) { drawing(points).padding(.vertical, 4) }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                ToolButton("arrow.up.left.and.arrow.down.right", "查看完整公式") { expanded = true }
            } else {
                drawing(points * ratio).frame(maxWidth: .infinity).padding(.vertical, 4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { expanded = true }
        .contextMenu {
            Button("放大查看") { expanded = true }
            Button("复制公式") { copy(tex) }
        }
        .sheet(isPresented: $expanded) {
            let fit = max(17, min(30, 714 / picture.drawing.width))
            VStack(spacing: 0) {
                HStack {
                    Text("公式").font(.headline)
                    Spacer()
                    Button("复制 LaTeX") { copy(tex) }
                    Button("完成") { expanded = false }.keyboardShortcut(.cancelAction)
                        .buttonStyle(ReaderActionStyle())
                }.padding(15).background(colors.chrome)
                colors.line.frame(height: 0.5)
                ScrollView([.horizontal, .vertical]) {
                    drawing(fit).padding(20).frame(minWidth: 758, minHeight: 122)
                }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
            }
            .frame(width: 758, height: max(186, min(514, picture.size(fit).height + 105)))
            .background(colors.canvas)
        }
    }

    private func drawing(_ points: CGFloat) -> some View {
        let target = picture.size(points)
        return Image(nsImage: picture.image).renderingMode(.template).resizable()
            .frame(width: target.width, height: target.height).foregroundStyle(colors.ink)
            .accessibilityLabel("公式 " + tex).accessibilityAction { expanded = true }
            .help("点按放大，右键复制公式")
    }
}

@MainActor
private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
