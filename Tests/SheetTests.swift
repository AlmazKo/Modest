import XCTest
@testable import Modest

/// A CSV file as a table: what the cursor, the choice and every change of a cell, a row or a column do to the
/// table and — what matters — to the text of the file under it.
@MainActor
final class SheetTests: XCTestCase {
    private let trails = "id,name,km,notes\n1,Eagle Ridge,12.4,\"Steep, exposed\"\n2,Lakeside Loop,5.1,Good for kids\n3,Granite Pass,28.75,\n4,Mossy Creek,8,\"say \"\"hi\"\"\"\n"

    private func sheet(_ text: String? = nil, separator: UInt16 = 44) -> Sheet {
        let editor = EditorView()
        editor.setFrameSize(NSSize(width: 720, height: 480))
        editor.load(TextBuffer(string: text ?? trails), language: .plain)
        let sheet = Sheet(editor: editor, separator: separator)
        sheet.canvas.setFrameSize(NSSize(width: 720, height: 480))
        return sheet
    }

    private func text(_ sheet: Sheet) -> String { String(decoding: sheet.editor.buffer.data(), as: UTF8.self) }
    private func lines(_ sheet: Sheet) -> [String] { text(sheet).split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
    private func column(_ sheet: Sheet, _ k: Int) -> [String] { (0..<sheet.order.count).map { sheet.values(row: $0)[k] } }
    private func cell(_ row: Int, _ column: Int) -> Sheet.Cell { Sheet.Cell(row: row, column: column) }

    func testFieldSlicesRespectCustomQuotesAndTrailingEmptyColumns() {
        let format = Delimited(59, quote: 39)
        let row = Array("'skip;this';'a;''b';'🌎';;".utf16)
        var values = [String]()
        format.forEachField(row, columns: 1...4) { _, range in
            let value = String(decoding: Array(format.field(row[range])), as: UTF16.self)
            XCTAssertEqual(value, format.read(row[range]))
            values.append(value)
        }
        XCTAssertEqual(values, ["a;'b", "🌎", "", ""])
    }

    func testVisibleCellsMapSearchHitsThroughMultilineQuotesAndHiddenColumns() {
        let s = sheet("a,b,c,d,e\nneedle,needle,\"雪\"\"needle\nneedle\",needle,needle\n")
        s.hide(column: 1)
        s.editor.setSearch(SearchQuery(text: "needle"), scope: nil)
        var columns = [Int](), values = [String](), marks = [[Range<Int>]]()
        s.cells(row: 0, columns: 1...3) { column, field, _, hits in
            columns.append(column)
            values.append(String(decoding: Array(field), as: UTF16.self))
            marks.append(hits)
        }
        XCTAssertEqual(columns, [2, 3])
        XCTAssertEqual(values, ["雪\"needle\nneedle", "needle"])
        XCTAssertEqual(marks, [[3..<9, 10..<16], [0..<6]])
    }

    func testTruncationReplacesWholeWideGlyphsOnlyOnOverflow() {
        let s = sheet("a,b\nab雪,ab🌎\nab雪x,ab🌎x\n")
        let canvas = s.canvas, atlas = canvas.atlas!
        let look = TableLook(scale: canvas.scale, cellH: atlas.cellH, theme: canvas.theme)
        let width = 4 * atlas.cellW + 2 * look.pad
        canvas.resized = [0: width, 1: width]
        canvas.columnsChanged(draw: false)
        canvas.build()
        func count(_ hi: UInt16, _ lo: UInt16 = 0) -> Int {
            let slot = atlas.slot(hi, lo)
            return canvas.inst.filter { $0.u == slot.u && $0.v == slot.v }.count
        }
        XCTAssertEqual(count(0x2026), 2)
        XCTAssertEqual(count(0x96EA), 1)
        XCTAssertEqual(count(0xD83C, 0xDF0E), 1)
    }

    func testAppearanceChangesGlyphsWithoutResettingColumnWidths() {
        let s = sheet(), canvas = s.canvas
        canvas.appearance = NSAppearance(named: .aqua)
        canvas.viewDidChangeEffectiveAppearance()
        let light = canvas.atlas!
        canvas.resized[1] = 320
        canvas.appearance = NSAppearance(named: .darkAqua)
        canvas.viewDidChangeEffectiveAppearance()
        XCTAssertFalse(canvas.atlas === light)
        XCTAssertEqual(canvas.atlas.key, light.key)
        XCTAssertEqual(canvas.resized[1], 320)
        XCTAssertTrue(canvas.atlas === EditorView.atlas(scale: canvas.scale, theme: canvas.theme))
    }

    // MARK: Reading the text

    func testSeparatorIgnoresQuotedDataAndLooksPastTheHeader() {
        func separator(_ name: String, _ line: String) -> UInt16? { Delimited.separator(for: URL(fileURLWithPath: "/tmp/" + name), lines: TextBuffer(string: line).lines) }
        XCTAssertEqual(separator("a.tsv", "a,b"), 9)
        XCTAssertEqual(separator("a.csv", "a,b,c"), 44)
        XCTAssertEqual(separator("a.csv", "a;b;c,d"), 59)
        XCTAssertEqual(separator("a.csv", "a\tb\tc"), 9)
        XCTAssertEqual(separator("a.csv", "alone"), 44)
        XCTAssertEqual(separator("a.csv", "\"id,group,number\";name\n1;First\n2;Second\n"), 59)
        XCTAssertEqual(separator("a.csv", "\"label\nwith \"\"quotes\"\",,,\";id\n1;2"), 59)
        XCTAssertEqual(separator("a.csv", "title\n1;2\n3;4\n"), 59)
        XCTAssertEqual(separator("a.csv", "title;price\nA;12,45\nB;13,80\n"), 59)
        XCTAssertNil(separator("a.txt", "a,b"))
    }

    func testCellsAreSplitOutsideQuotesAndReadWithoutThem() {
        let line = Array("1,\"a, b\",\"say \"\"hi\"\"\",".utf16)
        let cells = Delimited(44).split(line)
        XCTAssertEqual(cells.map { Delimited(44).read(line[$0]) }, ["1", "a, b", "say \"hi\"", ""])
    }

    func testValuesAreQuotedOnlyWhenTheyMustBe() {
        XCTAssertEqual(Delimited(44).written("plain"), "plain")
        XCTAssertEqual(Delimited(44).written("a, b"), "\"a, b\"")
        XCTAssertEqual(Delimited(9).written("a, b"), "a, b")
        XCTAssertEqual(Delimited(44).written("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(Delimited(44).written(" padded"), "\" padded\"")
        XCTAssertEqual(Delimited(44).written("two\nlines"), "\"two\nlines\"")
    }

    func testAPlaceInTheWrittenCellMapsToItsPlaceAsRead() {
        let plain = Array("Olympic".utf16)[...]
        XCTAssertEqual(Delimited(44).shown(plain, 3), 3)
        let quoted = Array("\"say \"\"hi\"\" now\"".utf16)[...]   // reads: say "hi" now
        XCTAssertEqual(Delimited(44).shown(quoted, 1), 0)    // just inside the opening quote
        XCTAssertEqual(Delimited(44).shown(quoted, 5), 4)    // before the doubled quote
        XCTAssertEqual(Delimited(44).shown(quoted, 7), 5)    // after it: one character as read
        XCTAssertEqual(Delimited(44).shown(quoted, quoted.count), 12)
    }

    func testTheFirstLineNamesTheColumnsAndTheRestAreRows() {
        let s = sheet()
        XCTAssertEqual(s.titles, ["id", "name", "km", "notes"])
        XCTAssertEqual(s.order, [1, 2, 3, 4])   // (the empty line a final newline leaves is no row)
        XCTAssertEqual(s.values(row: 0), ["1", "Eagle Ridge", "12.4", "Steep, exposed"])
        XCTAssertEqual(s.value(line: 4, column: 3), "say \"hi\"")
        XCTAssertEqual(s.value(line: 3, column: 9), "")
    }

    func testHeaderSwitchAppearsOnceInEachMenu() throws {
        let grid = sheet()
        let title = String(localized: .sheetFirstRowIsHeader)
        XCTAssertEqual(grid.formatMenu().items.filter { $0.title == title }.count, 1)
        for column in [nil, 0] {
            let menu = grid.headerMenu(column: column)
            XCTAssertEqual(menu.items.filter { $0.title == title }.count, 1)
            let format = try XCTUnwrap(menu.item(withTitle: String(localized: .sheetFormat))?.submenu)
            XCTAssertNil(format.item(withTitle: title))
        }
    }

    func testWithoutAHeaderTheFirstLineIsARowAndColumnsAreNumbered() {
        let s = sheet()
        s.setHeader(false)
        XCTAssertEqual(s.titles, ["C1", "C2", "C3", "C4"])
        XCTAssertEqual(s.order, [0, 1, 2, 3, 4])
        s.setHeader(true)
        XCTAssertEqual(s.titles.first, "id")
        XCTAssertEqual(s.order.count, 4)
    }

    // MARK: The cursor and the choice

    func testTheCursorMovesAndStopsAtTheEdges() {
        let s = sheet()
        s.move(rows: 1, columns: 2)
        XCTAssertEqual(s.head, cell(1, 2))
        s.move(rows: -5, columns: -5)
        XCTAssertEqual(s.head, cell(0, 0))
        s.move(rows: 99, columns: 99)
        XCTAssertEqual(s.head, cell(3, 3))
        XCTAssertEqual(s.anchor, s.head)
    }

    func testExtendingKeepsWhereTheChoiceBegan() {
        let s = sheet()
        s.select(cell(2, 2))
        s.select(cell(0, 1), extending: true)
        XCTAssertEqual(s.anchor, cell(2, 2))
        XCTAssertEqual(s.chosen.rows, 0...2)
        XCTAssertEqual(s.chosen.columns, 1...2)
        XCTAssertEqual(s.chosenText, "Eagle Ridge\t12.4\nLakeside Loop\t5.1\nGranite Pass\t28.75")
        s.select(cell(1, 1))
        XCTAssertEqual(s.anchor, s.head)
    }

    func testRowsAndColumnsAreChosenWhole() {
        let s = sheet()
        s.selectRows(1...2)
        XCTAssertEqual(s.chosen.rows, 1...2)
        XCTAssertEqual(s.chosen.columns, 0...3)
        XCTAssertTrue(s.rowsChosen)
        s.selectColumn(2)
        XCTAssertEqual(s.chosen.rows, 0...3)
        XCTAssertEqual(s.chosen.columns, 2...2)
        XCTAssertFalse(s.rowsChosen)
    }

    func testTheStatusSaysTheLineTheChoiceAndTheSumOfNumbers() {
        let s = sheet()
        s.select(cell(1, 1))
        XCTAssertEqual(s.positionStatus, "3:2")   // the row's line in the file, the column
        s.select(cell(0, 2))
        s.select(cell(3, 2), extending: true)
        XCTAssertTrue(s.positionStatus.hasPrefix("5:3 (4 × 1 cells)"), s.positionStatus)
        XCTAssertTrue(s.positionStatus.contains("Sum 54.25"), s.positionStatus)
        XCTAssertTrue(s.positionStatus.contains("Avg 13.5625"), s.positionStatus)
        s.select(cell(0, 1))
        s.select(cell(1, 2), extending: true)   // names among the numbers: nothing to add up
        XCTAssertFalse(s.positionStatus.contains("Sum"), s.positionStatus)
    }

    func testTheEditorsCaretLeadsTheCursorToItsCell() {
        let s = sheet()
        s.follow(Pos(2, 4))    // in "Lakeside Loop"
        XCTAssertEqual(s.head, cell(1, 1))
        s.follow(Pos(1, 20))   // inside the quoted cell, past its comma
        XCTAssertEqual(s.head, cell(0, 3))
        s.follow(Pos(0, 0))    // the header is no row
        XCTAssertEqual(s.head, cell(0, 3))
    }

    // MARK: Cells

    func testACellChangedIsThatPieceOfItsLineChanged() {
        let s = sheet()
        s.set(row: 1, column: 1, to: "Lake, the loop")
        XCTAssertEqual(lines(s)[2], "2,\"Lake, the loop\",5.1,Good for kids")
        s.set(row: 1, column: 1, to: "Lake")
        XCTAssertEqual(lines(s)[2], "2,Lake,5.1,Good for kids")
        XCTAssertEqual(lines(s)[1], "1,Eagle Ridge,12.4,\"Steep, exposed\"")
        XCTAssertTrue(s.editor.isDirty)
    }

    func testAShortRowGetsTheSeparatorsUpToTheCell() {
        let s = sheet("a,b,c\n1\n")
        s.set(row: 0, column: 2, to: "x")
        XCTAssertEqual(text(s), "a,b,c\n1,,x\n")
    }

    func testUndoTakesACellBackAndRedoPutsItAgain() {
        let s = sheet()
        s.set(row: 0, column: 2, to: "99")
        s.step(back: true)
        XCTAssertEqual(text(s), trails)
        s.step(back: false)
        XCTAssertEqual(s.values(row: 0)[2], "99")
    }

    func testDeleteEmptiesTheChosenCellsAndKeepsTheRows() {
        let s = sheet()
        s.select(cell(0, 1))
        s.select(cell(1, 2), extending: true)
        s.clear()
        XCTAssertEqual(lines(s)[1], "1,,,\"Steep, exposed\"")
        XCTAssertEqual(lines(s)[2], "2,,,Good for kids")
        XCTAssertEqual(s.order.count, 4)
    }

    func testPasteFillsFromTheCursorAndDropsWhatFallsOutside() {
        let s = sheet()
        s.select(cell(2, 2))
        s.paste("1\tone\ttoo far\n2\ttwo\n3\tpast the last row\n4\tand this")
        XCTAssertEqual(lines(s)[3], "3,Granite Pass,1,one")
        XCTAssertEqual(lines(s)[4], "4,Mossy Creek,2,two")
        XCTAssertEqual(s.order.count, 4)
    }

    // MARK: Rows

    func testARowIsAddedBelowOrAboveTheCursors() {
        let s = sheet()
        s.select(cell(1, 2))
        s.add(below: true)
        XCTAssertEqual(lines(s)[3], ",,,")
        XCTAssertEqual(s.head, cell(2, 2))
        s.add(below: false)
        XCTAssertEqual(Array(lines(s)[3...4]), [",,,", ",,,"])
        XCTAssertEqual(s.head, cell(2, 2))
        XCTAssertEqual(s.order.count, 6)
    }

    func testARowIsAddedToATableOfTheHeaderOnly() {
        let s = sheet("a,b\n")
        XCTAssertTrue(s.order.isEmpty)
        s.add(below: true)
        XCTAssertEqual(text(s), "a,b\n,\n")
        XCTAssertEqual(s.order, [1])
    }

    func testRowsAreDeletedWithTheirLines() {
        let s = sheet()
        s.delete(rows: IndexSet([0, 2]))
        XCTAssertEqual(column(s, 0), ["2", "4"])
        XCTAssertEqual(text(s), "id,name,km,notes\n2,Lakeside Loop,5.1,Good for kids\n4,Mossy Creek,8,\"say \"\"hi\"\"\"\n")
    }

    func testTheLastLineOfAFileWithoutAFinalNewlineIsDeleted() {
        let s = sheet("a,b\n1,2\n3,4")
        s.delete(rows: IndexSet(integer: 1))
        XCTAssertEqual(text(s), "a,b\n1,2")
    }

    func testDuplicatePutsACopyUnderEachChosenRow() {
        let s = sheet()
        s.select(cell(1, 1))
        s.duplicate()
        XCTAssertEqual(column(s, 0), ["1", "2", "2", "3", "4"])
        XCTAssertEqual(s.head, cell(2, 1))
        s.selectRows(0...1)
        s.duplicate()
        XCTAssertEqual(column(s, 0), ["1", "1", "2", "2", "2", "3", "4"])
    }

    func testRowsMoveInTheFileAndStopAtTheHeaderAndTheEnd() {
        let s = sheet()
        s.select(cell(1, 0))
        s.moveRows(-1)
        XCTAssertEqual(column(s, 0), ["2", "1", "3", "4"])
        XCTAssertEqual(s.head, cell(0, 0))
        s.moveRows(-1)   // the header is above: nowhere to go
        XCTAssertEqual(column(s, 0), ["2", "1", "3", "4"])
        s.selectRows(2...3)
        s.moveRows(1)    // the end is below
        XCTAssertEqual(column(s, 0), ["2", "1", "3", "4"])
        s.moveRows(-1)
        XCTAssertEqual(column(s, 0), ["2", "3", "4", "1"])
        XCTAssertEqual(s.chosen.rows, 1...2)
        XCTAssertTrue(text(s).hasSuffix("\n"))
    }

    func testSortedRowsDoNotMove() {
        let s = sheet()
        s.sort(column: 1)
        let before = text(s)
        s.select(cell(1, 0))
        s.moveRows(1)
        XCTAssertEqual(text(s), before)
    }

    // MARK: Sorting

    private func choose(_ title: String, in menu: NSMenu) throws {
        let item = try XCTUnwrap(menu.item(withTitle: title))
        XCTAssertTrue(item.isEnabled)
        menu.performActionForItem(at: menu.index(of: item))
    }

    func testSharedHeaderMenuSortsByMultipleColumnsAndPreservesTies() throws {
        let data = "id,state,amount\n1,B,20\n2,A,5\n3,B,20\n4,A,15\n5,B,3"
        let s = sheet(data)
        s.select(cell(2, 0))
        s.sort(column: 1)
        try choose(String(localized: .sheetAddSortDescending), in: s.headerMenu(column: 2))
        XCTAssertEqual(s.order, [4, 2, 1, 3, 5])
        XCTAssertEqual(s.chosenText, "3")
        XCTAssertEqual(s.sortOrder.mark(column: 2), " ↓²")
        try choose(String(localized: .sheetSortAscending), in: s.headerMenu(column: 2))
        XCTAssertEqual(s.order, [2, 4, 5, 1, 3])
        XCTAssertEqual(s.sortOrder, [GridSort(column: 1), GridSort(column: 2)])
        try choose(String(localized: .sheetRemoveFromSort), in: s.headerMenu(column: 1))
        XCTAssertEqual(s.order, [5, 2, 4, 1, 3])
        try choose(String(localized: .sheetClearSorting), in: s.headerMenu(column: nil))
        XCTAssertTrue(s.sortOrder.isEmpty)
        XCTAssertEqual(s.order, [1, 2, 3, 4, 5])
        XCTAssertEqual(text(s), data)
    }

    func testTSVShiftSortAndRestoreAfterEditingAKey() {
        let s = sheet("id\tgroup\tprice\n1\tB\t3\n2\tA\t10,1\n3\tA\t2,5\n4\tA\t2,5", separator: 9)
        s.sort(column: 1)
        s.sort(column: 2, extending: true)
        XCTAssertEqual(s.order, [3, 4, 2, 1])
        s.sort(column: 0, extending: true)
        s.sort(column: 0, extending: true)
        XCTAssertEqual(s.order, [4, 3, 2, 1])
        s.select(cell(0, 2))
        s.canvas.insertText("99")
        s.endEditing(commit: true)
        XCTAssertEqual(lines(s)[4], "4\tA\t99")
        s.remember()
        let restored = Sheet(editor: s.editor, separator: 9)
        XCTAssertEqual(restored.sortOrder, s.sortOrder)
        XCTAssertEqual(restored.order, s.order)
        XCTAssertEqual(restored.chosenText, "99")
        restored.sort(column: 0, extending: true)
        XCTAssertEqual(restored.order, [3, 2, 4, 1])
        restored.sort(column: 1)
        XCTAssertEqual(restored.sortOrder, [GridSort(column: 1)])
    }

    func testSharedColumnCommandsRemapEveryKeyAndHiddenWidth() throws {
        let s = sheet()
        s.sort(column: 1)
        s.sort(column: 2, extending: true)
        s.canvas.resized[2] = 123
        let columns = try XCTUnwrap(s.headerMenu(column: nil).item(withTitle: String(localized: .sheetColumns))?.submenu)
        columns.performActionForItem(at: 2)
        XCTAssertEqual(s.hidden, [2])
        try choose(String(localized: .sheetInsertColumnLeft), in: s.headerMenu(column: 1))
        XCTAssertEqual(s.sortOrder, [GridSort(column: 2), GridSort(column: 3)])
        XCTAssertEqual(s.hidden, [3])
        XCTAssertEqual(s.canvas.resized[3], 123)
        try choose(String(localized: .sheetDeleteColumn), in: s.headerMenu(column: 2))
        XCTAssertEqual(s.sortOrder, [GridSort(column: 2)])
        XCTAssertEqual(s.hidden, [2])
        XCTAssertEqual(s.canvas.resized[2], 123)
        XCTAssertEqual(s.order, [2, 4, 1, 3])
    }

    func testCopyPasteAndSumUseTheSameVisibleColumns() {
        let s = sheet("a,b,c\n1,2,3\n4,5,6")
        s.hide(column: 1)
        s.select(cell(0, 0))
        s.select(cell(1, 2), extending: true)
        XCTAssertEqual(s.chosenText, "1\t3\n4\t6")
        XCTAssertTrue(s.positionStatus.contains("2 × 2 cells"))
        XCTAssertTrue(s.positionStatus.contains("Sum 14"))
        s.paste("7\t8\n9\t10")
        XCTAssertEqual(text(s), "a,b,c\n7,2,8\n9,5,10")
        s.step(back: true)
        XCTAssertEqual(text(s), "a,b,c\n1,2,3\n4,5,6")
    }

    func testDecimalCommaAndEmptyFieldsInSumsAndNumericSort() {
        let s = sheet("label;value;note\na;12,5;z\nb;;z\nc;-1.5;z\nd;2e1;z\n", separator: 59)
        s.selectColumn(1)
        XCTAssertTrue(s.positionStatus.contains("Sum 31"), s.positionStatus)
        s.sort(column: 1)
        XCTAssertEqual(column(s, 0), ["b", "c", "a", "d"])
        s.set(row: 0, column: 1, to: "other")
        XCTAssertFalse(s.positionStatus.contains("Sum"))
        s.sort(column: 1, ascending: true)
        let labels = ["12,5", "other", "-1.5", "2e1"]
        XCTAssertEqual(column(s, 1), labels.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    func testScatteredEditsAndPasteNotifyOncePerCommand() {
        let original = "id,v\n1,a\n4,b\n2,c\n5,d\n3,e\n"
        let s = sheet(original)
        s.sort(column: 0)
        s.select(cell(0, 1))
        s.select(cell(2, 1), extending: true)
        s.editor.setSearch(SearchQuery(text: "10"))
        var changes = 0, cursors = 0, searches = 0
        s.editor.onMatchesChange = { searches += 1 }
        s.editor.onChange = { [weak s] in
            changes += 1
            s?.changed()
        }
        s.onCursor = { cursors += 1 }
        s.fillSelection(with: "10")
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(cursors, 1)
        XCTAssertEqual(searches, 1)
        XCTAssertEqual(s.editor.matches.count, 3)
        XCTAssertTrue(s.positionStatus.contains("Sum 30"))
        s.step(back: true)
        XCTAssertEqual(changes, 2)
        XCTAssertTrue(s.editor.matches.isEmpty)
        XCTAssertEqual(text(s), original)
        s.step(back: false)
        XCTAssertEqual(changes, 3)
        XCTAssertTrue(s.positionStatus.contains("Sum 30"))
        cursors = 0
        s.paste("20\n30\n40")
        XCTAssertEqual(cursors, 1)
        XCTAssertEqual(changes, 4)
        XCTAssertTrue(s.positionStatus.contains("Sum 90"))
        XCTAssertEqual(column(s, 1), ["20", "30", "40", "b", "d"])
        s.step(back: true)
        XCTAssertEqual(changes, 5)
        XCTAssertTrue(s.positionStatus.contains("Sum 30"))
        s.fillSelection(with: "10")
        XCTAssertEqual(changes, 5)
        XCTAssertEqual(searches, 5)
    }

    func testRowCommandsAndClearingSkipHiddenValues() throws {
        let s = sheet("a,b,c\n1,2,3\n4,5,6")
        s.hide(column: 1)
        s.select(cell(0, 0))
        s.select(cell(1, 2), extending: true)
        s.canvas.deleteBackward(nil)
        XCTAssertEqual(text(s), "a,b,c\n,2,\n,5,")
        s.step(back: true)
        s.select(cell(1, 0))
        try choose(String(localized: .sheetAddRowAbove), in: s.rowMenu())
        XCTAssertEqual(text(s), "a,b,c\n1,2,3\n,,\n4,5,6")
        try choose(String(localized: .sheetDeleteRows), in: s.rowMenu())
        XCTAssertEqual(text(s), "a,b,c\n1,2,3\n4,5,6")
        s.editor.readOnly = true
        XCTAssertEqual(s.rowMenu().item(withTitle: String(localized: .sheetDeleteRows))?.isEnabled, false)
        XCTAssertEqual(s.headerMenu(column: 0).item(withTitle: String(localized: .sheetDeleteColumn))?.isEnabled, false)
    }

    func testAClickSortsUpThenDownThenAsTheFileHasThem() {
        let s = sheet()
        s.sort(column: 2)   // numbers, as numbers: 8 before 12.4
        XCTAssertEqual(column(s, 2), ["5.1", "8", "12.4", "28.75"])
        s.sort(column: 2)
        XCTAssertEqual(column(s, 2), ["28.75", "12.4", "8", "5.1"])
        s.sort(column: 2)
        XCTAssertTrue(s.sortOrder.isEmpty)
        XCTAssertEqual(s.order, [1, 2, 3, 4])
        XCTAssertEqual(text(s), trails)   // of the view: no line of the file moved
    }

    func testTextSortsAsTextAndACellChangedGoesToItsOwnLine() {
        let s = sheet()
        s.sort(column: 1, ascending: false)
        XCTAssertEqual(column(s, 1), ["Mossy Creek", "Lakeside Loop", "Granite Pass", "Eagle Ridge"])
        s.set(row: 0, column: 2, to: "9")   // the first row shown is the file's last
        XCTAssertEqual(lines(s)[4], "4,Mossy Creek,9,\"say \"\"hi\"\"\"")
        s.unsorted()
        XCTAssertEqual(s.order, [1, 2, 3, 4])
    }

    // MARK: Columns

    func testAColumnIsInsertedInEveryLineAsOneChange() {
        let s = sheet()
        s.insertColumn(at: 1)
        XCTAssertEqual(lines(s)[0], "id,,name,km,notes")
        XCTAssertEqual(lines(s)[1], "1,,Eagle Ridge,12.4,\"Steep, exposed\"")
        XCTAssertEqual(s.columns, 5)
        XCTAssertEqual(s.head.column, 1)
        s.step(back: true)
        XCTAssertEqual(text(s), trails)
    }

    func testAColumnIsInsertedAfterTheLast() {
        let s = sheet("a,b\n1,2\n")
        s.insertColumn(at: 2)
        XCTAssertEqual(text(s), "a,b,\n1,2,\n")
    }

    func testAColumnIsDeletedWithItsSeparator() {
        let s = sheet()
        s.sort(column: 2)
        s.deleteColumn(1)
        XCTAssertEqual(s.titles, ["id", "km", "notes"])
        XCTAssertEqual(lines(s)[1], "1,12.4,\"Steep, exposed\"")
        XCTAssertEqual(s.sortOrder.first?.column, 1)   // the sorting follows its column
        s.deleteColumn(1)
        XCTAssertTrue(s.sortOrder.isEmpty)
        XCTAssertEqual(lines(s)[4], "4,\"say \"\"hi\"\"\"")
    }

    func testTheLastColumnStays() {
        let s = sheet("a\n1\n")
        s.deleteColumn(0)
        XCTAssertEqual(text(s), "a\n1\n")
    }

    func testAHiddenColumnStaysInTheFileAndTheCursorStepsOverIt() {
        let s = sheet()
        s.hide(column: 1)
        XCTAssertEqual(s.hidden, [1])
        XCTAssertEqual(text(s), trails)
        s.select(cell(0, 0))
        s.move(rows: 0, columns: 1)
        XCTAssertEqual(s.head.column, 2)
        s.move(rows: 0, columns: -1)
        XCTAssertEqual(s.head.column, 0)
        s.showAllColumns()
        XCTAssertTrue(s.hidden.isEmpty)
    }

    func testTheLastColumnInSightIsNotHidden() {
        let s = sheet("a,b\n1,2\n")
        s.hide(column: 0)
        s.hide(column: 1)
        XCTAssertEqual(s.hidden, [0])
    }

    func testAColumnIsRenamedInTheFirstLine() {
        let s = sheet()
        s.retitle(column: 2, to: "distance, km")
        XCTAssertEqual(lines(s)[0], "id,name,\"distance, km\",notes")
        XCTAssertEqual(s.titles[2], "distance, km")
        s.setHeader(false)
        s.retitle(column: 0, to: "x")   // no header: no name to change
        XCTAssertEqual(lines(s)[0], "id,name,\"distance, km\",notes")
    }

    // MARK: Other hands

    func testTextChangedInTheEditorIsReadAgain() {
        let s = sheet()
        s.editor.replace(Pos(1, 0), Pos(2, 0), with: "")
        s.changed()
        XCTAssertEqual(column(s, 0), ["2", "3", "4"])
        s.editor.replace(Pos(0, 0), Pos(0, 2), with: "key")
        s.changed()
        XCTAssertEqual(s.titles.first, "key")
    }

    func testAReadOnlyFileIsNotChanged() {
        let s = sheet()
        s.editor.readOnly = true
        s.duplicate()
        s.moveRows(1)
        s.insertColumn(at: 0)
        XCTAssertEqual(text(s), trails)
    }

    func testTabsSeparateATsv() {
        let s = sheet("a\tb\n1\tx, y\n", separator: 9)
        XCTAssertEqual(s.values(row: 0), ["1", "x, y"])
        s.set(row: 0, column: 1, to: "p\tq")
        XCTAssertEqual(text(s), "a\tb\n1\t\"p\tq\"\n")
    }

    // MARK: One step of undo

    func testTypingFillsASortedRectangleAndUndoesAsOneStep() {
        let input = "id,name,tag\r\n2,\"old\r\nvalue\",b\r\n3,untouched,c\r\n1\r\n"
        let s = sheet(input)
        s.sort(column: 0)
        s.select(cell(1, 2))
        s.select(cell(0, 1), extending: true)
        s.canvas.insertText("a,b")
        XCTAssertEqual(s.canvas.pendingFill, "a,b")
        XCTAssertEqual(s.anchor, cell(1, 2))
        XCTAssertEqual(text(s), input)
        s.endEditing(commit: true)
        let result = "id,name,tag\r\n2,\"a,b\",\"a,b\"\r\n3,untouched,c\r\n1,\"a,b\",\"a,b\"\r\n"
        XCTAssertEqual(text(s), result)
        XCTAssertEqual(s.values(row: 0), ["1", "a,b", "a,b"])
        XCTAssertEqual(s.values(row: 2), ["3", "untouched", "c"])
        s.step(back: true)
        XCTAssertEqual(text(s), input)
        s.step(back: false)
        XCTAssertEqual(text(s), result)
    }

    func testTypingOverWholeRowsAndColumnsSkipsHiddenCellsAndCanBeCancelled() {
        let input = "a\tb\tc\n1\t2\t3\n4\t5\t6\n"
        let s = sheet(input, separator: 9)
        s.hide(column: 2)
        s.selectRows(0...1)
        s.canvas.insertText("x")
        XCTAssertEqual(s.canvas.editingCell, cell(1, 1))
        s.endEditing(commit: false)
        XCTAssertEqual(text(s), input)
        XCTAssertTrue(s.rowsChosen)
        s.canvas.insertText("hi")
        s.endEditing(commit: true)
        XCTAssertEqual(text(s), "a\tb\tc\nhi\thi\t3\nhi\thi\t6\n")
        s.selectColumn(1)
        s.canvas.insertText("🌷")
        s.endEditing(commit: true)
        XCTAssertEqual(text(s), "a\tb\tc\nhi\t🌷\t3\nhi\t🌷\t6\n")
    }

    func testTypingOverOneRowAndOpeningAnExistingCell() {
        let s = sheet("a,b,c\n1,2,3\n4,5,6")
        s.select(cell(0, 0))
        s.select(cell(0, 1), extending: true)
        s.canvas.insertText("same")
        s.endEditing(commit: true)
        XCTAssertEqual(text(s), "a,b,c\nsame,same,3\n4,5,6")
        s.edit(cell(1, 1))
        XCTAssertNil(s.canvas.pendingFill)
        XCTAssertEqual(s.anchor, cell(1, 1))
        s.endEditing(commit: true)
        XCTAssertEqual(text(s), "a,b,c\nsame,same,3\n4,5,6")
    }

    func testClearingARangeIsOneStepToUndo() {
        let s = sheet()
        s.select(cell(0, 1))
        s.select(cell(2, 2), extending: true)
        s.clear()
        XCTAssertEqual(lines(s)[1], "1,,,\"Steep, exposed\"")
        XCTAssertEqual(lines(s)[3], "3,,,")
        s.step(back: true)
        XCTAssertEqual(text(s), trails)
        s.step(back: false)
        XCTAssertEqual(lines(s)[2], "2,,,Good for kids")
    }

    func testAPasteOfManyCellsIsOneStepToUndo() {
        let s = sheet()
        s.select(cell(0, 0))
        s.paste("9\tnine\n8\teight\n7\tseven")
        XCTAssertEqual(lines(s)[1...3].map { String($0.prefix(7)) }, ["9,nine,", "8,eight", "7,seven"])
        s.step(back: true)
        XCTAssertEqual(text(s), trails)
    }

    func testWhatIsCopiedFromARangePastesBackTheSame() {
        let s = sheet()
        s.select(cell(0, 1))
        s.select(cell(3, 3), extending: true)
        let copied = s.chosenText
        s.clear()
        s.select(cell(0, 1))
        s.paste(copied)
        XCTAssertEqual(text(s), trails)
    }

    // MARK: Line endings and ragged files

    func testMultilineCellRangesAndSourceLinesAfterSortingAndEditing() {
        let source = "id,name,tag\r\n2,\"🌱 \"\"green\"\"\r\nline, two\",oak\r\n1,b,c\r\n"
        let s = sheet(source)
        XCTAssertEqual(s.order.count, 2)
        XCTAssertEqual(s.values(row: 0), ["2", "🌱 \"green\"\nline, two", "oak"])
        s.sort(column: 0)
        s.goTo(line: 3, column: 2)
        XCTAssertEqual(s.head, cell(1, 1))
        XCTAssertEqual(s.positionStatus, "2:2")
        s.follow(Pos(2, 12))
        XCTAssertEqual(s.head, cell(1, 2))
        s.set(row: 1, column: 2, to: "elm")
        XCTAssertEqual(text(s), source.replacingOccurrences(of: "oak", with: "elm"))
        s.set(row: 1, column: 1, to: "new")
        XCTAssertEqual(text(s), "id,name,tag\r\n2,new,elm\r\n1,b,c\r\n")
        s.goTo(line: 3, column: 1)
        XCTAssertEqual(s.head, cell(0, 0))
        s.step(back: true)
        s.step(back: true)
        XCTAssertEqual(text(s), source)
        s.step(back: false)
        XCTAssertEqual(s.values(row: 1).last, "elm")
    }

    func testMultilineRecordsStayWholeThroughRowAndColumnOperations() {
        let header = "\"a\nb\",name\n", first = "1,\"x\ny\"", second = "2,z"
        let s = sheet(header + first + "\n" + second)
        XCTAssertEqual(s.titles, ["a\nb", "name"])
        s.add(below: true)
        XCTAssertEqual(text(s), header + first + "\n,\n" + second)
        s.delete(rows: [1])
        s.select(cell(0, 0))
        s.moveRows(1)
        XCTAssertEqual(text(s), header + second + "\n" + first)
        s.duplicate()
        XCTAssertEqual(text(s), header + second + "\n" + first + "\n" + first)
        s.delete(rows: [1, 2])
        XCTAssertEqual(text(s), header + second)
        s.step(back: true)
        s.insertColumn(at: 1)
        XCTAssertEqual(text(s), "\"a\nb\",,name\n2,,z\n1,,\"x\ny\"\n1,,\"x\ny\"")
        s.deleteColumn(2)
        XCTAssertEqual(text(s), "\"a\nb\",\n2,\n1,\n1,")
        s.retitle(column: 0, to: "id")
        XCTAssertEqual(text(s), "id,\n2,\n1,\n1,")
    }

    func testQuotedMultilineTSVRoundTripsThroughClearPasteAndUndo() {
        let input = "a\tb\n\"one\ntwo\"\t\"x\ty\"\n\"red\nblue\"\tend\n"
        let s = sheet(input, separator: 9)
        s.selectRows(0...1)
        let copied = s.chosenText
        s.clear()
        XCTAssertEqual(text(s), "a\tb\n\t\n\t\n")
        s.paste(copied)
        XCTAssertEqual(text(s), input)
        s.step(back: true)
        XCTAssertEqual(text(s), "a\tb\n\t\n\t\n")
        s.step(back: true)
        XCTAssertEqual(text(s), input)
    }

    func testIncompleteQuotedRecordCannotEatLaterLinesOnEdit() {
        let input = "a,b\n1,\"unfinished\n2,keep\n"
        let s = sheet(input)
        s.set(row: 0, column: 1, to: "new")
        s.delete(rows: [0])
        s.deleteColumn(1)
        XCTAssertEqual(text(s), input)
    }

    func testLateColumnCanBeReadAndChangedInAnIndexedFile() {
        let input = "a,b\n" + String(repeating: "1,2\n", count: 800) + "3,\"line\nbreak\",last\n"
        let view = EditorView()
        view.load(TextBuffer(data: Data(input.utf8), index: true), language: .plain)
        XCTAssertTrue(view.buffer.lines.indexed)
        let s = Sheet(editor: view, separator: 44)
        XCTAssertEqual(s.columns, 3)
        XCTAssertEqual(s.values(row: 800), ["3", "line\nbreak", "last"])
        s.set(row: 800, column: 2, to: "edited")
        XCTAssertEqual(text(s), input.replacingOccurrences(of: "last", with: "edited"))
    }

    func testRestoringATableKeepsOnlyTheSameBuffersViewState() {
        let s = sheet()
        s.sort(column: 0, ascending: false)
        s.hide(column: 1)
        s.selectRows(1...2)
        s.set(row: 1, column: 0, to: "5")    // editing the key doesn't re-sort behind the cursor
        s.remember()
        let restored = Sheet(editor: s.editor, separator: 44)
        XCTAssertEqual(restored.order, [4, 3, 2, 1])
        XCTAssertEqual(restored.hidden, [1])
        XCTAssertTrue(restored.rowsChosen)
        XCTAssertEqual(restored.chosen.rows, s.chosen.rows)
        s.editor.load(TextBuffer(string: "id,name\n1,B\n2,A"), language: .plain)
        restored.remember()
        let other = Sheet(editor: s.editor, separator: 44)
        XCTAssertTrue(other.sortOrder.isEmpty)
        XCTAssertTrue(other.hidden.isEmpty)
        XCTAssertEqual(other.head, cell(0, 0))
    }

    func testSortingKeepsTheSameRecordsAndNeverAddsOthers() {
        let s = sheet("key,name\n3,C\n1,A\n2,B\n4,D")
        s.select(cell(0, 0))
        s.select(cell(1, 1), extending: true)
        s.sort(column: 0)    // C and A split
        XCTAssertEqual(s.head, cell(0, 1))
        XCTAssertEqual(s.anchor, s.head)
        XCTAssertEqual(s.chosenText, "A")
        s.selectRows(0...1)
        s.sort(column: 0)
        XCTAssertEqual(s.chosen.rows, 2...3)
        XCTAssertEqual(s.chosenText, "2\tB\n1\tA")
        s.unsorted()
        XCTAssertEqual(s.chosen.rows, 1...2)
        XCTAssertTrue(s.rowsChosen)
    }

    func testDraggingOnAHeaderDoesNotBeginACellSelection() throws {
        let s = sheet()
        s.select(cell(2, 1))
        let canvas = s.canvas, frame = canvas.frame(of: cell(-1, 2))
        func mouse(_ type: NSEvent.EventType, dx: CGFloat = 0) throws -> NSEvent {
            let at = canvas.convert(NSPoint(x: frame.midX + dx, y: frame.midY), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0,
                                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try mouse(.leftMouseDown))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, dx: 2))
        canvas.mouseUp(with: try mouse(.leftMouseUp, dx: 2))
        XCTAssertEqual(s.sortOrder.first?.column, 2)
        XCTAssertEqual(s.head, cell(3, 1))
        XCTAssertEqual(s.anchor, s.head)
        XCTAssertEqual(s.chosenText, "Granite Pass")
    }

    func testSourcePositionTracksTheFieldAcrossPhysicalLinesAndSorts() {
        let s = sheet("id,label,note\n2,\"🌷\nblue\",\"hi, you\"\n1,ok,end")
        s.sort(column: 0)
        s.select(cell(1, 2))
        XCTAssertEqual(s.sourcePosition, Pos(2, 7))
        s.select(cell(1, 1))
        XCTAssertEqual(s.sourcePosition, Pos(1, 3))
        s.editor.jump(to: Pos(2, 2))
        s.hide(column: 1)
        s.follow(s.editor.caret, reveal: true)
        XCTAssertTrue(s.hidden.isEmpty)
        XCTAssertEqual(s.head, cell(1, 1))
        XCTAssertEqual(s.sourcePosition, Pos(2, 2))
    }

    func testManualQuotesAndLiteralFieldsAreWrittenInTheSelectedDialect() {
        let view = sheet("a|b\n1|'x|y'\n").editor
        view.sheetQuote = 39
        let single = Sheet(editor: view, separator: 124)
        XCTAssertEqual(single.values(row: 0), ["1", "x|y"])
        single.set(row: 0, column: 1, to: "O'Brien|NY")
        XCTAssertEqual(text(single), "a|b\n1|'O''Brien|NY'\n")
        view.sheetQuote = nil
        let literal = Sheet(editor: view, separator: 124)
        XCTAssertEqual(literal.values(row: 0), ["1", "'O''Brien", "NY'"])
        literal.paste("2\tx|y")
        XCTAssertEqual(text(literal), "a|b\n1|'O''Brien|NY'\n")
        literal.set(row: 0, column: 1, to: "\"plain\"")
        XCTAssertEqual(text(literal), "a|b\n1|\"plain\"|NY'\n")
    }

    func testColumnColorsFollowQuotedNewlinesAndChangesToEarlierLines() {
        let view = sheet("a;b;c;d\n1;\"x;y\nz\";;4\n").editor
        let file = URL(fileURLWithPath: "/sample.csv")
        XCTAssertEqual(Language(url: file, lines: TextBuffer(string: "{\"id\":1},label").lines), .plain)
        view.detectTableFormat(for: file)
        let header = view.kinds(ofLine: 0)
        XCTAssertEqual(Set([header[0], header[2], header[4], header[6]]).count, 4)
        XCTAssertEqual(view.kinds(ofLine: 1)[4], header[2])    // a quoted semicolon
        XCTAssertEqual(view.kinds(ofLine: 2)[0], header[2])
        XCTAssertEqual(view.kinds(ofLine: 2)[4], header[6])
        view.replace(Pos(1, 2), Pos(1, 3), with: "")
        XCTAssertEqual(view.kinds(ofLine: 2)[0], header[0])
        view.undo(nil)
        XCTAssertEqual(view.kinds(ofLine: 2)[0], header[2])
        view.sheetQuote = nil
        view.detectTableFormat(for: file, force: true)
        XCTAssertEqual(view.kinds(ofLine: 2)[0], header[0])
    }

    private let dos = "id,name\r\n1,Eagle Ridge\r\n2,Lakeside Loop\r\n"

    func testAFileWithDosLineEndingsKeepsThemThroughEveryChange() {
        let changes: [(String, (Sheet) -> Void, String)] = [
            ("cell", { $0.set(row: 0, column: 1, to: "A, B") }, "id,name\r\n1,\"A, B\"\r\n2,Lakeside Loop\r\n"),
            ("title", { $0.retitle(column: 0, to: "n") }, "n,name\r\n1,Eagle Ridge\r\n2,Lakeside Loop\r\n"),
            ("add", { $0.select(Sheet.Cell(row: 1, column: 0)); $0.add(below: true) }, "id,name\r\n1,Eagle Ridge\r\n2,Lakeside Loop\r\n,\r\n"),
            ("delete", { $0.delete(rows: IndexSet(integer: 0)) }, "id,name\r\n2,Lakeside Loop\r\n"),
            ("duplicate", { $0.select(Sheet.Cell(row: 0, column: 0)); $0.duplicate() }, "id,name\r\n1,Eagle Ridge\r\n1,Eagle Ridge\r\n2,Lakeside Loop\r\n"),
            ("move", { $0.select(Sheet.Cell(row: 0, column: 0)); $0.moveRows(1) }, "id,name\r\n2,Lakeside Loop\r\n1,Eagle Ridge\r\n"),
            ("insert column", { $0.insertColumn(at: 1) }, "id,,name\r\n1,,Eagle Ridge\r\n2,,Lakeside Loop\r\n"),
            ("delete column", { $0.deleteColumn(0) }, "name\r\nEagle Ridge\r\nLakeside Loop\r\n"),
        ]
        for (name, change, expected) in changes {
            let s = sheet(dos)
            XCTAssertEqual(s.values(row: 0), ["1", "Eagle Ridge"], name)   // no stray \r in the last cell
            change(s)
            XCTAssertEqual(text(s), expected, name)
            s.step(back: true)
            XCTAssertEqual(text(s), dos, name + ", undone")
        }
    }

    func testTheLastLineWithoutALineBreakStaysWithoutOne() {
        let s = sheet("a,b\n1,2")
        s.set(row: 0, column: 1, to: "9")
        XCTAssertEqual(text(s), "a,b\n1,9")
        s.insertColumn(at: 0)
        XCTAssertEqual(text(s), ",a,b\n,1,9")
        s.deleteColumn(0)
        XCTAssertEqual(text(s), "a,b\n1,9")
    }

    private let ragged = "a,b,c\n1\n\n2,x\n3,y,z,extra\n"

    func testAColumnIsInsertedIntoShortAndLongLinesAndEmptyLinesStayEmpty() {
        let s = sheet(ragged)
        s.insertColumn(at: 2)
        XCTAssertEqual(text(s), "a,b,,c\n1,\n\n2,x,\n3,y,,z,extra\n")
        s.step(back: true)
        XCTAssertEqual(text(s), ragged)
    }

    func testAColumnIsDeletedOnlyFromTheLinesThatHaveIt() {
        let s = sheet(ragged)
        s.deleteColumn(1)
        XCTAssertEqual(text(s), "a,c\n1\n\n2\n3,z,extra\n")
        s.step(back: true)
        XCTAssertEqual(text(s), ragged)
    }

    func testDeletingTheFirstColumnEmptiesALineThatHasOnlyIt() {
        let s = sheet(ragged)
        s.deleteColumn(0)
        XCTAssertEqual(text(s), "b,c\n\n\nx\ny,z,extra\n")
    }

    func testQuotedCellsWithSeparatorsSurviveAColumnRewrite() {
        let s = sheet()
        s.insertColumn(at: 0)
        s.deleteColumn(0)
        XCTAssertEqual(text(s), trails)
        s.deleteColumn(2)
        XCTAssertEqual(lines(s)[1], "1,Eagle Ridge,\"Steep, exposed\"")
        XCTAssertEqual(lines(s)[4], "4,Mossy Creek,\"say \"\"hi\"\"\"")
    }

    func testColumnUndoAndRedoFollowTheDataAcrossTabChanges() {
        let s = sheet()
        s.sort(column: 1)
        s.sort(column: 2, extending: true)
        s.hide(column: 1)
        s.canvas.resized = [1: 180, 2: 220]
        let keys = s.sortOrder
        s.insertColumn(at: 0)
        s.step(back: true)
        XCTAssertEqual(s.sortOrder, keys)
        XCTAssertEqual(s.hidden, [1])
        XCTAssertEqual(s.canvas.resized, [1: 180, 2: 220])
        s.step(back: false)
        XCTAssertEqual(s.sortOrder.map(\.column), [2, 3])
        s.deleteColumn(2)
        XCTAssertEqual(s.sortOrder.map(\.column), [2])
        s.remember()
        let other = Sheet(editor: s.editor, separator: 44)
        other.canvas.resized[2] = 270
        other.step(back: true)
        XCTAssertEqual(other.hidden, [2])
        XCTAssertEqual(other.canvas.resized, [2: 180, 3: 270])
        XCTAssertEqual(other.sortOrder.map(\.column), [2, 3])
        other.step(back: false)
        XCTAssertEqual(other.canvas.resized, [2: 270])
        XCTAssertEqual(other.sortOrder.map(\.column), [2])
        XCTAssertTrue(other.hidden.isEmpty)
    }

    private func waitForSort(_ sheet: Sheet) async throws {
        for _ in 0..<500 where sheet.sorting { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(sheet.sorting)
    }

    func testRepeatedTextKeysMatchFinderOrderAndStableSecondarySort() async throws {
        let labels = ["a2", "a10", "a02", "A2", "A10", "å", "Иван", "猫", "", "a-2", "🙂"]
        let rows = (0..<1200).map { labels[$0 % labels.count] }
        let s = sheet("name,key\n" + rows.enumerated().map { "\($0.element),\($0.offset % 5)\n" }.joined())
        for ascending in [true, false] {
            s.applySort([GridSort(column: 0, ascending: ascending), GridSort(column: 1)])
            try await waitForSort(s)
            let expected = rows.indices.sorted { lhs, rhs in
                let comparison = rows[lhs].localizedStandardCompare(rows[rhs])
                if comparison == .orderedSame { return lhs % 5 < rhs % 5 }
                return comparison == (ascending ? .orderedAscending : .orderedDescending)
            }
            XCTAssertEqual(s.order, expected.map { $0 + 1 })
        }
    }

    func testBackgroundSortFollowsLatestSelectionAndEdits() async throws {
        let s = sheet("id,label\n" + (1...2000).map { "\($0),item\($0)\n" }.joined())
        s.sort(column: 1)
        XCTAssertTrue(s.sorting)
        s.sort(column: 0, ascending: false)
        s.select(cell(7, 0))
        s.set(row: 7, column: 0, to: "3000")
        try await waitForSort(s)
        XCTAssertEqual(s.order.first, 8)
        XCTAssertEqual(s.head, cell(0, 0))
        XCTAssertEqual(s.values(row: 0), ["3000", "item8"])
        XCTAssertEqual(s.order.last, 1)
        s.sort(column: 0, ascending: true)
        s.remember()
        let other = Sheet(editor: s.editor, separator: 44)
        try await waitForSort(other)
        XCTAssertEqual(other.head, cell(1999, 0))
        XCTAssertEqual(other.order.last, 8)
    }

    func testBackgroundSortSurvivesReopeningAndWaitsForCellEditor() async throws {
        let s = sheet("id\n" + (1...2000).map { "\($0)\n" }.joined())
        s.sort(column: 0, ascending: false)
        s.remember()
        XCTAssertFalse(s.sorting)
        let other = Sheet(editor: s.editor, separator: 44)
        other.canvas.setFrameSize(NSSize(width: 720, height: 480))
        XCTAssertTrue(other.sorting)
        other.edit(cell(2, 0), typed: "4000")
        for _ in 0..<500 where other.canvas.afterEditing == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(other.canvas.afterEditing)
        XCTAssertEqual(other.order.first, 1)
        other.endEditing(commit: true)
        try await waitForSort(other)
        XCTAssertEqual(other.order.first, 3)
        XCTAssertEqual(other.values(row: 0), ["4000"])
    }

    func testHiddenColumnsFollowAnInsertedAndADeletedColumn() {
        let s = sheet()
        s.hide(column: 2)
        s.insertColumn(at: 1)
        XCTAssertEqual(s.hidden, [3])
        s.deleteColumn(0)
        XCTAssertEqual(s.hidden, [2])
        s.deleteColumn(2)
        XCTAssertTrue(s.hidden.isEmpty)
    }
}
