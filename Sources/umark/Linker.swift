import AppKit

/// Turns a capture into a Link, making cloud share links where possible.
/// Runs on Script.queue.
enum Linker {
    static func make(_ c: Captured, app: NSRunningApplication, store: Store,
                     progress: (String) -> Void) -> Link {
        var link = Link(id: UUID().uuidString, created: Date(), host: Config.hostName,
                        app: app.bundleIdentifier ?? "", appName: app.localizedName ?? "",
                        title: "", url: "", kind: .web)
        switch c {
        case let .web(url, title, note):
            link.url = url; link.title = title; link.note = note
        case let .roam(url, title):
            link.url = url; link.title = title; link.kind = .roam
        case let .file(path, title):
            link.title = title
            link.path = path
            link.kind = .file
            link.bookmark = try? URL(fileURLWithPath: path).bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            link.cloud = CloudRoots.ref(for: path)
            link.url = fileURL(link)
            if let ref = link.cloud {
                if ref.provider == "dropbox" {
                    // Keep the umark:// link: it opens the local copy on any
                    // Mac with Dropbox and the dropbox.com page elsewhere
                    // (`resolve`). Old shared links in the history aren't reused.
                } else if let cached = store.existingShare(for: ref) {
                    link.url = cached; link.kind = .cloud
                } else if Cloud.providers.contains(ref.provider) {
                    progress("Creating \(ref.provider) link…")
                    do {
                        link.url = try Cloud.shareLink(for: ref, localPath: path)
                        link.kind = .cloud
                    } catch {
                        // Keep the umark:// link, as for iCloud: it opens the
                        // file on any Mac that syncs the same folder.
                        link.note = "share link failed, copied umark:// link: \(error)"
                    }
                }
            }
        }
        return link
    }

    /// The dropbox.com page to share a Dropbox item from (its Share button).
    static func dropboxPage(_ l: Link) -> URL? {
        guard let ref = l.cloud, ref.provider == "dropbox" else { return nil }
        return Cloud.dropboxPage(ref, localPath: localFile(l)?.path)
    }

    /// umark://[account@]provider:/rel/path for a file in a synced cloud
    /// folder: the path is relative to that folder, so the link opens the
    /// local copy on any Mac that syncs it, and the provider's web page on
    /// one that doesn't (`resolve`). Local-only files keep
    /// umark://file?path=/abs&id=… (the id finds a renamed file via its
    /// bookmark on the Mac that made it).
    static func fileURL(_ l: Link) -> String {
        if let ref = l.cloud { return cloudURL(ref) }
        var c = URLComponents()
        c.scheme = "umark"
        c.host = "file"
        c.queryItems = (l.path.map { [URLQueryItem(name: "path", value: $0)] } ?? []) + [URLQueryItem(name: "id", value: l.id)]
        return c.url!.absoluteString
    }

    static func cloudURL(_ ref: CloudRef) -> String {
        let user = ref.account.map {
            ($0.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed.subtracting(CharacterSet(charactersIn: "@:/"))) ?? $0) + "@"
        } ?? ""
        return "umark://" + user + ref.provider + ":" + Cloud.pathEncode(ref.path.isEmpty ? "/" : ref.path)
    }

    /// Hosts of umark:// links that aren't providers.
    static let reservedHosts: Set<String> = ["file", "note", "settings", "telegram", "whatsapp"]

    /// The cloud item a umark:// link names: the current form
    /// umark://[account@]provider:/path, or the older
    /// umark://file?root=provider&path=/path that older links still use.
    static func cloudRef(_ url: URL) -> CloudRef? {
        guard url.scheme == "umark", let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = c.host, !host.isEmpty else { return nil }
        if host == "file" {
            let items = c.queryItems ?? []
            func q(_ n: String) -> String? { items.first { $0.name == n }?.value }
            guard let root = q("root"), let path = q("path") else { return nil }
            return CloudRef(provider: root, path: path)
        }
        guard !reservedHosts.contains(host) else { return nil }
        let path = c.path.isEmpty ? "/" : c.path
        return CloudRef(provider: host, path: path, account: c.user.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Local file for a link on this Mac: bookmark (follows renames) when it
    /// was made here, then the cloud-relative path, then the absolute path.
    static func localFile(_ l: Link) -> URL? {
        if l.host == Config.hostName, let b = l.bookmark {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: b, bookmarkDataIsStale: &stale),
               FileManager.default.fileExists(atPath: u.path) { return u }
        }
        if let ref = l.cloud, let p = CloudRoots.localPath(for: ref) { return URL(fileURLWithPath: p) }
        if let p = l.path, FileManager.default.fileExists(atPath: p) { return URL(fileURLWithPath: p) }
        return nil
    }

    /// Resolve an incoming umark:// URL to the local file, else, for a cloud
    /// item this Mac doesn't have (no app for that provider, or not synced),
    /// to the provider's web page. Nil when there's neither.
    static func resolve(_ url: URL, store: Store) -> URL? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func q(_ n: String) -> String? { items.first { $0.name == n }?.value }
        if let id = q("id"), let l = store.load().first(where: { $0.id == id }), let f = localFile(l) { return f }
        if let ref = cloudRef(url) {
            if let p = CloudRoots.localPath(for: ref) { return URL(fileURLWithPath: p) }
            return Cloud.webPage(ref, localPath: nil)
        }
        if url.host == "file", q("root") == nil, let p = q("path"), FileManager.default.fileExists(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        return nil
    }
}
