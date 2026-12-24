import SwiftUI

@MainActor struct DotActivity: View {
    let dot: DotStore
    let draft: DotDraft
    let cloud: DotCloudStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dotTint) private var dotTint
    @State private var filtering = false
    @State private var filter: Filter = .all
    @State private var selection: DotActivityItem.ID?
    @State private var deleting = false
    @State private var query = ""
    @FocusState private var searching: Bool

    private enum Filter: String, CaseIterable {
        case all = "All activity", mac = "This Mac", pi = "Dot Cloud", history = "Search messages"
        var icon: String {
            switch self {
            case .all: "clock.arrow.circlepath"
            case .mac: "laptopcomputer"
            case .pi: "cloud"
            case .history: "magnifyingglass"
            }
        }
    }

    var body: some View {
        let entries = DotActivityItem.items(mac: filter == .pi ? [] : dot.jobs,
                                            pi: filter == .mac ? [] : cloud.jobs,
                                            outputs: filter == .mac ? [] : cloud.outputs)
        let detail = entries.first { $0.id == selection }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                if detail != nil {
                    DotIcon("chevron.left", "Back to activity") { selection = nil; deleting = false }
                }
                Text("Activity").font(.system(size: 23, weight: .semibold))
                Spacer()
                if detail == nil {
                    DotIcon("line.3.horizontal.decrease", "Filter activity", active: filtering) {
                        filtering.toggle()
                    }.foregroundStyle(filter == .all ? DotStyle.muted : dotTint)
                }
            }.padding(.horizontal, 20).padding(.top, 19)
            if filtering { filters }
            else if let detail { details(detail) }
            else if filter == .history { history }
            else if entries.isEmpty { empty }
            else { feed(DotActivityItem.days(entries)) }
        }
        .padding(.bottom, 18).frame(width: 330, alignment: .leading)
        .background(DotStyle.card).foregroundStyle(.white).tint(dotTint)
        .environment(\.colorScheme, .dark)
        .onChange(of: cloud.identity) { selection = nil; deleting = false; query = "" }
    }

    private var filters: some View {
        VStack(spacing: 1) {
            ForEach(Filter.allCases, id: \.self) { choice in
                AtlasMenuRow(icon: choice.icon, title: choice.rawValue, checked: choice == filter) {
                    filter = choice
                    filtering = false
                    query = ""
                }
            }
            Divider().padding(.vertical, 6)
            AtlasMenuRow(icon: "plus", title: "Schedule in chat") { schedule() }
            if dot.paused || !dot.jobs.isEmpty {
                AtlasMenuRow(icon: dot.paused ? "play" : "pause", title: dot.paused ? "Resume Mac tasks" : "Pause Mac tasks") {
                    dot.setPaused(!dot.paused)
                    filtering = false
                }
            }
        }.padding(.top, 12).padding(.horizontal, 10)
    }

    private func schedule() {
        dismiss()
        draft.startSchedule(pi: filter == .pi)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(filter == .all ? "No activity yet" : filter == .pi ? "No cloud tasks" : "No Mac tasks")
                .font(.system(size: 14, weight: .medium))
            Text("Ask \(dot.name) to schedule a reminder or track a topic. Your updates will appear here.")
                .font(.system(size: 13)).lineSpacing(3).foregroundStyle(DotStyle.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Ask in chat") { schedule() }
                Button("Search messages") { filter = .history }
            }.buttonStyle(SettingsActionButtonStyle())
        }.padding(.horizontal, 20).padding(.top, 24)
    }

    private func feed(_ days: [DotActivityItem.Day]) -> some View {
        let height = days.reduce(0) { $0 + 54 + 76 * $1.items.count }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(days) { day in
                    Text(day.label).font(.system(size: 14, weight: .medium)).foregroundStyle(DotStyle.muted)
                        .padding(.leading, 11).frame(height: 54, alignment: .bottom)
                    ForEach(day.items) { item in
                        Button { deleting = false; selection = item.id } label: {
                            HStack(spacing: 12) {
                                Text(item.badge).font(.system(size: 20)).frame(width: 44, height: 44)
                                    .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 7) {
                                        Text(verbatim: item.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                                        if item.isTask {
                                            Image(systemName: "clock").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
                                        }
                                    }
                                    Text(verbatim: preview(item)).font(.system(size: 13)).lineSpacing(4)
                                        .foregroundStyle(DotStyle.muted).lineLimit(2)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.padding(.horizontal, 11).frame(height: 76)
                        }.buttonStyle(ActivityRowStyle())
                    }
                }
            }.padding(.horizontal, 9)
        }.frame(height: CGFloat(min(height, 378))).scrollBounceBehavior(.basedOnSize)
    }

    private func preview(_ item: DotActivityItem) -> String {
        switch item {
        case .mac(let job):
            if dot.activeJobID == job.id { return dot.progress ?? "Running…" }
            return summary(completed: job.cadence == .once && job.lastRun != nil,
                           paused: job.paused || dot.paused, last: job.lastRun, next: job.nextRun,
                           cadence: job.cadence, issue: job.lastError,
                           snippet: job.reminder ? nil : dot.lastResult(for: job.id)?.content)
        case .pi(let job, let output):
            if cloud.awaitingResult(job.id) { return "Waiting for Dot Cloud…" }
            return summary(completed: job.completed, paused: job.paused, last: job.lastRun ?? output?.createdAt,
                           next: job.nextRun, cadence: job.cadence, issue: job.lastError,
                           snippet: output?.text == job.prompt ? nil : output?.text)
        case .result(let output): return output.text
        }
    }

    private func summary(completed: Bool, paused: Bool, last: Date?, next: Date,
                         cadence: DotCadence, issue: String?, snippet: String?) -> String {
        if let issue { return "Needs attention · " + issue }
        let state = completed ? "Finished" : paused ? "Paused" : last == nil ? cadence.title : "Tracking"
        let when = (last ?? next).formatted(.dateTime.day().month(.wide).hour().minute())
        let title = state + " · " + (last == nil ? "Scheduled for " : completed ? "Checked " : "Last checked ") + when
        return title + (snippet.map { ". " + $0 } ?? "")
    }

    private func details(_ item: DotActivityItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: item.title).font(.system(size: 15, weight: .medium)).textSelection(.enabled)
                Text(verbatim: preview(item)).foregroundStyle(DotStyle.muted).textSelection(.enabled)
                switch item {
                case .mac(let job): localDetails(job)
                case .pi(let job, let output): remoteDetails(job, output)
                case .result(let output): showMessage(output.id)
                }
            }.font(.system(size: 13)).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
        }.frame(height: 255).padding(.top, 18)
    }

    @ViewBuilder private func localDetails(_ job: DotJob) -> some View {
        let completed = job.cadence == .once && job.lastRun != nil
        let active = dot.activeJobID == job.id
        timing("This Mac", cadence: job.cadence, next: job.nextRun, completed: completed, paused: job.paused || dot.paused)
        if !job.reminder {
            let tool = job.options.tool
            let search = tool.searches ? " · \(tool.service) · \(job.options.keywords)" : ""
            let suffix = job.options.swarm ? " · Swarm" : ""
            Text(verbatim: job.provider.title + search + suffix).foregroundStyle(DotStyle.muted)
        }
        if let output = dot.lastResult(for: job.id) { showMessage(output.id) }
        if dot.paused {
            Button("Resume Mac tasks") { dot.setPaused(false) }.buttonStyle(SettingsActionButtonStyle())
        }
        if let error = dot.error { Text(error).foregroundStyle(dotTint) }
        controls(completed: completed, paused: job.paused, running: active,
                 unavailable: !active && (dot.isRunning || dot.paused),
                 run: { if active { dot.cancel() } else { dot.runNow(job.id) } },
                 pause: { dot.toggleJob(job.id) }, remove: { dot.deleteJob(job.id); selection = nil })
    }

    @ViewBuilder private func remoteDetails(_ job: DotCloudJob, _ output: DotCloudOutput?) -> some View {
        timing("Dot Cloud", cadence: job.cadence, next: job.nextRun, completed: job.completed, paused: job.paused)
        if job.kind != .reminder { Text(job.kind.title + " · " + job.keywords).foregroundStyle(DotStyle.muted) }
        if let output { showMessage(output.id) }
        if let issue = cloud.message { Text(issue).foregroundStyle(dotTint) }
        controls(completed: job.completed, paused: job.paused, running: false,
                 unavailable: cloud.awaitingResult(job.id),
                 run: { cloud.submit(.run(job.id, requestID: UUID())) },
                 pause: { cloud.submit(.pause(job.id, !job.paused)) },
                 remove: { cloud.submit(.remove(job.id), success: { selection = nil }) })
            .disabled(cloud.busy)
    }

    private func timing(_ device: String, cadence: DotCadence, next: Date, completed: Bool, paused: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(device + " · " + cadence.title)
            if !completed && !paused { Text("Next run " + next.formatted(date: .abbreviated, time: .shortened)) }
        }.foregroundStyle(DotStyle.muted)
    }

    private func controls(completed: Bool, paused: Bool, running: Bool, unavailable: Bool,
                          run: @escaping () -> Void, pause: @escaping () -> Void, remove: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if deleting {
                Text("Delete this task and stop its schedule?")
                HStack {
                    Button("Cancel") { deleting = false }
                    Button("Delete task", action: remove).buttonStyle(SettingsActionButtonStyle(destructive: true))
                }
            } else {
                HStack {
                    Button(running ? "Stop" : "Run now", action: run).disabled(unavailable)
                    if !completed { Button(paused ? "Resume" : "Pause", action: pause) }
                    Button("Delete") { deleting = true }.buttonStyle(SettingsActionButtonStyle(destructive: true))
                }
            }
        }.buttonStyle(SettingsActionButtonStyle())
    }

    private func showMessage(_ id: UUID) -> some View {
        Button("View in conversation") { draft.target = id; dismiss() }.buttonStyle(SettingsActionButtonStyle())
    }

    private var history: some View {
        let results = DotActivityItem.search(dot.archivedMessages, outputs: cloud.outputs, query: query)
        return VStack(spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(DotStyle.muted)
                TextField("Search messages", text: $query).textFieldStyle(.plain).focused($searching)
                if !query.isEmpty { DotIcon("xmark.circle.fill", "Clear search") { query = "" } }
            }
            .padding(.horizontal, 12).frame(height: 36).background(DotStyle.field, in: Capsule())
            .padding(.horizontal, 10).onAppear { searching = true }
            if results.isEmpty {
                Text(query.isEmpty ? "No messages yet" : "No matches").foregroundStyle(DotStyle.muted).padding(.vertical, 22)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(results) { message in
                            Button { draft.target = message.id; dismiss() } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(message.role == .user ? "You" : message.role == .tool ? "Dot Cloud" : dot.name)
                                            .fontWeight(.medium).lineLimit(1)
                                        Spacer()
                                        Text(message.createdAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.system(size: 11)).foregroundStyle(DotStyle.muted)
                                    }
                                    Text(verbatim: String(message.content.prefix(220))).lineLimit(2).foregroundStyle(DotStyle.muted)
                                }.padding(.horizontal, 10).frame(height: 70)
                            }.buttonStyle(ActivityRowStyle())
                        }
                    }
                }.frame(height: CGFloat(min(4, results.count) * 70))
            }
        }.padding(.top, 14).padding(.horizontal, 10).font(.system(size: 13))
    }
}

