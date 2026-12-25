import AppKit

/// A colour written in the text — `#1a2b3c`, `rgb(10, 20, 30)`, `Color(0xFF112233)`, `red: 0.1, green: …` —
/// found so the gutter can show it, and written back in the same form when it is changed.
enum ColorLiteral {
    enum Form: Equatable {
        case hex(digits: Int, upper: Bool, alphaFirst: Bool)   // #rgb #rgba #rrggbb #rrggbbaa; Android puts alpha first
        case function(alpha: Bool)                              // rgb(…) / rgba(…)
        case call(digits: Int, upper: Bool)                     // Color(0xAARRGGBB): the digits only
        case components(alphaLabel: String?)                    // red: … green: … blue: … [alpha|opacity: …]
    }

    struct Found: Equatable {
        var range: Range<Int>   // the UTF-16 units that are rewritten when the colour changes
        var red, green, blue, alpha: Double
        var form: Form

        var color: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
        /// As the renderer packs a colour: R in the low byte.
        var packed: UInt32 {
            func byte(_ v: Double) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
            return byte(red) | byte(green) << 8 | byte(blue) << 16 | byte(alpha) << 24
        }
    }

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    private static let hex = regex("(?<![&\\w])#([0-9a-fA-F]{8}|[0-9a-fA-F]{6}|[0-9a-fA-F]{3,4})(?![0-9A-Za-z_])")
    private static let function = regex("\\brgba?\\(\\s*(\\d{1,3})\\s*[, ]\\s*(\\d{1,3})\\s*[, ]\\s*(\\d{1,3})\\s*(?:[,/]\\s*([\\d.]+%?)\\s*)?\\)")
    private static let call = regex("\\bColor\\(\\s*0[xX]([0-9a-fA-F]{8}|[0-9a-fA-F]{6})\\s*\\)")
    private static let number = "([\\d.]+)(\\s*/\\s*255(?:\\.0)?)?"
    private static let components = regex("\\bred:\\s*\(number)\\s*,\\s*green:\\s*\(number)\\s*,\\s*blue:\\s*\(number)(?:\\s*,\\s*(alpha|opacity):\\s*([\\d.]+))?")

    /// Languages where a "#" begins a comment: there a colour is taken only from inside quotes.
    private static let hashComments: Set<CodeLanguage> = [.python, .ruby, .r, .hcl, .bash, .yaml, .toml, .ini, .properties, .make, .dockerfile, .nginx, .graphql, .http]
    /// Where eight hex digits are read alpha first, as Android writes them.
    private static let alphaFirst: Set<CodeLanguage> = [.xml, .kotlin, .java]

