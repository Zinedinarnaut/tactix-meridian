import SwiftUI

extension AtlasWhiteboardView {
    var starter: some View {
        let cork = library.mode == .corkboard
        return VStack(spacing: 14) {
            if cork {
                HStack(spacing: -21) {
                    ForEach(Array([BoardColor.teal, .pink, .yellow].enumerated()), id: \.offset) { i, color in
                        NoteStack(color: color).frame(width: 55, height: 53)
                            .overlay(alignment: .top) {
                                Circle().fill(.red.gradient).frame(width: 10)
                                    .shadow(color: .black.opacity(0.45), radius: 1, y: 2)
                            }
                            .rotationEffect(.degrees(Double(i - 1) * 13))
                    }
                }.padding(.vertical, 4)
            } else {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 42, weight: .medium))
                    .symbolRenderingMode(.palette).foregroundStyle(.purple, .blue)
            }
            VStack(spacing: 6) {
                Text(cork ? "Pin your first idea" : "Start with a central idea").font(.title2.bold())
                Text(cork ? "Add notes, photos or web clips.\nUse Thread to connect two pins."
                          : "Press Tab to branch out, or Return to add a sibling.\nDouble-click a topic to edit it.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3)
            }
            HStack(spacing: 10) {
                if cork {
                    Button("Pin a note") { editor.createSticky() }.buttonStyle(.borderedProminent)
                    Button("Add photo…") { editor.chooseImage() }
                } else {
                    Button("Add topic") { editor.addTopic(.independent) }.buttonStyle(.borderedProminent)
                    if let brainstorm { Button("Brainstorm…", action: brainstorm) }
                }
            }.controlSize(.large)
        }
        .padding(.horizontal, 24).padding(.vertical, 20).housing()
    }

    @ViewBuilder func graphTray(width: CGFloat) -> some View {
        let cork = library.mode == .corkboard
        let compact = width < 655
        let node = editor.selectedNode
        if editor.linking {
            HStack {
                Image(systemName: "link")
                Text(cork ? "Click another pin to tie or untie a thread." : "Click a parent topic to attach or detach.")
                    .font(.callout)
                BoardButton("xmark", "Cancel (Esc)") { editor.linkingFrom = nil; editor.focus() }
            }.padding(.leading, 8).housing()
        } else {
            HStack(spacing: 7) {
                HStack(spacing: 3) {
                    if cork {
                        ForEach([BoardColor.yellow, .pink, .teal, .blue, .orange], id: \.self) { color in
                            Button { editor.createSticky(color: color) } label: {
                                NoteStack(color: color).frame(width: 24, height: 23)
                                    .frame(width: compact ? 26 : 32, height: 32).contentShape(Rectangle())
                            }.buttonStyle(.plain).help("Pin a \(color.rawValue) note")
                                .accessibilityLabel("Pin a \(color.rawValue) note")
                        }
                        split
                        BoardButton("photo", "Pin a photo") { editor.chooseImage() }
                    } else {
                        graphAction("plus", "Topic", "Add a new central idea", compact) { editor.addTopic(.independent) }
                        graphAction("arrow.turn.down.right", "Child", "Add a child topic (Tab)", compact) {
                            editor.addTopic(.child)
                        }.disabled(node == nil)
                        graphAction("arrow.down", "Sibling", "Add a sibling topic (Return)", compact) {
                            editor.addTopic(.sibling)
                        }.disabled(node == nil)
                        split
                    }
                    graphAction("link", cork ? "Thread" : "Parent",
                                cork ? "Select a pin, then connect or disconnect another" : "Change or remove a topic’s parent", compact) {
                        if let node { editor.beginConnection(from: node) }
                    }.disabled(node?.locked != false)
                    if !cork {
                        graphAction("point.3.connected.trianglepath.dotted", "Arrange", "Arrange topics and fit", compact) {
                            editor.arrangeNodes()
                        }.disabled(editor.items.isEmpty)
                        if let brainstorm { BoardButton("sparkles", "Brainstorm a new map", action: brainstorm) }
                    }
                }.housing()
                if width >= 765 { zoomControls.housing() }
                else { BoardButton("arrow.up.left.and.down.right.magnifyingglass", "Fit entire board") { editor.fit() }.housing() }
            }
        }
    }

    @ViewBuilder private func graphAction(_ symbol: String, _ name: String, _ tip: String, _ compact: Bool,
                                          action: @escaping () -> Void) -> some View {
        if compact {
            BoardButton(symbol, tip, action: action)
        } else {
            Button(action: action) {
                Label(name, systemImage: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 5).frame(height: 32).contentShape(Rectangle())
            }.buttonStyle(.plain).help(tip)
        }
    }

    func clipViewer(_ clip: BoardItem) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label(clip.source?.host ?? "Web clipping", systemImage: "globe").lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { editor.inspecting = nil }.keyboardShortcut(.defaultAction)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(clip.sourceTitle ?? "Web clipping").font(.title2.bold()).textSelection(.enabled)
                    if let image = BoardRenderer.decodedImage(clip.image) {
                        Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    if !clip.text.isEmpty { Text(clip.text).font(.body).lineSpacing(4).textSelection(.enabled) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let source = clip.source {
                Divider()
                Button {
                    editor.inspecting = nil
                    editor.openLink(source)
                } label: {
                    Label("Open source page", systemImage: "arrow.up.right.square")
                }.help(source.absoluteString)
            }
        }.padding(22).frame(width: 455, height: 440)
    }
}

