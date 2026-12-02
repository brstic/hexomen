import Foundation

/// The immutable backing store of a document's original bytes. Sources must be safe to read
/// concurrently from multiple threads.
public protocol BaseSource: AnyObject, Sendable {
    var length: Int64 { get }
    func read(_ offset: Int64, count: Int, into buffer: UnsafeMutableRawPointer) throws
}

/// Bytes held in memory (new documents, imported/addressed images, small generated content).
public final class MemoryByteSource: BaseSource, @unchecked Sendable {
    private let storage: [UInt8]
    public init(_ bytes: [UInt8]) { storage = bytes }
    public var length: Int64 { Int64(storage.count) }
    public func read(_ offset: Int64, count: Int, into buffer: UnsafeMutableRawPointer) throws {
        guard offset >= 0, count >= 0, offset + Int64(count) <= length else {
            throw ByteSourceError.outOfBounds(offset: offset, length: length)
        }
        if count == 0 { return }
        storage.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress! + Int(offset), byteCount: count) }
    }
}

/// A file opened read-only and accessed through bounded positional reads (`pread`) and a small
/// LRU page cache. The file descriptor stays open for the lifetime of the source, so revisions that
/// still reference the original bytes keep working after an atomic save replaces the path.
public final class FileByteSource: BaseSource, @unchecked Sendable {
    public let url: URL
    public let length: Int64
    public let isDevice: Bool
    public let blockSize: Int
    private let fd: Int32
    private let pageSize: Int
    private let maxPages: Int
    private let lock = NSLock()
    private var pages: [Int64: [UInt8]] = [:]
    private var lru: [Int64] = []

    /// Opens `url` read-only. For block/character devices the size is taken from the device ioctls.
    public init(url: URL, pageSize: Int = 64 * 1024, maxPages: Int = 192) throws {
        self.url = url
        self.pageSize = pageSize
        self.maxPages = maxPages
        let path = url.path
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw ByteSourceError.io(errno: errno, path: path) }
        self.fd = fd
        var st = stat()
        guard fstat(fd, &st) == 0 else { let e = errno; close(fd); throw ByteSourceError.io(errno: e, path: path) }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFBLK || mode == S_IFCHR {
            isDevice = true
            var blockCount: UInt64 = 0
            var bsize: UInt32 = 512
            _ = ioctl(fd, DeviceIoctl.getBlockSize, &bsize)
            _ = ioctl(fd, DeviceIoctl.getBlockCount, &blockCount)
            blockSize = Int(bsize)
            length = Int64(blockCount) * Int64(bsize)
        } else {
            isDevice = false
            blockSize = 512
            length = Int64(st.st_size)
        }
    }

    deinit { close(fd) }

    /// Current size of the file at its path (used to detect external truncation/replacement).
    public func currentFileIdentity() -> (size: Int64, inode: UInt64, mtime: TimeInterval)? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return (Int64(st.st_size), UInt64(st.st_ino), TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9)
    }

    public func read(_ offset: Int64, count: Int, into buffer: UnsafeMutableRawPointer) throws {
        guard offset >= 0, count >= 0, offset + Int64(count) <= length else {
            throw ByteSourceError.outOfBounds(offset: offset, length: length)
        }
        var done = 0
        while done < count {
            let pos = offset + Int64(done)
            let pageIndex = pos / Int64(pageSize)
            let inPage = Int(pos - pageIndex * Int64(pageSize))
            let page = try loadPage(pageIndex)
            let n = min(count - done, page.count - inPage)
            guard n > 0 else { throw ByteSourceError.shortRead(offset: pos, expected: count - done, got: 0) }
            page.withUnsafeBytes { (buffer + done).copyMemory(from: $0.baseAddress! + inPage, byteCount: n) }
            done += n
        }
    }

    private func loadPage(_ index: Int64) throws -> [UInt8] {
        lock.lock()
        if let p = pages[index] {
            if let i = lru.lastIndex(of: index), i != lru.count - 1 { lru.remove(at: i); lru.append(index) }
            lock.unlock()
            return p
        }
        lock.unlock()
        let start = index * Int64(pageSize)
        let want = Int(min(Int64(pageSize), length - start))
        var page = [UInt8](repeating: 0, count: want)
        var got = 0
        try page.withUnsafeMutableBytes { raw in
            while got < want {
                let r = pread(fd, raw.baseAddress! + got, want - got, off_t(start + Int64(got)))
                if r < 0 {
                    if errno == EINTR { continue }
                    throw ByteSourceError.io(errno: errno, path: url.path)
                }
                if r == 0 { break }
                got += r
            }
        }
        if got < want {
            // The file shrank behind our back: serve what exists (uncached); callers needing more get `.shortRead`.
            return Array(page[0..<got])
        }
        lock.lock()
        pages[index] = page
        lru.append(index)
        while lru.count > maxPages { pages.removeValue(forKey: lru.removeFirst()) }
        lock.unlock()
        return page
    }
}

