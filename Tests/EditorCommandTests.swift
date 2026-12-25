import XCTest
@testable import Modest

@MainActor
final class EditorCommandTests: XCTestCase {
    private func editor(_ text: String, _ language: Language = .plain) -> EditorView {
        // Cold grammar compilation is asynchronous. Command tests need the tree on the first keystroke.
        if case .code(let code) = language { XCTAssertNotNil(QuerySet.get(code)) }
        let view = EditorView()
        view.setFrameSize(NSSize(width: 720, height: 480))
        view.load(TextBuffer(string: text), language: language)
        return view
    }

    private func text(_ view: EditorView) -> String {
        String(decoding: view.buffer.data(), as: UTF8.self)
    }

    func testLargeGlyphsKeepSeparateSlotsAndSmallGlyphsKeepOriginalTexture() {
        for size in [24.0, 96.0] {
            let atlas = GlyphAtlas(key: AtlasKey(family: "", size: size, spacing: size == 24 ? 1.1 : 3),
                                   theme: .ideaLight, device: GPU.device)
            var slots = Set<Int>()
            func build() {
                slots.removeAll()
                for code in UInt16(33)...126 {
                    let slot = atlas.slot(code)
                    slots.insert(Int(slot.v) * atlas.texture.width + Int(slot.u))
                }
            }
            build()
            atlas.retryIfNeeded(build)
            XCTAssertEqual(slots.count, 94)
            XCTAssertEqual(atlas.pictures.width, 512)
            if size == 24 { XCTAssertEqual(atlas.texture.width, 1024) }
        }
    }

    func testRollbackNavigatesHunksAndCanBeUndone() {
        let original = "a = 2\nsame\nb = 3"
        let view = editor(original)
        view.setBaseline(TextBuffer(string: "a = 1\nsame\nb = 4").lines)
        view.showChange(at: 0)
        XCTAssertTrue(view.peekSummary.hasPrefix("lines 1..<2"))
        view.debugPeek("next")
        XCTAssertTrue(view.peekSummary.hasPrefix("lines 3..<4"))
        view.debugPeek("previous")
        view.debugPeek("rollback")
        XCTAssertEqual(text(view), "a = 1\nsame\nb = 3")
        view.undo(nil)
        XCTAssertEqual(text(view), original)
    }

    func testCompositionReplacesIntermediateTextAndUndoesOnce() {
        let view = editor("🚀")
        view.moveRight(nil)
        for partial in ["n", "ni"] {
            view.setMarkedText(partial, selectedRange: NSRange(), replacementRange: NSRange())
            XCTAssertTrue(view.hasMarkedText())
            XCTAssertEqual(view.markedRange(), NSRange(location: 2, length: partial.count))
            XCTAssertEqual(view.attributedSubstring(forProposedRange: view.markedRange(), actualRange: nil)?.string, partial)
        }
        view.insertText("你", replacementRange: NSRange())
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(text(view), "🚀你")
        view.undo(nil)
        XCTAssertEqual(text(view), "🚀")
    }

    func testOccurrenceSelectionAndEscape() {
        let view = editor("abc def\nabc\nabc")
        view.addNextOccurrence(nil)
        view.addNextOccurrence(nil)
        XCTAssertEqual(view.caretSummary, "1:1-1:4 2:1-2:4")
        view.unselectOccurrence(nil)
        XCTAssertEqual(view.selectedText, "abc")
        view.selectAllOccurrences(nil)
        view.insertText("X", replacementRange: NSRange())
        XCTAssertEqual(text(view), "X def\nX\nX")
        view.cancelOperation(nil)
        XCTAssertFalse(view.caretSummary.contains(" "))
    }

