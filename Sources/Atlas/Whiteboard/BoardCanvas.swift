import SwiftUI
import AppKit

struct BoardSurface: NSViewRepresentable {
    let editor: BoardEditor
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> BoardCanvas {
        BoardCanvas(editor: editor)
    }
    func updateNSView(_ view: BoardCanvas, context: Context) {
        _ = (editor.center, editor.scale, editor.selection, editor.tool, editor.lineWidth, editor.markerWidth,
             editor.grid, editor.eraserRadius, editor.styleColor, editor.library.current?.updated, editor.linkingFrom)
        view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        view.needsDisplay = true
        view.refreshCursor()
    }
    static func dismantleNSView(_ view: BoardCanvas, coordinator: ()) {
        view.cancelInteraction()
        if view.editor.canvas === view { view.editor.canvas = nil }
    }
}

/// SwiftUI owns the active board and tool. The view buffers one gesture until
/// mouse-up so drawing a stroke, resizing a selection or erasing is one edit.
@MainActor final class BoardCanvas: NSView {
    let editor: BoardEditor
    enum Gesture { case pan, select, move, resize(Int), draw, erase }
    var gesture: Gesture?
    private var baseline: BoardDocument?
    private var preview: [BoardItem]?
    private var draft: BoardItem?
    private var marquee: CGRect?
    private var start = CGPoint.zero, startPixel = CGPoint.zero, prior = CGPoint.zero
    private var initialCenter = CGPoint.zero
    private var originalSelection = Set<UUID>()
    var spaceDown = false
    private var tracked: NSTrackingArea?
    private var hovering = false
    var textEditor: NSTextView?
    var editID: UUID?
    var editBoardID: UUID?
    var editSession = UUID()
    var textBase: BoardItem?
    private var lastCursor: NSCursor?
    private var cursorKey = ""

