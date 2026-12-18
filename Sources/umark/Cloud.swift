import Foundation

/// Links for files inside a cloud-synced folder that only the owner can open.
/// Talks to each provider with the OAuth token rclone already holds.
///
/// - dropbox:  nothing (umark://dropbox:/… link; shared on dropbox.com).
/// - onedrive: the item's webUrl (only people it's shared with — you).
/// - gdrive:   drive.google.com/open?id=… (private unless shared).
///
/// Other providers (iCloud, Box, …) have no API here. When there's no API or
/// it fails, the caller keeps the umark:// link.
enum Cloud {
    /// Providers whose link ⌃H makes. Dropbox isn't one: see below.
    static let providers: Set<String> = ["onedrive", "gdrive"]

    static func shareLink(for ref: CloudRef, localPath: String) throws -> String {
        switch ref.provider {
        case "onedrive": return try onedrive(ref)
        case "gdrive": return try gdrive(ref, localPath: localPath)
        default: throw CaptureError("\(ref.provider) has no share-link API")
        }
    }

    // MARK: Dropbox
    //
    // ⌃H never calls Dropbox: a Dropbox item gets a umark://dropbox:/… link,
    // which opens the local copy on any Mac that syncs Dropbox and the
    // item's dropbox.com page elsewhere. Sharing is done on that page too:
    // umark makes no shared links itself.

    /// The item's page on dropbox.com, which opens only for someone signed in
    /// to this Dropbox (the owner). Folders open as the folder; files open in
    /// the preview of their parent folder (`?preview=<name>`), the form
    /// dropbox.com itself uses. Both pages carry dropbox.com's Share button:
    /// it has no documented deep link to the Share dialog itself.
    static func dropboxPage(_ ref: CloudRef, isDirectory: Bool) -> String {
        let path = ref.path.count > 1 && ref.path.hasSuffix("/") ? String(ref.path.dropLast()) : ref.path
        let base = "https://www.dropbox.com/home"
        guard path != "/", !path.isEmpty else { return base }
        if isDirectory { return base + pathEncode(path) }
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let q = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#?"))) ?? name
        return base + (parent == "/" ? "" : pathEncode(parent)) + "?preview=" + q
    }

    /// As above, checking the local copy for file vs folder. Without one (a
    /// Mac without Dropbox), the path is taken as a file only when its last
    /// component has an extension.
    static func dropboxPage(_ ref: CloudRef, localPath: String?) -> URL? {
        let dir = localPath.map(isDirectory) ?? (ref.path as NSString).pathExtension.isEmpty
        return URL(string: dropboxPage(ref, isDirectory: dir))
    }

    /// Where a cloud item can be opened on the web, for a Mac without the
    /// item (`umark://` links). Only Dropbox can be addressed by path; the
    /// others get their drive's home, or for Google Drive a search for the
    /// item's name. Nil for providers with no web view (apps' iCloud folders).
    static func webPage(_ ref: CloudRef, localPath: String?) -> URL? {
        let name = ref.path == "/" ? "" : (ref.path as NSString).lastPathComponent
        switch ref.provider {
        case "dropbox": return dropboxPage(ref, localPath: localPath)
        case "icloud": return URL(string: "https://www.icloud.com/iclouddrive/")
        case "onedrive":
            // Personal OneDrive lives on onedrive.live.com; work and school
            // accounts on their organisation's SharePoint, reached via Office.
            return URL(string: ref.account == nil || ref.account == "Personal"
                ? "https://onedrive.live.com/" : "https://www.office.com/launch/onedrive")
        case "gdrive":
            var c = URLComponents(string: "https://drive.google.com/drive/search")!
            c.queryItems = [URLQueryItem(name: "q", value: name)]
            if let a = ref.account, a.contains("@") { c.queryItems!.append(URLQueryItem(name: "authuser", value: a)) }
            return name.isEmpty ? URL(string: "https://drive.google.com/drive/my-drive") : c.url
        case "box": return URL(string: "https://app.box.com/folder/0")
        default: return nil
        }
    }

    // MARK: OneDrive

    static func onedrive(_ ref: CloudRef) throws -> String {
        let remote = try Rclone.remote(type: "onedrive", provider: "onedrive")
        try Rclone.stat(remote, ref.path)
        let token = try Rclone.accessToken(remote)
        let (status, json) = try http("https://graph.microsoft.com/v1.0/me/drive/root:\(pathEncode(ref.path))",
                                      token: token, body: nil)
        guard status == 200, let url = json["webUrl"] as? String else {
            throw CaptureError("OneDrive lookup failed (\(status))")
        }
        return url
    }