    func testClonedCaretsDeleteWholeUnicodeCharacters() {
        let view = editor("🚀a\n🚀b")
        view.debugCarets("clone:1")
        view.doCommand(by: #selector(NSResponder.moveRight(_:)))
        view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(text(view), "a\nb")
        view.undo(nil)
        XCTAssertEqual(text(view), "🚀a\n🚀b")
    }

    func testMovingJSONMembersKeepsCommas() {
        let source = "{\n  \"a\": [\n    1\n  ],\n  \"b\": 2\n}"
        let view = editor(source, .code(.json))
        view.goTo(line: 2, column: 3)
        view.moveStatementDown(nil)
        XCTAssertEqual(text(view), "{\n  \"b\": 2,\n  \"a\": [\n    1\n  ]\n}")
        view.moveStatementUp(nil)
        XCTAssertEqual(text(view), source)
    }

    func testLineOperationsAtEndOfDocument() {
        let view = editor("abc def\nabc")
        view.moveDown(nil)
        view.moveLineUp(nil)
        view.toggleCase(nil)
        XCTAssertEqual(text(view), "ABC\nabc def")
        view.moveLineDown(nil)
        XCTAssertEqual(text(view), "abc def\nABC")
        view.moveToEndOfDocument(nil)
        view.deleteLine(nil)
        XCTAssertEqual(text(view), "abc def")
        view.undo(nil)
        view.moveToBeginningOfDocument(nil)
        view.joinLines(nil)
        XCTAssertEqual(text(view), "abc def ABC")
    }

    func testAutoIndentAndOutdent() {
        let view = editor("{}", .code(.swift))
        view.moveRight(nil)
        view.insertNewline(nil)
        XCTAssertEqual(text(view), "{\n    \n}")
        view.deleteBackward(nil)
        XCTAssertEqual(text(view), "{\n\n}")
        view.insertTab(nil)
        view.insertText("}", replacementRange: NSRange())
        XCTAssertEqual(text(view), "{\n}\n}")
        let python = editor("if x:", .code(.python))
        python.moveToEndOfLine(nil)
        python.insertNewline(nil)
        python.insertText("return x", replacementRange: NSRange())
        python.insertNewline(nil)
        XCTAssertEqual(text(python), "if x:\n    return x\n")
    }

    func testCommentAndIndentRoundTrips() {
        for language: CodeLanguage in [.swift, .html, .css, .python] {
            let source = "    first\n\n    second"
            let view = editor(source, .code(language))
            view.selectAll(nil)
            view.toggleComment(nil)
            XCTAssertNotEqual(text(view), source)
            view.selectAll(nil)
            view.toggleComment(nil)
            XCTAssertEqual(text(view), source)
            view.selectAll(nil)
            view.insertTab(nil)
            XCTAssertNotEqual(text(view), source)
            view.insertBacktab(nil)
            XCTAssertEqual(text(view), source)
        }
    }

    func testBlockCommentAroundSelectionAndFromInside() {
        let view = editor("let x = 1", .code(.swift))
        view.moveWordRightAndModifySelection(nil)
        view.toggleBlockComment(nil)
        XCTAssertEqual(text(view), "/* let */ x = 1")
        view.goTo(line: 1, column: 5)
        view.toggleBlockComment(nil)
        XCTAssertEqual(text(view), "let x = 1")
    }

    func testSelectionExpansionAndMatchingBraces() {
        let view = editor("let x = call(value)", .code(.swift))
        view.goTo(line: 1, column: 15)
        view.extendSelection(nil)
        XCTAssertEqual(view.selectedText, "value")
        view.extendSelection(nil)
        XCTAssertNotEqual(view.selectedText, "value")
        view.shrinkSelection(nil)
        XCTAssertEqual(view.selectedText, "value")
        view.goTo(line: 1, column: 13)
        view.matchingBrace(nil)
        XCTAssertEqual(view.caret, Pos(0, 19))
    }

    func testWordAndLineDeletionUndo() {
        let view = editor("one two\nthree")
        view.moveWordRight(nil)
        view.deleteWordBackward(nil)
        XCTAssertEqual(text(view), " two\nthree")
        view.undo(nil)
        view.moveToBeginningOfLine(nil)
        view.deleteWordForward(nil)
        XCTAssertEqual(text(view), " two\nthree")
        view.deleteToEndOfLine(nil)
        view.deleteForward(nil)
        XCTAssertEqual(text(view), "three")
        view.moveToEndOfLine(nil)
        view.deleteToBeginningOfLine(nil)
        XCTAssertEqual(text(view), "")
    }

    func testNewLinesBeforeAndAfterPreserveIndent() {
        let view = editor("    x")
        view.startNewLine(nil)
        XCTAssertEqual(text(view), "    x\n    ")
        view.moveUp(nil)
        view.startNewLineBefore(nil)
        XCTAssertEqual(text(view), "    \n    x\n    ")
    }
}

extension EditorCommandTests {
    func testReloadFollowsUnchangedLineAcrossChangesAndUndo() {
        let view = editor("old\nkeep\nend")
        view.goTo(line: 2, column: 3)
        let replacement = TextBuffer(string: "new\nmore\nkeep\nlast").lines
        XCTAssertTrue(view.reload(replacement, crlf: true))
        XCTAssertEqual(view.caret, Pos(2, 2))
        XCTAssertFalse(view.isDirty)
        XCTAssertEqual(text(view), "new\r\nmore\r\nkeep\r\nlast")
        XCTAssertFalse(view.reload(replacement, crlf: true))
        view.undo(nil)
        XCTAssertEqual(text(view), "old\r\nkeep\r\nend")
        XCTAssertTrue(view.isDirty)
    }

