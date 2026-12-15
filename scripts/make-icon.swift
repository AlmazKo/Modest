// Build the indexed-color app icon. Requires ImageMagick.
// Run from the project root: swift scripts/make-icon.swift
import Foundation

func lengthBytes(_ length: Int) -> Data {
    withUnsafeBytes(of: UInt32(length).bigEndian) { Data($0) }
}

func resizedPNG(_ size: Int) throws -> Data {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["magick", "Resources/icon-source.png", "-resize", "824x824", "-alpha", "set",
                         "(", "-size", "824x824", "xc:none", "-fill", "white", "-draw",
                         "roundrectangle 0,0 823,823 185,185", ")", "-compose", "DstIn", "-composite",
                         "-compose", "Over", "-gravity", "center", "-background", "none", "-extent", "1024x1024", "-filter", "box", "-resize",
                         "\(size)x\(size)", "+dither", "-colors", "8", "-strip",
                         "-define", "png:compression-level=9", "PNG8:-"]
    process.standardOutput = output
    try process.run()
    let png = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { exit(process.terminationStatus) }
    return png
}

// macOS expects native ARGB chunks for the 1x 16- and 32-point representations.
func smallIconChunks() throws -> Data {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let iconset = directory.appendingPathComponent("Small.iconset")
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    for size in [16, 32] {
        try resizedPNG(size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    }
    let file = directory.appendingPathComponent("Small.icns")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", iconset.path, "-o", file.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { exit(process.terminationStatus) }
    return try Data(contentsOf: file).dropFirst(8)
}

// Keep the larger PNG representations indexed to stay within the icon size budget.
let representations = [("ic11", 32), ("ic12", 64),
                       ("ic07", 128), ("ic08", 256), ("ic13", 256),
                       ("ic09", 512), ("ic14", 512), ("ic10", 1024)]
var chunks = try smallIconChunks()
for (type, size) in representations {
    let png = try resizedPNG(size)
    chunks += Data(type.utf8) + lengthBytes(8 + png.count) + png
}
let icon = Data("icns".utf8) + lengthBytes(8 + chunks.count) + chunks
try icon.write(to: URL(fileURLWithPath: "Resources/AppIcon.icns"), options: .atomic)
