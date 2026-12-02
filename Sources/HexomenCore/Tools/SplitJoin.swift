import Foundation

public enum SplitJoinError: Error, Equatable, CustomStringConvertible {
    case invalidPartSize
    case collision([String])
    case insufficientSpace(needed: Int64, available: Int64)
    case outputIsInput(String)
    case missingInput(String)
    case noInputs
    case io(String)
    case cancelled

    public var description: String {
        switch self {
        case .invalidPartSize: return "The part size must be greater than zero."
        case let .collision(n): return "These files already exist and would be overwritten: \(n.prefix(5).joined(separator: ", "))\(n.count > 5 ? "…" : ""). Choose another name or folder."
        case let .insufficientSpace(n, a): return "Not enough free space: \(ByteCountFormatter.string(fromByteCount: n, countStyle: .file)) needed, \(ByteCountFormatter.string(fromByteCount: a, countStyle: .file)) available."
        case let .outputIsInput(n): return "The output file “\(n)” is also one of the inputs."
        case let .missingInput(n): return "The input file “\(n)” does not exist."
        case .noInputs: return "Add at least one file to join."
        case let .io(m): return m
        case .cancelled: return "The operation was cancelled. Partial output was removed."
        }
    }
}

private func availableSpace(at dir: URL) -> Int64? {
    (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
}

private func writeAll(_ fd: Int32, _ buf: UnsafeRawBufferPointer) throws {
    var w = 0
    while w < buf.count {
        let r = write(fd, buf.baseAddress! + w, buf.count - w)
        if r < 0 { if errno == EINTR { continue }; throw SplitJoinError.io("Write failed: \(String(cString: strerror(errno)))") }
        w += r
    }
}

/// Splits a byte stream into ordered parts `name.001`, `name.002`, …
public struct SplitPlan: Equatable, Sendable {
    public var partSize: Int64
    public var totalSize: Int64
    public var outputs: [URL]

    public static func make(totalSize: Int64, partSize: Int64, outputDirectory: URL, baseName: String) throws -> SplitPlan {
        guard partSize > 0 else { throw SplitJoinError.invalidPartSize }
        let parts = max(1, (totalSize + partSize - 1) / partSize)
        let digits = max(3, String(parts).count)
        let outputs = (1...parts).map { i -> URL in
            let suffix = String(i)
            return outputDirectory.appendingPathComponent(baseName + "." + String(repeating: "0", count: digits - suffix.count) + suffix)
        }
        let existing = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.lastPathComponent)
        if !existing.isEmpty { throw SplitJoinError.collision(existing) }
        if let a = availableSpace(at: outputDirectory), a > 0, a < totalSize { throw SplitJoinError.insufficientSpace(needed: totalSize, available: a) }
        return SplitPlan(partSize: partSize, totalSize: totalSize, outputs: outputs)
    }

    /// Writes all parts to temporary names first and renames them into place only after every part is
    /// complete. On cancellation or failure every temporary is removed; pre-existing files are never touched.
    public func execute(reader: any ByteReader, cancel: CancellationToken? = nil, progress: ((Int64, Int64) -> Void)? = nil) throws {
        precondition(reader.count == totalSize)
        var temps: [URL] = []
        var success = false
        defer { if !success { for t in temps { unlink(t.path) } } }
        for (i, out) in outputs.enumerated() {
            let tmp = out.deletingLastPathComponent().appendingPathComponent(".\(out.lastPathComponent).\(UUID().uuidString.prefix(6)).part")
            let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            guard fd >= 0 else { throw SplitJoinError.io("Cannot create \(out.lastPathComponent): \(String(cString: strerror(errno)))") }
            temps.append(tmp)
            defer { close(fd) }
            let start = Int64(i) * partSize
            let end = min(totalSize, start + partSize)
            do {
                try reader.forEachChunk(in: start..<end, chunkSize: 1 << 20, cancel: cancel, progress: { d, _ in progress?(start + d, totalSize) }) { _, buf in
                    try writeAll(fd, buf)
                }
            } catch ByteSourceError.cancelled { throw SplitJoinError.cancelled }
            guard fsync(fd) == 0 else { throw SplitJoinError.io("Flushing failed.") }
        }
        try cancel.map { if $0.isCancelled { throw SplitJoinError.cancelled } }
        for (t, o) in zip(temps, outputs) {
            // link() fails instead of replacing if a file appeared meanwhile.
            guard link(t.path, o.path) == 0 else { throw SplitJoinError.collision([o.lastPathComponent]) }
        }
        success = true
        for t in temps { unlink(t.path) }
    }
}

/// Joins files in the user-given order into one output.
public struct JoinPlan: Equatable, Sendable {
    public var inputs: [URL]
    public var output: URL
    public var totalSize: Int64

    public static func make(inputs: [URL], output: URL) throws -> JoinPlan {
        guard !inputs.isEmpty else { throw SplitJoinError.noInputs }
        var total: Int64 = 0
        var outIdentity: (UInt64, Int32)?
        var st = stat()
        if stat(output.path, &st) == 0 { outIdentity = (UInt64(st.st_ino), st.st_dev) }
        for u in inputs {
            guard stat(u.path, &st) == 0 else { throw SplitJoinError.missingInput(u.lastPathComponent) }
            if let o = outIdentity, o.0 == UInt64(st.st_ino), o.1 == st.st_dev { throw SplitJoinError.outputIsInput(output.lastPathComponent) }
            if u.standardizedFileURL.resolvingSymlinksInPath() == output.standardizedFileURL.resolvingSymlinksInPath() { throw SplitJoinError.outputIsInput(output.lastPathComponent) }
            total += Int64(st.st_size)
        }
        if let a = availableSpace(at: output.deletingLastPathComponent()), a > 0, a < total { throw SplitJoinError.insufficientSpace(needed: total, available: a) }
        return JoinPlan(inputs: inputs, output: output, totalSize: total)
    }

    /// Streams the inputs to a temporary sibling, then moves it into place (replacing an existing output
    /// only after the join succeeded).
    public func execute(cancel: CancellationToken? = nil, progress: ((Int64, Int64) -> Void)? = nil) throws {
        let tmp = output.deletingLastPathComponent().appendingPathComponent(".\(output.lastPathComponent).\(UUID().uuidString.prefix(6)).join")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { throw SplitJoinError.io("Cannot create the output: \(String(cString: strerror(errno)))") }
        var success = false
        defer { close(fd); if !success { unlink(tmp.path) } }
        var done: Int64 = 0
        for u in inputs {
            let src = try FileByteSource(url: u, pageSize: 1 << 20, maxPages: 2)
            let t = PieceTable(source: src)
            do {
                try t.forEachChunk(chunkSize: 1 << 20, cancel: cancel, progress: { d, _ in progress?(done + d, totalSize) }) { _, buf in try writeAll(fd, buf) }
            } catch ByteSourceError.cancelled { throw SplitJoinError.cancelled }
            done += src.length
        }
        guard fsync(fd) == 0 else { throw SplitJoinError.io("Flushing failed.") }
        guard rename(tmp.path, output.path) == 0 else { throw SplitJoinError.io("Cannot move the output into place: \(String(cString: strerror(errno)))") }
        success = true
    }
}
