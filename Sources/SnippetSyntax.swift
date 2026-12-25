import Foundation

/// Colours for short, read-only fragments. One Kind per UTF-16 unit, no document tree.
enum SnippetSyntax: Sendable {
    case sql, json, xml

    /// A prefix is enough even when SQLite clipped the value for the grid.
    init?(cell text: String) {
        let bytes = text.utf8.drop(while: { $0 <= 32 })
        guard let first = bytes.first else { return nil }
        switch first {
        case 123, 91: // { [
            let rest = bytes.dropFirst().drop(while: { $0 <= 32 })
            guard let next = rest.first else { return nil }
            if first == 123 {
                guard next == 34 || next == 125 else { return nil }
            } else {
                switch next {
                case 34, 45, 48...57, 91, 93, 123: break
                default:
                    guard rest.starts(with: "true".utf8) || rest.starts(with: "false".utf8) || rest.starts(with: "null".utf8) else { return nil }
                }
            }
            self = .json
        case 60: // <
            guard let next = bytes.dropFirst().first,
                  next == 33 || next == 63 || next == 95 || (97...122).contains(next | 32) || next >= 128,
                  bytes.contains(62) || bytes.contains(61) else { return nil }
            self = .xml
        default:
            // Avoid treating arbitrary labels such as "Update available" as code.
            guard "sciurdwap".utf8.contains(first | 32), bytes.prefix(320).contains(where: { $0 <= 32 }) else { return nil }
            let prefix = String(decoding: bytes.prefix(320), as: UTF8.self).uppercased()
            let words = prefix.split(whereSeparator: \.isWhitespace)
            guard words.count >= 2 else { return nil }
            switch words[0] {
            case "SELECT":
                guard words.count == 2 || words.contains("FROM") || prefix.contains(where: { "*(),;=+?".contains($0) }) ||
                        words[1].first?.isLetter == false else { return nil }
            case "INSERT", "REPLACE": guard words.contains("INTO") else { return nil }
            case "DELETE": guard words[1] == "FROM" else { return nil }
            case "UPDATE": guard words.contains("SET") else { return nil }
            case "WITH": guard prefix.contains("AS"), prefix.contains("(") else { return nil }
            case "CREATE", "ALTER", "DROP":
                guard ["TABLE", "VIEW", "INDEX", "UNIQUE", "TEMP", "TEMPORARY", "TRIGGER", "VIRTUAL"].contains(words[1]) else { return nil }
            case "PRAGMA": break
            default: return nil
            }
            self = .sql
        }
    }

    func kinds(_ text: String, truncated: Bool = false) -> [UInt8] {
        var units = Array(text.utf16)
        var colors = [UInt8](repeating: Kind.plain.rawValue, count: units.count)
        if truncated, units.last == 0x2026 { units.removeLast() }
        guard !units.isEmpty else { return colors }
        colors.withUnsafeMutableBufferPointer { buffer in
            guard let out = buffer.baseAddress else { return }
            switch self {
            case .sql: SQLLight.color(units, out)
            case .xml: MarkupLight.colorXML(units, into: out)
            case .json: colorJSONFragment(units, into: out)
            }
        }
        return colors
    }
}

/// Precomputed on the database reader. Offsets refer to the original UTF-16
/// text, including the CR that TextBuffer drops at the end of a CRLF line.
struct SnippetPreview: Sendable {
    let text: String
    private let colors: [UInt8]
    private let starts: [Int]

    init(_ raw: String, syntax: SnippetSyntax) {
        let tokens = syntax.kinds(raw)
        if syntax == .json, raw.utf8.count <= 256 * 1024, !raw.utf8.contains(10),
           let formatted = Self.indentJSON(raw, tokens) {
            text = formatted
            colors = syntax.kinds(formatted)
        } else {
            text = raw
            colors = tokens
        }
        var offsets = [0]
        for (i, unit) in text.utf16.enumerated() where unit == 10 { offsets.append(i + 1) }
        starts = offsets
    }

    func color(_ line: Int, length: Int, into kinds: inout [UInt8]) {
        let start = starts[line]
        kinds.removeAll(keepingCapacity: true)
        kinds.append(contentsOf: colors[start..<(start + length)])
    }

    // Only change whitespace outside tokens. Keep duplicate keys, escapes and numbers verbatim.
    private static func indentJSON(_ text: String, _ tokens: [UInt8]) -> String? {
        var result = [UInt16](), depth = 0, pending = false
        for (i, unit) in text.utf16.enumerated() {
            let code = tokens[i] == Kind.plain.rawValue ? unit : 0
            if code == 32 || code == 9 || code == 13 { continue }
            if code == 125 || code == 93 {
                depth -= 1
                guard depth >= 0 else { return nil }
                pending = result.last != 123 && result.last != 91
            }
            if pending {
                result.append(10)
                result.append(contentsOf: repeatElement(32, count: depth * 2))
            }
            result.append(unit)
            if code == 58 { result.append(32) }
            if code == 123 || code == 91 { depth += 1 }
            pending = code == 123 || code == 91 || code == 44
            guard depth <= 32, result.count <= 1 << 20 else { return nil }
        }
        return depth == 0 ? String(decoding: result, as: UTF16.self) : nil
    }
}
