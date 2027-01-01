import AppKit
import SQLite3
import XCTest
@testable import umark

// Pure logic only: nothing here needs permissions, apps or the network, so
// it runs the same on CI as on a Mac.

final class RoamTests: XCTestCase {
    func testUIDFromDOMID() {
        XCTAssertEqual(Roam.uid(fromDOMID: "block-input-log-outline-ABCdef123"), "ABCdef123")
        XCTAssertNil(Roam.uid(fromDOMID: "block-input-x"))
        XCTAssertNil(Roam.uid(fromDOMID: "something-else-entirely-123456789"))
    }

    func testBlockLink() {
        let t = Roam.Target(pageURL: "https://roamresearch.com/#/app/g/page/PAGEUID01", pageTitle: "Page",
                            blockUID: "BLOCKUID1", blockText: "first line\nsecond")
        let l = Roam.link(t)
        XCTAssertEqual(l.url, "https://roamresearch.com/#/app/g/page/BLOCKUID1")
        XCTAssertEqual(l.title, "Page › first line second")
    }

    func testDailyNoteTitles() {
        func title(_ day: Int) -> String {
            Roam.dnpTitle(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 10, day: day, hour: 12))!)
        }
        XCTAssertEqual(title(1), "October 1st, 2026")
        XCTAssertEqual(title(2), "October 2nd, 2026")
        XCTAssertEqual(title(11), "October 11th, 2026")
        XCTAssertEqual(title(23), "October 23rd, 2026")
    }

    /// "~:block/uid" is spelled out first inside the child, so the parent's
    /// own key arrives as transit cache code ^3.
    static let copied = #"["^ ","~:graph-name","G","~:copied-data",[["^ ","~:block/children",[["^ ","~:block/uid","CHILD0001","~:block/string","child"]],"^3","PARENT001","^4","parent text"]]]"#

    func testTransitCacheCodes() throws {
        let top = Roam.Transit.decode(try JSONSerialization.jsonObject(with: Data(Self.copied.utf8))) as? [String: Any]
        let first = (top?["~:copied-data"] as? [Any])?.first as? [String: Any]
        XCTAssertEqual(first?["~:block/uid"] as? String, "PARENT001")
        XCTAssertEqual(first?["~:block/string"] as? String, "parent text")
    }

    func testTransitEscapes() throws {
        let v = Roam.Transit.decode(try JSONSerialization.jsonObject(with: Data(#"["~~tilde","~^caret"]"#.utf8))) as? [String]
        XCTAssertEqual(v, ["~tilde", "^caret"])
    }

    /// Chromium's pickled custom data, as Chrome puts it on the pasteboard.
    static func pickle(_ pairs: [(String, String)]) -> Data {
        var body = Data()
        func u32(_ n: Int) { withUnsafeBytes(of: UInt32(n).littleEndian) { body.append(contentsOf: $0) } }
        func str(_ s: String) {
            let units = Array(s.utf16)
            u32(units.count)
            for u in units { withUnsafeBytes(of: u.littleEndian) { body.append(contentsOf: $0) } }
            while body.count % 4 != 0 { body.append(0) }
        }
        u32(pairs.count)
        for (k, v) in pairs { str(k); str(v) }
        var out = Data()
        withUnsafeBytes(of: UInt32(body.count).littleEndian) { out.append(contentsOf: $0) }
        return out + body
    }

    func testChromiumCustomData() {
        let d = Self.pickle([("text/x-odd", "abc"), ("roam/data", Self.copied)])
        XCTAssertEqual(Roam.chromiumCustomData(d)["roam/data"], Self.copied)
        XCTAssertEqual(Roam.chromiumCustomData(d)["text/x-odd"], "abc")
        XCTAssertTrue(Roam.chromiumCustomData(Data([1, 2])).isEmpty)
    }

    func testBlockOnPasteboard() {
        let pb = NSPasteboard(name: NSPasteboard.Name("umark-tests-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setData(Self.pickle([("roam/data", Self.copied)]), forType: NSPasteboard.PasteboardType("org.chromium.web-custom-data"))
        let b = Roam.block(on: pb)
        XCTAssertEqual(b?.uid, "PARENT001")
        XCTAssertEqual(b?.text, "parent text")
    }
}

final class GmailTests: XCTestCase {
    func testOpenThread() {
        let cases: [(String, Bool)] = [
            ("https://mail.google.com/mail/u/0/#inbox/FMfcgzSyntheticThreadIdForTestsOnly", true),
            ("https://mail.google.com/mail/u/0/#inbox", false),
            ("https://mail.google.com/mail/u/0/?dispatcher_command=master_lookup#all", false),
            ("https://mail.google.com/mail/u/1/#label/ProjectUpdates/FMfcgzSyntheticThreadIdForTestsOnly", true),
            ("https://mail.google.com/mail/u/1/#label/ProjectAlphaUpdatesQ4Long", false),
            ("https://mail.google.com/mail/u/0/#search/InvoiceFromAcmeCorpXYZ", false),
            ("https://mail.google.com/mail/u/0/#search/foo/0123456789abcdef", true),
            ("https://mail.google.com/mail/u/0/#inbox?compose=new", false),
            ("https://mail.google.com/mail/u/0/#?", false),
            ("https://mail.google.com/mail/u/0/#inbox/p2", false),
            ("https://mail.google.com/mail/u/0/#settings/general", false),
        ]
        for (url, open) in cases { XCTAssertEqual(Gmail.openThread(url), open, url) }
    }

    func testThreadID() {
        // Synthetic: base64("f:1311768467463790320") in Gmail's consonant alphabet.
        XCTAssertEqual(Gmail.threadID(token: "FMfcgxRnmQQWmtVJncrvCZQhnqkrpSnB"), "123456789abcdef0")
        // A thread you started ("a:r-…") has no API id.
        XCTAssertNil(Gmail.threadID(token: "QgrcJHrhvWmQNtltrfdmhSCMPJfMnBZpWGG"))
        XCTAssertEqual(Gmail.threadID(token: "0123456789ABCDEF"), "0123456789abcdef")
        XCTAssertNil(Gmail.threadID(token: ""))
        XCTAssertNil(Gmail.threadID(token: "FMfcgzSyntheticThreadIdForTestsOnly"))  // vowels: not a token
        XCTAssertNil(Gmail.threadID(token: "p2"))
    }

    func testOpenEmailLinkHasThreadID() {
        let url = "https://mail.google.com/mail/u/0/#search/has%3Aattachment/FMfcgxRnmQQWmtVJncrvCZQhnqkrpSnB"
        let c = Gmail.capture(url: url, title: "Invoice - me@example.com - Gmail", webArea: nil) { _ in
            XCTFail("no page JavaScript needed for a decodable token"); return ""
        }
        guard case let .web(link, title, note) = c else { return XCTFail("\(c)") }
        XCTAssertEqual(link, "https://mail.google.com/mail/u/0/#all/123456789abcdef0")
        XCTAssertEqual(title, "Invoice")
        XCTAssertNil(note)
    }

    func testOpenEmailFallsBackToPageID() {
        let url = "https://mail.google.com/mail/u/1/#sent/QgrcJHrhvWmQNtltrfdmhSCMPJfMnBZpWGG"
        let c = Gmail.capture(url: url, title: "Plan - me@example.com - Gmail", webArea: nil) { _ in "19abcdef01234567" }
        guard case let .web(link, _, _) = c else { return XCTFail("\(c)") }
        XCTAssertEqual(link, "https://mail.google.com/mail/u/1/#all/19abcdef01234567")

        struct Denied: Error {}
        let d = Gmail.capture(url: url, title: "Plan - me@example.com - Gmail", webArea: nil) { _ in throw Denied() }
        guard case let .web(kept, _, note) = d else { return XCTFail("\(d)") }
        XCTAssertEqual(kept, url)
        XCTAssertNotNil(note)
    }

    func testSubjectFromTitle() {
        XCTAssertEqual(Gmail.subject(fromTitle: "Re: plan - A - me@example.com - Gmail"), "Re: plan - A")
        XCTAssertEqual(Gmail.subject(fromTitle: "Re: plan - me@example.com - Example Mail"), "Re: plan")
        XCTAssertEqual(Gmail.subject(fromTitle: "Inbox (3) - me@example.com - Gmail"), "Inbox (3)")
        XCTAssertEqual(Gmail.subject(fromTitle: "No suffix here"), "No suffix here")
    }
}

final class ChromiumTests: XCTestCase {
    func testBrowserForWebApps() {
        XCTAssertEqual(Chromium.browserBundleID("com.google.Chrome"), "com.google.Chrome")
        XCTAssertEqual(Chromium.browserBundleID("com.google.Chrome.app.fmgjjmmmlfnkbppncabfkddbjimcfncm"), "com.google.Chrome")
        XCTAssertEqual(Chromium.browserBundleID("com.microsoft.edgemac.app.abcdef"), "com.microsoft.edgemac")
        XCTAssertNil(Chromium.browserBundleID("com.apple.Safari"))
        XCTAssertNil(Chromium.browserBundleID("com.example.app.thing"))
    }
}

final class TextFragmentTests: XCTestCase {
    func testShortSelection() {
        XCTAssertEqual(TextFragment.make("hello world"), "text=hello%20world")
        XCTAssertNil(TextFragment.make("  \n "))
    }

    func testDirectiveCharactersAreEscaped() {
        XCTAssertEqual(TextFragment.make("a-b, c&d"), "text=a%2Db%2C%20c%26d")
    }

    func testLongSelectionUsesStartAndEnd() {
        let s = "one two three four five six seven eight nine ten"
        XCTAssertEqual(TextFragment.make(s), "text=one%20two%20three%20four,seven%20eight%20nine%20ten")
    }

    func testAppend() {
        XCTAssertEqual(TextFragment.append("text=x", to: "https://a.com/p"), "https://a.com/p#:~:text=x")
        XCTAssertEqual(TextFragment.append("text=x", to: "https://a.com/#/app"), "https://a.com/#/app:~:text=x")
        XCTAssertEqual(TextFragment.append("text=y", to: "https://a.com/p#:~:text=x"), "https://a.com/p#:~:text=y")
    }
}

final class CloudTests: XCTestCase {
    func testDropboxPages() {
        func link(_ path: String, dir: Bool) -> String { Cloud.dropboxPage(CloudRef(provider: "dropbox", path: path), isDirectory: dir) }
        XCTAssertEqual(link("/Backup/Zone DNS Files", dir: true), "https://www.dropbox.com/home/Backup/Zone%20DNS%20Files")
        XCTAssertEqual(link("/Backup/Zone DNS Files/", dir: true), "https://www.dropbox.com/home/Backup/Zone%20DNS%20Files")
        XCTAssertEqual(link("/Projects/Q&A #2/plan v1.pdf", dir: false),
                       "https://www.dropbox.com/home/Projects/Q&A%20%232?preview=plan%20v1.pdf")
        XCTAssertEqual(link("/a+b=c?.txt", dir: false), "https://www.dropbox.com/home?preview=a%2Bb%3Dc%3F.txt")
        XCTAssertEqual(link("/", dir: true), "https://www.dropbox.com/home")
    }

    func testDropboxUmarkLinkFallsBackToDropboxComWithoutLocalCopy() {
        let store = Store(dir: FileManager.default.temporaryDirectory.appendingPathComponent("umark-test-\(UUID().uuidString)"))
        // A path no Mac has: resolve must reach the web fallback, not a file.
        let url = URL(string: "umark://file?root=dropbox&path=/No%20Such%20Folder-\(UUID().uuidString)/plan.pdf&id=X")!
        let r = Linker.resolve(url, store: store)
        XCTAssertEqual(r?.host, "www.dropbox.com")
        XCTAssertTrue(r?.absoluteString.hasSuffix("?preview=plan.pdf") ?? false)
        // Apps' iCloud folders have no web page to fall back to.
        XCTAssertNil(Linker.resolve(URL(string: "umark://file?root=icloudapps&path=/No%20Such-\(UUID().uuidString)")!, store: store))
    }

    func testCloudLinksAreProviderRelative() {
        XCTAssertEqual(Linker.cloudURL(CloudRef(provider: "dropbox", path: "/Backup/Zone DNS Files")),
                       "umark://dropbox:/Backup/Zone%20DNS%20Files")
        XCTAssertEqual(Linker.cloudURL(CloudRef(provider: "gdrive", path: "/My Drive/a#b.pdf", account: "me@example.com")),
                       "umark://me%40example.com@gdrive:/My%20Drive/a%23b.pdf")
        XCTAssertEqual(Linker.cloudURL(CloudRef(provider: "icloud", path: "/")), "umark://icloud:/")
    }

    func testCloudRefParsesNewAndOldLinks() {
        func ref(_ s: String) -> CloudRef? { Linker.cloudRef(URL(string: s)!) }
        XCTAssertEqual(ref("umark://dropbox:/Backup/Zone%20DNS%20Files"), CloudRef(provider: "dropbox", path: "/Backup/Zone DNS Files"))
        XCTAssertEqual(ref("umark://Work@dropbox:/a.txt"), CloudRef(provider: "dropbox", path: "/a.txt", account: "Work"))
        XCTAssertEqual(ref("umark://me%40example.com@gdrive:/My%20Drive/a%23b.pdf"),
                       CloudRef(provider: "gdrive", path: "/My Drive/a#b.pdf", account: "me@example.com"))
        XCTAssertEqual(ref("umark://file?root=dropbox&path=/Projects/plan.pdf&id=X"), CloudRef(provider: "dropbox", path: "/Projects/plan.pdf"))
        XCTAssertNil(ref("umark://file?path=/Users/x/a.txt&id=X"))
        XCTAssertNil(ref("umark://note?id=1"))
        XCTAssertNil(ref("umark://settings"))
        // Round trip.
        let r = CloudRef(provider: "onedrive", path: "/Docs/Q&A 100%.docx", account: "Personal")
        XCTAssertEqual(ref(Linker.cloudURL(r)), r)
    }

    func testAccountFromCloudStorageFolder() {
        let cases: [(String, String?)] = [("Dropbox", nil), ("Dropbox (Personal)", "Personal"), ("Dropbox-Work", "Work"),
                                          ("OneDrive-Personal", "Personal"), ("GoogleDrive-me@example.com", "me@example.com"),
                                          ("OneDrive", nil)]
        for (name, acct) in cases { XCTAssertEqual(CloudRoots.account(forCloudStorage: name), acct, name) }
    }

    func testWebPagesForItemsNotOnThisMac() {
        func page(_ p: String, _ path: String, _ a: String? = nil) -> String? {
            Cloud.webPage(CloudRef(provider: p, path: path, account: a), localPath: nil)?.absoluteString
        }
        XCTAssertEqual(page("dropbox", "/Docs/plan.pdf"), "https://www.dropbox.com/home/Docs?preview=plan.pdf")
        XCTAssertEqual(page("icloud", "/Notes/x.md"), "https://www.icloud.com/iclouddrive/")
        XCTAssertEqual(page("onedrive", "/x.docx", "Personal"), "https://onedrive.live.com/")
        XCTAssertEqual(page("onedrive", "/x.docx", "Contoso"), "https://www.office.com/launch/onedrive")
        XCTAssertEqual(page("gdrive", "/My Drive/a b.pdf", "me@example.com"),
                       "https://drive.google.com/drive/search?q=a%20b.pdf&authuser=me@example.com")
        XCTAssertNil(page("icloudapps", "/iCloud~md~obsidian/Documents/x.md"))
    }

    func testNewDropboxLinkFallsBackToDropboxComWithoutLocalCopy() {
        let store = Store(dir: FileManager.default.temporaryDirectory.appendingPathComponent("umark-test-\(UUID().uuidString)"))
        let r = Linker.resolve(URL(string: "umark://dropbox:/No%20Such%20Folder-\(UUID().uuidString)/plan.pdf")!, store: store)
        XCTAssertEqual(r?.host, "www.dropbox.com")
        XCTAssertTrue(r?.absoluteString.hasSuffix("?preview=plan.pdf") ?? false)
    }

    func testDropboxIsNotLinkedOnCapture() {
        XCTAssertFalse(Cloud.providers.contains("dropbox"))
    }

    func testDropboxPageGuessesFolderWithoutLocalCopy() {
        let ref = CloudRef(provider: "dropbox", path: "/Docs/notes.md")
        XCTAssertEqual(Cloud.dropboxPage(ref, localPath: nil)?.absoluteString,
                       "https://www.dropbox.com/home/Docs?preview=notes.md")
        XCTAssertEqual(Cloud.dropboxPage(CloudRef(provider: "dropbox", path: "/Docs/Taxes"), localPath: nil)?.absoluteString,
                       "https://www.dropbox.com/home/Docs/Taxes")
    }

    func testProviderForCloudStorageFolders() {
        let cases: [(String, String?)] = [
            ("Dropbox", "dropbox"), ("Dropbox (Personal)", "dropbox"), ("Dropbox-Work", "dropbox"),
            ("OneDrive-Personal", "onedrive"), ("OneDrive-Acme", "onedrive"),
            ("GoogleDrive-a@example.com", "gdrive"), ("Box-Box", "box"),
            ("ProtonDrive-a@example.com-folder", "protondrive"), ("SynologyDrive-nas", "synologydrive"),
            ("iCloudDrive-iCloudDrive (01-01-25 1:00 PM)", nil), (".DS_Store", nil),
        ]
        for (name, provider) in cases { XCTAssertEqual(CloudRoots.provider(forCloudStorage: name), provider, name) }
    }
}

final class WhatsAppTests: XCTestCase {
    private let chats = [
        WhatsApp.Chat(name: "Asha Example", jid: "15550100001@s.whatsapp.net", otherID: "111@lid"),
        WhatsApp.Chat(name: "Ben Example", jid: "222222222222222@lid", otherID: "15550100002@s.whatsapp.net"),
        WhatsApp.Chat(name: "Hidden Number", jid: "333333333333333@lid", otherID: nil),
        WhatsApp.Chat(name: "Book Club (2)", jid: "120363000000000001@g.us", otherID: nil),
        WhatsApp.Chat(name: "Twins", jid: "120363000000000002@g.us", otherID: nil),
        WhatsApp.Chat(name: "Twins", jid: "120363000000000003@g.us", otherID: nil),
    ]

    private func link(_ name: String) -> (url: String, note: String?) {
        guard case let .web(url, title, note) = WhatsApp.link(name: name, chats: chats) else { XCTFail("not a web link"); return ("", nil) }
        XCTAssertEqual(title, name)
        return (url, note)
    }

    func testLinks() {
        XCTAssertEqual(link("Asha Example").url, "whatsapp://send?phone=15550100001")
        XCTAssertEqual(link("Ben Example").url, "whatsapp://send?phone=15550100002")
        XCTAssertNil(link("Asha Example").note)
        let group = link("Book Club (2)")
        XCTAssertEqual(group.url, "umark://whatsapp?group=120363000000000001@g.us&chat=Book%20Club%20%282%29")
        XCTAssertNil(group.note)
    }

    func testUncertainChatsGetANameLink() {
        for name in ["Hidden Number", "Twins", "Unknown"] {
            XCTAssertEqual(link(name).url, WhatsApp.chatURL(name))
            XCTAssertNotNil(link(name).note)
        }
    }

    func testTarget() {
        func target(_ s: String) -> (name: String, unique: Bool)? { WhatsApp.target(URL(string: s)!, chats: chats) }
        // Renamed since the link was made: the id wins.
        let renamed = target(WhatsApp.chatURL("Old Name", group: "120363000000000001@g.us"))
        XCTAssertEqual(renamed?.name, "Book Club (2)")
        XCTAssertEqual(renamed?.unique, true)
        XCTAssertEqual(target(WhatsApp.chatURL("Twins", group: "120363000000000002@g.us"))?.unique, false)
        // A group this Mac doesn't know, or no database: search by the name in the link.
        XCTAssertEqual(target(WhatsApp.chatURL("R&D + Ops", group: "9@g.us"))?.name, "R&D + Ops")
        XCTAssertNil(target("umark://whatsapp"))
        XCTAssertNil(Linker.cloudRef(URL(string: WhatsApp.chatURL("Twins"))!))
    }

    func testNamesAndRows() {
        XCTAssertEqual(WhatsApp.plain("\u{200E}\u{202A}+1\u{A0}555\u{A0}0100\u{202C}"), "+1 555 0100")
        XCTAssertTrue(WhatsApp.isRow("Twins", of: "Twins"))
        XCTAssertTrue(WhatsApp.isRow("\u{200E}Twins, 3 unread messages", of: "Twins"))
        XCTAssertFalse(WhatsApp.isRow("Twins Parents, 3 unread messages", of: "Twins"))
        XCTAssertFalse(WhatsApp.isRow("My Twins", of: "Twins"))
    }

    func testDatabase() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(try WhatsApp.chats(in: file))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE ZWACHATSESSION (ZREMOVED INTEGER, ZCONTACTJID VARCHAR, ZCONTACTIDENTIFIER VARCHAR, ZPARTNERNAME VARCHAR);
            INSERT INTO ZWACHATSESSION VALUES (0, '15550100001@s.whatsapp.net', NULL, 'Asha Example'),
              (0, '15550100001@status', NULL, 'Asha Example'), (0, '111@lid.status', NULL, 'Asha Example'),
              (1, '9@g.us', NULL, 'Left Group');
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        XCTAssertEqual(try WhatsApp.chats(in: file), [WhatsApp.Chat(name: "Asha Example", jid: "15550100001@s.whatsapp.net", otherID: nil)])
    }
}

final class TelegramTests: XCTestCase {
    func testLinksBecomeTgLinks() {
        let pub = TelegramLink("https://t.me/examplechannel/1234")
        XCTAssertEqual(pub?.tg, "tg://resolve?domain=examplechannel&post=1234")
        XCTAssertEqual(pub?.chatTG, "tg://resolve?domain=examplechannel")
        XCTAssertEqual(TelegramLink("https://t.me/examplegroup/77/1234")?.tg, "tg://resolve?domain=examplegroup&post=1234&thread=77")
        let priv = TelegramLink("https://t.me/c/1234567890/42")
        XCTAssertEqual(priv?.tg, "tg://privatepost?channel=1234567890&post=42")
        XCTAssertNil(priv?.chatTG)
        XCTAssertEqual(TelegramLink("https://t.me/c/1234567890/5/42")?.tg, "tg://privatepost?channel=1234567890&post=42&thread=5")
        XCTAssertEqual(TelegramLink("https://t.me/examplechannel/1234?single")?.tg, "tg://resolve?domain=examplechannel&post=1234")
        XCTAssertEqual(TelegramLink("https://t.me/examplechannel/123?comment=456")?.tg, "tg://resolve?domain=examplechannel&post=123&comment=456")
        XCTAssertEqual(TelegramLink("https://t.me/c/123/45?thread=40")?.tg, "tg://privatepost?channel=123&post=45&thread=40")
        XCTAssertNil(TelegramLink("https://t.me/joinchat/AbCdEf"))
        XCTAssertNil(TelegramLink("https://example.com/a/1"))
        XCTAssertNil(TelegramLink("hello"))
    }

    func testChatURL() {
        XCTAssertEqual(Telegram.chatURL("My Bots"), "umark://telegram?chat=My%20Bots")
        XCTAssertEqual(Telegram.chatURL("Deals :)"), "umark://telegram?chat=Deals%20:%29")
    }

    func testChatName() {
        XCTAssertEqual(Telegram.chatName("\u{200E}\u{2068}News Desk\u{2069} – (733)"), "News Desk")
        XCTAssertEqual(Telegram.chatName("(193) \u{200E}\u{2068}News Desk\u{2069} – (733)"), "News Desk")
        XCTAssertEqual(Telegram.chatName("Telegram"), "Telegram")
        XCTAssertEqual(Telegram.chatName(""), "Telegram")
    }

    func testMessageText() {
        XCTAssertEqual(Telegram.messageText("bot\nAll systems normal\nReceived at 5:58 PM"), "All systems normal")
        XCTAssertEqual(Telegram.messageText("Seen\nMe\nIn reply to bot: earlier\nThanks!\nSent at 5:13 PM"), "Thanks!")
        XCTAssertEqual(Telegram.messageText("News Desk\nPhoto, 1280×857\nHeadline of the day\nReceived at 1:00 PM"), "Headline of the day")
        XCTAssertEqual(Telegram.messageText("bot"), "")
    }
}

final class ClaudeTests: XCTestCase {
    func testLinks() {
        XCTAssertEqual(Claude.link(for: "https://claude.ai/epitaxy/local_abc-123"), "claude://claude.ai/epitaxy/local_abc-123")
        XCTAssertEqual(Claude.link(for: "https://claude.ai/epitaxy/session_01ABC"), "https://claude.ai/code/session_01ABC")
        XCTAssertEqual(Claude.link(for: "https://claude.ai/cowork/abc"), "claude://claude.ai/cowork/abc")
        XCTAssertEqual(Claude.link(for: "https://claude.ai/chat/abc"), "https://claude.ai/chat/abc")
        XCTAssertEqual(Claude.link(for: "https://claude.ai/epitaxy"), "https://claude.ai/epitaxy")
        XCTAssertEqual(Claude.link(for: "https://claude.ai/new"), "https://claude.ai/new")
    }

    func testOnlyConversationsCount() {
        for url in ["https://claude.ai/chat/abc", "https://claude.ai/epitaxy/local_abc", "https://claude.ai/epitaxy/session_01",
                    "https://claude.ai/code/session_01", "https://claude.ai/cowork/abc", "https://claude.ai/project/abc"] {
            XCTAssertTrue(Claude.isConversation(url), url)
        }
        for url in ["https://claude.ai/new", "https://claude.ai/recents", "https://claude.ai/epitaxy", "https://claude.ai/epitaxy/search",
                    "https://claude.ai/epitaxy/draft_1", "https://claude.ai/cowork/new", "file:///x/index.html"] {
            XCTAssertFalse(Claude.isConversation(url), url)
        }
    }

    func testBrowserTabKeepsSelectionLinkAndCleanTitle() {
        let c = Capture.browser(url: "https://claude.ai/chat/abc", title: "Plan - Claude", webArea: nil) { _ in "selected words" }
        guard case let .web(url, title, _) = c else { return XCTFail("not a web link") }
        XCTAssertTrue(url.contains("#:~:text=selected%20words"), url)
        XCTAssertEqual(title, "Plan")
    }

    func testTitles() {
        XCTAssertEqual(Claude.title("Fix the build - Claude Code"), "Fix the build")
        XCTAssertEqual(Claude.title("Plan - v2 - Claude"), "Plan - v2")
        XCTAssertEqual(Claude.title("Claude"), "Claude")
    }
}

final class NotesTests: XCTestCase {
    func testOnlyICloudNoteIDsBecomeAppleNotesLinks() {
        // These fail before Notes' database is opened, so they run anywhere.
        XCTAssertThrowsError(try Notes.appleNotesURL(coreDataID: "x-coredata://11111111-2222-3333-4444-555555555555/IMAPNote/p12"))
        XCTAssertThrowsError(try Notes.appleNotesURL(coreDataID: "x-coredata://11111111-2222-3333-4444-555555555555/ICFolder/p3"))
        XCTAssertThrowsError(try Notes.appleNotesURL(coreDataID: "not a note id"))
    }

    func testThisMacLink() {
        XCTAssertEqual(Notes.umarkURL(coreDataID: "x-coredata://S/ICNote/p1"), "umark://note?id=x-coredata://S/ICNote/p1")
    }
}
