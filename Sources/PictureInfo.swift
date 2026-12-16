import AppKit
import ImageIO

/// What is known about a picture file without showing it: the file's own facts, the image's, and every block of
/// metadata the file carries (EXIF, TIFF, GPS, IPTC, PNG…) as ImageIO reads them. Read when asked for, not with
/// the picture.
struct PictureInfo {
    /// `link`: where a click on the value leads — the place a photograph was taken, in Maps.
    struct Row: Equatable { var name: String; var value: String; var link: URL? = nil }
    struct Section: Equatable { var title: String; var rows: [Row] }

    static func read(_ url: URL) -> [Section] {
        var sections = [file(url)]
        if url.pathExtension.lowercased() == "svg" {
            if let image = NSImage(contentsOf: url) {
                sections.append(Section(title: String(localized: .pictureInfoImage),
                                        rows: [Row(name: String(localized: .pictureInfoDimensions), value: "\(number(image.size.width)) × \(number(image.size.height)) pt")]))
            }
            return sections
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return sections }
        sections[0].rows.insert(Row(name: String(localized: .pictureInfoKind), value: PictureCanvas.name(ofType: CGImageSourceGetType(source) as String?, url)), at: 1)
        sections.append(image(source, properties))
        // Every block the file carries, as it is: what a camera or an editor wrote is not ours to choose from.
        for (key, value) in properties.sorted(by: { $0.key < $1.key }) {
            guard let block = value as? [String: Any], !block.isEmpty else { continue }
            let title = key.trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
            var rows = block.sorted { $0.key < $1.key }.map { Row(name: words($0.key), value: shown($0.value, named: $0.key)) }
            if title == "GPS", let place = place(block) { rows.insert(Row(name: String(localized: .pictureInfoPlace), value: place.text, link: place.map), at: 0) }
            sections.append(Section(title: title, rows: rows))
        }
        return sections
    }

    private static func file(_ url: URL) -> Section {
        var rows = [Row(name: String(localized: .pictureInfoName), value: url.lastPathComponent),
                    Row(name: String(localized: .pictureInfoFolder), value: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)]
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
        if let size = values?.fileSize {
            let exact = NumberFormatter.localizedString(from: NSNumber(value: size), number: .decimal)
            let short = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            rows.insert(Row(name: String(localized: .pictureInfoSize), value: size < 1000 ? short : "\(short) (\(exact) bytes)"), at: 1)
        }
        let dates = DateFormatter()
        dates.dateStyle = .medium; dates.timeStyle = .medium
        if let made = values?.creationDate { rows.append(Row(name: String(localized: .pictureInfoCreated), value: dates.string(from: made))) }
        if let changed = values?.contentModificationDate { rows.append(Row(name: String(localized: .pictureInfoModified), value: dates.string(from: changed))) }
        return Section(title: String(localized: .pictureInfoFile), rows: rows)
    }

