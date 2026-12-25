import XCTest
@testable import Modest

@MainActor
final class AutosaveTests: XCTestCase {
    private func editedDocument() throws -> Doc {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("old".utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let doc = Doc()
        doc.url = url
        doc.onDisk = try DocumentFile.snapshot(url).stamp
        doc.editor.load(TextBuffer(string: "old"), language: .plain)
        doc.editor.insertText("new ", replacementRange: NSRange())
        return doc
    }

    func testInitialSnapshotCannotAdoptAReplacementBeforeDisplay() throws {
        let doc = try editedDocument()
        let url = try XCTUnwrap(doc.url)
        let loaded = try DocumentFile.snapshot(url)
        try Data("other".utf8).write(to: url, options: .atomic)
        doc.onDisk = loaded.stamp
        XCTAssertEqual(loaded.data, Data("old".utf8))
        XCTAssertFalse(doc.saveIfUnchanged())
        XCTAssertEqual(try Data(contentsOf: url), Data("other".utf8))
    }

    func testInPlaceChangeWithRestoredModificationTimeStopsPreparedSave() async throws {
        let doc = try editedDocument()
        let url = try XCTUnwrap(doc.url)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        doc.onDisk = Stamp(url)
        let prepared = try await prepare(doc)
        defer { prepared.remove() }
        let file = try FileHandle(forWritingTo: url)
        try file.write(contentsOf: Data("new".utf8))
        try file.close()
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        XCTAssertTrue(prepared.request.stamp.sameFile(as: try XCTUnwrap(Stamp(url))))
        XCTAssertFalse(doc.commit(prepared))
        XCTAssertFalse(doc.saveIfUnchanged())
        XCTAssertEqual(try Data(contentsOf: url), Data("new".utf8))
    }

    func testTrashKeepsDirtyDocumentsAndClearsUnrelatedPreview() throws {
        let doc = try editedDocument()
        let url = try XCTUnwrap(doc.url)
        let preview = url.appendingPathExtension("png")
        doc.refused = preview
        doc.refusedPicture = true
        XCTAssertFalse(doc.shouldCloseAfterTrash(preview))
        XCTAssertEqual(doc.shown, url)
        XCTAssertFalse(doc.shouldCloseAfterTrash(url.deletingLastPathComponent()))
        XCTAssertTrue(doc.missing)
        XCTAssertTrue(doc.editor.isDirty)
        XCTAssertEqual(doc.editor.buffer.data(), Data("new old".utf8))
        doc.editor.undo(nil)
        XCTAssertTrue(doc.shouldCloseAfterTrash(url))
    }

    func testAutosaveChecksBytesWhenMetadataAloneMatches() async throws {
        let doc = try editedDocument()
        let url = try XCTUnwrap(doc.url)
        let digest = try XCTUnwrap(doc.onDisk?.digest)
        try Data("new".utf8).write(to: url)
        // Simulate a filesystem returning indistinguishable timestamps.
        doc.onDisk = Stamp(url)?.recording(digest)
        let request = try XCTUnwrap(doc.saveRequest())
        let prepared = await request.prepare()
        defer { prepared?.remove() }
        XCTAssertNil(prepared)
        XCTAssertFalse(doc.saveIfUnchanged())
        XCTAssertEqual(try Data(contentsOf: url), Data("new".utf8))
    }

    func testChangedStagingFileIsNeverPublished() async throws {
        let doc = try editedDocument()
        let prepared = try await prepare(doc)
        defer { prepared.remove() }
        try Data("changed".utf8).write(to: prepared.temporary.url, options: .atomic)
        XCTAssertFalse(doc.commit(prepared))
        XCTAssertTrue(doc.editor.isDirty)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(doc.url)), Data("old".utf8))
    }

    func testExternalEditSurvivesAutosave() throws {
        let doc = try editedDocument()
        let url = try XCTUnwrap(doc.url)
        try Data("external".utf8).write(to: url, options: .atomic)
        XCTAssertFalse(doc.saveIfUnchanged())
        XCTAssertTrue(doc.editor.isDirty)
        XCTAssertEqual(try Data(contentsOf: url), Data("external".utf8))
    }

    func testDeletedFileStaysDeleted() throws {
        let doc = try editedDocument()
        let url = try XCTUnwrap(doc.url)
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(doc.saveIfUnchanged())
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(doc.editor.isDirty)
    }

    func testOnlyWritableCompleteDocumentIsSaved() throws {
        let doc = try editedDocument()
        let url = try XCTUnwrap(doc.url)
        doc.loading = url
        XCTAssertFalse(doc.saveIfUnchanged())
        doc.loading = nil
        doc.editor.readOnly = true
        XCTAssertFalse(doc.saveIfUnchanged())
        XCTAssertEqual(try Data(contentsOf: url), Data("old".utf8))
        doc.editor.readOnly = false
        XCTAssertTrue(doc.saveIfUnchanged())
        XCTAssertEqual(doc.onDisk, Stamp(url))
        XCTAssertEqual(try Data(contentsOf: url), Data("new old".utf8))
        XCTAssertFalse(doc.editor.isDirty)
        XCTAssertFalse(doc.saveIfUnchanged())
    }

    private func prepare(_ doc: Doc) async throws -> SaveRequest.Prepared {
        let request = try XCTUnwrap(doc.saveRequest())
        let result = await request.prepare()
        return try XCTUnwrap(result)
    }

    func testPreparedSaveCannotOverwriteLaterTypingOrUndo() async throws {
        let doc = try editedDocument()
        let url = try XCTUnwrap(doc.url)
        let file = try await prepare(doc)
        defer { file.remove() }
        doc.editor.insertText("more ", replacementRange: NSRange())
        XCTAssertFalse(doc.commit(file))
        XCTAssertTrue(doc.editor.isDirty)
        let next = try await prepare(doc)
        defer { next.remove() }
        doc.editor.undo(nil)
        XCTAssertFalse(doc.commit(next))
        XCTAssertEqual(try Data(contentsOf: url), Data("old".utf8))
        doc.editor.redo(nil)
        let latest = try await prepare(doc)
        defer { latest.remove() }
        XCTAssertTrue(doc.commit(latest))
        XCTAssertFalse(doc.editor.isDirty)
        XCTAssertEqual(try Data(contentsOf: url), Data("new more old".utf8))
    }

    func testPreparedSaveRechecksExternalChangesAndDeletion() async throws {
        let doc = try editedDocument()
        let url = try XCTUnwrap(doc.url)
        let file = try await prepare(doc)
        defer { file.remove() }
        try Data("external".utf8).write(to: url, options: .atomic)
        XCTAssertFalse(doc.commit(file))
        XCTAssertEqual(try Data(contentsOf: url), Data("external".utf8))
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(doc.commit(file))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(doc.editor.isDirty)
    }

    func testPreparedSaveRejectsChangedDocumentIdentity() async throws {
        let doc = try editedDocument()
        let url = try XCTUnwrap(doc.url)
        let file = try await prepare(doc)
        defer { file.remove() }
        doc.encoding = .windows1251
        XCTAssertFalse(doc.commit(file))
        doc.encoding = .utf8
        doc.url = url.appendingPathExtension("moved")
        XCTAssertFalse(doc.commit(file))
        doc.url = url
        doc.editor.load(TextBuffer(string: "fresh"), language: .plain)
        doc.editor.insertText("other ", replacementRange: NSRange())
        XCTAssertFalse(doc.commit(file))
        doc.discard()
        XCTAssertFalse(doc.commit(file))
        XCTAssertEqual(try Data(contentsOf: url), Data("old".utf8))
    }

    func testPreparedSavePreservesPermissionsEncodingAndLineEndings() async throws {
        let doc = try editedDocument()
        let url = try XCTUnwrap(doc.url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        doc.onDisk = Stamp(url)
        doc.encoding = FileEncoding(encoding: .utf16LittleEndian, bom: true)
        doc.editor.buffer.crlf = true
        doc.editor.insertText("line\n", replacementRange: NSRange())
        let file = try await prepare(doc)
        defer { file.remove() }
        XCTAssertTrue(doc.commit(file))
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o700)
        let bytes = Data([0xff, 0xfe]) + "new line\r\nold".data(using: .utf16LittleEndian)!
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(doc.onDisk, Stamp(url))
    }

    func testAtomicReplacementWithSameSizeAndTimestampInvalidatesPreparedSave() async throws {
        let doc = try editedDocument()
        let url = try XCTUnwrap(doc.url)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let fm = FileManager.default
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        doc.onDisk = Stamp(url)
        let pending = try await prepare(doc)
        defer { pending.remove() }
        try Data("new".utf8).write(to: url, options: .atomic)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        XCTAssertNotEqual(doc.onDisk, Stamp(url))
        XCTAssertFalse(doc.commit(pending))
        XCTAssertFalse(doc.saveIfUnchanged())
        XCTAssertEqual(try Data(contentsOf: url), Data("new".utf8))
    }

    func testRecreateNeverReplacesAnInterveningFileOrBrokenLink() throws {
        let doc = try editedDocument()
        let url = try XCTUnwrap(doc.url)
        let fm = FileManager.default
        let bytes = Data("saved".utf8)
        XCTAssertThrowsError(try DocumentFile.save(TextBuffer(data: bytes), as: .utf8, to: url, replacing: nil))
        XCTAssertEqual(try Data(contentsOf: url), Data("old".utf8))
        try fm.removeItem(at: url)
        try fm.createSymbolicLink(atPath: url.path, withDestinationPath: "missing")
        XCTAssertThrowsError(try DocumentFile.save(TextBuffer(data: bytes), as: .utf8, to: url, replacing: nil))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: url.path), "missing")
        try fm.removeItem(at: url)
        try DocumentFile.save(TextBuffer(data: bytes), as: .utf8, to: url, replacing: nil)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }
}
