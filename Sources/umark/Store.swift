import Foundation

/// One captured link. `url` is the thing that goes on the clipboard: a web URL
/// whenever one exists, otherwise a self-describing `umark://` file link.
struct Link: Codable, Identifiable, Hashable {
    var id: String
    var created: Date
    var host: String          // Mac that captured it
    var app: String           // bundle id of the source app
    var appName: String
    var title: String
    var url: String
    var kind: Kind
    var path: String?         // absolute local path at capture time (files only)
    var cloud: CloudRef?      // cloud root + root-relative path (files only)
    var bookmark: Data?       // security bookmark, only meaningful on `host`
    var note: String?         // e.g. "share link failed: …"

    enum Kind: String, Codable { case web, roam, file, cloud }

    var markdown: String { "[\(title.replacingOccurrences(of: "]", with: "\\]"))](\(url))" }
}

struct CloudRef: Codable, Hashable {
    var provider: String      // dropbox | onedrive | gdrive | icloud
    var path: String          // relative to the provider root, leading "/"
    /// Which of the provider's accounts, when the folder name says: "Work"
    /// for Dropbox-Work, "Personal" for OneDrive-Personal, the address for
    /// GoogleDrive-<email>. Nil for a plain "Dropbox" and for iCloud.
    var account: String? = nil
}

/// Append-only JSONL log, one file per Mac, in a synced folder. Each Mac only
/// ever writes its own file, so Dropbox/iCloud never see conflicting edits;
/// readers merge every `links-*.jsonl` they find.
final class Store {
    struct Entry: Codable {
        var op: String        // "add" | "del"
        var link: Link?
        var url: String?      // for "del": every record with this url
        var at: Date
    }

    /// The history files in a folder, by file name, as lines. `missing` names
    /// files that exist but weren't read: evicted by iCloud (still
    /// downloading) or unreadable. They must never pass for empty files.
    struct Snapshot {
        var files: [String: [String]] = [:]
        var missing: [String] = []
    }

    // `dir` changes when the history moves (Settings, or following another
    // Mac's MOVED.json), while captures on Script.queue and the list on main
    // keep using this same Store. The lock also keeps an append from landing
    // in the old folder after a move has made its last copy.
    private let lock = NSLock()
    private var _dir: URL
    private var _incomplete: [String] = []
    var dir: URL { lock.withLock { _dir } }
    /// History files the last `load()` couldn't read, so the list may be short.
    var incomplete: [String] { lock.withLock { _incomplete } }
    /// This Mac's own file name, the same in every folder the history moves to.
    let fileName: String
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    init(dir: URL, host: String = Config.hostName) {
        _dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileName = Store.fileName(host: host)
    }

    static func fileName(host: String) -> String { "links-\(host.replacingOccurrences(of: "/", with: "-")).jsonl" }

    static func isHistoryFile(_ name: String) -> Bool { name.hasPrefix("links-") && name.hasSuffix(".jsonl") }

    func add(_ link: Link) { append(Entry(op: "add", link: link, url: nil, at: Date())) }
    func delete(url: String) { append(Entry(op: "del", link: nil, url: url, at: Date())) }

    /// All live links, newest first, one per url. Doesn't wait for evicted
    /// iCloud files (it runs on main): it starts their download and lists
    /// them in `incomplete`.
    func load() -> [Link] {
        let s = Store.read(dir)
        lock.withLock { _incomplete = s.missing }
        if !s.missing.isEmpty { NSLog("umark: history files not on this Mac yet: \(s.missing.joined(separator: ", "))") }
        return Store.reduce(s.files)
    }

    /// Switches to `newDir`. `body` runs first, under the same lock as
    /// add/delete, so it can copy this Mac's file knowing nothing more will be
    /// appended to the old one. If it throws, nothing changes.
    func relocate(to newDir: URL, _ body: () throws -> Void) rethrows {
        lock.lock()
        defer { lock.unlock() }
        try body()
        try? FileManager.default.createDirectory(at: newDir, withIntermediateDirectories: true)
        _dir = newDir
    }

