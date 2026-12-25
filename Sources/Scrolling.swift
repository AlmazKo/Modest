import AppKit

/// What the editor and whatever stands in its place (a CSV file's table) share of scrolling: one bar, one way a
/// touch is read. A view keeps its own offset and says what its content and its room are; the arithmetic, the
/// look and the feel are here, so they cannot drift apart.

/// A scroll bar's thumb: where it is, how it is drawn, how a drag of it moves the content. Along either axis — the
/// numbers are of the track's direction, `edge` the far side the bar lies against.
struct ScrollBar {
    /// Where in the thumb it was grabbed, while it is being dragged.
    var grab: Int?
    /// The pointer is over the bar.
    var hover = false
    var active: Bool { hover || grab != nil }

    /// How far from the edge the pointer still takes the bar, in pixels.
    static func reach(_ scale: CGFloat) -> Int { 14 * Int(scale) }

    /// The thumb's start and length in pixels; nil when everything fits. `origin`: where the track begins.
    static func thumb(content: Int, room: Int, offset: Int, origin: Int, scale: CGFloat) -> (at: Int, length: Int)? {
        guard content > room, room > 0 else { return nil }
        let length = min(room, max(24 * Int(scale), room * room / content))
        return (origin + Int(Double(offset) / Double(content - room) * Double(room - length)), length)
    }

    /// A press on the bar. On the thumb: it is dragged from there. On the track: the thumb's middle comes to the pointer.
    mutating func take(pointer: Int, thumb: (at: Int, length: Int)) {
        grab = pointer >= thumb.at && pointer < thumb.at + thumb.length ? pointer - thumb.at : thumb.length / 2
    }

    /// The offset that keeps the point the thumb was grabbed at under the pointer.
    func offset(pointer: Int, thumb length: Int, content: Int, room: Int, origin: Int) -> Int? {
        guard let grab else { return nil }
        let track = max(1, room - length), top = min(max(pointer - grab - origin, 0), track)
        return Int(Double(top) / Double(track) * Double(content - room))
    }

    /// The thumb: wider and darker under the pointer, so it is plainly something to take hold of.
    /// `across`: a bar along the bottom, its thumb lying down.
    func fill(_ out: inout [Instance], edge: Int, thumb: (at: Int, length: Int), ink: UInt32, scale: CGFloat, across: Bool = false) {
        let s = Int(scale), w = (active ? 8 : 4) * s, color = ink & 0x00FF_FFFF | (active ? 0x7000_0000 : 0x4000_0000)
        if across {
            roundedFill(thumb.at, edge - 3 * s - w, thumb.length, w + 2 * s, color, scale: scale, into: &out)
        } else {
            roundedFill(edge - 2 * s - w, thumb.at - s, w, thumb.length + 2 * s, color, scale: scale, into: &out)
        }
    }
}

/// A trackpad gesture scrolls along one axis: the one it set out on. Fingers never move dead straight, and
/// a fast swipe down would otherwise drag the content sideways with it.
struct WheelAxis {
    private var axis = 0   // 0: not settled yet, 1: down, 2: across
    private var soFar = CGSize.zero

    /// The event's deltas, with the one across its gesture's axis taken out.
    mutating func deltas(of event: NSEvent) -> (dx: CGFloat, dy: CGFloat) {
        var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        guard event.hasPreciseScrollingDeltas else { return (dx, dy) }
        // A new touch settles the axis afresh; the glide after the fingers lift keeps the one it had.
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) { axis = 0; soFar = .zero }
        if axis == 0 {
            soFar.width += abs(dx)
            soFar.height += abs(dy)
            if max(soFar.width, soFar.height) >= 3 { axis = soFar.height >= soFar.width ? 1 : 2 }
        }
        // Until it is settled, the first points go the way most of them point.
        let down = axis == 0 ? soFar.height >= soFar.width : axis == 1
        if down { dx = 0 } else { dy = 0 }
        return (dx, dy)
    }
}

/// A filled box with its corners taken off: the renderer draws only rectangles, so each corner is a few
/// one-pixel rows, each a little shorter than the one inside it. A hair shorter than the line, so the
/// boxes of two lines do not run together.
func roundedFill(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32, scale: CGFloat) -> [Instance] {
    var out = [Instance]()
    roundedFill(x, y, w, h, color, scale: scale, into: &out)
    return out
}

private func roundedFill(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32, scale: CGFloat, into out: inout [Instance]) {
    let pad = max(1, Int(scale)), r = min(max(2, Int(2 * scale)), w / 2, (h - 2 * pad) / 2)
    let top = y + pad, height = h - 2 * pad
    func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Instance { Instance(x: Float(x), y: Float(y), w: Float(w), h: Float(h), u: -1, v: 0, color: color) }
    out.append(box(x, top + r, w, height - 2 * r))
    for i in 0..<r {
        let d = Double(r) - Double(i) - 0.5
        let inset = r - Int((Double(r * r) - d * d).squareRoot().rounded())
        out.append(box(x + inset, top + i, w - 2 * inset, 1))
        out.append(box(x + inset, top + height - 1 - i, w - 2 * inset, 1))
    }
}

