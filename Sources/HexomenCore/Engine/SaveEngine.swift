import Foundation
import CryptoKit

public enum SaveError: Error, CustomStringConvertible {
    case io(String, errno: Int32)
    case verificationFailed
    case directoryNotWritable(URL)
    case insufficientSpace(needed: Int64, available: Int64)
    case hardLinkDecisionRequired(linkCount: Int)
    case externallyModified
    case cancelled

    public var description: String {
        switch self {
        case let .io(what, e): return "\(what) failed: \(String(cString: strerror(e)))."
        case .verificationFailed: return "The written data did not match the document. The original file was left unchanged."
        case let .directoryNotWritable(u): return "The folder “\(u.lastPathComponent)” is not writable."
        case let .insufficientSpace(n, a): return "Not enough free space: \(n) bytes needed, \(a) available."
        case let .hardLinkDecisionRequired(c): return "The file has \(c) hard links. Choose whether to break the link or write in place."
        case .externallyModified: return "The file was changed by another application since it was opened."
        case .cancelled: return "Saving was cancelled. The original file was left unchanged."
        }
    }
}

/// How to treat a destination that has more than one hard link.
public enum HardLinkPolicy: Sendable {
    case ask                 // throw `.hardLinkDecisionRequired`
    case replaceBreakingLink // atomic replace; other links keep the old content
    case writeInPlace        // preserve inode identity; not atomic, used only on explicit request
}

public struct SaveOptions: Sendable {
    public var hardLinks: HardLinkPolicy = .ask
    public var verify = true
    public var makeBackup = false
    public var chunkSize = 4 << 20
    public init() {}
}

public struct SaveOutcome: Sendable {
    public var finalURL: URL
    /// True when the save rewrote the original inode in place, so revisions still referring to the old
    /// baseline bytes are no longer readable and undo history must be cleared.
    public var baselineInvalidated: Bool
    public var backupURL: URL?
}

/// Streams a revision to disk safely.
public enum SaveEngine {

    /// Writes `reader` to `url`. For an existing file, writes a temporary sibling, verifies it, copies
    /// permissions and extended attributes, and atomically swaps it into place. Symlinks are followed
    /// (the link stays, its target is replaced). The original remains intact until the final rename.
    public static func save(_ reader: any ByteReader, to url: URL, options: SaveOptions = SaveOptions(),
                            cancel: CancellationToken? = nil, progress: ((Int64, Int64) -> Void)? = nil) throws -> SaveOutcome {
        let target = url.resolvingSymlinksInPath()
        let dir = target.deletingLastPathComponent()
        var st = stat()
        let exists = lstat(target.path, &st) == 0
        if exists && st.st_nlink > 1 && (st.st_mode & S_IFMT) == S_IFREG {
            switch options.hardLinks {
            case .ask: throw SaveError.hardLinkDecisionRequired(linkCount: Int(st.st_nlink))
            case .writeInPlace: return try writeInPlace(reader, target: target, options: options, cancel: cancel, progress: progress)
            case .replaceBreakingLink: break
            }
        }
        guard access(dir.path, W_OK) == 0 else { throw SaveError.directoryNotWritable(dir) }
        if let cap = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           cap > 0, cap < reader.count {
            throw SaveError.insufficientSpace(needed: reader.count, available: cap)
        }

        let temp = dir.appendingPathComponent(".\(target.lastPathComponent).hexomen-\(UUID().uuidString.prefix(8)).tmp")
        var committed = false
        defer { if !committed { unlink(temp.path) } }

        let written = try writeFile(reader, to: temp, mode: exists ? st.st_mode & 0o7777 : 0o644, options: options, cancel: cancel, progress: progress)
        if options.verify {
            guard try verify(temp, chunks: written, expectedSize: reader.count, cancel: cancel) else { throw SaveError.verificationFailed }
        }
        if exists {
            copyExtendedAttributes(from: target, to: temp)
            _ = chown(temp.path, st.st_uid, st.st_gid) // best effort; may fail for other owners
        }
        try cancel?.check()

        var backupURL: URL?
        if exists && options.makeBackup {
            backupURL = try makeBackup(of: target)
        }
        if exists {
            // renamex_np with RENAME_SWAP keeps the original until the swap; then remove the old one.
            if renamex_np(temp.path, target.path, UInt32(RENAME_SWAP)) == 0 {
                committed = true
                unlink(temp.path) // temp now holds the old content
            } else if rename(temp.path, target.path) == 0 {
                committed = true
            } else {
                throw SaveError.io("Replacing the file", errno: errno)
            }
        } else {
            guard rename(temp.path, target.path) == 0 else { throw SaveError.io("Moving the file into place", errno: errno) }
            committed = true
        }
        return SaveOutcome(finalURL: url, baselineInvalidated: false, backupURL: backupURL)
    }

