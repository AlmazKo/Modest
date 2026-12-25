import Foundation
import Synchronization
import CryptoKit

struct Pos: Comparable {
    var line: Int
    var col: Int
    init(_ line: Int, _ col: Int) { self.line = line; self.col = col }
    static func < (a: Pos, b: Pos) -> Bool { a.line != b.line ? a.line < b.line : a.col < b.col }
}

let tabWidth = 4

func indentWidth(_ l: [UInt16]) -> Int {
    var w = 0
    while w < l.count && (l[w] == 32 || l[w] == 9) { w += 1 }
    return w
}

/// Lines of UTF-16 units; one unit is one grid cell (a tab runs to the next tab stop).
/// Whether a UTF-16 unit takes two columns of the grid: the emoji that are drawn as pictures by default
/// (✅ ❓ ⭐) and the East Asian wide characters. Everything else — and each half of a surrogate pair, which
/// makes two columns of the pair — takes one.
@inline(__always) func isWideUnit(_ c: UInt16) -> Bool {
    c >= 0x1100 && wideRanges.contains { $0.contains(c) }
}
private let wideRanges: [ClosedRange<UInt16>] = [
    0x1100...0x115F, 0x231A...0x231B, 0x23E9...0x23EC, 0x23F0...0x23F0, 0x23F3...0x23F3, 0x25FD...0x25FE, 0x2614...0x2615,
    0x2648...0x2653, 0x267F...0x267F, 0x2693...0x2693, 0x26A1...0x26A1, 0x26AA...0x26AB, 0x26BD...0x26BE, 0x26C4...0x26C5,
    0x26CE...0x26CE, 0x26D4...0x26D4, 0x26EA...0x26EA, 0x26F2...0x26F3, 0x26F5...0x26F5, 0x26FA...0x26FA, 0x26FD...0x26FD,
    0x2705...0x2705, 0x270A...0x270B, 0x2728...0x2728, 0x274C...0x274C, 0x274E...0x274E, 0x2753...0x2755, 0x2757...0x2757,
    0x2795...0x2797, 0x27B0...0x27B0, 0x27BF...0x27BF, 0x2B1B...0x2B1C, 0x2B50...0x2B50, 0x2B55...0x2B55,
    0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
]
/// How many columns a run of units takes, tabs aside.
func displayWidth<S: Sequence>(_ units: S) -> Int where S.Element == UInt16 {
    units.reduce(0) { $0 + (isWideUnit($1) ? 2 : 1) }
}

enum DocumentFile {
    static let indexedSize = 8 << 20
    static let plainSize = 32 << 20
    static let jsonSize = 640 << 20

    /// Pin the root while a preview or search is alive. Resolve each descendant
    /// in the kernel so a concurrent rename cannot redirect a checked path.
    final class Directory: Sendable {
        private let fd: Int32
        let root: URL

        init?(_ folder: URL) {
            root = folder.standardizedFileURL
            fd = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { return nil }
        }

        deinit { if fd >= 0 { close(fd) } }

        func read(_ path: String, limit: Int) throws -> Data {
            guard !path.isEmpty, !path.hasPrefix("/"), !path.utf8.contains(0),
                  !path.split(separator: "/").contains("..") else { throw POSIXError(.EINVAL) }
            let flags = O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY | O_RESOLVE_BENEATH
            let file = openat(fd, path, flags)
            guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(file) }
            return try DocumentFile.snapshot(descriptor: file, limit: limit).data
        }

