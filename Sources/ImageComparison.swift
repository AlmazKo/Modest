import AppKit
import Metal

/// Both sides are immutable Git blobs. Measure differences at native resolution from the top left.
struct ImageComparison: Sendable {
    enum Mode: String, CaseIterable {
        case wipe, split, overlay, diff

        var title: String {
            switch self {
            case .wipe: String(localized: .gitWipe)
            case .split: String(localized: .gitSplit)
            case .overlay: String(localized: .gitOverlay)
            case .diff: String(localized: .gitDiff)
            }
        }
    }

    let url: URL
    let before, after: PictureSource?
    var width: Int { max(before?.w ?? 0, after?.w ?? 0) }
    var height: Int { max(before?.h ?? 0, after?.h ?? 0) }
    var paired: Bool { before != nil && after != nil }

    private static let limit = 64 * 1024 * 1024
    struct Blob: Sendable {
        let root, url: URL
        let id: String
        var data: Data? {
            guard let data = Git.run(["cat-file", "blob", id], in: root, limit: limit), data.count <= limit else { return nil }
            return data
        }
    }
    private(set) var blobs: [Blob] = []

    /// Read metadata only when requested. A file on disk may have changed or disappeared.
    func info() -> [PictureInfo.Section] {
        blobs.enumerated().flatMap { index, blob -> [PictureInfo.Section] in
            guard let data = blob.data else { return [] }
            var sections = PictureInfo.read(blob.url, data: data)
            if paired { sections[0].title = index == 0 ? String(localized: .gitBefore) : String(localized: .gitAfter) }
            return sections
        }
    }

    static func read(_ file: Git.ReviewFile, root: URL, density: Double) -> ImageComparison? {
        // Comparing endpoints across a gap could attribute unselected changes to this review.
        guard file.connected, PictureCanvas.extensions.contains((file.path as NSString).pathExtension.lowercased()) else { return nil }
        let url = root.appendingPathComponent(file.path, isDirectory: false)
        let oldURL = file.previous.map { root.appendingPathComponent($0, isDirectory: false) } ?? url
        var blobs = [Blob]()
        func source(_ version: Git.Version, _ path: URL) -> PictureSource? {
            let blob = Blob(root: root, url: path, id: version.id)
            guard version.mode.hasPrefix("100"), PictureCanvas.extensions.contains(path.pathExtension.lowercased()),
                  let data = blob.data else { return nil }
            blobs.append(blob)
            return PictureSource.read(path, data: data, density: density, maxPixels: limit)
        }
        let before = source(file.first.before, oldURL)
        guard before != nil || file.first.before.absent else { return nil }
        let after = source(file.last.after, url)
        guard after != nil || file.last.after.absent, before != nil || after != nil else { return nil }
        let pair = ImageComparison(url: url, before: before, after: after, blobs: blobs)
        guard pair.width <= limit / pair.height else { return nil }
        return pair
    }

    /// Maximum channel difference in premultiplied sRGB, including alpha. A histogram keeps
    /// the percentage independent of the visible tile, zoom and threshold slider movement.
    struct Delta: Sendable {
        let width, height: Int
        let values: [UInt8]
        let counts: [Int]

        init?(_ pair: ImageComparison, cancelled: () -> Bool = { false }) {
            guard let before = pair.before, let after = pair.after else { return nil }
            width = pair.width
            height = pair.height
            var values = [UInt8](repeating: 0, count: width * height)
            var counts = [Int](repeating: 0, count: 256)
            let rows = max(1, 2_000_000 / width)
            for y in stride(from: 0, to: height, by: rows) {
                guard !cancelled() else { return nil }
                let h = min(rows, height - y)
                guard let a = before.bitmap(x: 0, y: y, w: width, h: h, zoom: 1),
                      let b = after.bitmap(x: 0, y: y, w: width, h: h, zoom: 1) else { return nil }
                for i in 0..<(width * h) {
                    var d = 0
                    for j in (i * 4)..<(i * 4 + 4) {
                        d = max(d, abs(Int(a[j]) - Int(b[j])))
                    }
                    values[y * width + i] = UInt8(d)
                    counts[d] += 1
                }
            }
            self.values = values
            self.counts = counts
        }

