import AppKit

/// The small icon a file gets in the folder tree, by what kind of file its name says it is. The kinds and
/// their colours are IDEA's; the drawing is the tree's own — outlines, tinted by the row like the folder and
/// the plain document, so a selected row turns them white with everything else.
enum FileIcon {
    struct Look {
        let image: NSImage       // a template, but for a logo of two colours
        let tint: NSColor
        var plain: NSImage?      // such a logo as a template, for the selected row where everything is white
    }

    private static func adaptive(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }
    // IDEA's icon palette, light and dark.
    private static let orange = adaptive(0xE66D17, 0xC77D55), green = adaptive(0x208A3C, 0x57965C), blue = adaptive(0x3574F0, 0x548AF7)
    private static let purple = adaptive(0x834DF0, 0xA571E6), amber = adaptive(0xC27D04, 0xF2C55C), red = adaptive(0xDB3B4B, 0xDB5C5C)
    private static let pink = adaptive(0xC9457E, 0xE07AA5), teal = adaptive(0x0E8A9B, 0x3FB6C6), gray = NSColor.secondaryLabelColor

    private enum Art {
        case shape(() -> Void)       // drawn here, in a square of 16 points
        case letters(String)         // two letters in a rounded frame, wider than it is tall
        case boxed(String)           // one letter in a rounded square
        case logo((Bool) -> Void)    // a logo in its own colours; asked for in black too, as a template
    }

    // Every icon is drawn into the same square and with the same stroke, with as little in it as still says
    // what it is: a pair of braces, a crossed circle, two letters.
    private static let stroke: CGFloat = 1.3

