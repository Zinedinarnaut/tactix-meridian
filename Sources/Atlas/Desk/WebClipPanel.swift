import AppKit
import SwiftUI
import ChromiumBridge
import ImageIO

enum AtlasClipSource {
    static func isWeb(_ url: URL) -> Bool {
        ["https","http"].contains(url.scheme?.lowercased() ?? "") && url.host?.isEmpty == false &&
            url.user == nil && url.password == nil
    }
    static func source(_ string: String, includeQuery: Bool = false) -> String? {
        guard let url = URL(string: string), isWeb(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.fragment = nil
        if !includeQuery { parts.query = nil }
        return parts.string
    }
    // No form fields, DOM attributes, remote fetches or clipboard access.
    static let excerptScript = """
    (() => {
      const s = window.getSelection();
      const exclude = 'input,textarea,select,form,[contenteditable],[hidden],[aria-hidden="true"],[role="textbox"]';
      const safe = n => n && !(n.nodeType === 1 ? n : n.parentElement)?.closest(exclude);
      let text = s && !s.isCollapsed && s.rangeCount === 1 && safe(s.anchorNode) && safe(s.focusNode)
          && !Array.from(document.querySelectorAll(exclude)).some(n => s.containsNode(n, true))
          ? s.toString().slice(0,6000).trim() : '';
      if (text) return {kind:'Selection', text};
      const root = document.querySelector('article, main') || document.body;
      if (root) for (const p of root.querySelectorAll('h1,h2,p,li,blockquote')) {
        if (p.closest(exclude) || p.querySelector(exclude) || !p.getClientRects().length) continue;
        const line = p.innerText?.trim();
        if (line) text += (text ? '\\n\\n' : '') + line.slice(0,1800);
        if (text.length >= 1600) break;
      }
      return {kind:text ? 'Page excerpt' : 'Link', text:text.slice(0,1800)};
    })()
    """
    @MainActor static func excerpt(_ view: NCChromiumView) async -> (String,String) {
        await withCheckedContinuation { continuation in
            view.evaluateJavaScript(excerptScript) { value, _ in
                let parsed = value as? [String: String]
                let kind = parsed?["kind"] == "Selection" ? "Selection" : "Page excerpt"
                let text = String((parsed?["text"] ?? "").prefix(6000))
                continuation.resume(returning: (text.isEmpty ? "Link" : kind, text))
            }
        }
    }
    @MainActor static func screenshot(_ view: NCChromiumView) async -> Data? {
        let bytes: Data? = await withCheckedContinuation { continuation in
            view.captureClipImage { image, _ in continuation.resume(returning: image) }
        }
        guard let bytes else { return nil }
        return await Task.detached(priority: .userInitiated) { BoardImage.decode(bytes)?.data }.value
    }
    static func crop(_ bytes: Data, region: CGRect?) -> Data? {
        guard let region else { return bytes }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let bounded = region.standardized.intersection(.init(x: 0, y: 0, width: 1, height: 1))
        guard !bounded.isNull, !bounded.isEmpty else { return nil }
        let crop = bounded.applying(.init(scaleX: CGFloat(image.width), y: CGFloat(image.height))).integral
        guard let clipped = image.cropping(to: crop) else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: clipped)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        return BoardImage.decode(png)?.data
    }
}

