import SwiftUI

struct WorkspaceResearchView: View {
    @Bindable var model: AssistantWorkspace
    let openLink: (URL) -> Void
    private var separateTerms: Bool {
        get { model.research.separateTerms }
        nonmutating set { model.research.separateTerms = newValue }
    }
    @State private var discardReport = false
    @State private var expanded: Set<URL> = []
    private var research: WorkspaceResearch { model.research }
    private var cloud: Bool { model.assistant.usesGroq }

    private let examples: [(String, String, WorkspaceScope)] = [
        ("How do solar panels work?", "Solar cell photovoltaics", .overview),
        ("Compare Swift libraries for parsing Markdown.", "markdown parser language:Swift", .developer),
        ("How does Odysseus handle deep research and model comparisons?", "odysseus-dev/odysseus", .github)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            if let report = research.report {
                reportView(report)
            } else {
                if research.discovery == nil {
                    Text("Choose your sources, then turn the evidence into a cited report.")
                        .font(WorkspaceStyle.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                question
                if research.current, let discovery = research.discovery, !discovery.sources.isEmpty {
                    review(discovery)
                } else if !model.busy && research.discovery == nil {
                    inspiration
                }
            }
        }.alert("Discard this report?", isPresented: $discardReport) {
            Button("Keep report", role: .cancel) { }
            Button("Discard", role: .destructive) { backToSources() }
        } message: { Text("Save it to \(WorkspaceAnswers.title) first if you want to keep a copy.") }
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 15) {
                TextField("What would you like to research?", text: $model.research.question, axis: .vertical)
                    .lineLimit(2...5).font(.title3).textFieldStyle(.plain)
                    .accessibilityIdentifier("workspace.question")
                if separateTerms {
                    TextField("Public search keywords", text: $model.research.keywords)
                        .autocorrectionDisabled().workspaceField()
                        .accessibilityIdentifier("workspace.keywords")
                }
                HStack(spacing: 8) {
                    Menu {
                        ForEach(WorkspaceScope.allCases) { scope in
                            Button {
                                model.research.scope = scope
                            } label: {
                                Label(scope.rawValue, systemImage: scope == research.scope ? "checkmark" : scope.icon)
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: research.scope.icon)
                            Text(research.scope.rawValue).lineLimit(1)
                            Image(systemName: "chevron.down").font(.caption2)
                        }.font(WorkspaceStyle.text.weight(.medium))
                            .frame(minHeight: WorkspaceStyle.height).contentShape(Rectangle())
                    }.menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
                    .accessibilityLabel("Search scope, \(research.scope.rawValue)")
                    Spacer(minLength: 0)
                    Button { expanded = []; model.findSources() } label: {
                        Text("Find sources").lineLimit(1).minimumScaleFactor(0.8)
                    }.buttonStyle(WorkspaceButton(prominent: true))
                        .disabled(separateTerms ? research.keywords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : research.query.isEmpty)
                        .accessibilityIdentifier("workspace.find")
                }
            }.workspaceCard(padding: 17)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "globe")
                VStack(alignment: .leading, spacing: 5) {
                    Text((separateTerms ? "Only the keywords go to " : "The question goes to ") + research.scope.services + ".")
                        .fixedSize(horizontal: false, vertical: true)
                    Button(separateTerms ? "Search with the question instead" : "Use separate search keywords") {
                        separateTerms.toggle()
                        if !separateTerms { model.research.keywords = "" }
                    }.buttonStyle(.plain).foregroundStyle(.primary).underline()
                }
            }.font(WorkspaceStyle.detail).foregroundStyle(.secondary)
        }.disabled(model.busy)
    }

    private var inspiration: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Try a question").font(.headline).padding(.bottom, 8)
            ForEach(examples.indices, id: \.self) { index in
                let example = examples[index]
                Button {
                    model.research.question = example.0
                    model.research.keywords = example.1
                    model.research.scope = example.2
                    separateTerms = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: example.2.icon).frame(width: 20).foregroundStyle(.secondary)
                        Text(example.0).multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.left").font(.caption).foregroundStyle(.secondary)
                    }.font(WorkspaceStyle.text).padding(.vertical, 12).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if index + 1 < examples.count { Divider() }
            }
        }.padding(.top, 9)
    }

    private func review(_ discovery: WorkspaceDiscovery) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider().padding(.bottom, 4)
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Sources").font(.headline)
                    Text(discovery.sources.count > 5
                        ? "\(research.chosen.count) selected · 5 max"
                        : "\(research.chosen.count) of \(discovery.sources.count) selected")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Button("Write report") { model.writeReport() }
                    .buttonStyle(WorkspaceButton(prominent: true))
                    .disabled(research.chosen.isEmpty || !model.assistant.canSend || model.busy)
                    .accessibilityIdentifier("workspace.write")
            }
            Text(cloud
                 ? "Your cloud provider receives your question and excerpts from the sources you select."
                 : "Apple Intelligence writes the report on this device using your question and selected excerpts.")
                .font(WorkspaceStyle.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if research.chosen.contains(where: { $0.tool != .web && !$0.extended }) {
                Text("Dot requests longer excerpts from selected Wikipedia articles and GitHub READMEs when available.")
                    .font(WorkspaceStyle.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let reason = model.assistant.providerAvailability.reason {
                Text(reason).font(WorkspaceStyle.detail).foregroundStyle(.secondary)
            }
            if !discovery.unavailable.isEmpty {
                Label("Unavailable · " + discovery.unavailable.joined(separator: ", "), systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(discovery.sources) { result in sourceRow(result) }
        }
    }

    private func sourceRow(_ result: WorkspaceSource) -> some View {
        let selected = research.selected.contains(result.id)
        let atLimit = !selected && research.selected.count >= 5
        return HStack(alignment: .top, spacing: 10) {
            Button { model.research.toggle(result.id) } label: {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18)).foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .frame(width: 28, height: 35).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(atLimit || model.busy)
                .accessibilityLabel((selected ? "Remove " : "Select ") + result.hit.source.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    if expanded.remove(result.id) == nil { expanded.insert(result.id) }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(result.hit.source.title).font(WorkspaceStyle.text.weight(.semibold)).lineLimit(2)
                            Spacer(minLength: 6)
                            Image(systemName: expanded.contains(result.id) ? "chevron.up" : "chevron.down")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text(result.hit.excerpt).font(WorkspaceStyle.detail).lineSpacing(2)
                            .foregroundStyle(.secondary).lineLimit(expanded.contains(result.id) ? nil : 2)
                    }.multilineTextAlignment(.leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                HStack(spacing: 6) {
                    if let url = result.hit.source.publicURL {
                        Button { openLink(url) } label: {
                            HStack(spacing: 4) {
                                Text(url.host ?? "").lineLimit(1)
                                Image(systemName: "arrow.up.right").imageScale(.small)
                            }
                        }.buttonStyle(.plain).help("Open in a new tab")
                    }
                    Text("· " + result.badge).lineLimit(1).foregroundStyle(.secondary)
                }.font(.caption)
            }
        }.workspaceCard(selected: selected, padding: 12)
    }

    private func reportView(_ report: WorkspaceDocument) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 8) {
                Button { if report.revision == nil { discardReport = true } else { backToSources() } } label: {
                    Label("Sources", systemImage: "chevron.left").font(WorkspaceStyle.detail.weight(.medium))
                }.buttonStyle(.plain)
                Spacer(minLength: 0)
                if !model.busy {
                    WorkspaceDocumentActions(document: report)
                    Button(report.revision == nil ? "Save" : "Saved") { model.saveReport() }
                        .buttonStyle(WorkspaceButton(prominent: true)).disabled(report.revision != nil)
                        .accessibilityLabel("Save report to \(WorkspaceAnswers.title)")
                }
            }.disabled(model.busy)
            Text(report.title).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Text([research.reportProvider?.title ?? "", report.sources.count == 1 ? "1 source" : "\(report.sources.count) sources"].joined(separator: "  ·  "))
                .font(WorkspaceStyle.detail).foregroundStyle(.secondary)
            Divider()
            if !report.body.isEmpty {
                WorkspaceMarkdown(text: report.body, sources: report.sources, openLink: openLink)
            }
            if !model.busy {
                Divider()
                WorkspaceReferences(sources: report.sources, evidence: research.reportSources, openLink: openLink)
                if !research.evidence.isEmpty {
                    DisclosureGroup("Excerpts used for this report") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(WorkspaceAnswers.reportDetails)
                                .foregroundStyle(.secondary)
                            Text(verbatim: research.evidence).textSelection(.enabled).lineSpacing(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(.top, 8)
                    }.font(WorkspaceStyle.detail).workspaceCard()
                }
                Text("Reports use excerpts. Check important claims against the linked sources.")
                    .font(.caption).foregroundStyle(.secondary)
                if report.revision != nil {
                    Button("New research") { model.research = WorkspaceResearch(); separateTerms = false; expanded = [] }
                        .buttonStyle(WorkspaceButton())
                }
            }
        }
    }

    private func backToSources() {
        model.research.report = nil
        model.research.reportSources = []
        model.research.evidence = ""
        model.research.reportProvider = nil
    }
}
