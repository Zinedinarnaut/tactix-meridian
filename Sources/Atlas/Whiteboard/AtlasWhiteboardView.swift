import SwiftUI

@MainActor struct AtlasWhiteboardView: View {
    @State var editor: BoardEditor
    @State var panel: Panel?
    @State var confirm: Confirmation?
    @State var titleDraft = ""
    @State var night = false
    @State var showKeys = false
    @State private var zoomPopover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var library: BoardLibrary { editor.library }

    enum Panel { case library, tools, style, arrange }
    enum Confirmation { case remove, wipe, rename }

    let brainstorm: (() -> Void)?
    init(library: BoardLibrary, openLink: @escaping (URL) -> Void = { _ in }, brainstorm: (() -> Void)? = nil) {
        self.brainstorm = brainstorm
        _editor = State(initialValue: BoardEditor(library: library, openLink: openLink))
    }

    var body: some View {
        GeometryReader { size in
            ZStack {
                switch library.mode {
                case .whiteboard: BoardEnamel(night: night)
                case .corkboard: CorkSurface(night: night)
                case .mindMap: Color(white: night ? 0.105 : 0.975)
                }
                if library.current != nil {
                    BoardSurface(editor: editor)
                        .environment(\.colorScheme, night ? .dark : .light)
                        .padding(6)
                    if library.mode != .whiteboard, !editor.focusMode, !editor.typing,
                       editor.items.isEmpty, editor.tool == .select {
                        starter
                    }
                    VStack(spacing: 0) {
                        if editor.focusMode {
                            HStack {
                                Spacer()
                                BoardButton("arrow.down.right.and.arrow.up.left", "Exit focus mode (Esc)") { editor.focusMode = false }.housing()
                            }
                        } else {
                            controls(width: size.size.width)
                        }
                        if let error = library.errorMessage {
                            HStack(spacing: 10) {
                                Text(error).font(.callout)
                                Button("Retry") { library.retry() }
                            }.padding(8).housing().padding(.top, 6)
                        }
                        Spacer(minLength: 0)
                        if !editor.typing && !editor.focusMode {
                            bottomBar(width: size.size.width)
                        }
                    }
                    .padding(.top, 22).padding(.horizontal, 24).padding(.bottom, 7)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: editor.focusMode)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "lock").font(.system(size: 24))
                        Text(library.errorMessage ?? "Opening \(library.mode.plural)…")
                            .multilineTextAlignment(.center).frame(maxWidth: 380)
                        Button("Retry") { library.retry() }
                    }.padding(20).housing()
                }
            }
        }
        .onAppear { library.load(); editor.refreshDocument() }
        .onChange(of: library.vaultState) { _, state in if state == .ready { library.load() } }
        .onChange(of: library.current?.id) { editor.refreshDocument() }
        .onChange(of: library.current?.updated) { editor.refreshDocument() }
        .onChange(of: library.insertedClip) { editor.revealClip() }
        .sheet(item: $editor.inspecting) { clipViewer($0) }
        .onDisappear { editor.canvas?.cancelInteraction(); library.flush() }
        .alert("Rename \(library.mode.name.lowercased())", isPresented: confirming(.rename)) {
            TextField("Board name", text: $titleDraft)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { library.rename(String(titleDraft.prefix(100))) }
                .disabled(titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("Delete this \(library.mode.name.lowercased())?", isPresented: confirming(.remove)) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { library.delete() }
        } message: { Text("“\(library.current?.title ?? "")” and everything on it will be deleted from this profile.") }
        .alert("Wipe the board?", isPresented: confirming(.wipe)) {
            Button("Cancel", role: .cancel) {}
            Button("Wipe ink") { editor.commit(editor.items.filter { $0.locked || ![.pen,.marker].contains($0.kind) }) }
            Button("Clear unlocked items", role: .destructive) { editor.commit(editor.items.filter(\.locked)) }
        } message: { Text("Locked items stay in place. You can undo this change.") }
        .alert(library.mode.name, isPresented: Binding(get: { editor.issue != nil }, set: { if !$0 { editor.issue = nil } })) {
            Button("OK") { editor.issue = nil }
        } message: { Text(editor.issue ?? "") }
        .sheet(isPresented: $showKeys) { shortcuts }
    }

    private func confirming(_ value: Confirmation) -> Binding<Bool> {
        Binding(get: { confirm == value }, set: { if !$0 && confirm == value { confirm = nil } })
    }

    func popover(_ value: Panel) -> Binding<Bool> {
        Binding(get: { panel == value }, set: { if !$0 && panel == value { panel = nil } })
    }
    func show(_ value: Panel) { editor.focus(); panel = panel == value ? nil : value }

    private func controls(width: CGFloat) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                Button { show(.library) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "rectangle.on.rectangle").font(.system(size: 15, weight: .medium))
                        if width >= 530 {
                            Text(library.current?.title ?? library.mode.name).font(.system(size: 13, weight: .semibold))
                                .lineLimit(1).truncationMode(.tail)
                                .frame(maxWidth: width > 920 ? 186 : 125, alignment: .leading)
                                .fixedSize(horizontal: true, vertical: true)
                        }
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    }.padding(.horizontal, 10).frame(height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("My \(library.mode.plural)").accessibilityLabel("My \(library.mode.plural)")
                .popover(isPresented: popover(.library), arrowEdge: .bottom) { boardList }
                split
                BoardButton("arrow.uturn.backward", "Undo (⌘Z)") { editor.undo() }.disabled(!library.canUndo)
                BoardButton("arrow.uturn.forward", "Redo (⇧⌘Z)") { editor.redo() }.disabled(!library.canRedo)
            }.housing()
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                BoardButton("cursorarrow", "Select objects (V)", active: editor.tool == .select) { editor.choose(.select) }
                if width >= 655 {
                    BoardButton("hand.raised", "Pan (H or hold Space)", active: editor.tool == .hand) { editor.choose(.hand) }
                }
                Button { show(.style) } label: {
                    HStack(spacing: 6) {
                        let erase = editor.tool == .eraser
                        ZStack {
                            Circle().strokeBorder(Color.primary.opacity(0.17), lineWidth: 1).frame(width: 20, height: 20)
                            if erase { Image(systemName: "eraser").font(.system(size: 11)) }
                            else {
                                let size = max(5, min(16, editor.styleWidth+4))
                                Circle().fill(Color(nsColor: editor.styleColor.swatch)).frame(width: size, height: size)
                                    .environment(\.colorScheme, night ? .dark : .light)
                                    .overlay(Circle().stroke(.secondary.opacity(0.45), lineWidth: 0.6))
                            }
                        }
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    }.padding(.horizontal, 6).frame(height: 32).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Ink and size").help("Ink and size")
                    .popover(isPresented: popover(.style), arrowEdge: .bottom) { stylePicker }
                BoardButton("square.grid.2x2", "More tools", active: ![.pen,.hand,.select,.eraser].contains(editor.tool)) { show(.tools) }
                    .popover(isPresented: popover(.tools), arrowEdge: .bottom) { tools }
                if width >= 460 {
                    split
                    BoardButton("eraser.line.dashed", "Wipe board") { editor.focus(); confirm = .wipe }.disabled(editor.items.isEmpty)
                    exportMenu
                }
                if width >= 730 {
                    BoardButton("arrow.up.left.and.arrow.down.right", "Focus mode") { editor.focus(); editor.focusMode = true }
                }
            }.housing()
        }
    }
    var split: some View { Divider().frame(height: 18).padding(.horizontal, 3) }
    var exportMenu: some View {
        Menu {
            Button("Export PNG…") { editor.exportPNG() }
            Button("Export PDF…") { editor.exportPDF() }
            if !editor.selection.isEmpty { Button("Copy Selection") { editor.copySelection() } }
        } label: {
            Image(systemName: "square.and.arrow.up").font(.system(size: 15, weight: .medium)).frame(width: 32, height: 32)
        }
        .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
        .accessibilityLabel("Export board").help("Export board").disabled(editor.items.isEmpty)
    }

    private func bottomBar(width: CGFloat) -> some View {
        VStack(spacing: 8) {
            if !editor.selection.isEmpty {
                HStack(spacing: 3) {
                    if let clip = editor.selectedNode, clip.kind == .clip {
                        BoardButton("doc.text.magnifyingglass", "Read clipping") { editor.inspecting = clip }
                        if let source = clip.source {
                            BoardButton("arrow.up.right.square", "Open source page") { editor.openLink(source) }
                        }
                        split
                    }
                    BoardButton("slider.horizontal.3", "Edit selection") { show(.arrange) }
                        .popover(isPresented: popover(.arrange), arrowEdge: .top) { arrange }
                    BoardButton("plus.square.on.square", "Duplicate (⌘D)") { editor.duplicate() }
                    BoardButton(editor.editable.isEmpty ? "lock.open" : "lock", "Lock or unlock") { editor.toggleLock() }
                    BoardButton("trash", "Delete selected items") { editor.remove() }.disabled(editor.editable.isEmpty)
                }.housing()
            }
            if library.mode != .whiteboard {
                graphTray(width: width).padding(.bottom, 14)
            } else {
                markerBar(width: width)
            }
        }
    }

    private func markerBar(width: CGFloat) -> some View {
        ZStack(alignment: .bottomTrailing) {
            MarkerTray(editor: editor, available: width < 1050 ? width - 24 : width - 260)
                .frame(maxWidth: .infinity)
            if width >= 1050 || editor.scale != 1 || editor.center != .zero {
                Button { zoomPopover.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                        Text(editor.percent).monospacedDigit()
                    }.font(.system(size: 11, weight: .medium)).padding(.horizontal, 6).frame(height: 22)
                }.buttonStyle(.plain).housing().padding(.bottom, width < 1050 ? 58 : 14)
                    .help("Zoom and fit").popover(isPresented: $zoomPopover, arrowEdge: .top) { zoomControls.padding(10) }
            }
        }
    }
    var zoomControls: some View {
        HStack(spacing: 2) {
            BoardButton("minus", "Zoom out") { editor.zoom(editor.scale / 1.25) }
            Button(editor.percent) { editor.zoom(1) }.buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium)).monospacedDigit().frame(width: 50)
            BoardButton("plus", "Zoom in") { editor.zoom(editor.scale * 1.25) }
            split
            BoardButton("arrow.up.left.and.down.right.magnifyingglass", "Fit entire board") { editor.fit() }
        }
    }
}