        func read(_ url: URL, limit: Int) throws -> Data {
            let path = url.standardizedFileURL.path
            let prefix = root.path == "/" ? "/" : root.path + "/"
            guard path.hasPrefix(prefix) else { throw POSIXError(.EINVAL) }
            return try read(String(path.dropFirst(prefix.count)), limit: limit)
        }
    }

    // Foundation may shorten /private/var to /var. Sandbox filters and SQLite NOFOLLOW use the kernel path.
    static func canonical(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    /// File type probes must not block opening a pipe or read from a device.
    static func prefix(_ url: URL, count: Int) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        guard Stamp(descriptor: fd) != nil else { return nil }
        return try? file.read(upToCount: count)
    }

    struct Snapshot {
        let data: Data
        let stamp: Stamp
    }

    static func read(_ url: URL, limit: Int = Int(UInt32.max) - 1) throws -> Data {
        try snapshot(url, limit: limit, fingerprint: false).data
    }

    /// Never label old bytes with a newer version obtained by stat after decoding.
    static func snapshot(_ url: URL, limit: Int = Int(UInt32.max) - 1, fingerprint: Bool = true) throws -> Snapshot {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        let result = try snapshot(descriptor: fd, limit: limit)
        guard result.stamp == Stamp(url) else { throw POSIXError(.ESTALE) }
        guard fingerprint else { return result }
        return Snapshot(data: result.data, stamp: result.stamp.recording(SHA256.hash(data: result.data)))
    }

    static func snapshot(descriptor fd: Int32, limit: Int) throws -> Snapshot {
        guard let stamp = Stamp(descriptor: fd) else { throw POSIXError(.EINVAL) }
        let size = stamp.byteCount
        guard size <= limit else { throw POSIXError(.EFBIG) }
        // Anonymous storage survives truncation and replacement of the original.
        var data = Data()
        if size >= indexedSize {
            guard let base = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
                  base != MAP_FAILED else { throw POSIXError(.ENOMEM) }
            data = Data(bytesNoCopy: base, count: size, deallocator: .unmap)
        } else { data = Data(count: size) }
        try data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            var offset = 0
            while offset < size {
                try Task.checkCancellation()
                let n = Darwin.read(fd, bytes.baseAddress! + offset, min(size - offset, 1 << 20))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw POSIXError(n == 0 ? .ESTALE : POSIXErrorCode(rawValue: errno) ?? .EIO) }
                offset += n
            }
        }
        guard Stamp(descriptor: fd) == stamp else { throw POSIXError(.ESTALE) }
        return Snapshot(data: data, stamp: stamp)
    }
}

/// Copy-on-write at two levels. A snapshot shares the directory and all blocks.
/// Editing one line copies at most the directory and one block of line descriptors.
private struct LineBlocks<Element: Sendable>: RandomAccessCollection, Sendable {
    private var blocks = [[Element]]()
    private var offsets = [Int]()
    private(set) var endIndex = 0
    var startIndex: Int { 0 }

    init(_ values: [Element] = []) {
        endIndex = values.count
        if values.count <= 512 {
            if !values.isEmpty { blocks = [values]; offsets = [0] }
            return
        }
        var i = 0
        while i < values.count {
            let end = values.count - i < 384 ? values.count : i + 256
            offsets.append(i)
            blocks.append(Array(values[i..<end]))
            i = end
        }
    }

    private func block(_ i: Int) -> Int {
        let guess = i >> 8
        if guess < offsets.count && offsets[guess] <= i &&
            (guess + 1 == offsets.count || offsets[guess + 1] > i) { return guess }
        var lo = 0, hi = offsets.count
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if offsets[mid] <= i { lo = mid } else { hi = mid }
        }
        return lo
    }

    subscript(_ i: Int) -> Element {
        let b = block(i)
        return blocks[b][i - offsets[b]]
    }

    mutating func replaceSubrange(_ range: ClosedRange<Int>, with values: [Element]) {
        let first = block(range.lowerBound), last = block(range.upperBound)
        let a = range.lowerBound - offsets[first], b = range.upperBound - offsets[last]
        let delta = values.count - range.count
        if first == last && delta == 0 && values.count == 1 {
            blocks[first][a] = values[0]
            return
        }
        endIndex += delta
        let size = blocks[first].count + delta
        if first == last && size <= 512 && (size >= 128 || blocks.count == 1) {
            blocks[first].replaceSubrange(a...b, with: values)
            if delta != 0 {
                for i in (first + 1)..<offsets.count { offsets[i] += delta }
            }
            return
        }
        // Repack the two edges and new lines. Include a neighbour after
        // a deletion so repeated joins cannot leave a chain of tiny blocks.
        var left = first, right = last
        var joined = Array(blocks[first][..<a])
        joined.append(contentsOf: values)
        joined.append(contentsOf: blocks[last][(b + 1)...])
        if joined.count < 128 {
            if right + 1 < blocks.count { right += 1; joined += blocks[right] }
            else if left > 0 { left -= 1; joined = blocks[left] + joined }
        }
        let replacement = Self(joined)
        let start = offsets[left]
        blocks.replaceSubrange(left...right, with: replacement.blocks)
        offsets.replaceSubrange(left...right, with: replacement.offsets.map { start + $0 })
        for i in (left + replacement.blocks.count)..<offsets.count { offsets[i] += delta }
    }
}

