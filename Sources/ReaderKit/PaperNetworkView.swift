import SwiftUI

@MainActor
struct PaperNetworkView: View {
    let model: LibraryModel
    let documents: [Publication]
    @Environment(\.readerPalette) private var colors
    @State private var graph = PaperNetwork()
    @State private var relations = Set(PaperNetwork.Relation.allCases)
    @State private var selected: Int?
    @State private var zoom: CGFloat = 1
    @State private var pan = CGSize.zero
    @GestureState private var translation = CGSize.zero
    @GestureState private var magnification: CGFloat = 1

    private struct Configuration: Equatable {
        let documents: [Publication]
        let relations: Set<PaperNetwork.Relation>
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(PaperNetwork.Relation.allCases, id: \.self) { kind in
                    let active = relations.contains(kind)
                    let tint = color(kind)
                    Button {
                        if active { relations.remove(kind) } else { relations.insert(kind) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: active ? "checkmark.circle.fill" : "circle")
                            Text(kind.rawValue).lineLimit(1)
                        }
                        .foregroundStyle(active ? tint : colors.muted)
                        .padding(.horizontal, 9).frame(height: 27)
                        .background(active ? tint.opacity(colors.isDark ? 0.15 : 0.09) : colors.well, in: Capsule())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                }
                Spacer(minLength: 0)
                ToolButton("minus", "缩小关系图") { zoom = max(0.3, zoom / 1.25) }
                ToolButton("plus", "放大关系图") { zoom = min(18, zoom * 1.25) }
                ToolButton("arrow.up.left.and.arrow.down.right", "适合窗口") { zoom = 1; pan = .zero }
            }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 16).frame(height: 50)
            GeometryReader { region in
                let size = region.size
                let scale = min(size.width / graph.extent.width, size.height / graph.extent.height) * zoom * magnification
                let centers = graph.nodes.map { node in
                    CGPoint(x: (node.point.x - graph.extent.midX) * scale + size.width / 2 + pan.width + translation.width,
                            y: (node.point.y - graph.extent.midY) * scale + size.height / 2 + pan.height + translation.height)
                }
                Canvas { context, dimensions in
                    draw(&context, rect: CGRect(origin: .zero, size: dimensions), centers: centers, scale: scale)
                }
                .clipped()
                .accessibilityLabel("论文关系图，\(documents.count) 篇论文，\(graph.edges.count) 条关联")
                .contentShape(Rectangle())
                .onTapGesture(count: 2, coordinateSpace: .local) { point in tap(point, centers: centers, open: true) }
                .onTapGesture(coordinateSpace: .local) { point in tap(point, centers: centers, open: false) }
                .gesture(DragGesture().updating($translation) { value, offset, _ in
                    offset = value.translation
                }.onEnded { event in
                    pan.width += event.translation.width
                    pan.height += event.translation.height
                })
                .simultaneousGesture(MagnifyGesture().updating($magnification) { value, factor, _ in
                    factor = value.magnification
                }.onEnded { zoom = max(0.3, min(18, zoom * $0.magnification)) })
            }
            if let selected, graph.nodes.indices.contains(selected) {
                let node = graph.nodes[selected]
                HStack {
                    Text(node.title).fontWeight(.medium).lineLimit(1).foregroundStyle(colors.ink).help(node.title)
                    Text("\(graph.neighbours[selected].count) 个关联").font(.callout)
                        .foregroundStyle(colors.secondary).fixedSize()
                    Spacer()
                    if let item = model.index.byID[node.id] {
                        Button("打开阅读") { model.open(item) }.buttonStyle(ReaderActionStyle()).fixedSize()
                    }
                    ToolButton("xmark", "取消选择") { self.selected = nil; model.selected.removeAll() }
                }.padding(.horizontal, 16).frame(height: 48).background(colors.chrome)
            }
        }
        .task(id: Configuration(documents: documents, relations: relations)) {
            let items = documents, selectedRelations = relations
            let task = Task.detached(priority: .userInitiated) { PaperNetwork(items, relations: selectedRelations) }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled {
                let id = selected.flatMap { graph.nodes.indices.contains($0) ? graph.nodes[$0].id : nil } ?? model.selectedDocument?.id
                graph = result
                selected = result.nodes.firstIndex { $0.id == id }
            }
        }
    }

    private func color(_ relation: PaperNetwork.Relation?) -> Color {
        switch relation {
        case .author: Color(readerHex: colors.isDark ? "#C8ACE6" : "#77508D")
        case .venue: colors.positive
        case .manual: Color(readerHex: colors.isDark ? "#91BDE8" : "#3A6397")
        case nil: colors.accent
        }
    }

    private func draw(_ context: inout GraphicsContext, rect: CGRect, centers: [CGPoint], scale: CGFloat) {
        let connected: Set<Int> = selected.flatMap { graph.neighbours.indices.contains($0) ? graph.neighbours[$0] : nil } ?? []
        for edge in graph.edges {
            let lit = edge.a == selected || edge.b == selected
            var line = Path()
            line.move(to: centers[edge.a])
            line.addLine(to: centers[edge.b])
            let tint = color(edge.relation).opacity(lit ? 0.84 : selected == nil ? 0.36 : 0.12)
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: lit ? 1.8 : 1,
                                                                        dash: edge.relation == .manual ? [4, 3] : []))
        }
        var labels = NetworkLabels(bounds: rect.insetBy(dx: 5, dy: 4))
        var candidates: [(index: Int, radius: CGFloat)] = []
        for (i, node) in graph.nodes.enumerated() {
            let point = centers[i]
            if !rect.insetBy(dx: -20, dy: -20).contains(point) { continue }
            let important = i == selected || connected.contains(i)
            let radius: CGFloat = (node.relation == nil ? 5.5 : 8) * min(1.5, max(0.55, scale))
            let dot = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
            let fill = color(node.relation)
            if important || graph.nodes.count < 80 && selected == nil {
                context.fill(Path(ellipseIn: dot.insetBy(dx: -4, dy: -4)), with: .color(fill.opacity(0.12)))
            }
            context.fill(Path(ellipseIn: dot), with: .color(fill.opacity(important || selected == nil ? 0.95 : 0.28)))
            if selected == i { context.stroke(Path(ellipseIn: dot.insetBy(dx: -4, dy: -4)), with: .color(fill), lineWidth: 1.5) }
            labels.reserve(dot)
            guard (important && (connected.count < 30 || i == selected)) ||
                    (selected == nil && (scale > 1.25 || graph.nodes.count <= 12 || (node.relation != nil && scale > 0.65))) else { continue }
            candidates.append((i, radius))
        }
        // Give the selection first choice of space. Relation hubs follow, then papers.
        if let selected, let index = candidates.firstIndex(where: { $0.index == selected }) {
            candidates.swapAt(index, candidates.count - 1)
        }
        for (i, radius) in candidates.reversed() {
            let node = graph.nodes[i]
            let title = node.title.count > 18 ? String(node.title.prefix(17)) + "…" : node.title
            let strong = selected == i || node.relation != nil
            let text = context.resolve(Text(title).font(.system(size: 11.5, weight: strong ? .semibold : .regular))
                .foregroundColor(strong ? color(node.relation) : colors.ink))
            let size = text.measure(in: CGSize(width: 450, height: 20))
            guard let box = labels.place(size, at: centers[i], radius: radius) else { continue }
            context.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(colors.canvas.opacity(0.92)))
            context.draw(text, at: CGPoint(x: box.midX, y: box.midY))
        }
    }

    private func tap(_ point: CGPoint, centers: [CGPoint], open: Bool) {
        var best: (index: Int, distance: CGFloat)?
        for (i, center) in centers.enumerated() {
            let distance = hypot(center.x - point.x, center.y - point.y)
            if distance < (best?.distance ?? 19) { best = (i, distance) }
        }
        selected = best?.index
        guard let selected, let doc = model.index.byID[graph.nodes[selected].id] else {
            model.selected.removeAll()
            return
        }
        model.selected = [doc.id]
        if open { model.open(doc) }
    }
}

