import Foundation
import Synchronization

/// The languages highlighted by tree-sitter. Each needs its grammar in scripts/fetch-grammars.sh,
/// project.yml and Bridge.h, and a highlight query in Vendor/queries.
enum CodeLanguage: String, CaseIterable {
    case json, yaml, swift, kotlin, java, python, javascript, typescript, tsx, go, rust, bash
    case toml, html, css, scss, dockerfile, xml, ini, properties, make, diff, lua, c, cpp, ruby, groovy, sql
    case csharp, php, scala, r, hcl
    case objc, http, proto, graphql, strings, nginx, wgsl

    init?(fileExtension: String, url: URL? = nil) {
        switch fileExtension {
        case "json", "jsonc", "json5", "geojson", "gltf", "webmanifest", "jsonl", "ndjson": self = .json
        case "toml": self = .toml
        case "html", "htm", "xhtml": self = .html
        case "css": self = .css
        case "scss": self = .scss
        case "dockerfile": self = .dockerfile
        case "xml", "plist", "svg", "xaml", "wsdl", "atom", "xib", "storyboard", "xsd", "xsl", "xslt", "pom", "csproj", "entitlements", "xcscheme", "iml", "rss": self = .xml
        case "ini", "cfg", "editorconfig", "gitconfig", "desktop": self = .ini
        case "properties", "env": self = .properties
        case "mk", "mak": self = .make
        case "diff", "patch": self = .diff
        case "lua": self = .lua
        case "c", "h": self = .c
        case "cpp", "cc", "cxx", "hpp", "hh", "hxx", "c++": self = .cpp
        case "cs", "csx": self = .csharp
        case "php", "phtml": self = .php
        case "scala", "sbt": self = .scala
        case "r": self = .r
        case "hcl", "tf", "tfvars": self = .hcl
        case "rb", "rake", "gemspec": self = .ruby
        case "groovy", "gradle": self = .groovy
        case "sql", "ddl", "dml", "psql", "mysql": self = .sql
        case "yaml", "yml": self = .yaml
        case "swift": self = .swift
        case "m": self = .objc
        case "http", "rest": self = .http
        case "proto": self = .proto
        case "graphql", "gql", "graphqls": self = .graphql
        case "strings": self = .strings
        case "nginx": self = .nginx
        case "conf" where url?.path.contains("/nginx/") == true: self = .nginx
        case "" where url?.path.contains("/nginx/sites-") == true: self = .nginx
        case "wgsl", "wesl": self = .wgsl
        case "kt", "kts": self = .kotlin
        case "java": self = .java
        case "py", "pyi": self = .python
        case "js", "mjs", "cjs", "jsx": self = .javascript
        case "ts", "mts", "cts": self = .typescript
        case "tsx": self = .tsx
        case "go": self = .go
        case "rs": self = .rust
        case "sh", "bash", "zsh": self = .bash
        default: return nil
        }
    }

    /// For files told by their name, not an extension: Dockerfile, Makefile, .zshrc, Gemfile…
    init?(fileName: String) {
        switch fileName {
        case "Dockerfile", "Containerfile": self = .dockerfile
        case "Makefile", "makefile", "GNUmakefile": self = .make
        case ".Rprofile": self = .r
        case "Gemfile", "Rakefile", "Podfile", "Fastfile", "Brewfile", "Vagrantfile": self = .ruby
        case "Jenkinsfile": self = .groovy
        case "nginx.conf": self = .nginx
        case "Cargo.lock", "poetry.lock", "Pipfile", "uv.lock": self = .toml
        case ".zshrc", ".bashrc", ".bash_profile", ".zprofile", ".zshenv", ".profile": self = .bash
        case ".editorconfig", ".gitconfig", ".npmrc": self = .ini
        case ".prettierrc", ".eslintrc", ".babelrc", "composer.lock", "Pipfile.lock": self = .json
        case ".clang-format", ".yamllint": self = .yaml
        default:
            if fileName.hasSuffix(".nginx.conf") || fileName == "nginx.conf.template" { self = .nginx }
            else if fileName.hasPrefix("Dockerfile.") || fileName.hasSuffix(".Dockerfile") { self = .dockerfile }
            else if fileName == ".env" || fileName.hasPrefix(".env.") { self = .properties }
            else { return nil }
        }
    }

    /// For a script with no telling name: what its "#!" line runs.
    init?(shebang line: [UInt16]) {
        guard line.starts(with: [35, 33]) else { return nil }
        let text = String(decoding: line.prefix(120), as: UTF16.self)
        let program = text.split(whereSeparator: { $0 == "/" || $0 == " " }).last { !$0.hasPrefix("-") }.map(String.init) ?? ""
        if program.hasPrefix("python") { self = .python }
        else if ["sh", "bash", "zsh", "dash", "ksh"].contains(program) { self = .bash }
        else if program == "node" { self = .javascript }
        else if program == "php" { self = .php }
        else if program == "Rscript" { self = .r }
        else if program == "scala" { self = .scala }
        else if program == "ruby" { self = .ruby }
        else if program == "lua" { self = .lua }
        else { return nil }
    }

    /// For a file whose name says nothing: what the start of its text looks like. Only the formats that
    /// announce themselves in their first characters — and only when they do so plainly: a log line that
    /// begins "[2026-12-10" is not JSON.
    init?(sniffing lines: TextLines) {
        var head = [UInt16]()
        let sampleLines = 40, sampleUnits = 100
        scan: for i in lines.indices.prefix(sampleLines) {
            for c in lines.display(i, columns: sampleUnits) where !(head.isEmpty && (c <= 32 || c == 0xFEFF)) {
                head.append(c)
                if head.count >= sampleUnits { break scan }
            }
            if !head.isEmpty { head.append(32) }
        }
        guard let first = head.first else { return nil }
        func after(_ i: Int) -> UInt16? { head.dropFirst(i).first { $0 > 32 } }
        func starts(_ word: String) -> Bool { String(decoding: head.prefix(word.utf16.count), as: UTF16.self).lowercased() == word }
        func letter(_ c: UInt16) -> Bool { (c | 0x20) >= 97 && (c | 0x20) <= 122 }
        switch first {
        case 123:   // { then a key, or nothing
            guard let next = after(1), next == 34 || next == 125 else { return nil }
            self = .json
        case 91:    // [ then a value: an object, an array, a string, or numbers with a comma or the bracket after them
            guard let next = after(1) else { return nil }
            if next == 123 || next == 91 || next == 34 || next == 93 { self = .json; return }
            let rest = head.dropFirst().drop { $0 <= 32 }
            // Validate the entire first scalar. A date like 2026-12-10 is not a number.
            let token = rest.prefix { $0 > 32 && $0 != 44 && $0 != 93 }
            guard let end = rest.dropFirst(token.count).first(where: { $0 > 32 }), end == 44 || end == 93 else { return nil }
            let value = String(decoding: token, as: UTF16.self)
            switch value {
            case "true", "false", "null": break
            default:
                guard next == 45 || (48...57).contains(next), Double(value) != nil else { return nil }
            }
            self = .json
        case 60:    // < then a declaration, a comment or a tag
            if starts("<?php"), head.count == 5 || head[5] <= 32 { self = .php; return }
            if starts("<!doctype html") || starts("<html") { self = .html; return }
            if starts("<?xml") || starts("<!--") || starts("<!doctype") { self = .xml; return }
            guard head.count > 1, letter(head[1]) else { return nil }
            let name = head.dropFirst().prefix { letter($0) || ($0 >= 48 && $0 <= 58) || $0 == 45 || $0 == 95 }   // no dots: "<stdio.h>" is prose
            guard let end = head.dropFirst(1 + name.count).first, end <= 32 || end == 62 || end == 47 else { return nil }
            self = .xml
        default:
            return nil
        }
    }

