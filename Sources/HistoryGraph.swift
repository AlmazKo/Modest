import AppKit

/// An open lane ends at a parent we haven't seen yet. Git's date order keeps
/// children above parents, so the next page can continue from this state.
struct HistoryGraph {
    struct Row {
        let lane: Int, through: [Int], incoming: Bool, outgoing: [Int], merge: Bool
    }
    // Reserve a separate column for overflow markers. A commit must never
    // appear on an unrelated line when the history is wider than the popup.
    static let maxLanes = 6
    var width: Int { min(Self.maxLanes + 1, max(1, lanes.count)) }
    private var lanes = [String?]()
    private var pending = [String: Int]()
    private(set) var colors = [String: Int]()
    private(set) var rows = [Row]()

    private mutating func reserve(_ id: String) -> Int {
        if let lane = pending[id] { return lane }
        let lane = lanes.firstIndex(of: nil) ?? lanes.count
        if lane == lanes.count { lanes.append(id) } else { lanes[lane] = id }
        pending[id] = lane
        return lane
    }

    mutating func append(_ commit: Git.Commit, filtered: Bool, labelled: Bool) {
        let incoming = pending[commit.id] != nil
        let lane = reserve(commit.id)
        let through = lanes.indices.prefix(Self.maxLanes).filter { $0 != lane && lanes[$0] != nil }
        pending[commit.id] = nil
        lanes[lane] = nil
        var outgoing = [Int]()
        if !filtered {
            for parent in commit.parents {
                if outgoing.isEmpty, pending[parent] == nil {
                    lanes[lane] = parent
                    pending[parent] = lane
                }
                outgoing.append(reserve(parent))
            }
        }
        if labelled { colors[commit.id] = lane }
        rows.append(Row(lane: lane, through: through, incoming: incoming, outgoing: outgoing, merge: commit.parents.count > 1))
    }

    static let tagColor = GitColors.adaptive(0x99652E, 0xE2B17B)
    private static let palette = [
        GitColors.adaptive(0x5076A2, 0x8CB5E3), GitColors.adaptive(0x8B639B, 0xC5A0DA),
        GitColors.adaptive(0x378077, 0x7AC7B8), tagColor,
        GitColors.adaptive(0xA2566B, 0xE095A5), GitColors.adaptive(0x627E41, 0xABCA82)
    ]

    static func color(_ lane: Int) -> NSColor { palette[lane % palette.count] }
}

private final class RefBadge: NSView {
    private let icon = NSImageView(), title = NSTextField(labelWithString: "")
    private var color = NSColor.labelColor

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 10.5, weight: .medium)
        title.lineBreakMode = .byTruncatingMiddle
        title.cell?.usesSingleLineMode = true
        addSubview(icon)
        addSubview(title)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ refs: [Git.Reference], lane: Int) {
        guard let ref = refs.first else { title.stringValue = ""; return }
        color = ref.kind == .tag ? HistoryGraph.tagColor : HistoryGraph.color(lane)
        let ink = NSColor(name: nil) { [color] appearance in
            color.blended(withFraction: 0.24, of: .labelColor) ?? color
        }
        icon.contentTintColor = ink
        icon.image = ref.kind == .local ? FileIcon.branch : NSImage(systemSymbolName: ref.kind == .tag ? "tag" : "cloud", accessibilityDescription: nil)
        title.textColor = ink
        title.stringValue = String(ref.name.split(separator: "/").last ?? "") + (refs.count > 1 ? " +\(refs.count - 1)" : "")
        needsDisplay = true
        needsLayout = true
    }

    var preferredWidth: CGFloat { title.stringValue.isEmpty ? 0 : ceil(title.intrinsicContentSize.width) + 25 }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 5, y: bounds.midY - 5.5, width: 11, height: 11)
        let h = title.intrinsicContentSize.height
        title.frame = NSRect(x: 17, y: bounds.midY - h / 2, width: max(0, bounds.width - 21), height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        color.withAlphaComponent(0.13).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
    }
}