    init(editor: BoardEditor) {
        self.editor = editor
        super.init(frame: .zero)
        editor.canvas = self
        registerForDraggedTypes([.fileURL, .png, .tiff, .string, .URL])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(editor.library.mode.name + " drawing surface")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resignFirstResponder() -> Bool {
        spaceDown = false
        return super.resignFirstResponder()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, self.editor.canvas === self else { return }
            self.editor.refreshDocument()
            self.editor.fit()
            if !(self.window?.firstResponder is NSTextView) { self.focus() }
        }
    }
    override func updateTrackingAreas() {
        if let tracked { removeTrackingArea(tracked) }
        let tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(tracking)
        tracked = tracking
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; refreshCursor() }
    override func mouseExited(with event: NSEvent) { hovering = false; NSCursor.arrow.set() }
    override func cursorUpdate(with event: NSEvent) { hovering = true; refreshCursor() }
    override func resetCursorRects() {
        if let cursor = lastCursor { addCursorRect(visibleRect, cursor: cursor) }
    }
    func refreshCursor() {
        let tool: BoardTool = spaceDown ? .hand : editor.tool
        let size = min(180, max(3, (tool == .eraser ? editor.eraserRadius * 2 : editor.styleWidth) * editor.scale))
        let key = "\(editor.linking)-\(tool.rawValue)-\(editor.styleColor.rawValue)-\(Int(size.rounded()))-\(gesture != nil)"
        if key != cursorKey {
            cursorKey = key
            switch tool {
            case .select: lastCursor = editor.linking ? .crosshair : .arrow
            case .hand: lastCursor = gesture == nil ? .openHand : .closedHand
            case .text: lastCursor = .iBeam
            case .pen, .marker, .eraser:
                let side = ceil(size) + 6, mid = side / 2
                let fill = tool == .eraser ? NSColor.white.withAlphaComponent(0.4) : editor.styleColor.inkColor.withAlphaComponent(tool == .marker ? 0.46 : 0.93)
                let image = NSImage(size: .init(width: side, height: side), flipped: false) { rect in
                    let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 3, dy: 3))
                    NSColor.white.setStroke(); ring.lineWidth = 2.5; ring.stroke()
                    fill.setFill(); ring.fill()
                    NSColor.black.withAlphaComponent(0.72).setStroke(); ring.lineWidth = 0.9; ring.stroke()
                    return true
                }
                lastCursor = NSCursor(image: image, hotSpot: .init(x: mid, y: mid))
            default: lastCursor = .crosshair
            }
            window?.invalidateCursorRects(for: self)
        }
        if hovering, let window, let root = window.contentView,
           root.hitTest(window.mouseLocationOutsideOfEventStream) === self { lastCursor?.set() }
    }

    func focus() {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }
    func cancelInteraction() {
        endLabel()
        finish()
        spaceDown = false
    }
    private func finish() {
        baseline = nil; gesture = nil; preview = nil; draft = nil; marquee = nil
        needsDisplay = true; refreshCursor()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.saveGState()
        let origin = editor.screen(.zero), s = editor.scale
        c.translateBy(x: origin.x, y: origin.y)
        c.scaleBy(x: s, y: s)
        let visible = CGRect(origin: editor.world(dirtyRect.origin),
                             size: .init(width: dirtyRect.width / s, height: dirtyRect.height / s))
        if editor.grid != .plain {
            var step: CGFloat = 20
            while step * s < 12 { step *= 2 }
            let xs = stride(from: floor(visible.minX / step) * step, through: visible.maxX, by: step)
            let ys = stride(from: floor(visible.minY / step) * step, through: visible.maxY, by: step)
            if editor.grid == .dots {
                c.setFillColor(NSColor.labelColor.withAlphaComponent(0.21).cgColor)
                for x in xs { for y in ys { c.fillEllipse(in: CGRect(x: x-1/s, y: y-1/s, width: 2/s, height: 2/s)) } }
            } else {
                c.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.095).cgColor)
                c.setLineWidth(0.7 / s)
                for x in xs {
                    c.move(to: .init(x: x, y: visible.minY)); c.addLine(to: .init(x: x, y: visible.maxY))
                }
                for y in ys {
                    c.move(to: .init(x: visible.minX, y: y)); c.addLine(to: .init(x: visible.maxX, y: y))
                }
                c.strokePath()
            }
        }
        let items = preview ?? editor.items
        let mode = editor.library.mode
        BoardRenderer.drawBranches(items, mode: mode, in: c)
        BoardRenderer.drawThreads(items, mode: mode, in: c)
        var selectedRect = CGRect.null
        var movable = true
        for var item in items {
            if editor.selection.contains(item.id) {
                selectedRect = selectedRect.union(item.rect)
                if item.locked { movable = false }
            }
            guard item.rect.insetBy(dx: -72, dy: -72).intersects(visible) else { continue }
            if item.id == editID { item.text = "" }
            BoardRenderer.draw(item, mode: mode)
        }
        if let draft { BoardRenderer.draw(draft, mode: mode) }
        BoardRenderer.drawPins(items, mode: mode, in: c)
        let blue = NSColor.controlAccentColor
        c.setLineWidth(1.35/s); c.setStrokeColor(blue.cgColor)
        if !selectedRect.isNull && editID == nil && editor.tool == .select {
            let border = selectedRect.insetBy(dx: -4/s, dy: -4/s)
            if !movable { c.setLineDash(phase: 0, lengths: [4/s, 3/s]) }
            c.stroke(border)
            if movable {
                c.setFillColor(NSColor.white.cgColor)
                for p in corners(border) {
                    let r = CGRect(x: p.x-4/s, y: p.y-4/s, width: 8/s, height: 8/s)
                    c.fillEllipse(in: r); c.strokeEllipse(in: r)
                }
            }
        }
        if let marquee {
            c.setFillColor(blue.withAlphaComponent(0.1).cgColor)
            c.fill(marquee); c.stroke(marquee)
        }
        c.restoreGState()
    }

    private func corners(_ r: CGRect) -> [CGPoint] {
        [r.origin, .init(x: r.maxX, y: r.minY), .init(x: r.maxX, y: r.maxY), .init(x: r.minX, y: r.maxY)]
    }
    func hit(_ p: CGPoint) -> BoardItem? {
        if editor.library.mode == .corkboard,
           let pinned = editor.items.reversed().first(where: { $0.isNode && hypot(p.x-$0.pinPoint.x, p.y-$0.pinPoint.y+8) <= 9 }) {
            return pinned
        }
        return editor.items.reversed().first { $0.contains(p, tolerance: 5/editor.scale) }
    }
    override func mouseDown(with event: NSEvent) {
        focus()
        guard let board = editor.library.current else { return }
        startPixel = convert(event.locationInWindow, from: nil)
        start = editor.world(startPixel)
        prior = start
        baseline = board
        originalSelection = editor.selection
        if spaceDown || editor.tool == .hand {
            gesture = .pan; initialCenter = editor.center; refreshCursor()
        } else if editor.linking {
            finish()
            editor.connect(to: hit(start))
            return
        } else if editor.tool == .eraser {
            gesture = .erase
            preview = BoardEraser.erase(board.items, from: start, to: start, radius: editor.eraserRadius)
        } else if editor.tool == .select {
            let box = editor.selected.boardBounds
            let margin = 4/editor.scale
            if !box.isNull, !editor.selected.contains(where: \.locked),
               let corner = corners(box.insetBy(dx: -margin, dy: -margin)).firstIndex(where: { hypot(start.x-$0.x, start.y-$0.y) < 9/editor.scale }) {
                gesture = .resize(corner)
            } else if let target = hit(start) {
                let ids = editor.members(of: target)
                if event.clickCount == 2, target.kind == .clip { finish(); editor.inspecting = target; return }
                if event.clickCount == 2, target.kind.canLabel, !target.locked {
                    finish(); beginLabel(target); return
                }
                if event.modifierFlags.contains(.shift) {
                    editor.selection.formSymmetricDifference(ids)
                } else if !editor.selection.contains(target.id) { editor.selection = ids }
                if !target.locked && editor.selection.contains(target.id) { gesture = .move }
            } else {
                if event.clickCount == 2, editor.library.mode != .whiteboard {
                    finish()
                    if editor.library.mode == .corkboard { editor.createSticky(at: start) }
                    else { editor.addTopic(.independent, at: start) }
                    return
                }
                if !event.modifierFlags.contains(.shift) { editor.selection = [] }
                gesture = .select
            }
        } else if let kind = editor.tool.kind {
            if ![.pen,.marker].contains(kind) { start = editor.snapped(start) }
            gesture = .draw
            draft = BoardItem(kind: kind, rect: .init(origin: start, size: .init(width: 1, height: 1)),
                              points: kind.usesPoints ? [start] : [], color: editor.styleColor, width: editor.styleWidth,
                              filled: editor.filled, fontSize: editor.fontSize)
            updateDrawing(to: start, shift: false, click: true)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let baseline, baseline.id == editor.library.current?.id else { finish(); return }
        let pixel = convert(event.locationInWindow, from: nil)
        let p = editor.world(pixel)
        let shift = event.modifierFlags.contains(.shift)
        switch gesture {
        case .pan:
            editor.center = .init(x: initialCenter.x - (pixel.x-startPixel.x)/editor.scale,
                                  y: initialCenter.y - (pixel.y-startPixel.y)/editor.scale)
        case .draw:
            if let kind = draft?.kind, kind == .pen || kind == .marker {
                // Only the last curve changes when a new sample arrives.
                // Keep other parts of a busy whiteboard out of the redraw.
                let head = draft?.points.suffix(2).first ?? prior
                let padding = editor.styleWidth * editor.scale + 4
                let damage = BoardItem.bounds([editor.screen(head), editor.screen(prior), pixel])
                updateDrawing(to: p, shift: shift, click: false)
                prior = p
                setNeedsDisplay(damage.insetBy(dx: -padding, dy: -padding))
                return
            }
            updateDrawing(to: p, shift: shift, click: hypot(pixel.x-startPixel.x, pixel.y-startPixel.y) < 4)
        case .erase:
            let old = preview ?? baseline.items
            preview = BoardEraser.erase(old, from: prior, to: p, radius: editor.eraserRadius)
        case .select:
            let area = BoardItem.bounds([start, p])
            marquee = area
            var selection = shift ? originalSelection : []
            for item in baseline.items where item.rect.intersects(area) {
                selection.formUnion(editor.members(of: item))
            }
            editor.selection = selection
        case .move, .resize:
            let chosen = baseline.items.filter { editor.selection.contains($0.id) && !$0.locked }
            let box = chosen.boardBounds
            guard !box.isNull else { break }
            var next = box
            if case .resize(let index) = gesture {
                let anchor = corners(box)[(index + 2) % 4]
                let delta = CGPoint(x: p.x - start.x, y: p.y - start.y)
                let left = [0,3].contains(index), top = index < 2
                var width = max(8, box.width + (left ? -delta.x : delta.x))
                var height = max(8, box.height + (top ? -delta.y : delta.y))
                if shift || (chosen.count == 1 && chosen.first?.kind == .image) {
                    let factor = max(width/box.width, height/box.height)
                    width = box.width*factor; height = box.height*factor
                }
                next = .init(x: anchor.x - (left ? width : 0), y: anchor.y - (top ? height : 0), width: width, height: height)
            } else {
                next.origin = editor.snapped(.init(x: box.minX + p.x - start.x, y: box.minY + p.y - start.y))
            }
            if chosen.count == 1, let item = chosen.first, case .resize = gesture {
                if item.kind == .topic {
                    next.size.width = max(92, next.width)
                    next.size.height = max(item.fontSize+27, next.height)
                } else if item.kind == .clip {
                    next.size.width = max(178, next.width)
                    next.size.height = max(item.image == nil ? 92 : 180, next.height)
                }
            }
            preview = baseline.items.map { item in
                guard editor.selection.contains(item.id), !item.locked else { return item }
                return item.transformed(from: box, to: next)
            }
        case nil: break
        }
        prior = p
        needsDisplay = true
    }

    private func updateDrawing(to p: CGPoint, shift: Bool, click: Bool) {
        guard let kind = draft?.kind else { return }
        if kind == .pen || kind == .marker {
            if let last = draft?.points.last, hypot(p.x-last.x, p.y-last.y) * editor.scale > 0.6 {
                draft?.points.append(p)
                if let old = draft?.rect { draft?.rect = old.union(.init(origin: p, size: .init(width: 0.01, height: 0.01))) }
            }
            return
        }
        var end = editor.snapped(p)
        if click {
            let size: CGSize
            switch kind {
            case .text: size = CGSize(width: 250, height: 52)
            case .note: size = CGSize(width: 176, height: 172)
            case .line, .arrow: size = CGSize(width: 126, height: 0)
            case .frame: size = CGSize(width: 440, height: 300)
            default: size = CGSize(width: 156, height: 106)
            }
            end = .init(x: start.x + size.width, y: start.y + size.height)
        }
        if shift {
            let dx = end.x-start.x, dy = end.y-start.y
            if kind.usesPoints {
                let angle = (atan2(dy,dx) * 4 / .pi).rounded() * .pi / 4
                end = .init(x: start.x + cos(angle)*hypot(dx,dy), y: start.y + sin(angle)*hypot(dx,dy))
            } else {
                let side = max(abs(dx), abs(dy))
                end = .init(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
            }
        }
        if kind.usesPoints { draft?.points = [start, end] }
        var box = BoardItem.bounds([start, end])
        if kind == .note || kind == .text {
            box.size.width = max(96, box.width); box.size.height = max(kind == .note ? 88 : 44, box.height)
        }
        draft?.rect = box
    }

    override func mouseUp(with event: NSEvent) {
        guard let baseline, let active = editor.library.current, active.id == baseline.id, active.updated == baseline.updated else {
            finish(); return
        }
        if case .draw = gesture { mouseDragged(with: event) }
        if case .erase = gesture { mouseDragged(with: event) }
        let drawn = draft, result = preview
        finish()
        if var item = drawn {
            if item.kind.usesPoints { item.rect = BoardItem.bounds(item.points) }
            if item.kind == .pen || item.kind == .marker {
                editor.commit(baseline.items + [item])
            } else {
                editor.choose(.select)
                editor.selection = [item.id]
                if item.kind == .text || item.kind == .note { beginLabel(item, new: true) }
                else {
                    if item.kind == .frame { editor.commit([item] + baseline.items) }
                    else { editor.commit(baseline.items + [item]) }
                }
            }
        } else if let result { editor.commit(result) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard gesture == nil, textEditor == nil else { return }
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            editor.zoom(editor.scale * exp(event.scrollingDeltaY * 0.015), anchor: convert(event.locationInWindow, from: nil))
        } else {
            let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            editor.center.x -= event.scrollingDeltaX * multiplier / editor.scale
            editor.center.y -= event.scrollingDeltaY * multiplier / editor.scale
        }
        needsDisplay = true
    }
    override func magnify(with event: NSEvent) {
        guard gesture == nil, textEditor == nil else { return }
        editor.zoom(editor.scale * (1 + event.magnification), anchor: convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }
}
