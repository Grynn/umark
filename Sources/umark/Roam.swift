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
        } else if let hl = AX.find(webArea, { AX.classes($0).contains("block-highlight-blue") }),
                  let input = AX.find(hl, maxDepth: 8, { uid(fromDOMID: AX.domID($0)) != nil }) {
            t.blockUID = uid(fromDOMID: AX.domID(input))
            t.blockText = text(of: input)
        }
        return t
    }

    private static func text(of e: AXUIElement) -> String {
        var parts: [String] = []
        _ = AX.find(e, maxDepth: 10, budget: 400) { el in
            if AX.role(el) == "AXStaticText", let v = AX.string(el, kAXValueAttribute) { parts.append(v) }
            return parts.joined().count > 200
        }
        return parts.joined()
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
