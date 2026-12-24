import AppKit

extension BoardCanvas: NSTextViewDelegate {
    func beginLabel(_ item: BoardItem, new: Bool = false) {
        guard item.kind.canLabel, !item.locked else { return }
        endLabel()
        editID = item.id
        editBoardID = editor.library.current?.id
        editSession = UUID()
        textBase = item
        editor.typing = true
        editor.selection = [item.id]
        if new {
            editor.library.commit(editor.items + [item], editSession: editSession)
        }
        let field = NSTextView(frame: labelFrame(item))
        textEditor = field
        field.drawsBackground = false
        field.isRichText = false
        field.importsGraphics = false
        field.textContainerInset = .zero
        field.textContainer?.lineFragmentPadding = 0
        field.textContainer?.widthTracksTextView = true
        field.isHorizontallyResizable = false
        field.isVerticallyResizable = false
        field.allowsUndo = true
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.string = item.text
        field.textColor = BoardRenderer.textColor(item)
        field.insertionPointColor = BoardRenderer.textColor(item)
        let font = BoardRenderer.font(item)
        field.font = NSFontManager.shared.convert(font, toSize: max(1, font.pointSize * editor.scale))
        field.alignment = BoardRenderer.alignment(item)
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
        field.selectAll(nil)
        needsDisplay = true
    }

    private func labelFrame(_ item: BoardItem) -> CGRect {
        let r = BoardRenderer.textRect(item)
        return .init(origin: editor.screen(r.origin),
                     size: .init(width: max(1, r.width*editor.scale), height: max(1, r.height*editor.scale)))
    }

    func textDidChange(_ notification: Notification) {
        guard let field = textEditor, let id = editID, editBoardID == editor.library.current?.id,
              let original = textBase else { return }
        var updated = editor.items
        guard let i = updated.firstIndex(where: { $0.id == id && !$0.locked }) else { return }
        var current = updated[i]
        current.text = field.string
        if current.kind == .text || current.kind == .note || current.kind == .topic {
            let box = BoardRenderer.textRect(current)
            let required = (field.string + " " as NSString).boundingRect(with: .init(width: box.width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: BoardRenderer.font(current)])
            current.rect.size.height = max(original.rect.height, ceil(required.height) + (current.kind == .text ? 9 : 32))
            field.frame = labelFrame(current)
        }
        updated[i] = current
        editor.library.commit(updated, editSession: editSession)
        needsDisplay = true
    }