/// A value snapshot, like the array it replaces. The ordinary editor still works on native
/// UTF-16 arrays. Large UTF-8 documents keep byte ranges and only edited lines in memory.
struct TextLines: Sendable, RandomAccessCollection, ExpressibleByArrayLiteral, Equatable {
    private var native: LineBlocks<[UInt16]>
    private var source: Source?
    private struct Row {
        var start, end, units: UInt32
        var edited: Bool { start == .max }
    }
    private var rows = LineBlocks<Row>()
    private var edits = [UInt32: [UInt16]]()
    private var nextID: UInt32 = 0
    private(set) var unitCount = 0
    var indexed: Bool { source != nil }
    var byteCount: Int? { source?.bytes.count }

    init(_ lines: [[UInt16]]) { native = LineBlocks(lines) }
    init(arrayLiteral elements: [UInt16]...) { self.init(elements) }
    var startIndex: Int { 0 }
    var endIndex: Int { source == nil ? native.count : rows.count }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.elementsEqual(rhs) }

    // Shared by readers on the parser, search and UI queues. Slots are keyed by immutable
    // file offsets, so inserting or removing a line never invalidates a cached value.
    private final class Source: Sendable {
        private static let maxRows = 1024
        private static let maxUnits = 1 << 20
        let bytes: Data
        private struct Cache {
            var rows = [UInt32: [UInt16]]()
            var units = 0
        }
        private let cache = Mutex(Cache())
        init(_ bytes: Data) { self.bytes = bytes }

        func clear() {
            cache.withLock { $0 = Cache() }
        }

        func line(_ row: Row) -> [UInt16] {
            if let hit = cache.withLock({ $0.rows[row.start] }) { return hit }
            let value = bytes.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> [UInt16] in
                let slice = UnsafeRawBufferPointer(rebasing: p[Int(row.start)..<Int(row.end)])
                if row.units == slice.count {
                    return Array(unsafeUninitializedCapacity: slice.count) { out, count in
                        for i in slice.indices { out[i] = UInt16(slice[i]) }
                        count = slice.count
                    }
                }
                return Array(String(decoding: slice, as: UTF8.self).utf16)
            }
            return cache.withLock { cache in
                if let hit = cache.rows[row.start] { return hit }
                if cache.rows.count >= Self.maxRows || cache.units + value.count > Self.maxUnits {
                    cache.rows.removeAll(keepingCapacity: true)
                    cache.units = 0
                }
                cache.rows[row.start] = value
                cache.units += value.count
                return value
            }
        }
    }

    func clearCache() { source?.clear() }

    // Check 64 bytes per iteration without assuming line alignment. Only ASCII
    // can use the byte count directly as the UTF-16 length.
    private static func isASCII(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var i = 0
        while i + 64 <= bytes.count {
            let a = bytes.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
            let b = bytes.loadUnaligned(fromByteOffset: i + 16, as: SIMD16<UInt8>.self)
            let c = bytes.loadUnaligned(fromByteOffset: i + 32, as: SIMD16<UInt8>.self)
            let d = bytes.loadUnaligned(fromByteOffset: i + 48, as: SIMD16<UInt8>.self)
            if (a | b | c | d).max() >= 128 { return false }
            i += 64
        }
        return !bytes[i...].contains { $0 >= 128 }
    }

    private struct Part {
        var rows = [Row]()
        var crlf = false
        var units = 0
    }

    // Each partition owns complete lines. The final partition also owns the
    // empty line after a trailing LF, even when its byte range is empty.
    private static func scan(_ data: Data, _ range: Range<Int>, last: Bool) -> Part? {
        data.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> Part? in
            var part = Part()
            var start = range.lowerBound
            while start < range.upperBound || last {
                let hit = memchr(p.baseAddress! + start, 10, range.upperBound - start)
                let stop = hit.map { p.baseAddress!.distance(to: UnsafeRawPointer($0)) } ?? range.upperBound
                var end = stop
                if hit != nil, end > start, p[end - 1] == 13 {
                    if part.rows.isEmpty { part.crlf = true }
                    end -= 1
                }
                let slice = UnsafeRawBufferPointer(rebasing: p[start..<end])
                let units: Int
                if !isASCII(slice) {
                    guard let text = String(validating: slice, as: UTF8.self) else { return nil }
                    units = text.utf16.count
                } else { units = slice.count }
                part.units += units
                part.rows.append(Row(start: UInt32(start), end: UInt32(end), units: UInt32(units)))
                guard hit != nil else { break }
                part.units += 1
                start = stop + 1
            }
            return part
        }
    }

    // More partitions cost CPU and temporary row storage even when the UI
    // hides the time saved. See the index cost sweep in docs/performance.
    static func partitionCount(for bytes: Int) -> Int {
        let parallelThreshold = 64 << 20, largeFileThreshold = 256 << 20
        if bytes < parallelThreshold { return 1 }
        let limit = bytes < largeFileThreshold ? 4 : 8
        return Swift.min(limit, ProcessInfo.processInfo.activeProcessorCount)
    }

    init?(indexing data: Data, bom: Bool, crlf: inout Bool, partitions: Int? = nil) {
        self.init([])
        guard data.count < UInt32.max else { return nil }
        let count = partitions ?? Self.partitionCount(for: data.count)
        precondition(count > 0)
        let start = bom ? 3 : 0
        let index = count == 1 ? Self.scan(data, start..<data.count, last: true)
                               : Self.parallelScan(data, start: start, count: count)
        guard let index else { return nil }
        rows = LineBlocks(index.rows)
        unitCount = index.units
        crlf = index.crlf
        source = Source(data)
    }

    private static func parallelScan(_ data: Data, start: Int, count: Int) -> Part? {
        let cuts = data.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> [Int] in
            var cuts = [start]
            for i in 1..<count {
                let pos = p.count * i / count
                if pos < cuts.last! { continue }
                guard let lf = memchr(p.baseAddress! + pos, 10, p.count - pos) else { break }
                cuts.append(p.baseAddress!.distance(to: UnsafeRawPointer(lf)) + 1)
            }
            cuts.append(p.count)
            return cuts
        }
        let n = cuts.count - 1
        if n == 1 { return scan(data, start..<data.count, last: true) }
        let completed = Mutex([Part?](repeating: nil, count: n))
        DispatchQueue.concurrentPerform(iterations: n) { i in
            let part = Self.scan(data, cuts[i]..<cuts[i + 1], last: i == n - 1)
            completed.withLock { $0[i] = part }
        }
        var parts = completed.withLock { parts in
            defer { parts = [] }
            return parts
        }
        var result = Part()
        result.rows.reserveCapacity(parts.reduce(0) { $0 + ($1?.rows.count ?? 0) })
        for i in parts.indices {
            guard let part = parts[i] else { return nil }
            parts[i] = nil
            result.rows.append(contentsOf: part.rows)
            result.units += part.units
            if i == 0 { result.crlf = part.crlf }
        }
        return result
    }

    func length(_ i: Int) -> Int { indexed ? Int(rows[i].units) : native[i].count }

    /// The unwrapped viewport needs at most one unit per column, plus lookahead for a
    /// surrogate pair. Do not decode a multi-megabyte JSONL record to show its first cells.
    func display(_ i: Int, columns: Int) -> [UInt16] {
        let fullDecodeUnits = 4096
        guard let source, length(i) > Swift.max(fullDecodeUnits, columns) else { return self[i] }
        let row = rows[i]
        if row.edited { return Array(edits[row.end]!.prefix(columns)) }
        return source.bytes.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            let start = Int(row.start)
            var end = Swift.min(Int(row.end), start + columns * 3)
            while end < Int(row.end), p[end] & 0xC0 == 0x80 { end += 1 }
            let bytes = UnsafeRawBufferPointer(rebasing: p[start..<end])
            return Array(String(decoding: bytes, as: UTF8.self).utf16.prefix(columns))
        }
    }

    /// Indexed UTF-8 is immutable. A changed row has no byte range and takes the ordinary search path.
    func withBytes<T>(_ i: Int, _ body: (UnsafeRawBufferPointer) -> T) -> T? {
        guard let source, !rows[i].edited else { return nil }
        let row = rows[i]
        return source.bytes.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            body(UnsafeRawBufferPointer(rebasing: p[Int(row.start)..<Int(row.end)]))
        }
    }

    subscript(i: Int) -> [UInt16] {
        guard let source else { return native[i] }
        let row = rows[i]
        return row.edited ? edits[row.end]! : source.line(row)
    }

    mutating func replaceSubrange(_ range: ClosedRange<Int>, with lines: [[UInt16]]) {
        guard indexed else { native.replaceSubrange(range, with: lines); return }
        for i in range {
            unitCount -= length(i) + 1
            if rows[i].edited { edits[rows[i].end] = nil }
        }
        let replacement = lines.map { line -> Row in
            let id = nextID
            nextID += 1
            edits[id] = line
            unitCount += line.count + 1
            return Row(start: .max, end: id, units: UInt32(line.count))
        }
        rows.replaceSubrange(range, with: replacement)
    }

    /// Deliver unmodified UTF-8 ranges directly, transcoding only the edited rows.
    /// The pointers passed to the sink are valid only for the duration of the call.
    func utf8Parts(crlf: Bool, _ emit: (UnsafeRawBufferPointer) throws -> Void) rethrows {
        guard let source else { preconditionFailure("An indexed buffer is required") }
        let newline: [UInt8] = crlf ? [13, 10] : [10]
        try source.bytes.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            var i = 0
            while i < rows.count {
                if i > 0 { try newline.withUnsafeBytes(emit) }
                let row = rows[i]
                i += 1
                if row.edited {
                    try Self.chunks(edits[row.end]!) { part in
                        var string = String(decoding: part, as: UTF16.self)
                        try string.withUTF8 { try emit(UnsafeRawBufferPointer($0)) }
                    }
                    continue
                }
                let start = Int(row.start)
                var end = Int(row.end)
                while i < rows.count {
                    let next = rows[i]
                    guard !next.edited, Int(next.start) == end + newline.count, !crlf || p[end] == 13 else { break }
                    end = Int(next.end)
                    i += 1
                }
                if end > start { try emit(UnsafeRawBufferPointer(rebasing: p[start..<end])) }
            }
        }
    }

    /// Keep a surrogate pair together at a chunk boundary, including in minified files.
    static func chunks(_ units: [UInt16], _ consume: (ArraySlice<UInt16>) throws -> Void) rethrows {
        var i = 0
        while i < units.count {
            var end = Swift.min(i + 32768, units.count)
            if end < units.count && units[end - 1] & 0xfc00 == 0xd800 { end -= 1 }
            try consume(units[i..<end])
            i = end
        }
    }

    func encoded(crlf: Bool) -> Data? {
        guard let source else { return nil }
        var out = Data(capacity: source.bytes.count)
        utf8Parts(crlf: crlf) { out.append(contentsOf: $0) }
        return out
    }
}

