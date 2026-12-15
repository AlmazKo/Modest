import XCTest
@testable import Modest

@MainActor
final class SearchOptionsTests: XCTestCase {
    func testDocumentAndFolderControlsUseTheSameQueryFlags() {
        let document = SearchOption.control(includesSelection: true)
        let folder = SearchOption.control(includesSelection: false)
        XCTAssertEqual(document.segmentCount, 4)
        XCTAssertEqual(folder.segmentCount, 3)
        for option in [SearchOption.words, .regex, .matchCase] {
            option.toggle(in: document)
            option.toggle(in: folder)
            XCTAssertEqual(SearchOption.query("x", from: document), SearchOption.query("x", from: folder))
        }
        SearchOption.selection.toggle(in: document)
        XCTAssertEqual(SearchOption.query("x", from: document), SearchQuery(text: "x", matchCase: true, words: true, regex: true))
        SearchOption.regex.toggle(in: folder)
        XCTAssertFalse(SearchOption.query("x", from: folder).regex)
        XCTAssertTrue(SearchOption.query("x", from: document).regex)
    }

    func testChangingTabsDisconnectsTheOldEditor() {
        let first = EditorView()
        let toolbar = FindToolbar(editor: first)
        XCTAssertNotNil(first.onMatchesChange)
        let next = EditorView()
        toolbar.editor = next
        XCTAssertNil(first.onMatchesChange)
        XCTAssertNotNil(next.onMatchesChange)
    }
}
