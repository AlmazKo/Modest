import WebKit
import UniformTypeIdentifiers

/// The document comes from the tab, including unsaved edits. WebKit never needs file: access.
@MainActor final class HTMLResources: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "modest-html"
    let page: URL
    private let folder: URL
    private let lines: TextLines
    private var pending = Set<ObjectIdentifier>()

    init(file: URL, lines: TextLines) {
        page = URL(string: "modest-html://localhost/")!.appendingPathComponent(file.lastPathComponent)
        folder = file.deletingLastPathComponent()
        self.lines = lines
    }

    nonisolated static func asset(_ url: URL, in folder: URL) -> (URL, String)? {
        guard url.scheme == scheme, url.host == "localhost" else { return nil }
        let root = folder.resolvingSymlinksInPath()
        let file = root.appendingPathComponent(url.path).standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(root.path + "/"),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        let ext = file.pathExtension.lowercased()
        if ext == "css" { return (file, "text/css") }
        guard let type = UTType(filenameExtension: ext), type.conforms(to: .image) || type.conforms(to: .font),
              let mime = type.preferredMIMEType else { return nil }
        return (file, mime)
    }

    private static let policy = "default-src 'none'; img-src modest-html: data:; style-src modest-html: 'unsafe-inline'; font-src modest-html: data:; base-uri 'none'; form-action 'none'"

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { task.didFailWithError(URLError(.badURL)); return }
        let key = ObjectIdentifier(task)
        let document = url == page
        let read = Task.detached(priority: .userInitiated) { [lines, folder] () -> (Data, String)? in
            if document {
                let buffer = TextBuffer()
                buffer.lines = lines
                return (buffer.data(), "text/html; charset=utf-8")
            }
            guard let (file, type) = Self.asset(url, in: folder), let data = try? Data(contentsOf: file) else { return nil }
            return (data, type)
        }
        pending.insert(key)
        Task { [weak self] in
            let result = await read.value
            // A stopped scheme task must never receive another WebKit callback.
            guard self?.pending.remove(key) != nil else { return }
            guard let (data, type) = result,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
                    "Content-Type": type, "Content-Security-Policy": Self.policy,
                    "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff", "X-DNS-Prefetch-Control": "off"
                  ]) else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        pending.remove(ObjectIdentifier(task))
    }
}

/// A static preview. Only in-page navigation is available, so the tab always describes the visible file.
@MainActor final class HTMLPreview: WKWebView, WKNavigationDelegate, PreviewFindTarget {
    let file: URL
    private let page: URL
    private let spinner = NSProgressIndicator()
    private(set) var ready = false
    var onFailure: (() -> Void)?

    init(file: URL, lines: TextLines) {
        self.file = file
        let resources = HTMLResources(file: file, lines: lines)
        page = resources.page
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.setURLSchemeHandler(resources, forURLScheme: HTMLResources.scheme)
        super.init(frame: .zero, configuration: config)
        navigationDelegate = self
        allowsMagnification = true
        spinner.style = .spinning
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)
        NSLayoutConstraint.activate([spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
                                     spinner.centerYAnchor.constraint(equalTo: centerYAnchor)])
        spinner.startAnimation(nil)
        load(URLRequest(url: page))
    }

    required init?(coder: NSCoder) { fatalError() }

    func closePreview() {
        navigationDelegate = nil
        stopLoading()
        spinner.stopAnimation(nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        let anchor = action.navigationType == .linkActivated && url?.fragment != nil &&
            url?.absoluteString.hasPrefix(page.absoluteString + "#") == true
        let allow = action.targetFrame?.isMainFrame == true && !action.shouldPerformDownload &&
            ((!ready && action.navigationType == .other && url == page) || anchor)
        decisionHandler(allow ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        spinner.stopAnimation(nil)
        spinner.removeFromSuperview()
        if searching { findNext(backwards: false) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if !ready { onFailure?() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if !ready { onFailure?() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFailure?() }

    @objc func zoomIn(_ sender: Any?) { pageZoom = min(5, pageZoom * 1.1) }
    @objc func zoomOut(_ sender: Any?) { pageZoom = max(0.25, pageZoom / 1.1) }
    @objc func zoomReset(_ sender: Any?) { pageZoom = 1; magnification = 1 }

    // WebKit searches rendered content and reports whether it found a match, without a total.
    var onMatchesChange: (() -> Void)?
    private var query: SearchQuery?
    private(set) var searching = false
    private(set) var matchCount = 0
    var currentMatch: Int? { nil }
    var searchIsValid: Bool { true }
    var selectedText: String { "" }

    func setSearch(_ query: SearchQuery?) {
        self.query = query
        matchCount = 0
        searching = query?.text.isEmpty == false
        if !searching { find("") { _ in } }
    }

    func findNext(backwards: Bool) {
        guard ready, let query, !query.text.isEmpty else { return }
        let config = WKFindConfiguration()
        config.caseSensitive = query.matchCase
        config.backwards = backwards
        find(query.text, configuration: config) { [weak self] result in
            guard let self, self.query == query else { return }
            searching = false
            matchCount = result.matchFound ? 1 : 0
            onMatchesChange?()
        }
    }
}