    var grammar: OpaquePointer {
        switch self {
        case .json: return tree_sitter_json()!
        case .yaml: return tree_sitter_yaml()!
        case .swift: return tree_sitter_swift()!
        case .kotlin: return tree_sitter_kotlin()!
        case .java: return tree_sitter_java()!
        case .python: return tree_sitter_python()!
        case .javascript: return tree_sitter_javascript()!
        case .typescript: return tree_sitter_typescript()!
        case .tsx: return tree_sitter_tsx()!
        case .go: return tree_sitter_go()!
        case .rust: return tree_sitter_rust()!
        case .bash: return tree_sitter_bash()!
        case .toml: return tree_sitter_toml()!
        case .html: return tree_sitter_html()!
        case .css: return tree_sitter_css()!
        case .scss: return tree_sitter_scss()!
        case .dockerfile: return tree_sitter_dockerfile()!
        case .xml: return tree_sitter_xml()!
        case .ini: return tree_sitter_ini()!
        case .properties: return tree_sitter_properties()!
        case .make: return tree_sitter_make()!
        case .diff: return tree_sitter_diff()!
        case .lua: return tree_sitter_lua()!
        case .c: return tree_sitter_c()!
        case .cpp: return tree_sitter_cpp()!
        case .ruby: return tree_sitter_ruby()!
        case .groovy: return tree_sitter_groovy()!
        case .sql: return tree_sitter_sql()!
        case .csharp: return tree_sitter_c_sharp()!
        case .php: return tree_sitter_php()!
        case .scala: return tree_sitter_scala()!
        case .r: return tree_sitter_r()!
        case .hcl: return tree_sitter_hcl()!
        case .objc: return tree_sitter_objc()!
        case .http: return tree_sitter_http()!
        case .proto: return tree_sitter_proto()!
        case .graphql: return tree_sitter_graphql()!
        case .strings: return tree_sitter_strings()!
        case .nginx: return tree_sitter_nginx()!
        case .wgsl: return tree_sitter_wesl()!
        }
    }

    /// As written after ``` in Markdown: the language's name, a file extension or a common alias.
    init?(name: String) {
        switch name {
        case "shell", "console", "shellscript": self = .bash
        case "docker": self = .dockerfile
        case "makefile": self = .make
        case "c#", "c-sharp": self = .csharp
        case "terraform": self = .hcl
        case "objective-c", "objectivec": self = .objc
        case "golang": self = .go
        case "python3": self = .python
        case "node": self = .javascript
        default:
            guard let l = CodeLanguage(rawValue: name) ?? CodeLanguage(fileExtension: name) else { return nil }
            self = l
        }
    }

    /// nil where the language has only block comments (HTML, XML, CSS).
    var lineComment: String? {
        switch self {
        case .yaml, .python, .bash, .toml, .dockerfile, .properties, .make, .diff, .ruby, .r, .hcl, .nginx, .graphql, .http: return "#"
        case .ini: return ";"
        case .lua, .sql: return "--"
        case .html, .xml, .css: return nil
        default: return "//"
        }
    }
    var blockComment: (open: String, close: String)? {
        switch self {
        case .json, .yaml, .python, .bash, .toml, .dockerfile, .ini, .properties, .make, .diff, .ruby, .r, .nginx, .graphql, .http: return nil
        case .html, .xml: return ("<!--", "-->")
        case .lua: return ("--[[", "]]")
        default: return ("/*", "*/")
        }
    }
    /// What Enter and Tab indent by when the file itself does not show its habit.
    var indent: Int {
        switch self {
        case .json, .yaml, .toml, .html, .xml, .css, .scss, .ruby, .lua, .scala, .r, .hcl, .proto, .graphql: return 2
        default: return 4
        }
    }
    /// Indented with tabs by rule (Makefile recipes) or by custom (gofmt).
    var prefersTabs: Bool { self == .go || self == .make }
    /// Blocks are bracketed; in the others they are indentation.
    var usesBraces: Bool {
        switch self {
        case .yaml, .python, .toml, .html, .xml, .dockerfile, .ini, .properties, .make, .diff, .lua, .ruby, .sql, .strings, .http: return false
        default: return true
        }
    }

    /// The kind a query capture is drawn as; nil for captures that carry no colour (@_helper, @spell, …).
    func kind(forCapture name: String) -> Kind? {
        if name.hasPrefix("_") { return nil }
        let parts = name.split(separator: ".")
        switch (self, name) {
        case (.wgsl, "constant.numeric.integer"), (.wgsl, "constant.numeric.float"): return .number
        case (.wgsl, "type"), (.graphql, "type"), (.proto, "type"): return .builtinType
        case (.wgsl, "variable.other.member"): return .key
        case (.yaml, "property"): return .yamlKey
        case (.yaml, "type"), (.yaml, "label"): return .meta
        case (_, "string.special.key"): return .key
        case (.diff, _) where name.hasPrefix("diff.plus"): return .string
        case (.diff, _) where name.hasPrefix("diff.minus"): return .meta
        case (.diff, _) where name.hasPrefix("diff.delta"): return .keyword
        case (_, "type.builtin"), (_, "variable.builtin"), (_, "constant.builtin"), (_, "function.builtin"): return .keyword
        // What a string interpolates is code again, not string: "$name", "${a + b}" — the marks in the keyword
        // colour, as IDEA has a template's braces, and what is between them coloured as code is anywhere.
        case (_, "none"), (_, "embedded"): return .plain
        case (_, "punctuation.special"): return .keyword
        default: break
        }
        switch parts.first {
        case "comment": return .comment
        case "string", "character": return name.contains("escape") ? .keyword : .string
        case "escape": return .keyword
        case "number", "float": return .number
        case "boolean", "keyword", "conditional", "repeat", "include", "exception", "storageclass", "tag",
             "preproc", "use", "return", "while", "supports", "mixin", "define": return .keyword
        case "constant": return .constant
        case "function", "method", "constructor": return .function
        case "type", "namespace", "module": return .type
        case "property", "field": return .key
        case "delimiter": return .punct
        case "operator", "punctuation": return .punct
        case "attribute", "annotation", "label", "decorator": return .meta
        case "variable":
            return parts.count > 1 && parts[1] == "member" ? .key : .plain
        case "parameter": return .plain
        default: return nil
        }
    }
}

/// Feeds the parser the buffer's lines as UTF-16, one line (or its line break) per call.
// A single parser owns the scratch buffer. stopBackground drains its queue before clearing lines.
private final class Reader: @unchecked Sendable {
    var lines: TextLines
    let scratch = UnsafeMutablePointer<UInt16>.allocate(capacity: Reader.capacity)
    static let capacity = 8192

    init(_ lines: TextLines) { self.lines = lines }
    deinit { scratch.deallocate() }

