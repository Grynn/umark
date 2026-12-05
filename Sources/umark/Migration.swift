import Foundation

/// The two places umark keeps the history by default. Raw values match
/// `CloudRef.provider`.
enum StoreProvider: String, Codable {
    case icloud, dropbox

    var name: String { self == .icloud ? "iCloud Drive" : "Dropbox" }
    var other: StoreProvider { self == .icloud ? .dropbox : .icloud }
    /// The history's folder inside the provider's root. Dropbox keeps the
    /// `Apps/umark` that every earlier version used.
    var folder: String { self == .icloud ? "/umark" : "/Apps/umark" }
}

/// The provider roots on this Mac. Passed in rather than looked up, so tests
/// run against temporary folders and never touch ~/Library or Dropbox.
struct StoreRoots {
    var dropbox: URL?
    var icloud: URL?

    static func current() -> StoreRoots {
        let icloud = Config.home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        return StoreRoots(dropbox: CloudRoots.all.first { $0.provider == "dropbox" }?.url,
                          icloud: FileManager.default.fileExists(atPath: icloud.path) ? icloud : nil)
    }

    func root(_ p: StoreProvider) -> URL? { p == .icloud ? icloud : dropbox }

    /// The history folder for `p` (or `path` inside it), if `p` is on this Mac.
    func dir(_ p: StoreProvider, path: String? = nil) -> URL? {
        let rel = (path ?? p.folder).drop { $0 == "/" }
        return root(p).map { rel.isEmpty ? $0 : $0.appendingPathComponent(String(rel)) }
    }

    /// Which provider `dir` is in. Real paths are compared, because ~/Dropbox
    /// is a symlink to ~/Library/CloudStorage/Dropbox.
    func provider(of dir: URL) -> StoreProvider? {
        [StoreProvider.icloud, .dropbox].first { p in root(p).map { Self.inside(dir, $0) } ?? false }
    }

    /// When config.json names no store. iCloud Drive is preferred, but a
    /// history already in Dropbox (the default before iCloud was) stays there
    /// until the user moves it: switching silently would show an empty list
    /// and split the history between Macs.
    func defaultStore() -> URL? {
        if let d = dir(.dropbox), Store.hasHistory(d) { return d }
        return dir(.icloud) ?? dir(.dropbox)
    }

    /// The real path. Foundation's resolvingSymlinksInPath leaves a path
    /// alone when it doesn't exist yet (a target folder before the move), so
    /// resolve the longest existing ancestor with realpath and append the rest.
    static func canonical(_ u: URL) -> String {
        var head = u.standardizedFileURL.path
        var tail: [String] = []
        while head != "/", !FileManager.default.fileExists(atPath: head) {
            tail.insert((head as NSString).lastPathComponent, at: 0)
            head = (head as NSString).deletingLastPathComponent
        }
        let real = realpath(head, nil).map { p in defer { free(p) }; return String(cString: p) } ?? head
        return tail.reduce(real) { ($0 as NSString).appendingPathComponent($1) }
    }

    static func inside(_ u: URL, _ root: URL) -> Bool {
        let p = canonical(u), r = canonical(root)
        return p == r || p.hasPrefix(r + "/")
    }
}

/// Left in the old folder after a move. Older versions ignore it (they read
/// only `links-*.jsonl`, which stay); this version on other Macs follows it
/// on launch.
struct MoveMarker: Codable, Equatable {
    static let fileName = "MOVED.json"

    var provider: StoreProvider
    var path: String           // the new folder, relative to the provider root
    var at: Date
    var host: String?          // the Mac that moved it
    var note: String?          // for people who open the folder

