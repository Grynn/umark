import AppKit

/// Telegram Desktop (tdesktop): the message under the pointer, else the chat,
/// as a tg:// link that opens it in Telegram.
///
/// tdesktop's accessibility tree names the chat (the window title) and lists
/// the messages, but shows no message ids or usernames. Telegram itself has
/// them: umark right-clicks the message, presses "Copy Post Link" (channels)
/// or "Copy Message Link" (groups) in the menu, reads the t.me link off the
/// clipboard and puts the clipboard back. Private chats and basic groups have
/// no links, so those are bookmarked by name.
enum Telegram {
    static let bundleID = "com.tdesktop.Telegram"
    static let linkItems: Set<String> = ["Copy Post Link", "Copy Message Link"]

    static func capture(pid: pid_t) throws -> Captured {
        // Untrusted, every AX call fails, which would read as "no chat open".
        guard AXIsProcessTrusted() else { throw CaptureError("grant umark Accessibility to link from Telegram") }
        // Menus are windows too (AXDialog), so pick the one holding the chat.
        func messagesList(_ w: AXUIElement) -> AXUIElement? {
            AX.children(w).first { AX.role($0) == "AXList" && AX.string($0, kAXTitleAttribute) == "Messages" }
        }
        let windows = [AX.focusedWindow(pid)].compactMap { $0 } + (AX.attr(AX.app(pid), kAXWindowsAttribute) as? [AXUIElement] ?? [])
        guard let window = windows.first(where: { AX.string($0, kAXSubroleAttribute) != "AXDialog" && messagesList($0) != nil }),
              let list = messagesList(window) else { throw CaptureError("open a chat in Telegram first") }
        let chat = chatName(AX.string(window, kAXTitleAttribute) ?? "")
        let messages = AX.children(list)

        // A menu already open would be read as ours: close it first.
        if !dialogs(pid).isEmpty {
            closeMenu()
            for _ in 0..<12 where !dialogs(pid).isEmpty { Thread.sleep(forTimeInterval: 0.025) }
            guard dialogs(pid).isEmpty else { throw CaptureError("close Telegram's open menu, then press ⌃H again") }
        }

        // The message under the pointer; else the chat, through the last message that is really on screen.
        // Qt keeps scrolled-away messages at frames outside the view, so check what is at each point.
        let viewport = Self.viewport(window, list: list)
        let pointer = Self.pointer()
        let hovered = viewport.contains(pointer)
            ? messages.first { AX.frame($0)?.contains(pointer) == true && hits(pointer, $0, list: list, pid: pid) } : nil
        /// The last message that is really on screen, and where to click it.
        func lastVisible(except skip: AXUIElement? = nil) -> (AXUIElement, CGPoint)? {
            for m in messages.reversed() where skip.map({ !CFEqual($0, m) }) ?? true {
                guard let f = AX.frame(m)?.intersection(viewport), f.height >= 16 else { continue }
                let mid = CGPoint(x: f.midX, y: f.midY)
                if hits(mid, m, list: list, pid: pid) { return (m, mid) }
            }
            return nil
        }
        // Telegram gives no id or username here, so a chat without links is bookmarked by name.
        let byName = Captured.web(url: chatURL(chat), title: chat, note: "Telegram has no link for this chat; the bookmark opens Telegram and searches for it")
        let retry = CaptureError("couldn't read Telegram's menu for \(chat); press ⌃H again")
        guard !messages.isEmpty else { return byName }

        func chatLink(except skip: AXUIElement? = nil) throws -> Captured {
            guard let (_, click) = lastVisible(except: skip) else { throw retry }
            switch copyLink(pid: pid, at: click, pointerBack: pointer) {
            case .copied(let s):
                guard let link = TelegramLink(s) else { throw retry }
                return .web(url: link.chatTG ?? link.tg, title: chat)
            case .noLinkItem: return byName
            case .failed: throw retry
            }
        }
        guard let hovered else { return try chatLink() }
        switch copyLink(pid: pid, at: pointer, pointerBack: nil) {
        case .copied(let s):
            guard let link = TelegramLink(s) else { throw retry }
            let text = messageText(AX.string(hovered, kAXTitleAttribute) ?? "")
            return .web(url: link.tg, title: text.isEmpty ? chat : "\(chat) › \(text)")
        case .noLinkItem:
            // A service message or date has no link even when the chat does: ask another message.
            return try chatLink(except: hovered)
        case .failed:
            throw retry
        }
    }

    /// umark://telegram?chat=<name>, for chats Telegram has no link for.
    static func chatURL(_ name: String) -> String {
        var c = URLComponents()
        c.scheme = "umark"
        c.host = "telegram"
        c.queryItems = [URLQueryItem(name: "chat", value: name)]
        // Parentheses would end a Markdown link early.
        c.percentEncodedQuery = c.percentEncodedQuery?
            .replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        return c.url!.absoluteString
    }

