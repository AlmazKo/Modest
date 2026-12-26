import AppKit

/// An open lane ends at a parent we haven't seen yet. Git's date order keeps
/// children above parents, so the next page can continue from this state.
struct HistoryGraph {
    struct Row {
        let lane: Int, through: [Int], incoming: Bool, outgoing: [Int], merge: Bool

        // A lane at either endpoint is a junction, not a crossing.
        func crossesThroughLane(to parent: Int) -> Bool {
            guard lane < HistoryGraph.maxLanes, parent < HistoryGraph.maxLanes, abs(parent - lane) > 1 else { return false }
            return through.contains { min(lane, parent) < $0 && $0 < max(lane, parent) }
        }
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

    static let refText = GitColors.adaptive(0x666D78, 0xADB3BD)
    static let mergeText = GitColors.adaptive(0x747A85, 0x9CA3AE)
    static let tagColor = GitColors.adaptive(0x99652E, 0xE2B17B)
    private static let palette = [
        GitColors.adaptive(0x5076A2, 0x8CB5E3), GitColors.adaptive(0x8B639B, 0xC5A0DA),
        GitColors.adaptive(0x378077, 0x7AC7B8), tagColor,
        GitColors.adaptive(0xA2566B, 0xE095A5), GitColors.adaptive(0x627E41, 0xABCA82)
    ]

    static func color(_ lane: Int) -> NSColor { palette[lane % palette.count] }
}

/// Keep the tag stack visible even when the branch on the same commit takes up all the text space.
final class CommitRefs: NSView {
    private let branch = NSImageView(), tags = NSImageView()
    private let title = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        for icon in [branch, tags] {
            icon.imageScaling = .scaleProportionallyUpOrDown
            addSubview(icon)
        }
        tags.contentTintColor = HistoryGraph.tagColor
        title.font = .systemFont(ofSize: 11)
        title.textColor = HistoryGraph.refText
        title.lineBreakMode = .byTruncatingMiddle
        title.cell?.usesSingleLineMode = true
        addSubview(title)
    }
    required init?(coder: NSCoder) { fatalError() }

