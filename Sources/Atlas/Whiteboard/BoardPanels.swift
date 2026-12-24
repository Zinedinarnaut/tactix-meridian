import SwiftUI

extension AtlasWhiteboardView {
    var boardList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("My \(library.mode.plural)").font(.headline)
                Spacer()
                BoardButton("plus", "New \(library.mode.name.lowercased())") { panel = nil; library.create() }
            }
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(library.boards) { board in
                        Button {
                            panel = nil; library.select(board.id)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "rectangle").font(.system(size: 16))
                                Text(board.title).lineLimit(1)
                                Spacer()
                                if board.id == library.current?.id { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }.padding(9).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                .background(Color.accentColor.opacity(board.id == library.current?.id ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(height: min(210, CGFloat(library.boards.count) * 40))
            Divider()
            HStack {
                Button("Rename…") { titleDraft = library.current?.title ?? ""; panel = nil; confirm = .rename }
                Button("Duplicate") { panel = nil; library.duplicate() }
                Spacer()
                Button("Delete…", role: .destructive) { panel = nil; confirm = .remove }
            }.buttonStyle(.borderless)
            HStack(spacing: 6) {
                Image(systemName: library.hasUnsavedChanges ? "clock" : "lock")
                Text(library.errorMessage != nil ? "Check encrypted storage" :
                        library.hasUnsavedChanges ? "Saving changes…" : "Local to this profile")
            }.font(.caption).foregroundStyle(.secondary).padding(.top, 4)
        }.padding(14).frame(width: 278)
    }

    var tools: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Tools").font(.headline)
            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 5) {
                ForEach(BoardTool.allCases, id: \.self) { tool in
                    Button { panel = nil; editor.choose(tool) } label: {
                        HStack(spacing: 7) {
                            Image(systemName: tool.symbol).frame(width: 17)
                            Text(tool.label).lineLimit(1)
                            Spacer(minLength: 2)
                            Text(tool.key.uppercased()).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(height: 29).padding(.horizontal, 6).contentShape(Rectangle())
                        .background(Color.accentColor.opacity(editor.tool == tool ? 0.12 : 0.0), in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain).help(tool.label)
                }
                Button { panel = nil; editor.chooseImage() } label: {
                    Label("Image…", systemImage: "photo").frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
                }.buttonStyle(.plain)
            }
            Divider()
            Picker("Surface", selection: $editor.grid) {
                ForEach(BoardGrid.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                Toggle("Snap to grid", isOn: $editor.snap)
                Spacer()
                Toggle("Dark board", isOn: $night)
            }.toggleStyle(.switch).controlSize(.small)
            HStack {
                zoomControls
                Spacer()
                BoardButton("eraser.line.dashed", "Wipe board") { panel = nil; confirm = .wipe }.disabled(editor.items.isEmpty)
                exportMenu
                BoardButton("arrow.up.left.and.arrow.down.right", "Focus mode") { panel = nil; editor.focusMode = true }
            }
            Divider()
            Button { panel = nil; showKeys = true } label: {
                Label("Keyboard shortcuts", systemImage: "keyboard").frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain)
        }.padding(16).frame(width: 338)
    }

    private func stepHeader(_ title: String, _ value: CGFloat) -> some View {
        HStack { Text(title).font(.headline); Spacer(); Text("\(Int(value)) pt").font(.callout).monospacedDigit().foregroundStyle(.secondary) }
    }

    var stylePicker: some View {
        let erase = editor.tool == .eraser
        let kind = editor.styleKind
        let large = kind == .marker || erase
        let thickness = erase ? editor.eraserRadius*2 : editor.styleWidth
        let options: [CGFloat] = erase ? [12, 24, 44, 64, 90] : large ? [8, 12, 20, 30, 42] : [2, 3, 5, 8, 12]
        return VStack(alignment: .leading, spacing: 13) {
            if !erase {
                Text("Colour").font(.headline)
                LazyVGrid(columns: Array(repeating: .init(.flexible()), count: 5), spacing: 8) {
                    ForEach(BoardColor.allCases, id: \.self) { color in
                        let active = editor.styleColor == color
                        Button {
                            if editor.tool == .hand || editor.tool == .select && editor.selection.isEmpty { editor.choose(.pen) }
                            editor.setColor(color)
                        } label: {
                            Circle().fill(Color(nsColor: kind == .note ? color.paperColor : color.swatch))
                                .overlay(Circle().strokeBorder(.gray.opacity(0.4), lineWidth: 0.5))
                                .frame(width: 23, height: 23).padding(3)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(active ? 0.7 : 0), lineWidth: 1.5))
                        }.buttonStyle(.plain).help(color.name).accessibilityLabel(color.name)
                    }
                }
            }
            if kind != .text && kind != .image && kind != .note {
                stepHeader(erase ? "Eraser size" : "Stroke width", thickness)
                HStack(spacing: 8) {
                    ForEach(options, id: \.self) { value in
                        Button {
                            if erase { editor.eraserRadius = value/2 } else { editor.setWidth(value) }
                        } label: {
                            let size = 2 + 18*value/(options.last ?? 1)
                            Circle().fill(Color.primary.opacity(0.78)).frame(width: size, height: size)
                                .frame(width: 35, height: 32)
                                .background(Color.primary.opacity(value == thickness ? 0.12 : 0.04), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain).accessibilityLabel("\(Int(value)) point")
                    }
                }
            }
            if kind?.hasFill == true {
                Toggle("Fill shape", isOn: Binding(get: { editor.selected.first?.filled ?? editor.filled }, set: { value in
                    editor.filled = value; editor.change { $0.filled = value }
                }))
            }
            if kind?.canLabel == true {
                let font = editor.selected.first?.fontSize ?? editor.fontSize
                stepHeader("Text size", font)
                Picker("Text size", selection: Binding(get: { font }, set: { value in
                    editor.fontSize = value; editor.change { $0.fontSize = value }
                })) {
                    ForEach([14,18,22,30,44] as [CGFloat], id: \.self) { Text("\(Int($0))").tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
            }
        }.padding(16).frame(width: 240)
    }
    var arrange: some View {
        VStack(spacing: 10) {
            if let first = editor.editable.first, first.kind.canLabel, editor.selection.count == 1 {
                Button("Edit text") { panel = nil; editor.canvas?.beginLabel(first) }
            }
            HStack {
                Button("Bring to front") { editor.reorder(front: true) }
                Button("Send to back") { editor.reorder(front: false) }
            }
            if editor.editable.count > 1 {
                let grouped = editor.editable.contains(where: { $0.group != nil })
                Button(grouped ? "Ungroup" : "Group") { editor.group(!grouped) }
                Divider()
                Text("Align").font(.headline)
                LazyVGrid(columns: Array(repeating: .init(.flexible()), count: 3), spacing: 6) {
                    ForEach(BoardAlignment.allCases, id: \.self) { direction in
                        Button(direction.rawValue.capitalized) { editor.align(direction) }
                    }
                }
            }
            Button("Fit selection") { editor.fit(onlySelection: true) }
        }.padding(14).frame(width: 260)
    }

    var shortcuts: some View {
        VStack(spacing: 12) {
            HStack { Text("\(library.mode.name) shortcuts").font(.title3.bold()); Spacer(); Button("Done") { showKeys = false }.keyboardShortcut(.defaultAction) }
            Divider()
            ForEach([
                library.mode == .mindMap ? ("Child topic", "Tab") : ("Pick a marker", "1 – 6"),
                library.mode == .mindMap ? ("Sibling topic", "Return") : ("Rub out ink", "E"), ("Move around", "Space + drag"),
                ("Zoom", "Pinch or ⌘ + scroll"), ("Select multiple items", "Shift + click or drag"),
                ("Straight lines and squares", "Shift + drag"), ("Edit a label", "Double-click with Select"),
                ("Group or ungroup", "⌘G or ⇧⌘G"), ("Duplicate", "⌘D"), ("Undo or redo", "⌘Z or ⇧⌘Z"),
                ("Finish typing", "⌘Return"), ("Exit focus mode", "Esc")
            ], id: \.0) { action, chord in
                HStack { Text(action); Spacer(); Text(chord).foregroundStyle(.secondary) }
            }
        }.padding(22).frame(width: 405)
    }
}
