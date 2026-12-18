import AppKit
import ApplicationServices

/// What umark needs from macOS and from you, and whether it has it. The
/// Settings window shows this, and the app writes it to status.json for
/// `umark doctor`. Permissions belong to umark.app, so only the running app
/// can check them: a shell or agent asking directly sees its own instead.
enum Setup {
    enum State: String, Codable {
        case ok
        case missing                     // not granted, denied, or not set up
        case notAsked = "not-asked"      // Automation: macOS hasn't asked you yet
        case notRunning = "not-running"  // Automation: checkable only while that app runs
        case info                        // nothing to check; read `fix`
    }

    struct Check: Codable, Identifiable {
        var id: String          // "hotkey", "accessibility", "automation:<bundle id>", "full-disk-access", …
        var name: String
        var state: State
        var required: Bool
        var purpose: String
        var fix: String         // what to do while it isn't ok
        var detail: String? = nil   // extra facts when ok (rclone: path and remotes)
    }

    struct Report: Codable {
        var version: String
        var app: String
        var pid: Int32
        var checked: Date
        var ready: Bool         // every required check is ok
        var store: String
        var checks: [Check]
        var request: String? = nil  // the `umark doctor` request this answers
    }

    static let statusFile = Config.home.appendingPathComponent("Library/Application Support/umark/status.json")
    static let doctorNotification = Notification.Name("com.grynn.umark.doctor")
    static let settingsNotification = Notification.Name("com.grynn.umark.settings")
    /// `umark capture --app`: the running app captures with its own permissions.
    static let captureNotification = Notification.Name("com.grynn.umark.capture")
    static let captureFile = Config.home.appendingPathComponent("Library/Application Support/umark/capture.json")

    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev" }

    enum Pane: String {
        case accessibility = "Privacy_Accessibility", automation = "Privacy_Automation", fullDisk = "Privacy_AllFiles"
        var url: URL { URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)")! }
    }

    /// Apps umark scripts, and what for. Only installed ones are checked.
    static let scripted: [(id: String, name: String, purpose: String)] = [
        ("com.apple.finder", "Finder", "link the selected file or folder"),
        ("com.apple.Safari", "Safari", "link the current tab"),
        ("com.apple.Notes", "Notes", "link the selected note"),
        ("com.microsoft.Word", "Microsoft Word", "link the open document"),
        ("com.microsoft.Excel", "Microsoft Excel", "link the open workbook"),
        ("com.microsoft.Powerpoint", "Microsoft PowerPoint", "link the open presentation"),
        ("com.apple.systemevents", "System Events", "copy highlighted Roam blocks (sends ⌘C)"),
        ("com.google.Chrome", "Google Chrome", "page JavaScript: exact Gmail links, Roam blocks in tabs"),
        ("company.thebrowser.Browser", "Arc", "page JavaScript: exact Gmail links, Roam blocks in tabs"),
        ("com.microsoft.edgemac", "Microsoft Edge", "page JavaScript: exact Gmail links, Roam blocks in tabs"),
        ("com.brave.Browser", "Brave", "page JavaScript: exact Gmail links, Roam blocks in tabs"),
        ("com.vivaldi.Vivaldi", "Vivaldi", "page JavaScript: exact Gmail links, Roam blocks in tabs"),
    ]

    static func report(hotKey: OSStatus, rclone: Check, request: String? = nil) -> Report {
        var checks: [Check] = []
        checks.append(Check(
            id: "hotkey", name: "Hotkey ⌃H", state: hotKey == noErr ? .ok : .missing, required: true,
            purpose: "press ⌃H in any app to copy a link",
            fix: "Another app holds ⌃H. Free it there, then quit and reopen umark."
                + (installed("com.cogsciapps.hook") ? " Hookmark also uses ⌃H by default; change it in Hookmark's settings." : "")))
        let ax = accessibility()
        checks.append(Check(
            id: "accessibility", name: "Accessibility", state: ax ? .ok : .missing, required: true,
            purpose: "read the page in Chrome and web apps, the block in Roam, and other apps' documents",
            fix: AXIsProcessTrusted() && !ax
                ? "macOS lists umark as allowed, but its access isn't working (usually after an update). In System Settings › Privacy & Security › Accessibility, turn umark off and on again."
                : "System Settings › Privacy & Security › Accessibility: turn on umark."))
        for app in scripted where installed(app.id) {
            let state = automation(app.id)
            checks.append(Check(
                id: "automation:\(app.id)", name: app.name, state: state, required: false, purpose: app.purpose,
                fix: state == .missing ? "System Settings › Privacy & Security › Automation › umark: turn on \(app.name)."
                    : state == .notRunning ? "Unknown until \(app.name) runs. If you use it: menu-bar link icon › gear › Ask (starts it hidden)."
                    : "If you use \(app.name): menu-bar link icon › gear › Ask next to it; macOS asks once."))
        }
        checks.append(Check(
            id: "full-disk-access", name: "Full Disk Access", state: fullDiskAccess(), required: false,
            purpose: "Apple Notes links that open on every device (umark reads the note's iCloud id from Notes' database)",
            fix: "System Settings › Privacy & Security › Full Disk Access: add umark (drag it in from Finder) and turn it on."))
        checks.append(Check(
            id: "browser-javascript", name: "Browser JavaScript from Apple Events", state: .info, required: false,
            purpose: "exact links for emails checked in Gmail's list; Roam blocks in browser tabs",
            fix: "Chrome: View › Developer › Allow JavaScript from Apple Events. Safari: Develop › Allow JavaScript from Apple Events."))
        checks.append(rclone)
        return Report(version: version, app: Bundle.main.bundleURL.path, pid: getpid(), checked: Date(),
                      ready: checks.allSatisfy { !$0.required || $0.state == .ok }, store: Config.storeDir.path,
                      checks: checks, request: request)
    }

