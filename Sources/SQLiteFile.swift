import Foundation
import SQLite3

/// A read-only source. Each background job owns its connection and statements.
/// A WAL reader can create sidecars, so keep its database and log in a private snapshot.
final class SQLiteFile: Sendable {
    static let extensions = ["db", "sqlite", "sqlite3", "db3", "sqlitedb", "s3db", "gpkg", "mbtiles"]
    static func matches(_ data: Data) -> Bool { data.starts(with: "SQLite format 3\0".utf8) }

    static func recognizes(_ url: URL) -> Bool {
        // An extensionless database must not go through the large-text loader either.
        guard extensions.contains(url.pathExtension.lowercased()) ||
                ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) >= DocumentFile.indexedSize else { return false }
        return DocumentFile.prefix(url, count: 16).map(matches) == true
    }

    private let path: URL
    private let canonicalPath: String
    private let temporary: URL?
    private let original: Stamp

    private let queryTimeout: Duration

    init(_ url: URL, queryTimeout: Duration = .seconds(15)) throws {
        self.queryTimeout = queryTimeout
        let file = url.resolvingSymlinksInPath()
        guard let main = Stamp(file), let header = DocumentFile.prefix(file, count: 100),
              header.count == 100, Self.matches(header), Stamp(file) == main else {
            throw Failure(String(localized: .databaseInvalid))
        }
        let wal = URL(fileURLWithPath: file.path + "-wal")
        let log = Stamp(wal)
        if header[18] == 2 || header[19] == 2 || log != nil {
            guard main.byteCount <= (8 << 30) - (log?.byteCount ?? 0) else { throw Failure(String(localized: .databaseTooLarge)) }
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let copy = dir.appendingPathComponent("snapshot.sqlite")
            do {
                try fm.copyItem(at: file, to: copy)
                try Task.checkCancellation()
                if log != nil {
                    guard try wal.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                          wal.resolvingSymlinksInPath() == wal else { throw Failure(String(localized: .databaseInvalid)) }
                    let copiedLog = dir.appendingPathComponent("snapshot.sqlite-wal")
                    try fm.copyItem(at: wal, to: copiedLog)
                    guard try copiedLog.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
                          Stamp(copiedLog)?.byteCount == log?.byteCount else { throw Failure(String(localized: .databaseChanged)) }
                }
                guard main == Stamp(file), log == Stamp(wal), Stamp(copy)?.byteCount == main.byteCount,
                      try copy.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw Failure(String(localized: .databaseChanged)) }
            } catch {
                try? fm.removeItem(at: dir)
                throw error
            }
            temporary = dir
            path = copy
        } else {
            temporary = nil
            path = file
        }
        guard let canonical = DocumentFile.canonical(path.path), let snapshot = Stamp(path),
              temporary != nil || snapshot == main else {
            if let temporary { try? FileManager.default.removeItem(at: temporary) }
            throw Failure(String(localized: .databaseChanged))
        }
        original = snapshot
        canonicalPath = canonical
    }

    deinit { if let temporary { try? FileManager.default.removeItem(at: temporary) } }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    struct Table: Sendable {
        let name: String
        let view: Bool
    }

    struct Column: Sendable {
        let name, type: String
    }

    struct Value: Sendable {
        let text: String
        var content: GridContent = .plain
        var blob: Data?
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32, limit: Int = 4096) -> String {
        guard let bytes = sqlite3_column_text(statement, column) else { return "" }
        let count = Int(sqlite3_column_bytes(statement, column))
        let string = String(decoding: UnsafeBufferPointer(start: bytes, count: min(limit, count)), as: UTF8.self)
        return count > limit ? string + "…" : string
    }

    private final class Budget {
        let deadline: ContinuousClock.Instant
        init(_ timeout: Duration) { deadline = .now + timeout }
    }

    private func scan(_ sql: String, bind: String? = nil, row: (OpaquePointer) throws -> Void) throws {
        try Task.checkCancellation()
        guard original == Stamp(path), original == Stamp(URL(fileURLWithPath: canonicalPath)) else { throw Failure(String(localized: .databaseChanged)) }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(canonicalPath, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_PRIVATECACHE | SQLITE_OPEN_NOFOLLOW, nil)
        defer { sqlite3_close(handle) }
        guard rc == SQLITE_OK, let db = handle, sqlite3_db_readonly(db, "main") == 1 else {
            throw Failure(String(localized: .databaseInvalid))
        }
        func failure() -> Failure { Failure(String(cString: sqlite3_errmsg(db))) }
        let budget = Budget(queryTimeout)
        sqlite3_progress_handler(db, 2000, { context in
            guard let context else { return 1 }
            let budget = Unmanaged<Budget>.fromOpaque(context).takeUnretainedValue()
            return Task.isCancelled || ContinuousClock.now >= budget.deadline ? 1 : 0
        }, Unmanaged.passUnretained(budget).toOpaque())
        defer {
            sqlite3_progress_handler(db, 0, nil, nil)
            withExtendedLifetime(budget) {}
        }
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 64 << 20)
        guard sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;", nil, nil, nil) == SQLITE_OK else { throw failure() }
        var pointer: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &pointer, nil) == SQLITE_OK, let statement = pointer else { throw failure() }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_stmt_readonly(statement) != 0 else { throw Failure(String(localized: .databaseInvalid)) }
        guard sqlite3_bind_parameter_count(statement) == (bind == nil ? 0 : 1) else {
            throw Failure(String(localized: .databaseInvalidWhere))
        }
        if let bind {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(statement, 1, bind, -1, transient) == SQLITE_OK else { throw failure() }
        }
        while true {
            try Task.checkCancellation()
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try row(statement)
            case SQLITE_DONE:
                guard original == Stamp(path), original == Stamp(URL(fileURLWithPath: canonicalPath)) else { throw Failure(String(localized: .databaseChanged)) }
                return
            default: throw failure()
            }
        }
    }

    func tables() throws -> [Table] {
        var result = [Table]()
        try scan("""
            SELECT name, type FROM pragma_table_list
            WHERE schema = 'main' AND type IN ('table', 'view', 'virtual') AND name NOT GLOB 'sqlite_*'
            ORDER BY type = 'view', name COLLATE NOCASE
            """) { statement in
            result.append(Table(name: Self.text(statement, 0), view: Self.text(statement, 1) == "view"))
        }
        return result
    }

    func columns(_ table: String) throws -> [Column] {
        var result = [Column]()
        try scan("""
            SELECT name, type FROM pragma_table_xinfo(?1, 'main')
            WHERE hidden != 1 ORDER BY cid
            """, bind: table) { s in
            result.append(Column(name: Self.text(s, 0), type: Self.text(s, 1)))
        }
        guard !result.isEmpty else { throw Failure(String(localized: .databaseChanged)) }
        return result
    }

    func schemaSQL(_ table: String) throws -> String? {
        var sql: String?
        try scan("""
            SELECT sql FROM main.sqlite_schema
            WHERE name = ?1 AND type IN ('table', 'view') AND sql IS NOT NULL
            """, bind: table) { s in
            sql = Self.text(s, 0, limit: Int.max)
        }
        return sql
    }

    private func select(_ query: Query, _ columns: [Column], rows: Range<Int>?, visit: (OpaquePointer) throws -> Void) throws {
        let statement = try query.statement(columns, rows.map(Query.Selection.rows) ?? .count)
        try scan(statement, row: visit)
    }

    func count(_ query: Query, _ columns: [Column]) throws -> Int {
        var count = 0
        try select(query, columns, rows: nil) { count = Int(sqlite3_column_int64($0, 0)) }
        return count
    }

    private static func value(_ s: OpaquePointer, _ c: Int, full: Bool, includeBlob: Bool = false) throws -> Value {
        let index = Int32(c), type = sqlite3_column_type(s, index)
        switch type {
        case SQLITE_NULL: return Value(text: "NULL", content: .null)
        case SQLITE_BLOB:
            let bytes = Int(sqlite3_column_bytes(s, index))
            var value = Value(text: "BLOB · " + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file), content: .blob)
            if includeBlob, bytes > 16 << 20 { throw Failure(String(localized: .databaseTooLarge)) }
            if includeBlob, let p = sqlite3_column_blob(s, index) { value.blob = Data(bytes: p, count: bytes) }
            return value
        default:
            if full && sqlite3_column_bytes(s, index) > 4 << 20 { throw Failure(String(localized: .databaseTooLarge)) }
            let limit = full ? 4 << 20 : 320
            let string = text(s, index, limit: limit)
            if !full, type == SQLITE_TEXT, let syntax = SnippetSyntax(cell: string) {
                let kinds = syntax.kinds(string, truncated: sqlite3_column_bytes(s, index) > limit)
                return Value(text: string, content: .syntax(kinds))
            }
            return Value(text: string)
        }
    }

    func page(_ query: Query, _ columns: [Column], _ rows: Range<Int>) throws -> [[Value]] {
        var result = [[Value]]()
        try select(query, columns, rows: rows) { statement in
            guard sqlite3_column_count(statement) == columns.count else { throw Failure(String(localized: .databaseChanged)) }
            result.append(try columns.indices.map { try Self.value(statement, $0, full: false) })
        }
        return result
    }

    func value(_ query: Query, _ columns: [Column], at cell: GridCell) throws -> Value {
        var result: Value?
        try select(query, columns, rows: cell.row..<(cell.row + 1)) { statement in
            result = try Self.value(statement, cell.column, full: true, includeBlob: true)
        }
        guard let result else { throw Failure(String(localized: .databaseChanged)) }
        return result
    }

    func copy(_ query: Query, _ columns: [Column], rows: ClosedRange<Int>, fields: some Collection<Int>) throws -> String {
        guard !fields.isEmpty, rows.count <= 100_000 / fields.count else { throw Failure(String(localized: .databaseTooLarge)) }
        var result = "", first = true
        try select(query, columns, rows: rows.lowerBound..<(rows.upperBound + 1)) { statement in
            if !first { result += "\n" }
            first = false
            for (i, c) in fields.enumerated() {
                if i > 0 { result += "\t" }
                let value = try Self.value(statement, c, full: true)
                result += Delimited.clipboard.written(value.text) ?? value.text
                if result.utf8.count > 16 << 20 { throw Failure(String(localized: .databaseTooLarge)) }
            }
        }
        return result
    }
}
