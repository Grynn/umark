import AppKit

enum ChatGPT {
    // The original native client. The newer ChatGPT app uses Codex's bundle ID.
    static let bundleID = "com.openai.chat"

    /// Both ordinary and project/GPT chats have the same private, account-scoped
    /// permalink. The unified desktop app serves those routes from its own origin.
    static func link(for url: String) -> String? {
        guard let u = URLComponents(string: url), u.user == nil, u.password == nil, u.port == nil,
              !u.percentEncodedPath.contains("//"),
              !(u.queryItems ?? []).contains(where: { $0.name == "temporary-chat" && $0.value != "false" })
        else { return nil }
        let parts = u.percentEncodedPath.split(separator: "/")
        let id: Substring
        switch (u.scheme?.lowercased(), u.host?.lowercased()) {
        case ("https", "chatgpt.com"), ("https", "chat.openai.com"), ("app", "-"):
            if parts.count == 2 && parts[0] == "c" {
                id = parts[1]
            } else if parts.count == 4 && parts[0] == "g" && parts[1].hasPrefix("g-") && parts[2] == "c" {
                id = parts[3]
            } else {
                return nil
            }
        case ("chatgpt", "c") where parts.count == 1:
            id = parts[0]
        default:
            return nil
        }
        guard id.utf8.count == 36, UUID(uuidString: String(id)) != nil else { return nil }
        return "https://chatgpt.com/c/\(id)"
    }

    static func capture(pid: pid_t) throws -> Captured {
        guard AXIsProcessTrusted() else { throw CaptureError("grant umark Accessibility to link from ChatGPT") }
        guard let window = AX.focusedWindow(pid) else { throw CaptureError.noWindow("ChatGPT") }
        // Window metadata identifies this chat even when several windows are open.
        // A global last-selected conversation can belong to a different window.
        for attr in [kAXDocumentAttribute, "AXURL"] {
            let value = AX.attr(window, attr)
            if let raw = (value as? URL)?.absoluteString ?? value as? String,
               let url = link(for: raw) {
                let title = AX.string(window, kAXTitleAttribute) ?? ""
                return .web(url: url, title: title.isEmpty ? "ChatGPT conversation" : title)
            }
        }
        throw CaptureError("ChatGPT Classic didn’t expose a link for this window")
    }