    private static func line(_ points: [(CGFloat, CGFloat)], width: CGFloat = stroke, closed: Bool = false) {
        let path = NSBezierPath()
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: NSPoint(x: points[0].0, y: points[0].1))
        for p in points.dropFirst() { path.line(to: NSPoint(x: p.0, y: p.1)) }
        if closed { path.close() }
        path.stroke()
    }

    private static func curve(_ build: (NSBezierPath) -> Void, width: CGFloat = stroke) {
        let path = NSBezierPath()
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        build(path)
        path.stroke()
    }

    private static func ring(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, width: CGFloat = stroke) {
        let path = NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        path.lineWidth = width
        path.stroke()
    }

    private static func box(_ rect: NSRect = NSRect(x: 2.3, y: 2.3, width: 11.4, height: 11.4), radius: CGFloat = 2.6) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        path.lineWidth = stroke
        path.stroke()
    }

    /// The one frame that is wider than the square: two letters need it, and the terminal and the table take
    /// the same so that they line up with them.
    private static let wideFrame = NSRect(x: 0.9, y: 2.3, width: 14.2, height: 11.4)

    private static func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }

    private static func brace(_ flip: Bool) {
        func x(_ v: CGFloat) -> CGFloat { flip ? 16 - v : v }
        curve { path in
            path.move(to: p(x(5.9), 13.5))
            path.curve(to: p(x(4.1), 11.8), controlPoint1: p(x(4.6), 13.5), controlPoint2: p(x(4.1), 12.9))
            path.line(to: p(x(4.1), 9.7))
            path.curve(to: p(x(2.5), 8), controlPoint1: p(x(4.1), 8.6), controlPoint2: p(x(3.4), 8))
            path.curve(to: p(x(4.1), 6.3), controlPoint1: p(x(3.4), 8), controlPoint2: p(x(4.1), 7.4))
            path.line(to: p(x(4.1), 4.2))
            path.curve(to: p(x(5.9), 2.5), controlPoint1: p(x(4.1), 3.1), controlPoint2: p(x(4.6), 2.5))
        }
    }

    /// What each kind looks like; the key is what `kind(of:)` answers.
    @MainActor private static let table: [String: (Art, NSColor)] = [
        "json": (.shape { brace(false); brace(true) }, purple),
        "xml": (.shape { line([(5.4, 11.2), (2.4, 8), (5.4, 4.8)]); line([(10.6, 11.2), (13.6, 8), (10.6, 4.8)]); line([(9.3, 13), (6.7, 3)]) }, orange),
        "html": (.shape { line([(6.4, 12.4), (2.4, 8), (6.4, 3.6)]); line([(9.6, 12.4), (13.6, 8), (9.6, 3.6)]) }, green),
        "css": (.shape(hash), blue), "scss": (.shape(hash), pink),
        "yaml": (.boxed("Y"), red), "toml": (.boxed("T"), blue), "kotlin": (.shape { line([(3, 13), (13, 13), (8, 8), (13, 3), (3, 3)], closed: true) }, purple),   // its logo's outline
        "metal": (.boxed("M"), gray), "glsl": (.letters("GL"), teal),
        "objc": (.letters("OC"), blue), "proto": (.letters("PB"), purple), "http": (.letters("HT"), green),
        "graphql": (.boxed("G"), pink), "strings": (.letters("Aa"), orange), "nginx": (.boxed("N"), green),
        "wgsl": (.letters("WG"), teal), "hlsl": (.letters("HL"), teal), "mtl": (.letters("MT"), gray),
        "csharp": (.letters("C#"), purple), "php": (.letters("PH"), purple),
        "scala": (.boxed("S"), red), "r": (.boxed("R"), blue), "hcl": (.letters("TF"), purple),
        "groovy": (.boxed("G"), green),
        "c": (.boxed("C"), blue), "header": (.boxed("H"), purple), "cpp": (.letters("C+"), blue),
        "python": (.logo(python), blue), "javascript": (.letters("JS"), amber), "typescript": (.letters("TS"), blue),
        "go": (.letters("GO"), teal), "rust": (.letters("RS"), orange), "swift": (.shape { outline(swiftBird).fill() }, orange),
        "java": (.shape {   // a cup on its saucer
            curve { path in
                path.move(to: p(2.8, 12)); path.line(to: p(2.8, 8.4))
                path.curve(to: p(10.2, 8.4), controlPoint1: p(2.8, 4.2), controlPoint2: p(10.2, 4.2))
                path.line(to: p(10.2, 12)); path.close()
            }
            curve { path in
                path.move(to: p(10.2, 10.8))
                path.curve(to: p(10.2, 7.4), controlPoint1: p(13.8, 10.8), controlPoint2: p(13.8, 7.4))
            }
            line([(2.4, 2.8), (10.8, 2.8)])
        }, orange),
        "react": (.shape {   // three orbits and what they go round
            for angle in [0.0, 60.0, 120.0] {
                let orbit = NSBezierPath(ovalIn: NSRect(x: -6, y: -2.6, width: 12, height: 5.2))
                var turn = AffineTransform(translationByX: 8, byY: 8)
                turn.rotate(byDegrees: angle)
                orbit.transform(using: turn)
                orbit.lineWidth = 0.8   // thinner than the rest: three of them cross in the middle
                orbit.stroke()
            }
            NSBezierPath(ovalIn: NSRect(x: 7.35, y: 7.35, width: 1.3, height: 1.3)).fill()
        }, blue),
        "ruby": (.shape { line([(8, 13.6), (13.6, 8), (8, 2.4), (2.4, 8)], closed: true) }, red),
        "lua": (.shape {   // a crescent
            curve { path in
                path.appendArc(withCenter: p(8, 8), radius: 5.5, startAngle: 45, endAngle: 315)
                path.appendArc(withCenter: p(11.5, 8), radius: 3.91, startAngle: 275.7, endAngle: 84.3, clockwise: true)
                path.close()
            }
        }, blue),
        "bash": (.shape {   // a terminal window, as wide as the two-letter icons
            box(wideFrame)
            line([(4, 10.2), (6.2, 8), (4, 5.8)]); line([(7.8, 5.8), (11.6, 5.8)])
        }, gray),
        "sql": (.shape {   // a cylinder
            curve { $0.appendOval(in: NSRect(x: 3.2, y: 9.6, width: 9.6, height: 4)) }
            line([(3.2, 11.6), (3.2, 4.4)]); line([(12.8, 11.6), (12.8, 4.4)])
            curve { path in path.move(to: p(3.2, 4.4)); path.curve(to: p(12.8, 4.4), controlPoint1: p(3.2, 1.7), controlPoint2: p(12.8, 1.7)) }
        }, blue),
        "dockerfile": (.shape {   // a box seen from its corner
            line([(8, 13.8), (13, 10.9), (13, 5.1), (8, 2.2), (3, 5.1), (3, 10.9)], closed: true)
            line([(3, 10.9), (8, 8), (13, 10.9)]); line([(8, 8), (8, 2.2)])
        }, blue),
        "ini": (.shape(gear), gray), "properties": (.shape(gear), gray),
        "make": (.shape {   // a hammer: its head an outline, its handle a line, leaning as a hammer is held
            let hammer = NSBezierPath(roundedRect: NSRect(x: -3.9, y: 1.5, width: 7.8, height: 3.3), xRadius: 0.9, yRadius: 0.9)
            hammer.move(to: p(0, 1.5))
            hammer.line(to: p(0, -6.2))
            var lean = AffineTransform(translationByX: 8, byY: 8)
            lean.rotate(byDegrees: -45)
            hammer.transform(using: lean)
            hammer.lineWidth = stroke
            hammer.lineCapStyle = .round
            hammer.lineJoinStyle = .round
            hammer.stroke()
        }, gray),
        "diff": (.shape { line([(8, 12.8), (8, 7.4)]); line([(5.3, 10.1), (10.7, 10.1)]); line([(5.3, 4.6), (10.7, 4.6)]) }, gray),
        "markdown": (.shape {   // M and an arrow down, as IDEA writes it
            let m = NSAttributedString(string: "M", attributes: [.font: NSFont.systemFont(ofSize: 10.5, weight: .heavy), .foregroundColor: NSColor.black])
            m.draw(at: NSPoint(x: 0.2, y: 8 - NSFont.systemFont(ofSize: 10.5, weight: .heavy).capHeight / 2 + NSFont.systemFont(ofSize: 10.5, weight: .heavy).descender))
            line([(13, 11.6), (13, 4.6)], width: 1.6); line([(10.9, 6.7), (13, 4.5), (15.1, 6.7)], width: 1.6)
        }, blue),
        "text": (.shape { line([(2.6, 11.6), (13.4, 11.6)]); line([(2.6, 8), (9.6, 8)]); line([(2.6, 4.4), (12, 4.4)]) }, gray),
        "table": (.shape { box(wideFrame); line([(0.9, 9.8), (15.1, 9.8)]); line([(8, 9.8), (8, 2.3)]) }, gray),
        "font": (.letters("Aa"), purple),
        "model": (.shape {
            line([(8, 14.4), (13.7, 11.2), (13.7, 4.8), (8, 1.6), (2.3, 4.8), (2.3, 11.2)], closed: true)
            line([(2.3, 11.2), (8, 8), (13.7, 11.2)]); line([(8, 8), (8, 1.6)])
        }, gray),
        "image": (.shape { box(); ring(5.9, 10.2, 1.1); line([(3.2, 5), (6.4, 7.8), (8.6, 6), (12.8, 9.4)]) }, blue),
        "archive": (.shape {
            box(NSRect(x: 2.2, y: 10, width: 11.6, height: 3.6), radius: 1.2)
            line([(3.3, 10), (3.3, 2.4), (12.7, 2.4), (12.7, 10)]); line([(6.4, 7), (9.6, 7)])
        }, gray),
        "ignore": (.shape { ring(8, 8, 5.4); line([(4.2, 4.2), (11.8, 11.8)]) }, gray),
        "lock": (.shape {
            box(NSRect(x: 3.4, y: 2.2, width: 9.2, height: 7), radius: 1.6)
            curve { path in path.move(to: p(5.4, 9.2)); path.line(to: p(5.4, 11)); path.appendArc(withCenter: p(8, 11), radius: 2.6, startAngle: 180, endAngle: 0, clockwise: true); path.line(to: p(10.6, 9.2)) }
        }, gray),
    ]

    /// Swift's bird: the outline of the logo as Simple Icons draws it (CC0), without the tile it sits on.
    private static let swiftBird = "M 9.27 13.89 C 12.18 12.14 13.9 8.83 13.19 6.02 C 13.18 5.95 13.16 5.89 13.14 5.83 L 13.14 5.83 C 14.6 4.03 14.2 2.11 14.02 2.47 C 13.26 3.95 11.85 3.58 11.13 3.21 C 11.06 3.17 10.99 3.13 10.93 3.1 L 10.91 3.09 L 10.91 3.09 C 9.42 2.29 7.41 2.24 5.39 3.1 C 3.74 3.82 2.35 5.01 1.4 6.52 C 1.86 6.18 2.35 5.89 2.88 5.64 C 5.02 4.64 7.16 4.71 8.68 5.64 C 6.52 7.3 4.72 9.46 3.33 11.22 C 3.07 11.52 2.83 11.85 2.62 12.2 C 4.28 10.68 6.89 8.78 7.83 8.25 C 5.84 10.36 4.08 12.95 4.17 12.86 C 7.3 9.7 10.2 7.92 10.2 7.92 C 10.31 7.86 10.39 7.81 10.45 7.77 C 10.51 7.92 10.56 8.08 10.61 8.24 C 11.11 10.07 10.55 12.16 9.27 13.89 Z"

    /// A gear of our own drawing: eight teeth round a rim, and the hole for the shaft.
    private static func gear() {
        let rim = NSBezierPath()
        for k in 0..<8 {
            let a = CGFloat(k) * .pi / 4
            // Each tooth: up its flank, across its top, down the other flank; the rim runs on to the next.
            for (radius, turn) in [(4.3, -0.27), (5.8, -0.15), (5.8, 0.15), (4.3, 0.27)] as [(CGFloat, CGFloat)] {
                let point = p(8 + radius * cos(a + turn), 8 + radius * sin(a + turn))
                if rim.isEmpty { rim.move(to: point) } else { rim.line(to: point) }
            }
        }
        rim.close()
        rim.lineWidth = stroke
        rim.lineJoinStyle = .round
        rim.stroke()
        ring(8, 8, 1.9)
    }

    private static func hash() {
        line([(6.4, 13), (5.4, 3)]); line([(10.6, 13), (9.6, 3)])
        line([(3, 10.3), (13.4, 10.3)]); line([(2.6, 5.7), (13, 5.7)])
    }

    private static let yellow = adaptive(0xE2A900, 0xF2C55C)

    /// Python's two snakes: the outline of the logo as Simple Icons draws it (CC0), brought into the icon's
    /// square as moves, lines and curves. Each is a body and, as a hole in it, an eye.
    private static let pythonBlue = "M 7.91 15.2 C 7.33 15.2 6.77 15.15 6.27 15.06 C 4.82 14.8 4.56 14.27 4.56 13.27 L 4.56 11.96 L 7.99 11.96 L 7.99 11.53 L 3.27 11.53 C 2.27 11.53 1.39 10.93 1.12 9.79 C 0.8 8.48 0.79 7.66 1.12 6.29 C 1.36 5.28 1.95 4.55 2.95 4.55 L 4.13 4.55 L 4.13 6.12 C 4.13 7.26 5.11 8.26 6.27 8.26 L 9.71 8.26 C 10.66 8.26 11.42 9.04 11.42 10.0 L 11.42 13.27 C 11.42 14.21 10.64 14.9 9.7 15.06 L 7.91 15.2 M 6.06 14.15 C 6.41 14.15 6.7 13.85 6.7 13.49 C 6.7 13.13 6.41 12.84 6.06 12.84 L 5.41 13.49 C 5.41 13.85 5.7 14.15 6.06 14.15"
    private static let pythonYellow = "M 11.85 11.53 L 11.85 10.0 C 11.85 8.82 10.85 7.82 9.7 7.82 L 6.27 7.82 C 5.33 7.82 4.56 7.02 4.56 6.08 L 4.56 2.81 C 4.56 1.88 5.37 1.33 6.27 1.06 C 7.36 0.74 8.4 0.68 9.71 1.06 C 10.57 1.31 11.42 1.82 11.42 2.81 L 11.42 4.12 L 7.99 4.12 L 7.99 4.55 L 13.14 4.55 C 14.14 4.55 14.51 5.25 14.86 6.3 C 15.22 7.37 15.2 8.41 14.86 9.79 C 14.61 10.78 14.14 11.53 13.14 11.53 Z M 9.92 3.24 L 10.57 2.59 C 10.57 2.23 10.28 1.94 9.92 1.94 C 9.57 1.94 9.28 2.23 9.28 2.59 C 9.28 2.95 9.57 3.24 9.92 3.24"

    private static func outline(_ data: String) -> NSBezierPath {
        let path = NSBezierPath()
        var numbers = [CGFloat](), op: Character = "M"
        func flush() {
            switch op {
            case "M": path.move(to: p(numbers[0], numbers[1]))
            case "L": path.line(to: p(numbers[0], numbers[1]))
            case "C": path.curve(to: p(numbers[4], numbers[5]), controlPoint1: p(numbers[0], numbers[1]), controlPoint2: p(numbers[2], numbers[3]))
            default: path.close()
            }
            numbers.removeAll()
        }
        var started = false
        for word in data.split(separator: " ") {
            if let value = Double(word) { numbers.append(CGFloat(value)); continue }
            if started { flush() }
            started = true
            op = word.first ?? "Z"
        }
        if started { flush() }
        path.windingRule = .evenOdd
        return path
    }

    private static func python(_ plain: Bool) {
        (plain ? NSColor.black : blue).setFill()
        outline(pythonBlue).fill()
        (plain ? NSColor.black : yellow).setFill()
        outline(pythonYellow).fill()
    }

    private static let byExtension: [String: String] = {
        var map = [String: String]()
        for (kind, extensions) in [
            "react": ["jsx", "tsx"], "header": ["h", "hpp", "hh", "hxx"], "markdown": ["md", "markdown", "mdx"], "text": ["txt", "log", "text", "rtf"],
            "sql": SQLiteFile.extensions, "font": FontFile.extensions, "model": ModelFile.extensions, "table": ["csv", "tsv"], "image": ["png", "jpg", "jpeg", "gif", "svg", "webp", "icns", "ico", "bmp", "tiff", "heic", "pdf"],
            "archive": ["zip", "jar", "tar", "gz", "tgz", "bz2", "xz", "7z", "war", "dmg"], "lock": ["lock"],
        ] { for e in extensions { map[e] = kind } }
        return map
    }()

    /// The kind of file a name stands for — a language Modest highlights, or one of a few it only shows.
    static func kind(of url: URL) -> String? {
        let ext = url.pathExtension.lowercased(), name = url.lastPathComponent
        if name == ".gitignore" || name == ".gitattributes" || name == ".dockerignore" || name == ".npmignore" { return "ignore" }
        if let kind = byExtension[ext] { return kind }
        if let dialect = LexicalLanguage(name: ext) { return dialect == .gitignore ? "ignore" : dialect.rawValue }
        return (CodeLanguage(fileExtension: ext, url: url) ?? CodeLanguage(fileName: name))?.rawValue
    }

    /// A closed outline through the corners, each rounded by the radius beside it.
    private static func rounded(_ corners: [(CGFloat, CGFloat, CGFloat)]) -> NSBezierPath {
        let path = NSBezierPath()
        let last = corners[corners.count - 1], first = corners[0]
        path.move(to: p((last.0 + first.0) / 2, (last.1 + first.1) / 2))
        for (i, c) in corners.enumerated() {
            let next = corners[(i + 1) % corners.count]
            path.appendArc(from: p(c.0, c.1), to: p((c.0 + next.0) / 2, (c.1 + next.1) / 2), radius: c.2)
        }
        path.close()
        path.lineWidth = stroke
        path.lineJoinStyle = .round
        return path
    }

    private static func template(_ name: String, _ draw: @escaping () -> Void) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            NSColor.black.set()
            draw()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = name
        return image
    }

    static let branch: NSImage = {
        let icon = NSImage(size: NSSize(width: 12, height: 14), flipped: true) { _ in
            let path = NSBezierPath()
            path.lineWidth = 1.3
            path.appendOval(in: NSRect(x: 0.75, y: 0.75, width: 4, height: 4))
            path.appendOval(in: NSRect(x: 6.75, y: 2.75, width: 4, height: 4))
            path.move(to: NSPoint(x: 2.75, y: 4.75))
            path.line(to: NSPoint(x: 2.75, y: 13))
            path.move(to: NSPoint(x: 2.75, y: 9.75))
            path.line(to: NSPoint(x: 6.75, y: 9.75))
            path.curve(to: NSPoint(x: 8.75, y: 7.75), controlPoint1: NSPoint(x: 7.85, y: 9.75), controlPoint2: NSPoint(x: 8.75, y: 8.85))
            path.line(to: NSPoint(x: 8.75, y: 6.75))
            path.lineCapStyle = .round
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        icon.isTemplate = true
        return icon
    }()

    static let primaryWorktree = template("Primary working directory") {
        let outline = rounded([(1.9, 8.8, 0.9), (8, 14, 1.2), (14.1, 8.8, 0.9),
                               (14.1, 2.2, 1.5), (1.9, 2.2, 1.5)])
        NSColor.black.withAlphaComponent(0.13).setFill()
        outline.fill()
        NSColor.black.set()
        outline.stroke()
        line([(6, 2.3), (6, 7), (10, 7), (10, 2.3)])
    }

    static let commit = template("Commit") {
        ring(8, 8, 3.6, width: 1.6)
        line([(1, 8), (4.4, 8)], width: 1.6)
        line([(11.6, 8), (15, 8)], width: 1.6)
    }

    static let check = template("Selected") {
        line([(2.6, 7.6), (6.2, 4), (13.5, 12)])
    }

    static let history = template("Commit history") {
        curve { path in
            path.appendArc(withCenter: p(8.5, 8), radius: 5.9, startAngle: 180, endAngle: -137, clockwise: true)
        }
        line([(0.6, 10.1), (2.6, 7.9), (4.8, 10.1)])
        line([(8.5, 11.5), (8.5, 8), (10.9, 6.4)])
    }

    static let moved = template("Moved") {
        line([(2, 13), (2, 6), (14, 6)], width: 1.6)
        line([(10, 10), (14, 6), (10, 2)], width: 1.6)
    }

    static let changes = template("Changed files") {
        line([(4, 9.5), (12, 9.5)])
        line([(8, 13.5), (8, 5.5)])
        line([(4, 2.5), (12, 2.5)])
    }

    static let close = template("Close") {
        line([(3.7, 3.7), (12.3, 12.3)])
        line([(3.7, 12.3), (12.3, 3.7)])
    }

    static let info = template("Details") {
        ring(8, 8, 6)
        line([(8, 5), (8, 8.3)])
        line([(8, 10.8), (8, 11)], width: 1.8)
    }

    static let previous = template("Previous") {
        line([(10, 12.5), (5.5, 8), (10, 3.5)])
    }

    static let next = template("Next") {
        line([(6, 12.5), (10.5, 8), (6, 3.5)])
    }

    static let chevronUp = template("Expand") {
        line([(2, 5), (8, 11), (14, 5)], width: 2)
    }

    /// A folder: its outline — the tab at the top left, the body under it — and a breath of its colour inside.
    static let folder = template("folder") {
        let outline = rounded([(1.6, 13.2, 1.7), (6, 13.2, 0.9), (7.7, 11.3, 0.7), (14.4, 11.3, 1.7), (14.4, 3, 1.7), (1.6, 3, 1.7)])
        NSColor.black.withAlphaComponent(0.13).setFill()
        outline.fill()
        NSColor.black.set()
        outline.stroke()
    }
    static let folderTint = gray

    /// A file nothing is known of: a sheet with its corner turned down, and nothing written on it.
    static let document = template("file") {
        rounded([(3.4, 13.7, 1.5), (9.2, 13.7, 0.5), (12.6, 10.3, 0.5), (12.6, 2.3, 1.5), (3.4, 2.3, 1.5)]).stroke()
        line([(9.2, 13.4), (9.2, 10.3), (12.3, 10.3)])
    }

    @MainActor private static var cache = [String: Look]()

    /// nil: nothing is known of the file, and it keeps the plain document.
    @MainActor static func look(for url: URL) -> Look? {
        guard let kind = kind(of: url) else { return nil }
        if let known = cache[kind] { return known }
        guard let (art, tint) = table[kind] else { return nil }
        func render(plain: Bool) -> NSImage {
            NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            NSColor.black.set()
            /// Letters at one size for every icon of the kind, their capitals centred in the square: across by
            /// the ink they leave, up and down by the height of a capital — the same for all, round or flat.
            func write(_ text: String, size: CGFloat, weight: NSFont.Weight, lowered: CGFloat = 0) {
                let font = NSFont.systemFont(ofSize: size, weight: weight)
                let letters = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black, .kern: -0.25])
                let ink = CTLineGetImageBounds(CTLineCreateWithAttributedString(letters), nil)
                letters.draw(at: NSPoint(x: (rect.width - ink.width) / 2 - ink.minX, y: (rect.height - font.capHeight) / 2 + font.descender - lowered))
            }
            /// A frame with a breath of its own colour inside: the template keeps the faintness when it is tinted.
            func framed(_ frame: NSRect) {
                NSColor.black.withAlphaComponent(0.13).setFill()
                NSBezierPath(roundedRect: frame, xRadius: 2.6, yRadius: 2.6).fill()
                NSColor.black.set()
                box(frame)
            }
            switch art {
            case .shape(let draw): draw()
            case .letters(let text):
                framed(wideFrame)   // one width and one size of letter for every pair, whatever the letters
                write(text, size: 7, weight: .bold, lowered: 0.5)   // a pixel down: small bold capitals sit high to the eye
            case .boxed(let text):
                framed(NSRect(x: 2.3, y: 2.3, width: 11.4, height: 11.4))
                write(text, size: 8.6, weight: .semibold)
            case .logo(let draw): draw(plain)
            }
            return true
        }
        }
        let image = render(plain: false)
        var isLogo = false
        if case .logo = art { isLogo = true }
        image.isTemplate = !isLogo
        image.accessibilityDescription = kind
        var look = Look(image: image, tint: tint)
        if isLogo {
            let plain = render(plain: true)
            plain.isTemplate = true
            look.plain = plain
        }
        cache[kind] = look
        return look
    }

    /// Debug: every icon with a file name it is given to, in the light and the dark appearance side by side.
    @MainActor static func sheet() -> NSImage {
        let samples = ["src/", "data.json", "config.yaml", "Cargo.toml", "pom.xml", "index.html", "site.css", "theme.scss", "Main.java", "App.kt", "build.gradle",
                       "View.swift", "tool.py", "Gemfile", "init.lua", "app.js", "app.ts", "Page.tsx", "main.go", "lib.rs", "main.c", "main.h", "main.cpp",
                       "run.sh", "schema.sql", "Dockerfile", "setup.ini", "app.properties", "Makefile", "fix.patch", "README.md", "notes.txt", "data.csv",
                       "logo.png", "dist.zip", ".gitignore", "yarn.lock", "unknown.xyz"]
        let rowH: CGFloat = 26, colW: CGFloat = 200, rows = (samples.count + 1) / 2
        let size = NSSize(width: colW * 4, height: CGFloat(rows) * rowH + 16)
        let image = NSImage(size: size)
        image.lockFocusFlipped(true)
        for (half, name) in [NSAppearance.Name.aqua, .darkAqua].enumerated() {
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                let x0 = CGFloat(half) * colW * 2
                (half == 0 ? NSColor(white: 0.95, alpha: 1) : NSColor(white: 0.14, alpha: 1)).setFill()
                NSRect(x: x0, y: 0, width: colW * 2, height: size.height).fill()
                for (i, sample) in samples.enumerated() {
                    let x = x0 + CGFloat(i / rows) * colW + 14, y = CGFloat(i % rows) * rowH + 8
                    let isFolder = sample.hasSuffix("/")
                    let look = isFolder ? Look(image: folder, tint: folderTint) : look(for: URL(fileURLWithPath: "/" + sample))
                    let glyph = look?.image ?? document
                    let tinted = NSImage(size: glyph.size, flipped: false) { r in
                        glyph.draw(in: r)
                        guard glyph.isTemplate else { return true }   // a logo keeps its colours
                        (look?.tint ?? NSColor.secondaryLabelColor).set()
                        r.fill(using: .sourceIn)
                        return true
                    }
                    tinted.draw(in: NSRect(x: x + (18 - glyph.size.width) / 2, y: y + (rowH - glyph.size.height) / 2, width: glyph.size.width, height: glyph.size.height),
                                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    NSAttributedString(string: sample, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
                        .draw(at: NSPoint(x: x + 24, y: y + 4))
                }
            }
        }
        image.unlockFocus()
        return image
    }
}
