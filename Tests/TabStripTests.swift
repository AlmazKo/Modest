import XCTest
@testable import Modest

@MainActor
final class TabStripTests: XCTestCase {
    func testHoverStaysInsideBothRoundedEndsOfAScrolledStrip() throws {
        let strip = TabStrip(frame: NSRect(x: 0, y: 0, width: 320, height: 30))
        strip.tabs = (0...1).map { TabStrip.Tab(title: "LongFileNameForHorizontalScrolling\($0).swift") }
        strip.layoutSubtreeIfNeeded()
        for selected in 0...1 {
            strip.selected = selected
            strip.debugHover(1 - selected)
            let image = try XCTUnwrap(strip.bitmapImageRepForCachingDisplay(in: strip.bounds))
            strip.cacheDisplay(in: strip.bounds, to: image)
            let scale = image.pixelsHigh / 30
            let x = selected == 0 ? image.pixelsWide - 1 - scale : scale
            func alpha(_ y: Int) throws -> CGFloat {
                try XCTUnwrap(image.colorAt(x: x, y: y * scale)).alphaComponent
            }
            XCTAssertGreaterThan(try alpha(15), 0)
            XCTAssertEqual(try alpha(4), 0)
            XCTAssertEqual(try alpha(26), 0)
        }
    }
}
