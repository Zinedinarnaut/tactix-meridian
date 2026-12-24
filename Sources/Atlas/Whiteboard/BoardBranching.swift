import AppKit

@MainActor extension BoardEditor {
    var selectedNode: BoardItem? {
        guard selection.count == 1, let first = selected.first, first.isNode else { return nil }
        return first
    }
    var hasLockedNodes: Bool { items.contains { $0.isNode && $0.locked } }
    var linking: Bool { linkingFrom != nil }

    func reveal(_ item: BoardItem) {
        let p = screen(item.center)
        let dx = item.rect.width * scale / 2
        let dy = item.rect.height * scale / 2
        if p.x - dx < 22 || p.y - dy < 75 || p.x + dx > viewport.width - 22 || p.y + dy > viewport.height - 108 {
            center = item.center
        }
    }
    func revealClip() {
        guard let clip = items.first(where: { $0.id == library.insertedClip }) else { return }
        choose(.select)
        selection = [clip.id]
        // Keep the new card in context when fitting the board would still
        // leave it readable. On sprawling boards just pan to the clipping.
        let oldScale = scale
        fit()
        if scale < 0.68 {
            scale = max(0.8, min(oldScale, 1))
            center = clip.center
        }
    }

    func createSticky(at point: CGPoint? = nil, color: BoardColor? = nil) {
        choose(.select)
        let size = CGSize(width: 188, height: 176)
        let box = BoardGraph.freeRect(size: size, near: snapped(point ?? center), among: items)
        let item = BoardItem(kind: .note, rect: box, color: color ?? noteColor, fontSize: 18)
        startItem(item)
    }

    private func startItem(_ item: BoardItem) {
        reveal(item)
        if let canvas { canvas.beginLabel(item, new: true) }
        else { commit(items + [item]); selection = [item.id] }
    }

    enum Placement { case independent, child, sibling }
    func addTopic(_ placement: Placement, at point: CGPoint? = nil) {
        focus()
        let reference = selectedNode
        let parent: BoardItem?
        switch placement {
        case .independent: parent = nil
        case .child: parent = reference ?? items.first { $0.isNode && $0.parentID == nil }
        case .sibling: parent = reference?.parentID.flatMap { id in items.first { $0.id == id } }
        }
        choose(.select)
        let siblings = items.filter { $0.isNode && $0.parentID == parent?.id }
        let color: BoardColor = parent.map { $0.parentID == nil ? BoardGraph.branchColor(siblings.count) : $0.color } ?? .blue
        var topic = BoardGraph.topic(parent == nil ? "Main idea" : "New idea", parent: parent?.id, color: color)
        var destination = point ?? center
        if let parent {
            let side: CGFloat
            if let ancestor = items.first(where: { $0.id == parent.parentID }) {
                side = parent.rect.midX >= ancestor.rect.midX ? 1 : -1
            } else { side = siblings.count.isMultiple(of: 2) ? 1 : -1 }
            destination = CGPoint(x: parent.center.x + side * (86 + (parent.rect.width + topic.rect.width)/2),
                                  y: parent.center.y)
        }
        topic.rect = BoardGraph.freeRect(size: topic.rect.size, near: destination, among: items)
        startItem(topic)
    }

    func arrangeNodes() {
        focus()
        guard !hasLockedNodes else { issue = "Unlock all topics before arranging the map."; return }
        linkingFrom = nil
        commit(BoardGraph.arranged(items))
        fit()
    }
    func beginConnection(from item: BoardItem) {
        guard item.isNode && !item.locked else { return }
        choose(.select)
        selection = [item.id]
        linkingFrom = item.id
    }

    /// Cork threads are undirected. On a mind map, the next target becomes
    /// the selected topic's parent. Repeating either action removes the link.
    func connect(to target: BoardItem?) {
        guard let anchor = linkingFrom else { return }
        linkingFrom = nil
        var all = items
        guard let target, target.id != anchor, target.isNode,
              let index = all.firstIndex(where: { $0.id == anchor && !$0.locked }),
              let other = all.firstIndex(where: { $0.id == target.id }) else { return }
        switch library.mode {
        case .corkboard:
            guard !target.locked else { issue = "Unlock the other pin before changing its thread."; return }
            if all[index].threads?.contains(target.id) == true {
                all[index].threads?.removeAll { $0 == target.id }
            } else if all[other].threads?.contains(anchor) == true {
                all[other].threads?.removeAll { $0 == anchor }
            } else {
                all[index].threads = (all[index].threads ?? []) + [target.id]
            }
        case .mindMap:
            let lookup = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
            var check: UUID? = target.id
            var seen = Set<UUID>()
            while let id = check {
                guard id != anchor && seen.insert(id).inserted else {
                    issue = "A topic can’t sit below its own branch."
                    return
                }
                check = lookup[id]?.parentID
            }
            all[index].parentID = all[index].parentID == target.id ? nil : target.id
        case .whiteboard: return
        }
        commit(all)
    }
}