    /// Opens a umark://telegram link: Telegram in front, with the chat's name in
    /// its search field. Throws (with the name) if the field can't be filled.
    static func show(_ url: URL) throws {
        guard let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "chat" })?.value else { throw CaptureError("no chat name") }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw CaptureError("open Telegram and search for \(name)")
        }
        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
        // Up to 5 s: a cold start takes a while to show its window.
        for _ in 0..<25 {
            Thread.sleep(forTimeInterval: 0.2)
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier else { continue }
            let windows = [AX.focusedWindow(pid)].compactMap { $0 } + (AX.attr(AX.app(pid), kAXWindowsAttribute) as? [AXUIElement] ?? [])
            guard let window = windows.first(where: { AX.string($0, kAXSubroleAttribute) != "AXDialog" }),
                  let field = AX.find(window, maxDepth: 6, budget: 400, prune: { AX.role($0) == "AXList" }, {
                      AX.string($0, kAXTitleAttribute) == "Search" && AX.role($0) != "AXButton" }) else { continue }
            if AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success,
               AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, name as CFString) == .success { return }
        }
        throw CaptureError("search Telegram for \(name)")
    }

    enum CopyResult { case copied(String), noLinkItem, failed }

    /// Right-clicks at `p`, presses the menu's link item, and returns what it
    /// copied. The clipboard is put back; the pointer too, if `pointerBack` is set.
    /// `.noLinkItem` means the menu is complete and has no link; anything that
    /// merely went wrong is `.failed`, so the caller doesn't conclude "no link".
    static func copyLink(pid: pid_t, at p: CGPoint, pointerBack: CGPoint?) -> CopyResult {
        guard Input.modifiersReleased() else { return .failed }
        let pb = NSPasteboard.general
        let saved = Input.PasteboardSnapshot(pb)
        let before = pb.changeCount
        defer {
            if let back = pointerBack {
                CGWarpMouseCursorPosition(back)
                CGAssociateMouseAndMouseCursorPosition(1)   // warping freezes the mouse briefly otherwise
            }
        }

        let src = CGEventSource(stateID: .hidSystemState)
        for type in [CGEventType.rightMouseDown, .rightMouseUp] {
            let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .right)
            e?.flags = []
            e?.post(tap: .cghidEventTap)
        }
        // The menu is a separate window (AXDialog); its items arrive a moment after the window.
        var item: AXUIElement?
        var opened = false, complete = false
        var count = 0
        for _ in 0..<80 {
            let menus = dialogs(pid)
            opened = opened || !menus.isEmpty
            let items = menus.flatMap { AX.children($0).filter { AX.role($0) == "AXMenuItem" } }
            item = items.first { linkItems.contains(AX.string($0, kAXTitleAttribute) ?? "") }
            if item != nil { break }
            if !items.isEmpty && items.count == count { complete = true; break }   // same items twice: fully built
            count = items.count
            Thread.sleep(forTimeInterval: 0.025)
        }
        func dismiss() {
            closeMenu()
            for _ in 0..<12 where !dialogs(pid).isEmpty { Thread.sleep(forTimeInterval: 0.025) }
        }
        guard let item else {
            if opened { dismiss() }
            return complete ? .noLinkItem : .failed
        }
        guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
            dismiss()
            return .failed
        }
        for _ in 0..<40 where pb.changeCount == before { Thread.sleep(forTimeInterval: 0.025) }
        guard pb.changeCount != before else {
            if !dialogs(pid).isEmpty { dismiss() }
            return .failed
        }
        let copied = pb.string(forType: .string)
        saved.restore(pb)
        return copied.map(CopyResult.copied) ?? .failed
    }

    /// tdesktop's popup menus.
    private static func dialogs(_ pid: pid_t) -> [AXUIElement] {
        (AX.attr(AX.app(pid), kAXWindowsAttribute) as? [AXUIElement] ?? [])
            .filter { AX.string($0, kAXSubroleAttribute) == "AXDialog" }
    }

    /// Esc, posted directly: no System Events, so no extra permission.
    private static func closeMenu() {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 53, keyDown: down)
            e?.flags = []
            e?.post(tap: .cghidEventTap)
        }
    }

    /// Whether a click at `p` lands on `message` in Telegram (not on the composer, a bar, or another app).
    private static func hits(_ p: CGPoint, _ message: AXUIElement, list: AXUIElement, pid: pid_t) -> Bool {
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &el) == .success,
              let el else { return false }
        var owner: pid_t = 0
        AXUIElementGetPid(el, &owner)
        guard owner == pid else { return false }
        if AX.ancestor(el, { CFEqual($0, message) }) != nil { return true }
        // Some Qt builds answer with the list itself; the frame test already placed the point in the message.
        return CFEqual(el, list)
    }

    /// The pointer in the top-left global space AX and CGEvent use.
    private static func pointer() -> CGPoint {
        let m = NSEvent.mouseLocation
        return CGPoint(x: m.x, y: (NSScreen.screens.first?.frame.height ?? 0) - m.y)
    }

    /// Where messages show: the window between its header and the composer (channels have none), within the list.
    private static func viewport(_ window: AXUIElement, list: AXUIElement) -> CGRect {
        guard var r = AX.frame(window) else { return .zero }
        r.origin.y += 56
        r.size.height -= 56
        if let composer = AX.find(window, maxDepth: 6, budget: 400, prune: { AX.role($0) == "AXList" }, {
            AX.string($0, kAXTitleAttribute) == "Write a message..." }), let c = AX.frame(composer) {
            r.size.height = max(0, c.minY - 8 - r.minY)
        }
        return r.intersection(AX.frame(list) ?? r)
    }

    /// "(193) ‎⁨MediaNama⁩ – (733)" -> "MediaNama": drop bidi marks and unread counts.
    static func chatName(_ title: String) -> String {
        let marks = CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}")
        var s = String(String.UnicodeScalarView(title.unicodeScalars.filter { !marks.contains($0) }))
        s = s.replacingOccurrences(of: #"^\(\d+\)\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+[–-]\s+\(\d+\)$"#, with: "", options: .regularExpression)
        s = s.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Telegram" : s
    }

    /// A message's AX title is its lines: "Seen", "Me" or the sender, a media
    /// line ("Photo, 1280×857"), "In reply to …", the text, "Received at 5:58 PM".
    /// Returns the first line of the text, shortened.
    static func messageText(_ title: String) -> String {
        var lines = title.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.first == "Seen" { lines.removeFirst() }
        if !lines.isEmpty { lines.removeFirst() }   // sender ("Me" for your own)
        let noise = #"^((Photo|Video|File|Voice message|Video message|Sticker|GIF|Album)(,.*)?|In reply to .*|(Received|Sent) at .*|edited|Seen)$"#
        guard let line = lines.first(where: { !$0.isEmpty && $0.range(of: noise, options: .regularExpression) == nil }) else { return "" }
        return line.count > 80 ? String(line.prefix(79)) + "…" : line
    }
}

