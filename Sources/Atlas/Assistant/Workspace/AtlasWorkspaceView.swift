import SwiftUI

/// Create the encrypted library once per presentation. Recomputing the parent
/// browser view as a tab loads must never re-open or replace an active draft.
struct AtlasWorkspaceSheet: View {
    let assistant: AssistantStore
    let route: WorkspaceRoute
    let openLink: (URL) -> Void
    let returnToChat: () -> Void
    var insertInDot: ((String) -> Bool)? = nil
    @State private var model: AssistantWorkspace?

    var body: some View {
        Group {
            if let model {
                AtlasWorkspaceView(model: model, route: route, openLink: openLink, returnToChat: returnToChat, insertInDot: insertInDot)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        #if os(macOS)
        .frame(width: 824, height: 576)
        #endif
        .task { if model == nil { model = assistant.makeWorkspace() } }
        .onDisappear { model?.cancel() }
    }
}

struct AtlasWorkspaceView: View {
    private enum Exit {
        case close, insert(String), chat(UUID)
    }

    let model: AssistantWorkspace
    let route: WorkspaceRoute
    let openLink: (URL) -> Void
    let returnToChat: () -> Void
    let insertInDot: ((String) -> Bool)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var section: WorkspaceSection
    @State private var editing: WorkspaceDocument?
    @State private var pendingExit: Exit?
    @State private var launchDraft: WorkspaceDocument?
    @State private var navigationStatus: String?
    @State private var showModelSetup = false

    init(model: AssistantWorkspace, route: WorkspaceRoute, openLink: @escaping (URL) -> Void,
         returnToChat: @escaping () -> Void, insertInDot: ((String) -> Bool)? = nil) {
        self.model = model
        self.route = route
        self.openLink = openLink
        self.returnToChat = returnToChat
        self.insertInDot = insertInDot
        _section = State(initialValue: route.section)
        _launchDraft = State(initialValue: route.draft)
    }

    var body: some View {
        layout.background(WorkspaceStyle.canvas)
            .interactiveDismissDisabled(model.busy || model.unsavedResults)
            .task {
                if let launchDraft {
                    self.launchDraft = nil
                    editing = launchDraft
                }
            }
            .onChange(of: model.assistant.configuration.provider) { if model.busy { model.cancel() } }
            .onChange(of: model.assistant.groqCredentialID) { if model.busy { model.cancel() } }
            .onChange(of: model.assistant.storageAvailable) { if !model.assistant.storageAvailable { model.cancel() } }
            .onChange(of: model.assistant.isSending) { if model.assistant.isSending { model.cancel() } }
            .overlay(alignment: .bottom) {
                if let message = navigationStatus ?? model.notice {
                    Label(message, systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.medium)).padding(.vertical, 9).padding(.horizontal, 15)
                        .background(.regularMaterial, in: Capsule()).shadow(color: .black.opacity(0.08), radius: 8, y: 3)
                        .padding(.bottom, toastInset).allowsHitTesting(false)
                        .task(id: message) {
                            try? await Task.sleep(for: .seconds(2))
                            guard !Task.isCancelled else { return }
                            navigationStatus = nil
                            model.notice = nil
                        }
                }
            }
            .sheet(item: $editing) { draft in
                WorkspaceEditor(library: model.library, initial: draft, openLink: openLink) {
                    model.notice = $0.kind == .prompt ? "Prompt saved" : WorkspaceAnswers.saved
                }
            }
            .sheet(isPresented: $showModelSetup) { modelSetup }
            .alert("Leave Workspace?", isPresented: Binding(get: { pendingExit != nil }, set: { if !$0 { pendingExit = nil } }),
                   presenting: pendingExit) { action in
                Button("Keep working", role: .cancel) { pendingExit = nil }
                Button("Leave and discard", role: .destructive) { finish(action) }
            } message: { _ in
                Text("This stops active requests and discards unsaved results. You can save completed results to \(WorkspaceAnswers.title) first.")
            }
    }

    private var toastInset: CGFloat {
        #if os(macOS)
        20
        #else
        78
        #endif
    }

    @ViewBuilder private var layout: some View {
        #if os(macOS)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 9) {
                    Image(systemName: "square.grid.2x2.fill").font(.system(size: 15))
                    Text("Workspace").font(.system(size: 15, weight: .semibold))
                }.padding(.horizontal, 11).padding(.top, 14).padding(.bottom, 19)
                ForEach(DeskAction.intelligence.compactMap(\.researchSection)) { destination in sectionButton(destination) }
                Spacer()
                Button { showModelSetup = true } label: {
                    HStack(spacing: 7) {
                        Image(systemName: model.assistant.usesGroq ? "cloud" : "laptopcomputer")
                        Text(model.assistant.providerName).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }.font(.system(size: 11, weight: .medium)).padding(.horizontal, 9).frame(height: 32)
                        .background(WorkspaceStyle.surface, in: RoundedRectangle(cornerRadius: 9))
                }.buttonStyle(.plain).disabled(model.busy).help("Assistant models")
                Label("Local to this profile", systemImage: "lock")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 9).padding(.vertical, 9)
            }.padding(12).frame(width: 180).background(Color.primary.opacity(0.026))
            Rectangle().fill(WorkspaceStyle.edge).frame(width: 1)
            detail
        }
        #else
        VStack(spacing: 0) {
            detail
            Divider()
            HStack(spacing: 0) {
                ForEach(WorkspaceSection.allCases) { destination in sectionButton(destination) }
            }.padding(.horizontal, 6).padding(.top, 5).padding(.bottom, 3)
        }.background(WorkspaceStyle.canvas.ignoresSafeArea())
        #endif
    }

    private func sectionButton(_ destination: WorkspaceSection) -> some View {
        let selected = section == destination
        return Button {
            guard section != destination else { return }
            model.problem = nil
            if destination == .notebook || destination == .prompts { model.library.reload() }
            if destination == .chats { model.assistant.reloadConfiguration() }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { section = destination }
        } label: {
            #if os(macOS)
            HStack(spacing: 10) {
                Image(systemName: destination.icon).font(.system(size: 14)).frame(width: 18)
                Text(destination.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer()
            }.padding(.horizontal, 10).frame(height: 36)
                .background(selected ? Color.primary.opacity(0.075) : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
            #else
            VStack(spacing: 5) {
                Image(systemName: destination.icon).font(.system(size: 19, weight: selected ? .semibold : .regular))
                Text(destination.rawValue).lineLimit(1).font(.caption2.weight(.medium)).minimumScaleFactor(0.75)
            }.frame(maxWidth: .infinity, minHeight: 51).contentShape(Rectangle())
            #endif
        }.buttonStyle(.plain).disabled(model.busy)
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("workspace.section." + destination.rawValue.lowercased())
    }

    @ViewBuilder private var modelSetup: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Assistant models").font(.title2.weight(.semibold))
                Spacer()
                WorkspaceIcon("Close", "xmark") { showModelSetup = false }
            }
            GroqSetupView(assistant: model.assistant)
        }.padding(24).frame(width: 540).background(WorkspaceStyle.canvas)
        #else
        NavigationStack {
            Form { GroqSetupView(assistant: model.assistant) }.navigationTitle("Assistant models")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { showModelSetup = false } }
        }
        #endif
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                #if os(iOS)
                WorkspaceIcon("Assistant models", "slider.horizontal.3") { showModelSetup = true }.disabled(model.busy)
                Spacer(minLength: 0)
                Text(section.rawValue).font(.headline)
                #else
                Text(section.title).font(.system(size: 23, weight: .semibold))
                #endif
                Spacer(minLength: 0)
                WorkspaceIcon("Close Workspace", "xmark") { requestExit(.close) }
                    .keyboardShortcut(.cancelAction)
            }.padding(.horizontal, WorkspaceStyle.gutter)
            #if os(macOS)
                .padding(.top, 20).padding(.bottom, 14)
            #else
                .padding(.vertical, 9)
            #endif
            if let problem = model.problem {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Image(systemName: "exclamationmark.circle")
                    Text(problem).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { model.problem = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Dismiss error")
                }.font(WorkspaceStyle.detail).padding(12).background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, WorkspaceStyle.gutter).padding(.bottom, 12)
            }
            if !model.assistant.storageAvailable {
                WorkspaceEmpty(icon: "lock", title: "Profile locked", detail: "Unlock your profile to use Workspace.")
                Spacer()
            } else {
                if model.busy { progress }
                ScrollView {
                    page.padding(.horizontal, WorkspaceStyle.gutter).padding(.top, 2).padding(.bottom, 32)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.scrollDismissesKeyboard(.interactively).id(section)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var page: some View {
        switch section {
        case .research: WorkspaceResearchView(model: model, openLink: openSource)
        case .compare: WorkspaceCompareView(model: model, openLink: openSource, settings: { showModelSetup = true })
        case .notebook, .prompts:
            WorkspaceLibraryView(library: model.library, prompts: section == .prompts,
                                 edit: { editing = $0 }, insert: { requestExit(.insert($0)) })
        case .chats:
            WorkspaceChatsView(assistant: model.assistant) { requestExit(.chat($0)) }
        }
    }

    private var progress: some View {
        let text: String = switch model.operation {
        case .searching: "Finding sources…"
        case .reading: "Reading selected sources…"
        case .writing: "Writing report…"
        case .comparing: "Comparing answers…"
        case .blending: "Combining on device…"
        case nil: ""
        }
        return HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).font(WorkspaceStyle.detail)
            Spacer()
            Button("Stop") { model.cancel() }.buttonStyle(WorkspaceButton())
        }.padding(.horizontal, WorkspaceStyle.gutter).padding(.bottom, 12)
    }

    private func openSource(_ url: URL) {
        guard let safe = MarkdownInline.safeLink(url) else { return }
        openLink(safe)
        navigationStatus = "Opened in a new tab"
    }

    private func requestExit(_ action: Exit) {
        if model.busy || model.unsavedResults { pendingExit = action }
        else { finish(action) }
    }

    private func finish(_ action: Exit) {
        model.cancel()
        switch action {
        case .close: break
        case .insert(let text):
            if let insertInDot {
                guard insertInDot(text) else {
                    model.problem = "Finish your current Dot draft or resume Dot before inserting a prompt."
                    return
                }
            } else {
                model.assistant.insertWorkspaceDraft(text)
                returnToChat()
            }
        case .chat(let id):
            model.assistant.reloadConfiguration()
            guard model.assistant.storageAvailable, let conversation = model.assistant.conversations.first(where: { $0.id == id }) else {
                model.problem = "This chat is no longer saved."
                return
            }
            model.assistant.openConversation(conversation)
            returnToChat()
        }
        dismiss()
    }
}
