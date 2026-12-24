import AppKit
import Observation

enum BoardTool: String, CaseIterable {
    case select, hand, pen, marker, eraser, note, text, rectangle, ellipse, diamond, line, arrow, frame
    var kind: BoardKind? { BoardKind(rawValue: rawValue) }
    var label: String {
        switch self {
        case .select: return "Select"
        case .hand: return "Pan"
        case .pen: return "Marker"
        case .marker: return "Highlighter"
        case .note: return "Sticky note"
        case .eraser: return "Dry eraser"
        default: return rawValue.capitalized
        }
    }
    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .hand: return "hand.raised"
        case .pen: return "pencil.tip"
        case .marker: return "highlighter"
        case .eraser: return "eraser"
        case .note: return "note"
        case .text: return "textformat"
        case .rectangle: return "rectangle"
        case .ellipse: return "oval"
        case .diamond: return "diamond"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .frame: return "number"
        }
    }
    var key: String {
        switch self {
        case .select: "v"
        case .hand: "h"
        case .pen: "p"
        case .marker: "m"
        case .eraser: "e"
        case .note: "n"
        case .text: "t"
        case .rectangle: "r"
        case .ellipse: "o"
        case .diamond: "d"
        case .line: "l"
        case .arrow: "a"
        case .frame: "f"
        }
    }
}

enum BoardGrid: String, CaseIterable { case dots, lines, plain }
enum BoardAlignment: String, CaseIterable { case left, center, right, top, middle, bottom }

@MainActor @Observable final class BoardEditor {
    let library: BoardLibrary
    @ObservationIgnored weak var canvas: BoardCanvas?
    var tool: BoardTool = .pen
    var selection = Set<UUID>()
    var color: BoardColor = .ink
    var noteColor: BoardColor = .yellow
    var highlighter: BoardColor = .yellow
    var lineWidth: CGFloat = 5
    var eraserRadius: CGFloat = 22
    var markerWidth: CGFloat = 20
    var filled = false
    var fontSize: CGFloat = 22
    var grid: BoardGrid = .plain
    var snap = false
    var scale: CGFloat = 1
    var center = CGPoint.zero
    var issue: String?
    var typing = false
    var focusMode = false
    var linkingFrom: UUID?
    var inspecting: BoardItem?
    let openLink: (URL) -> Void
    @ObservationIgnored var documentID: UUID?
    @ObservationIgnored var observedRevision: Date?

    init(library: BoardLibrary, openLink: @escaping (URL) -> Void = { _ in }) {
        self.library = library
        self.openLink = openLink
        tool = library.mode.selectTool
        if library.mode == .mindMap { grid = .dots }
    }
    var items: [BoardItem] { library.current?.items ?? [] }
    var selected: [BoardItem] { selection.isEmpty ? [] : items.filter { selection.contains($0.id) } }
    var editable: [BoardItem] { selected.filter { !$0.locked } }
    var styleKind: BoardKind? { tool.kind ?? selected.first?.kind }
    var styleColor: BoardColor {
        if let first = selected.first { return first.color }
        return tool == .note ? noteColor : tool == .marker ? highlighter : color
    }
    var styleWidth: CGFloat { selected.first?.width ?? (tool == .marker ? markerWidth : lineWidth) }
    var viewport: CGSize { canvas?.bounds.size ?? CGSize(width: 900, height: 600) }
    var percent: String { "\(Int((scale * 100).rounded()))%" }

    func focus() { canvas?.focus() }
    func choose(_ next: BoardTool) {
        focus()
        linkingFrom = nil
        tool = next
        selection = []
        canvas?.refreshCursor()
    }
    func refreshDocument() {
        guard let board = library.current else { return }
        if documentID != board.id {
            canvas?.cancelInteraction()
            documentID = board.id
            selection = []
            linkingFrom = nil
            inspecting = nil
            tool = library.mode.selectTool
            fit()
        } else if board.updated != observedRevision && !selection.isEmpty {
            selection.formIntersection(board.items.map(\.id))
            if let linkingFrom, !selection.contains(linkingFrom) { self.linkingFrom = nil }
        }
        observedRevision = board.updated
        canvas?.needsDisplay = true
    }
    func fit(onlySelection: Bool = false) {
        let target = (onlySelection ? selected : items).boardBounds
        guard !target.isNull else { scale = 1; center = .zero; return }
        center = CGPoint(x: target.midX, y: target.midY)
        let bottomMargin: CGFloat = library.mode == .whiteboard ? 0 : 30
        scale = max(0.05, min(1, (max(150, viewport.width-204) / max(1, target.width)),
                              (max(120, viewport.height-186-bottomMargin) / max(1, target.height))))
        if target.height * scale > viewport.height - 240 { center.y += bottomMargin / (2 * scale) }
    }
    func world(_ p: CGPoint) -> CGPoint {
        .init(x: center.x + (p.x - viewport.width/2) / scale,
              y: center.y + (p.y - viewport.height/2) / scale)
    }
    func screen(_ p: CGPoint) -> CGPoint {
        .init(x: (p.x - center.x) * scale + viewport.width/2, y: (p.y - center.y) * scale + viewport.height/2)
    }
    func zoom(_ amount: CGFloat, anchor: CGPoint? = nil) {
        let before = anchor.map(world)
        scale = min(6, max(0.05, amount))
        if let anchor, let before {
            let after = world(anchor)
            center.x += before.x - after.x; center.y += before.y - after.y
        }
    }
    func snapped(_ point: CGPoint) -> CGPoint {
        guard snap else { return point }
        return .init(x: (point.x / 20).rounded() * 20, y: (point.y / 20).rounded() * 20)
    }

