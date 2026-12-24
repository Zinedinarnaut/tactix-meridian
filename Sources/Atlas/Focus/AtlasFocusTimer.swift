import AppKit
import Observation

/// Owned by the profile. The deadline survives a dismissed popover or sleeping
/// Mac. Redrawing and missed ticks never change the elapsed duration.
@MainActor @Observable final class AtlasFocusTimer {
    enum Mode: String, CaseIterable {
        case focus = "Focus", short = "Short break", long = "Long break"
    }
    enum State { case ready, running, paused, finished }

    private(set) var mode: Mode = .focus
    private(set) var state: State = .ready
    private(set) var remaining = 25 * 60
    private(set) var completed = 0
    private var durations: [Mode: Int] = [.focus: 25, .short: 5, .long: 15]
    var chimeEnabled = true

    @ObservationIgnored private var deadline: TimeInterval?
    @ObservationIgnored private var pausedInterval: TimeInterval?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private let now: () -> TimeInterval
    @ObservationIgnored private let ring: () -> Void

    init(now: (() -> TimeInterval)? = nil, ring: (() -> Void)? = nil) {
        let origin = ContinuousClock.now
        self.now = now ?? {
            let elapsed = origin.duration(to: .now).components
            return TimeInterval(elapsed.seconds) + TimeInterval(elapsed.attoseconds) / 1e18
        }
        self.ring = ring ?? { NSSound(named: "Glass")?.play() }
    }

    deinit { ticker?.cancel() }

    func minutes(for mode: Mode) -> Int { durations[mode] ?? 25 }
    var minutes: Int { minutes(for: mode) }
    var isRunning: Bool { state == .running }
    var isPaused: Bool { state == .paused }
    var didFinish: Bool { state == .finished }
    var display: String { String(format: "%02d:%02d", remaining / 60, remaining % 60) }
    var progress: Double { Double(remaining) / Double(minutes * 60) }
    var next: Mode { mode == .focus ? (completed.isMultiple(of: 4) ? .long : .short) : .focus }

    func select(_ nextMode: Mode) {
        guard !isRunning, nextMode != mode else { return }
        mode = nextMode
        reset()
    }

    func setMinutes(_ value: Int) {
        guard state == .ready || state == .finished else { return }
        durations[mode] = min(60, max(1, value))
        reset()
    }

    func start() {
        guard !isRunning else { return }
        if didFinish { reset() }
        deadline = now() + (pausedInterval ?? TimeInterval(remaining))
        pausedInterval = nil
        state = .running
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) }
                catch { return }
                guard self?.isRunning == true else { return }
                self?.refresh()
            }
        }
    }

    func refresh() {
        guard isRunning, let deadline else { return }
        let left = max(0, Int(ceil(deadline - now())))
        if remaining != left { remaining = left }
        guard left == 0 else { return }
        self.deadline = nil
        ticker?.cancel()
        ticker = nil
        state = .finished
        if mode == .focus { completed += 1 }
        if chimeEnabled { ring() }
    }

    func pause() {
        guard isRunning, let deadline else { return }
        refresh()
        guard isRunning else { return }
        pausedInterval = max(0, deadline - now())
        self.deadline = nil
        ticker?.cancel()
        ticker = nil
        state = .paused
    }

    func reset() {
        ticker?.cancel()
        ticker = nil
        deadline = nil
        pausedInterval = nil
        remaining = minutes * 60
        state = .ready
    }
}
