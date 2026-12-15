import XCTest
@testable import Modest

/// Go to File: which paths the typed letters find and which of them comes first.
final class FileQueryTests: XCTestCase {
    private func score(_ query: String, _ path: String) -> Int? { FileQuery(query).match(path)?.score }
    private func hits(_ query: String, _ path: String) -> [Int]? { FileQuery(query).match(path)?.hits }

    private func ranked(_ query: String, _ paths: [String]) -> [String] {
        paths.compactMap { path in score(query, path).map { (path, $0) } }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    func testLettersAreFoundAtWordStartsOrRightAfterTheLetterBefore() {
        XCTAssertEqual(hits("fb", "FooBar.swift"), [0, 3])
        XCTAssertEqual(hits("foob", "FooBar.swift"), [0, 1, 2, 3])
        XCTAssertEqual(hits("ft", "file_tree.c"), [0, 5])
        XCTAssertEqual(hits("ms", "main-server.go"), [0, 5])
        XCTAssertEqual(hits("ts", "types.d.ts"), [8, 9])   // side by side scores over two word starts
    }

    func testLettersStrewnThroughANameDoNotFindIt() {
        XCTAssertNil(score("ree", "Tree.swift"))            // not from a word's start
        XCTAssertNil(score("ordr", "Order.swift"))          // the second r is neither next to the d nor a start
        XCTAssertNil(score("orderserv", "AdminProTraderTasksServer.kt"))
        XCTAssertNotNil(score("orderserv", "OrderService.kt"))
        XCTAssertNil(score("xyz", "FooBar.swift"))
    }

    func testCaseOfTheTypedLettersAndOfTheNameDoesNotMatter() {
        XCTAssertEqual(score("FOOBAR", "foobar.txt"), score("foobar", "foobar.txt"))
        XCTAssertNotNil(score("readme", "README.md"))
        XCTAssertNotNil(score("отчёт", "Отчёт.txt"))
    }

    func testTheWholeNameComesBeforeAPrefixAndAPrefixBeforeAWordInside() {
        let paths = ["src/FileTree.swift", "src/TreeView.swift", "src/Tree.swift"]
        XCTAssertEqual(ranked("tree", paths), ["src/Tree.swift", "src/TreeView.swift", "src/FileTree.swift"])
    }

    func testOfTwoEqualNamesTheShorterPathComesFirst() {
        // (a point for every twelve characters of the path: a folder more does not always tell)
        XCTAssertEqual(ranked("main", ["sources/application/views/main.swift", "main.swift", "sources/main.swift"]),
                       ["main.swift", "sources/main.swift", "sources/application/views/main.swift"])
    }

    func testOfTwoPrefixesTheShorterNameComesFirst() {
        XCTAssertEqual(ranked("app", ["AppDelegateController.swift", "App.swift", "AppKit.swift"]).first, "App.swift")
    }

    func testFoldersBeforeASlashMustBeInThePathBeforeTheName() {
        XCTAssertNotNil(score("src/app", "src/App.swift"))
        XCTAssertNotNil(score("s/app", "lib/src/App.swift"))
        XCTAssertNil(score("src/app", "lib/App.swift"))
        XCTAssertNil(score("app/src", "src/App.swift"))     // the name is what stands after the last slash
        XCTAssertNotNil(score("src/", "src/App.swift"))     // folders alone: every file under them
    }

    func testOnlyTheNameIsSearchedWithoutASlash() {
        XCTAssertNil(score("src", "src/App.swift"))
        XCTAssertNotNil(score("src", "lib/src.c"))
    }

    func testALineAndAColumnAfterColonsAreNotPartOfTheName() {
        let query = FileQuery("tree.swift:120:7")
        XCTAssertEqual(query.line, 120)
        XCTAssertEqual(query.column, 7)
        XCTAssertNotNil(query.match("src/Tree.swift"))
        XCTAssertNil(FileQuery("tree.swift").line)
        XCTAssertEqual(FileQuery("  tree:5 ").line, 5)
        XCTAssertTrue(FileQuery("  ").isEmpty)
        XCTAssertFalse(FileQuery("a").isEmpty)
    }
}
