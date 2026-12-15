import AppKit
import ImageIO

// Decode both images into the same sRGB pixel format. Ignore PNG metadata and compression.
func pixels(_ url: URL) throws -> CGContext {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path]) }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context
}

func compare(_ name: String, expected: URL, output: URL) throws -> Bool {
    let diff = output.appendingPathComponent(name + ".diff.png")
    if FileManager.default.fileExists(atPath: diff.path) { try FileManager.default.removeItem(at: diff) }
    let a = try pixels(expected.appendingPathComponent(name + ".png"))
    let b = try pixels(output.appendingPathComponent(name + ".png"))
    guard a.width == b.width, a.height == b.height else {
        print("FAIL \(name) expected \(a.width)×\(a.height), got \(b.width)×\(b.height)")
        return false
    }
    let reference = a.data!.assumingMemoryBound(to: UInt8.self)
    let actual = b.data!.assumingMemoryBound(to: UInt8.self)
    var changed = 0, maximum = 0
    for i in stride(from: 0, to: a.height * a.bytesPerRow, by: 4) {
        var delta = 0
        for c in 0..<4 { delta = max(delta, abs(Int(reference[i+c]) - Int(actual[i+c]))) }
        // Keep a dim copy of the actual frame for orientation. Mark even one level of change.
        if delta > 0 {
            changed += 1
            maximum = max(maximum, delta)
            actual[i] = 255
            actual[i+1] = 0
            actual[i+2] = 100
            actual[i+3] = 255
        } else {
            for c in 0..<3 { actual[i+c] /= 3 }
        }
    }
    if changed == 0 { print("PASS \(name) identical"); return true }
    let bitmap = NSBitmapImageRep(cgImage: b.makeImage()!)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: diff)
    print("FAIL \(name) \(changed) changed pixels, max delta \(maximum)/255, \(diff.path)")
    return false
}

let expected = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
var failed = false
for name in CommandLine.arguments.dropFirst(3) {
    do {
        if try !compare(name, expected: expected, output: output) { failed = true }
    } catch {
        print("FAIL \(name) \(error)")
        failed = true
    }
}
exit(failed ? 1 : 0)
