import WebKit
import XCTest
@testable import Modest

final class HTMLPreviewTests: XCTestCase {
    // Test code runs in WebKit's isolated client world. Page scripts stay disabled.
    @MainActor private func inspect(_ view: HTMLPreview, _ script: String) async throws -> [String] {
        for _ in 0..<200 where !view.ready { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(view.ready)
        return try await withCheckedThrowingContinuation { continuation in
            view.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                continuation.resume(with: result.map { $0 as? [String] ?? [] })
            }
        }
    }

    @MainActor func testLocalAndSessionStorageAreIsolatedEvenForTheSameFile() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("page.html")
        let lines = TextBuffer(string: "<p>Storage</p>").lines
        let first = HTMLPreview(file: file, lines: lines)
        let second = HTMLPreview(file: file, lines: lines)
        defer { first.closePreview(); second.closePreview() }
        let read = "[localStorage.getItem('test') || 'empty', sessionStorage.getItem('test') || 'empty']"
        let saved = try await inspect(first, "localStorage.setItem('test','a'); sessionStorage.setItem('test','b'); " + read)
        let other = try await inspect(second, read)
        XCTAssertEqual(saved, ["a", "b"])
        XCTAssertEqual(other, ["empty", "empty"])
    }

    @MainActor func testPreviewsDoNotShareSessionCookies() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("page.html")
        let first = HTMLPreview(file: file, lines: [[]])
        let second = HTMLPreview(file: file, lines: [[]])
        defer { first.closePreview(); second.closePreview() }
        let a = first.configuration.websiteDataStore
        let b = second.configuration.websiteDataStore
        XCTAssertFalse(a === b)
        XCTAssertFalse(a.isPersistent || b.isPersistent)
        XCTAssertFalse(first.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: "preview", .value: UUID().uuidString, .domain: "localhost", .path: "/"
        ]))
        await a.httpCookieStore.setCookie(cookie)
        let cookies = await a.httpCookieStore.allCookies()
        let otherCookies = await b.httpCookieStore.allCookies()
        XCTAssertTrue(cookies.contains { $0.value == cookie.value })
        XCTAssertTrue(otherCookies.isEmpty)
    }

    func testResourcesStayInTheDocumentFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for file in ["style.css", "site/inside.css", "site/draft.txt"] {
            try Data().write(to: root.appendingPathComponent(file))
        }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.css"),
                                                   withDestinationURL: root.appendingPathComponent("style.css"))
        for path in ["link.css", "draft.txt", "../style.css", "missing.png"] {
            XCTAssertNil(HTMLResources.asset(URL(string: "modest-html://localhost/" + path)!, in: folder), path)
        }
        XCTAssertEqual(HTMLResources.asset(URL(string: "modest-html://localhost/inside.css?v=1")!, in: folder)?.1, "text/css")
        XCTAssertNil(HTMLResources.asset(folder.appendingPathComponent("inside.css"), in: folder))
    }

    @MainActor func testWebKitRendersLocalAssetsAndIgnoresPageScripts() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let assets = folder.appendingPathComponent("local assets")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("p { color: rgb(20, 45, 70) }".utf8).write(to: assets.appendingPathComponent("style.css"))
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="23" height="45"></svg>"#
        try Data(svg.utf8).write(to: assets.appendingPathComponent("test.svg"))
        let source = """
        <!doctype html><title>Untouched</title>
        <link rel="stylesheet" href="local%20assets/style.css">
        <p>Привет</p><img src="local%20assets/test.svg">
        <script>document.title = 'Edited'</script>
        """
        let view = HTMLPreview(file: folder.appendingPathComponent("test #1.html"), lines: TextBuffer(string: source).lines)
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        let check = """
        [document.querySelector('p').textContent, getComputedStyle(document.querySelector('p')).color,
         String(document.images[0].naturalWidth)]
        """
        let rendered = try await inspect(view, check)
        XCTAssertEqual(view.title, "Untouched")
        XCTAssertEqual(rendered, ["Привет", "rgb(20, 45, 70)", "23"])
    }
}
