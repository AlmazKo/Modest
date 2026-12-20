import AppKit
import Metal

enum ModelFile {
    static let extensions = ["usda", "usd", "usdc", "usdz", "obj", "stl", "ply", "abc", "dae", "scn"]
    static func handles(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    /// Avoid reading a binary model into a text buffer just to reject it.
    static func binary(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "usdc", "usdz", "scn": return true
        case "usd", "stl", "ply", "abc":
            guard let file = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? file.close() }
            guard let bytes = try? file.read(upToCount: 256) else { return false }
            return bytes.starts(with: "PXR-USDC".utf8) || bytes.contains(0)
                || (url.pathExtension.lowercased() == "ply" && String(decoding: bytes, as: UTF8.self).contains("format binary_"))
        default: return false
        }
    }
}

/// SceneKit lives in a loadable bundle so opening ordinary documents doesn't load the 3D stack.
/// The serial importer owns the scene until it hands it to the main thread.
private struct ImportedModel: @unchecked Sendable {
    let source: ModestSceneSource
    static let queue = DispatchQueue(label: "Modest.model", qos: .userInitiated)

    static func read(_ url: URL, draft: TextLines?) -> Self? {
        guard let path = Bundle.main.url(forResource: "ModelImport", withExtension: "bundle"),
              let importer = Bundle(url: path)?.principalClass as? ModestSceneSource.Type else { return nil }
        var file = url
        var temporary: URL?
        defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
        if let draft {
            let buffer = TextBuffer()
            buffer.lines = draft
            file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
            guard let data = buffer.data(as: .utf8), (try? data.write(to: file, options: .withoutOverwriting)) != nil else { return nil }
            temporary = file
        }
        let camera = ModelCamera()
        guard let source = importer.load(url: file, directory: url.deletingLastPathComponent(), device: GPU.device,
                                         yaw: camera.yaw, pitch: camera.pitch) else { return nil }
        return Self(source: source)
    }
}

struct ModelCamera {
    var yaw = 0.55, pitch = 0.35, zoom = 1.0
    var pan = CGPoint.zero

    mutating func orbit(_ x: Double, _ y: Double) {
        yaw = (yaw + x).truncatingRemainder(dividingBy: 2 * .pi)
        pitch = min(.pi / 2, max(-.pi / 2, pitch + y))
    }

    mutating func magnify(_ factor: Double, around point: CGPoint = .zero) {
        let new = min(64, max(0.1, zoom * factor))
        pan.x = point.x + (pan.x - point.x) * new / zoom
        pan.y = point.y + (pan.y - point.y) * new / zoom
        zoom = new
    }

    mutating func fit() { zoom = 1; pan = .zero }
}

@MainActor final class ModelCanvas: ZoomCanvas {
    let url: URL
    private var scene: ModestSceneSource?
    private var texture: MTLTexture?
    private var failed = false
    private var load: DispatchWorkItem?
    private(set) var camera = ModelCamera()
    var onChange: (() -> Void)?
    private(set) var style = ModestModelStyle.materials
    private(set) var darkBackground = false
    private var elapsed = 0.0, started: Double?
    var playing: Bool { started != nil }
    var animated: Bool { (scene?.duration ?? 0) > 0 }
    var ready: Bool { scene != nil }
    private var time: Double {
        guard let scene, animated else { return 0 }
        guard let started else { return elapsed }
        return (elapsed + CACurrentMediaTime() - started).truncatingRemainder(dividingBy: scene.duration)
    }