private struct ActivityRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(label: configuration.label, pressed: configuration.isPressed)
    }

    private struct Row: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        @State private var hovering = false
        var body: some View {
            label.multilineTextAlignment(.leading).contentShape(Rectangle())
                .background(.white.opacity(pressed ? 0.12 : hovering ? 0.065 : 0), in: RoundedRectangle(cornerRadius: 11))
                .onHover { hovering = $0 }
        }
    }
}

/// Deterministic hints for relative offsets and common wall-clock expressions.
struct DotScheduleSuggestion {
    let reminder: Bool
    let cadence: DotCadence
    let date: Date

    init(_ text: String, now: Date = .now, calendar: Calendar = .current) {
        let input = text.lowercased()
        reminder = input.contains("remind me") || input.hasPrefix("reminder")
        if input.firstMatch(of: #/\b(daily|every (day|morning|evening))\b/#) != nil {
            cadence = .daily
        } else if input.firstMatch(of: #/\b(weekly|every week)\b/#) != nil {
            cadence = .weekly
        } else if input.firstMatch(of: #/\b(hourly|every hour)\b/#) != nil {
            cadence = .hourly
        } else {
            cadence = .once
        }
        if let match = input.firstMatch(of: #/\bin (\d{1,3}) (minute|hour|day)s?\b/#),
           let n = Int(match.1), n > 0,
           let time = calendar.date(byAdding: match.2 == "day" ? .day : match.2 == "hour" ? .hour : .minute,
                                    value: n, to: now) {
            date = time
            return
        }
        let tomorrow = input.contains("tomorrow")
        var hour = input.contains("evening") ? 18 : 8, minute = 0
        if let match = input.firstMatch(of: #/\bat (\d{1,2})(?::(\d{2}))?\s*(am|pm)?\b/#),
           let h = Int(match.1), h < 24, (match.3 == nil || (1...12).contains(h)),
           let m = Int(match.2 ?? "0"), m < 60 {
            hour = match.3 == nil ? h : h % 12 + (match.3 == "pm" ? 12 : 0)
            minute = m
        } else if (cadence == .once && !tomorrow) || cadence == .hourly {
            date = now.addingTimeInterval(3600)
            return
        }
        let target = tomorrow ? calendar.dateInterval(of: .day, for: now)?.end.addingTimeInterval(-1) ?? now : now
        date = calendar.nextDate(after: target, matching: DateComponents(hour: hour, minute: minute, second: 0),
                                 matchingPolicy: .nextTimePreservingSmallerComponents) ?? now.addingTimeInterval(3600)
    }
}
