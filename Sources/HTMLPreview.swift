import WebKit
import CryptoKit
import UniformTypeIdentifiers

struct HTMLPreviewOptions: Equatable, Sendable {
    var javaScript = false
    var styles = true
    var images = true
}

/// Only the initial load following an explicit opt-in can approve dependencies.
@MainActor final class HTMLScriptPermission {
    private var hashes = [String: SHA256.Digest]()
    private var sealed = false

    func seal() { sealed = true }

    func accepts(_ path: String, digest: SHA256.Digest) -> Bool {
        if let known = hashes[path] { return known == digest }
        guard !sealed else { return false }
        hashes[path] = digest
        return true
    }
}

/// One reader per preview bounds both simultaneous allocations and total bytes.
actor HTMLReader {
    private let directory: DocumentFile.Directory?
    static let itemBytes = 32 << 20
    static let pageBytes = 128 << 20
    static let assetRequests = 4096
    private var remaining: Int
    private var requests: Int

    init(_ folder: URL, bytes: Int = HTMLReader.pageBytes, requests: Int = HTMLReader.assetRequests) {
        directory = DocumentFile.Directory(folder)
        remaining = bytes
        self.requests = requests
    }

    struct Resource: Sendable {
        let data: Data
        let type: String
        var digest: SHA256.Digest?
    }

    func read(_ url: URL, options: HTMLPreviewOptions) -> Resource? {
        guard !Task.isCancelled, let directory, requests > 0 else { return nil }
        requests -= 1
        guard let (file, type) = HTMLResources.asset(url, in: directory.root, options: options),
              let data = try? directory.read(file, limit: min(remaining, Self.itemBytes)) else { return nil }
        remaining -= data.count
        return Resource(data: data, type: type, digest: type == "text/javascript" ? SHA256.hash(data: data) : nil)
    }

    func document(_ lines: TextLines) -> Resource? {
        var data = Data()
        do {
            try lines.encodedParts(as: .utf8, crlf: false) { chunk in
                try Task.checkCancellation()
                guard chunk.count <= Self.itemBytes - data.count else { throw POSIXError(.EFBIG) }
                data.append(contentsOf: chunk)
            }
        } catch { return nil }
        guard data.count <= remaining else { return nil }
        remaining -= data.count
        return Resource(data: data, type: "text/html; charset=utf-8")
    }
}

/// The document comes from the tab, including unsaved edits. WebKit never needs file: access.
@MainActor final class HTMLResources: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "modest-html"
    let page: URL
    private let reader: HTMLReader
    let permission: HTMLScriptPermission
    var revoke: (() -> Void)?
    private let lines: TextLines
    private let options: HTMLPreviewOptions
    private var pending = [ObjectIdentifier: Task<HTMLReader.Resource?, Never>]()

    init(file: URL, lines: TextLines, options: HTMLPreviewOptions, permission: HTMLScriptPermission) {
        page = URL(string: "modest-html://localhost/")!.appendingPathComponent(file.lastPathComponent)
        reader = HTMLReader(file.deletingLastPathComponent())
        self.permission = permission
        self.lines = lines
        self.options = options
    }

    nonisolated static func asset(_ url: URL, in folder: URL, options: HTMLPreviewOptions = .init()) -> (URL, String)? {
        guard url.scheme == scheme, url.host == "localhost" else { return nil }
        let path = url.path
        guard path.hasPrefix("/"), !path.utf8.contains(0), !path.split(separator: "/").contains("..") else { return nil }
        let file = folder.appendingPathComponent(String(path.dropFirst()), isDirectory: false)
        let ext = file.pathExtension.lowercased()
        if options.javaScript, ext == "js" || ext == "mjs" { return (file, "text/javascript") }
        if options.styles, ext == "css" { return (file, "text/css") }
        guard let type = UTType(filenameExtension: ext),
              (options.images && type.conforms(to: .image)) || (options.styles && type.conforms(to: .font)),
              let mime = type.preferredMIMEType else { return nil }
        return (file, mime)
    }

    private var policy: String {
        var rules = ["default-src 'none'", "base-uri 'none'", "form-action 'none'", "worker-src 'none'"]
        if options.images { rules.append("img-src modest-html: data:") }
        if options.styles {
            rules.append("style-src modest-html: 'unsafe-inline'")
            rules.append("font-src modest-html: data:")
        }
        if options.javaScript { rules.append("script-src 'unsafe-inline' modest-html:") }
        return rules.joined(separator: "; ")
    }

    func cancelAll() {
        for read in pending.values { read.cancel() }
        pending.removeAll()
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { task.didFailWithError(URLError(.badURL)); return }
        let key = ObjectIdentifier(task)
        let document = url == page
        guard pending.count < 256 else { task.didFailWithError(URLError(.dataLengthExceedsMaximum)); return }
        let read = Task { [reader, lines, options] in
            if document { return await reader.document(lines) }
            return await reader.read(url, options: options)
        }
        pending[key] = read
        Task { [weak self] in
            let result = await read.value
            // A stopped scheme task must never receive another WebKit callback.
            guard !read.isCancelled, let self, pending.removeValue(forKey: key) != nil else { return }
            guard let result else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
            if let digest = result.digest, !permission.accepts(url.path, digest: digest) {
                task.didFailWithError(URLError(.noPermissionsToReadFile))
                revoke?()
                return
            }
            guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
                    "Content-Type": result.type, "Content-Security-Policy": policy,
                    "Permissions-Policy": "camera=(), microphone=(), geolocation=(), display-capture=()",
                    "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff", "X-DNS-Prefetch-Control": "off"
                  ]) else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
            task.didReceive(response)
            task.didReceive(result.data)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        pending.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}