/// A small occupancy grid keeps label placement independent of the total library size.
struct NetworkLabels {
    let bounds: CGRect
    private struct Cell: Hashable { let x, y: Int }
    private var occupied = Set<Cell>()

    init(bounds: CGRect) { self.bounds = bounds }

    private func cells(of rect: CGRect) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
        (Int(floor(rect.minX / 8))...Int(floor(rect.maxX / 8)),
         Int(floor(rect.minY / 4))...Int(floor(rect.maxY / 4)))
    }

    mutating func reserve(_ rect: CGRect) {
        let area = cells(of: rect)
        for x in area.x { for y in area.y { occupied.insert(Cell(x: x, y: y)) } }
    }

    mutating func place(_ size: CGSize, at center: CGPoint, radius: CGFloat) -> CGRect? {
        let width = ceil(size.width) + 8, height = ceil(size.height) + 3
        guard bounds.width >= width, bounds.contains(center) else { return nil }
        let x = min(bounds.maxX - width, max(bounds.minX, center.x - width / 2))
        let gap = radius + 6
        for y in [center.y + gap, center.y - gap - height] {
            let rect = CGRect(x: x, y: y, width: width, height: height)
            guard bounds.contains(rect) else { continue }
            let area = cells(of: rect)
            if area.x.contains(where: { x in area.y.contains { occupied.contains(Cell(x: x, y: $0)) } }) { continue }
            reserve(rect)
            return rect
        }
        return nil
    }
}
