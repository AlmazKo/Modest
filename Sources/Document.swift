import Foundation

/// What tells one version of a file on disk from another without reading it.
struct Stamp: Equatable {
    private let device: dev_t, inode: ino_t, size: off_t
    private let seconds: Int, nanoseconds: Int
    let links: nlink_t

    init?(_ url: URL) {
        // Follow the same link as the reader. A checkout can preserve size and mtime
        // while replacing the underlying file.
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
        links = info.st_nlink
    }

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
        guard let target = destination(for: url) else { throw POSIXError(.ESTALE) }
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
    var htmlOptions = HTMLPreviewOptions()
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
    var refusedPicture = false, refusedModel = false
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

    var shown: URL? { refused ?? url }
    var title: String { shown?.lastPathComponent ?? String(localized: .fileUntitled) }
}