private extension TextLines {
    // Suspended tabs store Latin-1 rows in one byte per unit. A negative length marks
    // a verbatim UTF-16 row, preserving even an unmatched surrogate without decoding.
    struct Packed {
        private static let minimumUnits = 32 * 1024
        private static let maximumUnits = 1 << 20
        private let bytes: [UInt8]
        private let lengths: [Int32]

        init?(_ lines: TextLines) {
            guard !lines.indexed else { return nil }
            let rows = lines.native
            var count = rows.count
            for row in rows {
                count += row.count
                if count > Self.maximumUnits { return nil }
            }
            guard count >= Self.minimumUnits else { return nil }
            var size = 0
            let lengths = rows.map { row -> Int32 in
                let wide = row.contains { $0 > 255 }
                size += wide ? row.count * 2 : row.count
                return wide ? -Int32(row.count) : Int32(row.count)
            }
            self.lengths = lengths
            bytes = [UInt8](unsafeUninitializedCapacity: size) { out, initialized in
                for (row, length) in zip(rows, lengths) {
                    if length < 0 {
                        row.withUnsafeBytes { src in
                            UnsafeMutableRawPointer(out.baseAddress! + initialized).copyMemory(from: src.baseAddress!, byteCount: src.count)
                            initialized += src.count
                        }
                    } else {
                        for i in row.indices { out[initialized + i] = UInt8(truncatingIfNeeded: row[i]) }
                        initialized += row.count
                    }
                }
            }
        }

