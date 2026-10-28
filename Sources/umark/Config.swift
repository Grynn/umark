import Foundation

/// Optional overrides live in ~/.config/umark/config.json:
/// {
///   "store": "~/Library/CloudStorage/Dropbox/Apps/umark",
///   "remotes": { "dropbox": "dbx", "onedrive": "od", "gdrive": "gd" }
/// }
/// Anything missing is auto-detected.
enum Config {
    private struct File: Decodable {
        var store: String?
        var remotes: [String: String]?
    }

    private static let file: File = {
        let url = home.appendingPathComponent(".config/umark/config.json")
        guard let data = try? Data(contentsOf: url) else { return File() }
        do { return try JSONDecoder().decode(File.self, from: data) } catch {
            fatalError("umark: bad \(url.path): \(error)")
        }
    }()

    static let home = FileManager.default.homeDirectoryForCurrentUser

    static let hostName: String = Host.current().localizedName ?? ProcessInfo.processInfo.hostName

    static func expand(_ p: String) -> URL {
        URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
    }

    /// Store in Dropbox when it exists (it's on every Mac), else iCloud Drive.
    static let storeDir: URL = {
        if let s = file.store { return expand(s) }
        if let dbx = CloudRoots.all.first(where: { $0.provider == "dropbox" }) {
            return dbx.url.appendingPathComponent("Apps/umark")
        }
        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if FileManager.default.fileExists(atPath: icloud.path) {
            return icloud.appendingPathComponent("umark")
        }
        fatalError("umark: no Dropbox or iCloud Drive folder found; set \"store\" in ~/.config/umark/config.json")
    }()

    static var remoteOverrides: [String: String] { file.remotes ?? [:] }
}

/// Locally synced cloud folders and the provider each belongs to.
struct CloudRoot {
    let provider: String
    let url: URL
}

enum CloudRoots {
    static let all: [CloudRoot] = {
        var roots: [CloudRoot] = []
        let fm = FileManager.default
        let cs = Config.home.appendingPathComponent("Library/CloudStorage")
        for name in (try? fm.contentsOfDirectory(atPath: cs.path)) ?? [] {
            let u = cs.appendingPathComponent(name)
            if name == "Dropbox" || name.hasPrefix("Dropbox-") || name.hasPrefix("Dropbox (") {
                roots.append(CloudRoot(provider: "dropbox", url: u))
            } else if name.hasPrefix("OneDrive") {
                roots.append(CloudRoot(provider: "onedrive", url: u))
            } else if name.hasPrefix("GoogleDrive-") {
                roots.append(CloudRoot(provider: "gdrive", url: u.appendingPathComponent("My Drive")))
            }
        }
        let icloud = Config.home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if fm.fileExists(atPath: icloud.path) { roots.append(CloudRoot(provider: "icloud", url: icloud)) }
        return roots
    }()

    /// Map an absolute path to (provider, root-relative path).
    static func ref(for path: String) -> CloudRef? {
        let p = canonical(path)
        for r in all {
            let root = canonical(r.url.path)
            if p == root || p.hasPrefix(root + "/") {
                let rel = String(p.dropFirst(root.count))
                return CloudRef(provider: r.provider, path: rel.isEmpty ? "/" : rel)
            }
        }
        return nil
    }

    /// Resolve a CloudRef against this Mac's copy of that provider.
    static func localPath(for ref: CloudRef) -> String? {
        for r in all where r.provider == ref.provider {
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
