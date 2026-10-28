import AppKit

/// Roam Research: link to the block being edited or highlighted (blue
/// selection), else the current page. Daily Notes resolves to today's page.
enum Roam {
    static let bundleID = "com.roam-research.desktop-app"

    struct Target {
        var pageURL: String       // https://roamresearch.com/#/app/<graph>[/page/<uid>]
        var pageTitle: String
        var blockUID: String?
        var blockText: String?
    }

    /// Roam's block inputs have DOM ids like `block-input-<window>-<uid>`;
    /// uids are always the last 9 characters.
    static func uid(fromDOMID id: String?) -> String? {
        guard let id, id.hasPrefix("block-input-"), id.count > 21 else { return nil }
        return String(id.suffix(9))
    }

    static func link(_ t: Target) -> (url: String, title: String) {
        guard let graph = graph(t.pageURL) else { return (t.pageURL, t.pageTitle) }
        var page = t.pageTitle
        var url = t.pageURL
        if !t.pageURL.contains("/page/") {   // Daily Notes view -> today's page
            let f = DateFormatter()
            f.dateFormat = "MM-dd-yyyy"
            url = "https://roamresearch.com/#/app/\(graph)/page/\(f.string(from: Date()))"
            page = dnpTitle(Date())
        }
        guard let uid = t.blockUID else { return (url, page) }
        let text = clean(t.blockText ?? "")
        let title = text.isEmpty ? page : "\(page) › \(text)"
        return ("https://roamresearch.com/#/app/\(graph)/page/\(uid)", title)
    }

    static func graph(_ url: String) -> String? {
        guard let r = url.range(of: "#/app/") else { return nil }
        return url[r.upperBound...].split(separator: "/").first.map(String.init)
    }

    // MARK: Desktop app (Electron) via Accessibility

    static func captureDesktop(pid: pid_t) throws -> Target {
        AX.enableWebAccessibility(pid)
        let app = AX.app(pid)
        guard let window = AX.focusedWindow(pid) else { throw CaptureError("Roam has no window") }

        var webArea: AXUIElement?
        var focused: AXUIElement?
        // The AX tree is built lazily the first time it's requested.
        for _ in 0..<10 {
            focused = AX.element(app, kAXFocusedUIElementAttribute)
            webArea = focused.flatMap { AX.ancestor($0) { AX.role($0) == "AXWebArea" } }
                ?? AX.find(window, maxDepth: 12) { AX.role($0) == "AXWebArea" }
            if webArea != nil { break }
            Thread.sleep(forTimeInterval: 0.15)
        }
        guard let webArea else { throw CaptureError("Roam page not accessible (grant umark Accessibility)") }

        let urlValue = AX.attr(webArea, "AXURL")
        let pageURL = (urlValue as? URL)?.absoluteString ?? (urlValue as? String) ?? ""
        let windowTitle = AX.string(window, kAXTitleAttribute) ?? ""
        var t = Target(pageURL: pageURL, pageTitle: pageTitle(windowTitle: windowTitle, url: pageURL))

        if let f = focused, let uid = uid(fromDOMID: AX.domID(f)) {
            t.blockUID = uid
            t.blockText = AX.string(f, kAXValueAttribute)
        } else if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let hl = copyHighlight() {
            t.blockUID = hl.uid
            t.blockText = hl.text
        }
        return t
    }

