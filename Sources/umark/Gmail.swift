import AppKit

/// Gmail (a tab or the installed web app): the open email, else the first
/// checked row in the list, else the list itself.
enum Gmail {
    static func matches(_ url: String) -> Bool { url.hasPrefix("https://mail.google.com/mail/") }

    /// `js` runs page JavaScript, or throws when the browser doesn't allow it.
    static func capture(url: String, title: String, webArea: AXUIElement?,
                        js: (String) throws -> String) -> Captured {
        let base = url.components(separatedBy: "#")[0].components(separatedBy: "?")[0]
        if let token = threadToken(url) { return openEmail(url: url, base: base, token: token, title: title, js: js) }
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

    /// The open email's link, rewritten to "#all/<hex thread id>". That id is
    /// the one the Gmail API (and so agents using gog) take, where the
    /// "FMfcgz…" token Gmail puts in its own URLs is opaque to them.
    private static func openEmail(url: String, base: String, token: String, title: String,
                                  js: (String) throws -> String) -> Captured {
        let subj = subject(fromTitle: title)
        if let id = threadID(token: token) { return .web(url: base + "#all/" + id, title: subj) }

        // Threads you started have tokens that don't decode to an API id
        // ("a:r-…"), so read the id from the open thread's subject heading.
        // Gmail keeps threads opened earlier in hidden views: take the visible one.
        let code = "(function(){var h=[].slice.call(document.querySelectorAll('h2[data-legacy-thread-id]'))"
            + ".filter(function(e){return e.offsetParent!==null})[0];"
            + "return h?h.getAttribute('data-legacy-thread-id'):''})()"
        var note = "Gmail's own link — turn on Allow JavaScript from Apple Events to include the email id"
        do {
            if let id = threadID(token: try js(code)) { return .web(url: base + "#all/" + id, title: subj) }
            note = "Gmail's own link — couldn't read the email id from the page"
        } catch {}
        return .web(url: url, title: subj, note: note)
    }

    static func openThread(_ url: String) -> Bool { threadToken(url) != nil }

    /// "#inbox/FMfcgz…", "#label/X/…", "#search/q/<16 hex>": a thread id
    /// follows the view, which is one segment ("#inbox") or two ("#label/X").
    static func threadToken(_ url: String) -> String? {
        guard let hash = url.split(separator: "#", maxSplits: 1).dropFirst().first else { return nil }
        let path = hash.prefix { $0 != "?" }.split(separator: "/")
        guard let view = path.first else { return nil }
        let needs = ["label", "search", "category", "advanced-search"].contains(String(view)) ? 3 : 2
        guard path.count >= needs, let last = path.last else { return nil }
        if last.count == 16, last.allSatisfy(\.isHexDigit) { return String(last) }
        let token = last.count >= 20 && last.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            && last.contains(where: \.isUppercase) && last.contains(where: \.isLowercase)
        return token ? String(last) : nil
    }

    /// The Gmail API thread id (hex) for a URL token, or nil.
    ///
    /// A token like "FMfcgz…" is base64 of "f:<decimal>" (Gmail's
    /// "thread-f:" permanent id) with the base64 digits re-based into a
    /// 40-consonant alphabet. That decimal in hex is the API thread id, which
    /// Gmail's own "#all/<id>" URLs also open. Ids of threads you started
    /// ("a:r-…") have no API equivalent, so those return nil. A 16-hex token
    /// is already the API id.
    static func threadID(token: String) -> String? {
        if (1...16).contains(token.count), token.allSatisfy(\.isHexDigit) {
            return token.count >= 12 ? token.lowercased() : nil
        }
        let consonants = Array("BCDFGHJKLMNPQRSTVWXZbcdfghjklmnpqrstvwxz")
        let base64 = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
        var digits: [Int] = []
        for c in token {
            guard let d = consonants.firstIndex(of: c) else { return nil }
            digits.append(d)
        }
        // Base 40 -> base 64 by repeated long division (the number is ~170 bits).
        var out: [Character] = []
        while !digits.isEmpty {
            var rem = 0, quotient: [Int] = []
            for d in digits {
                let v = rem * 40 + d
                if !quotient.isEmpty || v / 64 > 0 { quotient.append(v / 64) }
                rem = v % 64
            }
            out.append(base64[rem])
            digits = quotient
        }
        var b64 = String(out.reversed())
        b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
        guard let data = Data(base64Encoded: b64), let text = String(data: data, encoding: .utf8),
              text.hasPrefix("f:"), let n = UInt64(text.dropFirst(2)), n > 0 else { return nil }
        return String(n, radix: 16)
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
