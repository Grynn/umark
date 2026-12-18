import AppKit

// No arguments: run the menu-bar app. With a command: do it and exit.
// `roam` is what the Hookmark scripts in extras/hookmark/ call; `capture`
// does the same for the front (or named) app; `doctor` reports what the
// running app is allowed to do.
let usage = """
usage: umark doctor [--json]         permissions and setup of the running app (exit 0 ready, 1 not, 2 not running/no answer)
       umark settings                bring the running app's Settings window to the front (exit 2 if not running)
       umark capture [bundle-id]     print the link ⌃H would make for the front (or named) app
       umark capture --app <bundle-id>   the same, done by the running app with its permissions (nothing copied or logged)
       umark ax <bundle-id>          outline of that app's front window as the running app's Accessibility sees it
       umark roam                    print the link for the front Roam window
       umark link <path>             print the link for a file (cloud share link if possible)
       umark version
"""
// Homebrew links `umark` on the PATH to the executable inside umark.app.
// Started through that link, Bundle.main can't find the bundle (no Info.plist:
// version "dev", no bundle id for Sparkle or permissions), so run again from
// the real path.
if Bundle.main.bundleIdentifier == nil {
    var size = UInt32(PATH_MAX)
    var buf = [CChar](repeating: 0, count: Int(size))
    if _NSGetExecutablePath(&buf, &size) == 0, let real = realpath(buf, nil) {
        let path = String(cString: real)
        free(real)
        if path != String(cString: buf), path.hasSuffix(".app/Contents/MacOS/umark") {
            execv(path, ([path] + CommandLine.arguments.dropFirst()).map { strdup($0) } + [nil])
        }
    }
}

let args = CommandLine.arguments.dropFirst()
if let cmd = args.first {
    do {
        switch cmd {
        case "doctor":
            exit(Doctor.run(json: args.contains("--json")))
        case "settings":
            guard Doctor.appRunning else { exit(Doctor.notRunning()) }
            DistributedNotificationCenter.default().postNotificationName(Setup.settingsNotification, object: nil, deliverImmediately: true)
            exit(0)
        case "version", "--version", "-v":
            print(Setup.version)
            exit(0)
        case "help", "--help", "-h":
            print(usage)
            exit(0)
        case "link" where args.count > 1:
            let path = URL(fileURLWithPath: args[args.startIndex + 1]).standardizedFileURL.path
            let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first!
            let c = Captured.file(path: path, title: FileManager.default.displayName(atPath: path))
            let link = Linker.make(c, app: finder, store: Store(dir: Config.storeDir)) { _ in }
            print(link.markdown)
            if let n = link.note { FileHandle.standardError.write(Data("note: \(n)\n".utf8)) }
            exit(0)
        case "capture" where args.dropFirst().first == "--app" && args.count > 2,
             "ax" where args.count > 1:
            guard Doctor.appRunning else { exit(Doctor.notRunning()) }
            let nonce = UUID().uuidString
            let target = cmd == "ax" ? "ax " + args[args.startIndex + 1] : args[args.startIndex + 2]
            DistributedNotificationCenter.default().postNotificationName(
                Setup.captureNotification, object: nonce + " " + target, deliverImmediately: true)
            for _ in 0..<200 {
                if let d = try? Data(contentsOf: Setup.captureFile),
                   let r = try? JSONSerialization.jsonObject(with: d) as? [String: String], r["request"] == nonce {
                    if let e = r["error"] { throw CaptureError(e) }
                    print(r["markdown"] ?? "")
                    if let n = r["note"] { FileHandle.standardError.write(Data("note: \(n)\n".utf8)) }
                    exit(0)
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            FileHandle.standardError.write(Data("umark didn't answer; is it the same version? Quit and reopen it.\n".utf8))
            exit(2)
        case "roam", "capture":
            let app = cmd == "roam"
                ? NSRunningApplication.runningApplications(withBundleIdentifier: Roam.bundleID).first
                : args.count > 1
                    ? NSRunningApplication.runningApplications(withBundleIdentifier: args[args.startIndex + 1])
                        .min { ($0.activationPolicy == .regular ? 0 : 1) < ($1.activationPolicy == .regular ? 0 : 1) }
                    : NSWorkspace.shared.frontmostApplication
            guard let app else { throw CaptureError("app not running") }
            let c = try Capture.front(app)
            let link = Linker.make(c, app: app, store: Store(dir: Config.storeDir)) { _ in }
            print(link.markdown)
            if let n = link.note { FileHandle.standardError.write(Data("note: \(n)\n".utf8)) }
            exit(0)
        default:
            FileHandle.standardError.write(Data((usage + "\n").utf8))
            exit(2)
        }
    } catch {
        FileHandle.standardError.write(Data("umark: \(error)\n".utf8))
        exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
// Never shown (no menu bar for an accessory app), but its key equivalents make
// ⌘W, ⌘C, ⌘V, ⌘A and ⌘Z work in Settings and the search field.
let edit = NSMenu(title: "Edit")
for (title, action, key) in [("Close", #selector(NSWindow.performClose(_:)), "w"), ("Undo", Selector(("undo:")), "z"),
                             ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                             ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")] {
    edit.addItem(NSMenuItem(title: title, action: action, keyEquivalent: key))
}
let mainMenu = NSMenu()
mainMenu.addItem(NSMenuItem(title: "Edit", action: nil, keyEquivalent: ""))
mainMenu.items[0].submenu = edit
app.mainMenu = mainMenu
app.run()
