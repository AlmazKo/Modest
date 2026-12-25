import Foundation
import Metal

/// The importer never shares a scene graph or decoded objects with the editor.
/// The socket carries fixed-size requests and acknowledgements. Only BGRA pixels
/// cross the anonymous shared memory region, with dimensions chosen by the editor.
final class ModelProcess: @unchecked Sendable {
    static let queue = DispatchQueue(label: "Modest.model", qos: .userInitiated)
    private static let capacity = 128 << 20
    static let profile = """
    (version 1)
    (allow default)
    (deny process-fork process-exec network* file-write* file-read-data)
    (allow process-exec (literal (param "BIN")))
    (allow file-read-data (subpath (param "APP")) (subpath (param "ASSETS")) (literal (param "FILE"))
        (literal "/") (subpath "/System/Library") (subpath "/System/Volumes/Preboot/Cryptexes")
        (subpath "/System/Cryptexes") (subpath "/usr/lib") (subpath "/usr/share") (subpath "/Library/Apple")
        (literal "/dev/null") (literal "/dev/random") (literal "/dev/urandom") (subpath "/private/var/db/dyld"))
    (deny file-map-executable)
    (allow file-map-executable (subpath (param "APP")) (subpath "/System") (subpath "/usr/lib") (subpath "/Library/Apple"))
    (allow file-write-data (literal "/dev/null"))
    """

    private let process = Process()
    private let socket: Int32
    private let pixels: UnsafeMutableRawPointer
    private(set) var meshes = 0, vertices = 0, duration = 0.0