    static func read(_ dir: URL) -> MoveMarker? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)) else { return nil }
        return try? decoder.decode(MoveMarker.self, from: data)
    }

    func write(to dir: URL) throws {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try e.encode(self).write(to: dir.appendingPathComponent(Self.fileName), options: .atomic)
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

/// Moves the history between folders: copy and merge every Mac's file,
/// check the copy, then switch. The old files are never deleted, since older
/// versions on other Macs still read and write them.
enum Migration {
    /// Every move and marker-follow runs here, one at a time, off main.
    static let queue = DispatchQueue(label: "umark.migration", qos: .userInitiated)

    struct Move: Equatable {
        var from: URL
        var to: URL
        var provider: StoreProvider   // where `to` is
        var path: String              // `to` relative to that provider's root
    }

    struct Outcome {
        var links: Int
        var warning: String?
    }

    enum Failure: Error, CustomStringConvertible {
        case sameFolder
        case notDownloaded(String, [String])
        case unreadable(String)
        case mismatch(String)

        var description: String {
            switch self {
            case .sameFolder: return "The history is already there."
            case let .notDownloaded(dir, names):
                return "\(names.count) history file(s) in \"\(dir)\" aren't on this Mac yet or can't be read (\(names.joined(separator: ", "))). Nothing was moved. Try again once they've downloaded."
            case .unreadable(let f): return "Couldn't read \"\(f)\". Nothing was moved."
            case .mismatch(let why): return "The copy didn't check out: \(why). Nothing was switched; the history is still where it was."
            }
        }
    }

    /// The move this Mac should follow, if the current folder has a
    /// MOVED.json whose target folder exists here. A target that has itself
    /// been moved away since (a newer marker there) is left alone, which
    /// stops two Macs bouncing between folders while a marker syncs.
    static func pending(in dir: URL, roots: StoreRoots) -> Move? {
        guard let m = MoveMarker.read(dir), let to = roots.dir(m.provider, path: m.path) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: to.path, isDirectory: &isDir), isDir.boolValue,
              StoreRoots.canonical(to) != StoreRoots.canonical(dir) else { return nil }
        if let back = MoveMarker.read(to), back.at >= m.at { return nil }
        return Move(from: dir, to: to, provider: m.provider, path: m.path)
    }

    /// Runs a move. `commit` switches the live store and config.json; it
    /// receives `finalSync`, which re-copies this Mac's own file and must run
    /// under the store's write lock (`Store.relocate`), so a link captured
    /// during the copy isn't left behind. `marker` is true for a move the user
    /// asked for, false when following another Mac's marker.
    @discardableResult
    static func run(_ m: Move, ownFile: String, marker: Bool, host: String = Config.hostName,
                    timeout: TimeInterval = 60, now: Date = Date(),
                    commit: (_ finalSync: () throws -> Void) throws -> Void) throws -> Outcome {
        let fm = FileManager.default
        guard StoreRoots.canonical(m.from) != StoreRoots.canonical(m.to) else { throw Failure.sameFolder }
        try fm.createDirectory(at: m.to, withIntermediateDirectories: true)

        // Both sides must be fully local: an evicted file read as empty would
        // be copied as nothing, or would make every line look new.
        let source = Store.download(m.from, timeout: timeout)
        guard source.missing.isEmpty else { throw Failure.notDownloaded(display(m.from), source.missing) }
        let before = Store.download(m.to, timeout: timeout)
        guard before.missing.isEmpty else { throw Failure.notDownloaded(display(m.to), before.missing) }

        for name in source.files.keys.sorted() {
            try merge(name, lines: source.files[name] ?? [], into: m.to)
        }
        let links = try verify(source: source, before: before, target: m.to)

        try commit {
            let f = m.from.appendingPathComponent(ownFile)
            guard fm.fileExists(atPath: f.path) else { return }
            guard let data = try? Data(contentsOf: f) else { throw Failure.unreadable(f.path) }
            try merge(ownFile, lines: Store.lines(data), into: m.to)
        }

        guard marker else { return Outcome(links: links) }
        // The target is live again, so a marker left there by an earlier move
        // away from it would send other Macs back out.
        try? fm.removeItem(at: m.to.appendingPathComponent(MoveMarker.fileName))
        let note = "umark moved this history to \(m.provider.name)\(m.path). Older umark versions keep using the files here; newer ones on other Macs read this file and follow."
        do {
            try MoveMarker(provider: m.provider, path: m.path, at: now, host: host, note: note).write(to: m.from)
        } catch {
            return Outcome(links: links, warning: "Other Macs won't follow automatically (couldn't write \(MoveMarker.fileName): \(error.localizedDescription)). Move them in their Settings.")
        }
        return Outcome(links: links)
    }

    /// The target file's lines followed by the source lines it lacks.
    static func combined(_ existing: [String], _ incoming: [String]) -> (all: [String], added: [String]) {
        var seen = Set(existing)
        var added: [String] = []
        for l in incoming where seen.insert(l).inserted { added.append(l) }
        return (existing + added, added)
    }

    /// Appends to `dir/name` the lines it doesn't have yet. Appending, rather
    /// than rewriting, is what an older umark still writing that same file
    /// does too, so the two don't overwrite each other.
    static func merge(_ name: String, lines: [String], into dir: URL) throws {
        let f = dir.appendingPathComponent(name)
        let exists = FileManager.default.fileExists(atPath: f.path)
        var existing = Data()
        if exists {
            guard let d = try? Data(contentsOf: f) else { throw Failure.unreadable(f.path) }
            existing = d
        }
        let added = combined(Store.lines(existing), lines).added
        guard !added.isEmpty else { return }
        var out = Data()
        // A last line without its newline (cut off mid-sync) mustn't swallow ours.
        if let last = existing.last, last != 0x0A { out.append(0x0A) }
        out.append(Data((added.joined(separator: "\n") + "\n").utf8))
        if exists {
            let h = try FileHandle(forWritingTo: f)
            defer { try? h.close() }
            try h.seekToEnd()
            try h.write(contentsOf: out)
        } else {
            try out.write(to: f, options: .atomic)
        }
    }

    /// Reads the target back from disk and checks that every source line is
    /// in the file of the same name, and that the merged history equals the
    /// source's merged with what the target already held (just the source's,
    /// for a fresh target). Returns the number of links.
    static func verify(source: Store.Snapshot, before: Store.Snapshot, target: URL) throws -> Int {
        let after = Store.read(target)
        guard after.missing.isEmpty else { throw Failure.notDownloaded(display(target), after.missing) }
        for (name, lines) in source.files {
            let have = Set(after.files[name] ?? [])
            let lost = lines.filter { !have.contains($0) }.count
            if lost > 0 { throw Failure.mismatch("\(name) is missing \(lost) line(s) in the new folder") }
        }
        var expected = before.files
        for (name, lines) in source.files { expected[name] = combined(before.files[name] ?? [], lines).all }
        let want = Store.reduce(expected), got = Store.reduce(after.files)
        guard Set(want) == Set(got) else {
            throw Failure.mismatch("the new folder reads back \(got.count) links, expected \(want.count)")
        }
        return got.count
    }

    static func display(_ u: URL) -> String { (u.path as NSString).abbreviatingWithTildeInPath }
}