    /// The blue block selection (Esc while editing, shift-click) is invisible
    /// to Accessibility: `block-highlight-blue` sits on a container div that
    /// Chromium drops from the AX tree, and roamAlphaAPI doesn't report it
    /// either. Copying it is the way out: Roam puts the blocks on the
    /// pasteboard as `roam/data` (transit JSON) inside Chromium's custom data,
    /// uids included. The previous pasteboard contents are put back.
    static func copyHighlight() -> (uid: String, text: String)? {
        // ⌃H may still be held, and ⌃⌘C is not copy: never send ⌘C merged
        // with another modifier.
        let held: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
        func modifiersDown() -> Bool { !CGEventSource.flagsState(.combinedSessionState).intersection(held).isEmpty }
        for _ in 0..<40 where modifiersDown() { Thread.sleep(forTimeInterval: 0.025) }
        guard !modifiersDown() else { return nil }

        let pb = NSPasteboard.general
        let saved = (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
        }
        let before = pb.changeCount
        // System Events, not CGEventPost: Roam ignored events posted directly.
        guard (try? Script.run(#"tell application "System Events" to keystroke "c" using command down"#)) != nil
        else { return nil }
        for _ in 0..<32 where pb.changeCount == before { Thread.sleep(forTimeInterval: 0.025) }
        // Nothing highlighted, or Roam is slow; App watches for a late copy.
        guard pb.changeCount != before else { return nil }
        defer {
            pb.clearContents()
            pb.writeObjects(saved.map { pairs in
                let item = NSPasteboardItem()
                for (t, d) in pairs { item.setData(d, forType: t) }
                return item
            })
        }
        // Chromium bumps changeCount before it has written every type.
        for _ in 0..<4 {
            if let b = block(on: pb) { return b }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return nil
    }

    /// The first (topmost) block of a Roam copy on the pasteboard.
    static func block(on pb: NSPasteboard) -> (uid: String, text: String)? {
        guard let data = pb.data(forType: NSPasteboard.PasteboardType("org.chromium.web-custom-data")),
              let transit = chromiumCustomData(data)["roam/data"],
              let json = try? JSONSerialization.jsonObject(with: Data(transit.utf8)),
              let top = Transit.decode(json) as? [String: Any],
              let first = (top["~:copied-data"] as? [Any])?.first as? [String: Any],
              let uid = first["~:block/uid"] as? String else { return nil }
        return (uid, first["~:block/string"] as? String ?? "")
    }

    /// Chromium's pickled custom data: u32 payload size, u32 count, then
    /// count × (type, value), each a u32 length + UTF-16LE, 4-byte aligned.
    static func chromiumCustomData(_ d: Data) -> [String: String] {
        let b = [UInt8](d)
        var off = 4
        func u32() -> Int? {
            guard off + 4 <= b.count else { return nil }
            defer { off += 4 }
            return Int(b[off]) | Int(b[off + 1]) << 8 | Int(b[off + 2]) << 16 | Int(b[off + 3]) << 24
        }
        func str() -> String? {
            guard let n = u32(), off + 2 * n <= b.count else { return nil }
            defer { off = (off + 2 * n + 3) & ~3 }
            return String(bytes: b[off..<off + 2 * n], encoding: .utf16LittleEndian)
        }
        var out: [String: String] = [:]
        guard let count = u32() else { return out }
        for _ in 0..<count {
            guard let k = str(), let v = str() else { break }
            out[k] = v
        }
        return out
    }

    /// Minimal transit-JSON reader: maps (`["^ ", k, v, …]`) become
    /// dictionaries, and cache codes (`^0`, `^1`, … for map keys and
    /// `~:`/`~$`/`~#` strings longer than 3) are resolved in document order,
    /// the way transit-js writes them. Other values are left as they are.
    enum Transit {
        static func decode(_ root: Any) -> Any {
            var cache: [String] = []
            func unescape(_ s: String) -> String {
                s.hasPrefix("~~") || s.hasPrefix("~^") ? String(s.dropFirst()) : s
            }
            func string(_ s: String, key: Bool) -> String {
                if s.hasPrefix("^"), s != "^ " {
                    let digits = s.utf8.dropFirst().map { Int($0) - 48 }
                    let i = digits.count == 1 ? digits[0] : digits.count == 2 ? digits[0] * 44 + digits[1] : -1
                    return cache.indices.contains(i) ? unescape(cache[i]) : s
                }
                if s.count > 3 && (key || s.hasPrefix("~:") || s.hasPrefix("~$") || s.hasPrefix("~#")) {
                    if cache.count == 44 * 44 { cache.removeAll() }
                    cache.append(s)
                }
                return unescape(s)
            }
            func value(_ v: Any, key: Bool = false) -> Any {
                if let s = v as? String { return string(s, key: key) }
                guard let a = v as? [Any] else { return v }
                guard a.first as? String == "^ " else { return a.map { value($0) } }
                var m: [String: Any] = [:]
                var i = 1
                while i + 1 < a.count {
                    let k = value(a[i], key: true) as? String ?? ""
                    m[k] = value(a[i + 1])
                    i += 2
                }
                return m
            }
            return value(root)
        }
    }

    /// Window titles look like "<graph> - <page>".
    static func pageTitle(windowTitle: String, url: String) -> String {
        if let g = graph(url), windowTitle.hasPrefix(g + " - ") {
            return String(windowTitle.dropFirst(g.count + 3))
        }
        return windowTitle
    }

    // MARK: Roam in a browser tab (needs "Allow JavaScript from Apple Events")

    /// Returns JSON {uid, text, title}.
    static let browserJS = """
    (function(){var a=document.activeElement,id=a&&a.id&&a.id.indexOf('block-input-')===0?a.id:null,t='';\
    if(id){t=a.value||a.innerText||''}else{var h=document.querySelector('.block-highlight-blue [id^="block-input-"]');\
    if(h){id=h.id;t=h.innerText||''}}\
    var tt=document.querySelector('.rm-title-display');\
    return JSON.stringify({uid:id?id.slice(-9):'',text:t,title:tt?tt.innerText:''})})()
    """

    // MARK: helpers

    static func dnpTitle(_ d: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        let day = cal.component(.day, from: d)
        let suffix: String
        switch day {
        case 11, 12, 13: suffix = "th"
        default: suffix = [1: "st", 2: "nd", 3: "rd"][day % 10] ?? "th"
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "MMMM"
        let y = cal.component(.year, from: d)
        return "\(f.string(from: d)) \(day)\(suffix), \(y)"
    }

    private static func clean(_ s: String) -> String {
        let one = s.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return one.count > 80 ? String(one.prefix(79)) + "…" : one
    }
}
