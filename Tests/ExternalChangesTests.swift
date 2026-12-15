import XCTest
@testable import Modest

final class ExternalChangesTests: XCTestCase {
    private func lines(_ text: String) -> TextLines { TextBuffer(string: text).lines }

    func testIndependentChangesInEitherOrder() {
        for (original, a, b, expected) in [
            ("a\nb\nc", "A\nb\nc", "a\nb\nC", "A\nb\nC"),
            ("a\nb\nc", "b\nc", "a\nb\nc\nd", "b\nc\nd"),
            ("a\nb", "a\nx\nb", "a\nB", "a\nx\nB"),
            ("a\nb\nc", "A\nb\nc", "A\nb\nC", "A\nb\nC"),
            ("a\nb\nc", "A\nb\nc", "a\nB\nc", "A\nB\nc"),
            ("a\nb", "a\nb\n", "A\nb", "A\nb\n"),
        ] {
            for (local, disk) in [(a, b), (b, a)] {
                XCTAssertEqual(LineDiff.merge(base: lines(original), local: lines(local), disk: lines(disk)), lines(expected))
            }
        }
    }

    func testEveryPairOfLineEditsIncludingRepeatedContext() {
        let original = Array(repeating: "context", count: 20)
        let base = lines(original.joined(separator: "\n"))
        for i in original.indices {
            for j in original.indices {
                var a = original, b = original, both = original
                a[i] = "left"; b[j] = "right"
                both[i] = "left"; both[j] = "right"
                let merged = LineDiff.merge(base: base, local: lines(a.joined(separator: "\n")),
                                            disk: lines(b.joined(separator: "\n")))
                XCTAssertEqual(merged, i == j ? nil : lines(both.joined(separator: "\n")), "lines \(i), \(j)")
            }
        }
    }

    func testRejectsOverlapAndCompetingInsertions() {
        for (a, b) in [("A\nb\nc", "B\nb\nc"), ("a\nx\nb\nc", "a\ny\nb\nc"),
                       ("a\nB\nc", "a\nc"), ("c", "a\nx\nb\nc")] {
            XCTAssertNil(LineDiff.merge(base: lines("a\nb\nc"), local: lines(a), disk: lines(b)))
        }
    }

    @MainActor func testMergeAndUndoKeepTheNewBase() throws {
        let view = EditorView()
        view.tracksDisk = true
        view.load(TextBuffer(string: "a\nb"), language: .plain)
        view.insertText("x", replacementRange: NSRange())
        XCTAssertEqual(view.mergeBase, lines("a\nb"))
        view.reload(lines("xa\nB"), crlf: true, diskBase: lines("a\nB"))
        XCTAssertTrue(view.isDirty)
        view.undo(nil)
        XCTAssertEqual(view.buffer.lines, lines("xa\nb"))
        XCTAssertEqual(view.mergeBase, lines("a\nB"))
        view.undo(nil)
        XCTAssertTrue(view.isDirty)
        view.redo(nil)
        view.redo(nil)
        view.markSaved()
        XCTAssertNil(view.mergeBase)
        view.undo(nil)
        XCTAssertEqual(view.mergeBase, lines("xa\nB"))
    }

    func testNestedDiff3EmptySidesAndNoFinalNewline() {
        let text = """
        <<<<<<< ours
        <<<<<<< nested
        =======
        >>>>>>> other
        ||||||| base
        original
        =======
        >>>>>>> theirs
        <<<<<<<< more
        ========
        >>>>>>>> end
        """
        XCTAssertEqual(ConflictMarkers.starts(in: lines(text)), [0, 1, 8])
    }

    func testIgnoresIncompleteBlocksAndLookalikes() {
        let text = "<<<<<<<x\n=======\n>>>>>>> y\n<<<<<<< a\n>>>>>>> b\n<<<<<<< c\n========\n>>>>>>> d\n<<<<<<< e\n======="
        XCTAssertEqual(ConflictMarkers.starts(in: lines(text)), [])
    }
}

@MainActor
final class DiskRaceTests: XCTestCase {
    private func openFile() throws -> (Doc, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let text = "one\ntwo\nthree"
        try Data(text.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let doc = Doc()
        doc.url = url
        doc.onDisk = try XCTUnwrap(Stamp(url))
        doc.editor.load(TextBuffer(string: text), language: .plain)
        doc.editor.insertText("X", replacementRange: NSRange())
        return (doc, url)
    }

    /// Leave publication to the caller so an edit can always land between I/O and application.
    private func prepare(_ doc: Doc, _ url: URL) async throws -> (DiskCheck, DiskCheck.Revision) {
        let check = DiskCheck(doc, url: url, stamp: try XCTUnwrap(Stamp(url)))
        let revision = await check.read()
        return (check, try XCTUnwrap(revision))
    }

    func testTypingDuringReadRetriesWithBothLocalEdits() async throws {
        let (doc, url) = try openFile()
        try Data("one\ntwo\nTHREE".utf8).write(to: url, options: .atomic)
        let (first, old) = try await prepare(doc, url)
        doc.editor.insertText("Y", replacementRange: NSRange())
        XCTAssertEqual(first.apply(old, to: doc), .stale)
        XCTAssertNil(doc.declined)
        XCTAssertFalse(doc.saveIfUnchanged())
        let (retry, fresh) = try await prepare(doc, url)
        XCTAssertEqual(retry.apply(fresh, to: doc), .accepted)
        XCTAssertTrue(doc.saveIfUnchanged())
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "XYone\ntwo\nTHREE")
    }

