import Foundation

struct PaperNetwork: Sendable {
    enum Relation: String, CaseIterable, Sendable {
        case author = "作者", venue = "出处", manual = "手动关联"
    }
    struct Node: Identifiable, Sendable {
        let id: String
        let title: String
        let relation: Relation?
        var point = CGPoint.zero
    }
    struct Edge: Sendable {
        let a, b: Int
        let relation: Relation
    }
    private(set) var nodes: [Node] = []
    private(set) var edges: [Edge] = []
    private(set) var neighbours: [Set<Int>] = []
    private(set) var extent = CGRect(x: -1, y: -1, width: 2, height: 2)

    static func normalized(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ").lowercased()
    }

    init(_ papers: [Publication] = [], relations: Set<Relation> = Set(Relation.allCases)) {
        let active = papers.filter { !$0.isBook && $0.raw.text("deletedAt").isEmpty }.sorted { $0.id < $1.id }
        var positions: [String: Int] = [:]
        var groups = [String: (String, Relation, Set<Int>)]()
        for item in active where positions[item.id] == nil {
            let index = nodes.count
            positions[item.id] = index
            nodes.append(Node(id: item.id, title: item.title, relation: nil))
            func group(_ title: String, _ kind: Relation) {
                let name = Self.normalized(title)
                if name.isEmpty || !relations.contains(kind) { return }
                let key = kind.rawValue + "/" + name
                groups[key, default: (title, kind, [])].2.insert(index)
            }
            group(item.venue, .venue)
            let creators = item.raw.fields("metadata").rows("creators")
            if creators.isEmpty {
                for value in item.author.components(separatedBy: CharacterSet(charactersIn: ";；、")) {
                    group(value, .author)
                }
            } else {
                for person in creators {
                    let name = person.text("name")
                    group(name.isEmpty ? person.text("given") + " " + person.text("family") : name, .author)
                }
            }
        }
        for id in groups.keys.sorted() {
            guard let (title, kind, articles) = groups[id], articles.count > 1 else { continue }
            let index = nodes.count
            nodes.append(Node(id: id, title: title, relation: kind))
            for item in articles.sorted() { edges.append(Edge(a: item, b: index, relation: kind)) }
        }
        if relations.contains(.manual) {
            var seen = Set<[Int]>()
            for item in active {
                guard let a = positions[item.id] else { continue }
                for link in item.raw.strings("related") {
                    guard let b = positions[link], a != b, seen.insert([min(a,b),max(a,b)]).inserted else { continue }
                    edges.append(Edge(a: a, b: b, relation: .manual))
                }
            }
        }
        neighbours = Array(repeating: [], count: nodes.count)
        for edge in edges {
            neighbours[edge.a].insert(edge.b)
            neighbours[edge.b].insert(edge.a)
        }
        arrange()
    }

    // A finite layout pass, never a background animation. In large libraries
    // the spatial grid limits repulsion work to each node's immediate area.
    private mutating func arrange() {
        guard !nodes.isEmpty else { return }
        var points = nodes.indices.map { i in
            let angle = Double(i) * 2.399963
            let r = sqrt(Double(i)) * 38
            return CGPoint(x: r * cos(angle), y: r * sin(angle))
        }
        struct Cell: Hashable { let x, y: Int }
        let rounds = points.count > 500 ? 18 : 42
        for round in 0..<rounds {
            if Task.isCancelled { return }
            var offsets = Array(repeating: CGPoint.zero, count: points.count)
            var grid = [Cell: [Int]]()
            func push(_ i: Int, _ j: Int, _ spring: Bool) {
                let dx = points[j].x - points[i].x
                let dy = points[j].y - points[i].y
                let distance = max(0.01, hypot(dx, dy))
                let force = spring ? (distance - 107) * 0.11 : min(0, distance - 78) * 0.37
                let x = force * dx / distance, y = force * dy / distance
                offsets[i].x += x
                offsets[i].y += y
                offsets[j].x -= x
                offsets[j].y -= y
            }
            for edge in edges { push(edge.a, edge.b, true) }
            for index in points.indices {
                let point = points[index]
                let x = Int(floor(point.x / 80)), y = Int(floor(point.y / 80))
                for col in (x-1)...(x+1) {
                    for row in (y-1)...(y+1) {
                        for other in grid[Cell(x: col, y: row)] ?? [] { push(index, other, false) }
                    }
                }
                grid[Cell(x: x, y: y), default: []].append(index)
            }
            let limit = 26 * (1 - Double(round) / Double(rounds))
            for index in points.indices {
                let offset = offsets[index]
                let factor = min(1, limit / max(0.01, hypot(offset.x, offset.y)))
                points[index].x = points[index].x * 0.996 + offset.x * factor
                points[index].y = points[index].y * 0.996 + offset.y * factor
            }
        }
        var area = CGRect.null
        for i in nodes.indices {
            nodes[i].point = points[i]
            area = area.union(CGRect(origin: points[i], size: CGSize(width: 1, height: 1)))
        }
        extent = area.insetBy(dx: -93, dy: -59)
    }
}