    init(url: URL, draft: TextLines?) {
        self.url = url
        super.init()
        let work = DispatchWorkItem { @Sendable [weak self] in
            let model = ImportedModel.read(url, draft: draft)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.load = nil
                self.scene = model?.source
                self.failed = model == nil
                self.redraw()
                self.onChange?()
            }
        }
        load = work
        ImportedModel.queue.async(execute: work)
    }
    required init?(coder: NSCoder) { fatalError() }
    isolated deinit { load?.cancel() }

    private func drawSpinner(centerY: Int) {
        let radius = 11 * scale, dot = Int(2 * scale)
        let phase = CACurrentMediaTime().truncatingRemainder(dividingBy: 1) * 10
        for i in 0..<10 {
            let angle = Double(i) * .pi / 5
            let x = viewW / 2 + Int((sin(angle) * radius).rounded())
            let y = centerY - Int((cos(angle) * radius).rounded())
            let age = (phase + 10 - Double(i)).truncatingRemainder(dividingBy: 10)
            let alpha = UInt32(40 + 190 * (age > 9 ? age - 9 : 1 - age / 9))
            let color = theme.fg & 0x00FF_FFFF | (alpha << 24)
            inst.append(contentsOf: smoothFill(x - dot, y - dot, 2 * dot, 2 * dot, dot, color))
        }
        if window != nil { drawWithScreen() }
    }

    override func build() {
        inst.removeAll(keepingCapacity: true)
        batches.removeAll(keepingCapacity: true)
        guard let scene, !failed else {
            let message = failed ? String(localized: .modelFailed) : String(localized: .modelLoading)
            let width = atlas.cellW, height = atlas.cellH
            var y = (viewH - height) / 2
            if !failed {
                drawSpinner(centerY: y - Int(6 * scale))
                y += Int(19 * scale)
            }
            var x = (viewW - width * message.utf16.count) / 2
            for c in message.utf16 {
                let slot = atlas.slot(c)
                inst.append(Instance(x: Float(x), y: Float(y), w: Float(width), h: Float(height),
                                     u: slot.u, v: slot.v, color: theme.fg))
                x += width
            }
            return
        }
        if texture?.width != viewW || texture?.height != viewH {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: viewW, height: viewH, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead, .pixelFormatView]
            d.storageMode = .private
            texture = GPU.device.makeTexture(descriptor: d)
        }
        // Both passes use the editor's queue. The color texture is read by GPU.pass just like a picture.
        let timestamp = time
        guard let texture, let cb = GPU.queue.makeCommandBuffer(),
              scene.render(cb, texture: texture, yaw: camera.yaw, pitch: camera.pitch, zoom: camera.zoom, pan: camera.pan,
                           style: style, darkBackground: darkBackground, time: timestamp) else {
            failed = true
            self.scene = nil
            started = nil
            onChange?()
            redraw()
            return
        }
        cb.commit()
        inst.append(Instance(x: 0, y: 0, w: Float(viewW), h: Float(viewH), u: 0, v: 0, color: 0xFFFF_FFFF, pad: 1))
        batches.append(GPU.Batch(count: 1, atlas: atlas.texture, pictures: texture))
        if playing { drawWithScreen() }
    }

    var sizeStatus: String {
        guard let scene else { return "" }
        return String(localized: .modelVertices(scene.vertices))
    }
    var zoomStatus: String { "\(url.pathExtension.uppercased()), \(Int((camera.zoom * 100).rounded()))%" }
    var summary: String {
        guard let scene else { return failed ? "failed" : "loading" }
        return "\(scene.meshes) meshes, \(scene.vertices) vertices, \(zoomStatus)"
            + String(format: " yaw %.2f pitch %.2f pan %.3f %.3f", camera.yaw, camera.pitch, camera.pan.x, camera.pan.y)
            + (style == .wireframe ? " wireframe" : style == .solid ? " solid" : " materials")
            + (animated ? (playing ? " playing" : " paused") + String(format: " %.2f/%.2f", time, scene.duration) : "")
            + (darkBackground ? " dark" : " light")
    }

    enum Action: String {
        case reset, fit, closer, farther, materials, solid, wire, dark, play
    }

    func perform(_ action: Action) {
        switch action {
        case .fit: camera.fit()
        case .reset: camera = ModelCamera()
        case .closer: camera.magnify(1.25)
        case .farther: camera.magnify(0.8)
        case .materials: style = .materials
        case .solid: style = .solid
        case .wire: style = .wireframe
        case .dark: darkBackground.toggle()
        case .play:
            guard animated else { return }
            if playing { elapsed = time; started = nil } else { started = CACurrentMediaTime() }
        }
        redraw()
        onChange?()
    }

    func displayMenu() -> NSMenu {
        let menu = NSMenu(), modes = NSMenu()
        func add(_ menu: NSMenu, _ title: String, _ action: Action, checked: Bool) {
            let item = menu.addItem(withTitle: title, action: #selector(chooseDisplay(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.rawValue
            item.state = checked ? .on : .off
        }
        menu.addItem(withTitle: String(localized: .modelDisplay), action: nil, keyEquivalent: "").submenu = modes
        add(modes, String(localized: .modelMaterials), .materials, checked: style == .materials)
        add(modes, String(localized: .modelSolid), .solid, checked: style == .solid)
        add(modes, String(localized: .modelWireframe), .wire, checked: style == .wireframe)
        add(menu, String(localized: .modelDark), .dark, checked: darkBackground)
        return menu
    }

    @objc private func chooseDisplay(_ item: NSMenuItem) {
        if let key = item.representedObject as? String, let action = Action(rawValue: key) { perform(action) }
    }

    override var wheelZooms: Bool { true }
    override func pan(by dx: Double, _ dy: Double) {
        let h = Double(max(1, viewH))
        camera.pan.x -= dx / h
        camera.pan.y -= dy / h
        drawWithScreen()
    }
    override func magnify(by factor: Double, around p: CGPoint) {
        let h = Double(max(1, viewH))
        camera.magnify(factor, around: CGPoint(x: (p.x - Double(viewW) / 2) / h, y: p.y / h - 0.5))
        drawWithScreen()
        onChange?()
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 { perform(.reset) }
    }
    override func mouseDragged(with event: NSEvent) {
        if event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.option) {
            pan(by: -event.deltaX * scale, -event.deltaY * scale)
        } else {
            camera.orbit(-event.deltaX * 0.008, event.deltaY * 0.008)
            drawWithScreen()
        }
    }
    override func otherMouseDragged(with event: NSEvent) {
        if event.buttonNumber == 2 { pan(by: -event.deltaX * scale, -event.deltaY * scale) }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    @objc func zoomIn(_ sender: Any?) { perform(.closer) }
    @objc func zoomOut(_ sender: Any?) { perform(.farther) }
    @objc func zoomReset(_ sender: Any?) { perform(.fit) }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: camera.orbit(-.pi / 12, 0)
        case 124: camera.orbit(.pi / 12, 0)
        case 125: camera.orbit(0, -.pi / 12)
        case 126: camera.orbit(0, .pi / 12)
        default:
            switch event.charactersIgnoringModifiers {
            case "+", "=": perform(.closer)
            case "-": perform(.farther)
            case "0": perform(.reset)
            case " ": perform(.play)
            default: break
            }
            return
        }
        redraw()
    }

    func debug(_ step: String) {
        let parts = step.split(separator: ":")
        if let action = Action(rawValue: step) { perform(action) }
        else if parts.count == 3, let x = Double(parts[1]), let y = Double(parts[2]) {
            if parts[0] == "orbit" { camera.orbit(x, y); redraw() }
            if parts[0] == "pan" { pan(by: -x * scale, -y * scale) }
        }
    }
}
