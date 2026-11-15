import AppKit

/// Gmail (a tab or the installed web app): the open email, else the first
/// checked row in the list, else the list itself.
enum Gmail {
    static func matches(_ url: String) -> Bool { url.hasPrefix("https://mail.google.com/mail/") }

    /// `js` runs page JavaScript, or throws when the browser doesn't allow it.
    static func capture(url: String, title: String, webArea: AXUIElement?,
                        js: (String) throws -> String) -> Captured {
        let base = url.components(separatedBy: "#")[0].components(separatedBy: "?")[0]
        if openThread(url) {
            return .web(url: exactThreadURL(url, js: js) ?? url, title: subject(fromTitle: title))
        }
        guard let webArea, let row = selectedRow(webArea) else {
            return .web(url: url, title: subject(fromTitle: title))
        }
        let subj = rowText(row, cls: "bog") ?? "Email"

        // The thread id is only in the DOM (data-legacy-thread-id), not in AX.
        // Row ids like ":4vl" are per page, so another Gmail window can reuse
        // one for a different email: only trust the row if its subject matches.
        var note = "search link — turn on Allow JavaScript from Apple Events for an exact one"
        if let id = AX.domID(row), !id.isEmpty {
            let code = "(function(){var r=document.getElementById(\(jsString(id)));"
                + "if(!r||!r.matches('tr.zA'))return '';"
                + "var b=r.querySelector('.bog');"
                + "if(!b||b.textContent.trim()!==\(jsString(subj)))return '';"
                + "var s=r.querySelector('[data-legacy-thread-id]');"
                + "return s?s.getAttribute('data-legacy-thread-id'):''})()"
            do {
                let tid = try js(code)
                if !tid.isEmpty { return .web(url: base + "#all/" + tid, title: subj) }
                note = "search link — couldn't read the thread id from the page"
            } catch {}
        }
        return .web(url: base + "#search/" + searchQuery(subject: subj, date: rowDate(row)), title: subj, note: note)
    }

    /// "#inbox/FMfcgz…", "#label/X/…", "#search/q/<16 hex>": a thread id
    /// follows the view, which is one segment ("#inbox") or two ("#label/X").
    static func openThread(_ url: String) -> Bool {
        guard let hash = url.split(separator: "#", maxSplits: 1).dropFirst().first else { return false }
        let path = hash.prefix { $0 != "?" }.split(separator: "/")
        guard let view = path.first else { return false }
        let needs = ["label", "search", "category", "advanced-search"].contains(String(view)) ? 3 : 2
        guard path.count >= needs, let last = path.last else { return false }
        if last.count == 16, last.allSatisfy(\.isHexDigit) { return true }
        return last.count >= 20 && last.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            && last.contains(where: \.isUppercase) && last.contains(where: \.isLowercase)
    }

    /// An open email's link as "#all/<16 hex>". That hex is the thread id the
    /// Gmail API uses, so the link can be looked up as well as opened; the
    /// "#inbox/FMfcg…" token Gmail puts in the address bar can't be searched.
    /// nil keeps the URL as it is (it already ends in the hex id, or no id).
    static func exactThreadURL(_ url: String, js: (String) throws -> String) -> String? {
        guard let hash = url.split(separator: "#", maxSplits: 1).dropFirst().first,
              let last = hash.prefix(while: { $0 != "?" }).split(separator: "/").last else { return nil }
        if last.count == 16, last.allSatisfy(\.isHexDigit) { return nil }
        let base = url.components(separatedBy: "#")[0].components(separatedBy: "?")[0]
        if let id = threadID(fromToken: String(last)) { return base + "#all/" + id }
        // Tokens that don't decode to a thread-f id (e.g. "thread-a:" ones):
        // the open thread's subject heading carries the id in the DOM.
        let code = "(function(){var h=document.querySelector('h2[data-legacy-thread-id]');"
            + "return h?h.getAttribute('data-legacy-thread-id'):''})()"
        if let id = try? js(code), id.count == 16, id.allSatisfy(\.isHexDigit) {
            return base + "#all/" + id.lowercased()
        }
        return nil
    }