    // Only the two exposed edges of each tag behind the first one are visible.
    private static let stacks = (0...2).map { depth in
        let offset = CGFloat(depth) * 4
        let image = NSImage(size: NSSize(width: 12 + offset, height: 12), flipped: true) { _ in
            for i in 0...depth {
                let x = CGFloat(i) * 4
                let path = NSBezierPath()
                path.lineWidth = 1.1
                path.lineJoinStyle = .round
                path.lineCapStyle = .round
                path.move(to: NSPoint(x: x + 5.2, y: 11))
                path.line(to: NSPoint(x: x + 1, y: 6.8))
                path.line(to: NSPoint(x: x + 6.8, y: 1))
                if i == depth {
                    path.line(to: NSPoint(x: x + 11, y: 1))
                    path.line(to: NSPoint(x: x + 11, y: 5.2))
                    path.close()
                } else {
                    path.line(to: NSPoint(x: x + 8.5, y: 1))
                }
                NSColor.black.withAlphaComponent(1 - CGFloat(depth - i) * 0.18).setStroke()
                path.stroke()
            }
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: offset + 7.7, y: 2.7, width: 1.6, height: 1.6)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    func configure(_ refs: [Git.Reference], lane: Int, showTagNames: Bool) {
        let branches = refs.filter { $0.kind != .tag }
        let tagRefs = refs.filter { $0.kind == .tag }
        branch.image = branches.first.flatMap {
            $0.kind == .remote ? NSImage(systemSymbolName: "cloud", accessibilityDescription: nil) : FileIcon.branch
        }
        branch.contentTintColor = HistoryGraph.color(lane)
        tags.image = tagRefs.isEmpty ? nil : Self.stacks[min(tagRefs.count, 3) - 1]
        func caption(_ group: [Git.Reference]) -> String? {
            guard let ref = group.first else { return nil }
            let name = ref.kind == .local ? String(ref.name.split(separator: "/").last ?? "") : ref.name
            return name + (group.count > 1 ? " +\(group.count - 1)" : "")
        }
        title.lineBreakMode = showTagNames && !tagRefs.isEmpty && !branches.isEmpty ? .byTruncatingTail : .byTruncatingMiddle
        title.stringValue = [caption(branches), showTagNames ? caption(tagRefs) : nil].compactMap { $0 }.joined(separator: " · ")
        toolTip = refs.isEmpty ? nil : refs.map(\.name).joined(separator: "\n")
        setAccessibilityLabel(toolTip)
        needsLayout = true
    }

    var iconWidth: CGFloat {
        (branch.image == nil ? 0 : 12) + (tags.image?.size.width ?? 0) + (branch.image != nil && tags.image != nil ? 3 : 0)
    }

    var preferredWidth: CGFloat { iconWidth + (title.stringValue.isEmpty ? 0 : ceil(title.intrinsicContentSize.width) + 6) }

    override func layout() {
        super.layout()
        let y = bounds.midY - 6, width = iconWidth
        branch.frame = NSRect(x: 0, y: y, width: 12, height: 12)
        let tagWidth = tags.image?.size.width ?? 0
        tags.frame = NSRect(x: width - tagWidth, y: y, width: tagWidth, height: 12)
        let h = title.intrinsicContentSize.height
        title.frame = NSRect(x: width + 1, y: bounds.midY - h / 2, width: max(0, bounds.width - width - 1), height: h)
    }
}

final class CommitCell: NSTableCellView {
    let code = NSTextField(labelWithString: ""), name = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: ""), side = NSTextField(labelWithString: "")
    let labels = CommitRefs()
    private var graph: HistoryGraph.Row?
    private var isHead = false, isMerge = false
    private var laneCount = 0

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
        addSubview(labels)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ row: HistoryGraph.Row, lanes: Int, head: Bool, refs: [Git.Reference], showTagNames: Bool, selected: Bool) {
        graph = lanes > 0 ? row : nil
        laneCount = lanes
        isHead = head
        isMerge = row.merge
        updateInk(selected: selected)
        labels.configure(refs, lane: row.lane, showTagNames: showTagNames)
        needsLayout = true
        needsDisplay = true
    }

    func updateInk(selected: Bool) {
        let subdued = isMerge && !selected
        name.textColor = subdued ? HistoryGraph.mergeText : .labelColor
        for label in [code, detail, side] { label.textColor = subdued ? HistoryGraph.mergeText : .secondaryLabelColor }
    }

    private var spacing: CGFloat { bounds.width < 460 ? 10 : 12 }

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
        // Long ref names may use spare room, but should not push a short subject into truncation.
        var labelWidth: CGFloat = 0
        let icons = labels.iconWidth
        if icons > 0 {
            let spare = available - ceil(name.intrinsicContentSize.width) - 12
            let limit = min(floor(available * 0.5), max(spare, min(floor(available * 0.38), floor(w * 0.16))))
            if limit >= icons { labelWidth = limit < icons + 30 ? icons : min(labels.preferredWidth, limit) }
        }
        labels.isHidden = labelWidth == 0
        labels.frame = NSRect(x: x + hash + available - labelWidth, y: bounds.midY - 8.5, width: labelWidth, height: 17)
        let gap: CGFloat = labelWidth > 0 ? 6 : 0
        name.frame = NSRect(x: x + hash, y: y - 1, width: max(0, available - labelWidth - gap), height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let graph else { return }
        let top = isFlipped ? bounds.minY : bounds.maxY, bottom = bounds.height - top
        let mid = bounds.midY
        func x(_ lane: Int) -> CGFloat { 20 + CGFloat(lane) * spacing }
        let lane = graph.lane
        let stroke: CGFloat = 1.65
        func line(_ from: Int, _ to: Int, _ y: CGFloat, _ end: CGFloat, width: CGFloat = stroke) {
            guard from < HistoryGraph.maxLanes, to < HistoryGraph.maxLanes else { return }
            let path = NSBezierPath()
            path.move(to: NSPoint(x: x(from), y: y))
            path.curve(to: NSPoint(x: x(to), y: end), controlPoint1: NSPoint(x: x(from), y: (y + end) / 2),
                       controlPoint2: NSPoint(x: x(to), y: (y + end) / 2))
            HistoryGraph.color(max(from, to)).setStroke()
            path.lineWidth = width
            path.stroke()
        }

        // Cut the wider arc out of the vertical strokes alone, leaving the row's actual background visible.
        let crossings = graph.outgoing.filter { graph.crossesThroughLane(to: $0) }
        let context = NSGraphicsContext.current?.cgContext
        if !crossings.isEmpty { context?.beginTransparencyLayer(in: bounds, auxiliaryInfo: nil) }
        for i in graph.through { line(i, i, top, bottom) }
        if !crossings.isEmpty, let context {
            for parent in crossings {
                let left = x(min(lane, parent)) + spacing / 2
                let right = x(max(lane, parent)) - spacing / 2
                context.saveGState()
                context.clip(to: NSRect(x: left, y: 0, width: right - left, height: bounds.height))
                context.setBlendMode(.clear)
                line(lane, parent, mid, bottom, width: stroke + 3.5)
                context.restoreGState()
            }
            context.endTransparencyLayer()
        }
        if graph.incoming { line(lane, lane, top, mid) }
        for i in graph.outgoing { line(lane, i, mid, bottom) }
        let color = lane < HistoryGraph.maxLanes ? HistoryGraph.color(lane) : .secondaryLabelColor
        let center = NSPoint(x: x(min(lane, laneCount - 1)), y: mid)
        func dot(_ radius: CGFloat, _ color: NSColor) {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)).fill()
        }
        if graph.merge || isHead {
            dot(5, color)
            dot(3.3, Popup.page(for: self))
            if isHead { dot(1.9, color) }
        } else { dot(3.9, color) }
    }
}
