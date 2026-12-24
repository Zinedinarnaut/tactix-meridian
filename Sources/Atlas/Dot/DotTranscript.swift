import SwiftUI

/// Lazy stacks keep rows alive well beyond the viewport. Track actual distance
/// from the bottom instead of using a row's onDisappear as a scroll signal.
struct DotScrollSample: Equatable {
    let height: Int
    let width: Int
    let viewport: Int
    let offset: Int
    var gap: Int { height - viewport - offset }
}

@MainActor final class DotScrollTracker {
    enum Change { case pause, resume, align, none }
    private var previous: DotScrollSample?
    private var alignment: Task<Void, Never>?

    func observe(_ sample: DotScrollSample, following: Bool) -> Change {
        guard sample.viewport > 0 else { return .none }
        defer { previous = sample }
        guard let last = previous else { return following ? .align : .none }
        if sample.gap <= 6 { return following ? .none : .resume }
        let reflow = sample.height != last.height || sample.viewport != last.viewport || sample.width != last.width
        if reflow { return following ? .align : .none }
        if following && sample.gap > 22 && sample.offset < last.offset { return .pause }
        return .none
    }

    /// At most one pending scroll per layout pass, even when a receipt and a
    /// line wrap land together. A deliberate jump cancels this work.
    func align(_ action: @escaping @MainActor () -> Void) {
        guard alignment == nil else { return }
        alignment = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            self.alignment = nil
            action()
        }
    }

    func cancel() {
        alignment?.cancel()
        alignment = nil
    }
}

private extension View {
    @ViewBuilder func transcriptAnchor() -> some View {
        if #available(macOS 15.0, *) {
            self.defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .alignment)
        } else {
            self.defaultScrollAnchor(.bottom)
        }
    }
}

@MainActor struct DotTranscript: View {
    @Environment(\.dotTint) private var dotTint
    let dot: DotStore
    let cloud: DotCloudStore
    let draft: DotDraft
    let notebook: AtlasNotebookStore
    let assistant: AssistantStore
    let width: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var follow = true
    @State private var tracker = DotScrollTracker()
    @State private var highlighted: UUID?

