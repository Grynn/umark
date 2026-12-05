import AppKit
import ServiceManagement
import SwiftUI

/// Live permission status for the Settings window. Rechecks every 2 s while
/// the window is open, so a switch flipped in System Settings shows up here.
final class SetupModel: ObservableObject {
    @Published var report: Setup.Report?
    @Published var asking: Set<String> = []
    var hotKeyStatus: OSStatus = noErr
    var onChange: (Setup.Report) -> Void = { _ in }
    private var timer: Timer?
    private let queue = DispatchQueue(label: "umark.setup")
    private var rcloneCheck: Setup.Check?   // only touched on `queue`

    @Published var loginItem = SMAppService.mainApp.status

    /// Builds a fresh report, publishes it and writes status.json. `request`
    /// is the nonce of the `umark doctor` call being answered.
    func recheck(rclone: Bool = false, request: String? = nil) {
        let hotKey = hotKeyStatus
        queue.async { [weak self] in
            guard let self else { return }
            if rclone || self.rcloneCheck == nil { self.rcloneCheck = Setup.rclone() }
            let r = Setup.report(hotKey: hotKey, rclone: self.rcloneCheck!, request: request)
            Setup.write(r)
            DispatchQueue.main.async {
                self.report = r
                self.loginItem = SMAppService.mainApp.status
                self.onChange(r)
            }
        }
    }

    func startLive() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.recheck() }
    }

    func stopLive() { timer?.invalidate(); timer = nil }

    /// Shows macOS's Automation prompt for one app, starting it hidden first
    /// if needed (macOS can only ask about a running app).
    func ask(_ bundleID: String) {
        asking.insert(bundleID)
        DispatchQueue.global().async { [weak self] in
            if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = false
                cfg.hides = true
                let launched = DispatchSemaphore(value: 0)
                NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in launched.signal() }
                _ = launched.wait(timeout: .now() + 20)
                Thread.sleep(forTimeInterval: 1)
            }
            _ = Setup.automation(bundleID, ask: true)
            DispatchQueue.main.async {
                self?.asking.remove(bundleID)
                self?.recheck()
            }
        }
    }
}

/// Where the history lives, and moving it between iCloud Drive and Dropbox.
final class HistoryModel: ObservableObject {
    @Published private(set) var dir: URL
    @Published private(set) var provider: StoreProvider?
    @Published private(set) var target: StoreProvider = .icloud
    @Published private(set) var targetDir: URL?
    @Published private(set) var moving = false
    @Published private(set) var incomplete: [String] = []
    @Published var result: String?
    @Published var error: String?
    let store: Store
    private let roots: () -> StoreRoots
    var onMoved: (String) -> Void = { _ in }

    init(store: Store, roots: @escaping () -> StoreRoots = StoreRoots.current) {
        self.store = store
        self.roots = roots
        dir = store.dir
        refresh()
    }

    /// Cheap (a few stats), so the Settings window's 2 s recheck can call it.
    func refresh() {
        let roots = self.roots()
        dir = store.dir
        provider = roots.provider(of: dir)
        target = provider?.other ?? .icloud
        targetDir = roots.dir(target)
        incomplete = store.incomplete
    }