final class CommitCell: NSTableCellView {
    let code = NSTextField(labelWithString: ""), name = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: ""), side = NSTextField(labelWithString: "")
    private let badge = RefBadge()
    private var graph: HistoryGraph.Row?
    private var isHead = false
    private var laneCount = 0, compact = false

    init() {
        super.init(frame: .zero)
        for label in [code, name, detail, side] {
            label.cell?.usesSingleLineMode = true
            label.lineBreakMode = .byTruncatingTail
            label.textColor = .secondaryLabelColor
            label.font = .systemFont(ofSize: 11)
            addSubview(label)
        }
        code.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        name.textColor = .labelColor
        name.font = .systemFont(ofSize: 12.5)
        side.alignment = .right
        side.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        addSubview(badge)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ row: HistoryGraph.Row, lanes: Int, compact: Bool, head: Bool, refs: [Git.Reference]) {
        graph = lanes > 0 ? row : nil
        laneCount = lanes
        self.compact = compact
        isHead = head
        badge.configure(refs, lane: row.lane)
        needsLayout = true
        needsDisplay = true
    }

    private var spacing: CGFloat { compact ? 8 : bounds.width < 460 ? 9 : 12 }

    override func layout() {
        super.layout()
        let w = bounds.width, y = floor((bounds.height - 16) / 2)
        let x: CGFloat = graph == nil ? 16 : 31 + CGFloat(laneCount - 1) * spacing
        let end: CGFloat = side.stringValue.isEmpty ? 0 : ceil((side.stringValue as NSString).size(withAttributes: [.font: side.font!]).width) + 7
        let hash: CGFloat = code.stringValue.isEmpty ? 0 : 64
        let author: CGFloat = detail.stringValue.isEmpty ? 0 : min(96, max(0, w - end - x - hash - 130))
        code.frame = NSRect(x: x, y: y, width: hash, height: 15)
        side.frame = NSRect(x: w - end - 16, y: y, width: end, height: 16)
        detail.frame = NSRect(x: side.frame.minX - author - 8, y: y, width: author, height: 15)
        let available = max(0, detail.frame.minX - 6 - x - hash)
        let badgeWidth = available < 125 ? 0 : min(badge.preferredWidth, floor(available * 0.38), floor(w * 0.16))
        badge.isHidden = badgeWidth == 0
        badge.frame = NSRect(x: x + hash, y: bounds.midY - 8.5, width: badgeWidth, height: 17)
        let inset = badgeWidth > 0 ? badgeWidth + 6 : 0
        name.frame = NSRect(x: x + hash + inset, y: y - 1, width: max(0, available - inset), height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let graph else { return }
        let top = isFlipped ? bounds.minY : bounds.maxY, bottom = bounds.height - top
        let mid = bounds.midY
        func x(_ lane: Int) -> CGFloat { 20 + CGFloat(lane) * spacing }
        func line(_ from: Int, _ to: Int, _ y: CGFloat, _ end: CGFloat, _ color: Int) {
            guard from < HistoryGraph.maxLanes, to < HistoryGraph.maxLanes else { return }
            let path = NSBezierPath()
            path.move(to: NSPoint(x: x(from), y: y))
            path.curve(to: NSPoint(x: x(to), y: end), controlPoint1: NSPoint(x: x(from), y: (y + end) / 2),
                       controlPoint2: NSPoint(x: x(to), y: (y + end) / 2))
            HistoryGraph.color(color).setStroke()
            path.lineWidth = compact ? 1.4 : 1.65
            path.stroke()
        }
        for i in graph.through { line(i, i, top, bottom, i) }
        let lane = graph.lane
        if graph.incoming { line(lane, lane, top, mid, lane) }
        for i in graph.outgoing { line(lane, i, mid, bottom, max(lane, i)) }
        let color = lane < HistoryGraph.maxLanes ? HistoryGraph.color(lane) : .secondaryLabelColor
        let center = NSPoint(x: x(min(lane, laneCount - 1)), y: mid)
        func dot(_ radius: CGFloat, _ color: NSColor) {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)).fill()
        }
        if graph.merge || isHead {
            dot(compact ? 4 : 5, color)
            dot(compact ? 2.7 : 3.3, Popup.page(for: self))
            if isHead { dot(compact ? 1.5 : 1.9, color) }
        } else { dot(compact ? 3 : 3.6, color) }
    }
}