    /// Cloud results belong to the signed-in account. Merge only for display,
    /// never into local chat storage, model history or automatic tool prompts.
    private var history: [AssistantMessage] {
        let results = cloud.outputs.map { output in
            AssistantMessage(id: output.id, role: .tool, content: output.text, createdAt: output.createdAt,
                             contextTitle: output.prompt == output.text ? "Cloud reminder" : output.prompt)
        }
        guard !results.isEmpty else { return dot.archivedMessages }
        return (dot.archivedMessages + results).sorted { $0.createdAt < $1.createdAt }
    }
    var body: some View {
        let messages = history
        let running = dot.isRunning
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    if messages.isEmpty && !running && !draft.actions.active { greeting.transition(.identity) }
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        let previous = index > 0 ? messages[index - 1] : nil
                        VStack(spacing: 12) {
                            DotTimestamp(date: message.createdAt, previous: previous?.createdAt)
                            DotMessageBubble(message: message, dot: dot, draft: draft, notebook: notebook, width: width)
                        }
                        .id(message.id)
                        .transition(.identity)
                        .background {
                            if highlighted == message.id { RoundedRectangle(cornerRadius: 24).fill(dotTint.opacity(0.12)).padding(-5) }
                        }
                    }
                    if running {
                        DotLiveTurn(dot: dot, draft: draft, notebook: notebook, width: width, previous: messages.last?.createdAt)
                            .transition(reduceMotion ? .identity :
                                .asymmetric(insertion: .opacity.combined(with: .offset(y: 9)), removal: .identity))
                    }
                    DotActionCard(dot: dot, draft: draft, cloud: cloud, assistant: assistant)
                    Color.clear.frame(height: 1).id("latest")
                }
                // Only the start of a new turn moves. Sealing a turn into the
                // archive and receiving individual tokens never replay entry.
                .animation(running && !reduceMotion ? .easeOut(duration: 0.19) : nil, value: running)
                .frame(width: max(120, width)).frame(maxWidth: .infinity)
                .padding(.top, draft.browser.isPresented ? 149 : 109)
                // A line wrap or a finished Markdown layout can grow the transcript.
                // Leave the scroll position alone for tokens that fit the same line.
                .onGeometryChange(for: DotScrollSample.self) { geometry in
                    let viewport = geometry.bounds(of: .scrollView(axis: .vertical)) ?? .zero
                    return DotScrollSample(height: Int(geometry.size.height.rounded()),
                                           width: Int(geometry.size.width.rounded()),
                                           viewport: Int(viewport.height.rounded()), offset: Int(viewport.minY.rounded()))
                } action: { sample in
                    switch tracker.observe(sample, following: follow) {
                    case .pause:
                        tracker.cancel()
                        follow = false
                    case .resume: follow = true
                    case .align: align(proxy)
                    case .none: break
                    }
                }
            }
            .scrollIndicators(.never)
            .transcriptAnchor()
            .onDisappear { tracker.cancel() }
            .onChange(of: draft.actions.changeID) {
                if follow { align(proxy) }
            }
            .onChange(of: running) {
                if running && dot.activeJobID == nil {
                    follow = true
                    align(proxy)
                }
            }
            .onChange(of: messages.last?.id, initial: true) {
                if follow { align(proxy) }
            }
            .onChange(of: draft.target) {
                guard let id = draft.target else { return }
                draft.target = nil
                tracker.cancel()
                follow = false
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { proxy.scrollTo(id, anchor: .center) }
                highlighted = id
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
                    if highlighted == id { withAnimation(reduceMotion ? nil : AtlasMotion.quick) { highlighted = nil } }
                }
            }
            .overlay(alignment: .bottom) {
                if !follow && (running || !messages.isEmpty) {
                    DotIcon("arrow.down", "Jump to latest") {
                        tracker.cancel()
                        follow = true
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                            proxy.scrollTo("latest", anchor: .bottom)
                        }
                    }.background(DotStyle.field, in: Circle()).padding(.bottom, 4)
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.92)))
                }
            }
        }
    }

    private func align(_ proxy: ScrollViewProxy) {
        tracker.align {
            if follow { proxy.scrollTo("latest", anchor: .bottom) }
        }
    }

    private var greeting: some View {
        VStack(spacing: 14) {
            DotTimestamp(date: .now, previous: nil)
            VStack(alignment: .leading, spacing: 14) {
                Text("Hi, I’m \(dot.name).").font(.system(size: 17, weight: .semibold))
                Text("I can research a question, keep an eye on a project or remind you about something later. What would you like help with today?")
                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 14)).padding(16)
            .background(DotStyle.bubble, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .frame(maxWidth: min(540, width * 0.91), alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { suggestions }
                VStack(alignment: .leading, spacing: 8) { suggestions }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var suggestions: some View {
        starter("globe", "Search the web") {
            draft.clearTools(); draft.options.tool = .web; draft.focused = true
        }
        starter("clock", "Schedule a task") { draft.startSchedule() }
        starter("cloud", "Watch a repository") { draft.startSchedule(repository: true) }
    }

    private func starter(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: icon).font(.system(size: 12.5, weight: .medium))
                .fixedSize().padding(.horizontal, 13).frame(height: 33)
                .background(.white.opacity(0.062), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.08), lineWidth: 0.65))
        }.buttonStyle(.plain)
    }
}

/// Observe streaming text in this subtree only. The sealed history, cloud
/// merge and scroll reader have no dependency on individual snapshots.
@MainActor private struct DotLiveTurn: View {
    let dot: DotStore
    let draft: DotDraft
    let notebook: AtlasNotebookStore
    let width: CGFloat
    let previous: Date?

    var body: some View {
        let messages = dot.liveMessages
        VStack(spacing: 14) {
            if let first = messages.first {
                DotTimestamp(date: first.createdAt, previous: previous)
            }
            ForEach(messages) { message in
                DotMessageBubble(message: message, dot: dot, draft: draft, notebook: notebook, width: width)
            }
        }
    }
}

private struct DotTimestamp: View {
    let date: Date
    let previous: Date?

    var body: some View {
        if previous.map({ date.timeIntervalSince($0) > 600 || !Calendar.current.isDate($0, inSameDayAs: date) }) ?? true {
            let day = Calendar.current.isDateInToday(date) ? "Today" :
                Calendar.current.isDateInYesterday(date) ? "Yesterday" : date.formatted(.dateTime.day().month(.abbreviated))
            Text(day + " " + date.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 12)).foregroundStyle(DotStyle.muted)
                .padding(.top, previous == nil ? 0 : 14)
        }
    }
}
