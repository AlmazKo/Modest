// Sample the launched editor until its named document has had one second of low CPU activity.
import CoreGraphics
import Darwin
import Foundation

func now() -> Double {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
}

struct Usage { var cpu: Double; var footprint: UInt64 }

func usage(_ pid: pid_t) -> Usage? {
    var ri = rusage_info_v4()
    let r = withUnsafeMutablePointer(to: &ri) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
        }
    }
    if r != 0 { return nil }
    var tb = mach_timebase_info()
    mach_timebase_info(&tb)
    let ns = Double(ri.ri_user_time + ri.ri_system_time) * Double(tb.numer) / Double(tb.denom)
    return Usage(cpu: ns / 1e9, footprint: ri.ri_phys_footprint)
}

// The process and all its descendants.
func tree(_ pid: pid_t) -> [pid_t] {
    var out = [pid]
    var buf = [pid_t](repeating: 0, count: 256)
    let n = proc_listchildpids(pid, &buf, Int32(buf.count * MemoryLayout<pid_t>.size))
    if n > 0 {
        for c in buf.prefix(Int(n)) where c > 0 { out += tree(c) }
    }
    return out
}

func total(_ pid: pid_t) -> Usage {
    var u = Usage(cpu: 0, footprint: 0)
    for p in tree(pid) {
        if let x = usage(p) { u.cpu += x.cpu; u.footprint += x.footprint }
    }
    return u
}

import AppKit
let args = CommandLine.arguments
if args[1] == "textedit" {
    let conf = NSWorkspace.OpenConfiguration()
    conf.createsNewApplicationInstance = true
    conf.activates = false
    conf.addsToRecentItems = false
    conf.arguments = ["-ApplePersistenceIgnoreState", "YES"]
    NSWorkspace.shared.open([URL(fileURLWithPath: args[2])], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: conf) { app, _ in
        if let app { print(app.processIdentifier); exit(0) }
        exit(1)
    }
    RunLoop.main.run()
}
let pid = Int32(args[1])!

let target = args[2]
let stem = (target as NSString).deletingPathExtension
let start = Double(args[3])!
var titleAt: Double?
var peak: UInt64 = 0
var previous = total(pid)
var previousAt = start
var busy = start
while now() - start < 45 && kill(pid, 0) == 0 {
    let t = now()
    let current = total(pid)
    peak = max(peak, current.footprint)
    if titleAt == nil {
        let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String:Any]] ?? []
        for w in windows where w[kCGWindowOwnerPID as String] as? Int32 == pid && w[kCGWindowLayer as String] as? Int == 0 {
            let title = w[kCGWindowName as String] as? String ?? ""
            if title.contains(target) || title == stem { titleAt = t }
        }
    }
    if t - previousAt >= 0.1 {
        if current.cpu - previous.cpu > (t - previousAt) * 0.1 { busy = t }
        previous = current
        previousAt = t
    }
    if let title = titleAt, t - max(title, busy) >= 1 {
        print(title - start, t - start, current.cpu, Double(current.footprint)/1048576, Double(peak)/1048576)
        exit(0)
    }
    usleep(10000)
}
print(titleAt == nil ? "document title unobserved" : "idle timeout")
exit(1)
