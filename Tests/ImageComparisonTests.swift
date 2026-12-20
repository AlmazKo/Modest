import AppKit
import XCTest
@testable import Modest

final class ImageComparisonTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/sample.svg")

    private func image(_ color: String, width: Int = 200, height: Int = 100) throws -> PictureSource {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(width)" height="\(height)">
          <rect fill="\(color)" width="\(width)" height="\(height)"/>
        </svg>
        """
        return try XCTUnwrap(PictureSource.read(url, data: Data(svg.utf8), density: 1))
    }

    func testSizeChangePreservesTopLeftAndCountsMissingPixelsAsTransparent() throws {
        let pair = try ImageComparison(url: url, before: image("red", width: 4, height: 2), after: image("red", width: 2, height: 4))
        let delta = try XCTUnwrap(ImageComparison.Delta(pair))
        XCTAssertEqual(delta.values, [0, 0, 255, 255, 0, 0, 255, 255, 255, 255, 0, 0, 255, 255, 0, 0])
        XCTAssertEqual(delta.percentage(0), "50.00% changed")
        XCTAssertEqual(delta.percentage(100), "0.00% changed")
    }

    func testAlphaAloneCountsAndSurvivesFit() throws {
        let pair = try ImageComparison(url: url, before: image("none"), after: image("black", width: 1, height: 1))
        let delta = try XCTUnwrap(ImageComparison.Delta(pair))
        XCTAssertEqual(delta.counts[255], 1)
        XCTAssertNil(ImageComparison.Delta(pair, cancelled: { true }))
        let mask = try XCTUnwrap(delta.texture(x: 0, y: 0, w: 2, h: 1, zoom: 0.01))
        var bytes = [UInt8](repeating: 0, count: 2)
        mask.getBytes(&bytes, bytesPerRow: 2, from: MTLRegionMake2D(0, 0, 2, 1), mipmapLevel: 0)
        XCTAssertEqual(bytes, [255, 0])
    }

    @MainActor func testResizedPicturesFitEdgeToEdgeAndActualSizeRestoresNativePixels() throws {
        let pair = try ImageComparison(url: url, before: image("red", width: 800, height: 400), after: image("blue"))
        let canvas = PictureCanvas(comparing: pair)
        canvas.setFrameSize(NSSize(width: 200, height: 100))
        let w = canvas.viewW, h = canvas.viewH
        XCTAssertEqual(canvas.zoom, Double(w) / 800)
        func blueAtRightEdge() throws -> Bool {
            let frame = try XCTUnwrap(canvas.snapshot())
            let data = try XCTUnwrap(frame.dataProvider?.data)
            let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
            let i = (h / 2) * frame.bytesPerRow + (w - 1) * 4
            return bytes[i] == 255 && bytes[i + 2] == 0
        }
        XCTAssertTrue(try blueAtRightEdge())
        canvas.mode = .split
        XCTAssertTrue(try blueAtRightEdge())
        canvas.mode = .overlay
        canvas.opacity = 100
        XCTAssertTrue(try blueAtRightEdge())
        canvas.toggleFit()
        XCTAssertFalse(try blueAtRightEdge())
        canvas.toggleFit()
        XCTAssertTrue(try blueAtRightEdge())
        canvas.mode = .diff
        XCTAssertFalse(try blueAtRightEdge())
        canvas.mode = .wipe
        XCTAssertTrue(try blueAtRightEdge())
    }

    @MainActor func testWipeDragAndSplitNavigationUseTheSamePictureCoordinates() throws {
        let pair = try ImageComparison(url: url, before: image("red"), after: image("blue"))
        let canvas = PictureCanvas(comparing: pair)
        canvas.setFrameSize(NSSize(width: 600, height: 300))
        func event(_ type: NSEvent.EventType, _ dx: CGFloat) throws -> NSEvent {
            let at = NSPoint(x: canvas.bounds.midX + dx / canvas.scale, y: canvas.bounds.midY)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: canvas.convert(at, to: nil), modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try event(.leftMouseDown, 0))
        canvas.mouseDragged(with: try event(.leftMouseDragged, 50))
        canvas.mouseUp(with: try event(.leftMouseUp, 50))
        XCTAssertEqual(canvas.splitPosition, 0.75, accuracy: 0.001)
        canvas.mode = .split
        let pane = canvas.viewW / 2
        canvas.magnify(by: 8, around: CGPoint(x: 1.5 * Double(pane), y: Double(canvas.viewH) / 2))
        canvas.pan(by: 20, 10)
        canvas.build()
        let pictures = canvas.inst.filter { $0.pad == 1 }
        XCTAssertEqual(pictures.count, 2)
        XCTAssertEqual(pictures.first?.u, pictures.last?.u)
        XCTAssertEqual(pictures.first?.v, pictures.last?.v)
        XCTAssertTrue(canvas.summary.contains("at -\(800 - pane / 2 + 20),-\(400 - canvas.viewH / 2 + 10)"))
    }

    @MainActor func testComparisonModesRenderBothVersionsAndRespectPreviewAndThreshold() throws {
        let pair = try ImageComparison(url: url, before: image("red"), after: image("blue"))
        let canvas = PictureCanvas(comparing: pair)
        canvas.delta = try XCTUnwrap(ImageComparison.Delta(pair))
        canvas.setFrameSize(NSSize(width: 600, height: 300))
        let center = canvas.viewW / 2
        // Read BGRA directly. AppKit's calibrated colors depend on the display profile.
        func sample(_ x: Int) throws -> (red: Int, green: Int, blue: Int) {
            let frame = try XCTUnwrap(canvas.snapshot())
            let data = try XCTUnwrap(frame.dataProvider?.data)
            let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
            let i = frame.height / 2 * frame.bytesPerRow + x * 4
            return (Int(bytes[i+2]), Int(bytes[i+1]), Int(bytes[i]))
        }
        XCTAssertEqual(try sample(center - 60).red, 255)
        XCTAssertEqual(try sample(center + 60).blue, 255)
        XCTAssertEqual(try sample(center + 60).red, 0)
        canvas.mode = .split
        XCTAssertEqual(try sample(center / 2).red, 255)
        XCTAssertEqual(try sample(center * 3 / 2).blue, 255)
        canvas.mode = .overlay
        let mix = try sample(center)
        XCTAssertEqual(mix.red, 128, accuracy: 1)
        XCTAssertEqual(mix.blue, 128, accuracy: 1)
        canvas.peek = false
        XCTAssertEqual(try sample(center).red, 255)
        canvas.peek = true
        XCTAssertEqual(try sample(center).blue, 255)
        canvas.peek = nil
        canvas.mode = .diff
        let change = try sample(center)
        XCTAssertEqual(change.red, 244)
        XCTAssertEqual(change.green, 38)
        canvas.threshold = 100
        let gray = try sample(center)
        XCTAssertEqual(gray.red, gray.green, accuracy: 20)
    }
}
