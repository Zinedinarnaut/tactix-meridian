import SwiftUI

struct DotBrowserWake: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width - 32)
            let height = min(max(0, geometry.size.height - 76), width * 0.75)
            VStack(spacing: 17) {
                VStack(spacing: 14) {
                    TimelineView(.animation(minimumInterval: 1 / 24, paused: reduceMotion)) { timeline in
                        let phase = timeline.date.timeIntervalSinceReferenceDate * 7
                        HStack(spacing: 4) {
                            ForEach(0..<3, id: \.self) { index in
                                Circle().fill(.white).frame(width: 4, height: 4)
                                    .opacity(reduceMotion ? 0.7 : 0.63 + 0.37 * sin(phase - Double(index)))
                            }
                        }
                    }
                    DotAvatar(size: min(65, height * 0.35), working: true)
                }
                .frame(width: width, height: height)
                .background(Color(white: 0.122), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.15), lineWidth: 0.7))
                Text("Waking browser…").font(.system(size: 13)).foregroundStyle(DotStyle.muted)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
