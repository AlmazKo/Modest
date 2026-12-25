import SQLite3

/// SQL fragment lexer. Word groups and precedence follow highlight.js 11.13.0
/// (lib/languages/sql.js, BSD-3-Clause, see ThirdPartyNotices.txt).
enum SQLLight {
    private static let words: [String: Kind] = {
        var result = [String: Kind]()
        func add(_ kind: Kind, _ list: String) {
            for word in list.split(whereSeparator: \.isWhitespace) { result[String(word)] = kind }
        }

        // Include dialect keywords such as PRAGMA, LIMIT and AUTOINCREMENT.
        for i in 0..<sqlite3_keyword_count() {
            var name: UnsafePointer<CChar>?, count: Int32 = 0
            guard sqlite3_keyword_name(i, &name, &count) == SQLITE_OK, let name else { continue }
            let bytes = UnsafeRawBufferPointer(start: name, count: Int(count))
            result[String(decoding: bytes, as: UTF8.self)] = .keyword
        }
        // SQLite also lists CAST as a keyword. Keep the call-only rule for it.
        result.removeValue(forKey: "CAST")
        add(.keyword, """
        ADD ALL ALLOCATE ALTER AND ANY ARE ARRAY ARRAY_MAX_CARDINALITY AS ASC ASENSITIVE ASYMMETRIC AT
        ATOMIC AUTHORIZATION BEGIN BEGIN_FRAME BEGIN_PARTITION BETWEEN BOTH BY CALL CALLED CARDINALITY
        CASCADED CASE CHARACTER_LENGTH CHAR_LENGTH CHECK CLASSIFIER CLOSE COLLATE COLLATION COLLECT COLUMN
        COMMIT CONDITION CONNECT CONSTRAINT CONTAINS CONVERT COPY CORRESPONDING CREATE CROSS CUBE CURRENT
        CURRENT_ROW CURSOR CYCLE DAY DEALLOCATE DECLARE DEFAULT DEFINE DELETE DESC DESCRIBE DETERMINISTIC
        DISCONNECT DISTINCT DOUBLE DROP DYNAMIC EACH ELSE EMPTY END END-EXEC END_FRAME END_PARTITION EQUALS
        ESCAPE EVERY EXCEPT EXEC EXECUTE EXISTS EXTERNAL FETCH FILTER FINAL FIRST FOR FOREIGN FRAME_ROW FREE
        FROM FULL FUNCTION FUSION GET GLOBAL GRANT GROUP GROUPING GROUPS HAVING HOLD HOUR IDENTITY IN
        INDICATOR INITIAL INNER INOUT INSENSITIVE INSERT INTERSECT INTERSECTION INTO IS JOIN LANGUAGE LARGE
        LAST LATERAL LEADING LEFT LIKE LIKE_REGEX LOCAL MATCH MATCHES MATCH_NUMBER MATCH_RECOGNIZE MEMBER
        MERGE METHOD MINUTE MODIFIES MODULE MONTH MULTISET NATURAL NEW NO NONE NORMALIZE NOT NULL
        OCCURRENCES_REGEX OCTET_LENGTH OF OFFSET OLD OMIT ON ONE ONLY OPEN OR ORDER OUT OUTER OVER OVERLAPS
        OVERLAY PARAMETER PARTITION PATTERN PER PERCENT PERIOD PORTION PRECEDES PRECISION PREPARE PRIMARY
        PROCEDURE PTF RANGE READS RECURSIVE REF REFERENCES REFERENCING RELEASE RESULT RETURN RETURNS REVOKE
        RIGHT ROLLBACK ROLLUP ROWS RUNNING SAVEPOINT SCOPE SCROLL SEARCH SECOND SEEK SELECT SENSITIVE SET
        SHOW SIMILAR SKIP SOME SPECIFIC SPECIFICTYPE SQL SQLEXCEPTION SQLSTATE SQLWARNING START STATIC
        SUBMULTISET SUBSET SUCCEEDS SYMMETRIC SYSTEM TABLE TABLESAMPLE THEN TIMEZONE_HOUR TIMEZONE_MINUTE TO
        TRAILING TRANSLATION TRIGGER TRUNCATE UESCAPE UNION UNIQUE UPDATE USER USING VALUE VALUES VERSIONING
        VIEW WHEN WHENEVER WHERE WINDOW WITH WITHIN WITHOUT YEAR
        """)
        add(.builtinType, """
        BIGINT BINARY BLOB BOOLEAN CHAR CHARACTER CLOB DATE DEC DECFLOAT DECIMAL FLOAT INT INTEGER INTERVAL
        NATIONAL NCHAR NCLOB NUMERIC REAL ROW SMALLINT TIME TIMESTAMP VARBINARY VARCHAR VARYING
        DATETIME TEXT TINYINT
        """)
        add(.constant, "FALSE TRUE UNKNOWN")
        add(.function, """
        CURRENT_CATALOG CURRENT_DATE CURRENT_DEFAULT_TRANSFORM_GROUP CURRENT_PATH CURRENT_ROLE
        CURRENT_SCHEMA CURRENT_TIME CURRENT_TIMESTAMP CURRENT_TRANSFORM_GROUP_FOR_TYPE CURRENT_USER
        LOCALTIME LOCALTIMESTAMP SESSION_USER SYSTEM_TIME SYSTEM_USER
        """)
        return result
    }()

