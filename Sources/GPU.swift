import AppKit
import Metal
import QuartzCore

struct Instance {
    var x, y, w, h, u, v: Float
    var color: UInt32
    var pad: UInt32 = 0
}

enum GPU {
    static let device = MTLCreateSystemDefaultDevice()!
    static let queue = device.makeCommandQueue()!
    static let pipeline = makePipeline("fs")
    private static let comparisonPipeline = makePipeline("comparePictures")

    private static func makePipeline(_ fragment: String) -> MTLRenderPipelineState {
        let lib = device.makeDefaultLibrary()!
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "vs")
        d.fragmentFunction = lib.makeFunction(name: fragment)
        let a = d.colorAttachments[0]!
        a.pixelFormat = .bgra8Unorm
        a.isBlendingEnabled = true
        a.sourceRGBBlendFactor = .sourceAlpha
        a.destinationRGBBlendFactor = .oneMinusSourceAlpha
        a.sourceAlphaBlendFactor = .one
        a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try! device.makeRenderPipelineState(descriptor: d)
    }
}

extension GPU {
    /// The first submission with a pipeline pays for binding its shaders; pay it off the main thread.
    static func warmUp(_ atlas: MTLTexture) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 8, height: 8, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = .private
        guard let target = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer() else { return }
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].loadAction = .clear
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rpd) else { return }
        var one = Instance(x: 0, y: 0, w: 8, h: 8, u: 0, v: 0, color: 0xFFFF_FFFF)
        var viewport = SIMD2<Float>(8, 8)
        enc.setRenderPipelineState(pipeline)
        enc.setVertexBytes(&one, length: MemoryLayout<Instance>.stride, index: 0)
        enc.setVertexBytes(&viewport, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
        enc.setFragmentTexture(atlas, index: 0)
        enc.setFragmentTexture(atlas, index: 1)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
    }
}

extension GPU {
    // Every Metal view encodes on the main thread. A slot belongs to its command buffer
    // until completion, even if its view has already gone.
    final class FrameSlot: @unchecked Sendable {
        let available = DispatchSemaphore(value: 1)
        var buffer: MTLBuffer?
    }
    @MainActor private static let frames = (0..<3).map { _ in FrameSlot() }
    @MainActor private static var nextFrame = 0

    /// A run of a frame's instances that reads textures of its own: a larger font's atlas, or a picture — which goes
    /// where an atlas keeps its emoji, and is drawn pixel for pixel like one.
    struct Batch {
        var count: Int
        var atlas: MTLTexture
        var pictures: MTLTexture
        var comparing = false
    }

    /// One pass: the instances — rectangles and glyphs of `atlas` — into the pass's target, `width` by `height` pixels.
    /// What the editor draws its text with, and anything else shown in the editor's place.
    /// `batches`: the instances in runs, each with its textures, in order; none — all of them read `atlas`.
    @MainActor static func pass(_ inst: [Instance], _ rpd: MTLRenderPassDescriptor, width: Int, height: Int, atlas: GlyphAtlas, batches: [Batch] = []) -> MTLCommandBuffer {
        let slot = frames[nextFrame]
        nextFrame = (nextFrame + 1) % frames.count
        slot.available.wait()
        let bytes = inst.count * MemoryLayout<Instance>.stride
        if bytes > slot.buffer?.length ?? 0 {
            slot.buffer = device.makeBuffer(length: max(bytes * 2, 1 << 16), options: .storageModeShared)
            if Trace.mode == "metal" { Trace.mark("metal buffer \(slot.buffer?.allocatedSize ?? 0)") }
        }
        let cb = queue.makeCommandBuffer()!
        let enc = cb.makeRenderCommandEncoder(descriptor: rpd)!
        if let buf = slot.buffer, !inst.isEmpty {
            inst.withUnsafeBytes { buf.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
            var viewport = SIMD2<Float>(Float(width), Float(height))
            enc.setRenderPipelineState(pipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&viewport, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
            if batches.isEmpty {
                enc.setFragmentTexture(atlas.texture, index: 0)
                enc.setFragmentTexture(atlas.pictures, index: 1)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: inst.count)
            }
            var first = 0
            for batch in batches where batch.count > 0 && first + batch.count <= inst.count {
                if batch.comparing { enc.setRenderPipelineState(comparisonPipeline) }
                enc.setFragmentTexture(batch.atlas, index: 0)
                enc.setFragmentTexture(batch.pictures, index: 1)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: batch.count, baseInstance: first)
                if batch.comparing { enc.setRenderPipelineState(pipeline) }
                first += batch.count
            }
        }
        enc.endEncoding()
        let sem = slot.available
        cb.addCompletedHandler { _ in sem.signal() }
        return cb
    }
}
