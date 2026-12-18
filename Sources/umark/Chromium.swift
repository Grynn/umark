import AppKit

/// Chromium browsers and their installed web apps (PWAs).
///
/// The page comes from Accessibility on the front app, which works for PWA
/// windows too (their `<browser>.app.<id>` shim proxies AX for the window).
/// Page JavaScript goes to the browser process by pid as raw Apple Events:
/// `tell application id "com.google.Chrome"` lets LaunchServices pick an
/// instance, and a headless Chrome (Puppeteer, --remote-debugging-port) wins
/// that pick and answers for a browser with no visible windows.
enum Chromium {
    static let bundleIDs: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "company.thebrowser.Browser", "com.microsoft.edgemac", "com.brave.Browser",
        "com.vivaldi.Vivaldi",
    ]

    /// "com.google.Chrome.app.<id>" -> "com.google.Chrome"
    static func browserBundleID(_ bid: String) -> String? {
        if bundleIDs.contains(bid) { return bid }
        guard let r = bid.range(of: ".app.") else { return nil }
        let base = String(bid[..<r.lowerBound])
        return bundleIDs.contains(base) ? base : nil
    }

    struct Page {
        var url: String
        var title: String
        var webArea: AXUIElement?
        var browserPID: pid_t
    }

    static func page(_ app: NSRunningApplication) throws -> Page {
        guard let base = browserBundleID(app.bundleIdentifier ?? "") else { throw CaptureError("not a Chromium app") }
        // A front browser is its own process. A PWA shim's browser is the
        // instance with a Dock icon; headless ones are background-only.
        let pid = app.bundleIdentifier == base ? app.processIdentifier
            : NSRunningApplication.runningApplications(withBundleIdentifier: base)
                .first { $0.activationPolicy == .regular }?.processIdentifier ?? app.processIdentifier
        let tab = Events.prop("acTa", Events.window(1))

        AX.enableChromiumAccessibility([app.processIdentifier, pid])
        // Chromium builds the page's AX tree only once asked, and
        // asynchronously: the first look after enabling can find a window
        // with no web area yet. Look again briefly, then settle for the
        // element carrying the page URL (no row or text selection then).
        var why = "no window"
        var found: (AXUIElement, String)?
        for attempt in 0..<4 where found == nil {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.25) }
            guard let w = AX.focusedWindow(app.processIdentifier) else { why = "no window"; continue }
            guard let area = AX.webArea(in: w) ?? (attempt == 3 ? AX.pageURLElement(in: w) : nil) else {
                why = "no web page in its window"; continue
            }
            guard let url = (AX.attr(area, "AXURL") as? URL)?.absoluteString, !url.isEmpty else {
                why = "the page has no address"; continue
            }
            found = (area, url)
        }
        if let (area, url) = found {
            // A network-error page's document is chrome-error://; the tab still shows the address.
            if url.hasPrefix("chrome-error:"),
               let real = (try? Events.send(pid, "core", "getd", Events.prop("URL ", tab)))?.stringValue, !real.isEmpty {
                let title = (try? Events.send(pid, "core", "getd", Events.prop("pnam", tab)))?.stringValue ?? real
                return Page(url: real, title: title, webArea: area, browserPID: pid)
            }
            let title = AX.string(area, kAXTitleAttribute).flatMap { $0.isEmpty ? nil : $0 } ?? url
            return Page(url: url, title: title, webArea: area, browserPID: pid)
        }
        // No Accessibility: the browser's front window, which is only the
        // right one when the browser itself is in front.
        guard app.bundleIdentifier == base else {
            let name = app.localizedName ?? "this app"
            throw CaptureError(AXIsProcessTrusted()
                ? "couldn't read the page from \(name): \(why)"
                : "grant umark Accessibility to link from \(name)")
        }
        let url = try Events.send(pid, "core", "getd", Events.prop("URL ", tab)).stringValue ?? ""
        guard !url.isEmpty else { throw CaptureError("no browser tab") }
        let title = (try? Events.send(pid, "core", "getd", Events.prop("pnam", tab)))?.stringValue ?? url
        return Page(url: url, title: title, webArea: nil, browserPID: pid)
    }

    /// Runs `code` in the tab showing the page. Several windows can show the
    /// same URL (a Gmail PWA and a Gmail tab), so it tries each in turn and
    /// returns the first non-empty result; `code` must return "" when it is
    /// in the wrong page. Throws when the browser has "Allow JavaScript from
    /// Apple Events" off.
    static func js(_ page: Page, _ code: String) throws -> String {
        let urls = try Events.send(page.browserPID, "core", "getd",
                                   Events.prop("URL ", Events.prop("acTa", Events.window(nil))))
        var windows = urls.numberOfItems > 0
            ? (1...urls.numberOfItems).filter { urls.atIndex($0)?.stringValue == page.url }.map(Int32.init)
            : []
        if windows.isEmpty { windows = [1] }
        for w in windows {
            let r = try Events.send(page.browserPID, "CrSu", "ExJa", Events.prop("acTa", Events.window(w)),
                                    ["JvSc": NSAppleEventDescriptor(string: code)])
            if let s = r.stringValue, !s.isEmpty { return s }
        }
        return ""
    }

    /// Hand-built Apple Events against Chromium's scripting dictionary.
    enum Events {
        static func code(_ s: String) -> FourCharCode { s.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }

        static func spec(_ want: String, _ form: String, _ seld: NSAppleEventDescriptor,
                         of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
            let r = NSAppleEventDescriptor.record()
            r.setDescriptor(NSAppleEventDescriptor(typeCode: code(want)), forKeyword: code("want"))
            r.setDescriptor(NSAppleEventDescriptor(enumCode: code(form)), forKeyword: code("form"))
            r.setDescriptor(seld, forKeyword: code("seld"))
            r.setDescriptor(container, forKeyword: code("from"))
            return r.coerce(toDescriptorType: code("obj "))!
        }

        /// `window n`, or `every window` for nil.
        static func window(_ n: Int32?) -> NSAppleEventDescriptor {
            var all = code("all ")
            let seld = n.map { NSAppleEventDescriptor(int32: $0) }
                ?? NSAppleEventDescriptor(descriptorType: code("abso"), bytes: &all, length: 4)!
            return spec("cwin", "indx", seld, of: .null())
        }

        static func prop(_ p: String, _ of: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
            spec("prop", "prop", NSAppleEventDescriptor(typeCode: code(p)), of: of)
        }

        static func send(_ pid: pid_t, _ cls: String, _ id: String, _ direct: NSAppleEventDescriptor,
                         _ params: [String: NSAppleEventDescriptor] = [:]) throws -> NSAppleEventDescriptor {
            let ev = NSAppleEventDescriptor(eventClass: code(cls), eventID: code(id),
                                            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                                            returnID: AEReturnID(kAutoGenerateReturnID),
                                            transactionID: AETransactionID(kAnyTransactionID))
            ev.setParam(direct, forKeyword: keyDirectObject)
            for (k, v) in params { ev.setParam(v, forKeyword: code(k)) }
            let reply = try ev.sendEvent(options: [.waitForReply], timeout: 5)
            if let n = reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value, n != 0 {
                throw CaptureError(reply.paramDescriptor(forKeyword: keyErrorString)?.stringValue ?? "Apple Event error \(n)")
            }
            return reply.paramDescriptor(forKeyword: keyDirectObject) ?? .null()
        }
    }
}
