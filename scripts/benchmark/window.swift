import AppKit
import CoreGraphics

// Start the clock after the watcher is ready. Only a window owned by the
// process launched below can satisfy the test.
var args = Array(CommandLine.arguments.dropFirst())
let reportBoth = args.first == "--first-window"
if reportBoth { args.removeFirst() }
if args == ["--displays"] {
    print(NSScreen.screens.map { screen in
        let size = screen.frame.size
        return "\(Int(size.width))×\(Int(size.height)) pt @ \(screen.backingScaleFactor)×"
    }.joined(separator: ", "))
    exit(0)
}
guard let binary = args.first, let file = args.last, args.count >= 2 else { exit(2) }
guard CGPreflightScreenCaptureAccess() else {
    fputs("Window titles require Screen Recording access for the calling terminal.\n", stderr)
    exit(2)
}
let process = Process()
process.executableURL = URL(fileURLWithPath: binary)
process.arguments = Array(args.dropFirst())
process.standardOutput = FileHandle.nullDevice
process.standardError = FileHandle.nullDevice
let title = URL(fileURLWithPath: file).lastPathComponent
_ = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
let start = ProcessInfo.processInfo.systemUptime
try process.run()
let pid = process.processIdentifier
var first: Double?
var elapsed: Double?
while process.isRunning && ProcessInfo.processInfo.systemUptime - start < 15 {
    let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                         kCGNullWindowID) as? [[String: Any]] ?? []
    if reportBoth && first == nil && rows.contains(where: {
        guard ($0[kCGWindowOwnerPID as String] as? Int32) == pid,
              ($0[kCGWindowLayer as String] as? Int) == 0,
              let b = $0[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
        return (b["Width"] ?? 0) > 300 && (b["Height"] ?? 0) > 200
    }) { first = (ProcessInfo.processInfo.systemUptime - start) * 1000 }
    if rows.contains(where: {
        ($0[kCGWindowOwnerPID as String] as? Int32) == pid &&
        ($0[kCGWindowLayer as String] as? Int) == 0 &&
        ($0[kCGWindowName as String] as? String)?.contains(title) == true
    }) {
        elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
        break
    }
    usleep(5000)
}
if process.isRunning {
    usleep(300000)
    if process.isRunning { process.terminate() }
    let deadline = ProcessInfo.processInfo.systemUptime + 3
    while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline { usleep(10000) }
    if process.isRunning { kill(pid, SIGKILL) }
}
process.waitUntilExit()
guard let elapsed else {
    fputs("The new process did not show a window titled with the fixture name within 15 s.\n", stderr)
    exit(1)
}
if reportBoth {
    guard let first else { exit(1) }
    print(first, elapsed)
} else {
    print(elapsed)
}
