#if os(macOS)
import SwiftUI

@MainActor
struct GroqUsageMeter: View {
    let assistant: AssistantStore
    var compact = false
    @State private var showDetails = false

    var body: some View {
        if assistant.groqConfigured, let store = assistant.groqUsage {
            let countdownVisible = compact || showDetails || (store.snapshot.retryAt ?? .distantPast) > .now
            TimelineView(.periodic(from: .now, by: countdownVisible ? 1 : 60)) { timeline in
                report(store.snapshot, now: timeline.date)
            }
            .accessibilityIdentifier("assistant.groq.usage")
        }
    }

    private func report(_ snapshot: GroqUsageSnapshot, now: Date) -> some View {
        let estimate = snapshot.dailyEstimate(at: now)
        let cap = GroqUsageSnapshot.freeDailyTokens
        return VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            HStack(spacing: 8) {
                Label("Cloud usage", systemImage: "gauge.with.dots.needle.50percent")
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
                Spacer(minLength: 0)
                if !compact {
                    Button(showDetails ? "Hide details" : "Details") { showDetails.toggle() }
                        .buttonStyle(SettingsActionButtonStyle())
                }
            }
            if let retry = snapshot.retryAt, retry > now {
                Label("Rate limited · Try again in \(countdown(retry, now: now))", systemImage: "clock")
                    .foregroundStyle(.orange).fontWeight(.medium)
            }
            if let estimate {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("≈\(estimate.remaining.formatted())")
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                        Text("tokens left").foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text(compact ? "24h estimate" : "Free plan · 24h estimate").font(.caption).foregroundStyle(.secondary)
                    }
                    bar(remaining: estimate.remaining, total: cap)
                    if let expiry = estimate.nextExpiry {
                        Text("Next estimate change · \(expiry.formatted(date: .abbreviated, time: .shortened))")
                            .foregroundStyle(.secondary)
                    }
                    if estimate.missing > 0 {
                        Text("Missing token counts for \(estimate.missing) \(estimate.missing == 1 ? "reply" : "replies").")
                            .foregroundStyle(.orange)
                    }
                }
            } else {
                Text("Your estimate will appear after the first usage report.")
                    .foregroundStyle(.secondary)
            }
            if compact || showDetails,
               let date = snapshot.reportedAt, now.timeIntervalSince(date) < GroqUsageSnapshot.window,
               snapshot.minuteTokens != nil || snapshot.dailyRequests != nil {
                Divider()
                Text("Reported at \(date.formatted(date: .omitted, time: .standard))")
                    .font(.caption).foregroundStyle(.secondary)
                if let tokens = snapshot.minuteTokens {
                    limit("Tokens / minute", value: tokens, now: now)
                }
                if let requests = snapshot.dailyRequests {
                    limit("Requests / day", value: requests, now: now)
                }
            }
            if !compact && showDetails {
                Text("Based on \(cap.formatted()) free tokens over 24 hours. Counts uncached GPT-OSS tokens in this profile only. Calls, other models and shared usage can change the actual balance and reset time.")
                    .foregroundStyle(.secondary)
                Link("Plan limits ↗", destination: URL(string: "https://console.groq.com/settings/limits")!)
            }
        }
        .font(.system(size: compact ? 11 : 11.5))
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func limit(_ title: String, value: GroqUsageSnapshot.Limit, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(title)
                Spacer(minLength: 0)
                Text("\(value.remaining.formatted()) / \(value.total.formatted()) left").fontWeight(.medium)
            }
            if let reset = value.resetAt {
                Text(reset > now ? "Reset in \(countdown(reset, now: now))" : "Reset time passed · Last reported value")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func bar(remaining: Int, total: Int) -> some View {
        let fraction = Double(remaining) / Double(total)
        let color: Color = fraction < 0.1 ? .red : fraction < 0.25 ? .orange : .accentColor
        return GeometryReader { geometry in
            Capsule().fill(Color.primary.opacity(0.08))
                .overlay(alignment: .leading) {
                    Capsule().fill(color.gradient).frame(width: geometry.size.width * fraction)
                }
        }.frame(height: 6).accessibilityHidden(true)
    }

    private func countdown(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(ceil(date.timeIntervalSince(now))))
        if seconds >= 3_600 { return "\(seconds / 3_600)h \(seconds / 60 % 60)m" }
        if seconds >= 60 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds)s"
    }
}
#endif
