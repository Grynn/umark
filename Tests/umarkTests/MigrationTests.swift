import XCTest
@testable import umark

// Everything here runs in a temporary folder with made-up providers, Macs
// and links; nothing touches ~/Library, Dropbox or the real config.json.

final class MigrationTests: XCTestCase {
    private var tmp: URL!
    private var roots: StoreRoots!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        tmp = fm.temporaryDirectory.appendingPathComponent("umark-tests-\(UUID().uuidString)")
        let dbx = tmp.appendingPathComponent("Dropbox"), icloud = tmp.appendingPathComponent("CloudDocs")
        try fm.createDirectory(at: dbx, withIntermediateDirectories: true)
        try fm.createDirectory(at: icloud, withIntermediateDirectories: true)
        roots = StoreRoots(dropbox: dbx, icloud: icloud)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: tmp) }

    // MARK: fixtures

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    private func add(_ n: Int, host: String = "Mac A", at: Int? = nil) -> String {
        let t = Date(timeIntervalSince1970: TimeInterval(1_800_000_000 + (at ?? n)))
        let l = Link(id: "id\(n)", created: t, host: host, app: "com.example.app", appName: "Example",
                     title: "Page \(n)", url: "https://example.com/\(n)", kind: .web)
        return String(decoding: try! Self.encoder.encode(Store.Entry(op: "add", link: l, url: nil, at: t)), as: UTF8.self)
    }

    private func del(_ n: Int, at: Int) -> String {
        let e = Store.Entry(op: "del", link: nil, url: "https://example.com/\(n)",
                            at: Date(timeIntervalSince1970: TimeInterval(1_800_000_000 + at)))
        return String(decoding: try! Self.encoder.encode(e), as: UTF8.self)
    }

    private func write(_ lines: [String], _ name: String, in dir: URL) throws {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func lines(_ name: String, in dir: URL) throws -> [String] {
        Store.lines(try Data(contentsOf: dir.appendingPathComponent(name)))
    }

    private var dropboxDir: URL { roots.dir(.dropbox)! }
    private var icloudDir: URL { roots.dir(.icloud)! }

    private func move(to p: StoreProvider, from: URL) -> Migration.Move {
        Migration.Move(from: from, to: roots.dir(p)!, provider: p, path: p.folder)
    }

    // MARK: location

    func testDefaultPrefersICloud() {
        XCTAssertEqual(roots.defaultStore()?.path, tmp.appendingPathComponent("CloudDocs/umark").path)
    }

    func testDefaultKeepsAnExistingDropboxHistory() throws {
        try write([add(1)], "links-Mac A.jsonl", in: dropboxDir)
        XCTAssertEqual(roots.defaultStore(), dropboxDir)
    }

    func testDefaultKeepsADropboxHistoryICloudHasEvicted() throws {
        try write(["placeholder"], ".links-Mac A.jsonl.icloud", in: dropboxDir)
        XCTAssertEqual(roots.defaultStore(), dropboxDir)
    }

    func testDefaultWithOnlyOneProvider() {
        XCTAssertEqual(StoreRoots(dropbox: roots.dropbox, icloud: nil).defaultStore(), dropboxDir)
        XCTAssertEqual(StoreRoots(dropbox: nil, icloud: roots.icloud).defaultStore(), icloudDir)
        XCTAssertNil(StoreRoots(dropbox: nil, icloud: nil).defaultStore())
    }

    func testProviderOfFolder() throws {
        XCTAssertEqual(roots.provider(of: dropboxDir), .dropbox)
        XCTAssertEqual(roots.provider(of: icloudDir), .icloud)
        XCTAssertNil(roots.provider(of: tmp.appendingPathComponent("Elsewhere/umark")))
        // Through a symlink, as ~/Dropbox → ~/Library/CloudStorage/Dropbox.
        let link = tmp.appendingPathComponent("DropboxLink")
        try fm.createSymbolicLink(at: link, withDestinationURL: roots.dropbox!)
        XCTAssertEqual(roots.provider(of: link.appendingPathComponent("Apps/umark")), .dropbox)
    }

    // MARK: config.json

    func testWriteStoreKeepsOtherKeys() throws {
        let cfg = tmp.appendingPathComponent("config/config.json")
        try fm.createDirectory(at: cfg.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{ "store": "~/old/place", "remotes": { "dropbox": "dbx" }, "future": 1 }"#.write(to: cfg, atomically: true, encoding: .utf8)
        try Config.writeStore(icloudDir, file: cfg)
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: cfg)) as? [String: Any]
        XCTAssertEqual(obj?["store"] as? String, (icloudDir.path as NSString).abbreviatingWithTildeInPath)
        XCTAssertEqual(obj?["remotes"] as? [String: String], ["dropbox": "dbx"])
        XCTAssertEqual(obj?["future"] as? Int, 1)
    }

    func testWriteStoreCreatesConfigAndRefusesABrokenOne() throws {
        let cfg = tmp.appendingPathComponent("new/config.json")
        try Config.writeStore(dropboxDir, file: cfg)
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(contentsOf: cfg)) as? [String: Any])
        try "{ not json".write(to: cfg, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try Config.writeStore(icloudDir, file: cfg))
        XCTAssertEqual(try String(contentsOf: cfg, encoding: .utf8), "{ not json")
    }

    // MARK: merge and verify

    func testMergeAppendsOnlyMissingLines() throws {
        try write([add(1), add(4)], "links-Mac A.jsonl", in: icloudDir)
        try Migration.merge("links-Mac A.jsonl", lines: [add(1), add(2), add(3), add(2)], into: icloudDir)
        XCTAssertEqual(try lines("links-Mac A.jsonl", in: icloudDir), [add(1), add(4), add(2), add(3)])
        // Running it again changes nothing.
        try Migration.merge("links-Mac A.jsonl", lines: [add(1), add(2), add(3)], into: icloudDir)
        XCTAssertEqual(try lines("links-Mac A.jsonl", in: icloudDir).count, 4)
    }

    func testMergeAfterACutOffLastLine() throws {
        let f = icloudDir.appendingPathComponent("links-Mac A.jsonl")
        try fm.createDirectory(at: icloudDir, withIntermediateDirectories: true)
        try (add(1) + "\n{\"op\":\"ad").write(to: f, atomically: true, encoding: .utf8)
        try Migration.merge("links-Mac A.jsonl", lines: [add(2)], into: icloudDir)
        XCTAssertEqual(try lines("links-Mac A.jsonl", in: icloudDir), [add(1), "{\"op\":\"ad", add(2)])
    }

    func testVerifyCatchesALostLine() throws {
        try write([add(1), add(2)], "links-Mac A.jsonl", in: dropboxDir)
        try write([add(1)], "links-Mac A.jsonl", in: icloudDir)
        let source = Store.read(dropboxDir)
        XCTAssertThrowsError(try Migration.verify(source: source, before: Store.Snapshot(), target: icloudDir)) {
            guard case Migration.Failure.mismatch = $0 else { return XCTFail("\($0)") }
        }
    }

    func testVerifyCatchesADifferentHistory() throws {
        // Every source line is there, but an extra delete appeared that the
        // target didn't have before the copy.
        try write([add(1), add(2)], "links-Mac A.jsonl", in: dropboxDir)
        try write([add(1), add(2), del(2, at: 9)], "links-Mac A.jsonl", in: icloudDir)
        XCTAssertThrowsError(try Migration.verify(source: Store.read(dropboxDir), before: Store.Snapshot(), target: icloudDir))
    }

    // MARK: the whole move

    func testMoveCopiesMergesVerifiesAndSwitches() throws {
        // Dropbox: two Macs, one delete. iCloud already has part of Mac A's
        // file and a file of its own (an earlier move, then more links).
        try write([add(1), add(2), del(2, at: 10)], "links-Mac A.jsonl", in: dropboxDir)
        try write([add(3, host: "Mac B"), add(4, host: "Mac B")], "links-Mac B.jsonl", in: dropboxDir)
        try write([add(1)], "links-Mac A.jsonl", in: icloudDir)
        try write([add(5, host: "Mac C")], "links-Mac C.jsonl", in: icloudDir)
        try write([#"{"at":"2030-01-01T00:00:00Z","path":"/Apps/umark","provider":"dropbox"}"#], MoveMarker.fileName, in: icloudDir)
        let sourceBefore = try String(contentsOf: dropboxDir.appendingPathComponent("links-Mac A.jsonl"), encoding: .utf8)
        let cfg = tmp.appendingPathComponent("config.json")
        let now = Date(timeIntervalSince1970: 1_900_000_000)

        var committed = false
        let o = try Migration.run(move(to: .icloud, from: dropboxDir), ownFile: "links-Mac A.jsonl", marker: true,
                                  host: "Mac A", timeout: 0, now: now) { finalSync in
            try finalSync()
            try Config.writeStore(self.icloudDir, file: cfg)
            committed = true
        }

        XCTAssertTrue(committed)
        XCTAssertEqual(try lines("links-Mac A.jsonl", in: icloudDir), [add(1), add(2), del(2, at: 10)])
        XCTAssertEqual(try lines("links-Mac B.jsonl", in: icloudDir), [add(3, host: "Mac B"), add(4, host: "Mac B")])
        XCTAssertEqual(try lines("links-Mac C.jsonl", in: icloudDir), [add(5, host: "Mac C")])
        let urls = Set(Store.reduce(Store.read(icloudDir).files).map(\.url))
        XCTAssertEqual(urls, ["https://example.com/1", "https://example.com/3", "https://example.com/4", "https://example.com/5"])
        XCTAssertEqual(o.links, 4)
        XCTAssertNil(o.warning)

        // Old files untouched; marker left beside them; target's stale marker gone.
        XCTAssertEqual(try String(contentsOf: dropboxDir.appendingPathComponent("links-Mac A.jsonl"), encoding: .utf8), sourceBefore)
        XCTAssertEqual(MoveMarker.read(dropboxDir)?.provider, .icloud)
        XCTAssertEqual(MoveMarker.read(dropboxDir)?.path, "/umark")
        XCTAssertEqual(MoveMarker.read(dropboxDir)?.at, now)
        XCTAssertNil(MoveMarker.read(icloudDir))
        // config.json points at the new folder.
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: cfg)) as? [String: Any]
        XCTAssertEqual(obj?["store"] as? String, (icloudDir.path as NSString).abbreviatingWithTildeInPath)
    }

    func testFinalSyncCatchesALinkAddedDuringTheCopy() throws {
        try write([add(1)], "links-Mac A.jsonl", in: dropboxDir)
        try Migration.run(move(to: .icloud, from: dropboxDir), ownFile: "links-Mac A.jsonl", marker: true, timeout: 0) { finalSync in
            // A capture lands in the old folder after the copy, before the switch.
            try self.write([self.add(1), self.add(2)], "links-Mac A.jsonl", in: self.dropboxDir)
            try finalSync()
        }
        XCTAssertEqual(try lines("links-Mac A.jsonl", in: icloudDir), [add(1), add(2)])
    }

    func testAFailedCommitLeavesNoMarker() throws {
        try write([add(1)], "links-Mac A.jsonl", in: dropboxDir)
        struct Boom: Error {}
        XCTAssertThrowsError(try Migration.run(move(to: .icloud, from: dropboxDir), ownFile: "links-Mac A.jsonl",
                                               marker: true, timeout: 0) { _ in throw Boom() })
        XCTAssertNil(MoveMarker.read(dropboxDir))
    }

    func testEvictedFileStopsTheMove() throws {
        try write([add(1)], "links-Mac A.jsonl", in: icloudDir)
        try write(["placeholder"], ".links-Mac B.jsonl.icloud", in: icloudDir)
        XCTAssertEqual(Store.read(icloudDir).missing, ["links-Mac B.jsonl"])
        var committed = false
        XCTAssertThrowsError(try Migration.run(move(to: .dropbox, from: icloudDir), ownFile: "links-Mac A.jsonl",
                                               marker: true, timeout: 0) { _ in committed = true }) {
            guard case Migration.Failure.notDownloaded(_, let names) = $0 else { return XCTFail("\($0)") }
            XCTAssertEqual(names, ["links-Mac B.jsonl"])
        }
        XCTAssertFalse(committed)
        XCTAssertNil(MoveMarker.read(icloudDir))
    }

    func testStoreLoadReportsEvictedFiles() throws {
        try write([add(1)], "links-Mac A.jsonl", in: icloudDir)
        try write(["placeholder"], ".links-Mac B.jsonl.icloud", in: icloudDir)
        let store = Store(dir: icloudDir, host: "Mac A")
        XCTAssertEqual(store.load().map(\.url), ["https://example.com/1"])
        XCTAssertEqual(store.incomplete, ["links-Mac B.jsonl"])
    }

    func testMovingToTheSameFolderIsRefused() throws {
        XCTAssertThrowsError(try Migration.run(Migration.Move(from: icloudDir, to: icloudDir, provider: .icloud, path: "/umark"),
                                               ownFile: "x", marker: true, timeout: 0) { _ in })
    }

    func testRelocateSwitchesTheLiveStore() throws {
        let store = Store(dir: dropboxDir, host: "Mac A")
        store.add(Link(id: "a", created: Date(), host: "Mac A", app: "x", appName: "X", title: "T", url: "https://example.com/a", kind: .web))
        try Migration.run(move(to: .icloud, from: dropboxDir), ownFile: store.fileName, marker: true, timeout: 0) { finalSync in
            try store.relocate(to: self.icloudDir) { try finalSync() }
        }
        XCTAssertEqual(store.dir, icloudDir)
        store.add(Link(id: "b", created: Date(), host: "Mac A", app: "x", appName: "X", title: "T", url: "https://example.com/b", kind: .web))
        XCTAssertEqual(Set(store.load().map(\.url)), ["https://example.com/a", "https://example.com/b"])
        XCTAssertEqual(try lines(store.fileName, in: dropboxDir).count, 1)
    }

    // MARK: following another Mac's marker

    func testFollowsAMarkerWhenTheTargetExists() throws {
        try write([add(1)], "links-Mac A.jsonl", in: dropboxDir)
        try write([add(2, host: "Mac B")], "links-Mac B.jsonl", in: dropboxDir)
        try MoveMarker(provider: .icloud, path: "/umark", at: Date(timeIntervalSince1970: 1_900_000_000)).write(to: dropboxDir)
        // The target hasn't synced to this Mac yet: stay put.
        XCTAssertNil(Migration.pending(in: dropboxDir, roots: roots))

        try write([add(1)], "links-Mac A.jsonl", in: icloudDir)
        let m = try XCTUnwrap(Migration.pending(in: dropboxDir, roots: roots))
        XCTAssertEqual(m, move(to: .icloud, from: dropboxDir))

        // Mac B follows: its links come along, no marker of its own is written.
        let cfg = tmp.appendingPathComponent("config.json")
        try Migration.run(m, ownFile: "links-Mac B.jsonl", marker: false, timeout: 0) { finalSync in
            try finalSync()
            try Config.writeStore(m.to, file: cfg)
        }
        XCTAssertEqual(try lines("links-Mac B.jsonl", in: icloudDir), [add(2, host: "Mac B")])
        XCTAssertNil(MoveMarker.read(icloudDir))
        XCTAssertNotNil(MoveMarker.read(dropboxDir))
        XCTAssertNil(Migration.pending(in: icloudDir, roots: roots))
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: cfg)) as? [String: Any]
        XCTAssertEqual(obj?["store"] as? String, (icloudDir.path as NSString).abbreviatingWithTildeInPath)
    }

    func testIgnoresAMarkerWhoseTargetWasMovedAwayLater() throws {
        try fm.createDirectory(at: icloudDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dropboxDir, withIntermediateDirectories: true)
        try MoveMarker(provider: .icloud, path: "/umark", at: Date(timeIntervalSince1970: 1_900_000_000)).write(to: dropboxDir)
        try MoveMarker(provider: .dropbox, path: "/Apps/umark", at: Date(timeIntervalSince1970: 1_900_000_100)).write(to: icloudDir)
        XCTAssertNil(Migration.pending(in: dropboxDir, roots: roots))
        // From the other side, the newer marker is the one to follow.
        XCTAssertEqual(Migration.pending(in: icloudDir, roots: roots), move(to: .dropbox, from: icloudDir))
    }

    func testIgnoresAMarkerForAProviderThisMacLacks() throws {
        try fm.createDirectory(at: icloudDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dropboxDir, withIntermediateDirectories: true)
        try MoveMarker(provider: .icloud, path: "/umark", at: Date()).write(to: dropboxDir)
        XCTAssertNil(Migration.pending(in: dropboxDir, roots: StoreRoots(dropbox: roots.dropbox, icloud: nil)))
    }

    func testRoundTripBackToDropbox() throws {
        try write([add(1)], "links-Mac A.jsonl", in: dropboxDir)
        try Migration.run(move(to: .icloud, from: dropboxDir), ownFile: "links-Mac A.jsonl", marker: true, timeout: 0,
                          now: Date(timeIntervalSince1970: 1_900_000_000)) { try $0() }
        try write([add(1), add(2)], "links-Mac A.jsonl", in: icloudDir)
        try Migration.run(move(to: .dropbox, from: icloudDir), ownFile: "links-Mac A.jsonl", marker: true, timeout: 0,
                          now: Date(timeIntervalSince1970: 1_900_000_100)) { try $0() }
        XCTAssertEqual(try lines("links-Mac A.jsonl", in: dropboxDir), [add(1), add(2)])
        XCTAssertNil(MoveMarker.read(dropboxDir))
        XCTAssertEqual(MoveMarker.read(icloudDir)?.provider, .dropbox)
        XCTAssertNil(Migration.pending(in: dropboxDir, roots: roots))
    }
}
