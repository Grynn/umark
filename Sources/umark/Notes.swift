import AppKit
import SQLite3

/// Apple Notes: a link to the selected note.
///
/// The best link is the one Notes itself makes for note-to-note links (Edit ›
/// Add Link…): `applenotes:note/<uuid>?ownerIdentifier=<iCloud user record>`,
/// which opens the note on any Mac, iPhone or iPad on the same iCloud account.
/// AppleScript only gives the Core Data id (`x-coredata://<store>/ICNote/p<pk>`),
/// so the uuid and owner come from Notes' database, which needs Full Disk
/// Access. Without it the link is umark://note?id=…, which umark opens through
/// AppleScript on this Mac only.
enum Notes {
    static let bundleID = "com.apple.Notes"
    static let database = Config.home.appendingPathComponent("Library/Group Containers/group.com.apple.notes/NoteStore.sqlite")

    static func capture() throws -> Captured {
        let r = try Script.runList("""
        tell application id "\(bundleID)"
            set s to selection
            if (count of s) = 0 then error "no note selected"
            set n to item 1 of s
            return {id of n, name of n}
        end tell
        """)
        guard r.count == 2, !r[0].isEmpty else { throw CaptureError("no note selected") }
        let title = r[1].isEmpty ? "Note" : r[1]
        do {
            return .web(url: try appleNotesURL(coreDataID: r[0]), title: title)
        } catch {
            return .web(url: umarkURL(coreDataID: r[0]), title: title, note: "this-Mac link: \(error)")
        }
    }

    /// x-coredata://<store uuid>/ICNote/p<pk> -> applenotes:note/<note uuid>?ownerIdentifier=<iCloud user record>
    static func appleNotesURL(coreDataID: String) throws -> String {
        guard let u = URL(string: coreDataID), u.scheme == "x-coredata", let store = u.host,
              u.pathComponents.count == 3, u.pathComponents[1] == "ICNote",
              u.lastPathComponent.hasPrefix("p"), let pk = Int64(u.lastPathComponent.dropFirst())
        else { throw CaptureError("not an iCloud note") }   // e.g. IMAPNote: notes kept in a mail account

        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw unreadable(db)
        }
        sqlite3_busy_timeout(db, 1000)

        func rows(_ sql: String, _ bind: Int64? = nil) throws -> [[String?]] {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { throw unreadable(db) }
            defer { sqlite3_finalize(st) }
            if let bind { sqlite3_bind_int64(st, 1, bind) }
            var out: [[String?]] = []
            while true {
                let rc = sqlite3_step(st)
                if rc == SQLITE_DONE { return out }
                guard rc == SQLITE_ROW else { throw unreadable(db) }
                out.append((0..<sqlite3_column_count(st)).map { i in
                    sqlite3_column_text(st, i).map { String(cString: $0) }
                })
            }
        }

        // The id is only meaningful against the store it came from.
        guard try rows("SELECT Z_UUID FROM Z_METADATA").contains(where: { $0[0]?.caseInsensitiveCompare(store) == .orderedSame })
        else { throw CaptureError("note is from another Notes store") }

        let note = try rows("""
            SELECT ZIDENTIFIER, ZZONEOWNERNAME FROM ZICCLOUDSYNCINGOBJECT
            WHERE Z_PK = ? AND Z_ENT = (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'ICNote')
            """, pk)
        guard let uuid = note.first?[0], !uuid.isEmpty else { throw CaptureError("note not found in Notes' database") }

        // A note in someone else's shared folder belongs to that zone's owner;
        // otherwise to the iCloud user of the note's account. Core Data numbers
        // the account relationship's column (ZACCOUNT7 today), so try them all.
        var owner = note.first?[1] ?? ""
        if owner.isEmpty || owner == "__defaultOwner__" {
            let accountColumns = try rows("PRAGMA table_info(ZICCLOUDSYNCINGOBJECT)").compactMap { $0[1] }
                .filter { $0.range(of: #"^ZACCOUNT\d*$"#, options: .regularExpression) != nil }
            guard !accountColumns.isEmpty else { throw CaptureError("unknown Notes database layout") }
            owner = try rows("""
                SELECT a.ZUSERRECORDNAME FROM ZICCLOUDSYNCINGOBJECT a, ZICCLOUDSYNCINGOBJECT n
                WHERE n.Z_PK = ? AND a.Z_ENT = (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'ICAccount')
                  AND a.Z_PK IN (\(accountColumns.map { "n." + $0 }.joined(separator: ", ")))
                  AND a.ZUSERRECORDNAME IS NOT NULL
                """, pk).first?[0] ?? ""
        }
        guard !owner.isEmpty else { throw CaptureError("note isn't in iCloud (On My Mac?)") }

        var c = URLComponents()
        c.scheme = "applenotes"
        c.path = "note/" + uuid.lowercased()
        c.queryItems = [URLQueryItem(name: "ownerIdentifier", value: owner)]
        return c.url!.absoluteString
    }

    /// Without Full Disk Access, opening the store fails with SQLITE_CANTOPEN;
    /// only then is the fix to grant it.
    private static func unreadable(_ db: OpaquePointer?) -> CaptureError {
        guard let db else { return CaptureError("Notes database: can't open") }
        if sqlite3_errcode(db) == SQLITE_CANTOPEN { return CaptureError("give umark Full Disk Access for links that open on every device") }
        return CaptureError("Notes database: \(String(cString: sqlite3_errmsg(db)))")
    }

    static func umarkURL(coreDataID: String) -> String {
        var c = URLComponents()
        c.scheme = "umark"
        c.host = "note"
        c.queryItems = [URLQueryItem(name: "id", value: coreDataID)]
        return c.url!.absoluteString
    }

    /// Opens a umark://note link. Runs on Script.queue.
    static func show(_ url: URL) throws {
        guard let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "id" })?.value else { throw CaptureError("no note id") }
        _ = try Script.run("""
        tell application id "\(bundleID)"
            show note id \(Script.quote(id))
            activate
        end tell
        """)
    }
}