    /// Reads every history file in `dir` without blocking on the network.
    /// iCloud evicts files it thinks are unused ("Optimize Mac Storage").
    /// Since macOS 14 an evicted file keeps its name but is dataless, and
    /// reading it blocks until it downloads; before that it was replaced by a
    /// hidden `.links-….jsonl.icloud` placeholder. Both start downloading here
    /// and are reported in `missing`.
    static func read(_ dir: URL) -> Snapshot {
        let fm = FileManager.default
        let key = URLResourceKey.ubiquitousItemDownloadingStatusKey
        // No .skipsHiddenFiles: the placeholders are hidden.
        let urls = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [key])) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let names = Set(urls.map(\.lastPathComponent))
        var s = Snapshot()
        for u in urls {
            let name = u.lastPathComponent
            if let real = placeholderTarget(name) {
                if !names.contains(real) {
                    try? fm.startDownloadingUbiquitousItem(at: dir.appendingPathComponent(real))
                    s.missing.append(real)
                }
                continue
            }
            guard isHistoryFile(name) else { continue }
            if (try? u.resourceValues(forKeys: [key]))?.ubiquitousItemDownloadingStatus == .notDownloaded {
                try? fm.startDownloadingUbiquitousItem(at: u)
                s.missing.append(name)
                continue
            }
            guard let data = try? Data(contentsOf: u) else { s.missing.append(name); continue }
            s.files[name] = lines(data)
        }
        return s
    }

    /// Polls `read` until every file is local or `timeout` passes. For
    /// background work only.
    static func download(_ dir: URL, timeout: TimeInterval) -> Snapshot {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let s = read(dir)
            if s.missing.isEmpty || Date() >= deadline { return s }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    /// Whether `dir` holds any history, downloaded or not.
    static func hasHistory(_ dir: URL) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.contains { isHistoryFile($0) || placeholderTarget($0) != nil }
    }

    /// `.links-X.jsonl.icloud` → `links-X.jsonl`.
    static func placeholderTarget(_ name: String) -> String? {
        guard name.hasPrefix("."), name.hasSuffix(".icloud") else { return nil }
        let real = String(name.dropFirst().dropLast(".icloud".count))
        return isHistoryFile(real) ? real : nil
    }

    static func lines(_ data: Data) -> [String] {
        String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// Replays the log: files in name order, entries by time, ties in file
    /// order. The fixed order makes two copies of the same lines give the
    /// same links, which the move's verify step relies on.
    static func reduce(_ files: [String: [String]]) -> [Link] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var entries: [Entry] = []
        for name in files.keys.sorted() {
            for line in files[name] ?? [] {
                if let e = try? decoder.decode(Entry.self, from: Data(line.utf8)) { entries.append(e) }
            }
        }
        let ordered = entries.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
        var byURL: [String: Link] = [:]
        for (_, e) in ordered {
            if e.op == "add", let l = e.link { byURL[l.url] = l }
            if e.op == "del", let u = e.url { byURL[u] = nil }
        }
        return byURL.values.sorted { $0.created > $1.created }
    }

    /// A previously made share link for the same cloud file, so repeat captures
    /// don't hit the provider again. Dropbox doesn't use this: its owner-only
    /// dropbox.com/home link is made locally every time, and older shared
    /// links in the history are left alone.
    func existingShare(for ref: CloudRef) -> String? {
        load().first {
            $0.cloud == ref && $0.kind == .cloud && $0.note == nil && !$0.url.hasPrefix("https://www.dropbox.com/home")
        }?.url
    }

    private func append(_ e: Entry) {
        guard var data = try? encoder.encode(e) else { return }
        data.append(0x0A)
        lock.lock()
        defer { lock.unlock() }
        let file = _dir.appendingPathComponent(fileName)
        if let h = try? FileHandle(forWritingTo: file) {
            h.seekToEndOfFile()
            h.write(data)
            try? h.close()
        } else {
            try? data.write(to: file)
        }
    }
}
