import AppKit
import SQLite3

/// WhatsApp: the open chat.
///
/// A chat with a person gets WhatsApp's own link, whatsapp://send?phone=<number>,
/// which opens the chat on any Mac or phone with WhatsApp. Groups have no link
/// (an invite link lets people join, and only admins can make one), so they get
/// umark://whatsapp?group=<id>&chat=<name>, which umark opens by finding the chat
/// in WhatsApp's window.
///
/// Accessibility gives only the chat's name (the header button). Its number or
/// group id comes from WhatsApp's database, which needs Full Disk Access.
/// Messages have no links at all.
enum WhatsApp {
    static let bundleID = "net.whatsapp.WhatsApp"
    static let database = Config.home.appendingPathComponent("Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite")

    struct Chat: Equatable {
        let name: String
        let jid: String        // <number>@s.whatsapp.net, <opaque id>@lid, <id>@g.us, …
        let otherID: String?   // a person's other id: the number for a @lid chat

        var phone: String? {
            for id in [jid, otherID ?? ""] where id.hasSuffix("@s.whatsapp.net") {
                let n = id.prefix { $0 != "@" }
                if n.count >= 7, n.allSatisfy({ $0.isASCII && $0.isNumber }) { return String(n) }
            }
            return nil
        }
        var isGroup: Bool { jid.hasSuffix("@g.us") }
    }

    static func capture(pid: pid_t) throws -> Captured {
        guard let window = window(pid), let name = openChat(window) else { throw CaptureError("open a chat in WhatsApp first") }
        do {
            return link(name: name, chats: try chats())
        } catch {
            return .web(url: chatURL(name), title: name, note: "link by name: \(error)")
        }
    }

    /// The link for the chat called `name`. Two chats can share a name; then only the name is certain.
    static func link(name: String, chats: [Chat]) -> Captured {
        let named = chats.filter { $0.name == name }
        if named.count == 1, let chat = named.first {
            if let phone = chat.phone { return .web(url: "whatsapp://send?phone=\(phone)", title: name) }
            if chat.isGroup { return .web(url: chatURL(name, group: chat.jid), title: name) }
        }
        return .web(url: chatURL(name), title: name, note: named.count > 1
            ? "\(named.count) WhatsApp chats have this name; the bookmark searches for it"
            : "WhatsApp has no link for this chat; the bookmark searches for it")
    }

    static func chatURL(_ name: String, group: String? = nil) -> String {
        var c = URLComponents()
        c.scheme = "umark"
        c.host = "whatsapp"
        c.queryItems = (group.map { [URLQueryItem(name: "group", value: $0)] } ?? []) + [URLQueryItem(name: "chat", value: name)]
        // Parentheses would end a Markdown link early.
        c.percentEncodedQuery = c.percentEncodedQuery?
            .replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        return c.url!.absoluteString
    }

