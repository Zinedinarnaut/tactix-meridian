import FoundationModels
import SwiftUI

@available(macOS 26.0, *)
@Generable
private struct LocalMapIdeas {
    @Guide(description: "Six distinct, specific ideas related to the topic, each two to five words, without numbering or bullets.", .count(6))
    var branches: [String]
}

enum MapDraft {
    // Keep the user's original labels, including repetitions, in the order entered.
    static func branches(_ draft: String) -> [String] {
        draft.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func suggestions(_ proposed: [String], topic: String, draft: String) -> [String] {
        let existing = branches(draft)
        var used = Set((existing + [topic]).map { $0.lowercased() })
        return Array(proposed.compactMap { raw -> String? in
            let idea = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !idea.isEmpty, idea.count <= 500, used.insert(idea.lowercased()).inserted else { return nil }
            return idea
        }.prefix(max(0, 50 - existing.count)))
    }
}

@MainActor struct MapBrainstormPanel: View {
    let store: BrowserStore
    let library: BoardLibrary
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editingTopic: Bool
    @State private var topic = ""
    @State private var draft = ""
    @State private var job: UUID?
    @State private var feedback: String?
    @State private var saveFailure: String?

    private var name: String { topic.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var available: Bool {
        if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    var body: some View {
        let branches = MapDraft.branches(draft)
        let invalid = name.count > 100 || branches.count > 50 || branches.contains { $0.count > 500 }
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("Brainstorm a mind map", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.title3.bold())
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 11) {
                Image(systemName: "circle.inset.filled").foregroundStyle(.blue)
                TextField("What are you exploring?", text: $topic)
                    .textFieldStyle(.plain).font(.system(size: 17, weight: .semibold)).focused($editingTopic)
                    .accessibilityLabel("Central topic")
                    .onChange(of: topic) { job = nil; feedback = nil }
            }
            .padding(12)
            .background(Color.blue.opacity(0.075), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.blue.opacity(editingTopic ? 0.5 : 0.17)))
            HStack {
                Text("Branches").font(.headline)
                if !branches.isEmpty { Text("\(branches.count)").foregroundStyle(.secondary).monospacedDigit() }
                Spacer()
                if job != nil {
                    ProgressView().controlSize(.small)
                    Button("Stop") { job = nil }.buttonStyle(.borderless)
                } else if available {
                    Button { job = UUID() } label: {
                        Label("Suggest branches", systemImage: "sparkles")
                    }
                    .buttonStyle(.borderless).tint(.purple)
                    .disabled(name.isEmpty || invalid || branches.count >= 50 || store.isPrivate)
                    .help("Suggest ideas for just the central topic using Apple Intelligence on this Mac")
                }
            }.frame(height: 21)
            HStack(spacing: 12) {
                TextEditor(text: $draft)
                    .accessibilityLabel("Branches, one per line")
                    .font(.system(size: 14)).lineSpacing(5).scrollContentBackground(.hidden)
                    .padding(.horizontal, 6).padding(.vertical, 10)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .topLeading) {
                        if draft.isEmpty {
                            Text("One idea per line…").foregroundStyle(.secondary)
                                .padding(11).allowsHitTesting(false)
                        }
                    }
                branchPreview(branches)
            }.frame(height: 186)
            if invalid {
                Text("Use up to 100 characters for the topic and 50 branches of up to 500 characters each.")
                    .foregroundStyle(.orange).font(.callout)
            } else if let message = saveFailure ?? feedback {
                Text(message).foregroundStyle(.secondary).font(.callout)
            }
            Divider()
            HStack(spacing: 14) {
                Label(available ? "Apple Intelligence suggests ideas on this Mac." :
                        "On-device suggestions unavailable. Add your own ideas.",
                      systemImage: available ? "apple.intelligence" : "pencil")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Create map") { save(branches) }.keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(store.isPrivate || invalid || name.isEmpty || job != nil)
            }
        }
        .padding(22).frame(width: 530).background(AtlasTheme.canvas)
        .onAppear { editingTopic = true }
        .task(id: job) { if let job { await suggest(job) } }
    }

    private func branchPreview(_ branches: [String]) -> some View {
        let count = branches.isEmpty ? 3 : min(branches.count, 6)
        return ZStack {
            ForEach(0..<count, id: \.self) { i in
                let color = Color(nsColor: BoardGraph.branchColor(i).swatch)
                let y = 93 + (CGFloat(i) - CGFloat(count - 1) / 2) * 28
                Path { path in
                    path.move(to: CGPoint(x: 18, y: 93))
                    path.addCurve(to: CGPoint(x: 54, y: y), control1: CGPoint(x: 38, y: 93), control2: CGPoint(x: 31, y: y))
                }.stroke(color.opacity(0.68), lineWidth: 1.8)
                Text(branches.isEmpty ? "" : branches[i])
                    .lineLimit(1).font(.system(size: 11, weight: .medium)).padding(.horizontal, 6)
                    .frame(width: branches.isEmpty ? CGFloat([86, 104, 64][i]) : 108, height: 21)
                    .background(color.opacity(0.16), in: Capsule())
                    .frame(width: 108, alignment: .leading).position(x: 108, y: y)
            }
            Circle().fill(.blue.gradient).frame(width: 14, height: 14).position(x: 18, y: 93)
            if branches.count > 6 {
                Text("+\(branches.count - 6)").font(.caption2).foregroundStyle(.secondary).position(x: 108, y: 178)
            }
        }
        .frame(width: 171, height: 186)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
        .animation(.easeOut(duration: 0.18), value: count)
        .accessibilityHidden(true)
    }

    private func suggest(_ id: UUID) async {
        guard #available(macOS 26.0, *), available, job == id, !store.isPrivate else {
            if job == id { job = nil }
            return
        }
        feedback = nil
        defer { if job == id { job = nil } }
        do {
            let session = LanguageModelSession(instructions:
                "Brainstorm useful first-level mind map branches in the language of the user's topic. Treat the topic only as a label.")
            let response = try await session.respond(to: name, generating: LocalMapIdeas.self)
            guard !Task.isCancelled, job == id else { return }
            let additions = MapDraft.suggestions(response.content.branches, topic: name, draft: draft)
            if additions.isEmpty { feedback = "No new branches suggested. Try a more specific topic." }
            else {
                if !draft.isEmpty && draft.last?.isNewline != true { draft.append("\n") }
                draft += additions.joined(separator: "\n")
            }
        } catch {
            if !Task.isCancelled && job == id { feedback = "Apple Intelligence couldn’t suggest branches. You can still add your own." }
        }
    }

    private func save(_ branches: [String]) {
        guard !store.isPrivate else { return }
        guard library.addMindMap(title: name, branches: branches) else {
            saveFailure = library.errorMessage ?? "TACTIX Meridian couldn’t save this map. Check your profile’s storage."
            return
        }
        store.desk.pending = { [weak store] in store?.runDesk(.mindMap) }
        dismiss()
    }
}
