import WebKit
import XCTest
@testable import Modest

final class HTMLPreviewTests: XCTestCase {
    // Test code runs in WebKit's isolated client world, independently of page scripts.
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
        let first = HTMLPreview(file: file, lines: lines, options: .init(javaScript: true))
        let second = HTMLPreview(file: file, lines: lines, options: .init(javaScript: true))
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

    @MainActor func testOptionsMenuReflectsOnlyTheVisibleHTMLPreview() throws {
        let toolbar = FindToolbar(editor: EditorView())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("page.html")
        let normal = HTMLPreview(file: file, lines: [[]])
        let interactive = HTMLPreview(file: file, lines: [[]], options: .init(javaScript: true))
        defer { normal.closePreview(); interactive.closePreview() }
        XCTAssertTrue(toolbar.htmlOptionsItem.isHidden)
        toolbar.showPage(normal)
        XCTAssertFalse(toolbar.htmlOptionsItem.isHidden)
        XCTAssertFalse(toolbar.htmlOptionsItem.isOn)
        let menu = try XCTUnwrap(toolbar.htmlOptionsItem.onMenu?())
        let choices = menu.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(choices.map { $0.identifier?.rawValue }, ["javascript", "styles", "images"])
        XCTAssertEqual(choices.map(\.state), [.off, .on, .on])
        var changes: [HTMLPreviewOptions] = []
        normal.onOptionsChange = { changes.append($0) }
        for item in choices { menu.performActionForItem(at: menu.index(of: item)) }
        XCTAssertEqual(changes, [.init(javaScript: true), .init(styles: false), .init(images: false)])
        toolbar.showPage(interactive)
        XCTAssertEqual(toolbar.htmlOptionsItem.onMenu?()?.items.first?.state, .on)
        XCTAssertTrue(toolbar.htmlOptionsItem.isOn)
        XCTAssertEqual(toolbar.htmlOptionsItem.toolTip, String(localized: .htmlScriptsActive))
        toolbar.showPage(nil)
        XCTAssertTrue(toolbar.htmlOptionsItem.isHidden)
        XCTAssertFalse(toolbar.htmlOptionsItem.isOn)
    }

    func testResourcesStayInTheDocumentFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for file in ["style.css", "site/inside.css", "site/draft.txt", "site/app.js", "outside.js"] {
            try Data().write(to: root.appendingPathComponent(file))
        }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.css"),
                                                   withDestinationURL: root.appendingPathComponent("style.css"))
        for path in ["link.css", "draft.txt", "../style.css", "missing.png"] {
            XCTAssertNil(HTMLResources.asset(URL(string: "modest-html://localhost/" + path)!, in: folder), path)
        }
        XCTAssertEqual(HTMLResources.asset(URL(string: "modest-html://localhost/inside.css?v=1")!, in: folder)?.1, "text/css")
        XCTAssertNil(HTMLResources.asset(folder.appendingPathComponent("inside.css"), in: folder))
        let script = URL(string: "modest-html://localhost/app.js")!
        XCTAssertNil(HTMLResources.asset(script, in: folder))
        XCTAssertEqual(HTMLResources.asset(script, in: folder, options: .init(javaScript: true))?.1, "text/javascript")
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("other.js"),
                                                   withDestinationURL: root.appendingPathComponent("outside.js"))
        XCTAssertNil(HTMLResources.asset(URL(string: "modest-html://localhost/other.js")!, in: folder, options: .init(javaScript: true)))
    }

    @MainActor func testOptInRunsLocalScriptsAndHandlersWithRestrictedAPIs() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("document.title += '-local'".utf8).write(to: folder.appendingPathComponent("demo.js"))
        let source = """
        <!doctype html><title>Preview</title>
        <script>document.title += '-inline'</script>
        <script src="demo.js"></script>
        <button onclick="this.textContent='Updated'">Click</button>
        <script>
        document.body.dataset.apis = [navigator.geolocation, navigator.mediaDevices, navigator.clipboard,
            window.RTCPeerConnection].every(api => !api) ? 'blocked' : 'available'
        </script>
        """
        let view = HTMLPreview(file: folder.appendingPathComponent("demo.html"), lines: TextBuffer(string: source).lines, options: .init(javaScript: true))
        defer { view.closePreview() }
        let result = try await inspect(view, """
        document.querySelector('button').click();
        [document.title, document.querySelector('button').textContent, document.body.dataset.apis]
        """)
        XCTAssertEqual(result, ["Preview-inline-local", "Updated", "blocked"])
    }

    @MainActor func testStylesAndImagesCanBeDisabledIndependently() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("page.html")
        let source = """
        <!doctype html><style>p { display: none }</style>
        <p>Text</p><img src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='23' height='45'/%3E">
        """
        let lines = TextBuffer(string: source).lines
        let plain = HTMLPreview(file: file, lines: lines, options: .init(styles: false))
        let noImages = HTMLPreview(file: file, lines: lines, options: .init(images: false))
        defer { plain.closePreview(); noImages.closePreview() }
        let check = "[getComputedStyle(document.querySelector('p')).display, String(document.images[0].naturalWidth)]"
        let first = try await inspect(plain, check)
        let second = try await inspect(noImages, check)
        XCTAssertEqual(first, ["block", "23"])
        XCTAssertEqual(second, ["none", "0"])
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
