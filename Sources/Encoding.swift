import Foundation

/// How a file's bytes are text: the character set and whether the file starts with a byte-order mark. A tab keeps
/// the encoding its file came in and saves in it again; nothing is rewritten in another one unless asked to.
struct FileEncoding: Equatable {
    let encoding: String.Encoding
    var bom = false

    static let utf8 = FileEncoding(encoding: .utf8)
    static let utf16LE = FileEncoding(encoding: .utf16LittleEndian), utf16BE = FileEncoding(encoding: .utf16BigEndian)
    static let windows1251 = FileEncoding(encoding: .windowsCP1251), windows1252 = FileEncoding(encoding: .windowsCP1252)
    static let latin1 = FileEncoding(encoding: .isoLatin1)
    static let koi8r = cf(.KOI8_R), cp866 = cf(.dosRussian)

    private static func cf(_ e: CFStringEncodings) -> FileEncoding {
        FileEncoding(encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue))))
    }

    /// What File > Reopen with Encoding and Convert to Encoding offer, as IDEA's list starts: Unicode first, then the
    /// single-byte sets of Western, Central and Eastern Europe and Cyrillic, then East Asian ones.
    static let offered: [FileEncoding] = [
        .utf8, FileEncoding(encoding: .utf8, bom: true), FileEncoding(encoding: .utf16LittleEndian, bom: true),
        FileEncoding(encoding: .utf16BigEndian, bom: true), .utf16LE, .utf16BE,
        .windows1252, .latin1, FileEncoding(encoding: .isoLatin2), cf(.isoLatin9), FileEncoding(encoding: .windowsCP1250),
        .windows1251, .koi8r, cf(.KOI8_U), .cp866, cf(.isoLatinCyrillic), cf(.macCyrillic),
        FileEncoding(encoding: .macOSRoman), FileEncoding(encoding: .windowsCP1253), FileEncoding(encoding: .windowsCP1254),
        FileEncoding(encoding: .shiftJIS), FileEncoding(encoding: .japaneseEUC), cf(.GB_18030_2000), cf(.big5), cf(.EUC_KR),
    ]

    /// IDEA's names: "UTF-8", "windows-1251", "UTF-16LE"; a byte-order mark is said after it.
    var name: String {
        let cf = CFStringConvertNSStringEncodingToEncoding(encoding.rawValue)
        var name = (CFStringConvertEncodingToIANACharSetName(cf) as String?) ?? encoding.description
        if name.lowercased().hasPrefix("utf") || name.lowercased().hasPrefix("koi8") { name = name.uppercased() }
        return bom ? name + " BOM" : name
    }

    /// Two or four bytes a character: the file is cut into lines by code units, not bytes.
    var isWide: Bool { [.utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian, .utf16, .utf32].contains(encoding) }

    var bomBytes: [UInt8] {
        guard bom else { return [] }
        switch encoding {
        case .utf8: return [0xEF, 0xBB, 0xBF]
        case .utf16LittleEndian: return [0xFF, 0xFE]
        case .utf16BigEndian: return [0xFE, 0xFF]
        case .utf32LittleEndian: return [0xFF, 0xFE, 0, 0]
        case .utf32BigEndian: return [0, 0, 0xFE, 0xFF]
        default: return []
        }
    }

    // MARK: Telling it from the bytes

    fileprivate static let binaryProbeBytes = 8192

    /// The byte-order mark the file starts with, if any (UTF-32's before UTF-16's: they begin alike).
    static func bom(of data: Data) -> FileEncoding? {
        let b = [UInt8](data.prefix(4))
        if b.starts(with: [0xFF, 0xFE, 0, 0]) { return FileEncoding(encoding: .utf32LittleEndian, bom: true) }
        if b.starts(with: [0, 0, 0xFE, 0xFF]) { return FileEncoding(encoding: .utf32BigEndian, bom: true) }
        if b.starts(with: [0xEF, 0xBB, 0xBF]) { return FileEncoding(encoding: .utf8, bom: true) }
        if b.starts(with: [0xFF, 0xFE]) { return FileEncoding(encoding: .utf16LittleEndian, bom: true) }
        if b.starts(with: [0xFE, 0xFF]) { return FileEncoding(encoding: .utf16BigEndian, bom: true) }
        return nil
    }

    /// UTF-16 without a mark gives itself away by its zero bytes: Latin text has one in every other byte, all on the
    /// same side. Anything else with zeros in it is not text.
    static func wideWithoutBOM(_ data: Data) -> FileEncoding? {
        let sampleBytes = 4096
        let n = min(data.count, sampleBytes) & ~1
        guard n >= 4 else { return nil }
        var zeroEven = 0, zeroOdd = 0
        data.withUnsafeBytes { p in
            for i in 0..<n where p[i] == 0 { if i & 1 == 0 { zeroEven += 1 } else { zeroOdd += 1 } }
        }
        let half = n / 2
        if zeroOdd * 10 > half * 4 && zeroEven * 20 < half { return .utf16LE }
        if zeroEven * 10 > half * 4 && zeroOdd * 20 < half { return .utf16BE }
        return nil
    }

    /// Whether the bytes are text at all: marked or patterned as UTF-16/32, or free of zero bytes at their start.
    static func isText(_ data: Data) -> Bool {
        bom(of: data) != nil || wideWithoutBOM(data) != nil || !data.prefix(FileEncoding.binaryProbeBytes).contains(0)
    }

    /// UTF-8 with a few bad bytes in it (a log cut mid-character, a stray byte): its many valid sequences outnumber
    /// the bad ones. It stays UTF-8 — read-only, since the bad bytes cannot be written back — rather than read
    /// as a single-byte set, which would garble every other character.
    static func mostlyUTF8(_ data: Data) -> Bool {
        var good = 0, bad = 0
        data.withUnsafeBytes { p in
            let n = p.count
            var i = 0
            while i < n {
                let b = p[i]
                if b < 0x80 { i += 1; continue }
                let len = b >= 0xF0 && b <= 0xF4 ? 4 : b >= 0xE0 ? 3 : b >= 0xC2 && b <= 0xDF ? 2 : 0
                var ok = len > 0 && i + len <= n
                if ok { for k in 1..<len where p[i + k] & 0xC0 != 0x80 { ok = false; break } }
                if ok { good += 1; i += len } else { bad += 1; i += 1 }
            }
        }
        return good > 0 && good >= bad * 4
    }

    /// Bytes that are not UTF-8: a single-byte set, guessed. Cyrillic letters come in runs — whole words above 127 —
    /// while a Western accent stands alone among ASCII letters. Of the Cyrillic sets, the one whose lowercase range
    /// holds the most of those bytes is it: running text is mostly lowercase.
    static func guess(_ data: Data) -> FileEncoding {
        var high = 0, inRuns = 0, cp1251 = 0, koi8 = 0, dos = 0
        data.withUnsafeBytes { p in
            let n = p.count
            for i in 0..<n {
                let b = p[i]
                guard b >= 0x80 else { continue }
                high += 1
                if (i > 0 && p[i - 1] >= 0x80) || (i + 1 < n && p[i + 1] >= 0x80) { inRuns += 1 }
                if b >= 0xE0 { cp1251 += 1 }                                       // а–я in windows-1251
                if b >= 0xC0 && b <= 0xDF { koi8 += 1 }                            // а–я in KOI8-R
                if (b >= 0xA0 && b <= 0xAF) || (b >= 0xE0 && b <= 0xEF) { dos += 1 } // а–п, р–я in CP866
            }
        }
        guard high > 0, inRuns * 2 > high else { return .windows1252 }
        if koi8 > cp1251 && koi8 >= dos { return .koi8r }
        if dos > cp1251 { return .cp866 }
        return .windows1251
    }
}

