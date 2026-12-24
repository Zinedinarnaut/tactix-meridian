import AppKit
import SwiftUI

struct NewTabLayout {
    let width: CGFloat
    let top: CGFloat
    let showsGreeting: Bool
    let compact: Bool

    init(size: CGSize) {
        // The identification menu has its own strip so a scrolled editor
        // cannot move underneath it in a short or split window.
        let available = max(0, size.height - 42)
        compact = size.width < 315
        showsGreeting = available >= 352 && !compact
        let sideInset: CGFloat = compact ? 6 : size.width > 640 ? 40 : 16
        width = max(1, min(860, size.width - 2 * sideInset, max(560, size.width * 0.574)))
        let desired = size.height * 0.41 - 42
        top = max(showsGreeting ? 135 : 12, min(desired, available - 305))
    }
}

struct NewTabView: View {
    var store: BrowserStore
    @State private var prompt = ""
    @State private var agentMode = true
    @State private var showDotMenu = false
    @State private var showTools = false
    @State private var composerFocused = false
    @AppStorage(WritingPreferences.checkSpellingKey) private var checkSpelling = true
    @AppStorage(WritingPreferences.automaticCorrectionKey) private var automaticCorrection = true
    @State private var dictation = DictationService()
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var name: String { store.dot?.name ?? "Dot" }
    private var asking: Bool { agentMode && !store.isPrivate }
    private var input: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var placeholder: String {
        if dictation.isRecording { return "Listening…" }
        return asking ? "Ask \(name) or type URL" : "Search \(store.searchProvider.rawValue) or type URL"
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = NewTabLayout(size: geometry.size)
            VStack(alignment: .leading, spacing: 0) {
                identity.padding(.horizontal, 18).padding(.top, 12).frame(height: 42)
                ScrollView {
                    VStack(spacing: 0) {
                        composer(compact: layout.compact)
                            .background(alignment: .top) {
                                NewTabAurora(accent: store.atlasAccent)
                                    .frame(width: layout.width, height: min(285, layout.top) + 18)
                                    .offset(y: -min(285, layout.top))
                            }
                            .overlay(alignment: .top) {
                                if input.isEmpty && layout.showsGreeting {
                                    NewTabGreeting(message: store.isPrivate ? "Where should we go?" : "What should we do today?")
                                        .offset(y: -105).transition(.opacity)
                                }
                            }
                        if let error = dictation.error {
                            Text(error).font(.caption).foregroundStyle(.secondary).padding(.top, 10)
                        }
                        suggestions
                    }
                    .frame(width: layout.width)
                    .padding(.top, layout.top).padding(.bottom, 18)
                    .frame(maxWidth: .infinity)
                    .animation(reduceMotion ? nil : AtlasMotion.quick, value: input.isEmpty)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .background(SeasonalSky().opacity(0.45))
            .background(AtlasTheme.canvas)
        }
        .onAppear {
            if store.selectedTab.isHome && !store.splitActive && !store.showAssistant && !store.showLibrary {
                composerFocused = true
            }
        }
        .onDisappear { dictation.stop() }
    }

    @ViewBuilder private var identity: some View {
        if store.isPrivate {
            Label("Private browsing", systemImage: "eye.slash").font(.system(size: 14)).foregroundStyle(.secondary)
        } else {
            Button { showDotMenu.toggle() } label: {
                HStack(spacing: 8) {
                    Text(name).font(.system(size: 18, weight: .medium)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    if store.dotUnread > 0 {
                        Text(store.dotUnread.formatted()).font(.caption.bold()).foregroundStyle(store.atlasAccent)
                    }
                }.frame(height: 30).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Dot options")
                .popover(isPresented: $showDotMenu, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Button {
                            showDotMenu = false
                            store.runDesk(.ask)
                        } label: {
                            HStack(spacing: 10) {
                                if let dot = store.dot {
                                    DotAvatar(size: 31, working: dot.isRunning).dotAppearance(dot)
                                }
                                Text("Open " + name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                                Spacer()
                                Image(systemName: "arrow.up.right").foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }
                        Divider()
                        AtlasMenuRow(icon: "gearshape", title: "Dot settings", disclosure: "arrow.up.right") { showAssistantSettings() }
                    }.buttonStyle(.plain).padding(10).frame(width: 242, alignment: .leading)
                }
        }
    }

    private func composer(compact: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: AtlasMetrics.composerRadius, style: .continuous)
        return VStack(spacing: 15) {
            SpellingDraftEditor(text: $prompt, placeholder: compact && !dictation.isRecording
                                ? (asking ? "Ask or type URL" : "Search or type URL") : placeholder, checkSpelling: checkSpelling,
                                automaticCorrection: checkSpelling && automaticCorrection, fontSize: 16,
                                minLines: 1, maxLines: 5, focused: $composerFocused, onSubmit: submit)
                .accessibilityLabel(placeholder)
                .padding(.horizontal, 9)
            HStack(spacing: compact ? 3 : 10) {
                ChromeButton(icon: "plus", label: "Tools", active: showTools) { showTools.toggle() }
                    .popover(isPresented: $showTools, arrowEdge: .bottom) { tools }
                Divider().frame(height: 20)
                if !store.isPrivate {
                    Button { switchMode() } label: {
                        HStack(spacing: 8) {
                            Image(systemName: asking ? "cursorarrow.rays" : "magnifyingglass")
                                .font(.system(size: 14, weight: .medium))
                            if !compact {
                                Text(asking ? "Agent mode" : store.searchProvider.rawValue)
                                    .font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                if asking { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).padding(.leading, 3) }
                            }
                        }.foregroundStyle(asking ? store.atlasAccent : .secondary)
                            .padding(.horizontal, 7).frame(height: 30).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(asking ? "Switch to web search" : "Switch to agent mode")
                        .accessibilityLabel(asking ? "Agent mode, switch to web search" : "Search, switch to agent mode")
                } else {
                    Text(store.searchProvider.rawValue).lineLimit(1).font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                ChromeButton(icon: dictation.isRecording ? "stop.circle.fill" : "mic",
                             label: dictation.isRecording ? "Stop dictation" : "Dictate", active: dictation.isRecording) {
                    dictation.toggle { prompt = $0 }
                }
                if !input.isEmpty {
                    Button(action: submit) {
                        Image(systemName: "arrow.up").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(AtlasTheme.canvas).frame(width: 31, height: 31).background(Color.primary, in: Circle())
                    }.buttonStyle(.plain).help(asking ? "Send" : "Go").accessibilityLabel(asking ? "Send" : "Go")
                }
            }
        }
        .padding(.horizontal, 11).padding(.top, 16).padding(.bottom, 9)
        .frame(minHeight: 102)
        .background(AtlasTheme.canvas, in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(composerFocused ? 0.18 : 0.125), lineWidth: 0.8).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
    }

    var tools: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !store.isPrivate {
                AtlasMenuRow(icon: asking ? "magnifyingglass" : "cursorarrow.rays",
                             title: asking ? "Search with " + store.searchProvider.rawValue : "Ask " + name) { switchMode() }
                Divider().padding(.vertical, 4).padding(.horizontal, 7)
            }
            DraftWritingTools(text: $prompt, canImprove: !store.isPrivate) { value in
                showTools = false
                agentMode = true
                prompt = WritingAssistance.prompt(for: "rewrite", text: value)
                composerFocused = true
            }
            if !store.isPrivate {
                Divider().padding(.vertical, 4).padding(.horizontal, 7)
                AtlasMenuRow(icon: "gearshape", title: "Dot settings", disclosure: "arrow.up.right") { showAssistantSettings() }
            }
        }.padding(9).frame(width: 322, alignment: .leading)
    }

    private var suggestions: some View {
        VStack(spacing: 0) {
            if asking {
                suggestion(.conversation, "Show me quiet seaside towns for a weekend escape from Sydney")
                suggestion(.trending, "Find interesting open-source projects to explore on GitHub")
                suggestion(.landscape, "Plan a three-day road trip with scenic stops along the coast")
                suggestion(.code, "Make my code look cleaner and easier to read")
            } else {
                suggestion(.conversation, "Weekend getaways near Sydney")
                suggestion(.trending, "Trending repositories on GitHub")
                suggestion(.landscape, "Best coastal walks in NSW")
                suggestion(.code, "SwiftUI keyboard shortcuts")
            }
        }.padding(.horizontal, 10).padding(.top, 1)
    }

    private func suggestion(_ icon: NewTabSuggestion.Icon, _ title: String) -> some View {
        NewTabSuggestion(icon: icon, title: title) {
            prompt = title
            composerFocused = true
        }
    }

    private func switchMode() {
        showTools = false
        agentMode.toggle()
        composerFocused = true
    }

    private func submit() {
        let value = input
        guard !value.isEmpty else { return }
        dictation.stop()
        if let direct = AddressResolver.directURL(value) {
            store.navigateToURL(direct.absoluteString)
        } else if asking {
            guard store.askDot(value) else { return }
        } else {
            store.navigate(value)
        }
        prompt = ""
    }

    private func showAssistantSettings() {
        showDotMenu = false
        showTools = false
        BrowserCommandTarget.shared.presentSettings(.assistant, from: store, using: openWindow)
    }
}

private struct NewTabSuggestion: View {
    enum Icon {
        case conversation, trending, landscape, code
        var shortTitle: String {
            switch self {
            case .conversation: "Weekend escapes"
            case .trending: "Trending on GitHub"
            case .landscape: "Coastal routes"
            case .code: "Coding tips"
            }
        }
    }
    var icon: Icon
    var title: String
    var action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 18) {
                symbol.font(.system(size: 16)).frame(width: 20).accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    Text(title).font(.system(size: 14.5)).fixedSize(horizontal: true, vertical: false)
                    Text(icon.shortTitle).font(.system(size: 13)).lineLimit(1)
                }
                .foregroundStyle(.primary.opacity(hovered ? 0.9 : 0.64))
                .frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.horizontal, 10).frame(height: 46)
                .background(Color.primary.opacity(hovered ? 0.035 : 0), in: RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }.help(title).accessibilityLabel(title)
    }

    @ViewBuilder private var symbol: some View {
        switch icon {
        case .conversation:
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .foregroundStyle(LinearGradient(colors: [.purple.opacity(0.32), .purple], startPoint: .top, endPoint: .bottom))
        case .trending:
            Image(systemName: "flame.fill").foregroundStyle(.orange.gradient)
        case .landscape:
            Image(systemName: "photo.fill").symbolRenderingMode(.palette)
                .foregroundStyle(.orange, .cyan)
        case .code:
            Image(systemName: "terminal.fill").foregroundStyle(.primary.opacity(0.8))
        }
    }
}
