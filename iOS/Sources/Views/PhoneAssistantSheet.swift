import SwiftUI
import UIKit

struct PhoneAssistantSheet: View {
    var browser: PhoneBrowserStore
    @Bindable var assistant: AssistantStore
    var initialPrompt: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var includePage = true
    @State private var attachOnce = false
    @State private var research = ResearchOptions()
    @State private var pendingShare: PageShare?
    @State private var showModels = false
    @State private var request: Task<Void, Never>?
    @State private var requestID: UUID?
    // UITextView owns native focus. FocusState without a SwiftUI .focused target
    // resets its Bool during a draft update and dismisses the keyboard per letter.
    @State private var composerFocused = false
    @State private var followsResponse = true
    @State private var userIsScrolling = false
    @State private var appliedInitialPrompt = false
    @AppStorage("ctOS.writing.checkSpelling") private var checkSpelling = true
    @AppStorage("ctOS.writing.automaticCorrection") private var automaticCorrection = true

    private struct PageShare {
        let prompt: String
        let page: PhoneBrowserStore.AssistantPage
    }

    init(browser: PhoneBrowserStore, assistant: AssistantStore, initialPrompt: String?) {
        self.browser = browser; self.assistant = assistant; self.initialPrompt = initialPrompt
        _checkSpelling = AppStorage(wrappedValue: true, "ctOS.writing.checkSpelling", store: browser.defaults)
        _automaticCorrection = AppStorage(wrappedValue: true, "ctOS.writing.automaticCorrection", store: browser.defaults)
    }
    private var sending: Bool { assistant.isSending || requestID != nil }
    private var usesGroq: Bool { assistant.configuration.provider == .groq }
    private var allowsContext: Bool {
        !browser.isPrivate && assistant.configuration.allowsPageContext(for: browser.selectedTab.url)
            && browser.library.canRead(browser.selectedTab.url)
            && (!usesGroq || (assistant.storageAvailable && !browser.selectedTab.isLoading && browser.selectedTab.error == nil))
    }