/// A file's bytes made text, and in what. `exact`: written back, the text gives these very bytes again (line
/// endings aside, which come out as the file's first kind). A text that would not is shown but cannot be edited.
struct DecodedText {
    let buffer: TextBuffer
    let encoding: FileEncoding
    let exact: Bool
}

extension TextBuffer {
    /// The bytes as text: in `forced` when the user chose an encoding; otherwise in what they are marked or look
    /// like — a byte-order mark, UTF-16 by its zeros, UTF-8 when every sequence is valid, `prefer` (the encoding the
    /// file was open in) when the bytes fit it, else a guessed single-byte set. nil: not text.
    static func decode(_ data: Data, as forced: FileEncoding? = nil, prefer: FileEncoding? = nil, index: Bool = false) -> DecodedText? {
        if let forced { return decode(data, in: forced, index: index) }
        if let marked = FileEncoding.bom(of: data) ?? FileEncoding.wideWithoutBOM(data) { return decode(data, in: marked, index: index) }
        guard !data.prefix(FileEncoding.binaryProbeBytes).contains(0) else { return nil }
        let utf8 = TextBuffer(data: data, index: index)
        if utf8.validUTF8 { return DecodedText(buffer: utf8, encoding: .utf8, exact: true) }
        if let prefer, prefer.encoding != .utf8, case let d = decode(data, in: prefer), d.exact { return d }
        if FileEncoding.mostlyUTF8(data) { return DecodedText(buffer: utf8, encoding: FileEncoding(encoding: .utf8, bom: utf8.startedWithBOM), exact: false) }
        return decode(data, in: FileEncoding.guess(data))
    }

    private static func decode(_ data: Data, in e: FileEncoding, index: Bool = false) -> DecodedText {
        if e.encoding == .utf8 {   // (the fast path; it skips a mark by itself)
            let b = TextBuffer(data: data, index: index)
            return DecodedText(buffer: b, encoding: FileEncoding(encoding: .utf8, bom: b.startedWithBOM), exact: b.validUTF8)
        }
        let mark = FileEncoding.bom(of: data)
        let hasMark = mark?.encoding == e.encoding
        let body = hasMark ? data.dropFirst(mark!.bomBytes.count) : data
        let used = FileEncoding(encoding: e.encoding, bom: hasMark)
        if let s = String(data: body, encoding: e.encoding) {
            // Single-byte sets map some bytes to nothing; a text that would not come back the same is not to be edited.
            let again = s.data(using: e.encoding, allowLossyConversion: false)
            return DecodedText(buffer: TextBuffer(string: s), encoding: used, exact: again == body)
        }
        // Bytes this encoding has no characters for: shown byte by byte, read-only, until reopened in the right one.
        return DecodedText(buffer: TextBuffer(string: String(decoding: body.map { UInt16($0) }, as: UTF16.self)), encoding: used, exact: false)
    }

    /// The text as the bytes of `e`, a mark first if it had one. nil: a character `e` has no bytes for.
    func data(as e: FileEncoding) -> Data? {
        if e == .utf8 { return data() }
        let utf8 = data()
        if e.encoding == .utf8 { return Data(e.bomBytes) + utf8 }
        guard let s = String(data: utf8, encoding: .utf8), let body = s.data(using: e.encoding, allowLossyConversion: false) else { return nil }
        return Data(e.bomBytes) + body
    }
}
