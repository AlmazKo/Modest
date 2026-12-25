import Foundation

extension SQLiteFile {
    struct Query: Sendable {
        let table: String
        var order = [GridSort]()
        var predicate = ""

        enum Selection {
            case count, rows(Range<Int>), export(hidden: Set<Int>)
        }

        func statement(_ columns: [Column], _ selection: Selection) throws -> String {
            func identifier(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            var projection = "*"
            switch selection {
            case .count: projection = "count(*)"
            case .rows: break
            case .export(let hidden):
                if !hidden.isEmpty {
                    projection = columns.indices.filter { !hidden.contains($0) }.map { identifier(columns[$0].name) }.joined(separator: ", ")
                    guard !projection.isEmpty else { throw Failure(String(localized: .databaseChanged)) }
                }
            }

            var sql = "SELECT \(projection) FROM main." + identifier(table)
            if !predicate.isEmpty { sql += "\nWHERE (\(try expression()))" }
            if case .count = selection { return sql }
            if !order.isEmpty {
                let keys = try order.map { key in
                    guard columns.indices.contains(key.column) else { throw Failure(String(localized: .databaseChanged)) }
                    return identifier(columns[key.column].name) + (key.ascending ? " ASC" : " DESC")
                }
                sql += "\nORDER BY " + keys.joined(separator: ", ")
            }
            if case .rows(let rows) = selection { sql += "\nLIMIT \(rows.count) OFFSET \(rows.lowerBound)" }
            if case .export = selection { sql += ";" }
            return sql
        }

        // SQLite checks the expression. Keep its outer parentheses and our
        // ORDER BY / LIMIT outside user control, including for pasted SQL.
        private func expression() throws -> String {
            let invalid = Failure(String(localized: .databaseInvalidWhere))
            var text = predicate.trimmingCharacters(in: .whitespacesAndNewlines)
            if let prefix = text.range(of: #"(?i)^WHERE(?=\s|\(|$)"#, options: .regularExpression) {
                text.removeSubrange(prefix)
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if text.last == ";" { text.removeLast() }
            guard !text.isEmpty, !text.utf8.contains(0),
                  text.range(of: #"(?i)^(SELECT|WITH|VALUES)\b"#, options: .regularExpression) == nil else { throw invalid }
            var depth = 0, quote: UInt8?
            let bytes = Array(text.utf8)
            var i = 0
            while i < bytes.count {
                let c = bytes[i]
                i += 1
                if let end = quote {
                    if c == end {
                        if end != 93, i < bytes.count, bytes[i] == end { i += 1 }
                        else { quote = nil }
                    }
                    continue
                }
                switch c {
                case 34, 39, 96: quote = c
                case 91: quote = 93
                case 40: depth += 1
                case 41:
                    guard depth > 0 else { throw invalid }
                    depth -= 1
                case 59: throw invalid
                case 45 where i < bytes.count && bytes[i] == 45: throw invalid
                case 47 where i < bytes.count && bytes[i] == 42: throw invalid
                default: break
                }
            }
            guard depth == 0, quote == nil else { throw invalid }
            return text
        }
    }
}
