import AppKit

// `umark roam` prints the front Roam window's page/block as a markdown link —
// used by the Hookmark script in hookmark/. `umark capture` does the same for
// whatever app is frontmost, or the named one (handy for testing). No args:
// run the menu-bar app.
let args = CommandLine.arguments.dropFirst()
if let cmd = args.first {
    do {
        if cmd == "link", args.count > 1 {   // umark link <path>: link a file directly
            let path = URL(fileURLWithPath: args[args.startIndex + 1]).standardizedFileURL.path
            let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first!
            let c = Captured.file(path: path, title: FileManager.default.displayName(atPath: path))
            let link = Linker.make(c, app: finder, store: Store(dir: Config.storeDir)) { _ in }
            print(link.markdown)
            if let n = link.note { FileHandle.standardError.write(Data("note: \(n)\n".utf8)) }
            exit(0)
        }
        let app: NSRunningApplication?
        switch cmd {
        case "roam": app = NSRunningApplication.runningApplications(withBundleIdentifier: Roam.bundleID).first
        case "capture":
            app = args.count > 1
                ? NSRunningApplication.runningApplications(withBundleIdentifier: args[args.startIndex + 1]).first
                : NSWorkspace.shared.frontmostApplication
        default:
            FileHandle.standardError.write(Data("usage: umark roam | umark capture [bundle-id] | umark link <path>\n".utf8))
            exit(2)
        }
        guard let app else { throw CaptureError("app not running") }
        let c = try Capture.front(app)
        let link = Linker.make(c, app: app, store: Store(dir: Config.storeDir)) { _ in }
        print(link.markdown)
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("umark: \(error)\n".utf8))
        exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
