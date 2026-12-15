import XCTest
@testable import Modest

final class LocalizationTests: XCTestCase {
    func testEveryCommandHasAnEnglishLabel() {
        for command in Command.allCases {
            XCTAssertFalse(command.title.isEmpty)
            XCTAssertFalse(command.title.hasPrefix("command."), command.rawValue)
        }
        XCTAssertEqual(Command.openFile.title, "Open…")
        XCTAssertEqual(Command.find.title, "Find…")
        XCTAssertEqual(Command.replace.title, "Replace…")
    }

    func testFormattingAndPluralRules() {
        XCTAssertEqual(String(localized: .projectFileCount(1)), "1 file")
        XCTAssertEqual(String(localized: .projectFileCount(2)), "2 files")
        XCTAssertEqual(String(localized: .projectPartialFiles(205, 200)), "205 files, first 200 shown")
        XCTAssertEqual(String(localized: .changeHiddenLines(1)), "… 1 more line")
        XCTAssertEqual(String(localized: .statusBreaks(2)), "2 line breaks")
        XCTAssertEqual(String(localized: .statusMultiline("3 chars", "1 line break")), " (3 chars, 1 line break)")
        XCTAssertEqual(String(localized: .searchIndex(2, "10")), "2/10")
    }

    func testFileNamesAreArgumentsNotFormatStrings() {
        let path = "100% %@ 🗂.json"
        XCTAssertEqual(String(localized: .fileReloadQuestion(path)), "Reload \(path) from disk?")
        XCTAssertEqual(String(localized: .fileReopenQuestion(path, "UTF-8")), "Reopen \(path) in UTF-8?")
    }
}