    /// The unified app can keep its web area at index.html for the entire session.
    /// Its chat-title dropdown contains an ordinary link labelled "Open on chatgpt.com".
    static func headerLink(in window: AXUIElement, pid: pid_t) -> String? {
        guard let title = AX.string(window, kAXTitleAttribute), !title.isEmpty else { return nil }
        func stillInWindow() -> Bool {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                && AX.focusedWindow(pid).map { CFEqual($0, window) } == true
                && AX.string(window, kAXTitleAttribute) == title
        }
        guard stillInWindow(),
              let shell = AX.find(window, maxDepth: 15, budget: 100, prune: { AX.role($0) == "AXWebArea" }, {
                  guard AX.role($0) == "AXWebArea", let url = AX.attr($0, "AXURL") as? URL else { return false }
                  return url.scheme == "app" && url.host == "-"
              }) else { return nil }
        // The title bar and its menu sit outside the sidebar and chat messages.
        // A long history must not consume the search budget before we reach them.
        func prune(_ node: AXUIElement) -> Bool {
            ["AXWebArea", "AXArticle"].contains(AX.role(node) ?? "") || AX.domID(node) == "app-shell-sidebar"
        }
        guard let trigger = AX.find(shell, maxDepth: 16, budget: 420, prune: prune, { node in
            guard ["AXPopUpButton", "AXButton", "AXMenuButton"].contains(AX.role(node) ?? ""),
                  AX.attr(node, kAXExpandedAttribute) is NSNumber else { return false }
            let classes = AX.classes(node)
            guard classes.contains("conversation-header-control"), classes.contains("px-conversation-title-inline")
            else { return false }
            return [kAXTitleAttribute, kAXDescriptionAttribute].contains { AX.string(node, $0) == title }
        }) else { return nil }

        func expanded() -> Bool { (AX.attr(trigger, kAXExpandedAttribute) as? NSNumber)?.boolValue == true }
        let alreadyOpen = expanded()
        if !alreadyOpen {
            guard stillInWindow(), AXUIElementPerformAction(trigger, kAXPressAction as CFString) == .success
            else { return nil }
        }
        defer {
            if !alreadyOpen && stillInWindow() && expanded() {
                AXUIElementPerformAction(trigger, kAXPressAction as CFString)
            }
        }
        for _ in 0..<8 {
            guard stillInWindow() else { return nil }
            let focus = AX.element(AX.app(pid), kAXFocusedUIElementAttribute)
            let menu = focus.flatMap { AX.ancestor($0, { AX.role($0) == "AXMenu" }) }
                ?? (expanded() ? AX.find(shell, maxDepth: 18, budget: 700, prune: prune, { AX.role($0) == "AXMenu" }) : nil)
            if let menu, expanded(), let anchor = AX.find(menu, maxDepth: 6, budget: 130, { item in
                ["AXMenuItem", "AXLink"].contains(AX.role(item) ?? "")
                    && [kAXTitleAttribute, kAXDescriptionAttribute].contains { AX.string(item, $0) == "Open on chatgpt.com" }
            }) {
                if let url = AX.attr(anchor, "AXURL") as? URL, let chat = link(for: url.absoluteString) { return chat }
                return copyAddress(of: anchor, in: menu, pid: pid, stillInWindow: stillInWindow)
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        return nil
    }

    /// Chromium can hide an anchor's AXURL when its ARIA role is menuitem. The
    /// shell's native context menu can still copy that anchor's href as a bookmark.
    private static func copyAddress(of anchor: AXUIElement, in dropdown: AXUIElement,
                                    pid: pid_t, stillInWindow: () -> Bool) -> String? {
        let app = AX.app(pid)
        func nativeMenu() -> AXUIElement? {
            if let menu = AX.children(app).first(where: { AX.role($0) == "AXMenu" }) { return menu }
            if let window = AX.focusedWindow(pid),
               let menu = AX.children(window).first(where: { AX.role($0) == "AXMenu" }) { return menu }
            guard let focus = AX.element(app, kAXFocusedUIElementAttribute),
                  let menu = AX.ancestor(focus, { AX.role($0) == "AXMenu" }),
                  !CFEqual(menu, dropdown), AX.ancestor(menu, { AX.role($0) == "AXWebArea" }) == nil
            else { return nil }
            return menu
        }
        guard stillInWindow(), nativeMenu() == nil,
              AXUIElementPerformAction(anchor, kAXShowMenuAction as CFString) == .success else { return nil }
        var context: AXUIElement?
        for _ in 0..<15 {
            context = nativeMenu()
            if context != nil || !stillInWindow() { break }
            Thread.sleep(forTimeInterval: 0.04)
        }
        guard let context else { return nil }
        defer {
            if stillInWindow(), nativeMenu().map({ CFEqual(context, $0) }) == true {
                AXUIElementPerformAction(context, kAXCancelAction as CFString)
            }
        }
        // Copy Link is supplied by electron-context-menu on the main renderer.
        // Limit lookup to direct items of the newly opened native menu.
        guard let copy = AX.children(context).first(where: {
            guard AX.role($0) == "AXMenuItem", let name = AX.string($0, kAXTitleAttribute) else { return false }
            return name == "Copy Link" || name == "Copy Lin&k"
        }), stillInWindow() else { return nil }
        let pb = NSPasteboard.general
        let previous = pb.changeCount
        let saved = Input.PasteboardSnapshot(pb)
        guard pb.changeCount == previous, nativeMenu().map({ CFEqual(context, $0) }) == true,
              stillInWindow(), AXUIElementPerformAction(copy, kAXPressAction as CFString) == .success
        else { return nil }
        for _ in 0..<20 {
            let change = pb.changeCount
            if change != previous, let url = bookmarkLink(in: pb), change == pb.changeCount {
                saved.restore(pb)
                return stillInWindow() ? url : nil
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return nil
    }

    static func bookmarkLink(in pasteboard: NSPasteboard) -> String? {
        let value = pasteboard.string(forType: .URL) ?? pasteboard.string(forType: .string)
        return value.flatMap(link(for:))
    }
}
