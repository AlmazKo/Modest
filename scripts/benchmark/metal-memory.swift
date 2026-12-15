import Foundation
import Metal

let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let texture = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 8, height: 8, mipmapped: false)
texture.usage = .renderTarget
texture.storageMode = .private
let target = device.makeTexture(descriptor: texture)!
func report(_ stage: String) {
    var r = rusage_info_v4()
    withUnsafeMutablePointer(to: &r) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            precondition(proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) == 0)
        }
    }
    print(stage, "footprint", r.ri_phys_footprint, "device", device.currentAllocatedSize)
}
func draw() {
    autoreleasepool {
        let cb = queue.makeCommandBuffer()!
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        cb.makeRenderCommandEncoder(descriptor: pass)!.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        precondition(cb.status == .completed)
    }
}
report("start")
draw()
report("first")
sleep(4)
report("idle")
draw()
report("second")
sleep(4)
report("settled")
