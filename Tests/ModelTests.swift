import XCTest
@testable import Modest

final class ModelTests: XCTestCase {
    func testFrameSizeIsBoundedBeforeMultiplication() {
        XCTAssertTrue(ModelProcess.fitsFrame(8192, 4096))
        XCTAssertFalse(ModelProcess.fitsFrame(8192, 4097))
        XCTAssertFalse(ModelProcess.fitsFrame(Int.max, Int.max))
        XCTAssertFalse(ModelProcess.fitsFrame(0, 1))
        XCTAssertFalse(ModelProcess.fitsFrame(1, 0))
    }

    func testWorkerReplyRequiresEveryByteBeforeTimeout() throws {
        let pipe = Pipe()
        let input = pipe.fileHandleForReading.fileDescriptor
        let output = pipe.fileHandleForWriting
        try output.write(contentsOf: [1.0].withUnsafeBytes { Data($0) })
        XCTAssertNil(ModelProcess.receive(input, count: 2, timeout: 10))
        try output.write(contentsOf: [2.0, 3.0].withUnsafeBytes { Data($0) })
        XCTAssertEqual(ModelProcess.receive(input, count: 2, timeout: 100), [2, 3])
        try output.close()
        XCTAssertNil(ModelProcess.receive(input, count: 1, timeout: 100))
    }