    var input: TSInput {
        TSInput(payload: Unmanaged.passUnretained(self).toOpaque(), read: { payload, _, point, bytesRead in
            let r = Unmanaged<Reader>.fromOpaque(payload!).takeUnretainedValue()
            let row = Int(point.row), col = Int(point.column) / 2
            var n = 0
            if row < r.lines.count {
                let l = r.lines[row]
                if col < l.count {
                    n = min(l.count - col, Reader.capacity)
                    l.withUnsafeBufferPointer { r.scratch.update(from: $0.baseAddress! + col, count: n) }
                } else if row + 1 < r.lines.count {
                    r.scratch[0] = 10
                    n = 1
                }
            }
            bytesRead!.pointee = UInt32(n * 2)
            return UnsafeRawPointer(r.scratch).assumingMemoryBound(to: CChar.self)
        }, encoding: TSInputEncodingUTF16LE, decode: nil)
    }
}

/// A language's compiled highlight query: which kind each capture is drawn as and the predicates of
/// each pattern. Compiling takes up to ~100 ms for the larger grammars, so it is done once per language.
/// The C query is immutable after compilation. Each parser owns its own cursor.
final class QuerySet: @unchecked Sendable {
    fileprivate enum Arg { case capture(UInt32), string(String) }
    fileprivate struct Predicate {
        let name: String
        let args: [Arg]
        let regex: NSRegularExpression?
    }

    fileprivate let query: OpaquePointer
    fileprivate let kinds: [UInt8]            // per capture id; 255 = not drawn
    fileprivate let predicates: [[Predicate]] // per pattern

    private static let cache = Mutex([CodeLanguage: QuerySet]())

    // A renderer checking readiness never waits for a compiler. Only builders of the same query serialize.
    private static let builders = Dictionary(uniqueKeysWithValues: CodeLanguage.allCases.map { ($0, NSLock()) })

    static func isReady(_ language: CodeLanguage) -> Bool {
        cache.withLock { $0[language] != nil }
    }

    /// Compiles on first use; safe from any thread.
    static func get(_ language: CodeLanguage) -> QuerySet? {
        let builder = builders[language]!
        builder.lock()
        defer { builder.unlock() }
        if let cached = cache.withLock({ $0[language] }) { return cached }
        guard let set = QuerySet(language) else { return nil }
        cache.withLock { $0[language] = set }
        return set
    }

    private init?(_ language: CodeLanguage) {
        guard let url = Bundle.main.url(forResource: language.rawValue, withExtension: "scm", subdirectory: "queries"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var errorOffset: UInt32 = 0
        var errorType = TSQueryErrorNone
        guard let query = source.withCString({ ts_query_new(language.grammar, $0, UInt32(strlen($0)), &errorOffset, &errorType) }) else {
            Trace.mark("query for \(language.rawValue) failed at \(errorOffset): \(errorType.rawValue)")
            return nil
        }
        self.query = query
        var kinds = [UInt8](), predicates = [[Predicate]]()
        for id in 0..<ts_query_capture_count(query) {
            var length: UInt32 = 0
            let name = String(cString: ts_query_capture_name_for_id(query, id, &length))
            kinds.append(language.kind(forCapture: name)?.rawValue ?? 255)
        }
        for pattern in 0..<ts_query_pattern_count(query) { predicates.append(QuerySet.predicates(query, pattern)) }
        self.kinds = kinds
        self.predicates = predicates
    }

    private static func predicates(_ query: OpaquePointer, _ pattern: UInt32) -> [Predicate] {
        var count: UInt32 = 0
        guard let steps = ts_query_predicates_for_pattern(query, pattern, &count) else { return [] }
        var out = [Predicate]()
        var words = [Arg]()
        for i in 0..<Int(count) {
            let step = steps[i]
            if step.type == TSQueryPredicateStepTypeCapture {
                words.append(.capture(step.value_id))
            } else if step.type == TSQueryPredicateStepTypeString {
                var length: UInt32 = 0
                words.append(.string(String(cString: ts_query_string_value_for_id(query, step.value_id, &length))))
            } else {
                if case .string(let name)? = words.first {
                    var regex: NSRegularExpression?
                    if name.contains("match"), words.count > 2, case .string(var pattern) = words[2] {
                        if name.hasPrefix("lua-") || name.hasPrefix("not-lua-") { pattern = pattern.replacingOccurrences(of: "%", with: "\\") }
                        regex = try? NSRegularExpression(pattern: pattern)
                    }
                    out.append(Predicate(name: name, args: Array(words.dropFirst()), regex: regex))
                }
                words.removeAll()
            }
        }
        return out
    }
}

/// A parsed file and its highlight query. Edits re-parse incrementally; a large file is first parsed in
/// the background and shows as plain text until that is done.
// Edits drain the parse queue before reusing the parser. The lock protects publication of the tree and generation.
final class SyntaxTree: @unchecked Sendable {
    private static let initialParseNanoseconds: UInt64 = 8_000_000
    private static let slowEditNanoseconds: UInt64 = 1_000_000
    private static let errorPreviewUnits = 24
    let language: CodeLanguage
    var onParsed: (() -> Void)?

    private let parser = ts_parser_new()
    fileprivate var tree: OpaquePointer?
    private let set: QuerySet
    private let cursor = ts_query_cursor_new()
    private let queue = DispatchQueue(label: "modest.parse", qos: .userInitiated)
    fileprivate let lock = NSLock()
    private var generation = 0
    private var version = 0
    private var background: Budget?          // the parse running on `queue`, if any
    private var unfinished: OpaquePointer?   // the tree a budget-stopped parse is still reading (only touched on `queue`)
    /// What a background parse reads: a snapshot of the buffer's lines. It is let go before the buffer
    /// changes (willEdit) — an array shared with it would be copied whole on every keystroke.
    private var reader: Reader?
    private var slow = false                     // the last edit's re-parse ran out of its budget
    private var pendingStart: UInt32?            // the coming edit's byte offset, taken before the text changed
    private var anchor = (line: 0, units: 0)     // UTF-16 units before `line` as of the last edit: offsets are counted from here

    // The kinds of a window of lines around what is on screen, recomputed when the tree or the window changes.
    private var cache = [[UInt8]](), cacheFirst = 0, cacheVersion = -1

    /// The launch file can start parsing while AppKit creates its window. The editor takes a ready
    /// tree immediately or receives it on the main queue when the initial parse returns.
    // The group publishes tree once, before either accessor can observe it.
    final class Preparation: Sendable {
        private let ready = DispatchGroup()
        private let tree = Mutex<SyntaxTree?>(nil)

        init(_ language: CodeLanguage, _ lines: TextLines) {
            DispatchQueue.global(qos: .userInitiated).async(group: ready) {
                let result = SyntaxTree(language: language, lines: lines)
                self.tree.withLock { $0 = result }
            }
        }

        var completedTree: SyntaxTree? { ready.wait(timeout: .now()) == .success ? tree.withLock { $0 } : nil }

        func whenReady(_ use: @escaping (SyntaxTree?) -> Void) {
            ready.notify(queue: .main) { use(self.tree.withLock { $0 }) }
        }
    }

    init?(language: CodeLanguage, lines: TextLines) {
        self.language = language
        guard let set = QuerySet.get(language), ts_parser_set_language(parser, language.grammar) else {
            ts_parser_delete(parser)
            ts_query_cursor_delete(cursor)
            return nil
        }
        self.set = set

        parseInBackground(lines, head: Self.initialParseNanoseconds)
    }