    func testNewerOverlappingWriteInvalidatesAnIndependentMerge() async throws {
        let (doc, url) = try openFile()
        try Data("one\ntwo\nTHREE".utf8).write(to: url, options: .atomic)
        let (first, old) = try await prepare(doc, url)
        try Data("other\ntwo\nTHREE".utf8).write(to: url, options: .atomic)
        XCTAssertEqual(first.apply(old, to: doc), .stale)
        let (retry, fresh) = try await prepare(doc, url)
        XCTAssertEqual(retry.apply(fresh, to: doc), .conflict)
        XCTAssertEqual(doc.declined, Stamp(url))
        XCTAssertFalse(doc.saveIfUnchanged())
        XCTAssertEqual(doc.editor.buffer.data(), Data("Xone\ntwo\nthree".utf8))
        XCTAssertEqual(try Data(contentsOf: url), Data("other\ntwo\nTHREE".utf8))
        try Data("later".utf8).write(to: url, options: .atomic)
        XCTAssertEqual(retry.apply(fresh, to: doc, discardLocal: true), .stale)
        XCTAssertTrue(doc.editor.isDirty)
    }

    func testSecondMergeUsesFirstDiskVersionAndInvalidatesPreparedAutosave() async throws {
        let (doc, url) = try openFile()
        let request = try XCTUnwrap(doc.saveRequest())
        let prepared = await request.prepare()
        let save = try XCTUnwrap(prepared)
        defer { save.remove() }
        for last in ["THREE", "new", "three"] {
            try Data("one\ntwo\n\(last)".utf8).write(to: url, options: .atomic)
            let (check, next) = try await prepare(doc, url)
            XCTAssertEqual(check.apply(next, to: doc), .accepted)
            XCTAssertEqual(doc.editor.buffer.data(), Data("Xone\ntwo\n\(last)".utf8))
            XCTAssertTrue(doc.editor.isDirty)
            XCTAssertFalse(doc.commit(save))
            XCTAssertEqual(try Data(contentsOf: url), Data("one\ntwo\n\(last)".utf8))
        }
    }

    func testCompetingPublisherCannotEnterFinalReplacement() async throws {
        let (doc, url) = try openFile()
        let request = try XCTUnwrap(doc.saveRequest())
        let prepared = await request.prepare()
        let save = try XCTUnwrap(prepared)
        defer { save.remove() }
        try request.stamp.replace(url) { target in
            XCTAssertFalse(doc.commit(save))
            XCTAssertFalse(doc.saveIfUnchanged())
            try Data("other".utf8).write(to: target, options: .atomic)
        }
        XCTAssertFalse(doc.commit(save))
        XCTAssertEqual(try Data(contentsOf: url), Data("other".utf8))
    }

    func testPermissionRevokedBetweenPreparationAndPublication() async throws {
        let (doc, url) = try openFile()
        let request = try XCTUnwrap(doc.saveRequest())
        let prepared = await request.prepare()
        let save = try XCTUnwrap(prepared)
        defer { save.remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        XCTAssertFalse(doc.commit(save))
        XCTAssertFalse(doc.saveIfUnchanged())
        XCTAssertEqual(try Data(contentsOf: url), Data("one\ntwo\nthree".utf8))
    }

    func testDeleteUndoAndBufferReplacementInvalidatePendingReads() async throws {
        for action in ["delete", "undo", "replace", "path", "encoding", "loading"] {
            let (doc, url) = try openFile()
            try Data("one\ntwo\nexternal".utf8).write(to: url, options: .atomic)
            let (check, revision) = try await prepare(doc, url)
            switch action {
            case "delete": try FileManager.default.removeItem(at: url)
            case "undo": doc.editor.undo(nil)
            case "replace": doc.editor.load(TextBuffer(string: "different"), language: .plain)
            case "path": doc.url = url.appendingPathExtension("other")
            case "encoding": doc.encoding = .windows1251
            default: doc.loading = url
            }
            let before = doc.editor.buffer.data()
            XCTAssertEqual(check.apply(revision, to: doc), .stale, action)
            XCTAssertEqual(doc.editor.buffer.data(), before, action)
        }
    }
}
