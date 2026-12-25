import Foundation
import CryptoKit

extension TextLines {
    enum EncodingError: Error { case unrepresentable }

    /// The same conversion is used for preflight and for writing the private file.
    func encodedParts(as encoding: FileEncoding, crlf: Bool, _ emit: (UnsafeRawBufferPointer) throws -> Void) throws {
        if encoding.bom { try encoding.bomBytes.withUnsafeBytes(emit) }
        if indexed && encoding.encoding == .utf8 {
            try utf8Parts(crlf: crlf, emit)
            return
        }
        var units = [UInt16]()
        func flush() throws {
            guard !units.isEmpty else { return }
            let text = String(decoding: units, as: UTF16.self)
            guard let data = text.data(using: encoding.encoding, allowLossyConversion: false) else {
                throw EncodingError.unrepresentable
            }
            try data.withUnsafeBytes(emit)
            units.removeAll(keepingCapacity: true)
        }
        for i in indices {
            if i > 0 {
                if crlf { units.append(13) }
                units.append(10)
            }
            try Self.chunks(self[i]) { part in
                units.append(contentsOf: part)
                if units.count >= 32768 { try flush() }
            }
            if units.count >= 32768 { try flush() }
        }
        try flush()
    }

    func fits(_ encoding: FileEncoding) -> Bool {
        if encoding.encoding == .utf8 || encoding.isWide { return true }
        return (try? encodedParts(as: encoding, crlf: false) { _ in }) != nil
    }

    /// Only write to a new file in an item replacement directory. Buffer small
    /// spans (e.g. mixed newlines), and send larger spans straight to the kernel.
    func stage(for target: URL, as encoding: FileEncoding, crlf: Bool) throws -> DocumentFile.Staged {
        let fm = FileManager.default
        let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        let file = folder.appendingPathComponent("content", isDirectory: false)
        do {
            let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            var hash = SHA256()
            var closed = false
            defer { if !closed { close(fd) } }
            func writeAll(_ bytes: UnsafeRawBufferPointer) throws {
                hash.update(bufferPointer: bytes)
                var i = 0
                while i < bytes.count {
                    let n = Darwin.write(fd, bytes.baseAddress! + i, Swift.min(1 << 20, bytes.count - i))
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    i += n
                }
            }
            var pending = [UInt8]()
            func flush() throws {
                if pending.isEmpty { return }
                try pending.withUnsafeBytes(writeAll)
                pending.removeAll(keepingCapacity: true)
            }
            try encodedParts(as: encoding, crlf: crlf) { bytes in
                if pending.count + bytes.count >= 65536 { try flush() }
                if bytes.count >= 65536 { try writeAll(bytes) }
                else { pending.append(contentsOf: bytes) }
            }
            try flush()
            closed = true
            guard close(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard let stamp = Stamp(file) else { throw POSIXError(.ESTALE) }
            return DocumentFile.Staged(url: file, stamp: stamp, digest: hash.finalize())
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }
}

extension DocumentFile {
    struct Staged: Sendable {
        let url: URL
        let stamp: Stamp
        let digest: SHA256.Digest
    }

    static func publish(_ prepared: Staged, to url: URL, replacing stamp: Stamp?) throws -> Stamp {
        let file = prepared.url, staged = prepared.stamp
        guard Stamp(file) == staged else { throw POSIXError(.ESTALE) }
        if let stamp {
            try stamp.replace(url) { target in
                _ = try FileManager.default.replaceItemAt(target, withItemAt: file)
            }
        } else if renamex_np(file.path, url.path, UInt32(RENAME_EXCL)) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard let published = Stamp(url), staged.sameFile(as: published),
              staged.byteCount == published.byteCount else { throw POSIXError(.ESTALE) }
        return published.recording(prepared.digest)
    }

    @discardableResult
    static func save(_ buffer: TextBuffer, as encoding: FileEncoding, to url: URL, replacing stamp: Stamp?) throws -> Stamp {
        let target = stamp == nil ? url : url.resolvingSymlinksInPath()
        let temporary = try buffer.lines.stage(for: target, as: encoding, crlf: buffer.crlf)
        defer { try? FileManager.default.removeItem(at: temporary.url.deletingLastPathComponent()) }
        return try publish(temporary, to: url, replacing: stamp)
    }
}