enum DeviceIoctl {
    // From <sys/disk.h>: DKIOCGETBLOCKSIZE = _IOR('d', 24, uint32_t), DKIOCGETBLOCKCOUNT = _IOR('d', 25, uint64_t)
    static let getBlockSize: UInt = 0x4004_6418
    static let getBlockCount: UInt = 0x4008_6419
}

/// Append-only storage for bytes typed, pasted or inserted by the user. Bytes, once appended, never
/// change, so any revision referencing them stays valid. Up to `memoryLimit` bytes live in fixed
/// chunks in RAM; beyond that, appended bytes spill to an unlinked temporary file.
public final class AddStore: @unchecked Sendable {
    private let chunkSize = 1 << 20
    private let memoryLimit: Int64
    private let lock = NSLock()
    private var chunks: [UnsafeMutableRawPointer] = []
    private var memoryCount: Int64 = 0
    private var spillFD: Int32 = -1
    private var spillCount: Int64 = 0
    private let spillDirectory: URL

    public init(memoryLimit: Int64 = 64 << 20, spillDirectory: URL = FileManager.default.temporaryDirectory) {
        self.memoryLimit = memoryLimit
        self.spillDirectory = spillDirectory
    }

    deinit {
        for c in chunks { c.deallocate() }
        if spillFD >= 0 { close(spillFD) }
    }

    public var count: Int64 { lock.lock(); defer { lock.unlock() }; return memoryCount + spillCount }

    /// Appends bytes and returns the offset of the first appended byte.
    @discardableResult
    public func append(_ bytes: UnsafeRawBufferPointer) throws -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let start = memoryCount + spillCount
        var src = 0
        while src < bytes.count {
            if spillCount == 0 && memoryCount < memoryLimit {
                let inChunk = Int(memoryCount % Int64(chunkSize))
                if inChunk == 0 && Int(memoryCount / Int64(chunkSize)) == chunks.count {
                    chunks.append(UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 16))
                }
                let room = min(chunkSize - inChunk, Int(memoryLimit - memoryCount))
                let n = min(room, bytes.count - src)
                (chunks[chunks.count - 1] + inChunk).copyMemory(from: bytes.baseAddress! + src, byteCount: n)
                memoryCount += Int64(n)
                src += n
            } else {
                if spillFD < 0 { try openSpill() }
                let n = bytes.count - src
                var w = 0
                while w < n {
                    let r = pwrite(spillFD, bytes.baseAddress! + src + w, n - w, off_t(spillCount + Int64(w)))
                    if r < 0 { if errno == EINTR { continue }; throw ByteSourceError.io(errno: errno, path: "spill file") }
                    w += r
                }
                spillCount += Int64(n)
                src += n
            }
        }
        return start
    }

    @discardableResult
    public func append(_ bytes: [UInt8]) throws -> Int64 { try bytes.withUnsafeBytes { try append($0) } }

    private func openSpill() throws {
        let path = spillDirectory.appendingPathComponent("hexomen-spill-\(UUID().uuidString)").path
        let fd = open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw ByteSourceError.io(errno: errno, path: path) }
        unlink(path) // anonymous: disappears when closed, even after a crash
        spillFD = fd
    }

    public func read(_ offset: Int64, count: Int, into buffer: UnsafeMutableRawPointer) throws {
        lock.lock()
        let mem = memoryCount, total = memoryCount + spillCount, fd = spillFD
        let chunkList = chunks
        lock.unlock()
        guard offset >= 0, offset + Int64(count) <= total else { throw ByteSourceError.outOfBounds(offset: offset, length: total) }
        var done = 0
        while done < count {
            let pos = offset + Int64(done)
            if pos < mem {
                let ci = Int(pos / Int64(chunkSize)), inChunk = Int(pos % Int64(chunkSize))
                let n = min(count - done, chunkSize - inChunk, Int(mem - pos))
                (buffer + done).copyMemory(from: chunkList[ci] + inChunk, byteCount: n)
                done += n
            } else {
                let n = count - done
                let r = pread(fd, buffer + done, n, off_t(pos - mem))
                if r <= 0 { if r < 0 && errno == EINTR { continue }; throw ByteSourceError.io(errno: errno, path: "spill file") }
                done += r
            }
        }
    }
}

/// A repeating byte pattern used for Fill and Insert Bytes; it costs O(1) storage regardless of range size.
public final class PatternBytes: @unchecked Sendable {
    public let pattern: [UInt8]
    public init(_ pattern: [UInt8]) { precondition(!pattern.isEmpty); self.pattern = pattern }
    func read(phase: Int64, count: Int, into buffer: UnsafeMutableRawPointer) {
        let p = pattern.count
        var i = Int(phase % Int64(p))
        pattern.withUnsafeBytes { src in
            let s = src.bindMemory(to: UInt8.self)
            let dst = buffer.bindMemory(to: UInt8.self, capacity: count)
            if p == 1 { dst.update(repeating: s[0], count: count); return }
            for k in 0..<count { dst[k] = s[i]; i += 1; if i == p { i = 0 } }
        }
    }
}