/// A t.me message link as tg:// links: the message, and its chat when it has a public one.
///   t.me/name/12, t.me/name/5/12 (topic 5)  ->  tg://resolve?domain=name&post=12[&thread=5]
///   t.me/c/123/12, t.me/c/123/5/12          ->  tg://privatepost?channel=123&post=12[&thread=5]
struct TelegramLink {
    let tg: String
    let chatTG: String?   // nil for private chats: tg:// has no link to one without a message

    init?(_ s: String) {
        guard let u = URLComponents(string: s.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = u.host?.lowercased(), ["t.me", "telegram.me"].contains(host) else { return nil }
        let parts = u.path.split(separator: "/").map(String.init)
        func numeric(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy(\.isNumber) }
        if parts.first == "c", (3...4).contains(parts.count), parts.dropFirst().allSatisfy(numeric) {
            var q = "channel=\(parts[1])&post=\(parts.last!)"
            if parts.count == 4 { q += "&thread=\(parts[2])" }
            tg = "tg://privatepost?" + q + Self.extras(u, q)
            chatTG = nil
        } else if (2...3).contains(parts.count), parts.dropFirst().allSatisfy(numeric),
                  parts[0].range(of: #"^[A-Za-z][A-Za-z0-9_]{3,}$"#, options: .regularExpression) != nil {
            var q = "domain=\(parts[0])&post=\(parts.last!)"
            if parts.count == 3 { q += "&thread=\(parts[1])" }
            tg = "tg://resolve?" + q + Self.extras(u, q)
            chatTG = "tg://resolve?domain=\(parts[0])"
        } else {
            return nil
        }
    }

    /// ?comment= and ?thread= point at a reply inside the post; ?single (album) is dropped.
    private static func extras(_ u: URLComponents, _ q: String) -> String {
        (u.queryItems ?? []).compactMap { it -> String? in
            guard ["comment", "thread"].contains(it.name), !q.contains("&\(it.name)="),
                  let v = it.value, !v.isEmpty, v.allSatisfy(\.isNumber) else { return nil }
            return "&\(it.name)=\(v)"
        }.joined()
    }
}
