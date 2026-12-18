import Foundation

/// Optional overrides live in ~/.config/umark/config.json:
/// {
///   "store": "~/Library/CloudStorage/Dropbox/Apps/umark",
///   "remotes": { "dropbox": "dbx", "onedrive": "od", "gdrive": "gd" }
/// }
/// Anything missing is auto-detected. Moving the history in Settings writes
/// "store" here.
enum Config {
    private struct File: Decodable {
        var store: String?
        var remotes: [String: String]?
    }

    static let fileURL = home.appendingPathComponent(".config/umark/config.json")

    private static let file: File = {
        guard let data = try? Data(contentsOf: fileURL) else { return File() }
        do { return try JSONDecoder().decode(File.self, from: data) } catch {
            fatalError("umark: bad \(fileURL.path): \(error)")
        }
    }()

    static let home = FileManager.default.homeDirectoryForCurrentUser

    static let hostName: String = Host.current().localizedName ?? ProcessInfo.processInfo.hostName

    static func expand(_ p: String) -> URL {
        URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
    }

    private static let lock = NSLock()
    private static var current: URL?

    /// Where the history lives: "store" from config.json, else the default
    /// for this Mac (`StoreRoots.defaultStore`). Changes when the history
    /// moves, which also writes "store", so the choice sticks.
    static var storeDir: URL {
        lock.withLock {
            if let c = current { return c }
            guard let u = file.store.map(expand) ?? StoreRoots.current().defaultStore() else {
                fatalError("umark: no Dropbox or iCloud Drive folder found; set \"store\" in ~/.config/umark/config.json")
            }
            current = u
            return u
        }
    }

    /// Points config.json at `dir` and makes it the current store.
    static func save(store dir: URL) throws {
        try writeStore(dir, file: fileURL)
        lock.withLock { current = dir }
    }

    /// Sets "store" in a config file, keeping every other key as it was. The
    /// value stays a plain path, which is all older versions understand.
    static func writeStore(_ dir: URL, file: URL) throws {
        // Dotfile setups often symlink config files; write through the link.
        let target = file.resolvingSymlinksInPath()
        var obj: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: target.path) {
            // A file we can't parse is the user's to fix, not ours to replace.
            guard let o = try JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: target.path])
            }
            obj = o
        }
        obj["store"] = (dir.path as NSString).abbreviatingWithTildeInPath
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        try data.write(to: target, options: .atomic)
    }

    static var remoteOverrides: [String: String] { file.remotes ?? [:] }
}

/// Locally synced cloud folders and the provider each belongs to.
struct CloudRoot {
    let provider: String
    let url: URL
    var account: String? = nil
}

enum CloudRoots {
    /// Earlier roots win when roots nest (My Drive inside the Google Drive
    /// account folder, CloudDocs inside Mobile Documents).
    static let all: [CloudRoot] = {
        var roots: [CloudRoot] = []
        let fm = FileManager.default
        let cs = Config.home.appendingPathComponent("Library/CloudStorage")
        for name in ((try? fm.contentsOfDirectory(atPath: cs.path)) ?? []).sorted() {
            let u = cs.appendingPathComponent(name)
            // Stale File Provider domains linger as unreadable folders.
            guard (try? fm.contentsOfDirectory(atPath: u.path)) != nil, let provider = provider(forCloudStorage: name)
            else { continue }
            let acct = account(forCloudStorage: name)
            if provider == "gdrive" {
                roots.append(CloudRoot(provider: provider, url: u.appendingPathComponent("My Drive"), account: acct))
            }
            // For Google Drive: Shared drives and Other computers, beside My Drive.
            roots.append(CloudRoot(provider: provider, url: u, account: acct))
        }
        let mobile = Config.home.appendingPathComponent("Library/Mobile Documents")
        let icloud = mobile.appendingPathComponent("com~apple~CloudDocs")
        if fm.fileExists(atPath: icloud.path) { roots.append(CloudRoot(provider: "icloud", url: icloud)) }
        // Apps' own iCloud folders: Obsidian vaults, iA Writer, …
        if fm.fileExists(atPath: mobile.path) { roots.append(CloudRoot(provider: "icloudapps", url: mobile)) }
        return roots
    }()

    /// Provider for a folder in ~/Library/CloudStorage: the known ones by
    /// name, others (Box-Box, ProtonDrive-…, SynologyDrive-…) by the part
    /// before the first "-". iCloud Drive's real root is Mobile Documents.
    static func provider(forCloudStorage name: String) -> String? {
        if name.hasPrefix(".") || name.hasPrefix("iCloudDrive") { return nil }
        if name == "Dropbox" || name.hasPrefix("Dropbox-") || name.hasPrefix("Dropbox (") { return "dropbox" }
        if name.hasPrefix("OneDrive") { return "onedrive" }
        if name.hasPrefix("GoogleDrive-") { return "gdrive" }
        let p = String(name.prefix { $0 != "-" }).lowercased().filter { $0.isLetter || $0.isNumber }
        return p.isEmpty ? nil : p
    }

    /// The account part of a ~/Library/CloudStorage folder name: after the
    /// first "-" (Dropbox-Work, OneDrive-Personal, GoogleDrive-<email>) or in
    /// the parentheses of "Dropbox (Personal)". Nil for a bare name.
    static func account(forCloudStorage name: String) -> String? {
        if let open = name.firstIndex(of: "("), name.hasSuffix(")") {
            let a = name[name.index(after: open)..<name.index(before: name.endIndex)].trimmingCharacters(in: .whitespaces)
            return a.isEmpty ? nil : a
        }
        guard let dash = name.firstIndex(of: "-") else { return nil }
        let a = String(name[name.index(after: dash)...])
        return a.isEmpty ? nil : a
    }

    /// Map an absolute path to (provider, root-relative path, account).
    static func ref(for path: String) -> CloudRef? {
        let p = canonical(path)
        for r in all {
            let root = canonical(r.url.path)
            if p == root || p.hasPrefix(root + "/") {
                let rel = String(p.dropFirst(root.count))
                return CloudRef(provider: r.provider, path: rel.isEmpty ? "/" : rel, account: r.account)
            }
        }
        return nil
    }

    /// Resolve a CloudRef against this Mac's copy of that provider.
    static func localPath(for ref: CloudRef) -> String? {
        // The named account's folder first, then any of the provider's: the
        // same Dropbox can sync under different folder names on two Macs.
        let roots = all.filter { $0.provider == ref.provider }
        for r in roots.filter({ $0.account == ref.account }) + roots.filter({ $0.account != ref.account }) {
            let p = r.url.path + (ref.path == "/" ? "" : ref.path)
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        return nil
    }

    /// ~/Dropbox is a symlink to ~/Library/CloudStorage/Dropbox; compare real paths.
    private static func canonical(_ p: String) -> String {
        URL(fileURLWithPath: p).resolvingSymlinksInPath().path
    }
}
