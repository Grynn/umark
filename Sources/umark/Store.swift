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
}

/// Append-only JSONL log, one file per Mac, in a synced folder. Each Mac only
/// ever writes its own file, so Dropbox/iCloud never see conflicting edits;
/// readers merge every `links-*.jsonl` they find.
final class Store {
    private struct Entry: Codable {
        var op: String        // "add" | "del"
        var link: Link?
        var url: String?      // for "del": every record with this url
        var at: Date
    }

    let dir: URL
    private let file: URL
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init(dir: URL) {
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let host = Config.hostName.replacingOccurrences(of: "/", with: "-")
        file = dir.appendingPathComponent("links-\(host).jsonl")
    }

    func add(_ link: Link) { append(Entry(op: "add", link: link, url: nil, at: Date())) }
    func delete(url: String) { append(Entry(op: "del", link: nil, url: url, at: Date())) }

    /// All live links, newest first, one per url.
    func load() -> [Link] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var entries: [Entry] = []
        for f in files where f.lastPathComponent.hasPrefix("links-") && f.pathExtension == "jsonl" {
            guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") where !line.isEmpty {
                if let e = try? decoder.decode(Entry.self, from: Data(line.utf8)) { entries.append(e) }
            }
        }
        entries.sort { $0.at < $1.at }
        var byURL: [String: Link] = [:]
        for e in entries {
            if e.op == "add", let l = e.link { byURL[l.url] = l }
            if e.op == "del", let u = e.url { byURL[u] = nil }
        }
        return byURL.values.sorted { $0.created > $1.created }
    }

    /// A previously made share link for the same cloud file, so repeat captures
    /// don't hit the provider again. Older builds could store the owner-only
    /// dropbox.com/home fallback as a success; those don't count.
    func existingShare(for ref: CloudRef) -> String? {
        load().first {
            $0.cloud == ref && $0.kind == .cloud && $0.note == nil && !$0.url.hasPrefix("https://www.dropbox.com/home")
        }?.url
    }

    private func append(_ e: Entry) {
        guard var data = try? encoder.encode(e) else { return }
        data.append(0x0A)
        if let h = try? FileHandle(forWritingTo: file) {
            h.seekToEndOfFile()
            h.write(data)
            try? h.close()
        } else {
            try? data.write(to: file)
        }
    }
}
