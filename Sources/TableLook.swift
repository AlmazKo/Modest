import AppKit

/// How a table is set, wherever one is shown: a CSV file's (`SheetCanvas`) and one in a Markdown page
/// (`PageCanvas`). Its measures, its grounds and lines, and how a cell's text is cut to its column are here, so the
/// two cannot come to look unlike.
struct TableLook {
    let scale: CGFloat
    let cellH: Int
    let theme: Theme

    /// The air left and right of a cell's text.
    var pad: Int { Int(7 * scale) }
    var rowH: Int { cellH + Int(6 * scale) }
    /// The row of the columns' names: a little taller.
    var headH: Int { rowH + Int(2 * scale) }
    var hair: Int { max(1, Int(scale / 2)) }

    /// The page with a little of the ink in it: the ground of the names and the numbers.
    var band: UInt32 {
        func mix(_ shift: UInt32) -> UInt32 {
            let b = Double(theme.bg >> shift & 0xFF), f = Double(theme.fg >> shift & 0xFF)
            return UInt32((b + (f - b) * 0.05).rounded()) << shift
        }
        return mix(0) | mix(8) | mix(16) | 0xFF00_0000
    }
    /// The hairlines between the cells, and the firmer one under the names.
    var rule: UInt32 { theme.fg & 0x00FF_FFFF | 0x22 << 24 }
    var headRule: UInt32 { theme.fg & 0x00FF_FFFF | 0x38 << 24 }

    /// How many of a cell's characters stay when it is too long for its column — the rest gives way to an ellipsis,
    /// which takes a cell itself. `widths`: the cells each character takes; nil — all of it fits.
    static func kept(_ widths: some Collection<Int>, room: Int) -> (count: Int, cells: Int)? {
        guard widths.reduce(0, +) > room else { return nil }
        var kept = 0, n = 0
        for w in widths {
            guard kept + w <= room - 1 else { break }
            kept += w
            n += 1
        }
        return (n, kept)
    }
}
