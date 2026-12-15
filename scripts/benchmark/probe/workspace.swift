import AppKit
import Darwin
let args = CommandLine.arguments
guard args.count == 4, let runs = Int(args[3]), runs > 0 else { fatalError("Usage: workspace PROBE.app NEW_FIXTURE_DIR RUNS") }
let app = URL(fileURLWithPath: args[1])
let dir = URL(fileURLWithPath: args[2])
let id = "app.modest.startup-probe"
guard Bundle(url: app)?.bundleIdentifier == id,
      NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
    fatalError("Expected the dedicated, stopped benchmark probe")
}
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
let ws = NSWorkspace.shared
let log = dir.appendingPathComponent("trace")
let a = dir.appendingPathComponent("notes.txt"), b = dir.appendingPathComponent("config.json")
try String(repeating: "A short note for a launch measurement.\n", count: 41).write(to: a, atomically: true, encoding: .utf8)
try ("{\n"+(0..<56).map { "  \"entry\($0)\": \($0)" }.joined(separator:",\n")+"\n}\n").write(to:b,atomically:true,encoding:.utf8)
func tick() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002)) }
let writer = FileHandle.standardOutput
for i in -1..<runs {
    try Data().write(to:log)
    let state = dir.appendingPathComponent("state")
    try? FileManager.default.removeItem(at:state)
    var target:NSRunningApplication?
    let pair = i % 2 == 0 ? [(a,42),(b,59)] : [(b,59),(a,42)]
    for (idx,item) in pair.enumerated() {
        let (file,n)=item
        let c = NSWorkspace.OpenConfiguration()
        c.createsNewApplicationInstance = false
        if idx == 0 { c.environment = ["TIMING_FILE":log.path,"OPEN_TIMING":"1","MODEST_STATE":state.path] }
        if idx == 0 && ProcessInfo.processInfo.environment["PASS_PATH"] != nil { c.arguments = [file.path] }
        target = nil
        let start=ProcessInfo.processInfo.systemUptime
        ws.open([file],withApplicationAt:app,configuration:c) { opened,err in
            if let err { fputs("\(err)\n",stderr);exit(1) }
            guard opened?.bundleURL?.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path else { fatalError("Unexpected application") }
            target=opened
        }
        var ms:Double?
        while ProcessInfo.processInfo.systemUptime-start<30 {
            tick()
            let data=(try? String(contentsOf:log,encoding:.utf8)) ?? ""
            if let row=data.split(separator:"\n").first(where: {$0.hasPrefix("paint\(n) ")}),let stamp=Double(row.split(separator:" ").last!),target != nil {ms=(stamp-start)*1000;break}
        }
        guard let ms else { fatalError("Missing frame") }
        let entries = ((try? String(contentsOf:log,encoding:.utf8)) ?? "").split(separator:"\n")
        let row: [String:Any] = ["run":i,"case":idx == 0 ? "launch":"running","file":file.lastPathComponent,"start":start,"ms":ms,"events":entries.map(String.init)]
        writer.write(try JSONSerialization.data(withJSONObject:row)); writer.write(Data([10]))
        Thread.sleep(forTimeInterval:0.3)
    }
    guard let target else {exit(1)}
    kill(target.processIdentifier,SIGTERM)
    let deadline = Date(timeIntervalSinceNow: 5)
    while !target.isTerminated && Date() < deadline {tick()}
    guard target.isTerminated else { fatalError("Probe did not exit") }
}