        func unpack() -> TextLines {
            var start = 0
            return TextLines(lengths.map { length in
                let count = abs(Int(length))
                return [UInt16](unsafeUninitializedCapacity: count) { out, initialized in
                    if length < 0 {
                        UnsafeMutableRawBufferPointer(out).copyBytes(from: bytes[start..<(start + count * 2)])
                        start += count * 2
                    } else {
                        for i in 0..<count { out[i] = UInt16(bytes[start + i]) }
                        start += count
                    }
                    initialized = count
                }
            })
        }
    }
}

final class TextBuffer {
    private var storage: TextLines = [[]]
    private var packed: TextLines.Packed?

    // Save All can read a detached tab before the view is reattached.
    var lines: TextLines {
        get {
            if let packed { storage = packed.unpack(); self.packed = nil }
            return storage
        }
        set { packed = nil; storage = newValue }
    }

    func suspend() {
        storage.clearCache()
        guard packed == nil, let compact = TextLines.Packed(storage) else { return }
        packed = compact
        storage = []
    }

    /// Per line, since the last save: 0 untouched, 1 modified, 2 added. Always as long as `lines`.
    private(set) var marks: [UInt8] = [0]
    var crlf = false
    /// Read as UTF-8: whether every byte sequence was valid (an invalid one shows as �, and the file is not UTF-8),
    /// and whether the bytes began with its mark.
    private(set) var validUTF8 = true, startedWithBOM = false
    /// How many times `replace` has changed the text: what was worked out from it before is stale once this moves.
    private(set) var edits = 0

