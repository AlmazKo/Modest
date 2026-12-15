// Run each mode in a fresh process. See scripts/benchmark/README.md.
import Foundation

@main
struct MappingBenchmark {
    // Retain the former APFS path for comparison. Fail if cloning is unavailable.
    static func mapped(_ url: URL) throws -> Data {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let copy = dir.appendingPathComponent("snapshot")
        guard clonefile(url.path, copy.path, 0) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return try Data(contentsOf: copy, options: .alwaysMapped)
    }

    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3, ["map", "read"].contains(args[1]) else {
            fputs("Usage: mapping map|read FILE\n", stderr)
            exit(2)
        }
        let url = URL(fileURLWithPath: args[2])
        let start = ProcessInfo.processInfo.systemUptime
        let data = try args[1] == "map" ? mapped(url) : DocumentFile.read(url)
        let read = ProcessInfo.processInfo.systemUptime
        let buffer = TextBuffer(data: data, index: true)
        precondition(buffer.lines.indexed)
        let done = ProcessInfo.processInfo.systemUptime
        withExtendedLifetime((data, buffer)) {
            var info = rusage_info_v4()
            let rc = withUnsafeMutablePointer(to: &info) { p in
                p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
                }
            }
            precondition(rc == 0)
            print(args[1], buffer.lines.count, Int((read - start) * 1000), Int((done - start) * 1000),
                  Double(info.ri_phys_footprint) / 1048576, Double(info.ri_resident_size) / 1048576, separator: ",")
        }
    }
}
