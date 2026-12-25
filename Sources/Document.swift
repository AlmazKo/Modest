import Foundation
import CryptoKit

/// What tells one version of a file on disk from another without reading it.
struct Stamp: Equatable {
    private let device: dev_t, inode: ino_t, size: off_t
    private let seconds: Int, nanoseconds: Int, changed: Int, changedNanos: Int
    let links: nlink_t

    // A stat-only poll compares metadata. The background writer additionally
    // verifies the source bytes even on volumes with coarse timestamps.
    private(set) var digest: SHA256.Digest?

    static func == (a: Self, b: Self) -> Bool {
        a.sameFile(as: b) && a.size == b.size && a.links == b.links &&
            a.seconds == b.seconds && a.nanoseconds == b.nanoseconds &&
            a.changed == b.changed && a.changedNanos == b.changedNanos
    }

    func recording(_ value: SHA256.Digest) -> Self {
        var stamp = self
        stamp.digest = value
        return stamp
    }

    func verifiesContents(of url: URL) -> Bool {
        guard let digest else { return true }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        guard Stamp(descriptor: fd) == self else { return false }
        var hash = SHA256(), remaining = byteCount
        while remaining > 0 {
            guard !Task.isCancelled, let part = try? file.read(upToCount: min(remaining, 1 << 20)),
                  !part.isEmpty else { return false }
            hash.update(data: part)
            remaining -= part.count
        }
        return hash.finalize() == digest && Stamp(descriptor: fd) == self
    }

    init?(_ url: URL) {
        // Follow the same link as the reader. A checkout can preserve size and mtime
        // while replacing the underlying file.
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        self.init(info)
    }

    init?(descriptor: Int32) {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        self.init(info)
    }

    private init?(_ info: stat) {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changedNanos = info.st_ctimespec.tv_nsec
        links = info.st_nlink
    }

    var byteCount: Int { Int(size) }
    var canMerge: Bool { size < DocumentFile.indexedSize }

    func sameFile(as other: Stamp) -> Bool { device == other.device && inode == other.inode }

    /// Atomic replacement can otherwise bypass a file's own write permissions.
    static func writable(_ url: URL) -> Bool { access(url.path, W_OK) == 0 }

    /// Serialize the final check and replacement across Modest instances. Never
    /// wait on the main thread. A writer that already won changed the inode.
    func replace(_ url: URL, write: (URL) throws -> Void) throws {
        let fd = open(url.path, O_RDONLY | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard Stamp(descriptor: fd) == self, let target = destination(for: url) else { throw POSIXError(.ESTALE) }
        try write(target)
    }

    /// Replacing the link itself would detach the tab from the file it read.
    func destination(for url: URL) -> URL? {
        let target = url.resolvingSymlinksInPath()
        return Self.writable(target) && Stamp(target) == self ? target : nil
    }
}

/// One open file — one tab: its own editor (text, undo, caret, folds), and what is known of the file on disk.
@MainActor final class Doc {
    let id = UUID()
    let editor = EditorView()
    var url: URL? {
        didSet {
            if url != oldValue { htmlOverride = nil; htmlOptions = .init() }
        }
    }
    // Permission belongs to this open document only, never to a path in saved state.
    private(set) var htmlPermission: HTMLScriptPermission?
    var htmlOptions = HTMLPreviewOptions() {
        didSet {
            if htmlOptions.javaScript != oldValue.javaScript {
                htmlPermission = htmlOptions.javaScript ? HTMLScriptPermission() : nil
            }
        }
    }
    // Large pages start in source mode. Previewing one is a choice for this tab alone.
    var htmlOverride: Bool?
    var htmlMode: Bool? {
        guard refused == nil, let url, CodeLanguage(fileExtension: url.pathExtension.lowercased()) == .html else { return nil }
        return htmlOverride ?? (editor.highlighter.language != .light(.html) && Settings.renderMarkdown)
    }
    var declined: Stamp?
    var checking = false
    var missing = false
    private var reference: CFURL?
    var onDisk: Stamp? {
        didSet {
            missing = false
            editor.tracksDisk = onDisk?.canMerge == true
            editor.fileReadOnly = onDisk != nil && url.map { !Stamp.writable($0) } == true
            reference = nil
            guard let url, onDisk?.links == 1, (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil else { return }
            reference = CFURLCreateFileReferenceURL(nil, url as CFURL, nil)?.takeRetainedValue()
        }
    }

    /// Resolve only the open file, without enumerating sibling directories.
    func movedPath() -> URL? {
        guard let reference, let onDisk,
              let path = CFURLCreateFilePathURL(nil, reference, nil)?.takeRetainedValue() as URL?,
              path != url, !path.pathComponents.contains(".Trash"), !path.pathComponents.contains(".Trashes"),
              let current = Stamp(path), current.links == 1, onDisk.sameFile(as: current) else { return nil }
        return path
    }
    /// The encoding the file was read in, and is saved in.
    var encoding = FileEncoding.utf8
    var committed: Data?                   // the file in HEAD, as last asked
    /// The file the notice is about; the document in the editor stays as it was underneath.
    var refused: URL?, refusedReason = ""
    /// The file that is not text is a picture: shown as one, where the notice would say why it is not.
    var refusedPicture = false, refusedModel = false, refusedDatabase = false
    var databasePageSize: Int?
    /// The file whose start is on screen while the rest of it is read.
    var loading: URL?, loadRequest = 0
    /// Opened by walking the folder tree: the next file walked to takes this tab over, until it is edited or pinned.
    var preview = false
    /// Came back from the last session; read from disk when first shown.
    var unread = false
    /// A file from outside the open folder goes back to this tab when it is closed.
    weak var cameFrom: Doc?

    /// AppKit can keep a detached view alive until another event. Drop the closed file now,
    /// and keep a staged read finishing later from putting its text back.
    func discard() {
        loadRequest += 1
        committed = nil
        editor.discard()
    }

    /// Made by File > New: a document with no file yet. Nothing else makes one.
    var created = false
    /// No document here at all: nothing was opened and nothing made. The window says so where the text would be.
    var vacant: Bool {
        !created && url == nil && refused == nil && loading == nil && !editor.isDirty
            && editor.buffer.lines.count == 1 && editor.buffer.lines[0].isEmpty
    }

    func containsFile(under path: URL) -> Bool {
        guard let url else { return false }
        return url.path == path.path || url.path.hasPrefix(path.path + "/")
    }

    /// A binary preview can cover an unrelated, edited text document.
    func shouldCloseAfterTrash(_ path: URL) -> Bool {
        if let refused, refused.path == path.path || refused.path.hasPrefix(path.path + "/") {
            self.refused = nil
            refusedPicture = false; refusedModel = false; refusedDatabase = false
            databasePageSize = nil
        }
        guard containsFile(under: path) else { return false }
        if editor.isDirty { missing = true; return false }
        return true
    }

    var shown: URL? { refused ?? url }
    var title: String { shown?.lastPathComponent ?? String(localized: .fileUntitled) }
}