    init() {}

    /// Text already decoded from another encoding, cut into lines as the bytes are.
    init(string: String) {
        var lines = [[UInt16]]()
        var line = [UInt16]()
        var cr = false
        for u in string.utf16 {
            if u == 10 {
                if cr {
                    if lines.isEmpty { crlf = true }
                    line.removeLast()
                }
                lines.append(line)
                line = []
                cr = false
            } else {
                line.append(u)
                cr = u == 13
            }
        }
        lines.append(line)
        self.lines = TextLines(lines)
        marks = [UInt8](repeating: 0, count: lines.count)
    }

    init(data: Data, index: Bool = false) {
        if index {
            startedWithBOM = data.starts(with: [0xEF, 0xBB, 0xBF])
            if let indexed = TextLines(indexing: data, bom: startedWithBOM, crlf: &crlf) {
                lines = indexed
                marks = [UInt8](repeating: 0, count: lines.count)
                return
            }
        }
        // Line by line straight from the bytes: a whole-file String and its UTF-16 copy
        // would each be as big as the file again. ASCII lines, nearly all of them, are just widened.
        var lines = [[UInt16]]()
        lines.reserveCapacity(data.count / 40)
        data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            let n = p.count
            var start = n >= 3 && p[0] == 0xEF && p[1] == 0xBB && p[2] == 0xBF ? 3 : 0
            startedWithBOM = start == 3
            func add(_ a: Int, _ b: Int) {
                var ascii = true
                for i in a..<b where p[i] >= 0x80 { ascii = false; break }
                if ascii {
                    lines.append([UInt16](unsafeUninitializedCapacity: b - a) { out, count in
                        for i in 0..<(b - a) { out[i] = UInt16(p[a + i]) }
                        count = b - a
                    })
                } else if let valid = String(validating: UnsafeRawBufferPointer(rebasing: p[a..<b]), as: UTF8.self) {
                    lines.append(Array(valid.utf16))
                } else {
                    validUTF8 = false   // shown with �: TextBuffer.decode reads the bytes again in their own encoding
                    lines.append(Array(String(decoding: UnsafeRawBufferPointer(rebasing: p[a..<b]), as: UTF8.self).utf16))
                }
            }
            var i = start
            let base = p.baseAddress
            while i < n {
                guard let hit = memchr(base! + i, 10, n - i) else { break }
                var end = base!.distance(to: UnsafeRawPointer(hit))
                i = end + 1
                if end > start && p[end - 1] == 13 {
                    if lines.isEmpty { crlf = true }
                    end -= 1
                }
                add(start, end)
                start = i
            }
            add(start, n)
        }
        self.lines = TextLines(lines)
        marks = [UInt8](repeating: 0, count: lines.count)
    }

    /// After a reload from disk: the marks are what that brought in.
    func setMarks(_ m: [UInt8]) { if m.count == lines.count { marks = m } }

    func clearMarks() { marks = [UInt8](repeating: 0, count: lines.count) }

    func data() -> Data {
        if let bytes = lines.encoded(crlf: crlf) { return bytes }
        var u = [UInt16]()
        u.reserveCapacity(lines.reduce(0) { $0 + $1.count + 2 })
        for (i, l) in lines.enumerated() {
            if i > 0 { if crlf { u.append(13) }; u.append(10) }
            u.append(contentsOf: l)
        }
        return Data(String(decoding: u, as: UTF16.self).utf8)
    }

    var end: Pos { Pos(lines.count - 1, lines.length(lines.count - 1)) }

    func clamp(_ p: Pos) -> Pos {
        let line = min(max(p.line, 0), lines.count - 1)
        return Pos(line, min(max(p.col, 0), lines.length(line)))
    }

    func text(_ a: Pos, _ b: Pos) -> [UInt16] {
        if a.line == b.line { return Array(lines[a.line][a.col..<b.col]) }
        var u = Array(lines[a.line][a.col...])
        for i in (a.line + 1)..<b.line { u.append(10); u.append(contentsOf: lines[i]) }
        u.append(10)
        u.append(contentsOf: lines[b.line][..<b.col])
        return u
    }

    /// The only mutation: replaces a..<b with text (lines split at "\n"), returns what was removed and where the insert ends.
    func replace(_ a: Pos, _ b: Pos, with text: [UInt16]) -> (removed: [UInt16], end: Pos) {
        edits += 1
        let removed = self.text(a, b)
        let tail = lines[b.line][b.col...]
        var new = [[UInt16]]()
        var cur = Array(lines[a.line][..<a.col])
        for c in text {
            if c == 10 { new.append(cur); cur = [] } else if c != 13 { cur.append(c) }
        }
        let end = Pos(a.line + new.count, cur.count)
        cur.append(contentsOf: tail)
        new.append(cur)
        // Lines that come out identical keep their mark; of the rest, as many as were replaced count as
        // modified and any beyond that as added.
        let oldCount = b.line - a.line + 1
        var prefix = 0, suffix = 0
        while prefix < min(oldCount, new.count) && lines[a.line + prefix] == new[prefix] { prefix += 1 }
        while suffix < min(oldCount, new.count) - prefix && lines[b.line - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        var newMarks = [UInt8](repeating: 2, count: new.count)
        for i in 0..<prefix { newMarks[i] = marks[a.line + i] }
        for i in 0..<suffix { newMarks[new.count - 1 - i] = marks[b.line - i] }
        for i in prefix..<min(oldCount, new.count) - suffix {
            // Same number of lines in and out (a reformat, a replace-all): a line that did not change is not marked.
            let same = oldCount == new.count && lines[a.line + i] == new[i]
            newMarks[i] = same ? marks[a.line + i] : max(marks[a.line + i], 1)
        }
        marks.replaceSubrange(a.line...b.line, with: newMarks)
        storage.replaceSubrange(a.line...b.line, with: new)
        return (removed, end)
    }

    /// Lines whose characters do not sit at their own index (an aligned Markdown table row) supply, for each
    /// source index and for the line end, the visual column.
    var columnMap: ((Int) -> [Int32]?)?

    func visualCol(_ p: Pos) -> Int {
        if p.col <= 0 { return 0 }
        let l = lines.display(p.line, columns: p.col)
        if let m = columnMap?(p.line) { return Int(m[min(max(p.col, 0), m.count - 1)]) }
        var v = 0
        for i in 0..<min(p.col, l.count) { v = l[i] == 9 ? (v / tabWidth + 1) * tabWidth : v + (isWideUnit(l[i]) ? 2 : 1) }
        return v
    }

    func col(line: Int, visual: Int) -> Int {
        let l = lines[line]
        if let m = columnMap?(line) {
            // The last index at or left of the click, or the one after it when that is nearer.
            var i = 0
            while i + 1 < m.count && Int(m[i + 1]) <= visual { i += 1 }
            return i + 1 < m.count && Int(m[i + 1]) - visual < visual - Int(m[i]) ? i + 1 : i
        }
        var v = 0
        for i in 0..<l.count {
            let next = l[i] == 9 ? (v / tabWidth + 1) * tabWidth : v + (isWideUnit(l[i]) ? 2 : 1)
            if visual < next { return visual - v < next - visual ? i : i + 1 }
            v = next
        }
        return l.count
    }
}
