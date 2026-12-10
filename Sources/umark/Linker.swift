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
                    // (`resolve`). A shared link is made only on request, so
                    // the history's old shared links aren't reused either.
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

    /// The item's dropbox.com page, for any link to something in Dropbox.
    static func dropboxPage(_ l: Link) -> URL? {
        guard let ref = l.cloud, ref.provider == "dropbox" else { return nil }
        return Cloud.dropboxPage(ref, localPath: localFile(l)?.path)
    }

    /// umark://file?root=dropbox&path=/rel/path — opens on any Mac with that
    /// folder synced; falls back to the absolute path for local-only files.
    static func fileURL(_ l: Link) -> String {
        var c = URLComponents()
        c.scheme = "umark"
        c.host = "file"
        var q: [URLQueryItem] = []
        if let ref = l.cloud {
            q.append(URLQueryItem(name: "root", value: ref.provider))
            q.append(URLQueryItem(name: "path", value: ref.path))
        } else if let p = l.path {
            q.append(URLQueryItem(name: "path", value: p))
        }
        q.append(URLQueryItem(name: "id", value: l.id))
        c.queryItems = q
        return c.url!.absoluteString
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

    /// Resolve an incoming umark:// URL to the local file, or, for a Dropbox
    /// item this Mac doesn't have (no Dropbox here, or not synced), to its
    /// dropbox.com page.
    static func resolve(_ url: URL, store: Store) -> URL? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func q(_ n: String) -> String? { items.first { $0.name == n }?.value }
        if let id = q("id"), let l = store.load().first(where: { $0.id == id }), let f = localFile(l) { return f }
        if let root = q("root"), let path = q("path") {
            let ref = CloudRef(provider: root, path: path)
            if let p = CloudRoots.localPath(for: ref) { return URL(fileURLWithPath: p) }
            if root == "dropbox" { return Cloud.dropboxPage(ref, localPath: nil) }
        }
        if q("root") == nil, let p = q("path"), FileManager.default.fileExists(atPath: p) { return URL(fileURLWithPath: p) }
        return nil
    }
}
