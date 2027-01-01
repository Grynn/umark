import AppKit

/// What the front app is showing, before it becomes a Link.
enum Captured {
    case web(url: String, title: String, note: String? = nil)
    case roam(url: String, title: String)
    case file(path: String, title: String)
}

/// Must be called on Script.queue (AppleScript + AX can block).
enum Capture {
    static let safari: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]

    static func front(_ app: NSRunningApplication) throws -> Captured {
        let bid = app.bundleIdentifier ?? ""
        switch bid {
        case "com.apple.finder": return try finder()
        case Notes.bundleID: return try Notes.capture()
        case Telegram.bundleID: return try Telegram.capture(pid: app.processIdentifier)
        case WhatsApp.bundleID: return try WhatsApp.capture(pid: app.processIdentifier)
        case Claude.bundleID: return try Claude.capture(pid: app.processIdentifier)
        case Codex.bundleID: return try Codex.capture(pid: app.processIdentifier, allowCopy: app.isActive)
        case ChatGPT.bundleID: return try ChatGPT.capture(pid: app.processIdentifier)
        case Roam.bundleID:
            let r = Roam.link(try Roam.captureDesktop(pid: app.processIdentifier))
            return .roam(url: r.url, title: r.title)
        case "com.microsoft.Word": return try office(bid, doc: "active document")
        case "com.microsoft.Excel": return try excel()
        case "com.microsoft.Powerpoint": return try office(bid, doc: "active presentation")
        case _ where Chromium.browserBundleID(bid) != nil: return try chromium(app)
        case _ where safari.contains(bid): return try safari(app)
        default: return try generic(app)
        }
    }

    // MARK: Finder — like Hookmark: the single selected item, else the window's folder.

    static func finder() throws -> Captured {
        let path = try Script.run("""
        tell application "Finder"
            set sel to selection
            if (count of sel) = 1 then return POSIX path of (item 1 of sel as alias)
            if (count of Finder windows) > 0 then return POSIX path of (target of front Finder window as alias)
            return POSIX path of (desktop as alias)
        end tell
        """)
        let clean = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        return .file(path: clean, title: FileManager.default.displayName(atPath: clean))
    }

    // MARK: Office

    /// `full name` is a POSIX path, an HFS path, or (for OneDrive/SharePoint
    /// documents opened from the cloud) an https URL.
    static func office(_ bid: String, doc: String, extraTitle: String = "") throws -> Captured {
        let r = try Script.runList("""
        tell application id "\(bid)"
            set n to name of \(doc)
            set f to full name of \(doc)
            if f does not start with "http" and f does not start with "/" then set f to POSIX path of f
            return {n, f}
        end tell
        """)
        guard r.count == 2, !r[1].isEmpty else { throw CaptureError("no open document") }
        let title = r[0] + extraTitle
        if r[1].hasPrefix("http") { return .web(url: r[1], title: title) }
        return .file(path: r[1], title: title)
    }

    static func excel() throws -> Captured {
        let sheet = (try? Script.run(#"tell application id "com.microsoft.Excel" to get name of active sheet"#)) ?? ""
        return try office("com.microsoft.Excel", doc: "active workbook", extraTitle: sheet.isEmpty ? "" : " › \(sheet)")
    }

    // MARK: Browsers

    static func chromium(_ app: NSRunningApplication) throws -> Captured {
        let page = try Chromium.page(app)
        return browser(url: page.url, title: page.title, webArea: page.webArea) { try Chromium.js(page, $0) }
    }

    static func safari(_ app: NSRunningApplication) throws -> Captured {
        let bid = app.bundleIdentifier ?? ""
        let tab = "current tab of front window"
        let r = try Script.runList("""
        tell application id "\(bid)" to return {URL of \(tab), name of \(tab)}
        """)
        guard r.count == 2, !r[0].isEmpty else { throw CaptureError("no browser tab") }
        let webArea = AX.focusedWindow(app.processIdentifier).flatMap(AX.webArea)
        return browser(url: r[0], title: r[1], webArea: webArea) {
            try Script.run("tell application id \"\(bid)\" to do JavaScript \(Script.quote($0)) in \(tab)")
        }
    }

    /// `js` runs page JavaScript. It is opt-in per browser ("Allow JavaScript
    /// from Apple Events"); without it we still have the URL, the AX selection
    /// and Gmail's open email, just no Roam block or exact Gmail row link.
    static func browser(url: String, title: String, webArea: AXUIElement?,
                        js run: (String) throws -> String) -> Captured {
        func js(_ code: String) -> String? { try? run(code) }
        let title = url.hasPrefix("https://claude.ai/") ? Claude.title(title) : title

        if Gmail.matches(url) { return Gmail.capture(url: url, title: title, webArea: webArea, js: run) }

        if url.hasPrefix("https://roamresearch.com/#/app/") {
            var t = Roam.Target(pageURL: url, pageTitle: title)
            if let j = js(Roam.browserJS), let d = j.data(using: .utf8),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: String] {
                if let uid = o["uid"], !uid.isEmpty { t.blockUID = uid; t.blockText = o["text"] }
                if let pt = o["title"], !pt.isEmpty { t.pageTitle = pt }
            }
            let l = Roam.link(t)
            return .roam(url: l.url, title: l.title)
        }

        if let sel = webArea.flatMap(AX.selectedText) ?? js("window.getSelection().toString()"),
           let frag = TextFragment.make(sel) {
            return .web(url: TextFragment.append(frag, to: url), title: title)
        }
        return .web(url: url, title: title)
    }

    // MARK: Anything else: the focused window's document, if it has one.

    static func generic(_ app: NSRunningApplication) throws -> Captured {
        let name = app.localizedName ?? "app"
        guard AXIsProcessTrusted() else { throw CaptureError("grant umark Accessibility to link from \(name)") }
        guard let w = AX.focusedWindow(app.processIdentifier) else { throw CaptureError.noWindow(name) }
        if let doc = AX.string(w, kAXDocumentAttribute), let u = URL(string: doc) {
            if u.isFileURL { return .file(path: u.path, title: AX.string(w, kAXTitleAttribute) ?? u.lastPathComponent) }
            return .web(url: doc, title: AX.string(w, kAXTitleAttribute) ?? doc)
        }
        throw CaptureError("nothing linkable in \(name)")
    }
}

/// Scroll-to-text fragments (`#:~:text=start,end`), as Chrome's
/// "Copy link to highlight" makes; Safari 16.1+ and Firefox 131+ follow them.
enum TextFragment {
    static func make(_ selection: String) -> String? {
        let words = selection.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
        guard !words.isEmpty else { return nil }
        let full = words.joined(separator: " ")
        if words.count <= 8 && full.count <= 120 { return "text=" + enc(full) }
        return "text=" + enc(words.prefix(4).joined(separator: " ")) + "," + enc(words.suffix(4).joined(separator: " "))
    }

    static func append(_ frag: String, to url: String) -> String {
        var base = url
        if let r = base.range(of: ":~:") { base = String(base[..<r.lowerBound]) }
        if base.hasSuffix("#") { base.removeLast() }
        return base + (base.contains("#") ? ":~:" : "#:~:") + frag
    }

    /// '-', ',' and '&' are directive syntax and must be escaped.
    private static func enc(_ s: String) -> String {
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._~!$'()*+;=:@/?")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}