/// Only in-page navigation is available, so the tab always describes the visible file.
@MainActor final class HTMLPreview: WKWebView, WKNavigationDelegate, WKUIDelegate, PreviewFindTarget {
    let file: URL
    let options: HTMLPreviewOptions
    private let resources: HTMLResources
    private let page: URL
    private let spinner = NSProgressIndicator()
    private(set) var ready = false
    var onFailure: (() -> Void)?

    init(file: URL, lines: TextLines, options: HTMLPreviewOptions = .init(), permission: HTMLScriptPermission = .init()) {
        self.file = file
        self.options = options
        resources = HTMLResources(file: file, lines: lines, options: options, permission: permission)
        page = resources.page
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = options.javaScript
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        if options.javaScript {
            // WebRTC has its own transports. Older macOS versions lack a geolocation delegate.
            let restrictions = """
            for (const key of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'WebTransport', 'Notification'])
                Object.defineProperty(window, key, { value: undefined, configurable: false });
            for (const key of ['geolocation', 'mediaDevices', 'clipboard'])
                Object.defineProperty(Navigator.prototype, key, { value: undefined, configurable: false });
            """
            config.userContentController.addUserScript(WKUserScript(source: restrictions, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        config.setURLSchemeHandler(resources, forURLScheme: HTMLResources.scheme)
        super.init(frame: .zero, configuration: config)
        resources.revoke = { [weak self] in
            guard let self else { return }
            var safe = self.options
            safe.javaScript = false
            self.onOptionsChange?(safe)
        }
        navigationDelegate = self
        uiDelegate = self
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

    var onOptionsChange: ((HTMLPreviewOptions) -> Void)?

    func optionsMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: .htmlOptions))
        func toggle(_ id: String, _ title: String, _ key: WritableKeyPath<HTMLPreviewOptions, Bool>) {
            let item = menu.addItem(withTitle: title, action: #selector(toggleOption(_:)), keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier(id)
            item.state = options[keyPath: key] ? .on : .off
            item.representedObject = key
            item.target = self
        }
        toggle("javascript", String(localized: .htmlEnableJavaScript), \.javaScript)
        menu.addItem(.separator())
        toggle("styles", String(localized: .htmlUseStyles), \.styles)
        toggle("images", String(localized: .htmlShowImages), \.images)
        return menu
    }

    @objc private func toggleOption(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? WritableKeyPath<HTMLPreviewOptions, Bool> else { return }
        var updated = options
        updated[keyPath: key].toggle()
        onOptionsChange?(updated)
    }

    func closePreview() {
        onOptionsChange = nil
        onFailure = nil
        resources.permission.seal()
        stopLoading()
        resources.cancelAll()
        spinner.stopAnimation(nil)
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    @available(macOS 27.0, *)
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo) async -> WKPermissionDecision { .deny }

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
        resources.permission.seal()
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