private struct NoteStack: View {
    let color: BoardColor
    var body: some View {
        let paper = Color(nsColor: color.paperColor)
        RoundedRectangle(cornerRadius: 2).fill(paper.gradient)
            .overlay(alignment: .top) { Rectangle().fill(.black.opacity(0.055)).frame(height: 4) }
            .shadow(color: .black.opacity(0.2), radius: 1, y: 2)
            .shadow(color: .black.opacity(0.09), radius: 3, y: 3)
    }
}

/// The grain is a small, repeatable bitmap. Panning a board never regenerates it.
struct CorkSurface: View {
    let night: Bool
    var body: some View {
        ZStack {
            Image(nsImage: Self.grain).resizable(resizingMode: .tile)
            LinearGradient(colors: [.white.opacity(0.12), .clear, .black.opacity(0.09)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if night { Color.black.opacity(0.46) }
            Rectangle().strokeBorder(.black.opacity(0.45), lineWidth: 9).blur(radius: 7)
            Rectangle().strokeBorder(LinearGradient(colors: [.brown, Color(red: 0.91, green: 0.75, blue: 0.52), .brown],
                                                   startPoint: .top, endPoint: .bottom), lineWidth: 7)
        }.clipped().allowsHitTesting(false)
    }

    private static let grain: NSImage = {
        let side = 300
        var seed: UInt32 = 413
        func random(_ n: UInt32) -> Int {
            seed = seed &* 1664525 &+ 1013904223
            return Int((seed >> 8) % n)
        }
        let size = CGSize(width: side, height: side)
        guard let bitmap = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let raw = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return NSImage(size: size) }
        for offset in stride(from: 0, to: side * side * 4, by: 4) {
            let light = random(49) - 24
            raw[offset] = UInt8(202 + light)
            raw[offset+1] = UInt8(154 + light)
            raw[offset+2] = UInt8(106 + light)
        }
        for _ in 0..<7800 {
            let bright = random(2) == 1
            let opacity = CGFloat(random(13) + 3) / 100
            bitmap.setFillColor(red: bright ? 1 : 0.28, green: bright ? 0.88 : 0.12,
                                blue: bright ? 0.63 : 0.03, alpha: opacity)
            let x = CGFloat(random(306) - 3), y = CGFloat(random(306) - 3)
            bitmap.move(to: CGPoint(x: x, y: y))
            bitmap.addLine(to: CGPoint(x: x + CGFloat(random(6)), y: y + CGFloat(random(4) - 2)))
            bitmap.addLine(to: CGPoint(x: x + CGFloat(random(4)), y: y + CGFloat(random(5) + 1)))
            bitmap.addLine(to: CGPoint(x: x - CGFloat(random(4)), y: y + CGFloat(random(3))))
            bitmap.closePath()
            bitmap.fillPath()
        }
        guard let image = bitmap.makeImage() else { return NSImage(size: size) }
        return NSImage(cgImage: image, size: size)
    }()
}