    /// Trusted *and* working: after an update macOS can keep reporting the app
    /// as trusted while every Accessibility call fails, until the switch is
    /// turned off and on. A real call is the only honest test.
    static func accessibility() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        var v: AnyObject?
        switch AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &v) {
        case .success, .noValue: return true
        default: return false
        }
    }

    static func installed(_ bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    /// Automation permission for one app. `ask` shows macOS's prompt if it
    /// hasn't been answered yet, and blocks until it is: never call that on main.
    static func automation(_ bundleID: String, ask: Bool = false) -> State {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        switch AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, ask) {
        case noErr: return .ok
        case -1744: return .notAsked     // errAEEventWouldRequireUserConsent
        case -600: return .notRunning    // procNotFound
        default: return .missing         // errAEEventNotPermitted (-1743)
        }
    }

    /// Notes' database sits in a folder macOS guards with Full Disk Access.
    static func fullDiskAccess() -> State {
        let fd = open(Notes.database.path, O_RDONLY)
        if fd >= 0 { close(fd); return .ok }
        return errno == ENOENT ? .info : .missing
    }

    /// Runs rclone, so slower than the rest: check it on demand, not on a timer.
    static func rclone() -> Check {
        var c = Check(id: "rclone", name: "rclone (cloud share links)", state: .missing, required: false,
                      purpose: "private OneDrive links, Google Drive links Drive for desktop has no id for, and Dropbox's Copy Share Link; without it they get umark:// links or the dropbox.com page",
                      fix: "brew install rclone, then rclone config to add a dropbox, onedrive or drive remote.")
        guard let path = Rclone.path else { return c }
        // Names and types only: `config dump` also holds tokens.
        let remotes = ((try? Rclone.config()) ?? [:])
            .compactMap { name, conf -> String? in
                guard let type = conf["type"] as? String, ["dropbox", "onedrive", "drive"].contains(type) else { return nil }
                return "\(type): \(name)"
            }.sorted()
        if remotes.isEmpty {
            c.fix = "rclone is at \(path) but has no dropbox, onedrive or drive remote: run rclone config."
        } else {
            c.state = .ok
            c.detail = "\(path) — \(remotes.joined(separator: ", ")). Tokens aren't checked here."
            c.fix = "If share links fail, the user runs: rclone config reconnect <remote>:"
        }
        return c
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    static func write(_ r: Report) {
        guard let data = try? encoder.encode(r) else { return }
        try? FileManager.default.createDirectory(at: statusFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: statusFile, options: .atomic)
    }

    static func read() -> Report? {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: statusFile)).flatMap { try? d.decode(Report.self, from: $0) }
    }
}

/// `umark doctor`: asks the running app for a fresh report and prints it.
/// Exit status: 0 ready, 1 something required is missing, 2 umark isn't running.
enum Doctor {
    /// Another umark process (the app), not this command.
    static var appRunning: Bool {
        let me = getpid()
        return NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.grynn.umark")
            .contains { $0.processIdentifier != me }
    }

    static func notRunning() -> Int32 {
        FileHandle.standardError.write(Data("umark isn't running. Start it with: open \"\(appPath)\"\n".utf8))
        return 2
    }

    static func run(json: Bool) -> Int32 {
        guard appRunning else { return notRunning() }
        // The app echoes the nonce, so a report written for something else (the Settings timer) never counts.
        let nonce = UUID().uuidString
        DistributedNotificationCenter.default().postNotificationName(Setup.doctorNotification, object: nonce, deliverImmediately: true)
        var report: Setup.Report?
        for _ in 0..<80 {
            if let r = Setup.read(), r.request == nonce { report = r; break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard let report else {
            FileHandle.standardError.write(Data("umark didn't answer; is it the same version? Quit and reopen it.\n".utf8))
            return 2
        }
        if json {
            print(String(decoding: (try? Setup.encoder.encode(report)) ?? Data(), as: UTF8.self))
        } else {
            print("umark \(report.version)  \(report.app)  (pid \(report.pid))")
            print(report.ready ? "READY: everything required is granted." : "NOT READY: fix the required items marked MISSING.")
            for c in report.checks {
                let state = c.state == .ok ? "ok" : c.state.rawValue.uppercased()
                let name = c.required ? "\(c.name) (required)" : c.name
                print("\(state.padding(toLength: 12, withPad: " ", startingAt: 0)) \(name): \(c.purpose)")
                if let d = c.detail { print(String(repeating: " ", count: 13) + d) }
                if c.state != .ok { print(String(repeating: " ", count: 13) + "→ \(c.fix)") }
            }
            print("links: \(report.store)")
        }
        return report.ready ? 0 : 1
    }

    /// The .app this binary is in, else the usual install location.
    static var appPath: String {
        let b = Bundle.main.bundleURL
        return b.pathExtension == "app" ? b.path : Config.home.appendingPathComponent("Applications/umark.app").path
    }
}
