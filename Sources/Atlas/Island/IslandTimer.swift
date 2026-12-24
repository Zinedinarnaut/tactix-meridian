import SwiftUI

/// Another face of the profile's focus timer. Changing island tabs or hiding
/// the island never replaces the timer or creates a second countdown.
@MainActor
struct IslandTimer: View {
    let timer: AtlasFocusTimer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOrigin: Int?

    private var adjustable: Bool { !timer.isRunning && !timer.isPaused }
    private var action: String { timer.isRunning ? "Pause" : timer.isPaused ? "Resume" : "Start" }

    var body: some View {
        HStack(spacing: 0) {
            controls
            Rectangle().fill(.white.opacity(0.07)).frame(width: 1, height: 136)
                .padding(.leading, 24).padding(.trailing, 25)
            VStack(spacing: 5) {
                ForEach(AtlasFocusTimer.Mode.allCases, id: \.self) { mode in
                    preset(mode)
                }
            }
            .frame(width: 193, height: 142)
        }
        .frame(width: 572, height: 148)
        .foregroundStyle(.white)
        .onAppear { timer.refresh() }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 0) {
                digits(timer.remaining / 3600, label: "Hours")
                separator
                digits((timer.remaining / 60) % 60, label: "Minutes", steps: true)
                separator
                digits(timer.remaining % 60, label: "Seconds")
            }
            HStack(spacing: 10) {
                Button(action: toggle) {
                    Label(action, systemImage: timer.isRunning ? "pause.fill" : "play.fill")
                }
                .buttonStyle(IslandTimerButton(color: timer.isRunning
                    ? Color(red: 0.76, green: 0.45, blue: 0.17)
                    : Color(red: 0.29, green: 0.61, blue: 0.31)))
                Button(action: timer.reset) {
                    Label("Reset", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(IslandTimerButton(color: Color(white: 0.19)))
            }
        }
        .frame(width: 281, height: 118)
        .padding(12)
        .background(Color(white: 0.046), in: RoundedRectangle(cornerRadius: 16))
    }

    private var separator: some View {
        VStack(spacing: 3) {
            Circle().frame(width: 6, height: 6)
            Circle().frame(width: 6, height: 6)
        }
        .foregroundStyle(.white.opacity(0.65)).frame(width: 32, height: 46)
        .accessibilityHidden(true)
    }

    private func digits(_ number: Int, label: String, steps: Bool = false) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                Text(String(format: "%02d", number))
                    .font(.system(size: 28, weight: .bold, design: .monospaced))
                    .contentTransition(.numericText(countsDown: true))
                    .animation(reduceMotion ? nil : AtlasMotion.quick, value: number)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("\(number) \(label.lowercased())")
                if steps && adjustable {
                    VStack(spacing: 0) {
                        step(1)
                        step(-1)
                    }.padding(.trailing, 3)
                }
            }
            .frame(width: steps ? 85 : 66, height: 46)
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 12))
            Text(label).font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.65)).frame(height: 14)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 4).onChanged { event in
            guard steps && adjustable else { return }
            if dragOrigin == nil { dragOrigin = timer.minutes }
            let target = (dragOrigin ?? timer.minutes) - Int(event.translation.height / 5)
            timer.setMinutes(target)
        }.onEnded { _ in dragOrigin = nil }, including: steps && adjustable ? .all : .subviews)
        .help(steps && adjustable ? "Use the arrows or drag vertically to set 1–60 minutes" : label)
    }

    private func step(_ delta: Int) -> some View {
        Button { timer.setMinutes(timer.minutes + delta) } label: {
            Image(systemName: delta > 0 ? "chevron.up" : "chevron.down")
                .font(.system(size: 10, weight: .bold)).frame(width: 21, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!(1...60).contains(timer.minutes + delta))
        .accessibilityLabel(delta > 0 ? "Add one minute" : "Subtract one minute")
    }

    private func toggle() {
        if timer.isRunning { timer.pause() } else { timer.start() }
    }

    private func preset(_ mode: AtlasFocusTimer.Mode) -> some View {
        let active = timer.mode == mode
        let tint = color(for: mode)
        let length = String(format: "%02d:00", timer.minutes(for: mode))
        let label = active ? action : "Start"
        return HStack(spacing: 4) {
            Button { timer.select(mode) } label: {
                HStack(spacing: 11) {
                    Circle().fill(tint.gradient)
                        .overlay { Circle().strokeBorder(.white.opacity(0.36), lineWidth: 0.9) }
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mode.rawValue).font(.system(size: 14, weight: .bold))
                            .lineLimit(1).minimumScaleFactor(0.85)
                        Text(length).font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .opacity(0.73)
                    }
                    .foregroundStyle(tint)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!adjustable)
            .accessibilityLabel("\(mode.rawValue), \(timer.minutes(for: mode)) minutes")
            .accessibilityAddTraits(active ? .isSelected : [])
            .help("Select \(mode.rawValue.lowercased()) to adjust its duration")

            Button {
                if !active { timer.select(mode) }
                toggle()
            } label: {
                Image(systemName: active && timer.isRunning ? "pause.fill" : "play.fill")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.75))
                    .frame(width: 24, height: 24).background(.white.opacity(0.095), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).disabled(!active && !adjustable)
            .accessibilityLabel("\(label) \(mode.rawValue.lowercased())")
        }
        .padding(.horizontal, 12).frame(height: 44)
        .background(Color(white: 0.046), in: RoundedRectangle(cornerRadius: 15))
        .overlay {
            RoundedRectangle(cornerRadius: 15).strokeBorder(active ? tint.opacity(0.36) : .clear)
                .allowsHitTesting(false)
        }
    }

    private func color(for mode: AtlasFocusTimer.Mode) -> Color {
        switch mode {
        case .focus: Color(red: 1, green: 0.61, blue: 0.27)
        case .short: Color(red: 0.42, green: 0.84, blue: 0.45)
        case .long: Color(red: 0.84, green: 0.33, blue: 1)
        }
    }
}

private struct IslandTimerButton: ButtonStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(.titleAndIcon)
            .font(.system(size: 15, weight: .bold))
            .frame(maxWidth: .infinity).frame(height: 40)
            .background(color.opacity(configuration.isPressed ? 0.78 : 1), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.12)) }
            .contentShape(RoundedRectangle(cornerRadius: 12))
    }
}