    /// The first colour on the line, if it has one.
    static func find(in line: [UInt16], _ language: CodeLanguage) -> Found? {
        guard line.count >= 4, line.count < 2000 else { return nil }
        // Most lines have none of these: a "#", "rgb", "0x" or "red:" — and are not looked at further.
        var maybe = false
        for (i, c) in line.enumerated() {
            if c == 35 { maybe = true; break }
            guard i + 2 < line.count else { break }
            if c == 114, (line[i + 1] == 103 && line[i + 2] == 98) || (line[i + 1] == 101 && line[i + 2] == 100) { maybe = true; break }
            if c == 48, line[i + 1] | 0x20 == 120 { maybe = true; break }
        }
        guard maybe else { return nil }
        let text = String(decoding: line, as: UTF16.self) as NSString
        let whole = NSRange(location: 0, length: text.length)
        var best: Found?
        func take(_ found: Found?) { if let found, best.map({ found.range.lowerBound < $0.range.lowerBound }) ?? true { best = found } }

        hex.enumerateMatches(in: text as String, range: whole) { m, _, stop in
            guard let m else { return }
            if hashComments.contains(language) {   // "#fff" in quotes, not a comment that happens to spell one
                guard m.range.location > 0, [34, 39].contains(text.character(at: m.range.location - 1)) else { return }
            }
            let digits = text.substring(with: m.range(at: 1))
            var v = digits.map { Double(Int(String($0), radix: 16)!) }
            if v.count <= 4 { v = v.flatMap { [$0, $0] } }
            var parts = stride(from: 0, to: v.count, by: 2).map { (v[$0] * 16 + v[$0 + 1]) / 255 }
            let first = alphaFirst.contains(language) && parts.count == 4
            if first { parts = Array(parts[1...]) + [parts[0]] }
            take(Found(range: m.range.location..<(m.range.location + m.range.length), red: parts[0], green: parts[1], blue: parts[2],
                       alpha: parts.count == 4 ? parts[3] : 1,
                       form: .hex(digits: digits.count, upper: digits.contains(where: \.isUppercase), alphaFirst: alphaFirst.contains(language))))
            stop.pointee = true
        }
        if let m = function.firstMatch(in: text as String, range: whole) {
            let c = (1...3).map { Double(text.substring(with: m.range(at: $0))) ?? 0 }
            var a = 1.0
            let has = m.range(at: 4).location != NSNotFound
            if has {
                let s = text.substring(with: m.range(at: 4))
                a = s.hasSuffix("%") ? (Double(s.dropLast()) ?? 100) / 100 : Double(s) ?? 1
            }
            if c.allSatisfy({ $0 <= 255 }) {
                take(Found(range: m.range.location..<(m.range.location + m.range.length), red: c[0] / 255, green: c[1] / 255, blue: c[2] / 255, alpha: min(a, 1), form: .function(alpha: has)))
            }
        }
        if let m = call.firstMatch(in: text as String, range: whole) {
            let r = m.range(at: 1), digits = text.substring(with: r)
            let v = UInt64(digits, radix: 16) ?? 0
            func part(_ shift: UInt64) -> Double { Double(v >> shift & 0xFF) / 255 }
            take(Found(range: r.location..<(r.location + r.length), red: part(16), green: part(8), blue: part(0), alpha: digits.count == 8 ? part(24) : 1,
                       form: .call(digits: digits.count, upper: digits.contains(where: \.isUppercase))))
        }
        if let m = components.firstMatch(in: text as String, range: whole) {
            func value(_ group: Int) -> Double {
                let v = Double(text.substring(with: m.range(at: group))) ?? 0
                return m.range(at: group + 1).location != NSNotFound ? v / 255 : v
            }
            let label = m.range(at: 7).location != NSNotFound ? text.substring(with: m.range(at: 7)) : nil
            let c = [value(1), value(3), value(5)]
            if c.allSatisfy({ $0 <= 1 }) {
                take(Found(range: m.range.location..<(m.range.location + m.range.length), red: c[0], green: c[1], blue: c[2],
                           alpha: label != nil ? min(Double(text.substring(with: m.range(at: 8))) ?? 1, 1) : 1, form: .components(alphaLabel: label)))
            }
        }
        return best
    }

    /// The same literal for another colour, in the form the old one was written in. A form with no place for
    /// transparency gets one only when the colour is no longer opaque.
    static func text(_ form: Form, red: Double, green: Double, blue: Double, alpha: Double) -> String {
        func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        let r = byte(red), g = byte(green), b = byte(blue), a = byte(alpha)
        func hexDigits(_ parts: [Int], upper: Bool) -> String { parts.map { String(format: upper ? "%02X" : "%02x", $0) }.joined() }
        func trimmed(_ v: Double) -> String {
            var s = String(format: "%.3f", v)
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s += "0" }
            return s
        }
        switch form {
        case .hex(let digits, let upper, let alphaFirst):
            let withAlpha = digits == 4 || digits == 8 || a < 255
            var parts = [r, g, b]
            if withAlpha { if alphaFirst { parts.insert(a, at: 0) } else { parts.append(a) } }
            // The short form, when it was the short form and the colour still fits it.
            if digits <= 4, parts.allSatisfy({ $0 % 17 == 0 }) {
                return "#" + parts.map { String(format: upper ? "%X" : "%x", $0 / 17) }.joined()
            }
            return "#" + hexDigits(parts, upper: upper)
        case .function(let hadAlpha):
            if hadAlpha || a < 255 {
                let shown = (alpha * 100).rounded() / 100   // CSS writes a whole alpha without the ".0"
                return "rgba(\(r), \(g), \(b), \(shown == shown.rounded() ? String(Int(shown)) : trimmed(shown)))"
            }
            return "rgb(\(r), \(g), \(b))"
        case .call(let digits, let upper):
            return hexDigits(digits == 8 || a < 255 ? [a, r, g, b] : [r, g, b], upper: upper)
        case .components(let label):
            let base = "red: \(trimmed(red)), green: \(trimmed(green)), blue: \(trimmed(blue))"
            return label != nil || a < 255 ? base + ", \(label ?? "alpha"): \(trimmed(alpha))" : base
        }
    }
}