    private static let calls: Set<String> = {
        let standard = """
        ABS ACOS ARRAY_AGG ASIN ATAN AVG CAST CEIL CEILING COALESCE CORR COS COSH COUNT COVAR_POP COVAR_SAMP
        CUME_DIST DENSE_RANK DEREF ELEMENT EXP EXTRACT FIRST_VALUE FLOOR JSON_ARRAY JSON_ARRAYAGG
        JSON_EXISTS JSON_OBJECT JSON_OBJECTAGG JSON_QUERY JSON_TABLE JSON_TABLE_PRIMITIVE JSON_VALUE LAG
        LAST_VALUE LEAD LISTAGG LN LOG LOG10 LOWER MAX MIN MOD NTH_VALUE NTILE NULLIF PERCENTILE_CONT
        PERCENTILE_DISC PERCENT_RANK POSITION POSITION_REGEX POWER RANK REGR_AVGX REGR_AVGY REGR_COUNT
        REGR_INTERCEPT REGR_R2 REGR_SLOPE REGR_SXX REGR_SXY REGR_SYY ROW_NUMBER SIN SINH SQRT STDDEV_POP
        STDDEV_SAMP SUBSTRING SUBSTRING_REGEX SUM TAN TANH TRANSLATE TRANSLATE_REGEX TREAT TRIM TRIM_ARRAY
        UNNEST UPPER VALUE_OF VAR_POP VAR_SAMP WIDTH_BUCKET
        """
        let sqlite = """
        CHANGES CONCAT CONCAT_WS DATE DATETIME FORMAT GROUP_CONCAT HEX IF IFNULL IIF INSTR
        JULIANDAY LAST_INSERT_ROWID LENGTH LIKELIHOOD LIKELY LOAD_EXTENSION LTRIM OCTET_LENGTH
        PRINTF QUOTE RANDOM RANDOMBLOB REPLACE ROUND RTRIM SIGN SOUNDEX SQLITE_SOURCE_ID SQLITE_VERSION
        STRFTIME STRING_AGG SUBSTR TIME TIMEDIFF TOTAL TOTAL_CHANGES TYPEOF UNHEX UNICODE UNIXEPOCH
        UNLIKELY ZEROBLOB JSON JSON_ARRAY_LENGTH JSON_EACH JSON_ERROR_POSITION JSON_EXTRACT
        JSON_GROUP_ARRAY JSON_GROUP_OBJECT JSON_INSERT JSON_PATCH JSON_PRETTY JSON_QUOTE JSON_REMOVE
        JSON_REPLACE JSON_SET JSON_TREE JSON_TYPE JSON_VALID JSONB JSONB_ARRAY JSONB_EXTRACT
        JSONB_GROUP_ARRAY JSONB_GROUP_OBJECT JSONB_INSERT JSONB_OBJECT JSONB_PATCH JSONB_REMOVE
        JSONB_REPLACE JSONB_SET
        """
        return Set((standard + " " + sqlite).split(whereSeparator: \.isWhitespace).map(String.init))
    }()

