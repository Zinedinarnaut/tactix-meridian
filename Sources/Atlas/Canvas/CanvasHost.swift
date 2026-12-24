import SwiftUI
import AppKit

@MainActor struct CanvasHost: View {
    let dot: DotStore
    let assistant: AssistantStore
    let presentation: CanvasPresentation
    let available: CGFloat
    var fillAvailable = false
    @State private var initialWidth: CGFloat?
    @State private var removing: CanvasLibrary.Entry?
    private var library: CanvasLibrary { dot.canvases }
    private var width: CGFloat {
        let preferred = fillAvailable ? available : (presentation.width ?? available * 0.8)
        return max(CanvasWindowLayout.minimumWidth, min(available, preferred))
    }

    var body: some View {
        HStack(spacing: 0) {
            if fillAvailable {
                Rectangle().fill(AtlasTheme.line).frame(width: 1)
            } else {
                Rectangle().fill(AtlasTheme.line).frame(width: 1)
                    .frame(width: 8).contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { event in
                        if initialWidth == nil { initialWidth = width }
                        presentation.width = min(available, max(CanvasWindowLayout.minimumWidth, (initialWidth ?? width) - event.translation.width))
                    }.onEnded { _ in initialWidth = nil })
                    .accessibilityLabel("Resize Canvas")
            }
            VStack(spacing: 0) {
                if let error = library.error {
                    HStack {
                        Text(error).font(.caption)
                        Button("Retry") { if library.load() { library.flush() } }.buttonStyle(SettingsActionButtonStyle())
                    }.padding(8)
                }
                if presentation.browsing || presentation.selected == nil {
                    picker
                } else if let id = presentation.selected, let doc = library.documents[id] {
                    if library.temporary.contains(id) {
                        HStack {
                            Text("Temporary · until you quit").font(.caption)
                            Spacer()
                            Button("Save to library") { library.keep(id) }.buttonStyle(SettingsActionButtonStyle())
                        }.padding(8)
                    }
                    AtlasCanvasView(document: Binding(get: { library.documents[id] ?? doc },
                                                      set: { if $0.id == id { library.update($0) } }),
                                   assistantName: dot.name, providerName: assistant.providerName, byteLimit: assistant.usesGroq ? 5000 : 1700,
                                   generate: generate, close: { close() })
                        .id(id)
                } else { picker }
            }
        }
        .frame(width: width).background(AtlasTheme.canvas)
        .onAppear { library.load() }
        .onDisappear { library.flush() }
        .sheet(item: $removing) { entry in
            AtlasConfirmation(title: "Delete this canvas?", detail: "“\(entry.title)” and its versions will be removed from this profile.", actionTitle: "Delete", destructive: true) {
                if library.temporary.contains(entry.id) { library.discardTemporary(entry.id) }
                else { library.remove(entry.id) }
                if presentation.selected == entry.id { presentation.selected = nil }
            }
        }
    }

    private func close() {
        if library.flush() {
            presentation.close()
        }
    }

    private var picker: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Canvases").font(.title2.weight(.semibold))
                Spacer()
                ChromeButton(icon: "xmark", label: "Close Canvas") { close() }
            }
            Divider()
            let entries = library.entries
            Text(presentation.listNotice ?? (entries.isEmpty
                 ? "Ask \(dot.name) to start a canvas."
                 : "Ask \(dot.name) to open a title or number, like “open canvas 1”."))
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { number, entry in
                        let temporary = library.temporary.contains(entry.id)
                        HStack(spacing: 12) {
                            Text("\(number + 1)").monospacedDigit().foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: entry.title).lineLimit(2).textSelection(.enabled)
                                HStack(spacing: 5) {
                                    if temporary { Text("Temporary ·") }
                                    Text(entry.date, style: .relative)
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            ChromeButton(icon: "trash", label: temporary ? "Discard temporary canvas" : "Remove canvas") {
                                removing = entry
                            }
                        }.padding(10).background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                    }
                }
            }
        }.padding(16)
    }

    private func generate(_ request: CanvasEditRequest) async throws -> String {
        guard !dot.paused, dot.storageAvailable, presentation.selected == request.documentID,
              library.documents[request.documentID]?.current.id == request.revisionID else { throw CanvasEditError.stale }
        let provider = assistant.configuration.provider
        let keyID = assistant.groqCredentialID
        let limit = assistant.usesGroq ? 5_000 : 1_700
        guard ![request.text, request.instruction, request.before, request.after].contains(where: AtlasSearchQuery.looksSensitive)
        else { throw AssistantError.api("Remove sensitive details before asking for an edit.") }
        let answer = try await CanvasRevisionEngine.generate(request, byteLimit: limit) { prompt in
            try Task.checkCancellation()
            guard !dot.paused, dot.storageAvailable, presentation.selected == request.documentID,
                  library.documents[request.documentID]?.current.id == request.revisionID else { throw CanvasEditError.stale }
            try assistant.validateWorkspace(provider: provider, keyID: keyID)
            return try await DotPlanner.generate(prompt, assistant: assistant)
        }
        try Task.checkCancellation()
        try assistant.validateWorkspace(provider: provider, keyID: keyID)
        guard !dot.paused, dot.storageAvailable, presentation.selected == request.documentID,
              library.documents[request.documentID]?.current.id == request.revisionID else { throw CanvasEditError.stale }
        return answer
    }
}
