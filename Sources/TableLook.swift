import AppKit

/// How a table is set, wherever one is shown: a CSV file's (`GridCanvas`) and one in a Markdown page
/// (`PageCanvas`). Shared measurements, backgrounds and rules.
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
}
