import AppKit

enum BoardMode {
    case whiteboard, corkboard, mindMap

    var name: String {
        switch self {
        case .whiteboard: "Whiteboard"
        case .corkboard: "Corkboard"
        case .mindMap: "Mind Map"
        }
    }

    var plural: String { name.lowercased() + "s" }
    var keyPrefix: String { name.lowercased().replacingOccurrences(of: " ", with: "-") }
    var untitled: String { self == .whiteboard ? "Untitled board" : "Untitled " + name.lowercased() }
    var selectTool: BoardTool { self == .whiteboard ? .pen : .select }
}

extension BoardItem {
    var isNode: Bool { !kind.usesPoints && kind != .frame }
    var pinPoint: CGPoint { .init(x: rect.midX, y: rect.minY + min(8, rect.height * 0.2)) }
    var center: CGPoint { .init(x: rect.midX, y: rect.midY) }
    var source: URL? { sourceURL.flatMap(BoardGraph.webURL) }
}

enum BoardGraph {
    static func webURL(_ value: String) -> URL? {
        guard value.utf8.count <= 16384, let url = URL(string: value),
              let scheme = url.scheme?.lowercased(), ["http","https"].contains(scheme),
              url.user == nil, url.password == nil, url.host?.isEmpty == false else { return nil }
        return url
    }

    static func branchColor(_ n: Int) -> BoardColor {
        let palette: [BoardColor] = [.violet, .teal, .orange, .pink, .blue, .green]
        return palette[n % palette.count]
    }

    static func topic(_ label: String, parent: UUID?, color: BoardColor) -> BoardItem {
        let width: CGFloat = parent == nil ? 208 : 175
        let fontSize: CGFloat = parent == nil ? 20 : 16
        let body = String(label.prefix(500))
        let text = (body as NSString).boundingRect(with: CGSize(width: width - 34, height: 2000),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)])
        let height = max(parent == nil ? 68 : 54, ceil(text.height) + 30)
        return BoardItem(kind: .topic, rect: CGRect(x: -width/2, y: -height/2, width: width, height: height),
                         color: color, width: 2, text: body, fontSize: fontSize, parentID: parent)
    }

    /// Find open space without moving previously arranged notes or clippings.
    static func freeRect(size: CGSize, near point: CGPoint, among items: [BoardItem]) -> CGRect {
        let first = CGRect(x: point.x-size.width/2, y: point.y-size.height/2, width: size.width, height: size.height)
        func free(_ box: CGRect) -> Bool {
            let padded = box.insetBy(dx: -18, dy: -18)
            return !items.contains { $0.kind != .frame && $0.rect.intersects(padded) }
        }
        if free(first) { return first }
        for ring in 1...8 {
            for n in 0...ring {
                for k in n == 0 ? [0] : [n, -n] {
                    for (x, y) in [(k, ring), (k, -ring), (ring, k), (-ring, k)] {
                        let test = first.offsetBy(dx: CGFloat(x)*(size.width+30), dy: CGFloat(y)*(size.height+34))
                        if free(test) { return test }
                    }
                }
            }
        }
        return first.offsetBy(dx: items.boardBounds.maxX - first.minX + 40, dy: 0)
    }

    /// Keep only valid references after deletion or paste. A mind map is an
    /// acyclic forest. Each undirected thread is stored at one endpoint.
    static func repaired(_ input: [BoardItem], in mode: BoardMode) -> [BoardItem] {
        var output = input
        let nodes = Set(input.filter(\.isNode).map(\.id))
        // Each node has at most one parent. Joining separate components
        // avoids rescanning every ancestor on long chains during edits.
        var links: [UUID: UUID] = [:]
        func root(of start: UUID) -> UUID {
            var current = start
            while let next = links[current] {
                if let grandparent = links[next] { links[current] = grandparent }
                current = next
            }
            return current
        }
        var threadPairs = Set<Set<UUID>>()
        for i in input.indices {
            let item = input[i]
            output[i].parentID = nil
            output[i].threads = nil
            guard item.isNode else { continue }
            if mode == .mindMap, let parent = item.parentID, nodes.contains(parent), parent != item.id {
                let a = root(of: item.id)
                let b = root(of: parent)
                if a != b {
                    links[a] = b
                    output[i].parentID = parent
                }
            }
            if mode == .corkboard, let threads = item.threads {
                let valid = threads.filter { id in
                    nodes.contains(id) && id != item.id && threadPairs.insert([item.id, id]).inserted
                }
                if !valid.isEmpty { output[i].threads = valid }
            }
        }
        return output
    }

    /// Lay out rows of trees, balancing the two sides of each root. Iterative
    /// level traversal also works for deep user-created branches.
    static func arranged(_ input: [BoardItem]) -> [BoardItem] {
        let nodes = repaired(input, in: .mindMap)
        let indices = nodes.indices.filter { nodes[$0].isNode }
        guard !indices.isEmpty, !indices.contains(where: { nodes[$0].locked }) else { return input }
        let roots = indices.filter { nodes[$0].parentID == nil }
        let children = Dictionary(grouping: indices, by: { nodes[$0].parentID })
        func kids(_ i: Int) -> [Int] { children[nodes[i].id] ?? [] }
        func half(_ i: Int, right: Bool) -> [Int] {
            kids(i).enumerated().compactMap { ($0.offset.isMultiple(of: 2) == right) ? $0.element : nil }
        }
        var order = Array(roots)
        var cursor = 0
        while cursor < order.count {
            order.append(contentsOf: kids(order[cursor]))
            cursor += 1
        }
        let gap: CGFloat = 26
        var heights = nodes.map(\.rect.height)
        func height(_ group: [Int]) -> CGFloat {
            group.isEmpty ? 0 : group.reduce(-gap) { $0 + heights[$1] + gap }
        }
        for i in order.reversed() {
            let childrenHeight = nodes[i].parentID == nil
                ? max(height(half(i, right: true)), height(half(i, right: false))) : height(kids(i))
            heights[i] = max(heights[i], childrenHeight)
        }
        var result = nodes
        var levels = [Int](repeating: 0, count: nodes.count)
        var widths: [Int: CGFloat] = [:]
        for i in order {
            let level = levels[i]
            widths[level] = max(widths[level] ?? 0, nodes[i].rect.width)
            for (n, child) in kids(i).enumerated() {
                let sign = level == 0 ? (n.isMultiple(of: 2) ? 1 : -1) : (level > 0 ? 1 : -1)
                levels[child] = level + sign
            }
        }
        var x: [Int: CGFloat] = [0: 0]
        for sign in [1, -1] {
            var depth = sign
            while let width = widths[depth], let previousWidth = widths[depth-sign], let previous = x[depth-sign] {
                x[depth] = previous + CGFloat(sign) * ((width + previousWidth)/2 + 82)
                depth += sign
            }
        }
        func layout(_ group: [Int], y: CGFloat) {
            var top = y - height(group)/2
            for i in group {
                let r = nodes[i].rect
                result[i].rect.origin = CGPoint(x: (x[levels[i]] ?? 0) - r.width/2, y: top + (heights[i] - r.height)/2)
                top += heights[i] + gap
            }
        }
        layout(Array(roots), y: 0)
        for i in order {
            let mid = result[i].rect.midY
            if levels[i] == 0 {
                layout(half(i, right: true), y: mid)
                layout(half(i, right: false), y: mid)
            } else {
                layout(kids(i), y: mid)
            }
        }
        return result
    }
}
