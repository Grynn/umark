import XCTest
@testable import umark

final class CodexTests: XCTestCase {
    private let id = "12345678-1111-4444-8888-123456789abc"

    func testFocusedDesktopRouteAndNativeLink() {
        let expected = "codex://threads/\(id)"
        XCTAssertEqual(Codex.link(for: "app://-/local/\(id)"), expected)
        XCTAssertEqual(Codex.link(for: expected), expected)
    }

    func testPreservesRemoteHostAndDropsTransientRouteState() {
        let url = "app://-/local/\(id)?surface=code-review&hostId=ssh%3Adev-host&threadAccess=shared"
        let result = Codex.link(for: url).flatMap { URLComponents(string: $0) }
        XCTAssertEqual(result?.path, "/\(id)")
        XCTAssertEqual(result?.queryItems, [
            URLQueryItem(name: "hostId", value: "ssh:dev-host"),
            URLQueryItem(name: "threadAccess", value: "shared"),
        ])
        XCTAssertEqual(Codex.link(for: "codex://threads/\(id)?prompt=example#review"), "codex://threads/\(id)")
    }

    func testRejectsUnrelatedAndAmbiguousRoutes() {
        for url in [
            "app://-/index.html", "app://-/local/new", "codex://threads/new", "app://-/c/\(id)",
            "app://-/local/\(id)/other", "codex://threads//\(id)", "app://unrelated/local/\(id)",
            "https://example.org/local/\(id)", "codex://threads/\(id)?hostId=a&hostId=b",
            "codex://threads/\(id)?hostId=", "codex://user@threads/\(id)",
        ] {
            XCTAssertNil(Codex.link(for: url), url)
        }
    }
}
