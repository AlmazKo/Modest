import XCTest
@testable import Modest

final class CoreTests: XCTestCase {
    func testInvisibleGlyphsDistinguishWhitespaceAndControls() {
        XCTAssertEqual(InvisibleMarks.symbol(9), 0x2192)
        XCTAssertEqual(InvisibleMarks.symbol(32), 0x00B7)
        XCTAssertEqual(InvisibleMarks.symbol(0x00A0), 0x00B0)
        XCTAssertEqual(InvisibleMarks.symbol(0x200B), 0x00A6)
        XCTAssertEqual(InvisibleMarks.symbol(0x1B), 0x241B)
        XCTAssertNil(InvisibleMarks.symbol(65))
        XCTAssertNil(InvisibleMarks.symbol(0xD83D))
    }

    func testTrailingInvisiblesRequireACompleteLine() {
        let line = Array("  x \t\u{00A0}".utf16)
        XCTAssertEqual(InvisibleMarks.trailingStart(line, length: line.count), 3)
        XCTAssertEqual(InvisibleMarks.trailingStart(line, length: 10), 10)
        XCTAssertEqual(InvisibleMarks.trailingStart([32, 9], length: 2), 0)
        XCTAssertEqual(InvisibleMarks.trailingStart([], length: 0), 0)
    }

    func testStagingBoundaryAndLineCut() throws {
        let size = DocumentFile.stagedSize
        let prefix = Data("first\n".utf8)
        let data = prefix + Data(repeating: 65, count: size - prefix.count)
        XCTAssertFalse(try XCTUnwrap(DocumentFile.first(of: data)).staged)
        let staged = try XCTUnwrap(DocumentFile.first(of: data + Data([66])))
        XCTAssertTrue(staged.staged)
        XCTAssertEqual(staged.text.buffer.data(), Data("first".utf8))
    }

    func testWideFilesAreNeverCutAtAByteBoundary() throws {
        let text = String(repeating: "A\n", count: DocumentFile.stagedSize / 4 + 1)
        let data = Data([0xff, 0xfe]) + text.data(using: .utf16LittleEndian)!
        let result = try XCTUnwrap(DocumentFile.first(of: data))
        XCTAssertFalse(result.staged)
        XCTAssertEqual(result.text.encoding.encoding, .utf16LittleEndian)
    }

    func testIndexBoundaries() {
        for language in [Language.plain, .code(.json)] {
            XCTAssertFalse(DocumentFile.shouldIndex(bytes: DocumentFile.indexedSize - 1, language: language))
            XCTAssertTrue(DocumentFile.shouldIndex(bytes: DocumentFile.indexedSize, language: language))
        }
        XCTAssertFalse(DocumentFile.shouldIndex(bytes: DocumentFile.plainSize - 1, language: .markdown))
        XCTAssertTrue(DocumentFile.shouldIndex(bytes: DocumentFile.plainSize, language: .markdown))
    }

    func testReplacementPlanDoesNotMutateSource() throws {
        let buffer = TextBuffer(string: "12 34")
        let search = Searcher(SearchQuery(text: #"(\d+)"#, regex: true))
        let hits = search.search(buffer.lines, from: Pos(0, 0), to: buffer.end)
        let plan = try XCTUnwrap(search.replacement(in: buffer, targets: hits[...], scope: nil, template: "[$1]"))
        XCTAssertEqual(buffer.data(), Data("12 34".utf8))
        XCTAssertEqual(plan.start, Pos(0, 0))
        XCTAssertEqual(plan.end, buffer.end)
        XCTAssertEqual(String(decoding: plan.text, as: UTF16.self), "[12] [34]")
    }

    func testSelectionFollowsEditOnPreviousLine() {
        let scope = SearchScope.adjust((Pos(2, 4), Pos(3, 5)), start: Pos(1, 0), oldEnd: Pos(2, 1), newEnd: Pos(1, 2))
        XCTAssertEqual(scope.0, Pos(1, 5))
        XCTAssertEqual(scope.1, Pos(2, 5))
    }

    func testProjectWalkReturnsRelativePathsUnderAliasedRoot() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let nested = root.appendingPathComponent("src/sub")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data().write(to: nested.appendingPathComponent("a.txt"))
        try Data().write(to: root.appendingPathComponent("b.txt"))
        let alias = URL(fileURLWithPath: root.path.replacingOccurrences(of: "/private/var/", with: "/var/"))
        XCTAssertEqual(ProjectFiles.walk(alias).sorted(), ["b.txt", "src/sub/a.txt"])
    }

    func testProjectFileQueryAndMasks() {
        let query = FileQuery("src/App.swift:12:8")
        XCTAssertEqual(query.line, 12)
        XCTAssertEqual(query.column, 8)
        XCTAssertNotNil(query.match("src/App.swift"))
        XCTAssertNil(query.match("tests/App.swift"))
        let files = ["src/App.swift", "tests/App.swift", "src/App.json"]
        XCTAssertEqual(TextSearch.masked(files, "*.swift, !tests/*"), ["src/App.swift"])
    }

    @MainActor func testReloadDetachesPreviousBuffer() {
        let editor = EditorView()
        let old = TextBuffer(string: "one")
        editor.load(old, language: .plain)
        editor.load(TextBuffer(string: "two"), language: .plain)
        XCTAssertNil(old.columnMap)
        XCTAssertEqual(old.visualCol(Pos(0, 2)), 2)
    }
}
