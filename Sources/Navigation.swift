import Foundation
import Synchronization

/// Go to Declaration without a compiler or an index. Tree-sitter says what is under the pointer and what
/// each file declares and imports; which file a name lives in is worked out here — a package is a folder,
/// a module is a path — and, failing that, by looking through the project for a file that declares it.
/// Everything that touches the disk runs on `queue`, never on the main thread.
enum Navigation {
    struct Target: Equatable {
        var url: URL
        var line: Int?      // 0-based; nil: the file, wherever it was left
        var column = 0
        var text = ""       // the line there, for a list of places to choose from
    }

    /// Where a name leads. One place is gone to at once, several are offered as a list. On a declaration
    /// itself the places are those that use it — found only when asked for, which costs a walk of the project.
    struct Result {
        var name = ""
        var targets = [Target]()
        var usages = false
        var web: URL?       // a page for the browser, from a link in Markdown
        var leadsSomewhere: Bool { usages || !targets.isEmpty || web != nil }
    }

    /// Where a link written in a Markdown file leads: a page (http, https) for the browser, or a file that is
    /// there — beside the one with the link, or for a path from "/" in the open folder too, as on GitHub.
    /// `#L12` is a line of it; `#a-heading` alone is a heading of this file. Any other scheme leads nowhere.
    static func markdown(_ to: String, in lines: TextLines, file: URL?, folder: URL?) -> Result? {
        let to = to.trimmingCharacters(in: .whitespaces)
        if to.lowercased().hasPrefix("http://") || to.lowercased().hasPrefix("https://") {
            let url = URL(string: to) ?? to.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap { URL(string: $0) }
            return url.map { Result(name: to, web: $0) }
        }
        var path = to, fragment = ""
        if let hash = path.firstIndex(of: "#") { fragment = String(path[path.index(after: hash)...]); path = String(path[..<hash]) }
        if path.lowercased().hasPrefix("file://") {
            path = URL(string: path)?.path ?? ""
        } else if path.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) != nil {
            return nil   // ftp:, mailto: and the rest
        }
        path = path.removingPercentEncoding ?? path
        if path.isEmpty {   // "#a-heading": here
            guard let file, !fragment.isEmpty else { return nil }
            let wanted = (fragment.removingPercentEncoding ?? fragment).lowercased()
            guard let line = lines.firstIndex(where: { $0.first == 35 && MarkdownLink.anchor(of: $0) == wanted }) else { return nil }
            return Result(name: to, targets: [Target(url: file, line: line)])
        }
        var candidates = [URL]()
        if path.hasPrefix("/") {
            candidates.append(URL(fileURLWithPath: path))
            if let folder { candidates.append(folder.appendingPathComponent(String(path.dropFirst()))) }
        } else if path.hasPrefix("~") {
            candidates.append(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        } else if let file {
            candidates.append(file.deletingLastPathComponent().appendingPathComponent(path))
        }
        var isDirectory: ObjCBool = false
        guard let url = candidates.map(\.standardizedFileURL).first(where: { FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDirectory) && !isDirectory.boolValue }) else { return nil }
        let line = fragment.range(of: "^L[0-9]+", options: .regularExpression).flatMap { Int(fragment[$0].dropFirst()) }
        return Result(name: to, targets: [Target(url: url, line: line.map { max(0, $0 - 1) })])
    }

    /// In YAML, where the alias under the position leads — `*deploy` to the `&deploy` it repeats, the nearest
    /// one above it, as YAML reads it — or, on an anchor, the places that repeat it. All in this file, known at once.
    static func yaml(in lines: TextLines, at p: Pos, file: URL?) -> (cols: Range<Int>, result: Result)? {
        guard let file, p.line < lines.count, lines.count < 500_000 else { return nil }
        let l = lines[p.line]
        func named(_ c: UInt16) -> Bool { isWordUnit(c) || c == 45 || c == 46 || c == 47 }   // letters, digits, _ and - . /
        let star: UInt16 = 42, amp: UInt16 = 38
        var s = min(p.col, l.count)
        if s < l.count, l[s] == star || l[s] == amp { s += 1 }   // on the mark itself
        while s > 0 && named(l[s - 1]) { s -= 1 }
        var e = s
        while e < l.count && named(l[e]) { e += 1 }
        guard e > s, s > 0, l[s - 1] == star || l[s - 1] == amp else { return nil }
        // The mark begins a value: after a space, a bracket or a comma, not inside a word ("a*b", a glob in a string).
        if s > 1, ![32, 9, 91, 123, 44, 58].contains(l[s - 2]) { return nil }
        if let hash = l[..<s].firstIndex(of: 35), hash == 0 || l[hash - 1] == 32 { return nil }   // in a comment
        let name = Array(l[s..<e]), alias = l[s - 1] == star
        /// The columns of the mark and the name, where the line has `mark` + name as a whole word.
        func find(_ mark: UInt16, in line: [UInt16]) -> Int? {
            var i = 0
            while i + name.count < line.count {
                if line[i] == mark, Array(line[(i + 1)...(i + name.count)]) == name, i + 1 + name.count == line.count || !named(line[i + 1 + name.count]) { return i }
                i += 1
            }
            return nil
        }
        func place(_ i: Int, _ col: Int) -> Target {
            Target(url: file, line: i, column: col, text: String(decoding: lines[i], as: UTF16.self).trimmingCharacters(in: .whitespaces))
        }
        var targets = [Target]()
        if alias {
            let order = Array(stride(from: p.line, through: 0, by: -1)) + Array((p.line + 1)..<lines.count)
            for i in order { if let col = find(amp, in: lines[i]) { targets = [place(i, col)]; break } }
        } else {
            for i in 0..<lines.count { if let col = find(star, in: lines[i]) { targets.append(place(i, col)) } }
        }
        guard !targets.isEmpty else { return nil }
        return ((s - 1)..<e, Result(name: String(decoding: name, as: UTF16.self), targets: targets))
    }

    /// What is under the pointer, taken on the main thread; the lines are the buffer's own (copy on write).
    struct Query {
        var lines: TextLines
        var language: CodeLanguage
        var at: Pos
        var cols: Range<Int>       // what a link would underline
        var word = ""
        var chain = [String]()     // the dotted names that end in the word: java, net, URI
        var path: String?          // the text of the string under the pointer, when it is in one
        var file: URL?, folder: URL?
        var wantUsages = false     // ⌘-click, not just the pointer over it
    }

    /// Lets the editor drop a search whose answer it no longer wants.
    final class Ticket: Sendable {
        private let stopped = Atomic(false)
        var cancelled: Bool {
            get { stopped.load(ordering: .relaxed) }
            set { stopped.store(newValue, ordering: .relaxed) }
        }
    }

    private static let queue = DispatchQueue(label: "modest.navigation", qos: .userInitiated)

    static func resolve(_ q: Query, ticket: Ticket, then: @escaping @MainActor (Result) -> Void) {
        queue.async {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = ticket.cancelled ? Result() : Resolver(q, ticket).run()
            Trace.mark(String(format: "declaration of %@: %.1f ms", q.path ?? q.word, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6))
            DispatchQueue.main.async { then(ticket.cancelled ? Result() : result) }
        }
    }

    static func query(_ lines: TextLines, _ language: Language, at p: Pos, symbol: SyntaxTree.Symbol?) -> Query? {
        guard case .code(let code) = language, let symbol, p.line < lines.count else { return nil }
        let l = lines[p.line]
        var q = Query(lines: lines, language: code, at: p, cols: symbol.cols)
        if let path = symbol.path {
            q.path = path
            return q
        }
        func ident(_ c: UInt16) -> Bool { isWordUnit(c) || c == 36 }
        q.word = String(decoding: l[symbol.cols], as: UTF16.self)
        q.chain = [q.word]
        var s = symbol.cols.lowerBound
        while s > 1 && l[s - 1] == 46 && ident(l[s - 2]) {
            var t = s - 2
            while t > 0 && ident(l[t - 1]) { t -= 1 }
            q.chain.insert(String(decoding: l[t..<(s - 1)], as: UTF16.self), at: 0)
            s = t
        }
        return q
    }

    // MARK: The project's files

    private final class Project {
        let root: URL
        let files: [String]             // relative to the root
        let byStem: [String: [Int]]     // "HttpClient" → HttpClient.java, HttpClient.test.ts…

        init(root: URL) {
            self.root = root
            files = Git.files(root: root) ?? ProjectFiles.walk(root)
            var stems = [String: [Int]]()
            for (i, f) in files.enumerated() {
                let name = f[(f.lastIndex(of: "/").map { f.index(after: $0) } ?? f.startIndex)...]
                stems[String(name.prefix { $0 != "." }), default: []].append(i)
            }
            byStem = stems
        }

    }

    private static let projects = ProjectCache<Project>(queue: queue)

    private static func project(_ root: URL) -> Project {
        projects.value(for: root, build: Project.init(root:))
    }

    // MARK: Resolving

    private enum Family { case jvm, script, other }

    private final class Resolver {
        private enum Limits {
            static let previewUnits = 200
            static let fileBytes = 1_500_000
            static let fileReads = 400
            static let usages = 300
            static let outlines = 256
            static let candidates = 20_000
            static let declarations = 50
        }

        let q: Query, ticket: Ticket
        let file: URL?
        let family: Family
        let extensions: Set<String>
        lazy var own: FileOutline = SyntaxTree.outline(q.lines, q.language) ?? FileOutline()
        lazy var project: Project? = file.map { f in
            let f = f.resolvingSymlinksInPath()
            if let root = Git.root(of: f) { return Navigation.project(root) }
            if let folder = q.folder?.resolvingSymlinksInPath(), f.path.hasPrefix(folder.path + "/") { return Navigation.project(folder) }
            return Navigation.project(f.deletingLastPathComponent())
        }
        private lazy var directory = project.flatMap { DocumentFile.Directory($0.root) }
        lazy var relative: String = {
            guard let file, let project else { return "" }
            let path = file.resolvingSymlinksInPath().path, base = project.root.path + "/"
            return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : ""
        }()
        private var outlines = [String: FileOutline]()
        private var parsed = 0

        init(_ q: Query, _ ticket: Ticket) {
            self.q = q
            self.ticket = ticket
            file = q.file
            switch q.language {
            case .kotlin, .java, .groovy:
                family = .jvm
                extensions = ["kt", "kts", "java", "groovy"]
            case .javascript, .typescript, .tsx:
                family = .script
                extensions = ["ts", "tsx", "js", "jsx", "mts", "cts", "mjs", "cjs"]
            default:
                family = .other
                extensions = [q.file?.pathExtension.lowercased() ?? ""]
            }
        }

        func run() -> Result {
            var result = Result(name: q.path ?? q.word)
            // On a declaration itself: the places that use it.
            if q.path == nil, let d = own.declarations.first(where: { $0.at == Pos(q.at.line, q.cols.lowerBound) && $0.name == q.word }) {
                result.usages = true
                if q.wantUsages { result.targets = described(usages(of: d)) }
                return result
            }
            var seen = Set<String>()
            let here = file?.standardizedFileURL
            result.targets = described(find().filter { t in
                if t.url.standardizedFileURL == here, t.line == nil || (t.line == q.at.line && q.cols.contains(t.column)) { return false }
                return seen.insert("\(t.url.path):\(t.line ?? -1):\(t.column)").inserted
            })
            return result
        }

        private func find() -> [Target] {
            if let path = q.path { return file.flatMap { self.path(path, from: $0) }.map { [$0] } ?? [] }
            switch family {
            case .jvm: return jvm()
            case .script: return script()
            case .other: return inFile(q.word).or { self.inProject(q.word) }
            }
        }

        /// The text of the line each place is on.
        private func described(_ targets: [Target]) -> [Target] {
            var files = [String: TextLines]()
            let here = file?.standardizedFileURL
            return targets.map { t in
                guard let line = t.line else { return t }
                var t = t
                let lines: TextLines
                if t.url.standardizedFileURL == here { lines = q.lines } else if let known = files[t.url.path] { lines = known } else {
                    lines = (try? directory?.read(t.url, limit: Limits.fileBytes - 1)).flatMap { TextBuffer.decode($0)?.buffer.lines } ?? []
                    files[t.url.path] = lines
                }
                if line < lines.count { t.text = String(String(decoding: lines[line].prefix(Limits.previewUnits), as: UTF16.self).trimmingCharacters(in: .whitespaces).prefix(120)) }
                return t
            }
        }

        /// Where a declared name is used: within its function when it is local, else wherever the project
        /// has the name — by name alone, so a namesake in another class is in the list too.
        private func usages(of d: FileOutline.Declaration) -> [Target] {
            let here = file ?? URL(fileURLWithPath: "/")
            var out = SyntaxTree.occurrences(of: d.name, in: q.lines, q.language)
                .filter { $0 != d.at && (!d.local || (d.scope.0 <= $0 && $0 <= d.scope.1)) }
                .map { Target(url: here, line: $0.line, column: $0.col) }
            guard !d.local, let project else { return out }
            var read = 0
            for path in nearest(project.files.filter(fits)) where path != relative {
                if ticket.cancelled || read > Limits.fileReads || out.count > Limits.usages { break }
                let url = project.root.appendingPathComponent(path)
                guard let data = try? directory?.read(url, limit: Limits.fileBytes - 1), data.range(of: Data(d.name.utf8)) != nil else { continue }
                let lines = TextBuffer.decode(data)?.buffer.lines ?? []
                guard case .code(let code) = Language(url: url, lines: lines) else { continue }
                read += 1
                out += SyntaxTree.occurrences(of: d.name, in: lines, code).map { Target(url: url, line: $0.line, column: $0.col) }
            }
            return out
        }

        // MARK: Declarations

        /// What a file on disk declares; nil when it is not code Modest parses, or is too big to be worth it.
        private func outline(of url: URL) -> FileOutline? {
            if let known = outlines[url.path] { return known }
            guard let data = try? directory?.read(url, limit: Limits.fileBytes - 1) else { return nil }
            let lines = TextBuffer.decode(data)?.buffer.lines ?? []
            guard case .code(let code) = Language(url: url, lines: lines), let outline = SyntaxTree.outline(lines, code) else { return nil }
            parsed += 1
            if outlines.count < Limits.outlines { outlines[url.path] = outline }
            return outline
        }

        /// The outermost declarations of the name in a file: more than one when it is overloaded.
        private func declared(_ name: String, in url: URL) -> [Target] {
            let all = outline(of: url)?.declarations.filter { $0.name == name } ?? []
            guard let depth = all.map(\.depth).min() else { return [] }
            return all.filter { $0.depth == depth }.map { Target(url: url, line: $0.at.line, column: $0.at.col) }
        }

        private func mentions(_ word: String, _ url: URL) -> Bool {
            guard let data = try? directory?.read(url, limit: Limits.fileBytes - 1) else { return false }
            return data.range(of: Data(word.utf8)) != nil
        }

        /// In the file being read: the declarations in the innermost scope that the place can see.
        private func inFile(_ name: String) -> [Target] {
            let all = own.declarations.filter { $0.name == name }
            let seen = all.filter { $0.scope.0 <= q.at && q.at <= $0.scope.1 }
            let group = seen.isEmpty ? all : seen
            guard let depth = seen.isEmpty ? group.map(\.depth).min() : group.map(\.depth).max() else { return [] }
            var best = group.filter { $0.depth == depth }
            // A local declared again further down: the one last declared before this place.
            if best.count > 1, best[0].local, let before = best.last(where: { $0.at <= q.at }) { best = [before] }
            return best.map { Target(url: file ?? URL(fileURLWithPath: "/"), line: $0.at.line, column: $0.at.col) }
        }

        /// The files nearest to the one being read first: those that share the most folders with it.
        private func nearest(_ paths: [String]) -> [String] {
            let here = relative.split(separator: "/").dropLast()
            func shared(_ p: String) -> Int {
                var n = 0
                for (a, b) in zip(here, p.split(separator: "/").dropLast()) { if a != b { break }; n += 1 }
                return n
            }
            return paths.map { ($0, shared($0)) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.count < $1.0.count }.map { $0.0 }
        }

        private func fits(_ path: String) -> Bool { extensions.contains((path as NSString).pathExtension.lowercased()) }

        /// Anywhere in the project: the files named after it that declare it, else every file that does.
        private func inProject(_ name: String) -> [Target] {
            guard let project, name.count > 1 else { return [] }
            let named = nearest((project.byStem[name] ?? []).map { project.files[$0] }.filter(fits))
            var out = named.flatMap { declared(name, in: project.root.appendingPathComponent($0)) }
            if !out.isEmpty { return out }
            if family == .jvm, let first = named.first { return [Target(url: project.root.appendingPathComponent(first))] }
            let before = parsed
            for path in nearest(project.files.filter(fits)).prefix(Limits.candidates) where path != relative {
                if ticket.cancelled || parsed - before > Limits.fileReads || out.count >= Limits.declarations { break }
                let url = project.root.appendingPathComponent(path)
                if mentions(name, url) { out += declared(name, in: url) }
            }
            return out
        }

        // MARK: Java, Kotlin, Groovy

        private struct Import { var path: [String], wildcard: Bool, alias: String? }

        private lazy var imports: [Import] = {
            guard let regex = try? NSRegularExpression(pattern: "^\\s*import\\s+(?:static\\s+)?([\\w.]+?)(\\.\\*)?(?:\\s+as\\s+(\\w+))?\\s*;?\\s*$") else { return [] }
            var out = [Import]()
            for line in own.imports {
                let s = line as NSString
                guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: s.length)) else { continue }
                out.append(Import(path: s.substring(with: m.range(at: 1)).split(separator: ".").map(String.init),
                                  wildcard: m.range(at: 2).location != NSNotFound,
                                  alias: m.range(at: 3).location != NSNotFound ? s.substring(with: m.range(at: 3)) : nil))
            }
            return out
        }()

        /// The files of a package: those in a folder whose path ends in the package's.
        private func files(inPackage package: [String]) -> [String] {
            guard let project, !package.isEmpty else { return [] }
            let dir = package.joined(separator: "/")
            return nearest(project.files.filter { f in
                guard fits(f), let slash = f.lastIndex(of: "/") else { return false }
                let d = f[..<slash]
                return d == dir || d.hasSuffix("/" + dir)
            })
        }

        /// The source file of a class named in full: a/b/C.kt for a.b.C.
        private func classFile(_ name: [String]) -> URL? {
            guard let project, let last = name.last else { return nil }
            let path = name.joined(separator: "/")
            let found = (project.byStem[last] ?? []).map { project.files[$0] }.filter { f in
                guard fits(f) else { return false }
                let bare = (f as NSString).deletingPathExtension
                return bare == path || bare.hasSuffix("/" + path)
            }
            return nearest(found).first.map { project.root.appendingPathComponent($0) }
        }

        /// a.b.C, a.b.topLevelFunction, a.b.C.member, a.b.Outer.Inner.
        private func qualified(_ name: [String]) -> [Target] {
            guard let last = name.last, let project else { return [] }
            if let url = classFile(name) { return declared(last, in: url).or { [Target(url: url)] } }
            for path in files(inPackage: Array(name.dropLast())) {
                let url = project.root.appendingPathComponent(path)
                if mentions(last, url), case let found = declared(last, in: url), !found.isEmpty { return found }
            }
            var k = name.count - 1
            while k >= 1 {
                if let url = classFile(Array(name[..<k])) {
                    return declared(last, in: url).or { self.declared(name[k - 1], in: url) }.or { [Target(url: url)] }
                }
                k -= 1
            }
            return []
        }

        private func jvm() -> [Target] {
            let chain = q.chain
            if chain.count > 1 {
                if case let found = qualified(chain), !found.isEmpty { return found }
                let line = String(decoding: q.lines[q.at.line], as: UTF16.self).trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("import ") || line.hasPrefix("package ") { return [] }
                // Type.member: the member is looked for in the type's own file.
                let owner = chain[chain.count - 2]
                if owner.first?.isUppercase == true {
                    let types = jvmName(owner)
                    guard let type = types.first else { return [] }
                    return declared(q.word, in: type.url).or { types }
                }
            }
            return jvmName(q.word)
        }

        private func jvmName(_ word: String) -> [Target] {
            // An import that names it settles the matter, found or not: the JDK and libraries are not here to open.
            if let i = imports.first(where: { !$0.wildcard && ($0.alias ?? $0.path.last) == word }) { return qualified(i.path) }
            if case let found = inFile(word), !found.isEmpty { return found }
            if let project, !relative.isEmpty {
                let dir = (relative as NSString).deletingLastPathComponent
                let siblings = project.files.filter { fits($0) && ($0 as NSString).deletingLastPathComponent == dir && $0 != relative }
                let named = siblings.filter { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension == word }
                for path in named + siblings {
                    let url = project.root.appendingPathComponent(path)
                    if mentions(word, url), case let found = declared(word, in: url), !found.isEmpty { return found }
                }
                if let first = named.first { return [Target(url: project.root.appendingPathComponent(first))] }
            }
            for i in imports where i.wildcard {
                if case let found = qualified(i.path + [word]), !found.isEmpty { return found }
            }
            return inProject(word)
        }

        // MARK: JavaScript, TypeScript

        private static let moduleExtensions = ["ts", "tsx", "d.ts", "js", "jsx", "mts", "cts", "mjs", "cjs", "json", "vue", "svelte", "css", "scss"]

        private func isFile(_ u: URL) -> Bool {
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) && !dir.boolValue
        }

        private func isFolder(_ u: URL) -> Bool {
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) && dir.boolValue
        }

        private func json(_ u: URL) -> [String: Any]? {
            guard let data = try? directory?.read(u, limit: Limits.fileBytes - 1) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed])) as? [String: Any]
        }

        /// A path as an import means it: the file itself, with an extension added, or a folder's index.
        private func moduleFile(_ base: URL) -> URL? {
            if isFile(base) { return base }
            for ext in Resolver.moduleExtensions {
                let u = URL(fileURLWithPath: base.path + "." + ext)
                if isFile(u) { return u }
            }
            // TypeScript imports its own files under the names they will have once compiled.
            for (js, ts) in [("js", ["ts", "tsx"]), ("jsx", ["tsx"]), ("mjs", ["mts"]), ("cjs", ["cts"])] where base.pathExtension == js {
                for ext in ts {
                    let u = base.deletingPathExtension().appendingPathExtension(ext)
                    if isFile(u) { return u }
                }
            }
            guard isFolder(base) else { return nil }
            if let package = json(base.appendingPathComponent("package.json")) {
                for key in ["types", "typings", "module", "main"] {
                    if let entry = package[key] as? String, let u = moduleFile(base.appendingPathComponent(entry).standardizedFileURL), u != base { return u }
                }
            }
            for ext in Resolver.moduleExtensions {
                let u = base.appendingPathComponent("index." + ext)
                if isFile(u) { return u }
            }
            return nil
        }

        private func module(_ spec: String, from file: URL) -> URL? {
            let spec = String(spec.prefix { $0 != "?" && $0 != "#" })
            guard !spec.isEmpty else { return nil }
            let here = file.deletingLastPathComponent()
            if spec.hasPrefix("/") { return moduleFile(URL(fileURLWithPath: spec)) }
            if spec.hasPrefix(".") { return moduleFile(here.appendingPathComponent(spec).standardizedFileURL) }
            // tsconfig's paths and baseUrl, from the nearest config upwards.
            var dir = here
            while dir.path != "/" {
                for name in ["tsconfig.json", "jsconfig.json"] {
                    guard let options = json(dir.appendingPathComponent(name))?["compilerOptions"] as? [String: Any] else { continue }
                    let paths = options["paths"] as? [String: Any]
                    guard paths != nil || options["baseUrl"] != nil else { continue }
                    let base = dir.appendingPathComponent(options["baseUrl"] as? String ?? ".").standardizedFileURL
                    for (pattern, targets) in paths ?? [:] {
                        let parts = pattern.components(separatedBy: "*")
                        var middle: String?
                        if parts.count == 1 {
                            if spec == pattern { middle = "" }
                        } else if spec.hasPrefix(parts[0]), spec.hasSuffix(parts[1]), spec.count >= parts[0].count + parts[1].count {
                            middle = String(spec.dropFirst(parts[0].count).dropLast(parts[1].count))
                        }
                        guard let middle else { continue }
                        for case let target as String in targets as? [Any] ?? [] {
                            if let u = moduleFile(base.appendingPathComponent(target.replacingOccurrences(of: "*", with: middle)).standardizedFileURL) { return u }
                        }
                    }
                    if options["baseUrl"] != nil, let u = moduleFile(base.appendingPathComponent(spec)) { return u }
                }
                dir.deleteLastPathComponent()
            }
            dir = here
            let parts = spec.split(separator: "/")
            let package = spec.hasPrefix("@") ? parts.prefix(2).joined(separator: "__").replacingOccurrences(of: "@", with: "") : String(parts[0])
            while dir.path != "/" {
                let modules = dir.appendingPathComponent("node_modules")
                if isFolder(modules) {
                    if let u = moduleFile(modules.appendingPathComponent(spec)) { return u }
                    if let u = moduleFile(modules.appendingPathComponent("@types/" + package)) { return u }
                }
                dir.deleteLastPathComponent()
            }
            return nil
        }

        /// A string under the pointer: a module where modules are imported, else a file beside this one or in the project.
        private func path(_ spec: String, from file: URL) -> Target? {
            if family == .script, let u = module(spec, from: file) { return Target(url: u) }
            guard spec.contains("/") || spec.contains(".") else { return nil }
            for base in [file.deletingLastPathComponent(), project?.root].compactMap({ $0 }) {
                let u = base.appendingPathComponent(spec).standardizedFileURL
                if isFile(u) { return Target(url: u) }
            }
            return nil
        }

        private static func words(_ item: Substring) -> [String] {
            var words = item.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == ":" }).map(String.init)
            if words.first == "type" && words.count > 1 { words.removeFirst() }
            return words
        }

        /// What the file's imports call things: local name → the module and the name it has there
        /// ("default", "*" for the whole module).
        private lazy var bindings: [String: (spec: String, name: String)] = {
            var out = [String: (String, String)]()
            let statement = try? NSRegularExpression(pattern: "^import\\s+(?:type\\s+)?(.*?)\\s*from\\s*['\"]([^'\"\\n]+)['\"]", options: [.dotMatchesLineSeparators])
            for text in own.imports {
                let s = text as NSString
                guard let m = statement?.firstMatch(in: text, range: NSRange(location: 0, length: s.length)) else { continue }
                var clause = s.substring(with: m.range(at: 1))
                let spec = s.substring(with: m.range(at: 2))
                if let open = clause.firstIndex(of: "{"), let close = clause.lastIndex(of: "}"), open < close {
                    for item in clause[clause.index(after: open)..<close].split(separator: ",") {
                        let w = Resolver.words(item)
                        if let first = w.first, let last = w.last { out[last] = (spec, first) }
                    }
                    clause.removeSubrange(open...close)
                }
                for part in clause.split(separator: ",") {
                    let w = Resolver.words(part)
                    if w.count == 3, w[0] == "*" { out[w[2]] = (spec, "*") } else if w.count == 1 { out[w[0]] = (spec, "default") }
                }
            }
            let required = try? NSRegularExpression(pattern: "^(\\{[^}]*\\}|[\\w$]+)[^=]*=\\s*(?:await\\s+)?(?:require|import)\\(\\s*['\"]([^'\"\\n]+)['\"]")
            for text in own.requires {
                let s = text as NSString
                guard let m = required?.firstMatch(in: text, range: NSRange(location: 0, length: s.length)) else { continue }
                let what = s.substring(with: m.range(at: 1)), spec = s.substring(with: m.range(at: 2))
                if what.hasPrefix("{") {
                    // { a, b: c } — b is the module's name for it, c the local one.
                    for item in what.dropFirst().dropLast().split(separator: ",") {
                        let w = Resolver.words(item)
                        if let first = w.first, let last = w.last { out[last] = (spec, first) }
                    }
                } else {
                    out[what] = (spec, "*")
                }
            }
            return out
        }()

        /// Where a module declares what it exports under `name`, following `export … from` a few files deep.
        private func exported(_ name: String, in url: URL, depth: Int = 0) -> [Target] {
            guard name != "*" else { return [Target(url: url)] }
            guard let outline = outline(of: url) else { return [] }
            if name == "default", let d = outline.defaultExport {
                // `export default Foo` further down the file that declares Foo.
                return (d.name.map { declared($0, in: url) } ?? []).or { [Target(url: url, line: d.at.line, column: d.at.col)] }
            }
            if name != "default", case let found = declared(name, in: url), !found.isEmpty { return found }
            guard depth < 6, !ticket.cancelled else { return [] }
            let named = try? NSRegularExpression(pattern: "\\{([^}]*)\\}\\s*from\\s*['\"]([^'\"\\n]+)['\"]")
            let all = try? NSRegularExpression(pattern: "^export\\s+\\*\\s+from\\s*['\"]([^'\"\\n]+)['\"]")
            for text in outline.reexports {
                let s = text as NSString, range = NSRange(location: 0, length: s.length)
                if let m = named?.firstMatch(in: text, range: range) {
                    for item in s.substring(with: m.range(at: 1)).split(separator: ",") {
                        let w = Resolver.words(item)
                        guard let first = w.first, w.last == name, let next = module(s.substring(with: m.range(at: 2)), from: url) else { continue }
                        return exported(first, in: next, depth: depth + 1).or { [Target(url: next)] }
                    }
                } else if name != "default", let m = all?.firstMatch(in: text, range: range),
                          let next = module(s.substring(with: m.range(at: 1)), from: url), case let found = exported(name, in: next, depth: depth + 1), !found.isEmpty {
                    return found
                }
            }
            return []
        }

        private func script() -> [Target] {
            if let file, let b = bindings[q.word] {
                // An import that names it settles the matter, found or not.
                guard let url = module(b.spec, from: file) else { return [] }
                return exported(b.name, in: url).or { [Target(url: url)] }
            }
            if q.chain.count > 1 {
                // Namespace.member and Type.member: the member in the file the owner comes from.
                let owner = q.chain[q.chain.count - 2]
                if let file, let b = bindings[owner] {
                    guard let url = module(b.spec, from: file) else { return [] }
                    if b.name == "*" { return exported(q.word, in: url) }
                    return exported(b.name, in: url).first.map { declared(q.word, in: $0.url) } ?? []
                }
                if owner.first?.isUppercase == true, case let types = inFile(owner).or({ self.inProject(owner) }), let type = types.first {
                    return declared(q.word, in: type.url).or { types }
                }
            }
            return inFile(q.word).or { self.inProject(q.word) }
        }
    }
}

private extension Array {
    /// This, or when it is empty what the next way of looking finds.
    func or(_ other: () -> [Element]) -> [Element] { isEmpty ? other() : self }
}