    func testReloadHandlesPureInsertionsAndDeletions() {
        let view = editor("a\nb")
        for source in ["a\nb\nc", "a\nc", "a", "x\na"] {
            XCTAssertTrue(view.reload(TextBuffer(string: source).lines, crlf: false))
            XCTAssertEqual(text(view), source)
        }
    }

    func testNestedMarkdownFoldsIgnoreHeadingsInCode() {
        let view = editor("# Title\n## Sub\n```\n# example\n```\n\n# Next", .markdown)
        view.goTo(line: 4, column: 1)
        view.foldCollapse(nil)
        XCTAssertTrue(view.foldSummary.contains("3-5"))
        view.foldCollapse(nil)
        XCTAssertTrue(view.foldSummary.contains("2-5"))
        view.foldExpand(nil)
        XCTAssertFalse(view.foldSummary.contains("2-5"))
        view.foldExpandAll(nil)
        XCTAssertTrue(view.foldSummary.contains("rows 7"))
    }

    func testBlockNavigationWithBracesAndIndentation() {
        let view = editor("func f() {\n    print(1)\n}", .code(.swift))
        view.goTo(line: 2, column: 6)
        view.blockStart(nil)
        XCTAssertEqual(view.caret, Pos(0, 9))
        view.goTo(line: 2, column: 6)
        view.blockEnd(nil)
        XCTAssertEqual(view.caret, Pos(2, 1))
        let python = editor("if x:\n    first()\n    last()\ndone()", .code(.python))
        python.goTo(line: 3, column: 6)
        python.blockStart(nil)
        XCTAssertEqual(python.caret.line, 0)
        python.goTo(line: 2, column: 6)
        python.blockEnd(nil)
        XCTAssertEqual(python.caret.line, 2)
    }

    func testSelectionStatusCountsUTF16AndLineBreaksAfterEdits() {
        let view = editor("a\n🚀\nabc\nd")
        view.selectAll(nil)
        XCTAssertTrue(view.positionStatus.contains("10"))
        view.moveUpAndModifySelection(nil)
        XCTAssertTrue(view.positionStatus.contains("6"))
        view.moveDownAndModifySelection(nil)
        XCTAssertTrue(view.positionStatus.contains("10"))
        view.goTo(line: 2, column: 1)
        view.insertText("x", replacementRange: NSRange())
        view.selectAll(nil)
        XCTAssertTrue(view.positionStatus.contains("11"))
    }
}

extension EditorCommandTests {
    func testTypingAfterSaveStartsANewUndoStep() {
        let view = editor("")
        view.insertText("a", replacementRange: NSRange())
        view.markSaved()
        view.insertText("b", replacementRange: NSRange())
        XCTAssertTrue(view.isDirty)
        view.undo(nil)
        XCTAssertEqual(text(view), "a")
        XCTAssertFalse(view.isDirty)
        view.redo(nil)
        XCTAssertEqual(text(view), "ab")
        XCTAssertTrue(view.isDirty)
    }

    func testDivergingUndoHistoryCannotReturnToDiscardedSavePoint() {
        let view = editor("old")
        view.insertText("first ", replacementRange: NSRange())
        view.markSaved()
        view.undo(nil)
        view.insertText("other ", replacementRange: NSRange())
        XCTAssertEqual(text(view), "other old")
        XCTAssertTrue(view.isDirty)
        view.redo(nil)
        XCTAssertEqual(text(view), "other old")
        view.undo(nil)
        XCTAssertTrue(view.isDirty)
        view.redo(nil)
        XCTAssertTrue(view.isDirty)
        view.markSaved()
        XCTAssertFalse(view.isDirty)
    }

    func testUndoAndRedoCanStillReachAnEarlierSavePoint() {
        let view = editor("")
        view.insertText("saved", replacementRange: NSRange())
        view.markSaved()
        view.insertText(" one", replacementRange: NSRange())
        view.undo(nil)
        view.insertText(" two", replacementRange: NSRange())
        view.undo(nil)
        XCTAssertEqual(text(view), "saved")
        XCTAssertFalse(view.isDirty)
        view.undo(nil)
        XCTAssertTrue(view.isDirty)
        view.redo(nil)
        XCTAssertFalse(view.isDirty)
    }