    private static func image(_ source: CGImageSource, _ properties: [String: Any]) -> Section {
        var rows = [Row]()
        func add(_ name: String, _ value: String?) { if let value, !value.isEmpty { rows.append(Row(name: name, value: value)) } }
        let w = properties[kCGImagePropertyPixelWidth as String] as? Int ?? 0, h = properties[kCGImagePropertyPixelHeight as String] as? Int ?? 0
        let million = Double(w * h) / 1_000_000
        add(String(localized: .pictureInfoDimensions), "\(w) × \(h) px" + (million >= 1 ? String(format: " (%.1f MP)", million) : ""))
        if let x = properties[kCGImagePropertyDPIWidth as String] as? Double, let y = properties[kCGImagePropertyDPIHeight as String] as? Double {
            add(String(localized: .pictureInfoResolution), x == y ? "\(number(x)) dpi" : "\(number(x)) × \(number(y)) dpi")
        }
        add(String(localized: .pictureInfoColorModel), properties[kCGImagePropertyColorModel as String] as? String)
        add(String(localized: .pictureInfoDepth), (properties[kCGImagePropertyDepth as String] as? Int).map { "\($0) bits per channel" })
        add(String(localized: .pictureInfoAlpha), (properties[kCGImagePropertyHasAlpha as String] as? Bool).map { $0 ? "Yes" : "No" })
        add(String(localized: .pictureInfoProfile), properties[kCGImagePropertyProfileName as String] as? String)
        if let turn = properties[kCGImagePropertyOrientation as String] as? Int, turn > 1, turn <= 8 {
            add(String(localized: .pictureInfoOrientation), ["", "", "Mirrored", "Rotated 180°", "Mirrored, rotated 180°", "Mirrored, rotated 90° left", "Rotated 90° right", "Mirrored, rotated 90° right", "Rotated 90° left"][turn])
        }
        let count = CGImageSourceGetCount(source)
        if count > 1 {
            let each = (0..<count).map { CGImageSourceCopyPropertiesAtIndex(source, $0, nil) as? [String: Any] ?? [:] }
            if properties[kCGImagePropertyGIFDictionary as String] != nil {
                let time = each.reduce(0.0) { sum, one in
                    let gif = one[kCGImagePropertyGIFDictionary as String] as? [String: Any]
                    return sum + ((gif?[kCGImagePropertyGIFUnclampedDelayTime as String] ?? gif?[kCGImagePropertyGIFDelayTime as String]) as? Double ?? 0)
                }
                add(String(localized: .pictureInfoFrames), "\(count)" + (time > 0 ? String(format: ", %.2f s", time) : ""))
            } else {   // an icon: the same picture at several sizes
                let sizes = each.compactMap { one -> String? in
                    guard let w = one[kCGImagePropertyPixelWidth as String] as? Int, let h = one[kCGImagePropertyPixelHeight as String] as? Int else { return nil }
                    return "\(w)×\(h)"
                }
                add(String(localized: .pictureInfoSizes), sizes.joined(separator: ", "))
            }
        }
        return Section(title: String(localized: .pictureInfoImage), rows: rows)
    }

    /// "ExposureTime" — "Exposure Time", "ISOSpeedRatings" — "ISO Speed Ratings": the names are the format's own.
    static func words(_ name: String) -> String {
        var out = ""
        let all = Array(name)
        for (i, c) in all.enumerated() {
            if i > 0, c.isUppercase || (c.isNumber && !all[i - 1].isNumber) {
                let before = all[i - 1], after = i + 1 < all.count ? all[i + 1] : " "
                if before.isLowercase || (before.isUppercase && after.isLowercase && c.isUppercase) || (c.isNumber && before.isLetter && before.isLowercase) { out.append(" ") }
            }
            out.append(c)
        }
        return out
    }

    private static func number(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : String(format: "%.8g", value)
    }

    /// A value as a line of text: a few of them the way a camera's are read, the rest as they are.
    static func shown(_ value: Any, named name: String = "") -> String {
        if let seconds = value as? Double, name == "ExposureTime", seconds > 0 {
            return seconds < 1 ? "1/\(Int((1 / seconds).rounded())) s" : "\(number(seconds)) s"
        }
        if let f = value as? Double, name == "FNumber" { return "f/\(number(f))" }
        if let mm = value as? Double, name == "FocalLength" || name == "FocalLenIn35mmFilm" { return "\(number(mm)) mm" }
        switch value {
        case let text as String: return text
        case let data as Data: return "\(data.count) bytes"
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "Yes" : "No" }
            return number(n.doubleValue)
        case let list as [Any]: return clipped(list.map { shown($0) }.joined(separator: ", "))
        case let block as [String: Any]: return clipped(block.sorted { $0.key < $1.key }.map { "\(words($0.key)): \(shown($0.value, named: $0.key))" }.joined(separator: "; "))
        default: return clipped(String(describing: value))
        }
    }

    private static func clipped(_ text: String) -> String { text.count > 300 ? text.prefix(300) + "…" : text }

    /// "55.7522° N, 37.6156° E" from the GPS block's four values, and that point in Apple's Maps, with a pin in it.
    /// (The `maps:` scheme, not maps.apple.com: that address goes to the browser first.)
    static func place(_ gps: [String: Any]) -> (text: String, map: URL?)? {
        guard let lat = gps["Latitude"] as? Double, let lon = gps["Longitude"] as? Double, abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        let north = gps["LatitudeRef"] as? String ?? "N", east = gps["LongitudeRef"] as? String ?? "E"
        let point = String(format: "%.6f,%.6f", north.uppercased() == "S" ? -abs(lat) : lat, east.uppercased() == "W" ? -abs(lon) : lon)
        return (String(format: "%.5f° %@, %.5f° %@", lat, north, lon, east), URL(string: "maps://?ll=\(point)&q=\(point)"))
    }

    /// For the debug dump: "File: Name = a.png; Size = … | Image: …".
    static func summary(_ sections: [Section]) -> String {
        sections.map { $0.title + ": " + $0.rows.map { "\($0.name) = \($0.value)" + ($0.link.map { " -> \($0.absoluteString)" } ?? "") }.joined(separator: "; ") }.joined(separator: " | ")
    }
}

