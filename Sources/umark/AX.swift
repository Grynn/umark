import AppKit
import ApplicationServices

enum AX {
    static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    static func string(_ e: AXUIElement, _ name: String) -> String? { attr(e, name) as? String }

    static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = attr(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func children(_ e: AXUIElement) -> [AXUIElement] {
        attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    static func app(_ pid: pid_t) -> AXUIElement { AXUIElementCreateApplication(pid) }

    static func focusedWindow(_ pid: pid_t) -> AXUIElement? {
        element(app(pid), kAXFocusedWindowAttribute) ?? (attr(app(pid), kAXWindowsAttribute) as? [AXUIElement])?.first
    }

    /// Electron/Chromium apps only build their AX tree once someone asks.
    static func enableWebAccessibility(_ pid: pid_t) {
        AXUIElementSetAttributeValue(app(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// Chrome 159 dropped AXManualAccessibility (-25205, unsupported), so its
    /// page tree stayed unbuilt: windows showed only an AXGroup carrying the
    /// page's URL. AXEnhancedUserInterface, the switch screen readers flip,
    /// still makes Chrome build it, though the call itself reports -25208.
    /// It has to reach the browser process: an installed web app's shim
    /// ignores it. Both are set on both, for older Chromiums and Electron.
    static func enableChromiumAccessibility(_ pids: [pid_t]) {
        for pid in Set(pids) {
            AXUIElementSetAttributeValue(app(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(app(pid), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    /// The element nearest the top of `window` that carries an http(s) page
    /// URL. Chromium puts it on a plain AXGroup before the page tree exists.
    static func pageURLElement(in window: AXUIElement) -> AXUIElement? {
        find(window, maxDepth: 4, budget: 400) {
            ["http", "https"].contains(((attr($0, "AXURL") as? URL)?.scheme ?? "").lowercased())
        }
    }

    /// Depth-first search, bounded so a huge DOM can't stall the hotkey.
    /// `prune` stops the walk going below a node that didn't match.
    static func find(_ root: AXUIElement, maxDepth: Int = 60, budget: Int = 20000,
                     prune: (AXUIElement) -> Bool = { _ in false },
                     _ match: (AXUIElement) -> Bool) -> AXUIElement? {
        var visited = 0
        func walk(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
            visited += 1
            if visited > budget || depth > maxDepth { return nil }
            if match(e) { return e }
            if depth > 0 && prune(e) { return nil }
            for c in children(e) { if let hit = walk(c, depth + 1) { return hit } }
            return nil
        }
        return walk(root, 0)
    }

    /// The page in a browser window. Web pages (http/https/file) beat browser
    /// UI drawn as web content (Vivaldi's whole UI, DevTools, chrome:// side
    /// panels); among those, the one holding keyboard focus (split view,
    /// docked DevTools), then the largest.
    static func webArea(in window: AXUIElement) -> AXUIElement? {
        func isPage(_ e: AXUIElement) -> Bool {
            ["http", "https", "file"].contains(((attr(e, "AXURL") as? URL)?.scheme ?? "").lowercased())
        }
        var areas: [AXUIElement] = []
        // Descend through UI web areas, but not into a page's own iframes.
        _ = find(window, maxDepth: 60, budget: 8000, prune: { role($0) == "AXWebArea" && isPage($0) }) {
            if role($0) == "AXWebArea" { areas.append($0) }
            return false
        }
        let pages = areas.filter(isPage)
        let pool = pages.isEmpty ? areas : pages
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        if let f = element(app(pid), kAXFocusedUIElementAttribute),
           let a = ancestor(f, { e in pool.contains { CFEqual($0, e) } }) { return a }
        func size(_ e: AXUIElement) -> CGFloat {
            var s = CGSize.zero
            if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &s) }
            return s.width * s.height
        }
        return pool.max { size($0) < size($1) }
    }

    /// Text selected in a web page, without needing page JavaScript.
    static func selectedText(_ webArea: AXUIElement) -> String? {
        guard let range = attr(webArea, "AXSelectedTextMarkerRange") else { return nil }
        var v: AnyObject?
        guard AXUIElementCopyParameterizedAttributeValue(webArea, "AXStringForTextMarkerRange" as CFString, range, &v) == .success
        else { return nil }
        return v as? String
    }

    static func ancestor(_ e: AXUIElement, _ match: (AXUIElement) -> Bool) -> AXUIElement? {
        var cur: AXUIElement? = e
        while let c = cur {
            if match(c) { return c }
            cur = element(c, kAXParentAttribute)
        }
        return nil
    }

    static func role(_ e: AXUIElement) -> String? { string(e, kAXRoleAttribute) }

    /// An indented outline of the tree under `root` (role, title, identifier, description, value, URL,
    /// and whether it can be pressed or set), for
    /// `umark ax`: what an app really exposes when a capture finds nothing.
    static func outline(_ root: AXUIElement, maxDepth: Int = 14, limit: Int = 400) -> String {
        var lines: [String] = []
        func walk(_ e: AXUIElement, _ d: Int) {
            guard lines.count < limit, d <= maxDepth else { return }
            var line = String(repeating: "  ", count: d) + (role(e) ?? "?")
            if let t = string(e, kAXTitleAttribute), !t.isEmpty { line += " \"" + t.prefix(60) + "\"" }
            // Catalyst apps (WhatsApp) leave titles empty and use these instead.
            if let i = string(e, "AXIdentifier"), !i.isEmpty { line += " #" + i.prefix(60) }
            if let t = string(e, kAXDescriptionAttribute), !t.isEmpty { line += " desc=\"" + t.prefix(60) + "\"" }
            if let t = string(e, kAXValueAttribute), !t.isEmpty { line += " value=\"" + t.prefix(60) + "\"" }
            if let u = attr(e, "AXURL") as? URL { line += " <" + u.absoluteString.prefix(80) + ">" }
            var names: CFArray?
            if AXUIElementCopyActionNames(e, &names) == .success, let n = names as? [String], n.contains(kAXPressAction) { line += " [press]" }
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue { line += " [set]" }
            lines.append(line)
            children(e).forEach { walk($0, d + 1) }
        }
        walk(root, 0)
        return lines.joined(separator: "\n")
    }
    static func classes(_ e: AXUIElement) -> [String] { attr(e, "AXDOMClassList") as? [String] ?? [] }
    static func domID(_ e: AXUIElement) -> String? { string(e, "AXDOMIdentifier") }
}

enum Script {
    /// NSAppleScript isn't thread-safe; every call goes through one queue.
    static let queue = DispatchQueue(label: "umark.applescript")

    /// Runs on the caller's thread; callers are already on `queue`.
    static func run(_ source: String) throws -> String {
        var err: NSDictionary?
        guard let s = NSAppleScript(source: source) else { throw CaptureError("could not compile script") }
        let out = s.executeAndReturnError(&err)
        if let err {
            let msg = err[NSAppleScript.errorMessage] as? String ?? "\(err)"
            throw CaptureError(msg)
        }
        return out.stringValue ?? ""
    }

    /// AppleScript list of strings -> [String]
    static func runList(_ source: String) throws -> [String] {
        var err: NSDictionary?
        guard let s = NSAppleScript(source: source) else { throw CaptureError("could not compile script") }
        let out = s.executeAndReturnError(&err)
        if let err { throw CaptureError(err[NSAppleScript.errorMessage] as? String ?? "\(err)") }
        if out.numberOfItems == 0 { return [out.stringValue ?? ""] }
        return (1...out.numberOfItems).map { out.atIndex($0)?.stringValue ?? "" }
    }

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

struct CaptureError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

/// What ⌃H needs when it has to act in the front app (Roam's ⌘C, Telegram's menu).
enum Input {
    /// ⌃H may still be held when the hotkey fires, and a modifier would change
    /// what a keystroke or click does. Waits up to 1 s; false if one is still down.
    static func modifiersReleased() -> Bool {
        let held: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
        func down() -> Bool { !CGEventSource.flagsState(.combinedSessionState).intersection(held).isEmpty }
        for _ in 0..<40 where down() { Thread.sleep(forTimeInterval: 0.025) }
        return !down()
    }

    /// The general pasteboard's contents, to put back after borrowing it.
    struct PasteboardSnapshot {
        private let items: [[(NSPasteboard.PasteboardType, Data)]]
        init(_ pb: NSPasteboard = .general) {
            items = (pb.pasteboardItems ?? []).map { item in
                item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
            }
        }
        func restore(_ pb: NSPasteboard = .general) {
            pb.clearContents()
            pb.writeObjects(items.map { pairs in
                let item = NSPasteboardItem()
                for (t, d) in pairs { item.setData(d, forType: t) }
                return item
            })
        }
    }
}

extension AX {
    /// Global frame, top-left origin (the same space as CGEvent locations).
    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &origin)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }
}

extension CaptureError {
    /// For "no window" failures: when Accessibility is quietly broken, every app
    /// looks windowless, so say what's really wrong.
    static func noWindow(_ app: String) -> CaptureError {
        Setup.accessibility() ? CaptureError("\(app) has no window")
            : CaptureError("umark's Accessibility access isn't working: turn umark off and on in System Settings › Privacy & Security › Accessibility")
    }
}
