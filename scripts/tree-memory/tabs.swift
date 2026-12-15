// swift scripts/tree-memory/tabs.swift [APP] [FILE | --small [DIR] | --tabs FILE... | --read FILE]
// Samples go to stdout. Only timing and lifecycle markers go to stderr.
import Foundation

func run() throws -> Int32 {
    let args = CommandLine.arguments
    let app = args.count > 1 ? args[1] : "build/Build/Products/Release/Modest.app"
    let mode = args.count > 2 ? args[2] : ""
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: dir) }
    func copy(_ path: String, _ i: Int) throws -> URL {
        let src = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard try src.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let dest = dir.appendingPathComponent("sample-\(i)").appendingPathExtension(src.pathExtension)
        try fm.copyItem(at: src, to: dest)
        return dest
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: app + "/Contents/MacOS/Modest")
    var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("MODEST_") }
    env["MODEST_STATE"] = dir.appendingPathComponent("state").path
    env["MODEST_DUMP"] = dir.appendingPathComponent("dump").path
    env["MODEST_TRACE"] = "1"
    let trace = dir.appendingPathComponent("trace")
    try Data().write(to: trace)
    let log = try FileHandle(forWritingTo: trace)
    process.standardError = log
    process.standardOutput = FileHandle.nullDevice
    var first: URL?
    var expectedReads = 0
    var expectedTabs = 0
    var timeout = 60.0
    switch mode {
    case "--small" where args.count == 3 || args.count == 4:
        let row = #"  {"item": 17,"flag":true,"text":"abc"}"#
        let text = "[\n" + Array(repeating: row, count: 2400).joined(separator: ",\n") + "\n]\n"
        expectedTabs = 24
        var steps = "wait:1300,"
        for i in 0..<24 {
            let url = dir.appendingPathComponent("\(i).json")
            if args.count == 4 {
                try fm.copyItem(at: URL(fileURLWithPath: args[3]).appendingPathComponent(url.lastPathComponent), to: url)
            } else {
                try text.write(to: url, atomically: true, encoding: .utf8)
            }
            if i == 0 { first = url } else { steps += "open:\(url.path),wait:180," }
        }
        env["MODEST_DO"] = steps + "wait:4200,tab:1,wait:1100"
    case "--tabs" where args.count > 3:
        let home = dir.appendingPathComponent("sample.swift")
        try "let active = true\n".write(to: home, atomically: true, encoding: .utf8)
        first = home
        var steps = "wait:2200,"
        for (i, path) in args.dropFirst(3).enumerated() {
            let url = try copy(path, i)
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 1 << 20 else { fputs("--tabs requires files larger than 1 MiB\n", stderr); return 2 }
            steps += "open:\(url.path),wait:1150,"
            expectedReads += 1
            timeout += 2
        }
        expectedTabs = expectedReads + 1
        env["MODEST_DO"] = steps + "open:\(home.path),wait:3500,tab:2,wait:2800,tab:1,wait:1600"
    case "--read" where args.count == 4:
        let file = try copy(args[3], 0)
        first = file
        if (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 1 << 20 { expectedReads = 1 }
        env["MODEST_DO"] = "wait:1400,bench-read,closetab,wait:300"
    case _ where mode.hasPrefix("--") || args.count > 3:
        fputs("Expected APP [FILE | --small [DIR] | --tabs FILE... | --read FILE]\n", stderr)
        return 2
    default:
        let file: URL
        if mode.isEmpty {
            file = dir.appendingPathComponent("large.json")
            let row = #"  {"name":"some text with \n escape","value":-12.5e3,"active":true,"other":null}"#
            let count = (28 << 20) / (row.utf8.count + 2)
            let json = "[\n" + String(repeating: row + ",\n", count: count - 1) + row + "\n]\n"
            try json.write(to: file, atomically: true, encoding: .utf8)
        } else { file = try copy(mode, 0) }
        let cycle = "open:\(file.path),wait:6500,closetab,wait:3500,"
        env["MODEST_DO"] = "wait:1400," + cycle + cycle + "wait:300"
        if (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 1 << 20 { expectedReads = 2 }
    }
    // With no initial file, an option value such as YES would be interpreted as a path by Boot.
    if let first { process.arguments = [first.path, "-tabs", "YES", "-softWrap", "NO", "-fullJSONParsing", "NO"] }
    process.environment = env
    try process.run()
    let start = ProcessInfo.processInfo.systemUptime
    print("seconds footprint_MiB peak_MiB")
    while process.isRunning {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(process.processIdentifier, RUSAGE_INFO_V4, $0)
            }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        if result == 0 && info.ri_phys_footprint > 0 {
            print(String(format: "%.2f %.1f %.1f", elapsed, Double(info.ri_phys_footprint) / 1048576,
                         Double(info.ri_lifetime_max_phys_footprint) / 1048576))
        }
        if elapsed > timeout { process.terminate(); fputs("Timed out\n", stderr); return 1 }
        Thread.sleep(forTimeInterval: 0.25)
    }
    try log.close()
    let lines = try String(contentsOf: trace, encoding: .utf8).split(separator: "\n")
    let markers = ["first frame presented", "whole file read,", "tab suspended", "tab resumed"]
    var reads = 0, measured = false
    for line in lines {
        if line.contains(" ms  whole file read,") { reads += 1 }
        if line.hasPrefix("bench -read frame:"), reads < expectedReads {
            fputs("Benchmark started before the file was ready\n", stderr)
            return 1
        }
        if line.hasPrefix("bench -read search:") { measured = true }
        if line.hasPrefix("bench -read ") || markers.contains(where: { line.contains(" ms  " + $0) }) {
            fputs(String(line) + "\n", stderr)
        }
    }
    if expectedTabs > 0 {
        let dump = try String(contentsOf: dir.appendingPathComponent("dump"), encoding: .utf8)
        guard let tabs = dump.split(separator: "\n").first(where: { $0.hasPrefix("@tabs ") }),
              tabs.components(separatedBy: " | ").count == expectedTabs else {
            fputs("Unexpected number of open tabs\n", stderr)
            return 1
        }
    }
    guard reads >= expectedReads, mode != "--read" || measured else {
        fputs("Missing load or benchmark markers\n", stderr)
        return 1
    }
    return process.terminationStatus
}
exit(try run())
