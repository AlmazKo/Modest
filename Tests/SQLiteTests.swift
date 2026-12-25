import SQLite3
import XCTest
@testable import Modest

final class SQLiteTests: XCTestCase {
    private func fixture(_ sql: String, check: (URL, OpaquePointer) throws -> Void) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("records.DB")
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let writer = try XCTUnwrap(handle)
        defer { sqlite3_close(writer) }
        XCTAssertEqual(sqlite3_exec(writer, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(writer)))
        try check(url, writer)
    }

    func testExpiredQueryIsInterruptedWithoutChangingTheDatabase() throws {
        try fixture("""
            CREATE TABLE numbers(n INTEGER);
            WITH RECURSIVE seq(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM seq WHERE n<4000)
            INSERT INTO numbers SELECT n FROM seq;
            """) { url, _ in
            let normal = try SQLiteFile(url)
            let expired = try SQLiteFile(url, queryTimeout: .zero)
            let columns = try normal.columns("numbers")
            var query = SQLiteFile.Query(table: "numbers")
            query.predicate = "n > 0"
            XCTAssertThrowsError(try expired.count(query, columns)) { error in
                XCTAssertEqual(error.localizedDescription, String(cString: sqlite3_errstr(SQLITE_INTERRUPT)))
            }
            XCTAssertEqual(try normal.count(query, columns), 4000)
        }
    }

    func testSnapshotBudgetCountsTheDatabaseAndWALTogether() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("test.sqlite")
        let wal = dir.appendingPathComponent("test.sqlite-wal")
        var header = Data("SQLite format 3\0".utf8)
        header.count = 100
        header[18] = 2
        try header.write(to: file)
        try Data().write(to: wal)
        let handle = try FileHandle(forWritingTo: wal)
        try handle.truncate(atOffset: (8 << 30) - 99)
        try handle.close()
        XCTAssertThrowsError(try SQLiteFile(file)) { error in
            XCTAssertEqual(error.localizedDescription, String(localized: .databaseTooLarge))
        }
    }

    func testQuotedNamesViewsAndWhere() throws {
        try fixture("""
            CREATE TABLE "daily ""report" ("select" INTEGER PRIMARY KEY, label TEXT NOT NULL DEFAULT 'none', extra BLOB);
            INSERT INTO "daily ""report" VALUES (1,'100%_off',X'00FF'), (2,'100 more',NULL);
            CREATE VIEW empty AS SELECT * FROM "daily ""report" WHERE 0;
            """) { url, _ in
            XCTAssertTrue(SQLiteFile.recognizes(url))
            let before = try Data(contentsOf: url)
            let db = try SQLiteFile(url)
            let list = try db.tables()
            XCTAssertEqual(list.map(\.name), ["daily \"report", "empty"])
            XCTAssertEqual(list.map(\.view), [false, true])
            var query = SQLiteFile.Query(table: list[0].name)
            let columns = try db.columns(query.table)
            XCTAssertEqual(columns.map(\.name), ["select", "label", "extra"])
            XCTAssertEqual(columns.map(\.type), ["INTEGER", "TEXT", "BLOB"])
            query.predicate = #"WHERE "select" = 1 AND label = '100%_off'"#
            XCTAssertEqual(try db.count(query, columns), 1)
            query.predicate = "extra IS NULL OR label LIKE 'abc%'"
            XCTAssertEqual(try db.count(query, columns), 1)
            query.predicate = "label IN ('abc', 'xyz')"
            XCTAssertEqual(try db.count(query, columns), 0)
            query.predicate = ""
            let page = try db.page(query, columns, 0..<3)
            XCTAssertNil(page[0][2].blob)
            XCTAssertEqual(page[1][2].text, "NULL")
            XCTAssertEqual(try db.value(query, columns, at: GridCell(row: 0, column: 2)).blob, Data([0, 255]))
            XCTAssertTrue(try db.page(.init(table: "empty"), db.columns("empty"), 0..<256).isEmpty)
            XCTAssertEqual(try Data(contentsOf: url), before)
        }
    }

    func testSchemaReturnsStoredSQLWithoutTruncationOrReformatting() throws {
        let note = String(repeating: "тест ", count: 1000)
        let table = "CREATE TABLE \"it's data\" (\r\n  id INTEGER PRIMARY KEY, -- \(note)\r\n  value TEXT DEFAULT '✓'\r\n)"
        let view = "CREATE VIEW summary AS SELECT value FROM \"it's data\""
        try fixture(table + ";\n" + view + ";") { url, _ in
            let db = try SQLiteFile(url)
            XCTAssertEqual(try db.schemaSQL("it's data"), table)
            XCTAssertEqual(try db.schemaSQL("summary"), view)
        }
    }

    func testStructureUsesDeclaredTypesInColumnOrder() throws {
        try fixture("""
            CREATE TABLE data(id INTEGER PRIMARY KEY, label VARCHAR(50) UNIQUE, amount DECIMAL(8,2) DEFAULT 1,
                              note, derived TEXT GENERATED ALWAYS AS (upper(label)));
            CREATE INDEX by_amount ON data(amount DESC);
            """) { url, _ in
            let columns = try SQLiteFile(url).columns("data")
            XCTAssertEqual(columns.map(\.name), ["id", "label", "amount", "note", "derived"])
            XCTAssertEqual(columns.map(\.type), ["INTEGER", "VARCHAR(50)", "DECIMAL(8,2)", "", "TEXT"])
        }
    }

    func testPagedSortAndFilterAreGlobal() throws {
        try fixture("""
            CREATE TABLE data(id INTEGER PRIMARY KEY, label TEXT);
            WITH RECURSIVE seq(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM seq WHERE i<100001)
            INSERT INTO data SELECT i, CASE WHEN i%2=0 THEN 'Even' ELSE 'Odd' END FROM seq;
            """) { url, _ in
            let db = try SQLiteFile(url), columns = try db.columns("data")
            var query = SQLiteFile.Query(table: "data", order: [.init(column: 0, ascending: false)])
            let last = try db.page(query, columns, 99999..<100256)
            XCTAssertEqual(last.map { $0[0].text }, ["2", "1"])
            query.predicate = "lower(label) = 'even'"
            XCTAssertEqual(try db.count(query, columns), 50000)
            XCTAssertEqual(try db.copy(query, columns, rows: 255...256, fields: 0...1), "99490\tEven\n99488\tEven")
            XCTAssertThrowsError(try db.copy(query, columns, rows: 0...99999, fields: 0...1))
        }
    }

    func testCopyUsesOnlyVisibleColumnsAcrossPages() throws {
        try fixture("""
            CREATE TABLE data(id INTEGER PRIMARY KEY, hidden TEXT, label TEXT);
            WITH RECURSIVE seq(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM seq WHERE i<257)
            INSERT INTO data SELECT i, 'omitted', 'row ' || i FROM seq;
            """) { url, _ in
            let db = try SQLiteFile(url), columns = try db.columns("data")
            let text = try db.copy(.init(table: "data"), columns, rows: 255...256, fields: [0, 2])
            XCTAssertEqual(text, "256\trow 256\n257\trow 257")
        }
    }

    func testWhereOrderAndExportAgree() throws {
        try fixture("""
            CREATE TABLE "daily ""report" (id INTEGER, "where" TEXT, weight REAL, status TEXT);
            INSERT INTO "daily ""report" VALUES
                (1, 'O''Hare', 3.5, 'Ready'), (2, 'O''Hare', 4, 'Ready'), (3, 'O''Hare', 3, 'Ready'),
                (4, 'O''Hare', 4, 'Done'), (5, 'O''Hare', 2, 'Ready'), (6, 'Other', 4, 'Ready');
            """) { url, writer in
            let db = try SQLiteFile(url)
            var query = SQLiteFile.Query(table: "daily \"report")
            let fields = try db.columns(query.table)
            query.predicate = #" wHeRe "where" = 'O''Hare' AND weight BETWEEN 3 AND 4 AND status LIKE '%ead%'; "#
            query.order = [.init(column: 3), .init(column: 2, ascending: false)]
            XCTAssertEqual(try db.count(query, fields), 3)
            XCTAssertEqual(try db.page(query, fields, 1..<2).first?.first?.text, "1")
            XCTAssertEqual(try db.value(query, fields, at: .init(row: 2, column: 0)).text, "3")
            XCTAssertEqual(try db.copy(query, fields, rows: 0...2, fields: [0]), "2\n1\n3")
            let export = try query.statement(fields, .export(hidden: [1, 2]))
            XCTAssertFalse(export.contains("LIMIT"))
            XCTAssertTrue(export.contains("ORDER BY \"status\" ASC, \"weight\" DESC"))
            var result: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(writer, export, -1, &result, nil), SQLITE_OK)
            let s = try XCTUnwrap(result)
            defer { sqlite3_finalize(s) }
            XCTAssertEqual(sqlite3_stmt_readonly(s), 1)
            XCTAssertEqual(sqlite3_column_count(s), 2)
            var ids = [Int32]()
            while sqlite3_step(s) == SQLITE_ROW { ids.append(sqlite3_column_int(s, 0)) }
            XCTAssertEqual(ids, [2, 1, 3])
        }
    }

    func testGridKeepsOrdinaryNumbersNeutralAndHighlightsJSONPreviews() throws {
        try fixture("""
            CREATE TABLE t(n, missing, bytes, payload);
            INSERT INTO t VALUES (3.25, NULL, X'01', '{"🍏":"ok","count":42,"done":false}'),
                                 (0, 'NULL', NULL, '[1, null, "two"]'),
                                 (1, NULL, NULL, '[draft]'),
                                 (2, NULL, NULL, '{"key":"' || printf('%0500d', 1) || '"}');
            """) { url, _ in
            let db = try SQLiteFile(url), fields = try db.columns("t")
            let rows = try db.page(.init(table: "t"), fields, 0..<4)
            guard case .plain = rows[0][0].content, case .null = rows[0][1].content,
                  case .blob = rows[0][2].content, case .plain = rows[1][1].content,
                  case .plain = rows[2][3].content else { return XCTFail("Unexpected scalar color") }
            guard case .syntax(let tokens) = rows[0][3].content, case .syntax(let array) = rows[1][3].content,
                  case .syntax(let long) = rows[3][3].content else { return XCTFail("Missing JSON syntax") }
            let text = rows[0][3].text as NSString
            XCTAssertEqual(tokens.count, text.length)
            for (part, kind): (String, Kind) in [("🍏", .key), ("ok", .string), ("42", .number), ("false", .keyword)] {
                XCTAssertEqual(tokens[text.range(of: part).location], kind.rawValue)
            }
            XCTAssertEqual(array[4], Kind.keyword.rawValue)
            XCTAssertTrue(rows[3][3].text.hasSuffix("…"))
            XCTAssertEqual(long.count, rows[3][3].text.utf16.count)
            XCTAssertEqual(long[2], Kind.key.rawValue)
            XCTAssertEqual(long.last, Kind.plain.rawValue)
        }
    }

    @MainActor
    func testCellActivationOnlyPreviewsJSONAndLargeText() throws {
        try fixture("""
            CREATE TABLE t(i, f, missing, empty, label, quoted, stmt, markup, bytes, obj, arr, lines, long, wide);
            INSERT INTO t VALUES (9223372036854775807, 3.25, NULL, '', 'Ready', '[draft]', 'SELECT 1',
                '<a/>', X'01', '{"n":1}', '[]', 'a' || char(13,10) || 'b', printf('%0400d', 1), '一二三四五六七八九十一二三四五六七八九');
            """) { url, _ in
            let db = try SQLiteFile(url), fields = try db.columns("t")
            let row = try XCTUnwrap(db.page(.init(table: "t"), fields, 0..<1).first)
            for (i, value) in row.enumerated() {
                XCTAssertEqual(DatabaseView.opensPreview(value), i >= 9, value.text)
            }
            XCTAssertFalse(DatabaseView.opensPreview(.init(text: String(repeating: "a", count: 36))))
            XCTAssertTrue(DatabaseView.opensPreview(.init(text: String(repeating: "a", count: 37))))
        }
    }

    func testGridColoursSQLXMLAndIncompleteJSONWithoutParsing() throws {
        try fixture("""
            CREATE TABLE t(value TEXT);
            INSERT INTO t VALUES ('select max(id) FROM t WHERE n = :item'),
                                 ('<item id="🍏"><!-- note --><![CDATA[x]]>&amp;</item>'),
                                 ('{"unfinished":42, "ok":true'),
                                 ('Select an item'), ('Update available'), ('key: value'), ('[draft]');
            """) { url, _ in
            let db = try SQLiteFile(url), fields = try db.columns("t")
            let rows = try db.page(.init(table: "t"), fields, 0..<7)
            func check(_ row: Int, _ parts: [(String, Kind)]) {
                let cell = rows[row][0]
                guard case .syntax(let kinds) = cell.content else { return XCTFail(cell.text) }
                let text = cell.text as NSString
                XCTAssertEqual(kinds.count, text.length)
                for (part, kind) in parts {
                    let range = text.range(of: part)
                    XCTAssertEqual(Array(kinds[range.location..<NSMaxRange(range)]), Array(repeating: kind.rawValue, count: range.length), part)
                }
            }
            check(0, [("select", .keyword), ("max", .function), ("WHERE", .keyword), (":item", .meta)])
            check(1, [("item", .keyword), ("id", .meta), ("🍏", .string), ("note", .comment), ("CDATA", .string), ("&amp;", .constant)])
            check(2, [("unfinished", .key), ("42", .number), ("true", .keyword)])
            for row in rows.dropFirst(3) {
                guard case .plain = row[0].content else { return XCTFail(row[0].text) }
            }
        }
    }

    func testSQLFragmentUsesHighlightJSWordGroupsAndCallContext() {
        let parts: [(String, Kind)] = [
            ("create  TABLE", .keyword), (" orders(", .plain), ("id ", .plain), ("INTEGER", .builtinType),
            (" ", .plain), ("primary key", .keyword), (", amount ", .plain), ("Double\nPrecision", .builtinType),
            (" ", .plain), ("NOT NULL", .keyword), (", ", .plain), (#""from""date""#, .plain),
            (" ", .plain), ("CHAR", .builtinType), ("(", .plain), ("2", .number), ("));\n", .plain),
            ("SELECT", .keyword), (" count, cast, t.order, t.date, custom(x), ", .plain), ("CoUnT", .function),
            (" (", .plain), ("*", .punct), ("), ", .plain), ("current_timestamp", .function),
            (", ", .plain), ("UNKNOWN", .constant), (" ", .plain), ("FROM", .keyword), (" orders ", .plain),
            ("WHERE", .keyword), (" total ", .plain), ("<=", .punct), (" ", .plain), ("@amount", .meta)
        ]
        let sql = parts.map(\.0).joined()
        let expected = parts.flatMap { Array(repeating: $0.1.rawValue, count: $0.0.utf16.count) }
        XCTAssertEqual(SnippetSyntax.sql.kinds(sql), expected)
    }

    func testSQLFragmentKeepsSQLiteVocabularyAndBindParameters() {
        let sql = "PRAGMA user_version; SELECT json_extract(payload, '$.field'), ifnull(a, ?2) FROM t WHERE b = :name LIMIT $n"
        let kinds = SnippetSyntax.sql.kinds(sql)
        for (part, kind): (String, Kind) in [("PRAGMA", .keyword), ("json_extract", .function), ("$.field", .string),
                                             ("ifnull", .function), ("?2", .meta), (":name", .meta),
                                             ("LIMIT", .keyword), ("$n", .meta)] {
            let range = (sql as NSString).range(of: part)
            XCTAssertTrue(kinds[range.location..<NSMaxRange(range)].allSatisfy { $0 == kind.rawValue }, part)
        }
    }

    func testSQLFragmentEscapesCommentsAndNumbers() {
        let sql = "/* id\r\nfrom */ SELECT [order], 'it''s -- OK', 0xFE, .75e-2 -- end\nWHERE x IS NULL"
        let kinds = SnippetSyntax.sql.kinds(sql)
        for (part, kind): (String, Kind) in [("from", .comment), ("SELECT", .keyword), ("order", .plain),
                                             ("-- OK", .string), ("FE", .number), ("e-2", .number),
                                             ("end", .comment), ("WHERE", .keyword), ("NULL", .keyword)] {
            XCTAssertEqual(kinds[(sql as NSString).range(of: part).location], kind.rawValue, part)
        }
    }

    @MainActor
    func testCellPreviewsKeepOffsetsAndValuesWithoutDocumentGrammars() {
        let editor = EditorView()
        let preview = SnippetPreview(#"{"z":1.00,"z":"a,{\"}","a":[]}"#, syntax: .json)
        XCTAssertEqual(preview.text, #"""
        {
          "z": 1.00,
          "z": "a,{\"}",
          "a": []
        }
        """#)
        editor.loadPreview(preview)
        XCTAssertTrue(editor.readOnly)
        XCTAssertEqual(editor.highlighter.language, .plain)
        XCTAssertEqual(editor.kinds(ofLine: 1)[7], Kind.number.rawValue)
        editor.loadPreview(SnippetPreview("SELECT '🍏' /*\r\nnote */\r\nFROM t", syntax: .sql))
        XCTAssertEqual(editor.kinds(ofLine: 1).first, Kind.comment.rawValue)
        XCTAssertEqual(editor.kinds(ofLine: 2).first, Kind.keyword.rawValue)
        editor.loadPreview(SnippetPreview("<a>\n\n<!-- text -->\n</a>", syntax: .xml))
        XCTAssertTrue(editor.kinds(ofLine: 1).isEmpty)
        XCTAssertEqual(editor.kinds(ofLine: 2).first, Kind.comment.rawValue)
        XCTAssertEqual(editor.kinds(ofLine: 3)[2], Kind.keyword.rawValue)
        editor.load(TextBuffer(string: "text"), language: .plain)
        XCTAssertEqual(editor.kinds(ofLine: 0).first, Kind.plain.rawValue)
    }

    @MainActor
    func testPageSizeMenuChecksOnlyTheCurrentSize() throws {
        try fixture("CREATE TABLE t(id INTEGER)") { url, _ in
            let view = DatabaseView(url: url)
            defer { view.close() }
            let menu = view.pageSizeMenu()
            XCTAssertEqual(menu.items.map(\.tag), [500, 1000, 5000, 10_000, 100_000])
            XCTAssertEqual(menu.items.filter { $0.state == .on }.map(\.tag), [1000])
            menu.performActionForItem(at: 4)
            XCTAssertEqual(view.pageSizeMenu().items.filter { $0.state == .on }.map(\.tag), [100_000])
        }
    }

    @MainActor
    func testReadOnlyGridOmitsMutationCommands() throws {
        try fixture("CREATE TABLE t(id INTEGER, name TEXT)") { url, _ in
            let view = DatabaseView(url: url)
            defer { view.close() }
            let rows = view.rowMenu(), header = view.headerMenu(column: 0)
            XCTAssertNotNil(rows.item(withTitle: String(localized: .actionCopy)))
            XCTAssertNil(rows.item(withTitle: String(localized: .sheetAddRowAbove)))
            XCTAssertNil(rows.item(withTitle: String(localized: .sheetDeleteRows)))
            XCTAssertNil(header.item(withTitle: String(localized: .sheetRenameColumn)))
            XCTAssertNil(header.item(withTitle: String(localized: .sheetDeleteColumn)))
            view.canvas.insertText("unchanged")
            XCTAssertNil(view.canvas.editingCell)
        }
    }

    @MainActor
    func testWhereColoursDuringEditingWithoutMovingTheCaret() throws {
        try fixture("CREATE TABLE t(id INTEGER, name TEXT)") { url, _ in
            let view = DatabaseView(url: url)
            defer { view.close() }
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 300),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = view
            let field = try XCTUnwrap(view.subviews.compactMap { $0 as? NSSearchField }.first)
            field.isEnabled = true
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            let sql = "id > 1 AND name = 'abc'"
            editor.string = sql
            let caret = NSRange(location: 6, length: 0)
            editor.setSelectedRange(caret)
            editor.didChangeText()
            XCTAssertEqual(editor.selectedRange(), caret)
            XCTAssertEqual(editor.string, sql)
            let storage = try XCTUnwrap(editor.textStorage)
            func ink(_ index: Int) -> NSColor? {
                storage.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
            }
            XCTAssertNotNil(ink(7))
            XCTAssertNotEqual(ink(0), ink(7))
            XCTAssertNotEqual(ink(7), ink(19))
            XCTAssertTrue(window.makeFirstResponder(nil))
            XCTAssertEqual(field.stringValue, sql)
        }
    }

    func testWhereAcceptsQuotedPunctuationAndRejectsStatements() throws {
        try fixture("""
            CREATE TABLE data(id INTEGER, [text;)] TEXT, payload TEXT);
            INSERT INTO data VALUES (1, ');--''/*', '{"n":1}'), (2, NULL, '{"n":2}');
            """) { url, _ in
            let db = try SQLiteFile(url), fields = try db.columns("data")
            let original = try Data(contentsOf: url)
            var query = SQLiteFile.Query(table: "data")
            for expression in ["[text;)] = ');--''/*'", "json_extract(payload, '$.n') = 1",
                               "WHERE(id IN (SELECT 1))", "WHERE [text;)] IS NULL;"] {
                query.predicate = expression
                XCTAssertEqual(try db.count(query, fields), 1, expression)
            }
            for expression in ["WHERE", "id =", "id = ?", "id = :id", "id = 1; DELETE FROM data",
                               "1); DROP TABLE data; --", "1) UNION SELECT 1, 2, (3", "1) /*", "1\0;",
                               "1 ORDER BY id", "1 LIMIT 2", "id = 'broken", "SELECT 1", "SELECT * FROM data"] {
                query.predicate = expression
                XCTAssertThrowsError(try db.page(query, fields, 0..<1), expression)
                XCTAssertThrowsError(try db.count(query, fields), expression)
            }
            XCTAssertEqual(try Data(contentsOf: url), original)
        }
    }

    func testMultiSortCycle() {
        var order = [GridSort]()
        order.cycle(column: 0, extending: false)
        order.cycle(column: 1, extending: true)
        order.cycle(column: 0, extending: true)
        XCTAssertEqual(order.map(\.column), [0, 1])
        XCTAssertEqual(order.map(\.ascending), [false, true])
        XCTAssertEqual(order.mark(column: 0), " ↓¹")
        XCTAssertEqual(order.mark(column: 1), " ↑²")
        order.cycle(column: 0, extending: true)
        XCTAssertEqual(order.map(\.column), [1])
        XCTAssertEqual(order.mark(column: 1), " ↑")
        order.cycle(column: 0, extending: true)
        order.cycle(column: 0, extending: false)
        XCTAssertEqual(order.map(\.column), [0])
    }

    func testCopyPreservesEmptyRowsAndUnabridgedText() throws {
        try fixture("CREATE TABLE t(s); INSERT INTO t VALUES (''),(''),(printf('%0500d',0));") { url, _ in
            let db = try SQLiteFile(url), columns = try db.columns("t")
            let query = SQLiteFile.Query(table: "t")
            XCTAssertTrue(try db.page(query, columns, 2..<3)[0][0].text.hasSuffix("…"))
            XCTAssertEqual(try db.copy(query, columns, rows: 0...2, fields: 0...0), "\n\n" + String(repeating: "0", count: 500))
        }
    }

    func testWALSnapshotIncludesCommittedRowsAndLeavesOriginalSidecarsAlone() throws {
        try fixture("PRAGMA journal_mode=WAL; CREATE TABLE t(n); INSERT INTO t VALUES (1);") { url, writer in
            let paths = ["", "-wal", "-shm"].map { URL(fileURLWithPath: url.path + $0) }
            let stamps = paths.map(Stamp.init)
            let db = try SQLiteFile(url), fields = try db.columns("t")
            XCTAssertEqual(try db.count(.init(table: "t"), fields), 1)
            XCTAssertEqual(paths.map(Stamp.init), stamps)
            XCTAssertEqual(sqlite3_exec(writer, "INSERT INTO t VALUES (2)", nil, nil, nil), SQLITE_OK)
            XCTAssertEqual(try db.count(.init(table: "t"), fields), 1)
            XCTAssertEqual(try SQLiteFile(url).count(.init(table: "t"), fields), 2)
        }
    }

    func testChangedDatabaseRejectsStalePage() throws {
        try fixture("CREATE TABLE t(n);") { url, writer in
            let db = try SQLiteFile(url), fields = try db.columns("t")
            XCTAssertEqual(sqlite3_exec(writer, "INSERT INTO t VALUES (zeroblob(100000))", nil, nil, nil), SQLITE_OK)
            XCTAssertThrowsError(try db.page(.init(table: "t"), fields, 0..<1))
        }
    }
}

final class GridPagesTests: XCTestCase {
    func testScrollKeepsAnOverlappingReadAndStoresOnlyWantedPages() {
        var grid = GridPages<Int>()
        grid.size = 4
        grid.rows = 19
        let pending = Task<Void, Never> { try? await Task.sleep(for: .seconds(30)) }
        defer { pending.cancel() }
        grid.prepare(5...6) { pages, range in
            XCTAssertEqual(pages, 0..<3)
            XCTAssertEqual(range, 0..<12)
            return pending
        }
        grid.prepare(12...13) { pages, range in
            XCTAssertEqual(pages, 3..<5)
            XCTAssertEqual(range, 12..<19)
            return Task {}
        }
        XCTAssertFalse(pending.isCancelled)
        grid.prepare(12...13) { _, _ in XCTFail("Duplicate read"); return Task {} }
        grid.finish(Array(12..<19), pages: 3..<5)
        XCTAssertTrue(grid.loading)
        XCTAssertEqual(grid[18], 18)
        grid.finish(Array(0..<12), pages: 0..<3)
        XCTAssertFalse(grid.loading)
        XCTAssertEqual(grid.cached.keys.sorted(), [2, 3, 4])
        XCTAssertEqual(grid[8], 8)
        XCTAssertNil(grid[7])
        XCTAssertNil(grid[19])
    }

    func testSeparateGapsDoNotReloadCachedRowsAndClearCancelsBoth() {
        var grid = GridPages<Int>()
        grid.size = 4
        grid.rows = 20
        grid.store(Array(8..<12), at: 2)
        var tasks = [Task<Void, Never>](), ranges = [Range<Int>]()
        grid.prepare(4...15) { _, range in
            ranges.append(range)
            let task = Task<Void, Never> { try? await Task.sleep(for: .seconds(30)) }
            tasks.append(task)
            return task
        }
        XCTAssertEqual(ranges, [0..<8, 12..<20])
        grid.clear()
        XCTAssertTrue(tasks.allSatisfy(\.isCancelled))
        grid.finish(Array(0..<8), pages: 0..<2)
        XCTAssertTrue(grid.cached.isEmpty)
    }

    func testJumpBoundsReadsAndCancelsObsoletePages() {
        var grid = GridPages<Int>()
        grid.rows = 100_000_001
        grid.store(Array(0..<256), at: 0)
        var requests = [Range<Int>]()
        let pending = Task<Void, Never> { try? await Task.sleep(for: .seconds(30)) }
        grid.prepare(232...260) { _, range in requests.append(range); return pending }
        XCTAssertEqual(requests, [256..<768])
        XCTAssertEqual(grid[255], 255)
        XCTAssertNil(grid[256])
        requests.removeAll()
        grid.prepare(99_999_990...100_000_000) { _, range in requests.append(range); return Task {} }
        XCTAssertTrue(pending.isCancelled)
        XCTAssertNil(grid[255])
        XCTAssertEqual(requests, [99_999_488..<100_000_001])
        grid.clear()
        XCTAssertFalse(grid.loading)
        XCTAssertEqual(grid.count, 0)
    }
}