    private static let phrases: [String: [String: Kind]] = [
        "DOUBLE": ["PRECISION": .builtinType], "LARGE": ["OBJECT": .builtinType],
        "WITH": ["TIMEZONE": .builtinType], "WITHOUT": ["TIMEZONE": .builtinType],
        "CREATE": ["TABLE": .keyword], "INSERT": ["INTO": .keyword],
        "PRIMARY": ["KEY": .keyword], "FOREIGN": ["KEY": .keyword], "NOT": ["NULL": .keyword],
        "ALTER": ["TABLE": .keyword], "ADD": ["CONSTRAINT": .keyword],
        "GROUPING": ["SETS": .keyword], "ON": ["OVERFLOW": .keyword], "CHARACTER": ["SET": .keyword],
        "RESPECT": ["NULLS": .keyword], "IGNORE": ["NULLS": .keyword],
        "NULLS": ["FIRST": .keyword, "LAST": .keyword], "DEPTH": ["FIRST": .keyword], "BREADTH": ["FIRST": .keyword]
    ]

    static func color(_ units: [UInt16], _ out: UnsafeMutablePointer<UInt8>) {
        let n = units.count
        func at(_ i: Int) -> UInt16 { i < n ? units[i] : 0 }
        func letter(_ c: UInt16) -> Bool { c == 95 || (97...122).contains(c | 32) || c >= 128 }
        func digit(_ c: UInt16) -> Bool { (48...57).contains(c) }
        func skipSpace(_ start: Int) -> Int {
            var j = start
            while j < n, at(j) == 32 || (9...13).contains(at(j)) { j += 1 }
            return j
        }
        var i = 0
        while i < n {
            let start = i, c = units[i]
            i += 1
            let kind: Kind
            switch c {
            case 45 where at(i) == 45:
                while i < n, at(i) != 10, at(i) != 13 { i += 1 }
                kind = .comment
            case 47 where at(i) == 42:
                i += 1
                while i < n, !(at(i) == 42 && at(i + 1) == 47) { i += 1 }
                i = min(n, i + 2)
                kind = .comment
            case 39, 34, 96, 91:
                let end: UInt16 = c == 91 ? 93 : c
                while i < n {
                    let unit = units[i]
                    i += 1
                    if unit != end { continue }
                    if end != 93, at(i) == end { i += 1 } else { break }
                }
                guard c == 39 else { continue }    // Quoted names never match keywords.
                kind = .string
            case 46, 48...57:
                if c == 46, !digit(at(i)) { continue }
                if c == 48, at(i) | 32 == 120 {
                    i += 1
                    while digit(at(i)) || (97...102).contains(at(i) | 32) || at(i) == 95 { i += 1 }
                } else {
                    while digit(at(i)) || at(i) == 95 { i += 1 }
                    if c != 46, at(i) == 46 {
                        i += 1
                        while digit(at(i)) || at(i) == 95 { i += 1 }
                    }
                    if at(i) | 32 == 101 {
                        var exponent = i + 1
                        if at(exponent) == 43 || at(exponent) == 45 { exponent += 1 }
                        if digit(at(exponent)) {
                            i = exponent
                            while digit(at(i)) { i += 1 }
                        }
                    }
                }
                kind = .number
            case 63, 58, 64, 36:
                while letter(at(i)) || digit(at(i)) { i += 1 }
                kind = .meta
            case 33, 37, 38, 42, 43, 45, 47, 60...62, 94, 124, 126:
                kind = .punct
            default:
                guard letter(c) else { continue }
                while letter(at(i)) || digit(at(i)) || at(i) == 36 { i += 1 }
                guard i - start <= 64 else { continue }
                let word = String(decoding: units[start..<i], as: UTF16.self).uppercased()
                let next = skipSpace(i)
                // COUNT is an ordinary column, COUNT (*) is a built-in call.
                if at(next) == 40, calls.contains(word) {
                    kind = .function
                    break
                }
                // A qualified name like t.order is not a pair of keywords.
                guard (start == 0 || at(start - 1) != 46), at(i) != 46 else { continue }
                if next > i, let endings = phrases[word] {
                    var end = next
                    while letter(at(end)) || digit(at(end)) || at(end) == 36 { end += 1 }
                    if next < end, end - next <= 16,
                       let phrase = endings[String(decoding: units[next..<end], as: UTF16.self).uppercased()] {
                        kind = phrase
                        i = end
                        break
                    }
                }
                guard let token = words[word] else { continue }
                kind = token
            }
            out.advanced(by: start).update(repeating: kind.rawValue, count: i - start)
        }
    }
}