    /// What a umark://whatsapp link opens: the chat's name now (a group may have
    /// been renamed since), and whether that name belongs to one chat only.
    static func target(_ url: URL, chats: [Chat]) -> (name: String, unique: Bool)? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ n: String) -> String? { items.first { $0.name == n }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        let group = value("group")
        guard let name = chats.first(where: { $0.jid == group })?.name ?? value("chat") else { return nil }
        return (name, chats.filter { $0.name == name }.count == 1)
    }

    /// Opens a umark://whatsapp link: WhatsApp in front, showing the chat if it is
    /// in the visible list, else with its name in the search field. Runs on Script.queue.
    static func show(_ url: URL) throws {
        guard let (name, unique) = target(url, chats: (try? chats()) ?? []) else { throw CaptureError("no chat name") }
        let giveUp = CaptureError("search WhatsApp for \(name)")
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { throw giveUp }
        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
        var pressedChats = false, pressedRow = false, listSeen = 0
        // Up to 6 s: a cold start takes a while to show its window.
        for _ in 0..<30 {
            Thread.sleep(forTimeInterval: 0.2)
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier,
                  let window = window(pid) else { continue }
            if unique, openChat(window) == name { return }
            guard let list = element(window, "ChatListView_TableView") else {
                // Another section (Calls, Updates) is showing.
                if !pressedChats, let b = element(window, "SidebarButton_Chats") { pressedChats = press(b) }
                continue
            }
            listSeen += 1
            if unique, !pressedRow {
                let rows = AX.children(list).filter { isRow(AX.string($0, kAXDescriptionAttribute) ?? "", of: name) }
                if rows.count == 1, press(rows[0]) { pressedRow = true; continue }
            }
            // Give a pressed row, or a list still filling, a moment before searching.
            guard listSeen > 4 else { continue }
            // Only ever the search bar: the message box is a settable text area too.
            guard let bar = element(window, "TokenizedSearchBar_TextView") else { continue }
            if AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, name as CFString) == .success,
               plain(AX.string(bar, kAXValueAttribute) ?? "") == name { return }
            _ = press(bar)   // it becomes a text field once pressed
        }
        throw giveUp
    }

    /// A chat-list row reads "<name>" or "<name>, 3 unread messages".
    static func isRow(_ description: String, of name: String) -> Bool {
        let d = plain(description)
        guard d.hasPrefix(name) else { return false }
        let rest = d.dropFirst(name.count)
        return rest.isEmpty || rest.range(of: #"^, \d+ [^,]*$"#, options: .regularExpression) != nil
    }

    /// WhatsApp wraps names and numbers in invisible direction marks, not always the same ones.
    static func plain(_ s: String) -> String {
        let marks = CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}")
        return String(String.UnicodeScalarView(s.unicodeScalars.filter { !marks.contains($0) }))
            .replacingOccurrences(of: "\u{A0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - WhatsApp's window

    private static func window(_ pid: pid_t) -> AXUIElement? {
        AX.focusedWindow(pid) ?? (AX.attr(AX.app(pid), kAXWindowsAttribute) as? [AXUIElement])?.first
    }

    private static func openChat(_ window: AXUIElement) -> String? {
        element(window, "NavigationBar_HeaderViewButton")
            .flatMap { AX.string($0, kAXDescriptionAttribute) }.map(plain).flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func element(_ window: AXUIElement, _ id: String) -> AXUIElement? {
        // Rows and messages are many and never what is asked for.
        let lists: Set<String> = ["ChatListView_TableView", "ChatMessagesTableView"]
        return AX.find(window, maxDepth: 14, budget: 600,
                       prune: { lists.contains(AX.string($0, "AXIdentifier") ?? "") },
                       { AX.string($0, "AXIdentifier") == id })
    }

    private static func press(_ e: AXUIElement) -> Bool {
        AXUIElementPerformAction(e, kAXPressAction as CFString) == .success
    }

    // MARK: - WhatsApp's database

    /// Every chat's name and ids; no messages.
    static func chats(in file: URL = database) throws -> [Chat] {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        func failure() -> CaptureError {
            if let db, sqlite3_errcode(db) != SQLITE_CANTOPEN { return CaptureError("WhatsApp database: \(String(cString: sqlite3_errmsg(db)))") }
            return CaptureError("give umark Full Disk Access for exact WhatsApp links")
        }
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw failure() }
        sqlite3_busy_timeout(db, 1000)
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, """
            SELECT ZPARTNERNAME, ZCONTACTJID, ZCONTACTIDENTIFIER FROM ZWACHATSESSION
            WHERE ZREMOVED = 0 AND ZPARTNERNAME IS NOT NULL AND ZCONTACTJID IS NOT NULL
              AND ZCONTACTJID NOT LIKE '%status'
            """, -1, &st, nil) == SQLITE_OK else { throw failure() }   // %status: people's status updates, not chats
        defer { sqlite3_finalize(st) }
        func text(_ i: Int32) -> String? { sqlite3_column_text(st, i).map { String(cString: $0) } }
        var out: [Chat] = []
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_DONE { return out }
            guard rc == SQLITE_ROW else { throw failure() }
            out.append(Chat(name: plain(text(0) ?? ""), jid: text(1) ?? "", otherID: text(2)))
        }
    }
}
