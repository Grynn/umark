import AppKit
import Carbon.HIToolbox
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let toast = Toast()
    private var hotKey: HotKey?
    private var busy = false
    let store = Store(dir: Config.storeDir)
    private lazy var model = LinksModel(store: store)
    @MainActor private lazy var updater = Updater()
    private let setup = SetupModel()
    private lazy var history = HistoryModel(store: store)
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ note: Notification) {
        updater.start()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "link", accessibilityDescription: "umark: universal bookmarks")
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.target = self

        model.onOpen = { [weak self] l in self?.popover.performClose(nil); self?.open(l) }
        model.onShareLink = { [weak self] l in self?.popover.performClose(nil); self?.copyShareLink(l) }
        model.onSettings = { [weak self] in self?.popover.performClose(nil); self?.showSettings(activate: true) }
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: LinksView(model: model))

        hotKey = HotKey(keyCode: kVK_ANSI_H, modifiers: controlKey, id: 1) { [weak self] in self?.capture() }
        NSLog("umark: hotkey ⌃H status \(hotKey?.status ?? -1), store \(store.dir.path)")
        if hotKey?.status != noErr {
            toast.show("⌃H is taken by another app — see umark Settings", seconds: 5)
        }

        setup.hotKeyStatus = hotKey?.status ?? -1
        setup.onChange = { [weak self] r in
            self?.model.setupIncomplete = !r.ready
            self?.history.refresh()
        }
        setup.recheck(rclone: true)
        history.onMoved = { [weak self] msg in self?.toast.show(msg, seconds: 3) }
        followMove()
        // `umark doctor` and `umark settings` (from a terminal or an agent) reach the running app this way.
        // A menu-bar app is rarely active, and inactive apps get distributed notifications late
        // unless they ask for immediate delivery.
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(self, selector: #selector(doctorRequested(_:)), name: Setup.doctorNotification,
                        object: nil, suspensionBehavior: .deliverImmediately)
        dnc.addObserver(self, selector: #selector(showSettingsInFront), name: Setup.settingsNotification,
                        object: nil, suspensionBehavior: .deliverImmediately)
        dnc.addObserver(self, selector: #selector(captureRequested(_:)), name: Setup.captureNotification,
                        object: nil, suspensionBehavior: .deliverImmediately)
        // Missing the one required permission: show the guide, but don't take
        // focus from whatever the user is typing in.
        if !AXIsProcessTrusted() { showSettings(activate: false) }
    }

    /// If another Mac moved the history (a MOVED.json in this Mac's folder),
    /// follow it: the same copy-and-check as the Settings button, without
    /// leaving a marker of its own. Costs one file read when there's nothing
    /// to do. Also fetches history files iCloud has evicted, so the list is
    /// complete by the time it's opened.
    private func followMove() {
        let store = self.store
        Migration.queue.async { [weak self] in
            if let m = Migration.pending(in: store.dir, roots: StoreRoots.current()) {
                do {
                    try Migration.run(m, ownFile: store.fileName, marker: false) { finalSync in
                        try store.relocate(to: m.to) {
                            try finalSync()
                            try Config.save(store: m.to)
                        }
                    }
                    NSLog("umark: followed another Mac's move to \(m.to.path)")
                    DispatchQueue.main.async {
                        self?.history.refresh()
                        self?.toast.show("History moved to \(m.provider.name), as another Mac did", seconds: 4)
                    }
                } catch {
                    NSLog("umark: couldn't follow the move to \(m.to.path): \(error)")
                    DispatchQueue.main.async {
                        self?.history.error = "Another Mac moved the history to \(m.provider.name), but this Mac couldn’t follow: \(error)"
                    }
                }
            }
            // Not on Migration.queue: a Move button press shouldn't wait for this.
            DispatchQueue.global(qos: .utility).async { _ = Store.download(store.dir, timeout: 30) }
        }
    }

    /// `umark capture --app <bundle-id>`: capture as ⌃H would, but with the
    /// app's own permissions (a terminal's differ), for testing and agents.
    /// Nothing is copied or logged. The object is "<nonce> <bundle-id>", or
    /// "<nonce> ax <bundle-id>" for `umark ax`.
    @objc private func captureRequested(_ n: Notification) {
        guard let req = n.object as? String, let sp = req.firstIndex(of: " ") else { return }
        let nonce = String(req[..<sp])
        var bid = String(req[req.index(after: sp)...])
        let ax = bid.hasPrefix("ax ")   // `umark ax`: the window's AX outline instead
        if ax { bid.removeFirst(3) }
        let store = self.store
        Script.queue.async {
            var out: [String: String] = ["request": nonce]
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
                .min(by: { ($0.activationPolicy == .regular ? 0 : 1) < ($1.activationPolicy == .regular ? 0 : 1) }) {
                if ax {
                    let browser = Chromium.browserBundleID(bid).flatMap { base in
                        NSRunningApplication.runningApplications(withBundleIdentifier: base).first { $0.activationPolicy == .regular }
                    }
                    AX.enableChromiumAccessibility([app.processIdentifier] + (browser.map { [$0.processIdentifier] } ?? []))
                    Thread.sleep(forTimeInterval: 1)
                    out["markdown"] = AX.focusedWindow(app.processIdentifier).map { AX.outline($0, maxDepth: 30, limit: 3000) }
                        ?? AX.outline(AX.app(app.processIdentifier), maxDepth: 3)
                } else { do {
                    let link = Linker.make(try Capture.front(app), app: app, store: store) { _ in }
                    out["markdown"] = link.markdown
                    out["note"] = link.note
                } catch { out["error"] = "\(error)" } }
            } else { out["error"] = "\(bid) isn't running" }
            if let data = try? JSONSerialization.data(withJSONObject: out) {
                try? data.write(to: Setup.captureFile, options: .atomic)
            }
        }
    }

    @objc private func doctorRequested(_ n: Notification) { setup.recheck(rclone: true, request: n.object as? String) }

    @MainActor @objc func showSettingsInFront() { showSettings(activate: true) }

    @objc private func settingsWillClose(_ note: Notification) { setup.stopLive() }

    @MainActor func showSettings(activate: Bool) {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: setup, updater: updater, history: history)))
            w.title = "umark Settings"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.center()
            NotificationCenter.default.addObserver(self, selector: #selector(settingsWillClose(_:)),
                                                   name: NSWindow.willCloseNotification, object: w)
            settingsWindow = w
        }
        setup.recheck(rclone: true)
        setup.startLive()
        if activate {
            NSApp.activate()
            settingsWindow?.makeKeyAndOrderFront(nil)
        } else {
            settingsWindow?.orderFrontRegardless()
        }
    }

    func application(_ app: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "umark" {
            if url.host == "settings" {
                showSettings(activate: true)
            } else if url.host == "telegram" {
                Script.queue.async { [weak self] in
                    do { try Telegram.show(url) } catch {
                        DispatchQueue.main.async { self?.toast.show("\(error)", seconds: 4) }
                    }
                }
            } else if url.host == "note" {
                Script.queue.async { [weak self] in
                    do { try Notes.show(url) } catch {
                        DispatchQueue.main.async { self?.toast.show("umark: note not found on this Mac", seconds: 3) }
                    }
                }
            } else if let f = Linker.resolve(url, store: store) {
                NSWorkspace.shared.open(f)
            } else {
                toast.show("umark: file not found on this Mac", seconds: 3)
            }
        }
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil); return }
        model.reload()
        model.query = ""
        model.selection = nil
        setup.recheck()   // keeps the "setup isn't finished" banner current
        popover.show(relativeTo: statusItem.button!.bounds, of: statusItem.button!, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        NSApp.activate()
    }

    private func open(_ l: Link) {
        if l.kind == .file, let f = Linker.localFile(l) {
            NSWorkspace.shared.open(f)
        } else if let u = URL(string: l.url) {
            if u.scheme == "umark" { application(NSApp, open: [u]) } else { NSWorkspace.shared.open(u) }
        }
    }

    /// A link others can open, for a Dropbox item: the item's shared link
    /// (existing, else new) on the clipboard. If that can't be made (no
    /// rclone, expired login, …), its dropbox.com page opens instead, where
    /// the Share button makes one.
    private func copyShareLink(_ l: Link) {
        guard let ref = l.cloud, ref.provider == "dropbox" else { return }
        let page = Linker.dropboxPage(l)
        toast.show("Getting a Dropbox share link…", seconds: 20)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try Cloud.dropboxShareLink(ref) }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let url):
                    var shared = l
                    shared.url = url
                    shared.kind = .cloud
                    Clipboard.copy(shared)
                    self.toast.show("Copied share link: \(l.title)")
                case .failure(let e):
                    if let page { NSWorkspace.shared.open(page) }
                    self.toast.show("No share link (\(e)); use Share on dropbox.com", seconds: 6)
                }
            }
        }
    }

    // MARK: ⌃H

    private func capture() {
        if popover.isShown { popover.performClose(nil) }
        guard !busy, let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        busy = true
        let store = self.store
        Script.queue.async { [weak self] in
            let result: Result<Link, Error> = Result {
                let c = try Capture.front(app)
                return Linker.make(c, app: app, store: store) { msg in
                    DispatchQueue.main.async { self?.toast.show(msg, seconds: 20) }
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                switch result {
                case .success(let link):
                    Clipboard.copy(link)
                    if app.bundleIdentifier == Roam.bundleID { self.guardLateRoamCopy(link) }
                    store.add(link)
                    // The toast truncates in the middle, so the end of the
                    // note — the reason or the fix — stays visible.
                    let warn = link.note.map { " (" + $0.components(separatedBy: .newlines).joined(separator: " ") + ")" } ?? ""
                    if warn.isEmpty, link.cloud?.provider == "dropbox" {
                        // The copied umark:// link is private; offer, never
                        // force, the step that would let others in.
                        self.toast.show("Copied: \(link.title)", seconds: 6,
                                        button: "Copy Share Link") { [weak self] in self?.copyShareLink(link) }
                    } else {
                        self.toast.show("Copied: \(link.title)\(warn)", seconds: warn.isEmpty ? 1.8 : 5)
                    }
                case .failure(let e):
                    NSSound.beep()
                    self.toast.show("umark: \(e)", seconds: 4)
                }
            }
        }
    }

    /// Roam can answer the ⌘C from Roam.copyHighlight after umark gave up
    /// waiting, landing its block copy on top of the link. For a short while,
    /// put the link back if that happens. Stops at the first change, so a
    /// copy the user makes afterwards is left alone.
    private func guardLateRoamCopy(_ link: Link) {
        let pb = NSPasteboard.general
        let ours = pb.changeCount
        func check(_ n: Int) {
            guard n > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                guard pb.changeCount == ours else {
                    if Roam.block(on: pb) != nil { Clipboard.copy(link) }
                    return
                }
                check(n - 1)
            }
        }
        check(15)
    }
}