struct BoardButton: View {
    let symbol: String
    let title: String
    let active: Bool
    let action: () -> Void
    @State private var over = false
    @Environment(\.isEnabled) private var enabled
    init(_ symbol: String, _ title: String, active: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol; self.title = title; self.active = active; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .foregroundStyle(active ? Color.accentColor : .primary)
                .frame(width: 32, height: 32)
                .background(active ? Color.accentColor.opacity(0.13) : Color.primary.opacity(over && enabled ? 0.07 : 0),
                            in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title).help(title)
            .opacity(enabled ? 1 : 0.32).onHover { over = $0 }
    }
}
extension View {
    func housing() -> some View {
        padding(4)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.09), radius: 6, y: 2)
    }
}

private struct BoardEnamel: View {
    let night: Bool
    var body: some View {
        let frame = [0.55, 0.87, 0.98, 0.73, 0.62, 0.88, 0.53].map { Color(white: $0) }
        ZStack {
            LinearGradient(colors: frame, startPoint: .top, endPoint: .bottom).frame(height: 7).frame(maxHeight: .infinity, alignment: .top)
            LinearGradient(colors: frame, startPoint: .bottom, endPoint: .top).frame(height: 7).frame(maxHeight: .infinity, alignment: .bottom)
            LinearGradient(colors: frame, startPoint: .leading, endPoint: .trailing).frame(width: 7).frame(maxWidth: .infinity, alignment: .leading)
            LinearGradient(colors: frame, startPoint: .trailing, endPoint: .leading).frame(width: 7).frame(maxWidth: .infinity, alignment: .trailing)
            Rectangle()
                .fill(LinearGradient(colors: night ? [Color(white: 0.115), Color(white: 0.15)] :
                    [Color(white: 0.97), .white, Color(red: 0.98, green: 0.987, blue: 0.99)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Rectangle().stroke(.black.opacity(0.16), lineWidth: 1))
                .overlay(Rectangle().stroke(.black.opacity(0.07), lineWidth: 7).blur(radius: 6).clipped())
                .padding(7)
        }.allowsHitTesting(false)
    }
}
