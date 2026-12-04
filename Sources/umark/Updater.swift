import Combine
import Sparkle

/// Only the menu-bar app starts Sparkle. CLI commands share its executable.
@MainActor
final class Updater: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheck = false
    @Published private(set) var installNow: (() -> Void)?
    private var controller: SPUStandardUpdaterController?
    private var observation: NSKeyValueObservation?

    func start() {
        let info = Bundle.main.infoDictionary
        guard let feed = info?["SUFeedURL"] as? String, !feed.isEmpty,
              let key = info?["SUPublicEDKey"] as? String, !key.isEmpty else {
            NSLog("umark: updates disabled (missing SUFeedURL or SUPublicEDKey)")
            return
        }

        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        let updater = controller.updater
        do { try updater.start() } catch {
            NSLog("umark: Sparkle could not start: \(error.localizedDescription)")
            return
        }
        self.controller = controller
        observation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            MainActor.assumeIsolated { self?.canCheck = updater.canCheckForUpdates }
        }
        // Sparkle schedules the six-hour checks. Also look on a fresh launch.
        if updater.automaticallyChecksForUpdates { updater.checkForUpdatesInBackground() }
    }

    func check() {
        if canCheck { controller?.checkForUpdates(nil) }
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock handler: @escaping () -> Void) -> Bool {
        // Sparkle still installs on normal quit while Settings offers a restart.
        installNow = handler
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        installNow = nil
    }
}
