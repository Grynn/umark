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

    /// Depth-first search, bounded so a huge DOM can't stall the hotkey.
    static func find(_ root: AXUIElement, maxDepth: Int = 60, budget: Int = 20000,
                     _ match: (AXUIElement) -> Bool) -> AXUIElement? {
        var visited = 0
        func walk(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
            visited += 1
            if visited > budget || depth > maxDepth { return nil }
            if match(e) { return e }
            for c in children(e) { if let hit = walk(c, depth + 1) { return hit } }
            return nil
        }
        return walk(root, 0)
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
