import AppKit
import UniformTypeIdentifiers

/// Running the script in the editor: not here but in the terminal the user works in, in a window of its own
/// that stays when the script ends. Modest has no console and keeps no process.
enum Runner {
    /// By the file's name, when it has no "#!" line to say.
    private static let interpreters: [String: String] = [
        "sh": "sh", "command": "sh", "bash": "bash", "zsh": "zsh", "fish": "fish", "py": "python3", "rb": "ruby", "js": "node", "mjs": "node",
        "pl": "perl", "php": "php", "lua": "lua", "swift": "swift",
    ]

    /// The command that runs the file from the folder it is in, as a shell reads it; nil — not a script.
    /// A "#!" line decides: the file itself when it may be executed, else what the line names, given the file.
    static func command(for url: URL, firstLine: String) -> String? {
        let file = "./" + quoted(url.lastPathComponent)
        if firstLine.hasPrefix("#!") {
            if FileManager.default.isExecutableFile(atPath: url.path) { return file }
            let words = firstLine.dropFirst(2).split { $0 == " " || $0 == "\t" }
            guard words.first?.hasPrefix("/") == true, words.allSatisfy({ word in
                word.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_./+-=".contains($0)) }
            }) else { return nil }
            return words.joined(separator: " ") + " " + file
        }
        return interpreters[url.pathExtension.lowercased()].map { $0 + " " + file }
    }

    /// One thing a project file offers to run: a script of package.json, a target of a Makefile.
    struct Target { var name: String, detail: String?, command: String }

    /// What the file lists to run, in the file's order; empty — it is not such a file. `text` is the editor's, saved or not.
    static func targets(for url: URL, text: String) -> [Target] {
        let name = url.lastPathComponent
        if name == "package.json" {
            guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let scripts = object["scripts"] as? [String: Any] else { return [] }
            // By the lock file beside it: the manager the project is kept with.
            let folder = url.deletingLastPathComponent()
            let manager = [("pnpm-lock.yaml", "pnpm"), ("yarn.lock", "yarn"), ("bun.lock", "bun"), ("bun.lockb", "bun")]
                .first { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.0).path) }?.1 ?? "npm"
            // JSON read into a dictionary forgets the order: it is taken from where each name stands in the text.
            let from = text.range(of: "\"scripts\"")?.upperBound ?? text.startIndex
            func place(_ key: String) -> String.Index { text.range(of: "\"" + key + "\"", range: from..<text.endIndex)?.lowerBound ?? text.endIndex }
            return scripts.keys.filter { !$0.hasPrefix("-") && !$0.utf8.contains(0) }.sorted { place($0) < place($1) }.map { Target(name: $0, detail: scripts[$0] as? String, command: manager + " run " + quoted($0)) }
        }
        if ["Makefile", "makefile", "GNUmakefile"].contains(name) {
            var seen = Set<String>(), found = [Target]()
            for line in text.split(separator: "\n") {
                // "name:" at the start of a line, not ":=" and not a pattern or a .PHONY.
                guard let colon = line.firstIndex(of: ":"), line.first?.isLetter == true || line.first?.isNumber == true else { continue }
                let after = line[line.index(after: colon)...]
                if after.hasPrefix("=") || after.hasPrefix(":=") { continue }
                let target = String(line[..<colon])
                guard !target.isEmpty, target.allSatisfy({ $0.isLetter || $0.isNumber || "_-./".contains($0) }), seen.insert(target).inserted else { continue }
                found.append(Target(name: target, detail: nil, command: "make " + quoted(target)))
            }
            return found
        }
        return []
    }

    private static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The terminals the settings offer, those of them that are installed: each runs a `.command` file it is handed.
    static var installed: [(id: String, name: String)] {
        ["com.apple.Terminal", "com.googlecode.iterm2", "net.kovidgoyal.kitty", "com.mitchellh.ghostty"].compactMap { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { (id, name(of: $0)) }
        }
    }

    static func name(of app: URL) -> String { FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "") }

    /// macOS has no "default terminal" as such; the nearest it has is the application `.command` files open in —
    /// Terminal, until the user gives them to another.
    static var standard: URL? {
        let script = UTType("com.apple.terminal.shell-script") ?? .shellScript
        return NSWorkspace.shared.urlForApplication(toOpen: script) ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
    }

    /// The terminal chosen in the settings, else the standard one.
    static func terminal() -> URL? {
        let chosen = Settings.runTerminal
        return (chosen.isEmpty ? nil : NSWorkspace.shared.urlForApplication(withBundleIdentifier: chosen)) ?? standard
    }

    /// Every terminal opens a `.command` file by running it in a new window: so the command goes into one. It
    /// starts the user's own shell as a terminal would — the script finds the same PATH there as typed by hand.
    static func launch(_ command: String, in folder: URL) {
        guard let terminal = terminal(), let file = script(command, in: folder) else { NSSound.beep(); return }
        NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    static func script(_ command: String, in folder: URL) -> URL? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("modest-" + UUID().uuidString + ".command")
        let text = """
        #!/bin/sh
        /bin/unlink "$0"
        cd \(quoted(folder.path)) || exit
        exec "${SHELL:-/bin/zsh}" -l -i -c \(quoted(command))

        """
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o700)
        guard fd >= 0 else { return nil }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try output.write(contentsOf: Data(text.utf8))
            try output.close()
        } catch {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        return file
    }
}