    /// A first parse. `head` nanoseconds of it happen right here, which is all most files need; the rest
    /// off the main thread, where an edit in the meantime stops it and starts another.
    private func parseInBackground(_ lines: TextLines, head: UInt64 = 0) {
        let g = generation, budget = Budget(nanoseconds: 0), r = Reader(lines)
        if head != 0, let t = parse(r, old: nil, Budget(nanoseconds: head)) {
            tree = t
            return
        }
        background = budget
        reader = r
        queue.async { [weak self] in
            guard let self else { return }
            guard let t = self.parse(r, old: nil, budget) else {
                ts_parser_reset(self.parser)   // stopped: drop the half-done parse
                return
            }
            self.lock.lock()
            let current = self.generation == g && self.tree == nil
            if current { self.tree = t; self.version += 1 }
            self.lock.unlock()
            if current { DispatchQueue.main.async { self.onParsed?() } } else { ts_tree_delete(t) }
        }
    }

    deinit {
        // Both parse jobs take a strong reference before touching the parser. The last
        // release can happen on the parse queue itself, so never sync back to it here.
        if let unfinished { ts_tree_delete(unfinished) }
        if let tree { ts_tree_delete(tree) }
        ts_query_cursor_delete(cursor)
        ts_parser_delete(parser)
    }

    /// How long one parse may hold the main thread, and the switch that stops a background one.
    private final class Budget: Sendable {
        let deadline: UInt64   // DispatchTime nanoseconds; 0 = no limit
        private let stopped = Atomic(false)
        var cancelled: Bool {
            get { stopped.load(ordering: .relaxed) }
            set { stopped.store(newValue, ordering: .relaxed) }
        }
        init(nanoseconds: UInt64) { deadline = nanoseconds == 0 ? 0 : DispatchTime.now().uptimeNanoseconds + nanoseconds }
    }

    /// nil when the budget ran out; the parser then holds the unfinished parse and the same call resumes it.
    private func parse(_ reader: Reader, old: OpaquePointer?, _ budget: Budget) -> OpaquePointer? {
        let options = TSParseOptions(payload: Unmanaged.passUnretained(budget).toOpaque(), progress_callback: { state in
            let b = Unmanaged<Budget>.fromOpaque(state!.pointee.payload).takeUnretainedValue()
            return b.cancelled || (b.deadline != 0 && DispatchTime.now().uptimeNanoseconds > b.deadline)
        })
        return ts_parser_parse_with_options(parser, old, reader.input, options)
    }

    private func parse(_ lines: TextLines, old: OpaquePointer?) -> OpaquePointer? {
        parse(Reader(lines), old: old, Budget(nanoseconds: 0))
    }

    /// Byte offset (UTF-16, two bytes a unit, one unit per line break) of a position.
    private static func offset(_ p: Pos, _ lines: TextLines) -> UInt32 {
        var units = p.col
        for i in 0..<p.line { units += lines[i].count + 1 }
        return UInt32(units * 2)
    }

    /// Stops a parse of older text and lets go of the lines it was reading.
    private func stopBackground() {
        lock.withLock { generation += 1 }
        background?.cancelled = true
        queue.sync {
            if let abandoned = unfinished {   // the parser still holds that parse and the tree it was reading
                ts_parser_reset(parser)
                ts_tree_delete(abandoned)
                unfinished = nil
            }
            background = nil
        }
        reader?.lines = []
        reader = nil
    }

    /// The buffer is about to change at `start`; `lines` is still the old text. Called before every edit.
    func willEdit(at start: Pos, lines: TextLines) {
        stopBackground()
        var units = anchor.units
        if start.line >= anchor.line {
            for i in anchor.line..<start.line { units += lines[i].count + 1 }
        } else {
            for i in start.line..<anchor.line { units -= lines[i].count + 1 }
        }
        anchor = (start.line, units)   // nothing above the edit changes, so this holds for the next one
        pendingStart = UInt32((units + start.col) * 2)
    }

    /// What a keystroke may spend re-parsing before the frame is drawn anyway: 15 ms, about one frame.
    private static let editBudget: UInt64 = {
        (ProcessInfo.processInfo.environment["MODEST_PARSE_BUDGET_US"].flatMap { UInt64($0) } ?? 15_000) * 1000
    }()

    /// The buffer replaced start..<oldEnd (`removed` UTF-16 units) with text now ending at newEnd.
    ///
    /// The re-parse is incremental and normally takes well under a millisecond. When it does not fit the
    /// budget, the tree on screen is still the old one with this edit applied to it — every colour has
    /// moved with its text, so nothing jumps — and the parse is finished in the background.
    func edit(start: Pos, oldEnd: Pos, removed: Int, inserted: Int, newEnd: Pos, lines: TextLines) {
        if pendingStart == nil { stopBackground() }
        let startByte = pendingStart ?? SyntaxTree.offset(start, lines)
        pendingStart = nil
        queue.sync {
            lock.lock()
            let old = tree
            lock.unlock()
            if let old {   // (checked again below; the edit has to be applied before anything else reads the tree)
                var e = TSInputEdit(start_byte: startByte, old_end_byte: startByte + UInt32(removed * 2), new_end_byte: startByte + UInt32(inserted * 2),
                                    start_point: TSPoint(row: UInt32(start.line), column: UInt32(start.col * 2)),
                                    old_end_point: TSPoint(row: UInt32(oldEnd.line), column: UInt32(oldEnd.col * 2)),
                                    new_end_point: TSPoint(row: UInt32(newEnd.line), column: UInt32(newEnd.col * 2)))
                ts_tree_edit(old, &e)
            }
            guard let old else {   // nothing parsed yet (a large file still being read): begin again with this text
                parseInBackground(lines)
                return
            }
            let reader = Reader(lines)
            // Where the last re-parse did not fit the budget, the next will not either: do not wait for it.
            if let new = parse(reader, old: old, Budget(nanoseconds: slow ? min(SyntaxTree.editBudget, Self.slowEditNanoseconds) : SyntaxTree.editBudget)) {
                slow = false
                var count: UInt32 = 0
                let changed = ts_tree_get_changed_ranges(old, new, &count)
                lock.lock()
                tree = new
                version += 1
                repaint(new, from: start.line, old: oldEnd.line, new: newEnd.line, UnsafeBufferPointer(start: changed, count: Int(count)), lines)
                lock.unlock()
                free(changed)
                ts_tree_delete(old)
                return
            }
            // Out of time. The parser goes on reading `old`; the screen gets its own copy of it.
            slow = true
            lock.lock()
            tree = ts_tree_copy(old)
            version += 1
            lock.unlock()
            unfinished = old
            let g = generation, rest = Budget(nanoseconds: 0)
            background = rest
            self.reader = reader
            queue.async { [weak self] in
                guard let self else { return }
                guard let old = self.unfinished else { return }
                let new = self.parse(reader, old: old, rest)   // resumes
                guard let new, !rest.cancelled else {          // cancelled: the next edit cleans up
                    if let new { ts_tree_delete(new) }
                    return
                }
                self.lock.lock()
                let current = self.generation == g
                let shown = self.tree
                if current { self.tree = new; self.version += 1 }
                self.lock.unlock()
                if current {
                    if let shown { ts_tree_delete(shown) }
                    ts_tree_delete(old)
                    self.unfinished = nil
                    DispatchQueue.main.async { self.onParsed?() }
                } else {
                    ts_tree_delete(new)
                }
            }
        }
    }

