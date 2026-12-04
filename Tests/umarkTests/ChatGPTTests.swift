import AppKit
import XCTest
@testable import umark

final class ChatGPTTests: XCTestCase {
    private let id = "00000000-0000-4000-8000-000000000001"

    func testOrdinaryAndProjectChatsUseTheirAccountPermalink() {
        let expected = "https://chatgpt.com/c/\(id)"
        for route in [
            expected, "app://-/c/\(id)?view=chat",
            "https://chat.openai.com/c/\(id)#message",
            "app://-/g/g-p-example/c/\(id)", "https://chatgpt.com/g/g-example/c/\(id)/",
            "chatgpt://c/\(id)"
        ] {
            XCTAssertEqual(ChatGPT.link(for: route), expected, route)
        }
    }

    func testOnlyPersistedConversationRoutesAreLinkable() {
        for route in [
            "app://-/", "app://-/local/\(id)", "app://-/c/local-conversation-\(id)",
            "https://chatgpt.com/?temporary-chat=true", "app://-/c/\(id)?temporary-chat=true",
            "https://chatgpt.com/c/new", "https://chatgpt.com/c/\(id)/edit",
            "https://chatgpt.com/c/\(id)%2Fother", "app://-//c//\(id)", "https://chatgpt.com/g/g-p-example/project",
            "https://chatgpt.com/share/\(id)", "https://example.com/c/\(id)",
            "https://chatgpt.com@example.com/c/\(id)", "app://fs/c/\(id)", "https://chatgpt.com/#/c/\(id)"
        ] {
            XCTAssertNil(ChatGPT.link(for: route), route)
        }
    }

    func testCopyLinkBookmarkAndPlainTextPasteboards() {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let url = "https://chatgpt.com/c/\(id)"
        pb.setString("Open on chatgpt.com", forType: .string)
        pb.setString(url, forType: .URL)
        XCTAssertEqual(ChatGPT.bookmarkLink(in: pb), url)

        // The bookmark URL is authoritative even when its display text happens
        // to be a conversation URL.
        pb.setString(url, forType: .string)
        pb.setString("https://example.com/", forType: .URL)
        XCTAssertNil(ChatGPT.bookmarkLink(in: pb))

        pb.clearContents()
        pb.setString(url, forType: .string)
        XCTAssertEqual(ChatGPT.bookmarkLink(in: pb), url)
    }
}
