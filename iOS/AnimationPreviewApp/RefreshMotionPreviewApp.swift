#if DEBUG
import Observation
import SwiftUI

@main @MainActor struct RefreshMotionPreviewApp: App {
    var body: some Scene { WindowGroup { RefreshMotionPreviewPage() } }
}

@MainActor @Observable private final class RefreshMotionPreviewDriver {
    var phase = "Pull"
    var progress = 0.55
    var reduceMotion = false
    weak var view: PhoneRefreshIndicatorView?
    func attach(_ view: PhoneRefreshIndicatorView) {
        self.view = view; view.setActive(true); pull(progress)
    }
    func pull(_ value: Double) {
        phase = value >= 1 ? "Armed" : "Pull"; progress = value
        view?.beginPull(); view?.updatePull(distance: CGFloat(value) * 100, threshold: 100, isDragging: true)
    }
    func loading() { phase = "Loading"; view?.beginLoading() }
    func finish() { phase = "Finished"; view?.finish() }
    func pause() { phase = "Inactive"; view?.setActive(false) }
    func resume() { view?.setActive(true); pull(progress) }
}

private struct RefreshMotionPreviewPage: View {
    @State private var driver = RefreshMotionPreviewDriver()
    @State private var darkAppearance = false
    var body: some View {
        @Bindable var driver = driver
        NavigationStack {
            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    Text("Meridian refresh").font(.largeTitle.weight(.semibold))
                    Text("Isolated motion preview").foregroundStyle(.secondary)
                }.padding(.top, 20)
                VStack(spacing: 0) {
                    RefreshMotionPreviewSurface(driver: driver).frame(height: 110)
                    Text(driver.phase).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).padding(.bottom, 20)
                }
                .frame(maxWidth: .infinity).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
                VStack(spacing: 12) {
                    HStack {
                        Button("Pull 55%") { driver.resume(); driver.pull(0.55) }
                        Button("Armed") { driver.resume(); driver.pull(1) }
                    }
                    HStack {
                        Button("Loading") { driver.view?.setActive(true); driver.loading() }
                        Button("Finished") { driver.finish() }
                    }
                    HStack {
                        Button("Inactive") { driver.pause() }
                        Button("Resume") { driver.resume() }
                    }
                }.buttonStyle(.bordered).controlSize(.large)
                VStack(spacing: 14) {
                    Slider(value: $driver.progress, in: 0...1.15) { Text("Pull amount") }
                        .onChange(of: driver.progress) { _, value in driver.pull(value) }
                    Toggle("Reduce Motion", isOn: $driver.reduceMotion)
                        .onChange(of: driver.reduceMotion) { _, _ in driver.view?.refreshAccessibility() }
                    Toggle("Dark appearance", isOn: $darkAppearance)
                }
                Text("Uses the production indicator. No accounts, browsing data, networking, or Keychain access.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }.padding(24).background(Color(uiColor: .systemGroupedBackground))
        }.preferredColorScheme(darkAppearance ? .dark : .light)
    }
}

private struct RefreshMotionPreviewSurface: UIViewRepresentable {
    let driver: RefreshMotionPreviewDriver
    func makeUIView(context: Context) -> PhoneRefreshIndicatorView {
        let view = PhoneRefreshIndicatorView(reduceMotionProvider: { [weak driver] in driver?.reduceMotion ?? false })
        driver.attach(view); return view
    }
    func updateUIView(_ view: PhoneRefreshIndicatorView, context: Context) { view.refreshAccessibility() }
    static func dismantleUIView(_ view: PhoneRefreshIndicatorView, coordinator: ()) { view.invalidate() }
}
#endif
