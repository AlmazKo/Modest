import AppKit

final class AboutPanel: NSPanel {
    /// When this copy was built: the date the linker wrote its executable, which installing does not change.
    private static var builtText: String? {
        guard let binary = Bundle.main.executableURL,
              let date = (try? binary.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        let format = DateFormatter()
        format.dateStyle = .medium
        format.timeStyle = .none
        return String(localized: .aboutBuilt(format.string(from: date)))
    }

    static func make() -> AboutPanel {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let view = AboutView(version: String(localized: .aboutVersion(version)), built: builtText)
        let panel = AboutPanel(contentRect: view.bounds, styleMask: [.titled, .closable, .fullSizeContentView],
                               backing: .buffered, defer: false)
        panel.title = String(localized: .menuAboutModest)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentView = view
        panel.center()
        return panel
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
    override func performClose(_ sender: Any?) { close() }
}

final class AboutView: NSView {
    private let artwork = NSImageView()
    private let footer: NSTextField
    override var isFlipped: Bool { true }

    init(version: String, built: String?) {
        footer = NSTextField(labelWithString: [version, built].compactMap { $0 }.joined(separator: " · "))
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 410))
        artwork.image = NSImage(named: "AboutArtwork")
        artwork.imageScaling = .scaleProportionallyUpOrDown
        artwork.setAccessibilityLabel(String(localized: .aboutDescription))
        addSubview(artwork)
        footer.textColor = NSColor(srgbRed: 182/255, green: 48/255, blue: 34/255, alpha: 1)
        footer.usesSingleLineMode = true
        addSubview(footer)
    }

    override func layout() {
        super.layout()
        let scale = min(bounds.width / 640, bounds.height / 410)
        let size = NSSize(width: 640 * scale, height: 410 * scale)
        artwork.frame = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                               width: size.width, height: size.height)
        footer.font = .monospacedSystemFont(ofSize: max(11, 11 * scale), weight: .regular)
        footer.sizeToFit()
        let bottom = 24 * scale
        footer.setFrameOrigin(NSPoint(x: artwork.frame.minX + 31 * scale, y: bounds.maxY - bottom - footer.frame.height))
    }


    required init?(coder: NSCoder) { nil }
}