    func move() {
        guard let to = targetDir, !moving else { return }
        moving = true
        error = nil
        result = nil
        let store = self.store, target = self.target
        let m = Migration.Move(from: store.dir, to: to, provider: target, path: target.folder)
        Migration.queue.async { [weak self] in
            let r = Result {
                try Migration.run(m, ownFile: store.fileName, marker: true) { finalSync in
                    try store.relocate(to: to) {
                        try finalSync()
                        try Config.save(store: to)
                    }
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.moving = false
                switch r {
                case .success(let o):
                    let msg = "Moved \(o.links) links to \(target.name)."
                    self.result = [msg, o.warning].compactMap { $0 }.joined(separator: " ")
                    self.onMoved(msg)
                case .failure(let e):
                    self.error = "\(e)"
                }
                self.refresh()
            }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SetupModel
    @ObservedObject var updater: Updater
    @ObservedObject var history: HistoryModel

    var body: some View {
        ScrollView { content }
            .frame(width: 580, height: 680)
    }

    var content: some View {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let install = updater.installNow {
                    Button("Restart to Update", action: install)
                } else {
                    Button("Check for Updates…", action: updater.check).disabled(!updater.canCheck)
                }
                if let r = model.report {
                    section("Required", r.checks.filter(\.required))
                    section("Automation", r.checks.filter { $0.id.hasPrefix("automation:") },
                            note: "macOS asks once per app, the first time umark links from it. Answered “Don’t Allow”? Turn the app on under Automation › umark.")
                    section("Optional", r.checks.filter { !$0.required && !$0.id.hasPrefix("automation:") })
                    HistorySection(history: history)
                    general(r)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(20)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text("umark \(Setup.version) (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"))").font(.title2.bold())
                Text("Universal bookmarks").font(.caption).foregroundStyle(.secondary)
                if let r = model.report {
                    Text(r.ready ? "Ready: press ⌃H in any app to copy a link." : "Grant the required items below to start linking.")
                        .foregroundStyle(r.ready ? Color.secondary : Color.orange)
                }
            }
            Spacer()
            Button("Recheck") { model.recheck(rclone: true) }
        }
    }

    private func section(_ title: String, _ checks: [Setup.Check], note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            VStack(spacing: 0) {
                ForEach(checks) { c in
                    row(c)
                    if c.id != checks.last?.id { Divider() }
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        }
    }

    private func row(_ c: Setup.Check) -> some View {
        HStack(alignment: .top, spacing: 10) {
            icon(c.state, required: c.required).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(c.name).fontWeight(.medium)
                Text(c.purpose).font(.caption).foregroundStyle(.secondary)
                if let d = c.detail {
                    Text(d).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                if c.state != .ok {
                    Text(c.fix).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            actions(c)
        }
        .padding(10)
    }

    @ViewBuilder private func icon(_ s: Setup.State, required: Bool) -> some View {
        switch s {
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .missing: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(required ? .red : .orange)
        case .notAsked: Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
        case .notRunning: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        case .info: Image(systemName: "info.circle").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func actions(_ c: Setup.Check) -> some View {
        if c.state != .ok {
            switch c.id {
            case "accessibility":
                VStack(alignment: .trailing) {
                    Button("Request Access") {
                        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                        _ = AXIsProcessTrustedWithOptions(opts)
                    }
                    Button("Open System Settings") { NSWorkspace.shared.open(Setup.Pane.accessibility.url) }
                }
            case "full-disk-access" where c.state == .missing:
                VStack(alignment: .trailing) {
                    Button("Open System Settings") { NSWorkspace.shared.open(Setup.Pane.fullDisk.url) }
                    Button("Show umark in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                }
            case let id where id.hasPrefix("automation:"):
                let bundleID = String(id.dropFirst("automation:".count))
                if c.state == .missing {
                    Button("Open System Settings") { NSWorkspace.shared.open(Setup.Pane.automation.url) }
                } else if model.asking.contains(bundleID) {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Ask") { model.ask(bundleID) }
                        .help(c.state == .notRunning ? "Starts \(c.name) hidden, then macOS asks" : "macOS asks now")
                }
            default:
                EmptyView()
            }
        }
    }

    private func general(_ r: Setup.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("General").font(.headline)
            Toggle("Launch at login", isOn: Binding(
                get: { model.loginItem == .enabled || model.loginItem == .requiresApproval },
                set: { on in
                    do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() } catch {
                        NSLog("umark: login item: \(error)")
                    }
                    model.loginItem = SMAppService.mainApp.status
                }))
            if model.loginItem == .requiresApproval {
                HStack {
                    Text("macOS needs you to allow umark in Login Items.").font(.caption).foregroundStyle(.orange)
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            Text("Check from a terminal or agent: \(Doctor.appPath)/Contents/MacOS/umark doctor")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
}

/// Settings › History: where the history is, and the move button.
struct HistorySection: View {
    @ObservedObject var history: HistoryModel

    var body: some View {
        let h = history
        let path = "\"" + (h.dir.path as NSString).abbreviatingWithTildeInPath + "\""
        return VStack(alignment: .leading, spacing: 8) {
            Text("History").font(.headline)
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: h.provider == .icloud ? "icloud" : h.provider == .dropbox ? "shippingbox" : "folder")
                    .foregroundStyle(.secondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(h.provider?.name ?? "Custom folder").fontWeight(.medium)
                    Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .lineLimit(2).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Button("Show") { NSWorkspace.shared.open(h.dir) }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            if !h.incomplete.isEmpty {
                Text("\(h.incomplete.count) history file(s) are still downloading, so the list may be missing links until they arrive.")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Move History to \(h.target.name)") { h.move() }
                    .disabled(h.targetDir == nil || h.moving)
                if h.moving { ProgressView().controlSize(.small) }
            }
            Text(h.targetDir == nil
                 ? "\(h.target.name) isn’t set up on this Mac."
                 : "Copies every Mac’s history to \(h.target.name), checks the copy, then switches. The old files stay where they are for older umark versions; other Macs follow the next time umark starts. To undo, move it back.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let e = h.error {
                Text(e).font(.caption).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else if let r = h.result {
                Text(r).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
