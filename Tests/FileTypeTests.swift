import XCTest
@testable import Modest

final class FileTypeTests: XCTestCase {
    private func language(_ name: String, _ text: String = "", bytes: Int? = nil) -> Language {
        Language(url: URL(fileURLWithPath: "/sample/" + name), lines: TextBuffer(string: text).lines, bytes: bytes)
    }

    func testLanguageSelectionForEveryGrammar() {
        let cases: [String: CodeLanguage] = [
            "config.JSON": .json, "ci.yml": .yaml, "View.swift": .swift, "app.kt": .kotlin,
            "Main.java": .java, "app.py": .python, "server.mjs": .javascript, "types.ts": .typescript,
            "app.tsx": .tsx, "main.go": .go, "lib.rs": .rust, "start.sh": .bash,
            "Cargo.toml": .toml, "index.html": .html, "style.css": .css, "theme.scss": .scss,
            "Dockerfile": .dockerfile, "tree.xml": .xml, "env.ini": .ini, "app.properties": .properties,
            "Makefile": .make, "change.patch": .diff, "script.lua": .lua, "main.c": .c, "app.hpp": .cpp,
            "Program.cs": .csharp, "view.phtml": .php, "index.php": .php, "App.scala": .scala,
            "build.sbt": .scala, "plot.R": .r, ".Rprofile": .r, "main.tf": .hcl, "dev.tfvars": .hcl, "app.hcl": .hcl,
            "Gemfile": .ruby, "settings.gradle": .groovy, "query.sql": .sql,
            "App.m": .objc, "test.http": .http, "api.rest": .http, "service.proto": .proto,
            "query.gql": .graphql, "schema.graphqls": .graphql, "Localizable.strings": .strings,
            "nginx.conf": .nginx, "app.nginx.conf": .nginx, "example.nginx": .nginx, "shader.wgsl": .wgsl,
        ]
        XCTAssertEqual(Set(cases.values), Set(CodeLanguage.allCases))
        for (name, code) in cases {
            XCTAssertEqual(language(name), .code(code), name)
        }
    }

    func testScriptDetectionAndMarkdownAliases() {
        XCTAssertEqual(language("run", "#!/usr/bin/env Rscript"), .code(.r))
        XCTAssertEqual(language("run", "#!/usr/bin/php"), .code(.php))
        XCTAssertEqual(language("run", "#!/usr/bin/env scala"), .code(.scala))
        XCTAssertEqual(language("view", "<?php echo 42;"), .code(.php))
        XCTAssertEqual(language("view", "<?phpx"), .plain)
        XCTAssertEqual(CodeLanguage(name: "c#"), .csharp)
        XCTAssertEqual(CodeLanguage(name: "terraform"), .hcl)
        XCTAssertEqual(language("main.tf.json"), .code(.json))
        XCTAssertEqual(language("app.csproj"), .code(.xml))
    }

    func testNginxUsesPathContextForAmbiguousFiles() {
        for name in ["nginx/conf.d/web.conf", "nginx/sites-enabled/store", "nginx.conf.template"] {
            let url = URL(fileURLWithPath: "/sample/" + name)
            XCTAssertEqual(Language(url: url), .code(.nginx))
            XCTAssertEqual(FileIcon.kind(of: url), "nginx")
        }
        XCTAssertEqual(language("legacy.conf"), .plain)
        XCTAssertEqual(language("nginx/logs/run.log"), .plain)
        XCTAssertEqual(CodeLanguage(name: "objective-c"), .objc)
        XCTAssertEqual(CodeLanguage(name: "wesl"), .wgsl)
    }

    func testNamesSniffingAndSizeThresholds() {
        XCTAssertEqual(language("notes.MD"), .markdown)
        XCTAssertEqual(language("events.jsonl"), .light(.json))
        XCTAssertEqual(language("events.ndjson"), .light(.json))
        XCTAssertEqual(language("run", "#!/usr/bin/env python3\n"), .code(.python))
        XCTAssertEqual(language("events.data", #"{"key":123}"#), .code(.json))
        XCTAssertEqual(language("events.log", "[2026-12-10] hello"), .plain)
        XCTAssertEqual(language("data", "[-1.2e+3, 0]"), .code(.json))
        XCTAssertEqual(language("data", "[true, null]"), .code(.json))
        XCTAssertEqual(language("file.swift", bytes: DocumentFile.plainSize - 1), .code(.swift))
        XCTAssertEqual(language("file.swift", bytes: DocumentFile.plainSize), .plain)
        XCTAssertEqual(language("file.json", bytes: DocumentFile.jsonSize - 1), .code(.json))
        XCTAssertEqual(language("file.json", bytes: DocumentFile.jsonSize), .light(.json))
    }
}