    /// The kinds of one line's characters, or nil while there is no tree yet.
    func kinds(_ line: Int, _ lines: TextLines) -> [UInt8]? {
        lock.lock()
        defer { lock.unlock() }
        guard let tree else { return nil }
        if cacheVersion != version || line < cacheFirst || line >= cacheFirst + cache.count {
            cacheFirst = max(0, line - 20)
            let last = min(lines.count - 1, line + 160)
            cache = (cacheFirst...last).map { [UInt8](repeating: 0, count: lines[$0].count) }
            cacheVersion = version
            paint(tree, lines, cacheFirst, cacheFirst + cache.count - 1)
        }
        return cache[line - cacheFirst]
    }

    /// After an edit, colours again only the lines it could have changed: those it rewrote (start...old became
    /// start...new) and those where the new tree differs from the old. Typing a character is a line or two,
    /// not the whole cache; an edit that is not wholly inside the cache leaves it stale, to be made anew.
    private func repaint(_ tree: OpaquePointer, from start: Int, old: Int, new: Int, _ changed: UnsafeBufferPointer<TSRange>, _ lines: TextLines) {
        guard cacheVersion == version - 1, start >= cacheFirst, old < cacheFirst + cache.count, new < lines.count else { return }
        cache.replaceSubrange((start - cacheFirst)...(old - cacheFirst), with: (start...new).map { [UInt8](repeating: 0, count: lines[$0].count) })
        let last = cacheFirst + cache.count - 1
        var first = start, end = new
        for r in changed where Int(r.start_point.row) <= last && Int(r.end_point.row) >= cacheFirst {
            first = min(first, max(Int(r.start_point.row), cacheFirst))
            end = max(end, min(Int(r.end_point.row), last))
        }
        for row in first...end { cache[row - cacheFirst] = [UInt8](repeating: 0, count: lines[row].count) }
        cacheVersion = version
        paint(tree, lines, first, end)
        if SyntaxTree.checksRepaint {   // MODEST_CHECK_PAINT=1: the same lines coloured from nothing must come out the same
            let partial = cache
            cache = (cacheFirst...last).map { [UInt8](repeating: 0, count: lines[$0].count) }
            paint(tree, lines, cacheFirst, last)
            let wrong = cache.indices.filter { cache[$0] != partial[$0] }.map { $0 + cacheFirst + 1 }
            FileHandle.standardError.write("repaint \(first + 1)-\(end + 1) of \(cacheFirst + 1)-\(last + 1): \(wrong.isEmpty ? "same" : "DIFFERS at \(wrong)")\n".data(using: .utf8)!)
        }
    }
    private static let checksRepaint = ProcessInfo.processInfo.environment["MODEST_CHECK_PAINT"] != nil

    /// Colours the cached lines first...last, which are blank.
    private func paint(_ tree: OpaquePointer, _ lines: TextLines, _ first: Int, _ last: Int) {
        ts_query_cursor_set_point_range(cursor, TSPoint(row: UInt32(first), column: 0), TSPoint(row: UInt32(last + 1), column: 0))
        ts_query_cursor_exec(cursor, set.query, ts_tree_root_node(tree))
        struct Span { var length: UInt32; var pattern: UInt16; var kind: UInt8; var from: TSPoint; var to: TSPoint }
        var spans = [Span]()
        var match = TSQueryMatch()
        var index: UInt32 = 0
        while ts_query_cursor_next_capture(cursor, &match, &index) {
            let capture = match.captures[Int(index)]
            let kind = set.kinds[Int(capture.index)]
            guard kind != 255, holds(match, lines) else { continue }
            let node = capture.node
            spans.append(Span(length: ts_node_end_byte(node) - ts_node_start_byte(node), pattern: match.pattern_index, kind: kind,
                              from: ts_node_start_point(node), to: ts_node_end_point(node)))
        }
        // Wide nodes first, and of equal ones the earlier pattern first: the narrowest and latest capture wins.
        spans.sort { $0.length != $1.length ? $0.length > $1.length : $0.pattern < $1.pattern }
        for s in spans {
            let fromRow = max(Int(s.from.row), first), toRow = min(Int(s.to.row), last)
            guard fromRow <= toRow else { continue }
            for row in fromRow...toRow {
                let count = cache[row - cacheFirst].count
                let a = row == Int(s.from.row) ? min(Int(s.from.column) / 2, count) : 0
                let b = row == Int(s.to.row) ? min(Int(s.to.column) / 2, count) : count
                if a < b { cache[row - cacheFirst].replaceSubrange(a..<b, with: repeatElement(s.kind, count: b - a)) }
            }
        }
    }

    // MARK: Predicates (#eq?, #match?, #any-of? and their negations; the rest always hold)

    private func text(_ arg: QuerySet.Arg, _ match: TSQueryMatch, _ lines: TextLines) -> String? {
        switch arg {
        case .string(let s): return s
        case .capture(let id):
            for i in 0..<Int(match.capture_count) where match.captures[i].index == id {
                let node = match.captures[i].node
                let from = ts_node_start_point(node), to = ts_node_end_point(node)
                guard Int(from.row) < lines.count else { return nil }
                let l = lines[Int(from.row)]
                let a = min(Int(from.column) / 2, l.count), b = to.row == from.row ? min(Int(to.column) / 2, l.count) : l.count
                return String(decoding: l[a..<max(a, b)], as: UTF16.self)   // a node's first line is enough for these tests
            }
            return nil
        }
    }

    private func holds(_ match: TSQueryMatch, _ lines: TextLines) -> Bool {
        for p in set.predicates[Int(match.pattern_index)] {
            guard let first = p.args.first, let subject = text(first, match, lines) else { continue }
            let negated = p.name.hasPrefix("not-")
            var result = true
            switch negated ? String(p.name.dropFirst(4)) : p.name {
            case "eq?":
                result = p.args.count > 1 && text(p.args[1], match, lines) == subject
            case "match?", "lua-match?":
                guard let regex = p.regex else { continue }
                result = regex.firstMatch(in: subject, range: NSRange(location: 0, length: subject.utf16.count)) != nil
            case "any-of?":
                result = p.args.dropFirst().contains { if case .string(let s) = $0 { return s == subject }; return false }
            default:
                continue
            }
            if result == negated { return false }
        }
        return true
    }
}

/// A place the text does not parse; start == end where something is missing.
struct SyntaxError {
    static let displayLimit = 300
    var start: Pos, end: Pos
    var message: String
}

// MARK: Structure

/// Questions about the shape of the code, answered from the tree in buffer positions. All return nil
/// (or nothing) while there is no tree.
extension SyntaxTree {
    private static let closers: [String: String] = ["(": ")", "[": "]", "{": "}", "<": ">"]

    private func point(_ p: Pos) -> TSPoint { TSPoint(row: UInt32(p.line), column: UInt32(p.col * 2)) }
    private func pos(_ p: TSPoint) -> Pos { Pos(Int(p.row), Int(p.column) / 2) }
    private func range(_ n: TSNode) -> (Pos, Pos) { (pos(ts_node_start_point(n)), pos(ts_node_end_point(n))) }
    private func type(_ n: TSNode) -> String { String(cString: ts_node_type(n)) }

    private func withRoot<T>(_ body: (TSNode) -> T?) -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard let tree else { return nil }
        return body(ts_tree_root_node(tree))
    }

