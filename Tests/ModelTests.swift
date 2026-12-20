import XCTest
@testable import Modest

final class ModelTests: XCTestCase {
    func testFormatsAndBinaryHeaders() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        for ext in ["usdz", "usdc", "scn"] {
            let url = folder.appendingPathComponent("mesh." + ext)
            XCTAssertTrue(ModelFile.handles(url))
            XCTAssertTrue(ModelFile.binary(url))
        }
        for (file, header, binary) in [
            ("mesh.usd", "#usda 1.0", false), ("mesh.USD", "PXR-USDC", true),
            ("mesh.ply", "ply\nformat binary_little_endian 1.0\n", true), ("mesh.stl", "solid test", false),
            ("mesh.stl", "solid test\u{0}", true), ("mesh.abc", "Ogawa\u{0}", true), ("music.abc", "X:1\nK:C", false)
        ] {
            let url = folder.appendingPathComponent(file)
            try Data(header.utf8).write(to: url)
            XCTAssertTrue(ModelFile.handles(url))
            XCTAssertEqual(ModelFile.binary(url), binary, file)
        }
        XCTAssertFalse(ModelFile.handles(folder.appendingPathComponent("other.txt")))
    }

    func testOrbitClampsAtPolesAndFitKeepsOrientation() {
        var camera = ModelCamera()
        camera.orbit(30, 20)
        XCTAssertLessThan(abs(camera.yaw), 2 * .pi)
        XCTAssertEqual(camera.pitch, .pi / 2)
        camera.orbit(0, -40)
        camera.pan = CGPoint(x: -1, y: 1)
        camera.zoom = 3
        camera.fit()
        XCTAssertEqual(camera.pitch, -.pi / 2)
        XCTAssertEqual(camera.zoom, 1)
        XCTAssertEqual(camera.pan, .zero)
    }

    func testZoomKeepsThePointUnderThePointerAndStopsAtBothLimits() {
        var camera = ModelCamera()
        let p = CGPoint(x: 0.1, y: -0.3)
        camera.magnify(2, around: p)
        XCTAssertEqual(camera.pan, CGPoint(x: -0.1, y: 0.3))
        camera.magnify(0.5, around: p)
        XCTAssertEqual(camera.pan, .zero)
        camera.magnify(1000)
        XCTAssertEqual(camera.zoom, 64)
        camera.magnify(0)
        XCTAssertEqual(camera.zoom, 0.1)
    }

    @MainActor func testMouseOrbitsPansZoomsAndResetsWithoutChangingDisplayMode() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".usda")
        try Data("#usda 1.0\ndef Cube \"Box\" {}\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let model = ModelCanvas(url: file, draft: nil)
        model.setFrameSize(NSSize(width: 640, height: 480))
        let initial = model.camera
        let drag = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged,
                                         mouseCursorPosition: .zero, mouseButton: .left))
        drag.setIntegerValueField(.mouseEventDeltaX, value: 30)
        drag.setIntegerValueField(.mouseEventDeltaY, value: 10)
        model.mouseDragged(with: try XCTUnwrap(NSEvent(cgEvent: drag)))
        XCTAssertLessThan(model.camera.yaw, initial.yaw)
        XCTAssertGreaterThan(model.camera.pitch, initial.pitch)
        XCTAssertEqual(model.camera.pan, .zero)
        let rotated = model.camera
        drag.flags = .maskShift
        model.mouseDragged(with: try XCTUnwrap(NSEvent(cgEvent: drag)))
        XCTAssertEqual(model.camera.yaw, rotated.yaw)
        XCTAssertEqual(model.camera.pitch, rotated.pitch)
        XCTAssertNotEqual(model.camera.pan, .zero)
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                          wheel1: 1, wheel2: 0, wheel3: 0))
        model.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        XCTAssertGreaterThan(model.camera.zoom, initial.zoom)
        model.perform(.wire)
        model.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 2, pressure: 1)))
        XCTAssertEqual(model.camera.zoom, initial.zoom)
        XCTAssertEqual(model.camera.pan, .zero)
        XCTAssertEqual(model.camera.yaw, initial.yaw)
        XCTAssertEqual(model.camera.pitch, initial.pitch)
        XCTAssertEqual(model.style, .wireframe)
    }

    @MainActor func testDisplayMenuKeepsTheBackgroundIndependentOfTheSelectedStyle() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".usda")
        try Data("#usda 1.0\ndef Cube \"Box\" {}\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let model = ModelCanvas(url: file, draft: nil)
        let menu = model.displayMenu()
        XCTAssertEqual(menu.items.map(\.title), ["Display", "Dark background"])
        let modes = try XCTUnwrap(menu.items.first?.submenu)
        XCTAssertEqual(modes.items.map(\.title), ["Materials", "Solid", "Wireframe"])
        XCTAssertEqual(modes.items.map(\.state), [.on, .off, .off])
        XCTAssertEqual(menu.items.last?.state, .off)
        model.perform(.closer)
        modes.performActionForItem(at: 1)
        menu.performActionForItem(at: 1)
        XCTAssertEqual(model.style, .solid)
        XCTAssertTrue(model.darkBackground)
        XCTAssertEqual(model.camera.zoom, 1.25)
        let updated = model.displayMenu()
        XCTAssertEqual(updated.items.first?.submenu?.items.map(\.state), [.off, .on, .off])
        XCTAssertEqual(updated.items.last?.state, .on)
        updated.items.first?.submenu?.performActionForItem(at: 2)
        model.perform(.reset)
        XCTAssertEqual(model.camera.zoom, 1)
        XCTAssertEqual(model.style, .wireframe)
        XCTAssertTrue(model.darkBackground)
        XCTAssertEqual(model.displayMenu().items.first?.submenu?.items.map(\.state), [.off, .off, .on])
    }

    @MainActor func testFirstFrameShowsTheCenteredModelInItsOwnColors() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".usda")
        try Data("""
        #usda 1.0
        def Cube "Box" {
            double size = 1
            double3 xformOp:translate = (15, 6, 8)
            uniform token[] xformOpOrder = ["xformOp:translate"]
            color3f[] primvars:displayColor = [(0.01, 0.1, 0.9)]
        }
        """.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let model = ModelCanvas(url: file, draft: nil)
        model.setFrameSize(NSSize(width: 320, height: 240))
        let loaded = expectation(description: "scene decoded")
        model.onChange = { loaded.fulfill() }
        await fulfillment(of: [loaded], timeout: 10)
        // No window or previous draw. A second render would mask a stale SceneKit camera.
        let frame = try XCTUnwrap(model.snapshot())
        let data = try XCTUnwrap(frame.dataProvider?.data)
        let pixels = try XCTUnwrap(CFDataGetBytePtr(data))
        var left = frame.width, right = 0, top = frame.height, bottom = 0
        for y in 0..<frame.height {
            for x in 0..<frame.width {
                let i = y * frame.bytesPerRow + x * 4
                if Int(pixels[i]) - Int(pixels[i + 2]) < 40 { continue }  // BGRA
                left = min(left, x); right = max(right, x)
                top = min(top, y); bottom = max(bottom, y)
            }
        }
        XCTAssertGreaterThan(right - left, frame.width / 3)
        XCTAssertGreaterThan(bottom - top, frame.height / 3)
        XCTAssertEqual((left + right) / 2, frame.width / 2, accuracy: frame.width / 25)
        XCTAssertEqual((top + bottom) / 2, frame.height / 2, accuracy: frame.height / 25)
    }

    @MainActor func testLoadingIndicatorGivesWayToAnImportError() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".usda")
        try Data("#usda 1.0\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let model = ModelCanvas(url: file, draft: nil)
        model.setFrameSize(NSSize(width: 640, height: 480))
        let failed = expectation(description: "empty scene rejected")
        model.onChange = { failed.fulfill() }
        await fulfillment(of: [failed], timeout: 10)
        model.build()
        XCTAssertEqual(model.summary, "failed")
        XCTAssertFalse(model.inst.isEmpty)
        XCTAssertTrue(model.inst.allSatisfy { $0.u >= 0 })
    }

    @MainActor func testDraftLoadsTheEditedSceneWithoutChangingTheFile() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".usda")
        let original = Data("#usda 1.0\n".utf8)
        try original.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let draft = TextBuffer(string: "#usda 1.0\ndef Cube \"Box\" {\n    double size = 1\n}\n")
        let model = ModelCanvas(url: file, draft: draft.lines)
        model.setFrameSize(NSSize(width: 640, height: 480))
        model.build()
        XCTAssertEqual(model.summary, "loading")
        XCTAssertTrue(model.inst.contains { $0.u < 0 && $0.color >> 24 < 255 })
        XCTAssertTrue(model.batches.isEmpty)
        let loaded = expectation(description: "scene decoded")
        model.onChange = { loaded.fulfill() }
        await fulfillment(of: [loaded], timeout: 10)
        XCTAssertTrue(model.ready)
        model.build()
        XCTAssertEqual(model.batches.count, 1)
        XCTAssertFalse(model.inst.contains { $0.u < 0 })
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
}
