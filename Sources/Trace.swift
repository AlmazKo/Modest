import Foundation

/// MODEST_TRACE=1 prints milliseconds since process start at each launch step; =exit also quits after the first frame.
enum Trace {
    static let mode = ProcessInfo.processInfo.environment["MODEST_TRACE"]
    private static let start: Double = {
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &kp, &size, nil, 0)
        let tv = kp.kp_proc.p_starttime
        return Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6
    }()

    // Explicit MODEST_DO checkpoints, outside the timed rendering and search loops.
    @MainActor static func sample(_ editor: EditorView, open: Bool) {
        guard mode != nil else { return }
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        guard status == 0 else { return }
        if mode == "metal" { mark("metal allocated \(GPU.device.currentAllocatedSize)") }
        let lines = editor.buffer.lines
        let limit = lines.byteCount.map { TextLines.partitionCount(for: $0) } ?? 0
        let state = editor.isLoading ? "loading" : (open ? "open" : "closed")
        mark("profile \(state) \(editor.highlighter.traceMode) \(limit) \(lines.count) "
             + "\(info.ri_phys_footprint) \(info.ri_lifetime_max_phys_footprint)")
    }

    static func mark(_ label: String) {
        guard mode != nil else { return }
        var now = timeval()
        gettimeofday(&now, nil)
        let ms = (Double(now.tv_sec) + Double(now.tv_usec) / 1e6 - start) * 1000
        FileHandle.standardError.write(String(format: "%7.1f ms  %@\n", ms, label).data(using: .utf8)!)
    }
}