    private init?(file: URL, directory: URL) {
        guard let executable = Bundle.main.executablePath, let bin = DocumentFile.canonical(executable),
              let app = DocumentFile.canonical(Bundle.main.bundlePath), let assets = DocumentFile.canonical(directory.path), assets != "/",
              let source = DocumentFile.canonical(file.path) else { return nil }
        let name = "/" + UUID().uuidString.prefix(28)
        let shared = modelSharedMemory(String(name))
        guard shared >= 0 else { return nil }
        defer { close(shared) }
        guard shm_unlink(String(name)) == 0 else { return nil }
        guard ftruncate(shared, off_t(Self.capacity)) == 0,
              let address = mmap(nil, Self.capacity, PROT_READ, MAP_SHARED, shared, 0), address != MAP_FAILED else { return nil }
        pixels = address
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
            munmap(address, Self.capacity)
            return nil
        }
        socket = pair[0]
        let child = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        var yes: Int32 = 1
        guard setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0 else { return nil }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "BIN=" + bin, "-D", "APP=" + app,
                             "-D", "ASSETS=" + assets, "-D", "FILE=" + source,
                             "-p", Self.profile, bin, "--model-worker", source, assets]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        process.standardInput = child
        process.standardOutput = FileHandle(fileDescriptor: shared, closeOnDealloc: false)
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        try? child.close()
        guard Self.send(socket, [1]), let info = Self.receive(socket, count: 3, timeout: 15000),
              let m = Int(exactly: info[0]), let v = Int(exactly: info[1]), m > 0, v >= 0,
              info[2].isFinite, info[2] >= 0 else { return nil }
        meshes = m
        vertices = v
        duration = info[2]
    }

    deinit {
        close(socket)
        munmap(pixels, Self.capacity)
        if process.isRunning { process.terminate() }
    }

    static func read(_ url: URL, draft: TextLines?) -> ModelProcess? {
        var file = url.resolvingSymlinksInPath()
        let directory = file.deletingLastPathComponent()
        if let draft {
            file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(url.pathExtension).resolvingSymlinksInPath()
            let buffer = TextBuffer()
            buffer.lines = draft
            guard let data = buffer.data(as: .utf8), data.count <= 512 << 20 else { return nil }
            let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try handle.write(contentsOf: data)
                try handle.close()
            } catch {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
        }
        defer { if draft != nil { try? FileManager.default.removeItem(at: file) } }
        guard let stamp = Stamp(file), stamp.byteCount <= 512 << 20 else { return nil }
        return ModelProcess(file: file, directory: directory)
    }

    private static func send(_ fd: Int32, _ values: [Double]) -> Bool {
        values.withUnsafeBytes { bytes in Darwin.write(fd, bytes.baseAddress!, bytes.count) == bytes.count }
    }

    static func receive(_ fd: Int32, count: Int, timeout: Int32 = -1) -> [Double]? {
        var values = [Double](repeating: 0, count: count)
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let complete = values.withUnsafeMutableBytes { bytes in
            var start = 0
            while start < bytes.count {
                let ready = poll(&descriptor, 1, timeout)
                if ready < 0 && errno == EINTR { continue }
                guard ready > 0 else { return false }
                let n = Darwin.read(fd, bytes.baseAddress! + start, bytes.count - start)
                guard n > 0 else { return false }
                start += n
            }
            return true
        }
        return complete ? values : nil
    }

    static func fitsFrame(_ w: Int, _ h: Int) -> Bool {
        w > 0 && h > 0 && w <= capacity / 4 / h
    }

    struct Frame: Equatable, Sendable {
        let w, h: Int
        let camera: ModelCamera
        let style: Int
        let dark: Bool
        let time: Double
    }

    struct Image: @unchecked Sendable { let texture: MTLTexture }

    /// Serialized with import. Copy before the worker can write the next frame.
    func render(_ frame: Frame) -> Image? {
        let w = frame.w, h = frame.h, c = frame.camera
        guard Self.fitsFrame(w, h), process.isRunning,
              Self.send(socket, [Double(w), Double(h), c.yaw, c.pitch, c.zoom, c.pan.x, c.pan.y,
                                 Double(frame.style), frame.dark ? 1 : 0, frame.time]),
              Self.receive(socket, count: 1, timeout: 5000) == [1] else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        descriptor.storageMode = .shared
        guard let texture = GPU.device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: pixels, bytesPerRow: w * 4)
        return Image(texture: texture)
    }

    /// Runs only in the sandboxed child, before starting the editor or restoring state.
    static func worker(file: String, directory: String) {
        var output = stat()
        guard fstat(STDOUT_FILENO, &output) == 0, output.st_size == capacity,
              receive(STDIN_FILENO, count: 1, timeout: 5000) == [1],
              let pixels = mmap(nil, capacity, PROT_READ | PROT_WRITE, MAP_SHARED, STDOUT_FILENO, 0), pixels != MAP_FAILED,
              let path = Bundle.main.url(forResource: "ModelImport", withExtension: "bundle"),
              let importer = Bundle(url: path)?.principalClass as? ModestSceneSource.Type,
              let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        let initial = ModelCamera()
        guard let scene = importer.load(url: URL(fileURLWithPath: file), directory: URL(fileURLWithPath: directory, isDirectory: true),
                                        device: device, yaw: initial.yaw, pitch: initial.pitch),
              send(STDIN_FILENO, [Double(scene.meshes), Double(scene.vertices), scene.duration]) else { return }
        var texture: MTLTexture?
        while let request = receive(STDIN_FILENO, count: 10) {
            let success = autoreleasepool { () -> Bool in
                guard let w = Int(exactly: request[0]), let h = Int(exactly: request[1]),
                      fitsFrame(w, h), let raw = Int(exactly: request[7]),
                      let style = ModestModelStyle(rawValue: raw) else { return false }
                if texture?.width != w || texture?.height != h {
                    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
                    d.usage = [.renderTarget, .shaderRead, .pixelFormatView]
                    d.storageMode = .shared
                    texture = device.makeTexture(descriptor: d)
                }
                guard let texture, let cb = queue.makeCommandBuffer(),
                      scene.render(cb, texture: texture, yaw: request[2], pitch: request[3], zoom: request[4],
                                   pan: CGPoint(x: request[5], y: request[6]), style: style,
                                   darkBackground: request[8] != 0, time: request[9]) else { return false }
                cb.commit()
                cb.waitUntilCompleted()
                guard cb.status == .completed else { return false }
                texture.getBytes(pixels, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
                return true
            }
            if !success || !send(STDIN_FILENO, [1]) { return }
        }
    }
}