    /// Gmail's address-bar token ("FMfcgz…") is base64 text written in a
    /// 40-letter consonant alphabet. Re-spelling it in base64 and decoding
    /// gives "f:<decimal>", the thread-f id; in hex that is the API thread id.
    static func threadID(fromToken token: String) -> String? {
        let from = Array("BCDFGHJKLMNPQRSTVWXZbcdfghjklmnpqrstvwxz")
        let to = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
        var digits: [Int] = []
        for c in token {
            guard let d = from.firstIndex(of: c) else { return nil }
            digits.append(d)
        }
        // Base 40 -> base 64 by long division (the number is ~170 bits).
        var out: [Int] = []
        while digits.contains(where: { $0 != 0 }) {
            var rem = 0, next: [Int] = []
            for d in digits {
                let v = rem * from.count + d
                let q = v / to.count
                rem = v % to.count
                if !next.isEmpty || q != 0 { next.append(q) }
            }
            out.append(rem)
            digits = next
        }
        var b64 = String(out.reversed().map { to[$0] })
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64), let text = String(data: data, encoding: .utf8) else { return nil }
        let dec = text.hasPrefix("thread-f:") ? text.dropFirst(9) : text.hasPrefix("f:") ? text.dropFirst(2) : ""
        guard !dec.isEmpty, dec.allSatisfy(\.isASCII), let n = UInt64(dec) else { return nil }
        let hex = String(n, radix: 16)
        return String(repeating: "0", count: max(0, 16 - hex.count)) + hex
    }

    /// "Subject - me@gmail.com - Gmail" (or "… - Company Mail") -> "Subject"
    static func subject(fromTitle t: String) -> String {
        var parts = t.components(separatedBy: " - ")
        if parts.count >= 3, parts[parts.count - 2].contains("@") { parts.removeLast(2) }
        return parts.joined(separator: " - ")
    }

    // MARK: list rows (tr.zA; x7 = checked)

    private static func isRow(_ e: AXUIElement) -> Bool {
        AX.role(e) == "AXRow" && AX.classes(e).contains("zA")
    }

    private static func selectedRow(_ webArea: AXUIElement) -> AXUIElement? {
        AX.find(webArea, maxDepth: 40, budget: 15000, prune: isRow) { isRow($0) && checked($0) }
    }

    private static func checked(_ row: AXUIElement) -> Bool {
        if AX.classes(row).contains("x7") { return true }
        let box = AX.find(row, maxDepth: 3, budget: 40) {
            AX.role($0) == "AXCheckBox" && AX.classes($0).contains("oZ-jc")
        }
        return box.map { (AX.attr($0, kAXValueAttribute) as? Int) == 1 } ?? false
    }

    private static func rowText(_ row: AXUIElement, cls: String) -> String? {
        guard let g = AX.find(row, maxDepth: 6, budget: 200, { AX.classes($0).contains(cls) }) else { return nil }
        var parts: [String] = []
        _ = AX.find(g, maxDepth: 4, budget: 50) { e in
            if AX.role(e) == "AXStaticText", let v = AX.string(e, kAXValueAttribute) { parts.append(v) }
            return false
        }
        let s = parts.joined().trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    /// The date cell's description reads "Mon, Jan 5, 2026, 9:41 AM".
    private static func rowDate(_ row: AXUIElement) -> Date? {
        guard let cell = AX.children(row).first(where: { AX.classes($0).contains("xW") }),
              let g = AX.find(cell, maxDepth: 2, budget: 10, { !(AX.string($0, kAXDescriptionAttribute) ?? "").isEmpty }),
              let d = AX.string(g, kAXDescriptionAttribute) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, MMM d, yyyy, h:mm a"
        return f.date(from: d.replacingOccurrences(of: "\u{202F}", with: " "))
    }

    private static func searchQuery(subject: String, date: Date?) -> String {
        // in:anywhere so emails in Trash or Spam are found too.
        var q = "in:anywhere subject:\"\(subject.replacingOccurrences(of: "\"", with: ""))\""
        if let date {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = Calendar(identifier: .gregorian)
            f.dateFormat = "yyyy/MM/dd"
            q += " after:\(f.string(from: date.addingTimeInterval(-86400))) before:\(f.string(from: date.addingTimeInterval(86400)))"
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return q.split(separator: " ", omittingEmptySubsequences: false)
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "+")
    }

    private static func jsString(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }
}
