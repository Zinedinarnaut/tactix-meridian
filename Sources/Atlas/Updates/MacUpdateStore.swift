#if os(macOS)
import AppKit
import Observation
import Sparkle

/// One updater owns the installed app, independently of browser/account profiles.
@MainActor @Observable final class MacUpdateStore: NSObject, SPUUpdaterDelegate {
    static let shared = MacUpdateStore()
    private(set) var canCheckForUpdates = false
    private(set) var automaticallyChecksForUpdates = false
    private(set) var lastCheck: Date?
    private(set) var status = "Signed updates include browser security fixes."
    private(set) var configurationError: String?
    private(set) var checking = false
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var configuration: MacUpdateConfiguration?
    @ObservationIgnored private var started = false

    func start() {
        guard !started else { return }
        started = true
        do {
            configuration = try MacUpdatePolicy.configuration(info: Bundle.main.infoDictionary ?? [:])
            let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
            self.controller = controller
            let updater = controller.updater
            observations = [
                updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
                    Task { @MainActor in self?.canCheckForUpdates = updater.canCheckForUpdates }
                },
                updater.observe(\.automaticallyChecksForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
                    Task { @MainActor in self?.automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates }
                },
                updater.observe(\.lastUpdateCheckDate, options: [.initial, .new]) { [weak self] updater, _ in
                    Task { @MainActor in self?.lastCheck = updater.lastUpdateCheckDate }
                }
            ]
            try updater.start()
        } catch {
            configurationError = error.localizedDescription
            status = "Update delivery is unavailable in this build."
            canCheckForUpdates = false
        }
    }
    func checkForUpdates() {
        start()
        guard canCheckForUpdates, let controller else { return }
        status = "Checking for updates…"; checking = true
        controller.checkForUpdates(nil)
    }
    func setAutomaticChecks(_ enabled: Bool) {
        guard let updater = controller?.updater else { return }
        updater.automaticallyChecksForUpdates = enabled
        automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
    }
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard let configuration,
              updater.feedURL == configuration.feedURL else { throw MacUpdateConfigurationError.insecureFeed }
        checking = true
    }
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard let configuration, updateItem.isMacOsUpdate,
              let download = updateItem.fileURL, MacUpdatePolicy.permits(download, configuration: configuration),
              updateItem.releaseNotesURL.map({ MacUpdatePolicy.permits($0, configuration: configuration) }) ?? true else {
            throw MacUpdateConfigurationError.unexpectedDownload
        }
    }
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        status = "TACTIX Meridian \(item.displayVersionString) is available."
    }
    func updaterDidNotFindUpdate(_ updater: SPUUpdater) { status = "TACTIX Meridian is up to date." }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        // Sparkle presents its actionable native error; keep settings concise and
        // do not copy server error bodies, transport URLs or diagnostics here.
        if (error as NSError).code == SUError.noUpdateError.rawValue { status = "TACTIX Meridian is up to date." }
        else { status = "The update check could not finish. Try again when connected." }
        checking = false
    }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) { checking = false }
}
#endif