    func commit(_ updated: [BoardItem]) {
        guard library.current != nil else { return }
        library.commit(updated)
        if !selection.isEmpty { selection.formIntersection(updated.map(\.id)) }
        canvas?.needsDisplay = true
    }
    func setColor(_ value: BoardColor) {
        if styleKind == .note { noteColor = value }
        else if styleKind == .marker { highlighter = value }
        else { color = value }
        change { $0.color = value }
    }
    func setWidth(_ value: CGFloat) {
        if styleKind == .marker { markerWidth = value } else { lineWidth = value }
        change { $0.width = value }
    }
    func change(_ apply: (inout BoardItem) -> Void) {
        focus()
        var all = items
        for i in all.indices where selection.contains(all[i].id) && !all[i].locked { apply(&all[i]) }
        if !selection.isEmpty { commit(all) }
    }
    func selectAll() { tool = .select; selection = Set(items.map(\.id)) }
    func members(of item: BoardItem) -> Set<UUID> {
        guard let group = item.group else { return [item.id] }
        return Set(items.filter { $0.group == group }.map(\.id))
    }
    func insert(_ additions: [BoardItem], offset: CGSize = .zero) {
        guard !additions.isEmpty else { return }
        let base = additions.boardBounds
        let destination = base.offsetBy(dx: offset.width, dy: offset.height)
        var groups: [UUID: UUID] = [:]
        var identities: [UUID: UUID] = [:]
        for original in additions {
            guard identities[original.id] == nil else { return }
            identities[original.id] = UUID()
        }
        let copies: [BoardItem] = additions.map { original in
            var copy = original.transformed(from: base, to: destination)
            copy.id = identities[original.id] ?? UUID()
            copy.parentID = library.mode == .mindMap ? original.parentID.flatMap { identities[$0] } : nil
            copy.threads = library.mode == .corkboard ? original.threads?.compactMap { identities[$0] } : nil
            if let old = copy.group {
                let new = groups[old] ?? UUID()
                groups[old] = new; copy.group = new
            }
            return copy
        }
        tool = .select
        selection = Set(copies.map(\.id))
        commit(items + copies)
    }
    func duplicate() { insert(selected, offset: .init(width: 22, height: 22)) }
    func remove() {
        var survivors = items.filter { $0.locked || !selection.contains($0.id) }
        if library.mode == .mindMap {
            let removed = Dictionary(uniqueKeysWithValues: editable.map { ($0.id, $0) })
            for i in survivors.indices {
                // Keep surviving branches attached to the nearest retained ancestor.
                var seen = Set<UUID>()
                while let parent = survivors[i].parentID, let node = removed[parent], seen.insert(parent).inserted {
                    survivors[i].parentID = node.parentID
                }
            }
        }
        commit(survivors)
    }
    func reorder(front: Bool) {
        let moving = editable
        let rest = items.filter { $0.locked || !selection.contains($0.id) }
        commit(front ? rest + moving : moving + rest)
    }
    func toggleLock() {
        let lock = !editable.isEmpty
        var updated = items
        for i in updated.indices where selection.contains(updated[i].id) { updated[i].locked = lock }
        commit(updated)
    }
    func group(_ grouped: Bool) {
        let id = grouped ? UUID() : nil
        change { $0.group = id }
    }
    func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        change { $0 = $0.transformed(from: $0.rect, to: $0.rect.offsetBy(dx: dx, dy: dy)) }
    }
    func align(_ alignment: BoardAlignment) {
        let bounds = editable.boardBounds
        change {
            let r = $0.rect
            var dx: CGFloat = 0, dy: CGFloat = 0
            switch alignment {
            case .left: dx = bounds.minX - r.minX
            case .center: dx = bounds.midX - r.midX
            case .right: dx = bounds.maxX - r.maxX
            case .top: dy = bounds.minY - r.minY
            case .middle: dy = bounds.midY - r.midY
            case .bottom: dy = bounds.maxY - r.maxY
            }
            $0 = $0.transformed(from: r, to: r.offsetBy(dx: dx, dy: dy))
        }
    }
    func undo() { focus(); library.undo(); selection = []; canvas?.needsDisplay = true }
    func redo() { focus(); library.redo(); selection = []; canvas?.needsDisplay = true }
}
