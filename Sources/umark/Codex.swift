import AppKit
import Carbon.HIToolbox

/// The unified ChatGPT desktop client and the standalone Codex app share a bundle ID.
enum Codex {
    static let bundleID = "com.openai.codex"

    static func capture(pid: pid_t, allowCopy: Bool) throws -> Captured {
        guard AXIsProcessTrusted() else { throw CaptureError("grant umark Accessibility to link from ChatGPT or Codex") }
        AX.enableWebAccessibility(pid)
        guard let window = AX.focusedWindow(pid) else { throw CaptureError.noWindow("ChatGPT or Codex") }
        let title = AX.string(window, kAXTitleAttribute) ?? ""

        func captured(_ url: String) -> Captured {
            let fallback = url.hasPrefix("codex:") ? "Codex chat" : "ChatGPT chat"
            return .web(url: url, title: title.isEmpty ? fallback : title)
        }

        func route(_ element: AXUIElement, _ attribute: String) -> String? {
            let value = AX.attr(element, attribute)
            guard let raw = (value as? URL)?.absoluteString ?? value as? String else { return nil }
            return link(for: raw) ?? ChatGPT.link(for: raw)
        }

        if let url = route(window, kAXDocumentAttribute) ?? route(window, "AXURL") { return captured(url) }
        // Asking for the focused element also wakes the lazy Electron web tree.
        _ = AX.element(AX.app(pid), kAXFocusedUIElementAttribute)
        var webArea: AXUIElement?
        for _ in 0..<8 {
            webArea = AX.find(window, maxDepth: 20, budget: 250) { AX.role($0) == "AXWebArea" }
            if webArea != nil { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard let area = webArea else { throw CaptureError("no chat open in ChatGPT or Codex") }
        if let url = route(area, "AXURL") { return captured(url) }
        let areaURL = AX.attr(area, "AXURL")
        let shell = (areaURL as? URL) ?? (areaURL as? String).flatMap(URL.init(string:))
        guard shell?.scheme == "app", shell?.host == "-" else { throw CaptureError("no chat open in ChatGPT or Codex") }
        // The selected ordinary chat is a link even when the renderer's URL is
        // just the app shell. A link in a message or an inactive row is unrelated.
        if let sidebar = AX.find(area, maxDepth: 15, budget: 250, prune: { AX.role($0) == "AXWebArea" },
                                 { AX.domID($0) == "app-shell-sidebar" }),
           let selected = AX.find(sidebar, maxDepth: 32, budget: 2500, {
               AX.role($0) == "AXLink" && AX.string($0, "AXARIACurrent") == "page"
                   && route($0, "AXURL") != nil
           }), let url = route(selected, "AXURL") {
            return captured(url)
        }

        guard allowCopy else { throw CaptureError("press ⌃H in the open ChatGPT or Codex chat to copy its link") }
        // Regular chats use a title dropdown. Codex threads have a separate
        // Chat actions menu. Plugin detail pages also handle Copy Deeplink, so
        // never send that command based solely on the shell URL or window title.
        if let url = ChatGPT.headerLink(in: window, pid: pid) { return captured(url) }
        guard let actions = AX.find(area, maxDepth: 25, budget: 600, prune: {
            AX.role($0) == "AXWebArea" || AX.domID($0) == "app-shell-sidebar" || AX.role($0) == "AXArticle"
        }, { node in
            guard ["AXPopUpButton", "AXMenuButton", "AXButton"].contains(AX.role(node) ?? ""),
                  AX.attr(node, kAXExpandedAttribute) is NSNumber else { return false }
            return [kAXTitleAttribute, kAXDescriptionAttribute].contains { AX.string(node, $0) == "Chat actions" }
        }) else { throw CaptureError("no chat open in ChatGPT or Codex") }
        return captured(try copyLink(pid: pid, window: window, title: title, actions: actions))
    }

    /// Keep the chat and remote host identity. Other route state, such as a
    /// selected file or a prompt, has no place in a conversation bookmark.
    static func link(for raw: String) -> String? {
        guard let route = URLComponents(string: raw), route.user == nil, route.password == nil,
              route.port == nil else { return nil }
        let path = route.percentEncodedPath.components(separatedBy: "/")
        let id: String
        switch (route.scheme?.lowercased(), route.host?.lowercased()) {
        case ("codex", "threads") where path.count == 2: id = path[1]
        case ("app", "-") where path.count == 3 && path[1] == "local": id = path[2]
        default: return nil
        }
        guard id.utf8.count == 36, UUID(uuidString: id) != nil else { return nil }
        var result = URLComponents()
        result.scheme = "codex"
        result.host = "threads"
        result.path = "/" + id
        let query = route.queryItems ?? []
        let hosts = query.filter { $0.name == "hostId" }
        guard hosts.count <= 1, hosts.isEmpty || hosts.first?.value?.isEmpty == false else { return nil }
        var items = hosts
        if query.contains(URLQueryItem(name: "threadAccess", value: "shared")) {
            items.append(URLQueryItem(name: "threadAccess", value: "shared"))
        }
        result.queryItems = items.isEmpty ? nil : items
        return result.string
    }

    private static func copyLink(pid: pid_t, window: AXUIElement, title: String, actions: AXUIElement) throws -> String {
        func sameChatWindow() -> Bool {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                && AX.focusedWindow(pid).map { CFEqual(window, $0) } == true
                && (AX.string(window, kAXTitleAttribute) ?? "") == title
        }
        guard sameChatWindow(), Input.modifiersReleased() else {
            throw CaptureError("release the shortcut with the chat in front, then press ⌃H again")
        }
        let pb = NSPasteboard.general
        let before = pb.changeCount
        let saved = Input.PasteboardSnapshot(pb)
        guard sameChatWindow(), pb.changeCount == before else { throw CaptureError("chat capture interrupted") }

        // With a custom keymap the default chord may invoke a different action.
        // Let the app resolve its own bindings by using the named menu action.
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        if FileManager.default.fileExists(atPath: home.appendingPathComponent("keybindings.json").path) {
            try pressCopyMenu(actions, pid: pid, stillInWindow: sameChatWindow)
        } else {
            // The native menu accelerator works even when its menu item is hidden.
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_L), keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_L), keyDown: false)
            else { throw CaptureError("could not invoke Copy Deeplink in Codex") }
            down.flags = [.maskCommand, .maskAlternate]
            up.flags = down.flags
            down.postToPid(pid)
            up.postToPid(pid)
        }