    var body: some View {
        NavigationStack {
            Group {
                if browser.isPrivate {
                    ContentUnavailableView("You're browsing privately", systemImage: "eye.slash", description: Text("Page assistance is off in this space."))
                } else {
                    transcript.safeAreaInset(edge: .bottom, spacing: 0) { composerArea }
                }
            }
            .background(PhoneTheme.canvas)
            .navigationTitle("Ask Meridian").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    chatOptions
                    if !browser.isPrivate {
                        Button {
                            openWorkspace()
                        } label: { Image(systemName: "square.grid.2x2") }
                            .accessibilityLabel("Open Workspace").accessibilityIdentifier("assistant.workspace").disabled(sending)
                    }
                }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 7) { PhoneAssistantMark(size: 16); Text("Ask Meridian").font(.headline) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { composerFocused = false; dismiss() }.accessibilityIdentifier("assistant.done")
                }
            }
            .task {
                assistant.reloadConfiguration()
                guard !appliedInitialPrompt else { return }
                appliedInitialPrompt = true
                if let initialPrompt, !initialPrompt.isEmpty, !browser.isPrivate {
                    assistant.draft = initialPrompt
                    if !usesGroq { submit(initialPrompt) }
                }
            }
            .onChange(of: browser.assistantPage) { clearAttachment() }
            .onChange(of: assistant.configuration.provider) { clearAttachment(); research = .init() }
            .onChange(of: assistant.groqCredentialID) { clearAttachment(); research = .init() }
            .onChange(of: research.active) { if research.active { clearAttachment() } }
            .onChange(of: allowsContext) { if !allowsContext { clearAttachment() } }
            .onChange(of: scenePhase) { if scenePhase != .active { clearAttachment() } }
            .alert("Send an excerpt to Groq?", isPresented: Binding(
                get: { pendingShare != nil }, set: { if !$0 { pendingShare = nil } }
            ), presenting: pendingShare) { share in
                Button("Send once") {
                    guard usesGroq, allowsContext, share.page == browser.assistantPage else { return }
                    send(share.prompt, provider: .groq, page: share.page)
                }
                Button("Cancel", role: .cancel) {}
            } message: { share in
                Text("Groq will receive text from \(share.page.host) with this message. The excerpt may contain personal information.")
            }
            .sheet(item: $assistant.workspaceRoute) { route in
                if !browser.isPrivate {
                    AtlasWorkspaceSheet(assistant: assistant, route: route, openLink: { url in
                        browser.newTab(url: url.absoluteString)
                    }, returnToChat: {
                        clearAttachment()
                        research = .init()
                        followsResponse = true
                    })
                    .presentationDetents([.large])
                }
            }
            .sheet(isPresented: $showModels) {
                NavigationStack {
                    Form { GroqSetupView(assistant: assistant) }
                        .navigationTitle("Assistant model")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { showModels = false } } }
                }
            }
            .onDisappear { composerFocused = false; cancel() }
        }
    }

    private func openWorkspace(_ message: AssistantMessage? = nil) {
        guard !browser.isPrivate, !sending else { return }
        composerFocused = false
        clearAttachment()
        research = .init()
        assistant.showWorkspace(saving: message)
    }

    private var chatOptions: some View {
        Menu {
            Button("New chat", systemImage: "square.and.pencil") {
                cancel(); research = .init(); assistant.reset(); followsResponse = true; composerFocused = true
            }
            if !assistant.conversations.isEmpty {
                Section("Saved on this iPhone") {
                    ForEach(assistant.conversations.prefix(15)) { conversation in
                        Button(conversation.title) {
                            cancel(); research = .init(); composerFocused = false; followsResponse = true
                            assistant.openConversation(conversation)
                        }
                    }
                }
            }
        } label: { Image(systemName: "clock.arrow.circlepath").frame(width: 32, height: 32) }
            .accessibilityLabel("Chat options").disabled(browser.isPrivate)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if assistant.messages.isEmpty { welcome }
                    ForEach(assistant.messages) { message in
                        PhoneAssistantMessageRow(message: message, status: message.isStreaming ? assistant.progressText : nil,
                            openLink: { browser.newTab(url: $0.absoluteString); dismiss() },
                            save: { openWorkspace(message) }, useAsDraft: {
                            research = .init(); assistant.draft = $0; composerFocused = true
                        }).equatable().id(message.id).transition(.opacity)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }.padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 20)
                    .animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: assistant.messages.map(\.id))
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollPhaseChange { _, phase in userIsScrolling = phase == .interacting || phase == .decelerating }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 90
            } action: { _, nearBottom in
                if userIsScrolling { followsResponse = nearBottom }
            }
            .onChange(of: assistant.messages.last?.content) {
                if followsResponse { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: assistant.messages.count) {
                if assistant.messages.last?.role == .user { followsResponse = true }
                if followsResponse { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: composerFocused) { _, focused in
                if focused && followsResponse { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .overlay(alignment: .bottomTrailing) {
                if !followsResponse && !assistant.messages.isEmpty {
                    Button {
                        followsResponse = true
                        if reduceMotion { proxy.scrollTo("bottom", anchor: .bottom) }
                        else { withAnimation(PhoneMotion.quick) { proxy.scrollTo("bottom", anchor: .bottom) } }
                    } label: {
                        Label("Latest", systemImage: "arrow.down").font(.caption.weight(.semibold))
                            .padding(.horizontal, 13).frame(height: 40).background(.regularMaterial, in: Capsule())
                    }.buttonStyle(PhonePressButtonStyle()).padding(16).accessibilityLabel("Jump to latest response")
                }
            }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 14) {
                PhoneAssistantMark(size: 31).foregroundStyle(Color.accentColor)
                    .frame(width: 64, height: 64).background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 21))
                Text(browser.selectedTab.isHome ? "What’s on your mind?" : "A clearer view of this page.")
                    .font(.system(.largeTitle, design: .rounded).weight(.semibold)).tracking(-0.7)
                Text(usesGroq ? "Groq receives your message and may receive the last exchange in this chat. Meridian asks before sharing text from a page." :
                     (browser.selectedTab.isHome ? "Ask a question, find the words, or explore an idea." : "Find the key points, make sense of a detail, or ask your own question."))
                    .font(.subheadline).foregroundStyle(.secondary).lineSpacing(4)
            }
            VStack(spacing: 9) {
                if !browser.selectedTab.isHome && allowsContext && (usesGroq || includePage) {
                    suggestion("Summarize this page", subtitle: "The key points, without the extra reading", icon: "text.alignleft") { submit("Summarize this page and its key points.", needsPage: true) }
                    suggestion("Explain it simply", subtitle: "Make the main idea easier to understand", icon: "lightbulb") { submit("Explain this page in simple terms.", needsPage: true) }
                } else {
                    suggestion("Find the right words", subtitle: "Rewrite something with a little more clarity", icon: "square.and.pencil") { prepareDraft("Help me rewrite this clearly: ") }
                    suggestion("Explain something", subtitle: "Start with the part you’re curious about", icon: "lightbulb") { prepareDraft("Explain this in simple terms: ") }
                }
                suggestion("Explore an idea", subtitle: "A fresh perspective or a useful next step", icon: "sparkles") { prepareDraft("Help me think through ") }
            }
            if !assistant.providerAvailability.isAvailable {
                notice(assistant.userFacingStatus, icon: "info.circle")
            }
        }.padding(.top, 8).padding(.bottom, 20).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func suggestion(_ title: String, subtitle: String, icon: String, action: @escaping () -> Void) -> some View {
        Button { research = .init(); action() } label: {
            HStack(spacing: 13) {
                Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Color.accentColor).frame(width: 26)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.left").font(.caption.weight(.medium)).foregroundStyle(.tertiary)
            }.padding(15).background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: 17))
                .overlay { RoundedRectangle(cornerRadius: 17).stroke(PhoneTheme.line, lineWidth: 0.5).allowsHitTesting(false) }
        }.buttonStyle(PhonePressButtonStyle()).disabled(!assistant.canSend)
    }

    private var composerArea: some View {
        VStack(spacing: 10) {
            if let error = assistant.error { notice(error, icon: "exclamationmark.circle", dismissible: true) }
            if let note = assistant.contextTrimNote { notice(note, icon: "info.circle") }
            if !assistant.providerAvailability.isAvailable && !assistant.messages.isEmpty { notice(assistant.userFacingStatus, icon: "info.circle") }
            VStack(alignment: .leading, spacing: 11) {
                if usesGroq {
                    AtlasResearchControls(assistant: assistant, options: $research) { submit(assistant.draft) }
                        .disabled(sending)
                }
                if !browser.selectedTab.isHome && !research.active { pageContext }
                HStack(alignment: .bottom, spacing: 12) {
                    PhoneDraftEditor(text: $assistant.draft, placeholder: research.placeholder ?? (assistant.messages.isEmpty ? "Ask anything…" : "Ask a follow-up…"),
                        checkSpelling: checkSpelling, automaticCorrection: automaticCorrection, focused: $composerFocused)
                    Button {
                        if sending { cancel() } else { submit(assistant.draft) }
                    } label: {
                        Image(systemName: sending ? "stop.fill" : "arrow.up").font(.headline)
                            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                            .animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: sending)
                            .frame(width: 44, height: 44).foregroundStyle(PhoneTheme.canvas).background(Color.primary, in: Circle())
                    }.buttonStyle(PhonePressButtonStyle())
                        .disabled(!sending && (!assistant.canSend || research.question(assistant.draft).isEmpty))
                        .accessibilityLabel(sending ? "Stop response" : "Send message").accessibilityIdentifier("assistant.send")
                }
            }.padding(14).background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: 24))
                .overlay { RoundedRectangle(cornerRadius: 24).stroke(composerFocused ? Color.accentColor.opacity(0.35) : PhoneTheme.line, lineWidth: 0.75).allowsHitTesting(false) }
            Button {
                composerFocused = false
                clearAttachment()
                showModels = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: usesGroq ? "cloud" : "iphone")
                    Text(usesGroq ? "GPT-OSS 120B · Groq" : "Apple Intelligence · On this iPhone")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8).frame(minHeight: 28).contentShape(Rectangle())
            }.buttonStyle(PhonePressButtonStyle()).disabled(sending)
                .accessibilityHint("Choose or configure an assistant model").accessibilityIdentifier("assistant.model")
        }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8).background(.regularMaterial)
    }

    private var pageContext: some View {
        let attached = allowsContext && (usesGroq ? attachOnce : includePage)
        let label = usesGroq ? "Attach excerpt once" : "Include this page"
        return HStack(spacing: 10) {
            Image(systemName: attached ? "doc.text" : "eye.slash").font(.subheadline).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(allowsContext ? label : "Page context off").font(.caption.weight(.medium))
                Text(usesGroq ? browser.selectedTab.host : browser.selectedTab.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Toggle(label, isOn: Binding(get: { attached }, set: { value in
                if usesGroq { attachOnce = value } else { includePage = value }
            }))
                .labelsHidden().disabled(!allowsContext || sending).controlSize(.mini).accessibilityIdentifier("assistant.page-context")
        }.padding(.bottom, 3)
    }

    private func notice(_ text: String, icon: String, dismissible: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon).font(.caption).padding(.top, 2)
            Text(text).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            if dismissible {
                Button { assistant.error = nil } label: { Image(systemName: "xmark").frame(width: 28, height: 28) }
                    .buttonStyle(.plain).accessibilityLabel("Dismiss assistant error")
            }
        }.foregroundStyle(.secondary).padding(12).background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func prepareDraft(_ value: String) { assistant.draft = value; composerFocused = true }
    private func submit(_ value: String, needsPage: Bool = false) {
        let prompt = research.question(value)
        guard !prompt.isEmpty, !sending, assistant.canSend, !browser.isPrivate else { return }
        let provider = assistant.configuration.provider
        if provider == .groq && (needsPage || attachOnce) {
            attachOnce = false
            guard allowsContext else { return }
            pendingShare = PageShare(prompt: prompt, page: browser.assistantPage)
            return
        }
        send(prompt, provider: provider, page: provider == .apple && includePage && allowsContext ? browser.assistantPage : nil, options: research)
    }
    private func send(_ prompt: String, provider: AssistantProvider, page: PhoneBrowserStore.AssistantPage?,
                      options: ResearchOptions = .init()) {
        guard !sending, assistant.canSend, !browser.isPrivate, assistant.configuration.provider == provider else { return }
        let id = UUID(); requestID = id; composerFocused = false; followsResponse = true
        research = .init()
        request = Task {
            defer { if requestID == id { requestID = nil; request = nil } }
            await browser.send(prompt: prompt, assistant: assistant, expectedProvider: provider, page: page, research: options)
        }
    }
    private func clearAttachment() { pendingShare = nil; attachOnce = false }
    private func cancel() { clearAttachment(); request?.cancel(); request = nil; requestID = nil; assistant.cancel() }
}