        static func limit(_ percent: Int) -> Int { (percent * 255 + 50) / 100 }
        func percentage(_ percent: Int) -> String {
            let count = counts.dropFirst(Self.limit(percent) + 1).reduce(0, +)
            let percent = String(format: "%.2f", 100 * Double(count) / Double(values.count))
            return String(localized: .gitPercentChanged(percent))
        }

        /// Keep even a single changed source pixel visible when fitting a large picture.
        func texture(x: Int, y: Int, w: Int, h: Int, zoom: Double) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
            guard let texture = GPU.device.makeTexture(descriptor: descriptor) else { return nil }
            if zoom == 1 {
                values.withUnsafeBytes {
                    texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                                    withBytes: $0.baseAddress!.advanced(by: y * width + x), bytesPerRow: width)
                }
                return texture
            }
            var mask = [UInt8](repeating: 0, count: w * h)
            func span(_ p: Int, _ extent: Int) -> Range<Int> {
                let start = min(extent - 1, Int((Double(p) + (zoom >= 1 ? 0.5 : 0)) / zoom))
                let end = zoom >= 1 ? start + 1 : min(extent, Int((Double(p + 1) / zoom).rounded(.up)))
                return start..<max(start + 1, end)
            }
            let columns = (x..<(x + w)).map { span($0, width) }
            for row in 0..<h {
                for sy in span(y + row, height) {
                    for col in 0..<w {
                        let index = row * w + col
                        for sx in columns[col] {
                            mask[index] = max(mask[index], values[sy * width + sx])
                        }
                    }
                }
            }
            mask.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w) }
            return texture
        }
    }
}

/// The controls belong to the review, not the document behind it.
@MainActor final class ImageReviewBar: NSView {
    private final class HoldButton: NSButton {
        var hold: ((Bool) -> Void)?
        override func mouseDown(with event: NSEvent) {
            hold?(true)
            defer { hold?(false) }
            super.mouseDown(with: event)
        }
    }

    private static let comparisons = DispatchQueue(label: "modest.compare", qos: .userInitiated)
    private var failed = false
    let canvas: PictureCanvas
    private let pair: ImageComparison
    private let choices: [ImageComparison.Mode]
    private let modes: NSSegmentedControl
    private let before = HoldButton(), after = HoldButton()
    private let slider = NSSlider()
    private let value = NSTextField(labelWithString: "")
    private let rule = NSBox()
    var onChange: (() -> Void)?
    var showingSource: Bool { modes.selectedSegment == choices.count && !modes.isHidden }
    private var adjusts: Bool { !showingSource && (canvas.mode == .overlay || canvas.mode == .diff) }

