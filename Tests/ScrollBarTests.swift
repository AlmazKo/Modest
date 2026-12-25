import XCTest
@testable import Modest

/// The scroll bar the editor, the table and the page share: where its thumb is and what a drag of it scrolls to.
final class ScrollBarTests: XCTestCase {
    func testThereIsNoThumbWhenEverythingFits() {
        XCTAssertNil(ScrollBar.thumb(content: 400, room: 400, offset: 0, origin: 0, scale: 2))
        XCTAssertNil(ScrollBar.thumb(content: 100, room: 400, offset: 0, origin: 0, scale: 2))
        XCTAssertNil(ScrollBar.thumb(content: 400, room: 0, offset: 0, origin: 0, scale: 2))
    }

    func testTheThumbIsAsLongAsTheShareOfTheContentOnScreen() {
        let thumb = ScrollBar.thumb(content: 4000, room: 1000, offset: 0, origin: 0, scale: 2)
        XCTAssertEqual(thumb?.length, 250)
        XCTAssertEqual(thumb?.at, 0)
    }

    func testAVeryLongContentStillLeavesAThumbToTakeHoldOf() {
        XCTAssertEqual(ScrollBar.thumb(content: 10_000_000, room: 1000, offset: 0, origin: 0, scale: 2)?.length, 48)
        XCTAssertEqual(ScrollBar.thumb(content: 10_000_000, room: 1000, offset: 0, origin: 0, scale: 1)?.length, 24)
        // (in a room smaller than that it is the room)
        XCTAssertEqual(ScrollBar.thumb(content: 10_000, room: 30, offset: 0, origin: 0, scale: 2)?.length, 30)
    }

    func testTheThumbRunsFromOneEndOfTheTrackToTheOther() {
        func at(_ offset: Int) -> Int? { ScrollBar.thumb(content: 4000, room: 1000, offset: offset, origin: 40, scale: 2)?.at }
        XCTAssertEqual(at(0), 40)
        XCTAssertEqual(at(1500), 40 + 375)
        XCTAssertEqual(at(3000), 40 + 750)   // the content's end: the thumb's end at the track's
    }

    func testAPressOnTheThumbHoldsItThereAndOneOnTheTrackTakesItByItsMiddle() {
        var bar = ScrollBar()
        XCTAssertFalse(bar.active)
        bar.take(pointer: 130, thumb: (at: 100, length: 250))
        XCTAssertEqual(bar.grab, 30)
        XCTAssertTrue(bar.active)
        bar.take(pointer: 700, thumb: (at: 100, length: 250))
        XCTAssertEqual(bar.grab, 125)
        bar.take(pointer: 350, thumb: (at: 100, length: 250))   // one pixel past its end is the track
        XCTAssertEqual(bar.grab, 125)
    }

    func testADragScrollsSoThePointGrabbedStaysUnderThePointer() {
        var bar = ScrollBar()
        XCTAssertNil(bar.offset(pointer: 10, thumb: 250, content: 4000, room: 1000, origin: 0))   // not held
        bar.take(pointer: 30, thumb: (at: 0, length: 250))
        XCTAssertEqual(bar.offset(pointer: 30, thumb: 250, content: 4000, room: 1000, origin: 0), 0)
        XCTAssertEqual(bar.offset(pointer: 405, thumb: 250, content: 4000, room: 1000, origin: 0), 1500)
        XCTAssertEqual(bar.offset(pointer: 780, thumb: 250, content: 4000, room: 1000, origin: 0), 3000)
    }

    func testADragPastEitherEndStopsAtTheEnd() {
        var bar = ScrollBar()
        bar.take(pointer: 30, thumb: (at: 0, length: 250))
        XCTAssertEqual(bar.offset(pointer: -500, thumb: 250, content: 4000, room: 1000, origin: 0), 0)
        XCTAssertEqual(bar.offset(pointer: 5000, thumb: 250, content: 4000, room: 1000, origin: 0), 3000)
    }

    func testWhereADragPutsTheThumbIsWhereTheOffsetSaysItIs() {
        var bar = ScrollBar()
        let content = 7300, room = 900
        let start = ScrollBar.thumb(content: content, room: room, offset: 0, origin: 20, scale: 2)!
        bar.take(pointer: start.at + 10, thumb: start)
        for pointer in stride(from: 30, through: 900, by: 87) {
            let offset = bar.offset(pointer: pointer, thumb: start.length, content: content, room: room, origin: 20)!
            let thumb = ScrollBar.thumb(content: content, room: room, offset: offset, origin: 20, scale: 2)!
            XCTAssertLessThanOrEqual(abs(thumb.at + 10 - min(max(pointer, 30), 20 + room - start.length + 10)), 1, "pointer \(pointer)")
        }
    }

    func testTheBarIsWiderAndDarkerUnderThePointer() {
        var bar = ScrollBar()
        var idle = [Instance](), hot = [Instance]()
        bar.fill(&idle, edge: 1000, thumb: (at: 100, length: 200), ink: 0xFF00_0000, scale: 2)
        bar.hover = true
        bar.fill(&hot, edge: 1000, thumb: (at: 100, length: 200), ink: 0xFF00_0000, scale: 2)
        XCTAssertGreaterThan(hot.map(\.w).max()!, idle.map(\.w).max()!)
        XCTAssertGreaterThan(hot[0].color >> 24, idle[0].color >> 24)
        XCTAssertLessThanOrEqual(hot.map { $0.x + $0.w }.max()!, 1000)   // within the view's edge
    }
}
