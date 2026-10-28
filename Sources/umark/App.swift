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

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "link", accessibilityDescription: "umark")
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.target = self

        model.onOpen = { [weak self] l in self?.popover.performClose(nil); self?.open(l) }
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: LinksView(model: model))

        hotKey = HotKey(keyCode: kVK_ANSI_H, modifiers: controlKey, id: 1) { [weak self] in self?.capture() }
        NSLog("umark: hotkey ⌃H status \(hotKey?.status ?? -1), store \(store.dir.path)")
        if hotKey?.status != noErr {
            toast.show("⌃H is taken by another app (Hookmark?) — umark hotkey inactive", seconds: 5)
        }

        // Prompt once so Roam / generic-app capture works.
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    func application(_ app: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "umark" {
            if let f = Linker.resolve(url, store: store) {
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
                    store.add(link)
                    let warn = link.note.map { " (\($0.prefix(60)))" } ?? ""
                    self.toast.show("Copied: \(link.title)\(warn)", seconds: warn.isEmpty ? 1.8 : 4)
                case .failure(let e):
                    NSSound.beep()
                    self.toast.show("umark: \(e)", seconds: 4)
                }
            }
        }
    }
}