    /// The node around a..<b and each of its ancestors, innermost first, without repeats.
    func ranges(enclosing a: Pos, _ b: Pos) -> [(Pos, Pos)] {
        withRoot { root in
            var out = [(Pos, Pos)]()
            var node = ts_node_descendant_for_point_range(root, point(a), point(b))
            while !ts_node_is_null(node) {
                let r = range(node)
                if out.last.map({ $0.0 != r.0 || $0.1 != r.1 }) ?? true { out.append(r) }
                node = ts_node_parent(node)
            }
            return out
        } ?? []
    }

    /// The bracket at p and its partner, as (opening, closing) positions.
    func bracketPair(at p: Pos) -> (Pos, Pos)? {
        withRoot { root in
            let leaf = ts_node_descendant_for_point_range(root, point(p), point(Pos(p.line, p.col + 1)))
            guard !ts_node_is_null(leaf), range(leaf).0 == p else { return nil }
            let kind = type(leaf), parent = ts_node_parent(leaf)
            guard !ts_node_is_null(parent) else { return nil }
            let count = ts_node_child_count(parent)
            if let closer = SyntaxTree.closers[kind] {
                for i in stride(from: Int(count) - 1, through: 0, by: -1) {
                    let child = ts_node_child(parent, UInt32(i))
                    if type(child) == closer, range(child).0 > p { return (p, range(child).0) }
                }
            } else if let opener = SyntaxTree.closers.first(where: { $0.value == kind })?.key {
                for i in 0..<count {
                    let child = ts_node_child(parent, i)
                    if type(child) == opener, range(child).0 < p { return (range(child).0, p) }
                }
            }
            return nil
        }
    }

    /// The tag p is in and its partner, in XML and HTML: where the name of each stands. nil for a tag that closes itself
    /// or has lost its partner.
    func tagPair(at p: Pos) -> (open: (Pos, Pos), close: (Pos, Pos))? {
        withRoot { root in
            var node = ts_node_descendant_for_point_range(root, point(p), point(Pos(p.line, p.col + 1)))
            var climbed = 0
            while !ts_node_is_null(node), climbed < 6, !SyntaxTree.tags.contains(type(node)) { node = ts_node_parent(node); climbed += 1 }
            guard !ts_node_is_null(node), SyntaxTree.tags.contains(type(node)) else { return nil }
            let element = ts_node_parent(node)
            guard !ts_node_is_null(element) else { return nil }
            func name(_ tag: TSNode) -> (Pos, Pos)? {
                for i in 0..<ts_node_child_count(tag) {
                    let child = ts_node_child(tag, i)
                    if type(child) == "Name" || type(child) == "tag_name" { return range(child) }
                }
                return nil
            }
            var open: (Pos, Pos)?, close: (Pos, Pos)?
            for i in 0..<ts_node_child_count(element) {
                let child = ts_node_child(element, i)
                switch type(child) {
                case "STag", "start_tag": if open == nil { open = name(child) }
                case "ETag", "end_tag": close = name(child)
                default: break
                }
            }
            guard let open, let close else { return nil }
            return (open, close)
        }
    }
    private static let tags: Set<String> = ["STag", "ETag", "start_tag", "end_tag"]

    /// The innermost bracket pair with p between its brackets.
    func brackets(around p: Pos) -> (Pos, Pos)? {
        withRoot { root in
            var node = ts_node_descendant_for_point_range(root, point(p), point(p))
            while !ts_node_is_null(node) {
                let count = ts_node_child_count(node)
                for i in 0..<count {
                    let open = ts_node_child(node, i)
                    guard let closer = SyntaxTree.closers[type(open)], closer != ">", range(open).0 < p else { continue }
                    for j in stride(from: Int(count) - 1, to: Int(i), by: -1) {
                        let close = ts_node_child(node, UInt32(j))
                        if type(close) == closer, range(close).0 >= p { return (range(open).0, range(close).0) }
                    }
                }
                node = ts_node_parent(node)
            }
            return nil
        }
    }

    /// The comment p is in.
    func comment(at p: Pos) -> (Pos, Pos)? {
        withRoot { root in
            var node = ts_node_descendant_for_point_range(root, point(p), point(p))
            while !ts_node_is_null(node) {
                if type(node).contains("comment") { return range(node) }
                node = ts_node_parent(node)
            }
            return nil
        }
    }

    /// The places the text does not parse, in order: what is there that should not be, and what is not there
    /// that should. A stretch that runs over lines is reported on its first.
    func errors(_ lines: TextLines, limit: Int = SyntaxError.displayLimit) -> [SyntaxError] {
        withRoot { root in
            var out = [SyntaxError]()
            var cursor = ts_tree_cursor_new(root)
            defer { ts_tree_cursor_delete(&cursor) }
            walk: while out.count < limit {
                let node = ts_tree_cursor_current_node(&cursor)
                var descend = false
                if ts_node_is_missing(node) {
                    let at = pos(ts_node_start_point(node)), name = type(node)
                    let expected = ts_node_is_named(node) ? name.replacingOccurrences(of: "_", with: " ") : "\"\(name)\""
                    out.append(SyntaxError(start: at, end: at, message: String(localized: .syntaxMissing(expected))))
                } else if ts_node_is_error(node) {
                    var (a, b) = range(node)
                    if a.line < lines.count {
                        if b.line > a.line { b = Pos(a.line, lines[a.line].count) }
                        let text = String(decoding: lines[a.line][min(a.col, lines[a.line].count)..<min(b.col, lines[a.line].count)].prefix(Self.errorPreviewUnits), as: UTF16.self)
                            .trimmingCharacters(in: .whitespaces)
                        out.append(SyntaxError(start: a, end: b, message: text.isEmpty ? String(localized: .syntaxSyntaxError) : String(localized: .syntaxUnexpected(text))))
                    }
                } else {
                    descend = ts_node_has_error(node)
                }
                if descend && ts_tree_cursor_goto_first_child(&cursor) { continue }
                while !ts_tree_cursor_goto_next_sibling(&cursor) {
                    if !ts_tree_cursor_goto_parent(&cursor) { break walk }
                }
            }
            return out
        } ?? []
    }

    /// Whether p is in a string or a comment, where brackets and keywords are only text.
    func isInert(at p: Pos) -> Bool {
        withRoot { root in
            var node = ts_node_descendant_for_point_range(root, point(p), point(p))
            while !ts_node_is_null(node) {
                let t = type(node)
                if t.contains("comment") || t.contains("string") { return true }
                node = ts_node_parent(node)
            }
            return false
        } ?? false
    }