/// Value comparison keeps an unchanged Markdown transcript out of per-keystroke
/// composer updates. Actions use the same injected browser and assistant lifetime.
private struct PhoneAssistantMessageRow: View, Equatable {
    let message: AssistantMessage
    let status: String?
    var openLink: (URL) -> Void
    var save: () -> Void
    var useAsDraft: (String) -> Void
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message.id == rhs.message.id && lhs.message.role.rawValue == rhs.message.role.rawValue
            && lhs.message.content == rhs.message.content && lhs.message.isStreaming == rhs.message.isStreaming
            && lhs.message.contextTitle == rhs.message.contextTitle && lhs.message.research == rhs.message.research && lhs.status == rhs.status
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = message.contextTitle {
                Label(title, systemImage: "doc.text").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if message.role == .user {
                HStack {
                    Spacer(minLength: 32)
                    Text(message.content).font(.body).lineSpacing(3).textSelection(.enabled)
                        .padding(.horizontal, 16).padding(.vertical, 13)
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 21))
                }
            } else if message.role == .tool {
                Label(message.content, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                    .padding(12).background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: 13))
            } else {
                HStack(spacing: 7) { PhoneAssistantMark(size: 14); Text("Meridian").font(.caption.weight(.semibold)) }.foregroundStyle(.secondary)
                if message.content.isEmpty && message.isStreaming {
                    AtlasThinkingStatus(status: status, started: message.createdAt)
                } else if !message.content.isEmpty {
                    PhoneMarkdownView(text: message.content, openLink: openLink)
                        .environment(\.atlasCitations, message.research?.sources.map(\.publicURL) ?? [])
                }
                if !message.isStreaming, let receipt = message.research {
                    AtlasResearchSources(receipt: receipt, openLink: openLink)
                }
                if !message.isStreaming && !message.content.isEmpty {
                    HStack(spacing: 15) {
                        Menu {
                            Button("Copy Markdown") { UIPasteboard.general.string = message.content }
                            Button("Copy plain text") { UIPasteboard.general.string = MarkdownDocument(message.content).plainText }
                        } label: { Label("Copy", systemImage: "doc.on.doc").font(.caption).frame(minHeight: 36) }
                            .accessibilityLabel("Copy response")
                        Button(action: save) { Label("Save", systemImage: "note.text.badge.plus").font(.caption).frame(minHeight: 36) }
                            .buttonStyle(.plain).accessibilityLabel("Save to Notebook")
                        Button { useAsDraft(message.content) } label: { Label("Use as draft", systemImage: "square.and.pencil").font(.caption).frame(minHeight: 36) }
                            .buttonStyle(.plain)
                    }.foregroundStyle(.secondary)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
