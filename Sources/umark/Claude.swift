import AppKit

/// The Claude desktop app: the open conversation. The app shows each one in a
/// claude.ai web area whose AXURL names it, so no scripting is needed.
enum Claude {
    static let bundleID = "com.anthropic.claudefordesktop"

    static func capture(pid: pid_t) throws -> Captured {
        AX.enableWebAccessibility(pid)
        guard let window = AX.focusedWindow(pid) else { throw CaptureError("Claude has no window") }
        // The tree is built lazily the first time it's requested.
        var area: AXUIElement?
        for _ in 0..<15 {
            area = conversationArea(in: window, pid: pid)
            if area != nil { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard let area, let url = (AX.attr(area, "AXURL") as? URL)?.absoluteString else {
            throw CaptureError("no conversation open in Claude (grant umark Accessibility if one is)")
        }
        let title = self.title(AX.string(area, kAXTitleAttribute) ?? "")
        return .web(url: link(for: url), title: title.isEmpty ? "Claude conversation" : title)
    }

    /// The app's own UI is a file:// page around one or more claude.ai pages
    /// (split view): take the one holding keyboard focus, else the largest.
    private static func conversationArea(in window: AXUIElement, pid: pid_t) -> AXUIElement? {
        func isConversation(_ e: AXUIElement) -> Bool {
            AX.role(e) == "AXWebArea" && (AX.attr(e, "AXURL") as? URL)?.host == "claude.ai"
        }
        var areas: [AXUIElement] = []
        _ = AX.find(window, maxDepth: 40, budget: 5000, prune: isConversation) {
            if isConversation($0) { areas.append($0) }
            return false
        }
        if let f = AX.element(AX.app(pid), kAXFocusedUIElementAttribute),
           let a = AX.ancestor(f, { e in areas.contains { CFEqual($0, e) } }) { return a }
        return areas.max { (AX.frame($0)?.height ?? 0) * (AX.frame($0)?.width ?? 0) < (AX.frame($1)?.height ?? 0) * (AX.frame($1)?.width ?? 0) }
    }

    /// The link that reopens a conversation. Chats and cloud sessions live on
    /// claude.ai, so their web link works anywhere; local Code and Cowork
    /// sessions live on this Mac and only the app can open them.
    static func link(for url: String) -> String {
        guard let u = URLComponents(string: url), u.host == "claude.ai" else { return url }
        let parts = u.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return url }
        switch parts[0] {
        case "epitaxy" where parts[1].hasPrefix("local_"):
            return "claude://code/continue?session=\(parts[1])"
        case "epitaxy" where parts[1].hasPrefix("session_"):
            return "https://claude.ai/code/\(parts[1])"
        case "cowork":
            return "claude://claude.ai/cowork/\(parts[1])"
        default:
            return url
        }
    }

    /// "Fix the build - Claude Code" -> "Fix the build"
    static func title(_ t: String) -> String {
        t.replacingOccurrences(of: #"\s+[-–—|]\s+Claude( Code)?$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
