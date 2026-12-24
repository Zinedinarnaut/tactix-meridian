import Charts
import SwiftUI

private extension ProfileActivity.Metric {
    var title: String {
        switch self {
        case .history: "History"
        case .bookmarks: "Bookmarks"
        case .chats: "Chats"
        case .memories: "Memories"
        }
    }
    var heading: String {
        switch self {
        case .history: "History entries"
        case .bookmarks: "Bookmarks added"
        case .chats: "Chats by last update"
        case .memories: "Memories saved"
        }
    }
    var icon: String {
        switch self {
        case .history: "clock"
        case .bookmarks: "bookmark"
        case .chats: "bubble.left.and.bubble.right"
        case .memories: "brain"
        }
    }
    var tint: Color {
        switch self {
        case .history: .blue
        case .bookmarks: .orange
        case .chats: .purple
        case .memories: .teal
        }
    }
}

@MainActor
struct ProfileActivityView: View {
    let library: LibraryStore
    let assistant: AssistantStore
    let unlocked: Bool

    @Environment(\.calendar) private var calendar
    @State private var range: ProfileActivity.Range = .month
    @State private var metric: ProfileActivity.Metric = .history
    @State private var today = Date.now

    private var activity: ProfileActivity {
        let sitesReady = unlocked && library.storageAvailable
        let assistantReady = unlocked && assistant.storageAvailable
        return ProfileActivity(dates: [
            .history: sitesReady ? library.history.map(\.date) : nil,
            .bookmarks: sitesReady ? library.bookmarks.map(\.date) : nil,
            .chats: assistantReady ? assistant.conversations.map(\.updatedAt) : nil,
            .memories: assistantReady ? assistant.memories.map(\.createdAt) : nil
        ], range: range, now: max(today, .now), calendar: calendar)
    }

    var body: some View {
        let snapshot = activity
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("On this Mac").font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("Activity period", selection: $range) {
                    ForEach(ProfileActivity.Range.allCases, id: \.self) { period in
                        Text("\(period.rawValue) days").tag(period)
                    }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize().controlSize(.small)
            }
            HStack(spacing: 8) {
                ForEach(ProfileActivity.Metric.allCases, id: \.self) { item in
                    ProfileMetricButton(metric: item, series: snapshot.series[item], selected: metric == item) {
                        metric = item
                    }
                }
            }
            if let series = snapshot.series[metric] {
                ProfileActivityChart(series: series, metric: metric)
                    .id(metric).id(range)
            } else {
                SettingsNote("Unlock this profile to view its saved activity.", icon: "lock.shield")
            }
            if let error = library.storageError ?? assistant.storageError {
                SettingsNote(error, icon: "lock.shield")
            } else {
                Text("Totals include all entries saved in this profile, including imports and synced data.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
    }
}

private struct ProfileMetricButton: View {
    let metric: ProfileActivity.Metric
    let series: ProfileActivity.Series?
    let selected: Bool
    let select: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Image(systemName: metric.icon).foregroundStyle(metric.tint)
                    Text(metric.title).lineLimit(1).minimumScaleFactor(0.82)
                }
                .font(.system(size: 11.5, weight: .medium))
                Text(series?.total.formatted() ?? "—")
                    .font(.system(size: 23, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
                sparkline
            }
            .padding(.horizontal, 11).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? metric.tint.opacity(0.10) : Color.primary.opacity(hovered ? 0.06 : 0.025),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? metric.tint.opacity(0.75) : AtlasTheme.line,
                                                              lineWidth: selected ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .accessibilityLabel(metric.title)
        .accessibilityValue(series?.total.formatted() ?? "Locked")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("Show \(metric.heading.lowercased()) by day")
    }

    private var sparkline: some View {
        let days = series?.days ?? []
        let peak = max(1, days.map(\.count).max() ?? 0)
        return Canvas { context, size in
            var path = Path()
            for (index, day) in days.enumerated() {
                let x = size.width * CGFloat(index) / CGFloat(max(1, days.count - 1))
                let y = size.height * (1 - CGFloat(day.count) / CGFloat(peak))
                if index == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(metric.tint.opacity(0.82)),
                style: StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round))
        }
        .frame(height: 19).accessibilityHidden(true)
    }
}

private struct ProfileActivityChart: View {
    let series: ProfileActivity.Series
    let metric: ProfileActivity.Metric
    @State private var selectedDay: Double?

    private var selection: ProfileActivity.Day? {
        guard let value = selectedDay, value.isFinite,
              let index = Int(exactly: value.rounded()), series.days.indices.contains(index) else { return nil }
        return series.days[index]
    }
    private var yStep: Int { max(1, ((series.days.map(\.count).max() ?? 0) + 3) / 4) }
    private var xTicks: [Double] {
        let last = max(0, series.days.count - 1)
        return (0...6).map { (Double(last * $0) / 6).rounded() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 8) {
                Text(metric.heading).font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
                if let day = selection {
                    Text(day.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                } else {
                    Text("Last \(series.days.count) days")
                }
                Text((selection?.count ?? series.inRange).formatted())
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary).monospacedDigit()
            }.font(.system(size: 11.5)).foregroundStyle(.secondary)
            if series.inRange == 0 {
                Label("No \(metric.title.lowercased()) in this period", systemImage: "chart.xyaxis.line")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else {
                chart.frame(height: 160)
            }
        }
        .padding(17).frame(maxWidth: .infinity)
        .background(Color.primary.opacity(0.02), in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(AtlasTheme.line) }
    }

    private var chart: some View {
        Chart {
            ForEach(series.days) { day in
                AreaMark(x: .value("Day", Double(day.id)), y: .value("Count", day.count))
                    .foregroundStyle(LinearGradient(colors: [metric.tint.opacity(0.32), metric.tint.opacity(0.015)],
                                                    startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                    .accessibilityHidden(true)
                LineMark(x: .value("Day", Double(day.id)), y: .value("Count", day.count))
                    .foregroundStyle(metric.tint).lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .interpolationMethod(.monotone)
                    .accessibilityLabel(Text(day.date, format: .dateTime.day().month(.wide)))
                    .accessibilityValue(Text(day.count.formatted()))
            }
            if let day = selection {
                RuleMark(x: .value("Day", Double(day.id)))
                    .foregroundStyle(.secondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                PointMark(x: .value("Day", Double(day.id)), y: .value("Count", day.count))
                    .foregroundStyle(metric.tint).symbolSize(55)
            }
        }
        .chartYScale(domain: 0...(yStep * 4))
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, yStep, yStep * 2, yStep * 3, yStep * 4]) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 3]))
                AxisValueLabel()
            }
        }
        .chartXAxis {
            AxisMarks(values: xTicks) { tick in
                if let index = tick.as(Double.self).flatMap({ Int(exactly: $0) }), series.days.indices.contains(index) {
                    AxisValueLabel {
                        if series.days.count == 7 {
                            Text(series.days[index].date, format: .dateTime.weekday(.abbreviated))
                        } else {
                            Text(series.days[index].date, format: .dateTime.day().month(.abbreviated))
                        }
                    }
                }
            }
        }
        .chartXSelection(value: $selectedDay)
        .accessibilityLabel(metric.heading + " by day")
    }
}
