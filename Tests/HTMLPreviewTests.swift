import WebKit
import CryptoKit
import XCTest
@testable import Modest

final class HTMLPreviewTests: XCTestCase {
    @MainActor func testScriptApprovalClosesAfterFirstLoad() {
        let permission = HTMLScriptPermission()
        let first = SHA256.hash(data: Data("first".utf8))
        let second = SHA256.hash(data: Data("second".utf8))
        XCTAssertTrue(permission.accepts("/main.js", digest: first))
        XCTAssertFalse(permission.accepts("/main.js", digest: second))
        permission.seal()
        XCTAssertTrue(permission.accepts("/main.js", digest: first))
        XCTAssertFalse(permission.accepts("/main.js", digest: second))
        XCTAssertFalse(permission.accepts("/extra.js", digest: first))
    }

    func testAssetReaderRejectsOversizeFilesAndLinksBeforeReading() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("page.css")
        try Data("body {}".utf8).write(to: file)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link.css"), withDestinationURL: file)
        let reader = HTMLReader(root)
        let url = try XCTUnwrap(URL(string: "modest-html://localhost/page.css"))
        let link = try XCTUnwrap(URL(string: "modest-html://localhost/link.css"))
        let resource = await reader.read(url, options: .init())
        XCTAssertEqual(resource?.data, Data("body {}".utf8))
        let redirected = await reader.read(link, options: .init())
        XCTAssertNil(redirected)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: (32 << 20) + 1)
        try handle.close()
        let oversized = await reader.read(url, options: .init())
        XCTAssertNil(oversized)
    }

    func testDocumentAndAssetsShareTheByteBudgetAndFailedRequestsCount() async throws {
        XCTAssertEqual(HTMLReader.itemBytes, 32 << 20)
        XCTAssertEqual(HTMLReader.pageBytes, 128 << 20)
        XCTAssertEqual(HTMLReader.assetRequests, 4096)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let css = try XCTUnwrap(URL(string: "modest-html://localhost/style.css"))
        let missing = try XCTUnwrap(URL(string: "modest-html://localhost/missing.css"))
        try Data("a{}".utf8).write(to: root.appendingPathComponent("style.css"))

        let reader = HTMLReader(root, bytes: 7)
        let document = await reader.document(TextBuffer(string: "🚀").lines)
        XCTAssertEqual(document?.data.count, 4)
        let fits = await reader.read(css, options: .init())
        XCTAssertEqual(fits?.data.count, 3)
        let over = await reader.read(css, options: .init())
        XCTAssertNil(over)
        let tooLong = await reader.document(TextBuffer(string: "x").lines)
        XCTAssertNil(tooLong)

        let other = HTMLReader(root, requests: 2)
        let absent = await other.read(missing, options: .init())
        let last = await other.read(css, options: .init())
        let denied = await other.read(css, options: .init())
        XCTAssertNil(absent)
        XCTAssertNotNil(last)
        XCTAssertNil(denied)
    }

    @MainActor func testPendingResourceLimitAndCancellationFreeASlot() throws {
        final class Request: NSObject, WKURLSchemeTask {
            let request: URLRequest
            var failure: Error?
            init(_ url: URL) { request = URLRequest(url: url) }
            func didReceive(_ response: URLResponse) {}
            func didReceive(_ data: Data) {}
            func didFinish() {}
            func didFailWithError(_ error: Error) { failure = error }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("page.html")
        let resources = HTMLResources(file: url, lines: [[]], options: .init(), permission: .init())
        defer { resources.cancelAll() }
        let web = WKWebView()
        // Stay on the main actor until all slots have been reserved.
        let requests = (0..<256).map { _ in Request(resources.page) }
        for request in requests { resources.webView(web, start: request) }
        XCTAssertTrue(requests.allSatisfy { $0.failure == nil })
        let overflow = Request(resources.page)
        resources.webView(web, start: overflow)
        XCTAssertEqual((overflow.failure as? URLError)?.code, .dataLengthExceedsMaximum)
        resources.webView(web, stop: requests[0])
        let next = Request(resources.page)
        resources.webView(web, start: next)
        XCTAssertNil(next.failure)
    }

    func testChunkedAssetReadsHonorCancellation() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bytes = Data(repeating: 7, count: 600_000)
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try DocumentFile.read(url, limit: 600_000), bytes)
        let read = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try DocumentFile.read(url, limit: 600_000)
        }
        do {
            _ = try await read.value
            XCTFail("Cancelled read returned data")
        } catch is CancellationError {}
    }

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
        let directory = try XCTUnwrap(DocumentFile.Directory(folder))
        for path in ["link.css", "../style.css", "missing.png"] {
            XCTAssertThrowsError(try directory.read(path, limit: 100))
        }
        for path in ["draft.txt", "../style.css"] {
            XCTAssertNil(HTMLResources.asset(URL(string: "modest-html://localhost/" + path)!, in: folder), path)
        }
        XCTAssertEqual(HTMLResources.asset(URL(string: "modest-html://localhost/inside.css?v=1")!, in: folder)?.1, "text/css")
        XCTAssertNil(HTMLResources.asset(folder.appendingPathComponent("inside.css"), in: folder))
        let script = URL(string: "modest-html://localhost/app.js")!
        XCTAssertNil(HTMLResources.asset(script, in: folder))
        XCTAssertEqual(HTMLResources.asset(script, in: folder, options: .init(javaScript: true))?.1, "text/javascript")
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("other.js"),
                                                   withDestinationURL: root.appendingPathComponent("outside.js"))
        XCTAssertThrowsError(try directory.read("other.js", limit: 100))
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
