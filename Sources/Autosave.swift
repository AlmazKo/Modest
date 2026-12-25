import Foundation

/// One idle timer per window. Each edit postpones the save without queuing another timer.
@MainActor final class Autosave {
    private static let environment = ProcessInfo.processInfo.environment
    private static let idle = environment["MODEST_AUTOSAVE"].flatMap(Double.init) ?? 15
    private static let allowed = environment["MODEST_AUTOSAVE"] != nil ||
        ["MODEST_DUMP", "MODEST_SNAPSHOT", "MODEST_TRACE", "MODEST_HOLD"].allSatisfy { environment[$0] == nil }

    static var enabled: Bool { Settings.autosave && allowed }

    private let save: () -> Void
    private var activity = Date.distantPast
    private var pending = false

    init(save: @escaping () -> Void) { self.save = save }

    func schedule() {
        activity = Date()
        guard !pending, Self.enabled else { return }
        pending = true
        wait(Self.idle)
    }

    private func wait(_ seconds: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            let remaining = Self.idle - Date().timeIntervalSince(activity)
            if remaining > 0.05 { wait(remaining); return }
            pending = false
            save()
        }
    }

    private var saving = false
    private var requestedAgain = false

    /// Limit peak memory to one encoded document. Coalesce requests arriving during a save.
    func start(_ docs: [Doc], didSave: @escaping @MainActor () -> Void) {
        guard Self.enabled else { return }
        if saving { requestedAgain = true; return }
        guard docs.contains(where: { $0.editor.isDirty }) else { return }
        saving = true
        Task {
            var saved = false
            for doc in docs {
                guard Self.enabled else { break }
                guard let request = doc.saveRequest() else { continue }
                guard let file = await request.prepare() else { continue }
                defer { file.remove() }
                guard Self.enabled else { break }
                Trace.mark("autosave commit begin")
                if doc.commit(file) { saved = true }
                Trace.mark("autosave commit end")
            }
            if saved { didSave() }
            saving = false
            if requestedAgain { requestedAgain = false; save() }
        }
    }
}

/// A worker can only write a private temporary file. Only the main actor can publish it.
struct SaveRequest: Sendable {
    let url: URL
    let stamp: Stamp
    let bufferID: ObjectIdentifier
    let edits: Int
    let encoding: FileEncoding
    let crlf: Bool
    let lines: TextLines

    struct Prepared: Sendable {
        let request: SaveRequest
        let temporary: DocumentFile.Staged

        func remove() {
            let folder = temporary.url.deletingLastPathComponent()
            DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: folder) }
        }
    }

    func prepare() async -> Prepared? {
        await Task.detached(priority: .utility) { () -> Prepared? in
            guard stamp.links == 1, let target = stamp.destination(for: url) else { return nil }
            guard stamp.verifiesContents(of: target),
                  let temporary = try? lines.stage(for: target, as: encoding, crlf: crlf) else { return nil }
            return Prepared(request: self, temporary: temporary)
        }.value
    }
}

extension Doc {
    func saveRequest() -> SaveRequest? {
        guard editor.isDirty, loading == nil, !editor.readOnly, let url, let onDisk else { return nil }
        let buffer = editor.buffer
        return SaveRequest(url: url, stamp: onDisk, bufferID: ObjectIdentifier(buffer), edits: buffer.edits,
                           encoding: encoding, crlf: buffer.crlf, lines: buffer.lines)
    }

    func commit(_ file: SaveRequest.Prepared) -> Bool {
        let request = file.request
        guard editor.isDirty, loading == nil, !editor.readOnly,
              let url, url == request.url, encoding == request.encoding, onDisk == request.stamp,
              ObjectIdentifier(editor.buffer) == request.bufferID, editor.buffer.edits == request.edits,
              editor.buffer.crlf == request.crlf else { return false }
        do {
            onDisk = try DocumentFile.publish(file.temporary, to: url, replacing: request.stamp)
        } catch { return false }
        finishSave()
        return true
    }

    /// Closing a tab must finish saving before the tab can go away.
    func saveIfUnchanged() -> Bool {
        guard editor.isDirty, loading == nil, !editor.readOnly, let url,
              let onDisk, onDisk.links == 1, onDisk == Stamp(url), onDisk.verifiesContents(of: url) else { return false }
        do {
            self.onDisk = try DocumentFile.save(editor.buffer, as: encoding, to: url, replacing: onDisk)
        } catch { return false }
        finishSave()
        return true
    }

    private func finishSave() {
        declined = nil
        editor.markSaved()
    }
}
