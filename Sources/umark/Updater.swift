import AppKit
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
        // Keep the block: Sparkle ends the update cycle right after this call,
        // with the update still waiting. Settings offers it as Restart to Update.
        installNow = handler
        installWhenIdle()
        return true
    }

    /// umark lives in the menu bar and is rarely quit, so "install on quit"
    /// could wait for weeks. Relaunch into the update as soon as none of
    /// umark's windows (the popover, Settings) is open; check again later if one is.
    private func installWhenIdle() {
        guard let install = installNow else { return }
        let busy = NSApp.windows.contains { $0.isVisible && !$0.className.contains("StatusBar") }
        if busy {
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.installWhenIdle() }
            return
        }
        install()
    }
}
