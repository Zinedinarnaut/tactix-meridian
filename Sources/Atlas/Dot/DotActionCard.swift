import SwiftUI

@MainActor struct DotActionCard: View {
    @Environment(\.dotTint) private var dotTint
    let dot: DotStore
    let draft: DotDraft
    let cloud: DotCloudStore
    let assistant: AssistantStore
    @State private var confirmSummary = false
    private var actions: DotActions { draft.actions }

    var body: some View {
        if actions.active, actions.agentOwner == nil || actions.agentOwner == cloud.agentOwner {
            VStack(alignment: .leading, spacing: 11) {
                if let status = actions.status {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(verbatim: status)
                        Spacer()
                        if actions.canCancel { Button("Stop") { actions.stop() } }
                    }
                } else {
                    if let output = actions.output {
                        if actions.agentOwner != nil {
                            Label("Agent result", systemImage: "terminal")
                                .font(.system(size: 14, weight: .semibold)).foregroundStyle(dotTint)
                        }
                        ScrollView {
                            Text(verbatim: output).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 185)
                        if !actions.awaitingSchedule {
                            HStack {
                                Button("Dismiss") { actions.reset() }
                                Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(output, forType: .string) }
                                if let result = actions.toolResult, !AtlasSearchQuery.looksSensitive(result) {
                                    Button("Summarize") { confirmSummary = true }
                                        .sheet(isPresented: $confirmSummary) {
                                            AtlasConfirmation(title: "Share tool output with \(assistant.providerName)?",
                                                detail: "Only the first \(assistant.usesGroq ? 4200 : 1400) bytes of the result are included. Check the content before sharing.",
                                                actionTitle: "Summarize once") { actions.summarize(assistant: assistant) }
                                        }
                                }
                            }
                        }
                    }
                    if let prompt = actions.agentPrompt { agent(prompt) }
                    else if let review = actions.searchReview { search(review) }
                    else if let proposal = actions.proposal { schedule(proposal) }
                    else if actions.question != nil { Button("Cancel scheduling") { actions.cancel(dot: dot) } }
                    else if let review = actions.review { reviewTool(review) }
                }
            }.buttonStyle(SettingsActionButtonStyle()).padding(15).frame(maxWidth: 560, alignment: .leading)
                .background(DotStyle.bubble, in: RoundedRectangle(cornerRadius: 19))
                .overlay(RoundedRectangle(cornerRadius: 19).stroke(dotTint.opacity(0.19), lineWidth: 0.7))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func agent(_ prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("Run an agent task?", systemImage: "terminal")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(dotTint)
            ScrollView {
                Text(verbatim: prompt).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 140)
            .padding(10).background(DotStyle.field, in: RoundedRectangle(cornerRadius: 10))
            Text("Dot sends only this task to Dot Cloud. Its AI provider can process the task and command output. Model usage may count toward your quota.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Commands run in a temporary workspace without access to the network, your Mac files or browser profiles. Dot discards the workspace when the task ends.")
                .foregroundStyle(DotStyle.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") {
                    actions.reset()
                    draft.notice = nil
                    draft.focused = true
                }
                .buttonStyle(SettingsActionButtonStyle(prominent: false))
                Spacer()
                Button("Run once") { draft.notice = nil; actions.runAgent(dot: dot, cloud: cloud) }
                    .buttonStyle(SettingsActionButtonStyle(prominent: true))
                    .disabled(dot.paused || dot.isRunning || !dot.storageAvailable)
            }
        }.font(.system(size: 13))
    }

    private func search(_ review: DotActions.SearchReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("What should I search for?", systemImage: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
            TextField("Enter public keywords", text: Binding(
                get: { actions.searchReview?.terms ?? "" },
                set: { actions.searchReview?.terms = $0 }
            ), axis: .vertical)
            .lineLimit(1...4).textFieldStyle(.plain).padding(10)
            .background(DotStyle.field, in: RoundedRectangle(cornerRadius: 10))
            let invalid = !review.terms.isEmpty && review.url == nil
            Text(invalid ? "Use one short line without passwords, private addresses or links." :
                 "Only these words will go to \(review.provider.rawValue) in the cloud browser.")
                .font(.callout).foregroundStyle(invalid ? dotTint : DotStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { actions.reset(); draft.notice = nil; draft.focused = true }
                Spacer()
                Button("Search") { actions.confirmSearch(dot: dot, cloud: cloud, draft: draft) }
                    .buttonStyle(SettingsActionButtonStyle(prominent: true))
                    .disabled(review.url == nil || dot.paused || dot.isRunning || !dot.storageAvailable)
            }
        }
    }

    private func schedule(_ plan: DotPlanner.Proposal) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(plan.reminder ? "Reminder" : "Scheduled task", systemImage: plan.reminder ? "bell" : "calendar")
                .foregroundStyle(dotTint).fontWeight(.medium)
            Text(verbatim: plan.title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: plan.when).foregroundStyle(DotStyle.muted)
            if plan.options.tool.searches {
                Text(verbatim: "\(plan.options.tool.service) will receive “\(plan.options.keywords)”.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if plan.supportsPi && cloud.isConnected {
                AtlasSegments(items: ["This Mac", "Dot Cloud"], selected: Binding(
                    get: { plan.pi ? "Dot Cloud" : "This Mac" },
                    set: { actions.proposal?.pi = $0 == "Dot Cloud" }
                )).accessibilityElement(children: .contain).accessibilityLabel("Run on").frame(maxWidth: 280)
            }
            if plan.pi && !plan.reminder && cloud.canSummarize {
                Toggle("Summarize public results in Dot Cloud", isOn: Binding(get: { plan.summary }, set: { actions.proposal?.summary = $0 }))
                    .toggleStyle(AtlasSwitchStyle())
            }
            Text(plan.pi ? "Saves this task in Dot Cloud. Results appear in chat when connected." :
                 (plan.reminder ? "Runs while TACTIX Meridian is open and unlocked." : "Runs with your current model while TACTIX Meridian is open and unlocked."))
                .foregroundStyle(DotStyle.muted).font(.caption).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { actions.cancel(dot: dot) }
                Spacer()
                Button("Schedule") { actions.confirm(dot: dot, cloud: cloud) }
                    .buttonStyle(SettingsActionButtonStyle(prominent: true)).disabled(dot.paused || dot.isRunning || plan.pi && (cloud.busy || !cloud.isConnected))
            }
        }
    }

    private func reviewTool(_ review: DotActions.Review) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Review MCP tool", systemImage: "network").foregroundStyle(dotTint)
            Text(verbatim: review.selection.tool.name).font(.headline)
            Text(verbatim: review.endpoint.absoluteString).textSelection(.enabled).foregroundStyle(DotStyle.muted)
            ScrollView {
                Text(verbatim: review.arguments).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 175)
            Text("This server will receive these arguments and may change data. The result stays here until dismissed.")
                .font(.callout).foregroundStyle(DotStyle.muted)
            HStack {
                Button("Cancel") { actions.reset() }
                Spacer()
                Button("Edit") {
                    draft.clearTools()
                    draft.mcp = review.selection
                    draft.text = review.arguments
                    actions.reset()
                    draft.focused = true
                }
                Button("Run once") { actions.runTool(dot: dot) }.buttonStyle(SettingsActionButtonStyle(prominent: true))
                    .disabled(dot.paused || dot.isRunning)
            }
        }
    }
}
