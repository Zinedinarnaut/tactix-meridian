import SwiftUI

struct WorkspaceCompareView: View {
    @Bindable var model: AssistantWorkspace
    let openLink: (URL) -> Void
    var settings: () -> Void
    @State private var side = "A"
    @State private var discard = false
    private var result: WorkspaceComparison { model.comparison }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            if result.answers.isEmpty { setup }
            else {
                HStack(alignment: .top, spacing: 12) {
                    Text(result.question).font(.headline).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button("New") {
                        if !result.saved && result.hasAnswer { discard = true } else { reset() }
                    }.buttonStyle(WorkspaceButton()).disabled(model.busy)
                }
                if result.revealed {
                    if let verdict = result.verdict {
                        Label(verdict, systemImage: "checkmark.circle.fill").font(WorkspaceStyle.text.weight(.medium))
                    }
                    if result.hasAnswer { actions }
                }
                if result.synthesized || model.operation == .blending {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Combined on device", systemImage: "sparkles").font(.headline)
                        WorkspaceMarkdown(text: result.synthesis, openLink: openLink)
                        if model.truncated {
                            Text("Long answers were shortened to fit the on-device model.").font(.caption).foregroundStyle(.secondary)
                        }
                    }.workspaceCard()
                }
                if result.canVote && !result.revealed && !model.busy { vote }
                #if os(macOS)
                HStack(alignment: .top, spacing: 12) {
                    ForEach(result.answers) { answer in answerCard(answer) }
                }
                #else
                Picker("Answer", selection: $side) {
                    ForEach(result.answers) { answer in Text("Answer " + answer.id).tag(answer.id) }
                }.pickerStyle(.segmented)
                if let answer = result.answers.first(where: { $0.id == side }) { answerCard(answer) }
                #endif
            }
        }.alert("Discard this comparison?", isPresented: $discard) {
            Button("Keep answers", role: .cancel) { }
            Button("Discard", role: .destructive) { reset() }
        } message: { Text("Save the comparison to \(WorkspaceAnswers.title) to keep the answers and your vote.") }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("Ask once. Pick the answer you prefer before you see the model names.")
                .font(WorkspaceStyle.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 13) {
                TextField("Ask both models…", text: $model.comparison.question, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(3...7).font(.title3)
                    .accessibilityIdentifier("workspace.compare.question")
                HStack {
                    Label("Blind comparison", systemImage: "eye.slash").font(WorkspaceStyle.detail).foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Button("Compare") { model.compare() }
                        .buttonStyle(WorkspaceButton(prominent: true))
                        .disabled(!model.comparisonReady || model.busy || result.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("workspace.compare.send")
                }
            }.workspaceCard(padding: 17)
            Label("Only this question goes to Apple Intelligence and GPT-OSS 120B in the cloud. Your open page and chats stay out of the comparison.", systemImage: "info.circle")
                .font(WorkspaceStyle.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.comparisonReady {
                if let reason = model.localAvailability.reason {
                    Text(reason).font(WorkspaceStyle.text).fixedSize(horizontal: false, vertical: true)
                }
                if !model.assistant.usesGroq || !model.assistant.groqConfigured {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Connect and select the cloud model in Assistant models to compare answers.").font(WorkspaceStyle.text)
                        Button("Assistant models", action: settings).buttonStyle(WorkspaceButton())
                    }.workspaceCard()
                }
            } else {
                Text("Try a question").font(.headline).padding(.top, 8)
                ForEach(["Explain how a browser sandbox works in two sentences.",
                         "Give me three ways to speed up a SwiftUI list and a test for each.",
                         "Write a one-paragraph introduction to a browser named TACTIX Meridian."], id: \.self) { prompt in
                    Button { model.comparison.question = prompt } label: {
                        HStack(spacing: 12) {
                            Text(prompt).multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            Image(systemName: "arrow.up.left").foregroundStyle(.secondary)
                        }.font(WorkspaceStyle.text).frame(minHeight: 25).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    private func answerCard(_ answer: WorkspaceComparison.Answer) -> some View {
        let chosen = result.vote?.rawValue == answer.id
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Text(answer.id).font(.headline).frame(width: 28, height: 28)
                    .background(WorkspaceStyle.surface, in: Circle())
                Text(result.revealed ? answer.provider.title : "Answer " + answer.id)
                    .font(WorkspaceStyle.text.weight(.semibold)).lineLimit(2)
                Spacer(minLength: 0)
                if chosen { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
            }
            if let error = answer.error {
                Text(result.revealed ? error : "This answer didn’t finish.").font(WorkspaceStyle.text).foregroundStyle(.secondary)
            } else if answer.text.isEmpty {
                Text("Waiting for an answer…").font(WorkspaceStyle.text).foregroundStyle(.secondary)
            } else {
                WorkspaceMarkdown(text: answer.text, openLink: openLink)
            }
        }.frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading).workspaceCard(selected: chosen)
    }

    private var vote: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Which is better?").font(.headline)
                Spacer()
                Button("Reveal models") { model.reveal() }.font(WorkspaceStyle.detail).buttonStyle(.plain)
            }
            HStack(spacing: 6) {
                ForEach([WorkspaceComparison.Vote.a, .tie, .b], id: \.self) { choice in
                    Button { model.reveal(choice) } label: {
                        Text(choice == .tie ? "Tie" : "Prefer " + choice.rawValue)
                            .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                    }.buttonStyle(WorkspaceButton())
                }
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 7) {
            if result.canVote && !result.synthesized {
                Button("Combine") { model.combine() }.buttonStyle(WorkspaceButton()).help("Combine both answers on this device")
            }
            Spacer(minLength: 0)
            WorkspaceDocumentActions(document: result.document)
            Button(result.saved ? "Saved" : "Save") { model.saveComparison() }
                .buttonStyle(WorkspaceButton(prominent: true)).disabled(result.saved)
                .accessibilityLabel("Save comparison to \(WorkspaceAnswers.title)")
        }.disabled(model.busy)
    }

    private func reset() {
        model.comparison = WorkspaceComparison()
        model.problem = nil
        side = "A"
    }
}