@MainActor struct WebClipPanel: View {
    let store: BrowserStore
    let resources: BrowserProfileResources
    @Environment(\.dismiss) private var dismiss
    @State private var destination: DeskAction = .corkboard
    @State private var title = ""
    @State private var quote = ""
    @State private var origin = ""
    @State private var label = "Link"
    @State private var image: Data?
    @State private var crop: CGRect?
    @State private var tabID: UUID?
    @State private var fetching = true
    @State private var query = false
    @State private var message: String?
    private var source: String? { AtlasClipSource.source(origin, includeQuery: query) }
    private var tooLong: Bool { title.count > 180 || quote.count > 6000 }
    private var canSave: Bool {
        valid && !fetching && !tooLong && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var valid: Bool {
        !store.isPrivate && store.selection == tabID && store.selectedTab.isWebsite &&
            store.selectedTab.url == origin && source != nil
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("Clip webpage", systemImage: "scissors").font(.title3.bold())
                Spacer()
                if fetching { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TextField("Title", text: $title).textFieldStyle(.plain).font(.system(size: 17, weight: .semibold))
                .onSubmit { save() }
            Text(source ?? "Open a regular HTTP or HTTPS page to save a clip.").font(.caption)
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(source ?? "")
            if URLComponents(string: origin)?.query != nil {
                Toggle("Include URL query parameters", isOn: $query).controlSize(.small)
            }
            HStack {
                Text(label).font(.headline)
                Spacer()
                if !quote.isEmpty { Button("Remove excerpt") { quote = ""; label = "Link" } }
                if image == nil {
                    Button("Capture visible page") { Task { await capture() } }
                        .disabled(!valid || fetching || !store.library.canRead(origin) || store.selectedTab.webView == nil)
                }
            }.buttonStyle(.borderless)
            TextEditor(text: $quote).scrollContentBackground(.hidden).font(.body).padding(8)
                .frame(height: image == nil ? 150 : 76)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                .overlay(alignment: .topLeading) {
                    if quote.isEmpty { Text("Add a note…").foregroundStyle(.secondary).padding(.horizontal, 13).padding(.vertical, 8).allowsHitTesting(false) }
                }
            if let image, let preview = NSImage(data: image) {
                HStack {
                    Text("Drag to crop the preview").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset crop") { crop = nil }.disabled(crop == nil)
                    Button("Remove image") { self.image = nil; crop = nil }
                }.buttonStyle(.borderless)
                ClipPreview(image: preview, region: $crop).frame(height: 178)
            }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if tooLong {
                Text("Use up to 180 characters for the title and 6,000 for the excerpt.")
                    .font(.callout).foregroundStyle(.red)
            }
            if !valid && !origin.isEmpty { Text("The page changed. Reopen Web Clipping to try again.").foregroundStyle(.secondary) }
            Divider()
            HStack {
                Picker("Save to", selection: $destination) {
                    ForEach([DeskAction.corkboard, .notebook, .whiteboard, .mindMap]) { action in
                        Label(action.rawValue, systemImage: action.symbol).tag(action)
                    }
                }.frame(width: 210)
                Spacer()
                Button("Save and open") { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
        }.padding(22).frame(width: 548).background(AtlasTheme.canvas)
            .task { await prepare() }
    }

    private func prepare() async {
        defer { fetching = false }
        guard !store.isPrivate, store.selectedTab.isWebsite else { return }
        let tab = store.selectedTab
        tabID = tab.id; origin = tab.url; title = String(tab.title.prefix(180))
        guard valid, let view = tab.webView, view.pageURL == origin, store.library.canRead(origin) else {
            message = "Page contents are unavailable. You can still save the link and your own notes."
            return
        }
        let (type, value) = await AtlasClipSource.excerpt(view)
        guard valid, tab.webView === view, view.pageURL == origin, store.library.canRead(origin) else { return }
        if quote.isEmpty { label = type; quote = value }
    }
    private func capture() async {
        guard valid, !fetching, let view = store.selectedTab.webView, view.pageURL == origin, store.library.canRead(origin) else { return }
        fetching = true; message = nil
        defer { fetching = false }
        guard let data = await AtlasClipSource.screenshot(view), valid, view === store.selectedTab.webView,
              view.pageURL == origin, store.library.canRead(origin) else {
            message = "TACTIX Meridian couldn’t capture this page. You can still save text or a link."
            return
        }
        image = data; crop = nil
    }
    private func save() {
        guard canSave, store.desk.pending == nil, let source else { return }
        var png: Data?
        if let image {
            guard let encoded = AtlasClipSource.crop(image, region: crop) else { message = "Reset the crop and try again."; return }
            png = encoded
        }
        let clip = AtlasWebClip(title: title, url: source, text: quote, image: png)
        let saved: Bool
        switch destination {
        case .notebook: saved = resources.notebook.addClip(clip)
        case .corkboard: saved = resources.corkboards.addClip(clip)
        case .mindMap: saved = resources.mindMaps.addClip(clip)
        case .whiteboard: saved = resources.whiteboards.addClip(clip)
        default: return
        }
        guard saved else { message = "TACTIX Meridian couldn’t save this clip. Check the destination and encrypted storage before retrying."; return }
        let target = destination
        store.desk.pending = { [weak store] in store?.runDesk(target) }
        dismiss()
    }
}

private struct ClipPreview: View {
    let image: NSImage
    @Binding var region: CGRect?
    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / max(1, image.size.width), proxy.size.height / max(1, image.size.height))
            let w = image.size.width*scale, h = image.size.height*scale
            Image(nsImage: image).resizable().frame(width: w, height: h)
                .overlay(alignment: .topLeading) {
                    if let r = region {
                        Rectangle().fill(.blue.opacity(0.15)).overlay(Rectangle().stroke(.blue, lineWidth: 2))
                            .frame(width: w*r.width, height: h*r.height).offset(x: w*r.minX, y: h*r.minY)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 3).onChanged { event in
                    let r = CGRect(x: event.startLocation.x / w, y: event.startLocation.y / h,
                                   width: event.translation.width / w, height: event.translation.height / h).standardized
                        .intersection(CGRect(x: 0,y: 0,width: 1,height: 1))
                    if !r.isNull && r.width*w > 3 && r.height*h > 3 { region = r }
                })
                .position(x: proxy.size.width/2, y: proxy.size.height/2)
        }.frame(maxWidth: .infinity).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }
}
