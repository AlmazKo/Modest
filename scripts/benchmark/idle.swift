// Measure a stopped workload from another process. See scripts/benchmark/README.md.
import AppKit

struct Sample {
    let time = ProcessInfo.processInfo.systemUptime
    let cpu: Double
    let wakeups: UInt64
    let switches, threads, running: Int32
    let memory: Double
    let reads, writes: UInt64

    init(_ pid: pid_t) throws {
        var info = rusage_info_v4()
        var task = proc_taskinfo()
        let size = Int32(MemoryLayout.size(ofValue: task))
        let status = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard status == 0, proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size else {
            throw POSIXError(.ESRCH)
        }
        var tb = mach_timebase_info()
        mach_timebase_info(&tb)
        cpu = Double(info.ri_user_time + info.ri_system_time) * Double(tb.numer) / Double(tb.denom) / 1e9
        wakeups = info.ri_interrupt_wkups
        switches = task.pti_csw
        threads = task.pti_threadnum
        running = task.pti_numrunning
        memory = Double(info.ri_phys_footprint) / 1048576
        reads = info.ri_diskio_bytesread
        writes = info.ri_diskio_byteswritten
    }
}

func pause(_ seconds: Double) {
    let end = Date(timeIntervalSinceNow: seconds)
    while let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
        NSApp.sendEvent(event)
        if Date() >= end { break }
    }
}

func run(_ scenario: String, _ binary: URL, _ fixtures: URL, _ duration: Int) throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: dir) }
    let trace = dir.appendingPathComponent("trace")
    let dump = dir.appendingPathComponent("dump")
    let notes = dir.appendingPathComponent("notes.txt")
    let config = dir.appendingPathComponent("config.json")
    for url in [notes, config] { try fm.copyItem(at: fixtures.appendingPathComponent(url.lastPathComponent), to: url) }
    var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("MODEST_") }
    env["MODEST_STATE"] = dir.appendingPathComponent("state").path
    env["MODEST_DUMP"] = dump.path
    env["MODEST_TRACE"] = "1"
    env["MODEST_HOLD"] = "1"
    if scenario == "two" { env["MODEST_DO"] = "open:\(config.path)" }
    try Data().write(to: trace)
    let process = Process()
    process.executableURL = binary
    process.currentDirectoryURL = dir
    if scenario != "empty" {
        process.arguments = [(scenario == "two" ? notes : config).path, "-tabs", "YES"]
    }
    process.environment = env
    let log = try FileHandle(forWritingTo: trace)
    defer { try? log.close() }
    process.standardError = log
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    defer {
        if process.isRunning { process.terminate(); process.waitUntilExit() }
    }
    let pid = process.processIdentifier
    pause(1.5)
    guard let app = NSRunningApplication(processIdentifier: pid) else { throw POSIXError(.ESRCH) }
    if !backgroundOnly && !app.isActive {
        NSApp.activate()
        pause(0.5)
        NSApp.yieldActivation(to: app)
        app.activate(from: .current, options: [])
    }
    pause(5)
    if scenario != "empty" {
        let text = try String(contentsOf: dump, encoding: .utf8)
        guard let tabs = text.split(separator: "\n").first(where: { $0.hasPrefix("@tabs ") }),
              tabs.components(separatedBy: " | ").count == (scenario == "two" ? 2 : 1) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
    func frames() throws -> Int {
        try String(contentsOf: trace, encoding: .utf8).components(separatedBy: " ms  frame,").count - 1
    }
    func measure(_ state: String) throws {
        let initial = try frames()
        func checkState() throws {
            if app.isActive != (state == "foreground") || app.isHidden != (state == "hidden") {
                fputs("Unexpected focus in \(scenario) / \(state)\n", stderr)
                throw CocoaError(.userCancelled)
            }
        }
        try checkState()
        var samples = [try Sample(pid)]
        for _ in 0..<duration {
            pause(1)
            try checkState()
            samples.append(try Sample(pid))
        }
        let a = samples.first!, b = samples.last!, elapsed = b.time - a.time
        let cpu = 100 * (b.cpu - a.cpu) / elapsed
        let wake = Double(b.wakeups - a.wakeups) / elapsed
        let switches = Double(b.switches - a.switches) / elapsed
        let counts = samples.map(\.threads)
        let memory = samples.map(\.memory).sorted()[samples.count / 2]
        let active = samples.filter { $0.running > 0 }.count
        let draws = try frames() - initial
        print(String(format: "%@,%@,%d,%d,%.2f,%.4f,%.2f,%.2f,%d,%d,%d,%.2f,%d,%llu,%llu",
                     scenario, state, app.isActive ? 1 : 0, app.isHidden ? 1 : 0, elapsed, cpu, wake, switches,
                     counts.min()!, counts.max()!, active, memory, draws, b.reads - a.reads, b.writes - a.writes))
        fflush(stdout)
    }
    if !backgroundOnly {
        try measure("foreground")
        if foregroundOnly { return }
        NSApp.activate()
        pause(3)
    }
    try measure("background")
    app.hide()
    pause(1.5)
    try measure("hidden")
}

let backgroundOnly = CommandLine.arguments.contains("--background-only")
let foregroundOnly = CommandLine.arguments.contains("--foreground-only")
let args = CommandLine.arguments.filter { $0 != "--background-only" && $0 != "--foreground-only" }
let tests = ["one", "two", "empty"]
let duration = args.count > 3 ? Int(args[3]) : 10
guard !(foregroundOnly && backgroundOnly), (3...5).contains(args.count), let duration, duration > 0, args.count < 5 || tests.contains(args[4]) else {
    fputs("Usage: idle APP STARTUP_FIXTURES [SECONDS] [one|two|empty] [--background-only|--foreground-only]\n", stderr)
    exit(2)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
let binary = URL(fileURLWithPath: args[1]).appendingPathComponent("Contents/MacOS/Modest")
let fixtures = URL(fileURLWithPath: args[2])
print("scenario,state,active,hidden,seconds,cpu_percent,interrupt_wakeups_s,switches_s,min_threads,max_threads,running_samples,footprint_MiB,frames,disk_read_B,disk_write_B")
do {
    for test in args.count > 4 ? [args[4]] : tests {
        try run(test, binary, fixtures, duration)
    }
} catch {
    fputs("Idle run failed: \(error)\n", stderr)
    exit(1)
}