    // MARK: Google Drive

    static func gdrive(_ ref: CloudRef, localPath: String) throws -> String {
        // Drive for desktop tags every file with its id.
        if let id = xattr(localPath, "com.google.drivefs.item-id#S") {
            return "https://drive.google.com/open?id=\(id)"
        }
        // rclone's drive remote is rooted at My Drive: Shared drives and Other
        // computers can't be reached by path.
        let real = URL(fileURLWithPath: localPath).resolvingSymlinksInPath().path
        let inMyDrive = CloudRoots.all.contains { r in
            guard r.provider == "gdrive", r.url.lastPathComponent == "My Drive" else { return false }
            let root = r.url.resolvingSymlinksInPath().path
            return real == root || real.hasPrefix(root + "/")
        }
        guard inMyDrive else { throw CaptureError("Drive for desktop gave no file id, and rclone only reaches My Drive") }
        let remote = try Rclone.remote(type: "drive", provider: "gdrive")
        guard let id = try Rclone.stat(remote, ref.path)["ID"] as? String else {
            throw CaptureError("Drive returned no file id")
        }
        return "https://drive.google.com/open?id=\(id)"
    }

    // MARK: helpers

    static func isDirectory(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    static func pathEncode(_ p: String) -> String {
        p.split(separator: "/", omittingEmptySubsequences: false).map {
            $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? String($0)
        }.joined(separator: "/")
    }

    private static func xattr(_ path: String, _ name: String) -> String? {
        let len = getxattr(path, name, nil, 0, 0, 0)
        guard len > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: len)
        guard getxattr(path, name, &buf, len, 0, 0) == len else { return nil }
        return String(decoding: buf, as: UTF8.self)
    }

    private static func http(_ url: String, token: String, body: [String: Any]?) throws -> (Int, [String: Any]) {
        var req = URLRequest(url: URL(string: url)!, timeoutInterval: 15)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let sem = DispatchSemaphore(value: 0)
        var result: (Data?, URLResponse?, Error?)
        URLSession.shared.dataTask(with: req) { result = ($0, $1, $2); sem.signal() }.resume()
        sem.wait()
        if let e = result.2 { throw e }
        let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        let json = (result.0.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        return (status, json)
    }
}

enum Rclone {
    /// GUI apps get a bare PATH, so also look where Homebrew and friends put it.
    static let path: String? = {
        let env = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        let dirs = env + ["/opt/homebrew/bin", "/usr/local/bin", Config.home.path + "/.local/bin", Config.home.path + "/bin"]
        return dirs.map { $0 + "/rclone" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    static func run(_ args: [String], timeout: TimeInterval = 20) throws -> Data {
        guard let path else { throw CaptureError("rclone not found in PATH") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let deadline = DispatchTime.now() + timeout
        DispatchQueue.global().asyncAfter(deadline: deadline) { if p.isRunning { p.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            // The last line is the fatal one; drop its "2026/01/05 09:41:00 CRITICAL: " prefix.
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let last = msg.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
            let reason = last.replacingOccurrences(of: #"^\d{4}/\d\d/\d\d \d\d:\d\d:\d\d\S* +(?:[A-Z]+ *: *)?"#,
                                                   with: "", options: .regularExpression)
            throw CaptureError("rclone \(args.first ?? ""): \(reason.suffix(200))")
        }
        return data
    }

    static func config() throws -> [String: [String: Any]] {
        let data = try run(["config", "dump"])
        return (try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]) ?? [:]
    }

    /// Remote for a provider: config override, else the only remote of that type
    /// whose root is the provider's root.
    static func remote(type: String, provider: String) throws -> String {
        if let r = Config.remoteOverrides[provider] { return r }
        let matches = try config().filter { $0.value["type"] as? String == type && $0.value["root_folder_id"] == nil }
        guard matches.count == 1, let name = matches.first?.key else {
            throw CaptureError(matches.isEmpty
                ? "no rclone \(type) remote (run `rclone config`)"
                : "several rclone \(type) remotes; set remotes.\(provider) in ~/.config/umark/config.json")
        }
        return name
    }

    @discardableResult
    static func stat(_ remote: String, _ path: String) throws -> [String: Any] {
        let data = try run(["lsjson", "--stat", "\(remote):\(path)"])
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    static func accessToken(_ remote: String) throws -> String {
        guard let tokenJSON = try config()[remote]?["token"] as? String,
              let t = try JSONSerialization.jsonObject(with: Data(tokenJSON.utf8)) as? [String: Any],
              let access = t["access_token"] as? String else {
            throw CaptureError("rclone remote \(remote) has no token")
        }
        return access
    }
}