    func textDidEndEditing(_ notification: Notification) {
        if let field = notification.object as? NSTextView, field === textEditor { endLabel() }
    }
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if textBase?.kind == .topic && editor.library.mode == .mindMap {
            if commandSelector == #selector(NSResponder.insertTab(_:)) {
                focus()
                editor.addTopic(.child)
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)),
               NSApp.currentEvent?.modifierFlags.intersection([.command, .shift]).isEmpty == true {
                focus()
                return true
            }
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) ||
            (commandSelector == #selector(NSResponder.insertNewline(_:)) && NSApp.currentEvent?.modifierFlags.contains(.command) == true) {
            focus()
            return true
        }
        return false
    }
    func endLabel() {
        guard let field = textEditor else { return }
        field.delegate = nil
        if editBoardID == editor.library.current?.id, let id = editID,
           let existing = editor.items.first(where: { $0.id == id }), existing.kind == .text,
           existing.text.isEmpty {
            editor.library.commit(editor.items.filter { $0.id != id }, editSession: editSession)
            editor.selection.remove(id)
        }
        textEditor = nil; textBase = nil; editID = nil; editBoardID = nil
        field.removeFromSuperview()
        editor.typing = false
        needsDisplay = true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.contains(.command),
              !event.modifierFlags.contains(.option), !event.modifierFlags.contains(.control),
              let key = event.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: event) }
        let shift = event.modifierFlags.contains(.shift)
        guard !shift || ["z", "g", "+", "="].contains(key) else { return super.performKeyEquivalent(with: event) }
        switch key {
        case "z": shift ? editor.redo() : editor.undo()
        case "a": editor.selectAll()
        case "c": editor.copySelection()
        case "x": if editor.copySelection() { editor.remove() }
        case "v": editor.paste()
        case "d": editor.duplicate()
        case "g": if editor.editable.count > 1 { editor.group(!shift) }
        case "0": editor.zoom(1)
        case "+", "=": editor.zoom(editor.scale * 1.2)
        case "-": editor.zoom(editor.scale / 1.2)
        default: return super.performKeyEquivalent(with: event)
        }
        needsDisplay = true
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
            super.keyDown(with: event); return
        }
        let delta: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 48 where editor.library.mode == .mindMap: editor.addTopic(.child)
        case 49: spaceDown = true; refreshCursor()
        case 51, 117: editor.remove()
        case 53:
            if editor.linking { editor.linkingFrom = nil }
            else if gesture != nil { cancelInteraction() }
            else if editor.focusMode { editor.focusMode = false }
            else { editor.choose(.select) }
        case 123: editor.nudge(-delta, 0)
        case 124: editor.nudge(delta, 0)
        case 125: editor.nudge(0, delta)
        case 126: editor.nudge(0, -delta)
        case 36, 76:
            if editor.library.mode == .mindMap, editor.selectedNode != nil { editor.addTopic(.sibling) }
            else if let item = editor.editable.first, editor.selection.count == 1 { beginLabel(item) }
        default:
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if let tool = BoardTool.allCases.first(where: { $0.key == key }) { editor.choose(tool) }
            else if let number = Int(key), (1...BoardColor.tray.count).contains(number) {
                editor.pickMarker(BoardColor.tray[number-1])
            } else { super.keyDown(with: event) }
        }
        needsDisplay = true
    }
    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceDown = false; refreshCursor() }
        else { super.keyUp(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        focus()
        let p = editor.world(convert(event.locationInWindow, from: nil))
        let target = hit(p)
        if let target {
            editor.tool = .select
            if !editor.selection.contains(target.id) { editor.selection = editor.members(of: target) }
        }
        let menu = NSMenu()
        func add(_ name: String, _ action: @escaping () -> Void) {
            let item = BoardMenuItem(title: name, action: nil, keyEquivalent: "")
            item.target = item
            item.run = action
            item.action = #selector(BoardMenuItem.invoke)
            menu.addItem(item)
        }
        let model = editor
        if let target {
            if target.kind == .clip {
                add("Read Clipping") { model.inspecting = target }
                if let source = target.source { add("Open Source") { model.openLink(source) } }
            }
            if target.isNode && model.library.mode == .corkboard && !target.locked {
                add("Connect or Remove Thread") { model.beginConnection(from: target) }
            }
            if target.isNode && model.library.mode == .mindMap {
                add("Add Child") { model.selection = [target.id]; model.addTopic(.child) }
                add("Add Sibling") { model.selection = [target.id]; model.addTopic(.sibling) }
                if !target.locked { add("Change Parent") { model.beginConnection(from: target) } }
            }
            if target.kind.canLabel && !target.locked { add("Edit Text") { [weak self] in self?.beginLabel(target) } }
            add("Copy") { model.copySelection() }
            add("Duplicate") { model.duplicate() }
            if !model.editable.isEmpty {
                add("Bring to Front") { model.reorder(front: true) }
                add("Send to Back") { model.reorder(front: false) }
                if model.editable.count > 1 { add("Group") { model.group(true) } }
                if model.editable.contains(where: { $0.group != nil }) { add("Ungroup") { model.group(false) } }
            }
            add(model.editable.isEmpty ? "Unlock" : "Lock") { model.toggleLock() }
            if !model.editable.isEmpty { add("Delete") { model.remove() } }
            menu.addItem(.separator())
        }
        add("Paste") { model.paste(at: p) }
        add("Select All") { model.selectAll() }
        add("Fit Board") { model.fit() }
        return menu
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        focus()
        let p = editor.world(convert(sender.draggingLocation, from: nil))
        let board = sender.draggingPasteboard
        if let url = NSURL(from: board) as URL?, url.isFileURL { editor.insertImage(from: url, at: p) }
        else { editor.paste(board, at: p) }
        return true
    }
}

private final class BoardMenuItem: NSMenuItem {
    var run: (() -> Void)?
    @objc func invoke() { run?() }
}

extension BoardColor {
    static let tray: [BoardColor] = [.ink, .blue, .red, .green, .violet, .orange]
}
extension BoardEditor {
    func pickMarker(_ color: BoardColor) { choose(.pen); self.color = color; canvas?.refreshCursor() }
}