        for _ in 0..<60 {
            Thread.sleep(forTimeInterval: 0.025)
            let change = pb.changeCount
            guard change != before, let raw = pb.string(forType: .string),
                  URLComponents(string: raw)?.scheme?.lowercased() == "codex" else { continue }
            guard pb.changeCount == change, sameChatWindow() else { throw CaptureError("chat capture interrupted") }
            saved.restore(pb)
            guard let url = link(for: raw) else { throw CaptureError("this Codex view has no chat link") }
            return url
        }
        throw CaptureError("Codex did not return a chat link")
    }

    private static func pressCopyMenu(_ trigger: AXUIElement, pid: pid_t, stillInWindow: () -> Bool) throws {
        func press(_ item: AXUIElement) -> Bool {
            stillInWindow() && AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
        }
        func expanded() -> Bool { (AX.attr(trigger, kAXExpandedAttribute) as? NSNumber)?.boolValue == true }
        let wasOpen = expanded()
        guard wasOpen || press(trigger) else { throw CaptureError("could not open Chat actions in Codex") }
        defer { if !wasOpen && expanded() { _ = press(trigger) } }

        var openedCopy = false
        for _ in 0..<16 {
            guard stillInWindow() else { throw CaptureError("chat capture interrupted") }
            if let focus = AX.element(AX.app(pid), kAXFocusedUIElementAttribute),
               let menu = AX.ancestor(focus, { AX.role($0) == "AXMenu" }) {
                func item(_ label: String) -> AXUIElement? {
                    AX.find(menu, maxDepth: 8, budget: 120) { node in
                        AX.role(node) == "AXMenuItem" && [kAXTitleAttribute, kAXDescriptionAttribute]
                            .contains { AX.string(node, $0) == label }
                    }
                }
                if let link = item("Copy deeplink"), press(link) { return }
                if !openedCopy, let submenu = item("Copy") { openedCopy = press(submenu) }
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        throw CaptureError("could not find Copy deeplink in Chat actions")
    }
}
