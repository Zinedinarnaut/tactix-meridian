import SwiftUI

@MainActor struct AtlasFocusTimerView: View {
    let timer: AtlasFocusTimer
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var adjustable: Bool { !timer.isRunning && !timer.isPaused }
    private var tint: Color { timer.mode == .focus ? Color(red: 0.94, green: 0.33, blue: 0.21) : .teal }
    private var status: String {
        switch timer.state {
        case .ready: "Drag the dial to set minutes"
        case .running: timer.mode == .focus ? "Focusing" : "On a break"
        case .paused: "Paused"
        case .finished: timer.mode == .focus ? "Focus complete" : "Break complete"
        }
    }

    var body: some View {
        VStack(spacing: 15) {
            HStack {
                Text("Focus timer").font(.system(size: 16, weight: .semibold))
                Spacer()
                Button {
                    timer.chimeEnabled.toggle()
                } label: {
                    Image(systemName: timer.chimeEnabled ? "bell" : "bell.slash")
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .help(timer.chimeEnabled ? "Mute completion sound" : "Play completion sound")
                    .accessibilityLabel(timer.chimeEnabled ? "Mute completion sound" : "Play completion sound")
            }
            Picker("Session", selection: Binding(get: { timer.mode }, set: { timer.select($0) })) {
                ForEach(AtlasFocusTimer.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().disabled(timer.isRunning || timer.isPaused)
            HStack(spacing: 12) {
                adjustButton("minus", by: -1)
                dial
                adjustButton("plus", by: 1)
            }
            Text(status).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            HStack(spacing: 9) {
                if timer.didFinish {
                    Button {
                        timer.select(timer.next)
                        timer.start()
                    } label: {
                        Label("Start \(timer.next.rawValue.lowercased())", systemImage: "play.fill")
                            .frame(maxWidth: .infinity).frame(height: 26)
                    }.buttonStyle(.borderedProminent).tint(tint)
                } else {
                    Button { timer.isRunning ? timer.pause() : timer.start() } label: {
                        Label(timer.isRunning ? "Pause" : timer.isPaused ? "Resume" : "Start",
                              systemImage: timer.isRunning ? "pause.fill" : "play.fill")
                            .frame(maxWidth: .infinity).frame(height: 26)
                    }.buttonStyle(.borderedProminent).tint(tint)
                }
                Button { timer.reset() } label: {
                    Image(systemName: "arrow.counterclockwise").frame(width: 26, height: 26)
                }.buttonStyle(.bordered).help("Reset timer").accessibilityLabel("Reset timer")
            }.controlSize(.large)
            HStack(spacing: 5) {
                ForEach(0..<4, id: \.self) { index in
                    Capsule().fill(index < timer.completed % 4 || timer.completed > 0 && timer.completed % 4 == 0 && timer.didFinish && timer.mode == .focus
                        ? Color.orange : Color.secondary.opacity(0.23)).frame(width: 11, height: 5)
                }.accessibilityHidden(true)
                Spacer()
                Text(timer.completed == 1 ? "1 focus session" : "\(timer.completed) focus sessions")
                    .font(.caption).foregroundStyle(.secondary)
            }.help("A long break is suggested after every four focus sessions.")
        }
        .font(.system(size: 13, weight: .medium))
        .frame(width: 286).padding(18)
        .onAppear { timer.refresh() }
    }

    private func adjustButton(_ icon: String, by amount: Int) -> some View {
        Button { timer.setMinutes(timer.minutes + amount) } label: {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
                .frame(width: 29, height: 29).background(Color.primary.opacity(0.07), in: Circle())
        }.buttonStyle(.plain).disabled(!adjustable || !(1...60).contains(timer.minutes + amount))
            .accessibilityLabel(amount < 0 ? "Subtract a minute" : "Add a minute")
    }

    private var dial: some View {
        let dark = scheme == .dark
        let bezel = [0.88, 0.55, 0.95, 0.44, 0.70].map { Color(white: $0) }
        return ZStack {
            Circle().fill(LinearGradient(colors: bezel, startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: .black.opacity(0.20), radius: 4, y: 3)
            Circle().fill(LinearGradient(colors: dark ? [Color(white: 0.19), Color(white: 0.11)] :
                [Color(white: 0.99), Color(white: 0.91)], startPoint: .topLeading, endPoint: .bottomTrailing)).padding(3)
            Circle().trim(from: 0, to: Double(timer.remaining)/3600)
                .stroke(tint.opacity(0.92), style: StrokeStyle(lineWidth: 13, lineCap: .butt))
                .rotationEffect(.degrees(-90)).padding(12)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: timer.remaining)
            Canvas { context, size in
                context.translateBy(x: size.width/2, y: size.height/2)
                let radius = size.width/2 - 6
                for minute in 0..<60 {
                    let angle = Double(minute) * .pi / 30
                    let major = minute.isMultiple(of: 5)
                    var path = Path()
                    let inner = radius - (major ? 12 : 5)
                    path.move(to: .init(x: radius * sin(angle), y: -radius * cos(angle)))
                    path.addLine(to: .init(x: inner * sin(angle), y: -inner * cos(angle)))
                    context.stroke(path, with: .color(.primary.opacity(major ? 0.82 : 0.55)), lineWidth: major ? 1.4 : 0.7)
                    if major {
                        context.draw(Text("\(minute == 0 ? 60 : minute)").font(.system(size: 9, weight: .semibold, design: .rounded)),
                            at: .init(x: (inner-10)*sin(angle), y: -(inner-10)*cos(angle)))
                    }
                }
            }
            Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1).padding(36)
            VStack(spacing: 6) {
                Image(systemName: timer.didFinish ? "checkmark.circle.fill" : timer.mode == .focus ? "scope" : "cup.and.saucer.fill")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(tint)
                Text(timer.display).font(.system(size: 29, weight: .semibold, design: .rounded)).monospacedDigit()
                Capsule().fill(tint).frame(width: 14, height: 3)
            }
        }
        .frame(width: 192, height: 192)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { input in
            guard adjustable else { return }
            let x = input.location.x - 96, y = 96 - input.location.y
            guard hypot(x, y) >= 26 else { return }
            let minute = Int((atan2(x, y) * 30 / .pi).rounded())
            timer.setMinutes(minute <= 0 ? 60 + minute : minute)
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Time remaining")
        .accessibilityValue(timer.display)
        .accessibilityAdjustableAction { direction in
            if adjustable { timer.setMinutes(timer.minutes + (direction == .increment ? 1 : -1)) }
        }
    }
}