    init(_ pair: ImageComparison, source: Bool, initial: ImageComparison.Mode) {
        self.pair = pair
        canvas = PictureCanvas(comparing: pair)
        choices = pair.paired ? ImageComparison.Mode.allCases : [.wipe]
        var labels = pair.paired ? choices.map(\.title) : [String(localized: .pictureInfoImage)]
        if source { labels.append(String(localized: .gitSource)) }
        modes = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: nil, action: nil)
        super.init(frame: .zero)
        rule.boxType = .separator
        modes.controlSize = .small
        modes.target = self
        modes.action = #selector(selectMode)
        modes.selectedSegment = choices.firstIndex(of: initial) ?? 0
        modes.isHidden = labels.count == 1
        modes.setAccessibilityLabel(String(localized: .gitImageComparison))
        for (button, image, title) in [(before, pair.before, String(localized: .gitBefore)), (after, pair.after, String(localized: .gitAfter))] {
            button.title = title
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.isHidden = !pair.paired
            if let image, pair.paired {
                button.toolTip = String(localized: .gitHoldPreview(title, image.w, image.h))
            }
            button.setAccessibilityLabel(button.toolTip)
            let isAfter = button === after
            button.hold = { [weak canvas] held in canvas?.peek = held ? isAfter : nil }
        }
        slider.controlSize = .small
        slider.minValue = 0
        slider.maxValue = 100
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(adjust)
        value.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        value.textColor = .secondaryLabelColor
        value.alignment = .right
        for v in [before, modes, after, slider, value, rule] as [NSView] { addSubview(v) }
        selectMode()
        if pair.paired {
            // AppKit image caches must not be shared between the canvas and the worker.
            func workerCopy(_ source: PictureSource?) -> PictureSource? {
                var copy = source
                copy?.vector = source?.vector?.copy() as? NSImage
                return copy
            }
            let work = ImageComparison(url: pair.url, before: workerCopy(pair.before), after: workerCopy(pair.after))
            Self.comparisons.async { [weak self] in
                guard self != nil else { return }
                let delta = ImageComparison.Delta(work, cancelled: { self == nil })
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if delta == nil, let index = choices.firstIndex(of: .diff) {
                        failed = true
                        modes.setEnabled(false, forSegment: index)
                        if modes.selectedSegment == index {
                            modes.selectedSegment = 0
                            selectMode()
                        }
                    }
                    canvas.delta = delta
                    canvas.redraw()
                    onChange?()
                }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func selectMode() {
        let index = modes.selectedSegment
        if choices.indices.contains(index) { canvas.mode = choices[index] }
        slider.isHidden = !adjusts
        value.isHidden = !adjusts
        slider.integerValue = canvas.mode == .diff ? canvas.threshold : canvas.opacity
        slider.setAccessibilityLabel(canvas.mode == .diff ? String(localized: .gitThreshold) : String(localized: .gitOpacity))
        updateValue()
        invalidateIntrinsicContentSize()
        needsLayout = true
        onChange?()
    }

    private func updateValue() {
        value.stringValue = String(localized: canvas.mode == .diff ? .gitThresholdValue(slider.integerValue) : .gitOpacityValue(slider.integerValue))
    }

    @objc private func adjust() {
        if canvas.mode == .diff { canvas.threshold = slider.integerValue }
        else { canvas.opacity = slider.integerValue }
        updateValue()
        onChange?()
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let size = modes.fittingSize
        let compact = w < size.width + 146
        let extra = adjusts && w < size.width + 540
        let mid = extra ? h - 17 : h / 2
        let width = min(size.width, max(0, w - (compact ? 8 : 136)))
        modes.frame = NSRect(x: floor((w - width) / 2), y: floor(mid - size.height / 2), width: width, height: size.height)
        before.isHidden = !pair.paired || compact || showingSource
        after.isHidden = before.isHidden
        before.frame = NSRect(x: 8, y: mid - 12, width: 54, height: 24)
        after.frame = NSRect(x: w - 62, y: mid - 12, width: 54, height: 24)
        let x = extra ? floor((w - 196) / 2) : modes.frame.maxX + 10
        let y = extra ? 14.0 : mid
        value.frame = NSRect(x: x, y: y - 7, width: 92, height: 15)
        slider.frame = NSRect(x: x + 98, y: y - 10, width: 98, height: 20)
        rule.frame = NSRect(x: 0, y: 0, width: w, height: 1)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: adjusts && bounds.width < modes.fittingSize.width + 540 ? 60 : 36)
    }
    override func setFrameSize(_ size: NSSize) {
        let changed = size.width != frame.width
        super.setFrameSize(size)
        if changed { invalidateIntrinsicContentSize() }
    }

    var status: String {
        if !pair.paired {
            let change = String(localized: pair.before == nil ? .gitAdded : .gitDeleted)
            return change + " · " + canvas.sizeStatus
        }
        if failed { return String(localized: .gitUnavailable) }
        return canvas.delta?.percentage(canvas.mode == .diff ? canvas.threshold : 0) ?? String(localized: .gitComparing)
    }

    var summary: String {
        let mode = showingSource ? String(localized: .gitSource) : pair.paired ? canvas.mode.title : String(localized: .pictureInfoImage)
        return "\(mode) | \(status) | \(canvas.summary) | wipe \(Int(canvas.splitPosition * 100)) opacity \(canvas.opacity) threshold \(canvas.threshold)"
    }

    func debug(_ step: String) {
        let names = pair.paired ? choices.map(\.rawValue) : ["image"]
        if let index = (names + ["source"]).firstIndex(of: step), index < modes.segmentCount {
            modes.selectedSegment = index
            selectMode()
        } else if step.hasPrefix("amount:"), let n = Int(step.dropFirst(7)) {
            slider.integerValue = min(100, max(0, n))
            adjust()
        } else if step.hasPrefix("wipe:"), let n = Double(step.dropFirst(5)) {
            canvas.splitPosition = min(1, max(0, n / 100))
        } else if step == "before" || step == "after" || step == "release" {
            canvas.peek = step == "release" ? nil : step == "after"
        } else { canvas.debug(step) }
    }
}