    func testSaveSplitsGroupedTypingAtMultipleCarets() {
        let view = editor("a\nb")
        view.debugCarets("add:2:1")
        view.insertText("1", replacementRange: NSRange())
        view.markSaved()
        view.insertText("2", replacementRange: NSRange())
        view.undo(nil)
        XCTAssertEqual(text(view), "1a\n1b")
        XCTAssertEqual(view.caretSummary, "1:2 2:2")
        XCTAssertFalse(view.isDirty)
    }
}

extension EditorCommandTests {
    func testDeleteLineOnceForSeveralCaretsOnTheSameRow() {
        let view = editor("keep\nremove\nremove too\nsurvivor")
        view.goTo(line: 2, column: 2)
        view.debugCarets("add:2:5")
        view.debugCarets("add:3:3")
        let before = view.caretSummary
        view.deleteLine(nil)
        XCTAssertEqual(text(view), "keep\nsurvivor")
        view.undo(nil)
        XCTAssertEqual(text(view), "keep\nremove\nremove too\nsurvivor")
        XCTAssertEqual(view.caretSummary, before)
        view.redo(nil)
        XCTAssertEqual(text(view), "keep\nsurvivor")
    }

    func testJoiningSelectionAcrossBlankLinesUndoesOnce() {
        let source = "alpha  \r\n\tbeta\r\n\r\n  gamma"
        let view = editor(source)
        view.selectAll(nil)
        view.joinLines(nil)
        XCTAssertEqual(text(view), "alpha beta gamma")
        XCTAssertEqual(view.caret, Pos(0, 10))
        view.undo(nil)
        XCTAssertEqual(text(view), source)
        XCTAssertEqual(view.caretSummary, "1:1-4:8")
        view.redo(nil)
        XCTAssertEqual(text(view), "alpha beta gamma")
    }

    func testJoinWithDuplicateAndIndependentCarets() {
        let view = editor("abc\ndef\n123\n456\nend")
        view.debugCarets("add:1:3")
        view.debugCarets("add:3:1")
        let before = view.caretSummary
        view.joinLines(nil)
        XCTAssertEqual(text(view), "abc def\n123 456\nend")
        view.undo(nil)
        XCTAssertEqual(view.caretSummary, before)
        XCTAssertFalse(view.isDirty)
    }

    func testJoinAtEndDoesNotConsumeUndoOrCollapseSelection() {
        let view = editor("first\nend")
        view.insertText("x", replacementRange: NSRange())
        view.moveToEndOfDocument(nil)
        view.moveWordLeftAndModifySelection(nil)
        view.joinLines(nil)
        XCTAssertEqual(view.selectedText, "end")
        view.undo(nil)
        XCTAssertEqual(text(view), "first\nend")
    }

    func testIndentExcludesLineAtSelectionEnd() {
        let view = editor("first\nsecond\nthird")
        view.moveDownAndModifySelection(nil)
        view.moveDownAndModifySelection(nil)
        view.insertTab(nil)
        XCTAssertEqual(text(view), "  first\n  second\nthird")
        view.undo(nil)
        XCTAssertEqual(view.caretSummary, "1:1-3:1")
    }

    func testDeleteWordAtNewlineStopsBeforeNextWord() {
        let view = editor("a\nb")
        view.moveToEndOfLine(nil)
        view.deleteWordForward(nil)
        XCTAssertEqual(text(view), "ab")
        view.undo(nil)
        view.goTo(line: 2, column: 1)
        view.deleteWordBackward(nil)
        XCTAssertEqual(text(view), "ab")
    }

    func testDeleteLineThroughKeyCommandKeepsAdjacentRowsDistinct() {
        let view = editor("aa\nbb\ncc\ndd")
        view.debugCarets("add:1:2")
        view.debugCarets("add:2:1")
        view.doCommand(by: #selector(EditorView.deleteLine(_:)))
        XCTAssertEqual(text(view), "cc\ndd")
        view.undo(nil)
        XCTAssertEqual(text(view), "aa\nbb\ncc\ndd")
    }

    func testMovingWholeLinesToEndClipsBothSelectionDirections() {
        for backwards in [false, true] {
            let view = editor("first\nsecond\nlast")
            if backwards {
                view.goTo(line: 3, column: 1)
                view.moveToBeginningOfDocumentAndModifySelection(nil)
            } else {
                view.moveDownAndModifySelection(nil)
                view.moveDownAndModifySelection(nil)
            }
            view.moveLineDown(nil)
            XCTAssertEqual(text(view), "last\nfirst\nsecond")
            XCTAssertEqual(view.caretSummary, "2:1-3:7")
            XCTAssertEqual(view.caret, backwards ? Pos(1, 0) : Pos(2, 6))
            view.undo(nil)
            XCTAssertEqual(view.caretSummary, "1:1-3:1")
        }
    }
}
