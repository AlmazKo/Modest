// Measure one partition count per process to isolate lifetime high-water marks.
import Foundation

@main
struct IndexCost {
    static func usage() -> (cpu: Double, footprint: UInt64, peak: UInt64) {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        precondition(status == 0)
        var r = rusage()
        precondition(getrusage(RUSAGE_SELF, &r) == 0)
        let cpu = Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) * 1000
            + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1000
        return (cpu, info.ri_phys_footprint, info.ri_lifetime_max_phys_footprint)
    }

    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3, let count = Int(args[2]), (0...128).contains(count) else {
            fputs("Usage: index-cost FILE PARTITIONS (0 for default)\n", stderr)
            exit(2)
        }
        let bytes = try DocumentFile.read(URL(fileURLWithPath: args[1]))
        let bom = bytes.starts(with: [0xef, 0xbb, 0xbf])
        var crlf = false
        let before = usage()
        let t = DispatchTime.now().uptimeNanoseconds
        guard let lines = TextLines(indexing: bytes, bom: bom, crlf: &crlf, partitions: count == 0 ? nil : count) else {
            fputs("Expected valid indexed UTF-8 input\n", stderr)
            exit(1)
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
        let after = usage()
        let peak = Double(after.peak - before.footprint) / 1048576
        print("\(bytes.count),\(count),\(ms),\(after.cpu - before.cpu),\(peak),\(lines.count),\(lines.unitCount)")
    }
}
