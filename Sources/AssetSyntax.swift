/// ASCII scene descriptions, material libraries and ignore patterns.
extension LineLexer {
    private static let usdKeywords: Set<String> = [
        "def", "over", "class", "rel", "custom", "uniform", "varying", "config", "variantSet",
        "add", "append", "prepend", "delete", "reorder", "references", "payload", "inherits",
        "specializes", "subLayers", "variantSets", "variants", "timeSamples", "dictionary"
    ]

    private static let usdTypes: Set<String> = {
        var types: Set<String> = [
            "bool", "uchar", "int", "uint", "int64", "uint64", "timecode", "string", "token", "asset",
            "matrix2d", "matrix3d", "matrix4d", "frame4d", "int2", "int3", "int4"
        ]
        for (scalar, suffix) in [("half", "h"), ("float", "f"), ("double", "d")] {
            types.insert(scalar)
            for n in 2...4 { types.insert("\(scalar)\(n)") }
            for role in ["point3", "vector3", "normal3", "color3", "color4", "quat", "texCoord2", "texCoord3"] {
                types.insert(role + suffix)
            }
        }
        return types
    }()

    static func usda(_ text: [UInt16], quote: inout UInt16, colors: UnsafeMutablePointer<UInt8>?) {
        let n = text.count
        func at(_ i: Int) -> UInt16 { i < n ? text[i] : 0 }
        func letter(_ c: UInt16) -> Bool { c == 95 || (97...122).contains(c | 32) || c >= 128 }
        func digit(_ c: UInt16) -> Bool { (48...57).contains(c) }
        var i = 0
        while i < n {
            let start = i, c = text[i]
            var kind = Kind.plain
            if quote != 0 || c == 34 || c == 39 || c == 64 || c == 60 {
                let delimiter = quote != 0 ? quote : (c == 60 ? 62 : c)
                if quote == 0 {
                    i += 1
                    if at(i) == c && at(i + 1) == c && c != 60 { quote = c; i += 2 }
                }
                while i < n {
                    if text[i] == 92 { i = min(n, i + 2); continue }
                    if text[i] == delimiter {
                        if quote == 0 { i += 1; break }
                        if at(i + 1) == quote && at(i + 2) == quote { quote = 0; i += 3; break }
                    }
                    i += 1
                }
                kind = delimiter == 62 ? .meta : .string
            } else if c == 35 {
                kind = i == 0 && text.starts(with: "#usda ".utf16) ? .meta : .comment
                i = n
            } else if letter(c) {
                i += 1
                while letter(at(i)) || digit(at(i)) || at(i) == 58 { i += 1 }
                guard colors != nil else { continue }
                let word = String(decoding: text[start..<i], as: UTF16.self)
                if usdKeywords.contains(word) { kind = .keyword }
                else if usdTypes.contains(word) || (65...90).contains(c) { kind = .builtinType }
                else if word == "true" || word == "false" { kind = .constant }
                else { kind = .key }
            } else if digit(c) || (c == 46 && digit(at(i + 1))) {
                i += 1
                while digit(at(i)) || at(i) == 46 { i += 1 }
                if at(i) | 32 == 101 {
                    i += 1
                    if at(i) == 43 || at(i) == 45 { i += 1 }
                    while digit(at(i)) { i += 1 }
                }
                kind = .number
            } else { i += 1 }
            if kind != .plain { colors?.advanced(by: start).update(repeating: kind.rawValue, count: i - start) }
        }
    }

    static func material(_ text: [UInt16], _ colors: UnsafeMutablePointer<UInt8>) {
        var i = 0, directive = ""
        while i < text.count {
            if text[i] <= 32 { i += 1; continue }
            if text[i] == 35 {
                colors.advanced(by: i).update(repeating: Kind.comment.rawValue, count: text.count - i)
                return
            }
            let start = i
            while i < text.count && text[i] > 32 && text[i] != 35 { i += 1 }
            let word = String(decoding: text[start..<i], as: UTF16.self)
            let kind: Kind
            if directive.isEmpty { directive = word; kind = .keyword }
            else if directive == "newmtl" { kind = .key }
            else if Double(word) != nil { kind = .number }
            else if word.hasPrefix("-") { kind = .meta }
            else { kind = .string }
            colors.advanced(by: start).update(repeating: kind.rawValue, count: i - start)
        }
    }

    static func ignore(_ text: [UInt16], _ colors: UnsafeMutablePointer<UInt8>) {
        if text.first == 35 { colors.update(repeating: Kind.comment.rawValue, count: text.count); return }
        var i = 0, bracket = false
        while i < text.count {
            switch text[i] {
            case 92:
                colors[i] = Kind.meta.rawValue
                if i + 1 < text.count { i += 1; colors[i] = Kind.meta.rawValue }
            case 33 where i == 0: colors[i] = Kind.keyword.rawValue
            case 91: bracket = true; colors[i] = Kind.constant.rawValue
            case 93 where bracket: bracket = false; colors[i] = Kind.constant.rawValue
            case 42, 63: colors[i] = Kind.constant.rawValue
            case 47: colors[i] = Kind.meta.rawValue
            default: if bracket { colors[i] = Kind.constant.rawValue }
            }
            i += 1
        }
    }
}