    /// For moving a statement: the rows of the construct that `line` belongs to and of its neighbour in the
    /// given direction. `content` is the line's text from its first to past its last non-blank character.
    /// Both must fill their lines (but for a trailing "," or ";"), or there is nothing to move as a unit.
    func statement(onLine line: Int, content: Range<Int>, down: Bool, lines: TextLines) -> (rows: ClosedRange<Int>, neighbour: ClosedRange<Int>)? {
        withRoot { root in
            var node = ts_node_descendant_for_point_range(root, point(Pos(line, content.lowerBound)), point(Pos(line, content.upperBound)))
            guard !ts_node_is_null(node) else { return nil }
            // The outermost node spanning the same rows: `foo()` -> the statement that is just that call.
            while true {
                let parent = ts_node_parent(node)
                guard !ts_node_is_null(parent), ts_node_start_point(parent).row == ts_node_start_point(node).row,
                      ts_node_end_point(parent).row == ts_node_end_point(node).row, !ts_node_is_null(ts_node_parent(parent)) else { break }
                node = parent
            }
            func rows(_ n: TSNode) -> ClosedRange<Int>? {
                let (a, b) = range(n)
                guard a.line < lines.count, b.line < lines.count else { return nil }
                let first = lines[a.line], last = lines[b.line]
                guard !first[..<min(a.col, first.count)].contains(where: { $0 != 32 && $0 != 9 }),
                      !last[min(b.col, last.count)...].contains(where: { $0 != 32 && $0 != 9 && $0 != 44 && $0 != 59 }) else { return nil }
                // A node ending at column 0 of the next row (it took the line break) ends on the row before.
                return a.line...(b.col == 0 && b.line > a.line ? b.line - 1 : b.line)
            }
            // A bare token ("}", "else") is not a construct: its named neighbour would be what it closes.
            guard ts_node_is_named(node), !ts_node_is_null(ts_node_parent(node)), let own = rows(node) else { return nil }
            let sibling = down ? ts_node_next_named_sibling(node) : ts_node_prev_named_sibling(node)
            guard !ts_node_is_null(sibling), let other = rows(sibling), !own.overlaps(other) else { return nil }
            return (own, other)
        }
    }
}

// MARK: Languages inside a language

extension SyntaxTree {
    /// A range with a separate syntax tree inside the host document.
    struct Embedded {
        var start: Pos, end: Pos
        var language: CodeLanguage
    }

    /// Changes whenever the tree does — an edit, or a parse coming back.
    var stamp: Int {
        lock.lock()
        defer { lock.unlock() }
        return tree == nil ? -1 : version
    }

    /// HTML script and style contents, or inline JSON in HTTP requests and responses.
    func embedded(_ lines: TextLines) -> [Embedded] {
        guard language == .html || language == .http else { return [] }
        return withRoot { root in
            var out = [Embedded]()
            var cursor = ts_tree_cursor_new(root)
            defer { ts_tree_cursor_delete(&cursor) }
            walk: while true {
                let node = ts_tree_cursor_current_node(&cursor)
                let kind = type(node)
                var descend = true
                if language == .http && (kind == "json_body" || kind == "raw_body") {
                    descend = false
                    // Compact JSON is a raw_body in tree-sitter-http.
                    let (a, b) = range(node)
                    if a.line < lines.count, let first = lines[a.line].dropFirst(a.col).first(where: { $0 > 32 }),
                       first == 123 || first == 91 {
                        out.append(Embedded(start: a, end: b, language: .json))
                    }
                } else if kind == "script_element" || kind == "style_element" {
                    descend = false
                    var tag = "", inside: TSNode?
                    for i in 0..<ts_node_named_child_count(node) {
                        let child = ts_node_named_child(node, i)
                        switch type(child) {
                        case "start_tag": tag = SyntaxTree.text(child, lines, limit: 300).lowercased()
                        case "raw_text": inside = child
                        default: break
                        }
                    }
                    var language: CodeLanguage? = kind == "style_element" ? .css : .javascript
                    if kind == "script_element", tag.contains("type=") {
                        if tag.contains("json") { language = .json }
                        else if !["javascript", "ecmascript", "module", "jsx", "babel"].contains(where: tag.contains) { language = nil }
                    }
                    if let inside, let language {
                        let (a, b) = range(inside)
                        out.append(Embedded(start: a, end: b, language: language))
                    }
                }
                if descend && ts_tree_cursor_goto_first_child(&cursor) { continue }
                while !ts_tree_cursor_goto_next_sibling(&cursor) {
                    guard ts_tree_cursor_goto_parent(&cursor) else { break walk }
                }
            }
            return out
        } ?? []
    }
}

// MARK: Names

/// What Go to Declaration needs of a file, read off its tree in one walk: the names it declares, and the
/// text of its import and re-export statements.
struct FileOutline {
    struct Declaration {
        var name: String
        var at: Pos
        var depth: Int            // how many scopes it sits in: 1 at the top of the file
        var scope: (Pos, Pos)     // where the name can be seen from
        var local: Bool           // inside a function: nothing outside this file can mean it
    }
    var declarations = [Declaration]()
    var imports = [String]()
    var requires = [String]()     // `x = require('…')`, from the name on
    var reexports = [String]()    // `export … from '…'`
    var defaultExport: (at: Pos, name: String?)?
}

extension SyntaxTree {
    /// The name under p, or the string it is in: its columns, and the string's text without the quotes.
    struct Symbol {
        var cols: Range<Int>
        var path: String?
    }

    func symbol(at p: Pos, _ lines: TextLines) -> Symbol? {
        withRoot { root in
            guard p.line < lines.count else { return nil }
            let l = lines[p.line]
            var node = ts_node_descendant_for_point_range(root, point(p), point(Pos(p.line, p.col + 1)))
            guard !ts_node_is_null(node) else { return nil }
            var string: TSNode?, up = node
            for _ in 0..<3 where !ts_node_is_null(up) {
                let t = type(up)
                if t.contains("comment") { return nil }
                // What a string interpolates — "$name", "${a.b}", `${x}`, "\(x)" — is code: a name in it is a name.
                if t.contains("interpolat") || t == "template_substitution" { break }
                if t.contains("string") { string = up }
                up = ts_node_parent(up)
            }
            if let string {
                let (a, b) = range(string)
                guard a.line == b.line else { return nil }
                var lo = a.col, hi = min(b.col, l.count)
                func quote(_ c: UInt16) -> Bool { c == 34 || c == 39 || c == 96 }
                while lo < hi && quote(l[lo]) { lo += 1 }
                while hi > lo && quote(l[hi - 1]) { hi -= 1 }
                guard lo < hi, p.col >= lo, p.col < hi, hi - lo <= 300, !l[lo..<hi].contains(where: { $0 <= 32 || $0 == 36 }) else { return nil }
                return Symbol(cols: lo..<hi, path: String(decoding: l[lo..<hi], as: UTF16.self))
            }
            if !ts_node_is_named(node) { node = ts_node_parent(node) }   // a soft keyword used as a name
            guard !ts_node_is_null(node), SyntaxTree.isName(node) else { return nil }
            let (a, b) = range(node)
            guard a.line == p.line, b.line == p.line, a.col < b.col, b.col <= l.count else { return nil }
            return Symbol(cols: a.col..<b.col, path: nil)
        }
    }

    fileprivate static func isName(_ n: TSNode) -> Bool {
        guard ts_node_is_named(n) else { return false }
        let t = String(cString: ts_node_type(n))
        return t.contains("identifier") || t == "constant"
    }

    private static let declaring: UInt8 = 1, scoping: UInt8 = 2, importing: UInt8 = 4, exporting: UInt8 = 8, enumBody: UInt8 = 16, callable: UInt8 = 32