/// The picture's facts in a popup under the toolbar's ⓘ: sections of name and value, selectable to copy from.
@MainActor final class PictureInfoController: NSViewController, NSTextViewDelegate {
    private let sections: [PictureInfo.Section]
    private static let width: CGFloat = 400, names: CGFloat = 132, pad: CGFloat = 14, tallest: CGFloat = 520

    init(sections: [PictureInfo.Section]) {
        self.sections = sections
        super.init(nibName: nil, bundle: nil)
        let room = NSSize(width: PictureInfoController.width - 2 * PictureInfoController.pad, height: .greatestFiniteMagnitude)
        let tall = text.boundingRect(with: room, options: [.usesLineFragmentOrigin, .usesFontLeading]).height.rounded(.up)
        preferredContentSize = NSSize(width: PictureInfoController.width, height: min(PictureInfoController.tallest, tall + 2 * PictureInfoController.pad))
    }
    required init?(coder: NSCoder) { fatalError() }

    private lazy var text: NSAttributedString = {
        let out = NSMutableAttributedString()
        let size = NSFont.smallSystemFontSize
        let row = NSMutableParagraphStyle()
        row.tabStops = [NSTextTab(textAlignment: .left, location: PictureInfoController.names)]
        row.headIndent = PictureInfoController.names
        row.lineBreakMode = .byCharWrapping   // a path or a long number has no spaces to break at
        row.paragraphSpacing = 3
        for (i, section) in sections.enumerated() {
            let head = NSMutableParagraphStyle()
            head.paragraphSpacingBefore = i == 0 ? 0 : 10
            head.paragraphSpacing = 4
            out.append(NSAttributedString(string: section.title + "\n", attributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor.labelColor, .paragraphStyle: head]))
            for one in section.rows {
                out.append(NSAttributedString(string: one.name + "\t", attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: row]))
                var look: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor, .paragraphStyle: row]
                out.append(NSAttributedString(string: one.value.replacingOccurrences(of: "\n", with: " "), attributes: look.merging(one.link.map { [.link: $0] } ?? [:]) { $1 }))
                look[.link] = nil
                out.append(NSAttributedString(string: "\n", attributes: look))
            }
        }
        if out.length > 0 { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        return out
    }()

    override func loadView() {
        let pad = PictureInfoController.pad
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(origin: .zero, size: preferredContentSize)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.drawsBackground = false
            view.textContainerInset = NSSize(width: pad - 5, height: pad)   // (the container pads its lines 5 pt itself)
            view.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
            view.delegate = self
            view.textStorage?.setAttributedString(text)
        }
        view = scroll
    }

    /// A debug run opens no other app: it only notes where the click would lead.
    private(set) static var opened: URL?

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL else { return false }
        PictureInfoController.opened = url
        if !EditorView.debugging { NSWorkspace.shared.open(url) }
        return true
    }
}