/// A filled box with round corners, smooth where `roundedFill` is stepped: each pixel of an arc is its own
/// rectangle, as see-through as the arc leaves it uncovered. For a corner large enough for steps to show.
func smoothFill(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ radius: Int, _ color: UInt32) -> [Instance] {
    func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32) -> Instance { Instance(x: Float(x), y: Float(y), w: Float(w), h: Float(h), u: -1, v: 0, color: color) }
    let r = max(0, min(radius, w / 2, h / 2)), alpha = Double(color >> 24)
    var out = [box(x, y + r, w, h - 2 * r, color)]
    for i in 0..<r {
        var solid = r   // where the row stops being the arc
        for j in 0..<r {
            var inside = 0
            for sy in 0..<4 { for sx in 0..<4 {
                let dx = Double(r) - Double(j) - (Double(sx) + 0.5) / 4, dy = Double(r) - Double(i) - (Double(sy) + 0.5) / 4
                if dx * dx + dy * dy <= Double(r * r) { inside += 1 }
            } }
            if inside == 16 { solid = j; break }
            guard inside > 0 else { continue }
            let c = color & 0x00FF_FFFF | UInt32((alpha * Double(inside) / 16).rounded()) << 24
            for row in [y + i, y + h - 1 - i] { out.append(box(x + j, row, 1, 1, c)); out.append(box(x + w - 1 - j, row, 1, 1, c)) }
        }
        for row in [y + i, y + h - 1 - i] { out.append(box(x + solid, row, w - 2 * solid, 1, color)) }
    }
    return out
}

/// Pixel-space gestures for pictures and 3D models. A mouse wheel zooms a model.
@MainActor class ZoomCanvas: MetalCanvas {
    var wheelZooms: Bool { false }
    func magnify(by factor: Double, around point: CGPoint) {}
    func pan(by dx: Double, _ dy: Double) {}

    func point(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x * scale, y: p.y * scale)
    }

    /// Two fingers pan; with ⌘ held they zoom about the pointer, as a pinch does.
    override func scrollWheel(with event: NSEvent) {
        let step = event.hasPreciseScrollingDeltas ? scale : CGFloat(16 * scale)
        if event.modifierFlags.contains(.command) || (wheelZooms && !event.hasPreciseScrollingDeltas) {
            magnify(by: exp(Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)), around: point(event))
        } else {
            pan(by: -Double(event.scrollingDeltaX * step), -Double(event.scrollingDeltaY * step))
        }
    }

    override func magnify(with event: NSEvent) { magnify(by: 1 + Double(event.magnification), around: point(event)) }
}

/// A single, vertically scrolling page. Selection and links belong to the content.
@MainActor class VerticalCanvas: MetalCanvas {
    var contentH = 0, scrollY = 0
    var ch: Int { atlas.cellH }
    func clampScroll() { scrollY = min(max(scrollY, 0), max(0, contentH - viewH)) }

    var thumb: (at: Int, length: Int)? { ScrollBar.thumb(content: contentH, room: viewH, offset: scrollY, origin: 0, scale: scale) }
    var bar = ScrollBar()

    func drawScrollBar() {
        if let thumb {
            let start = inst.count
            bar.fill(&inst, edge: viewW, thumb: thumb, ink: theme.fg, scale: scale)
            batches.append(GPU.Batch(count: inst.count - start, atlas: atlas.texture, pictures: atlas.pictures))
        }
    }

    private func scroll(by dy: Int) {
        scrollY += dy
        clampScroll()
        drawWithScreen()
    }

    private var wheel = WheelAxis()
    override func scrollWheel(with event: NSEvent) {
        let dy = wheel.deltas(of: event).dy
        scroll(by: -Int((dy * (event.hasPreciseScrollingDeltas ? scale : CGFloat(ch))).rounded()))
    }

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func moveUp(_ sender: Any?) { scroll(by: -ch) }
    override func moveDown(_ sender: Any?) { scroll(by: ch) }
    override func pageUp(_ sender: Any?) { scroll(by: -(viewH - 2 * ch)) }
    override func pageDown(_ sender: Any?) { scroll(by: viewH - 2 * ch) }
    override func scrollPageUp(_ sender: Any?) { pageUp(sender) }
    override func scrollPageDown(_ sender: Any?) { pageDown(sender) }
    override func moveToBeginningOfDocument(_ sender: Any?) { scroll(by: -contentH) }
    override func moveToEndOfDocument(_ sender: Any?) { scroll(by: contentH) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { scroll(by: -contentH) }
    override func scrollToEndOfDocument(_ sender: Any?) { scroll(by: contentH) }

    func point(_ event: NSEvent) -> (x: Int, y: Int) {
        let p = convert(event.locationInWindow, from: nil)
        return (Int(p.x * scale), Int(p.y * scale))
    }

    func overBar(_ p: (x: Int, y: Int)) -> Bool { thumb != nil && p.x >= viewW - ScrollBar.reach(scale) }

    func dragBar(_ p: (x: Int, y: Int)) {
        guard let thumb, let to = bar.offset(pointer: p.y, thumb: thumb.length, content: contentH, room: viewH, origin: 0) else { return }
        scrollY = to
        clampScroll()
        redraw()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = point(event)
        if overBar(p), let thumb { bar.take(pointer: p.y, thumb: thumb); dragBar(p) }
    }

    override func mouseDragged(with event: NSEvent) { if bar.grab != nil { dragBar(point(event)) } }
    override func mouseUp(with event: NSEvent) { if bar.grab != nil { bar.grab = nil; redraw() } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = point(event), over = overBar(p)
        if over != bar.hover { bar.hover = over; redraw() }
    }

    override func mouseExited(with event: NSEvent) {
        if bar.hover { bar.hover = false; redraw() }
    }
}
