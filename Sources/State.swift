import Foundation
import Synchronization

/// What Modest remembers between launches: the files and folders opened lately, where the caret was in
/// each file, and what was open last — kept as JSON in ~/Library/Application Support/Modest/state.json.
struct State: Codable {
    static let fileHistoryLimit = 50
    static let folderHistoryLimit = 15

    struct File: Codable {
        var path: String
        var line = 0, column = 0, top = 0   // the caret, and the first line on screen
    }

    var files = [File]()       // most recent first
    var folders = [String]()
    var lastFile: String?, lastFolder: String?
    var tabs: [String]?        // the files open in tabs, left to right
    var scopes: [String]?      // folders kept to come back to (Scopes over the sidebar), in the order they were added

    /// Debug runs (snapshots, dumps, traces) neither read nor write the real state, unless given a file of their own.
    private static let location: URL? = {
        let env = ProcessInfo.processInfo.environment
        if let path = env["MODEST_STATE"] { return URL(fileURLWithPath: path) }
        if env["MODEST_DUMP"] != nil || env["MODEST_SNAPSHOT"] != nil || env["MODEST_TRACE"] != nil || env["MODEST_SETTINGS"] != nil { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Modest/state.json")
    }()

    @MainActor static var shared = initial

    static let initial: State = {
        guard let location, let data = try? Data(contentsOf: location), let state = try? JSONDecoder().decode(State.self, from: data) else { return State() }
        return state
    }()

    // A burst of tab switches needs only its last snapshot. Keep the disk write
    // serialized with the final flush so an older snapshot cannot win on exit.
    private static let writer = DispatchQueue(label: "modest.state", qos: .utility)
    private static let pending = Mutex<State?>(nil)

    func save() {
        guard Self.location != nil else { return }
        let schedule = Self.pending.withLock { pending in
            let first = pending == nil
            pending = self
            return first
        }
        if schedule {
            Self.writer.asyncAfter(deadline: .now() + 0.1) { Self.writePending() }
        }
    }

    static func flush() { writer.sync { writePending() } }

    private static func writePending() {
        guard let location, let snapshot = pending.withLock({ $0.take() }) else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: location, options: .atomic)
    }

    func place(of path: String) -> File? { files.first { $0.path == path } }

    /// The file was opened, or left at this place: it goes to the front of the list.
    mutating func note(file path: String, line: Int? = nil, column: Int = 0, top: Int = 0) {
        var entry = place(of: path) ?? File(path: path)
        if let line { (entry.line, entry.column, entry.top) = (line, column, top) }
        files.removeAll { $0.path == path }
        files.insert(entry, at: 0)
        if files.count > Self.fileHistoryLimit { files.removeLast(files.count - Self.fileHistoryLimit) }
    }

    /// Makes the folder a scope, or takes it out of them.
    mutating func toggleScope(_ path: String) {
        var all = scopes ?? []
        if let i = all.firstIndex(of: path) { all.remove(at: i) } else { all.append(path) }
        scopes = all.isEmpty ? nil : all
    }

    mutating func note(folder path: String) {
        folders.removeAll { $0 == path }
        folders.insert(path, at: 0)
        if folders.count > Self.folderHistoryLimit { folders.removeLast(folders.count - Self.folderHistoryLimit) }
        lastFolder = path
    }
}