    func testFormatsAndBinaryHeaders() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        for ext in ["usdz", "usdc", "scn", "GLB"] {
            let url = folder.appendingPathComponent("mesh." + ext)
            XCTAssertTrue(ModelFile.handles(url))
            XCTAssertTrue(ModelFile.binary(url))
        }
        for (file, header, binary) in [
            ("mesh.gltf", "{}", false), ("mesh.usd", "#usda 1.0", false), ("mesh.USD", "PXR-USDC", true),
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

    // Indexed square, a translated parent and a 2×2 image (red/green over blue/yellow).
    private var chart: Data {
        var data = [Float]([-1,-1,0, 1,-1,0, 1,1,0, -1,1,0, 0,1, 1,1, 1,0, 0,0]).withUnsafeBytes { Data($0) }
        data += [UInt16]([0,1,2,2,3,0]).withUnsafeBytes { Data($0) }
        data += Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFElEQVR4nGP4z8DAAMIM////ZwAAHu8E/KPItPcAAAAASUVORK5CYII=")!
        return data
    }

    private func gltf(buffer: String? = nil) -> String {
        let uri = buffer.map { ",\"uri\":\"\($0)\"" } ?? ""
        return """
        {"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
         "nodes":[{"children":[1],"translation":[4,5,0]},{"mesh":0}],
         "meshes":[{"primitives":[{"attributes":{"POSITION":0,"TEXCOORD_0":1},"indices":2,"material":0}]}],
         "buffers":[{"byteLength":\(chart.count)\(uri)}],
         "bufferViews":[{"buffer":0,"byteLength":48},{"buffer":0,"byteOffset":48,"byteLength":32},
                        {"buffer":0,"byteOffset":80,"byteLength":12},{"buffer":0,"byteOffset":92,"byteLength":\(chart.count - 92)}],
         "accessors":[{"bufferView":0,"componentType":5126,"count":4,"type":"VEC3","min":[-1,-1,0],"max":[1,1,0]},
                      {"bufferView":1,"componentType":5126,"count":4,"type":"VEC2"},
                      {"bufferView":2,"componentType":5123,"count":6,"type":"SCALAR"}],
         "textures":[{"source":0,"sampler":0}],"samplers":[{"magFilter":9728}],
         "images":[{"bufferView":3,"mimeType":"image/png"}],"extensionsUsed":["KHR_materials_unlit"],
         "materials":[{"extensions":{"KHR_materials_unlit":{}},"pbrMetallicRoughness":{"baseColorTexture":{"index":0}}}]}
        """
    }

    private func glb(_ bytes: Data, scene: String? = nil) -> Data {
        var json = Data((scene ?? gltf()).utf8), bin = bytes
        while json.count % 4 != 0 { json.append(32) }
        while bin.count % 4 != 0 { bin.append(0) }
        let header: [UInt32] = [0x46546C67, 2, UInt32(28 + json.count + bin.count), UInt32(json.count), 0x4E4F534A]
        let chunk: [UInt32] = [UInt32(bin.count), 0x004E4942]
        return header.withUnsafeBytes { Data($0) } + json + chunk.withUnsafeBytes { Data($0) } + bin
    }

    @MainActor private func loadModel(_ file: URL, draft: String? = nil) async -> ModelCanvas {
        let model = ModelCanvas(url: file, draft: draft.map { TextBuffer(string: $0).lines })
        model.setFrameSize(NSSize(width: 320, height: 240))
        let loaded = expectation(description: "glTF import completed")
        model.onChange = { loaded.fulfill() }
        await fulfillment(of: [loaded], timeout: 10)
        model.onChange = nil
        return model
    }

    // The same square encoded with Draco 1.5.9 and lossless WebP. Accessor
    // order deliberately differs from the unique attribute IDs in the mesh.
    private var compressedChart: Data {
        Data(base64Encoded: "RFJBQ08CAgEBAAAABAIBAgAAAR//ARH/AREC/wAAAAAAAQAJAwAAAgEDCQIAAQIBAQEAAwMBMAEQAwAogpgAAAAAAP8HAAAAAIC/AACAvwAAAAAAAABACwUBAQADAwEwARADACSCJgACAAAAAQEgAAAAAP8DAAAAAAAAAAAAAAAAgD8K")!
        + Data(base64Encoded: "UklGRiwAAABXRUJQVlA4TB8AAAAvAUAAAB8gEEjaH3qN+RcQFPk/2vwHXyTgBwgR/Q8BAA==")!
    }

    private var compressedScene: String {
        """
        {"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],
         "extensionsUsed":["KHR_draco_mesh_compression","EXT_texture_webp","KHR_materials_unlit"],
         "extensionsRequired":["KHR_draco_mesh_compression","EXT_texture_webp"],
         "meshes":[{"primitives":[{"attributes":{"POSITION":1,"TEXCOORD_0":0},"indices":2,"material":0,
            "extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":0,"TEXCOORD_0":1}}}}]}],
         "buffers":[{"byteLength":184}],
         "bufferViews":[{"buffer":0,"byteLength":132},{"buffer":0,"byteOffset":132,"byteLength":52}],
         "accessors":[{"componentType":5126,"count":4,"type":"VEC2"},
                      {"componentType":5126,"count":4,"type":"VEC3","min":[-1,-1,0],"max":[1,1,0]},
                      {"componentType":5123,"count":6,"type":"SCALAR"}],
         "textures":[{"extensions":{"EXT_texture_webp":{"source":0}},"sampler":0}],"samplers":[{"magFilter":9728}],
         "images":[{"bufferView":1,"mimeType":"image/webp"}],
         "materials":[{"extensions":{"KHR_materials_unlit":{}},"pbrMetallicRoughness":{"baseColorTexture":{"index":0}}}]}
        """
    }

    @MainActor func testDracoAndWebPShareTheStandardMaterialModes() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".glb")
        defer { try? FileManager.default.removeItem(at: file) }
        try glb(compressedChart, scene: compressedScene).write(to: file)
        let model = await loadModel(file)
        XCTAssertTrue(model.summary.contains("1 meshes, 4 vertices"))
        try checkChart(model)
    }

    @MainActor func testInvalidDracoDataAndMismatchedAccessorsFailCleanly() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".glb")
        defer { try? FileManager.default.removeItem(at: file) }
        for scene in [
            compressedScene.replacingOccurrences(of: #""byteLength":132"#, with: #""byteLength":30"#),
            compressedScene.replacingOccurrences(of: #""count":4"#, with: #""count":5"#),
            compressedScene.replacingOccurrences(of: #""count":6"#, with: #""count":3"#),
            compressedScene.replacingOccurrences(of: #""POSITION":0"#, with: #""POSITION":2"#)
        ] {
            try glb(compressedChart, scene: scene).write(to: file)
            let model = await loadModel(file)
            XCTAssertEqual(model.summary, "failed")
        }
    }

    @MainActor func testGLTFWithExternalDracoAndWebP() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("mesh.gltf")
        let scene = compressedScene
            .replacingOccurrences(of: #""byteLength":184"#, with: #""byteLength":132,"uri":"mesh.bin""#)
            .replacingOccurrences(of: #",{"buffer":0,"byteOffset":132,"byteLength":52}"#, with: "")
            .replacingOccurrences(of: #""bufferView":1,"mimeType":"image/webp""#, with: #""uri":"chart.webp""#)
        try compressedChart.prefix(132).write(to: folder.appendingPathComponent("mesh.bin"))
        try compressedChart.dropFirst(132).write(to: folder.appendingPathComponent("chart.webp"))
        try Data(scene.utf8).write(to: file)
        let model = await loadModel(file)
        try checkChart(model)
    }

    @MainActor func testInvalidOptionalDracoUsesOrdinaryAccessors() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".glb")
        defer { try? FileManager.default.removeItem(at: file) }
        let scene = gltf()
            .replacingOccurrences(of: #""extensionsUsed":["#, with: #""extensionsUsed":["KHR_draco_mesh_compression","#)
            .replacingOccurrences(of: #""material":0"#, with:
                #""material":0,"extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":0}}}"#)
        try glb(chart, scene: scene).write(to: file)
        let model = await loadModel(file)
        try checkChart(model)
    }

    @MainActor func testMissingOptionalWebPFallsBackToPNG() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".glb")
        defer { try? FileManager.default.removeItem(at: file) }
        let scene = gltf()
            .replacingOccurrences(of: #""sampler":0"#, with: #""sampler":0,"extensions":{"EXT_texture_webp":{"source":1}}"#)
            .replacingOccurrences(of: #""image/png"}"#, with: #""image/png"},{"uri":"missing.webp"}"#)
            .replacingOccurrences(of: #""extensionsUsed":["#, with: #""extensionsUsed":["EXT_texture_webp","#)
        try glb(chart, scene: scene).write(to: file)
        let model = await loadModel(file)
        try checkChart(model)
    }

    @MainActor func testGLBTextureOrientationAndMaterialsAfterWireframe() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".glb")
        try glb(chart).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let model = await loadModel(file)
        try checkChart(model)
    }

    @MainActor private func checkChart(_ model: ModelCanvas) throws {
        XCTAssertTrue(model.ready)
        for action in [ModelCanvas.Action.materials, .solid, .wire, .materials] {
            model.perform(action)
            let frame = try XCTUnwrap(model.snapshot())
            let data = try XCTUnwrap(frame.dataProvider?.data)
            let pixels = try XCTUnwrap(CFDataGetBytePtr(data))
            var topRed = 0, bottomBlue = 0
            for y in 0..<frame.height {
                for x in 0..<frame.width {
                    let i = y * frame.bytesPerRow + x * 4
                    if y < frame.height / 2 && Int(pixels[i+2]) - Int(pixels[i]) > 120 && pixels[i+1] < 100 { topRed += 1 }
                    if y >= frame.height / 2 && Int(pixels[i]) - Int(pixels[i+2]) > 120 { bottomBlue += 1 }
                }
            }
            if action == .materials {
                XCTAssertGreaterThan(topRed, 500)
                XCTAssertGreaterThan(bottomBlue, 500)
            } else {
                XCTAssertEqual(topRed + bottomBlue, 0)
            }
        }
    }

    @MainActor func testGLTFDraftResolvesLocalBuffersAndRejectsDirectoryEscapes() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let child = folder.appendingPathComponent("models")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = child.appendingPathComponent("scene.gltf"), outside = folder.appendingPathComponent("outside.bin")
        try Data("{}".utf8).write(to: file)
        try chart.write(to: outside)
        try chart.write(to: child.appendingPathComponent("my data.bin"))
        try FileManager.default.createSymbolicLink(at: child.appendingPathComponent("link.bin"), withDestinationURL: outside)
        for uri in ["my%20data.bin", "data:application/octet-stream;base64," + chart.base64EncodedString()] {
            let model = await loadModel(file, draft: gltf(buffer: uri))
            XCTAssertTrue(model.ready)
        }
        for uri in ["%2e%2e/outside.bin", "link.bin", outside.absoluteString, outside.path] {
            let model = await loadModel(file, draft: gltf(buffer: uri))
            XCTAssertEqual(model.summary, "failed")
        }
        XCTAssertEqual(try Data(contentsOf: file), Data("{}".utf8))
    }

    @MainActor func testGLTFChargesWholeBackingFilesAgainstBudget() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("scene.gltf"), second = folder.appendingPathComponent("second.bin")
        try Data("{}".utf8).write(to: file)
        try (chart + Data(count: 8192)).write(to: folder.appendingPathComponent("first.bin"))
        try Data([0]).write(to: second)
        let draft = gltf(buffer: "first.bin").replacingOccurrences(of: #""first.bin"}]"#,
            with: #""first.bin"},{"byteLength":1,"uri":"second.bin"}]"#)
        let valid = await loadModel(file, draft: draft)
        XCTAssertTrue(valid.ready)
        // The extra sparse file fits only if the first buffer is charged at its declared size.
        let handle = try FileHandle(forWritingTo: second)
        try handle.truncate(atOffset: (512 << 20) - 4096)
        try handle.close()
        let overBudget = await loadModel(file, draft: draft)
        XCTAssertEqual(overBudget.summary, "failed")
    }

    @MainActor func testTruncatedGLBAndBadIndexFailCleanly() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".glb")
        defer { try? FileManager.default.removeItem(at: file) }
        var invalid = chart
        invalid[80] = 4
        for data in [glb(invalid), glb(chart).dropLast(4)] {
            try data.write(to: file)
            let model = await loadModel(file)
            XCTAssertEqual(model.summary, "failed")
        }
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
        drag.flags = []   // A synthetic CGEvent inherits the keyboard's live modifiers.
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
        wheel.flags = []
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
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), ["Materials", "Solid", "Wireframe", "Dark background"])
        XCTAssertTrue(menu.items.allSatisfy { $0.submenu == nil })
        XCTAssertEqual(menu.numberOfItems, 5)
        XCTAssertTrue(try XCTUnwrap(menu.item(at: 3)).isSeparatorItem)
        XCTAssertEqual(menu.items.prefix(3).map(\.state), [.on, .off, .off])
        XCTAssertEqual(menu.items.last?.state, .off)
        model.perform(.closer)
        menu.performActionForItem(at: 1)
        menu.performActionForItem(at: 4)
        XCTAssertEqual(model.style, .solid)
        XCTAssertTrue(model.darkBackground)
        XCTAssertEqual(model.camera.zoom, 1.25)
        let updated = model.displayMenu()
        XCTAssertEqual(updated.items.prefix(3).map(\.state), [.off, .on, .off])
        XCTAssertEqual(updated.items.last?.state, .on)
        updated.performActionForItem(at: 2)
        model.perform(.reset)
        XCTAssertEqual(model.camera.zoom, 1)
        XCTAssertEqual(model.style, .wireframe)
        XCTAssertTrue(model.darkBackground)
        XCTAssertEqual(model.displayMenu().items.prefix(3).map(\.state), [.off, .off, .on])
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
        // The worker returns the first frame asynchronously even after import.
        model.build()
        let deadline = ContinuousClock.now + .seconds(5)
        while model.batches.isEmpty && model.ready && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            model.build()
        }
        XCTAssertEqual(model.batches.count, 1)
        XCTAssertFalse(model.inst.contains { $0.u < 0 })
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
}