    /// Exports a byte range to a new file (Save Selection / Extract). Never touches the open document.
    public static func export(_ reader: any ByteReader, range: Range<Int64>, to url: URL,
                              cancel: CancellationToken? = nil, progress: ((Int64, Int64) -> Void)? = nil) throws -> SaveOutcome {
        try save(SliceReader(reader, range), to: url, options: { var o = SaveOptions(); o.hardLinks = .replaceBreakingLink; return o }(), cancel: cancel, progress: progress)
    }

    static func writeFile(_ reader: any ByteReader, to url: URL, mode: mode_t, options: SaveOptions,
                          cancel: CancellationToken?, progress: ((Int64, Int64) -> Void)?) throws -> [WrittenChunk] {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, mode)
        guard fd >= 0 else { throw SaveError.io("Creating a temporary file", errno: errno) }
        var ok = false
        defer { close(fd); if !ok { unlink(url.path) } }
        var chunks: [WrittenChunk] = []
        do {
            try reader.forEachChunk(chunkSize: options.chunkSize, cancel: cancel, progress: progress) { off, buf in
                // All-zero chunks become holes (sparse output) instead of written zeros.
                if isAllZero(buf) {
                    guard lseek(fd, off_t(off + Int64(buf.count)), SEEK_SET) >= 0 else { throw SaveError.io("Seeking", errno: errno) }
                    return
                }
                chunks.append(WrittenChunk(offset: off, length: buf.count, digest: SHA256.hash(data: buf)))
                var w = 0
                while w < buf.count {
                    let r = pwrite(fd, buf.baseAddress! + w, buf.count - w, off_t(off + Int64(w)))
                    if r < 0 { if errno == EINTR { continue }; throw SaveError.io("Writing", errno: errno) }
                    w += r
                }
            }
        } catch ByteSourceError.cancelled { throw SaveError.cancelled }
        guard ftruncate(fd, off_t(reader.count)) == 0 else { throw SaveError.io("Setting the file size", errno: errno) }
        guard fsync(fd) == 0 else { throw SaveError.io("Flushing to disk", errno: errno) }
        _ = fchmod(fd, mode)
        ok = true
        return chunks
    }

    struct WrittenChunk { var offset: Int64; var length: Int; var digest: SHA256Digest }

    /// Re-reads every written chunk and compares digests; skipped (hole) chunks read as zeros by definition.
    static func verify(_ url: URL, chunks: [WrittenChunk], expectedSize: Int64, cancel: CancellationToken?) throws -> Bool {
        var st = stat()
        guard stat(url.path, &st) == 0, Int64(st.st_size) == expectedSize else { return false }
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw SaveError.io("Verifying", errno: errno) }
        defer { close(fd) }
        var buf = [UInt8](repeating: 0, count: chunks.map(\.length).max() ?? 0)
        for c in chunks {
            if cancel?.isCancelled == true { throw SaveError.cancelled }
            let got = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress!, c.length, off_t(c.offset)) }
            guard got == c.length else { return false }
            guard buf.withUnsafeBytes({ SHA256.hash(data: UnsafeRawBufferPointer(rebasing: $0[0..<c.length])) }) == c.digest else { return false }
        }
        return true
    }

    static func isAllZero(_ b: UnsafeRawBufferPointer) -> Bool {
        let n = b.count
        guard n > 0 else { return true }
        let p = b.baseAddress!
        // First byte zero and every byte equal to its successor => all zero (uses optimized memcmp).
        return p.load(as: UInt8.self) == 0 && (n == 1 || memcmp(p, p + 1, n - 1) == 0)
    }


    static func copyExtendedAttributes(from src: URL, to dst: URL) {
        let size = listxattr(src.path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return }
        var names = [CChar](repeating: 0, count: size)
        guard listxattr(src.path, &names, size, XATTR_NOFOLLOW) == size else { return }
        var start = 0
        for i in 0..<size where names[i] == 0 {
            let name = String(cString: Array(names[start...i]))
            start = i + 1
            // Keep all attributes (Finder info, tags, quarantine) so the replaced file looks the same.
            let len = getxattr(src.path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard len >= 0 else { continue }
            var value = [UInt8](repeating: 0, count: len)
            if getxattr(src.path, name, &value, len, 0, XATTR_NOFOLLOW) == len {
                _ = setxattr(dst.path, name, value, len, 0, XATTR_NOFOLLOW)
            }
        }
    }

    /// Copies the original to `name.bak` via a temporary, never replacing an existing backup with a partial copy.
    static func makeBackup(of url: URL) throws -> URL {
        let bak = url.appendingPathExtension("bak")
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(bak.lastPathComponent).\(UUID().uuidString.prefix(6))")
        guard copyfile(url.path, tmp.path, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else {
            unlink(tmp.path); throw SaveError.io("Creating the backup", errno: errno)
        }
        guard rename(tmp.path, bak.path) == 0 else { unlink(tmp.path); throw SaveError.io("Creating the backup", errno: errno) }
        return bak
    }

    /// In-place rewrite that preserves the inode (hard links stay connected). The new content is first
    /// written and verified in a temporary file, so a failure before copying leaves the original intact.
    static func writeInPlace(_ reader: any ByteReader, target: URL, options: SaveOptions,
                             cancel: CancellationToken?, progress: ((Int64, Int64) -> Void)?) throws -> SaveOutcome {
        let dir = target.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(".\(target.lastPathComponent).hexomen-\(UUID().uuidString.prefix(8)).tmp")
        defer { unlink(temp.path) }
        let written = try writeFile(reader, to: temp, mode: 0o600, options: options, cancel: cancel, progress: progress)
        let backupURL = options.makeBackup ? try makeBackup(of: target) : nil
        let src = try FileByteSource(url: temp, pageSize: 1 << 20, maxPages: 2)
        let fd = open(target.path, O_WRONLY)
        guard fd >= 0 else { throw SaveError.io("Opening the file for writing", errno: errno) }
        defer { close(fd) }
        try PieceTable(source: src).forEachChunk(chunkSize: options.chunkSize) { off, buf in
            var w = 0
            while w < buf.count {
                let r = pwrite(fd, buf.baseAddress! + w, buf.count - w, off_t(off + Int64(w)))
                if r < 0 { if errno == EINTR { continue }; throw SaveError.io("Writing in place", errno: errno) }
                w += r
            }
        }
        guard ftruncate(fd, off_t(src.length)) == 0, fsync(fd) == 0 else { throw SaveError.io("Finishing the in-place write", errno: errno) }
        if options.verify {
            guard try verify(target, chunks: written, expectedSize: src.length, cancel: nil) else { throw SaveError.verificationFailed }
        }
        return SaveOutcome(finalURL: target, baselineInvalidated: true, backupURL: backupURL)
    }
}