    /// What a kind of node is to the outline, by the name the grammars give it.
    private static func role(_ t: String) -> UInt8 {
        if t == "import_declaration" || t == "import_header" || t == "import_statement" { return importing }
        if t.hasPrefix("package_") { return 0 }
        var r: UInt8 = 0
        // A parameter list is not a scope of its own: its names belong to the function around it.
        if t.contains("parameters") { return 0 }
        if t == "export_statement" { r |= exporting }
        if t == "enum_body" { r |= enumBody }
        if ["_declaration", "_definition", "_declarator", "_item", "_signature", "_spec"].contains(where: { t.hasSuffix($0) })
            || ["enum_constant", "enum_entry", "type_alias", "class_parameter"].contains(t) || (t.hasSuffix("parameter") && t != "type_parameter") { r |= declaring }
        if ["body", "block", "function", "method", "lambda", "class", "catch"].contains(where: { t.contains($0) }) || t.hasPrefix("for_") { r |= scoping }
        if ["function", "method", "lambda", "secondary_constructor", "constructor_declaration", "anonymous_initializer"].contains(where: { t.contains($0) }) { r |= scoping | callable }
        return r
    }

    /// The node that names a declaration: its `name` field, or in grammars without fields (Kotlin) the
    /// first name among its children, before the declaration's value or body begins.
    private static func name(of node: TSNode) -> TSNode? {
        for field in ["name", "pattern", "declarator"] {
            let n = ts_node_child_by_field_name(node, field, UInt32(field.utf8.count))
            guard !ts_node_is_null(n) else { continue }
            if isName(n) { return n }
            if ts_node_named_child_count(n) == 1 {   // Swift wraps the name in a pattern
                let inner = ts_node_named_child(n, 0)
                if isName(inner), ts_node_child_count(inner) == 0 { return inner }
            }
            return nil
        }
        for i in 0..<ts_node_child_count(node) {
            let c = ts_node_child(node, i)
            if isName(c) { return c }
            if !ts_node_is_named(c), let t = ts_node_type(c), [61, 58, 40, 123].contains(t.pointee) { return nil }   // = : ( {
        }
        return nil
    }

    fileprivate static func text(_ node: TSNode, _ lines: TextLines, limit: Int = 4000) -> String {
        let a = ts_node_start_point(node), b = ts_node_end_point(node)
        var out = [UInt16]()
        var row = Int(a.row)
        while row <= Int(b.row), row < lines.count, out.count < limit {
            let l = lines[row]
            let lo = min(l.count, row == Int(a.row) ? Int(a.column) / 2 : 0), hi = min(l.count, row == Int(b.row) ? Int(b.column) / 2 : l.count)
            if lo < hi { out.append(contentsOf: l[lo..<hi]) }
            if row < Int(b.row) { out.append(10) }
            row += 1
        }
        return String(decoding: out, as: UTF16.self)
    }

    /// Parses text that is not in an editor — a file on disk — and reads its outline. Any thread.
    static func outline(_ lines: TextLines, _ language: CodeLanguage) -> FileOutline? {
        guard let parser = ts_parser_new() else { return nil }
        defer { ts_parser_delete(parser) }
        let reader = Reader(lines)
        guard ts_parser_set_language(parser, language.grammar), let tree = ts_parser_parse(parser, nil, reader.input) else { return nil }
        defer { ts_tree_delete(tree) }
        func pos(_ p: TSPoint) -> Pos { Pos(Int(p.row), Int(p.column) / 2) }
        var out = FileOutline()
        var roles = [UInt8?](repeating: nil, count: Int(ts_language_symbol_count(language.grammar)) + 1)
        let root = ts_tree_root_node(tree)
        var scopes = [(range: (Pos, Pos), depth: Int, callable: Bool)]()
        scopes.append(((pos(ts_node_start_point(root)), pos(ts_node_end_point(root))), -1, false))
        var cursor = ts_tree_cursor_new(root)
        defer { ts_tree_cursor_delete(&cursor) }
        var depth = 0
        func declare(_ n: TSNode) {
            out.declarations.append(.init(name: text(n, lines, limit: 200), at: pos(ts_node_start_point(n)), depth: scopes.count, scope: scopes[scopes.count - 1].range,
                                                 local: scopes.contains { $0.callable }))
        }
        walk: while true {
            let node = ts_tree_cursor_current_node(&cursor)
            while scopes.count > 1 && scopes[scopes.count - 1].depth >= depth { scopes.removeLast() }
            var descend = true
            if ts_node_is_named(node) {
                let symbol = Int(ts_node_symbol(node))
                let r: UInt8
                if symbol < roles.count, let known = roles[symbol] { r = known } else {
                    r = role(String(cString: ts_node_type(node)))
                    if symbol < roles.count { roles[symbol] = r }
                }
                if r & importing != 0 {
                    out.imports.append(text(node, lines))
                    descend = false
                }
                if r & exporting != 0 {
                    if !ts_node_is_null(ts_node_child_by_field_name(node, "source", 6)) { out.reexports.append(text(node, lines)) }
                    for i in 0..<ts_node_child_count(node) where String(cString: ts_node_type(ts_node_child(node, i))) == "default" {
                        let value = ts_node_child_by_field_name(node, "value", 5)
                        out.defaultExport = (pos(ts_node_start_point(node)), !ts_node_is_null(value) && isName(value) ? text(value, lines, limit: 200) : nil)
                    }
                }
                if r & enumBody != 0 {   // TypeScript's enum members are bare names
                    for i in 0..<ts_node_named_child_count(node) {
                        let c = ts_node_named_child(node, i)
                        if isName(c) { declare(c) }
                    }
                }
                if r & declaring != 0 {
                    if let n = name(of: node) { declare(n) }
                    let value = ts_node_child_by_field_name(node, "value", 5)
                    if !ts_node_is_null(value) {
                        let call = text(value, lines, limit: 16)
                        if call.hasPrefix("require(") || call.hasPrefix("await import(") || call.hasPrefix("import(") { out.requires.append(text(node, lines)) }
                    }
                }
                if r & scoping != 0 { scopes.append(((pos(ts_node_start_point(node)), pos(ts_node_end_point(node))), depth, r & callable != 0)) }
            }
            if descend && ts_tree_cursor_goto_first_child(&cursor) { depth += 1; continue }
            while !ts_tree_cursor_goto_next_sibling(&cursor) {
                guard ts_tree_cursor_goto_parent(&cursor) else { break walk }
                depth -= 1
            }
        }
        return out
    }

    /// Every place the text uses a name as a name — not in a comment, not in a string. Any thread.
    static func occurrences(of name: String, in lines: TextLines, _ language: CodeLanguage) -> [Pos] {
        guard let parser = ts_parser_new() else { return [] }
        defer { ts_parser_delete(parser) }
        let reader = Reader(lines)
        guard ts_parser_set_language(parser, language.grammar), let tree = ts_parser_parse(parser, nil, reader.input) else { return [] }
        defer { ts_tree_delete(tree) }
        let wanted = Array(name.utf16)
        var out = [Pos]()
        var cursor = ts_tree_cursor_new(ts_tree_root_node(tree))
        defer { ts_tree_cursor_delete(&cursor) }
        walk: while true {
            let node = ts_tree_cursor_current_node(&cursor)
            if Int(ts_node_end_byte(node) - ts_node_start_byte(node)) == wanted.count * 2, isName(node) {
                let a = ts_node_start_point(node), row = Int(a.row), col = Int(a.column) / 2
                if row < lines.count, col + wanted.count <= lines[row].count, lines[row][col..<(col + wanted.count)].elementsEqual(wanted),
                   out.last != Pos(row, col) { out.append(Pos(row, col)) }
            }
            if ts_tree_cursor_goto_first_child(&cursor) { continue }
            while !ts_tree_cursor_goto_next_sibling(&cursor) {
                guard ts_tree_cursor_goto_parent(&cursor) else { break walk }
            }
        }
        return out
    }
}
