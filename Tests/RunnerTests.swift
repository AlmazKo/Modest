import XCTest
@testable import Modest

/// Run: the command a file is run with. It is handed to the user's shell, so what is checked is the text of it.
final class RunnerTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("modest-runner-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, _ text: String = "", mode: Int = 0o644) -> URL {
        let url = folder.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8), attributes: [.posixPermissions: mode])
        return url
    }

    func testAScriptIsRunByItsExtensionsInterpreterFromItsFolder() {
        XCTAssertEqual(Runner.command(for: file("run.py"), firstLine: "print(1)"), "python3 ./'run.py'")
        XCTAssertEqual(Runner.command(for: file("build.sh"), firstLine: "echo hi"), "sh ./'build.sh'")
        XCTAssertEqual(Runner.command(for: file("UPPER.JS"), firstLine: ""), "node ./'UPPER.JS'")
        XCTAssertEqual(Runner.command(for: file("tool.swift"), firstLine: "import Foundation"), "swift ./'tool.swift'")
    }

    func testAFileThatIsNotAScriptHasNoCommand() {
        XCTAssertNil(Runner.command(for: file("notes.txt"), firstLine: "hello"))
        XCTAssertNil(Runner.command(for: file("data.json"), firstLine: "{}"))
        XCTAssertNil(Runner.command(for: file("noextension"), firstLine: "text"))
    }

    func testTheShebangLineDecidesBeforeTheExtension() {
        XCTAssertEqual(Runner.command(for: file("task.py"), firstLine: "#!/usr/bin/env ruby"), "/usr/bin/env ruby ./'task.py'")
        XCTAssertEqual(Runner.command(for: file("plain"), firstLine: "#! /bin/bash -e "), "/bin/bash -e ./'plain'")
        XCTAssertNil(Runner.command(for: file("empty"), firstLine: "#!"))
        XCTAssertNil(Runner.command(for: file("unsafe"), firstLine: "#!/bin/sh; echo"))
        XCTAssertNil(Runner.command(for: file("relative"), firstLine: "#!./local"))
    }

    func testAnExecutableFileWithAShebangIsRunItself() {
        XCTAssertEqual(Runner.command(for: file("deploy", "#!/bin/sh\n", mode: 0o755), firstLine: "#!/bin/sh"), "./'deploy'")
        // Without the line the bit alone decides nothing: the extension does.
        XCTAssertEqual(Runner.command(for: file("go.rb", mode: 0o755), firstLine: "puts 1"), "ruby ./'go.rb'")
    }

    func testANameIsQuotedSoTheShellReadsItAsOneWord() {
        XCTAssertEqual(Runner.command(for: file("my script.sh"), firstLine: ""), "sh ./'my script.sh'")
        XCTAssertEqual(Runner.command(for: file("it's.sh"), firstLine: ""), "sh ./'it'\\''s.sh'")
        XCTAssertEqual(Runner.command(for: file("$(rm -rf x);.sh"), firstLine: ""), "sh ./'$(rm -rf x);.sh'")
    }

    func testPackageScriptsComeInTheFilesOrderWithTheirCommands() {
        let text = "{\n  \"name\": \"app\",\n  \"scripts\": {\n    \"test\": \"vitest\",\n    \"build\": \"tsc -p .\",\n    \"a\": \"echo a\"\n  }\n}\n"
        let targets = Runner.targets(for: file("package.json", text), text: text)
        XCTAssertEqual(targets.map(\.name), ["test", "build", "a"])
        XCTAssertEqual(targets.map(\.command), ["npm run 'test'", "npm run 'build'", "npm run 'a'"])
        XCTAssertEqual(targets.map(\.detail), ["vitest", "tsc -p .", "echo a"])
    }

    func testTheLockFileBesidePackageJsonNamesTheManager() {
        let text = "{\"scripts\": {\"dev\": \"vite\"}}"
        let package = file("package.json", text)
        for (lock, manager) in [("pnpm-lock.yaml", "pnpm"), ("yarn.lock", "yarn"), ("bun.lock", "bun"), ("bun.lockb", "bun")] {
            let url = file(lock)
            XCTAssertEqual(Runner.targets(for: package, text: text).first?.command, manager + " run 'dev'", lock)
            try? FileManager.default.removeItem(at: url)
        }
        XCTAssertEqual(Runner.targets(for: package, text: text).first?.command, "npm run 'dev'")
    }

    func testPackageJsonThatCannotBeReadOrHasNoScriptsOffersNothing() {
        XCTAssertTrue(Runner.targets(for: file("package.json"), text: "{ not json").isEmpty)
        XCTAssertTrue(Runner.targets(for: file("package.json"), text: "{\"name\": \"x\"}").isEmpty)
        // Only a file of that very name.
        XCTAssertTrue(Runner.targets(for: file("other.json"), text: "{\"scripts\": {\"a\": \"b\"}}").isEmpty)
    }

    func testMakefileTargetsAreTheNamesAtLineStartsOnceEach() {
        let text = """
        CC := gcc
        OUT:=build
        FLAGS = -O2
        .PHONY: build test
        build: deps
        \tcc -o app main.c
        \techo done: ok
        test:
        \t./app --test
        %.o: %.c
        \tcc -c $<
        build:
        \techo again
        docs/site.html: docs/site.md
        """
        let targets = Runner.targets(for: file("Makefile", text), text: text)
        XCTAssertEqual(targets.map(\.name), ["build", "test", "docs/site.html"])
        XCTAssertEqual(targets.map(\.command), ["make 'build'", "make 'test'", "make 'docs/site.html'"])
        XCTAssertEqual(Runner.targets(for: file("GNUmakefile"), text: "all:\n").map(\.name), ["all"])
        XCTAssertTrue(Runner.targets(for: file("Makefile.txt"), text: "all:\n").isEmpty)
    }

    func testTheCommandFileGoesToTheFolderAndRunsTheCommandInTheUsersShell() throws {
        let place = folder.appendingPathComponent("it's here", isDirectory: true)
        let script = try XCTUnwrap(Runner.script("npm run 'dev'", in: place))
        defer { try? FileManager.default.removeItem(at: script) }
        let text = try String(contentsOf: script, encoding: .utf8)
        XCTAssertEqual(text, "#!/bin/sh\n/bin/unlink \"$0\"\ncd '\(folder.path)/it'\\''s here' || exit\nexec \"${SHELL:-/bin/zsh}\" -l -i -c 'npm run '\\''dev'\\'''\n")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: script.path))
        XCTAssertEqual(script.pathExtension, "command")
        let second = try XCTUnwrap(Runner.script("make", in: place))
        defer { try? FileManager.default.removeItem(at: second) }
        XCTAssertEqual(second.deletingLastPathComponent(), script.deletingLastPathComponent())
        XCTAssertNotEqual(script, second)
        let attributes = try FileManager.default.attributesOfItem(atPath: script.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o700)
    }
}
