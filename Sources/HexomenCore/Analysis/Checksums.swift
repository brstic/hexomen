import Foundation
import CryptoKit

/// Any checksum, CRC or hash that the checksum job can compute.
public enum ChecksumAlgorithm: Hashable, Sendable {
    case crc(CRCParameters)
    case additive(AdditiveChecksumParameters, name: String)
    case md2, md4, md5, sha1, sha256, sha384, sha512

    public var displayName: String {
        switch self {
        case let .crc(p): return p.name
        case let .additive(_, name): return name
        case .md2: return "MD2"
        case .md4: return "MD4"
        case .md5: return "MD5"
        case .sha1: return "SHA-1"
        case .sha256: return "SHA-256"
        case .sha384: return "SHA-384"
        case .sha512: return "SHA-512"
        }
    }

    /// Result size in bytes.
    public var digestByteCount: Int {
        switch self {
        case let .crc(p): return p.byteWidth
        case let .additive(p, _): return p.accumulatorBits / 8
        case .md2, .md4, .md5: return 16
        case .sha1: return 20
        case .sha256: return 32
        case .sha384: return 48
        case .sha512: return 64
        }
    }

    /// Checksum-8/16/32/64: sum of all bytes modulo 2^n (like HxD's "Checksum-n").
    public static let checksum8 = ChecksumAlgorithm.additive(AdditiveChecksumParameters(wordBytes: 1, accumulatorBits: 8), name: "Checksum-8")
    public static let checksum16 = ChecksumAlgorithm.additive(AdditiveChecksumParameters(wordBytes: 1, accumulatorBits: 16), name: "Checksum-16")
    public static let checksum32 = ChecksumAlgorithm.additive(AdditiveChecksumParameters(wordBytes: 1, accumulatorBits: 32), name: "Checksum-32")
    public static let checksum64 = ChecksumAlgorithm.additive(AdditiveChecksumParameters(wordBytes: 1, accumulatorBits: 64), name: "Checksum-64")

    /// The algorithms offered by default: additive checksums, every catalog CRC, then hashes.
    public static var standardList: [ChecksumAlgorithm] {
        [checksum8, checksum16, checksum32, checksum64]
            + CRCParameters.catalog.map { .crc($0) }
            + [.md2, .md4, .md5, .sha1, .sha256, .sha384, .sha512]
    }

    /// Computes several algorithms over `range` of `reader` in a single streaming pass.
    ///
    /// Throws `ByteSourceError.cancelled` when `cancel` fires, `ByteSourceError.outOfBounds` for an
    /// invalid range, and `ChecksumError.partialWord` for an additive checksum with rule `.reject`.
    public static func compute(_ algorithms: [ChecksumAlgorithm], reader: any ByteReader, range: Range<Int64>,
                               cancel: CancellationToken? = nil,
                               progress: ((_ done: Int64, _ total: Int64) -> Void)? = nil) throws -> [ChecksumResult] {
        try compute(algorithms, reader: reader, range: range, cancel: cancel, progress: progress, chunkSize: 1 << 20)
    }

    /// Same as the public overload with an injectable chunk size (tests).
    static func compute(_ algorithms: [ChecksumAlgorithm], reader: any ByteReader, range: Range<Int64>,
                        cancel: CancellationToken?, progress: ((Int64, Int64) -> Void)?,
                        chunkSize: Int) throws -> [ChecksumResult] {
        var states = algorithms.map(ChecksumState.init)
        try reader.forEachChunk(in: range, chunkSize: chunkSize, cancel: cancel, progress: progress) { _, buf in
            for i in states.indices { states[i].update(buf) }
        }
        try cancel?.check()
        return try zip(algorithms, states).map { alg, state in
            let bytes = try state.finalize()
            return ChecksumResult(algorithm: alg, bytes: bytes, range: range)
        }
    }
}

/// The result of one algorithm. `bytes` is the digest; CRC and additive values are big-endian,
/// with width rounded up to whole bytes.
public struct ChecksumResult: Hashable, Sendable {
    public let algorithm: ChecksumAlgorithm
    public let bytes: [UInt8]
    public let range: Range<Int64>

    public init(algorithm: ChecksumAlgorithm, bytes: [UInt8], range: Range<Int64>) {
        self.algorithm = algorithm
        self.bytes = bytes
        self.range = range
    }

    /// Uppercase hex without separators, e.g. "CBF43926".
    public var hex: String { bytes.map { hexByte($0) }.joined() }

    /// The value as an integer for CRC/additive results (nil for hashes).
    public var integerValue: UInt64? {
        switch algorithm {
        case .crc, .additive: return bytes.reduce(0) { $0 << 8 | UInt64($1) }
        default: return nil
        }
    }
}

private let hexDigits = Array("0123456789ABCDEF")
private func hexByte(_ b: UInt8) -> String { String([hexDigits[Int(b >> 4)], hexDigits[Int(b & 0xF)]]) }

/// Big-endian bytes of the low `count` bytes of `value`.
func bigEndianBytes(_ value: UInt64, count: Int) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * (count - 1 - $0))) }
}

/// Type-erased running state for one algorithm.
private enum ChecksumState {
    case crc(CRCEngine)
    case additive(AdditiveChecksum)
    case md2(MD2Hasher)
    case md4(MD4Hasher)
    case md5(Insecure.MD5)
    case sha1(Insecure.SHA1)
    case sha256(SHA256)
    case sha384(SHA384)
    case sha512(SHA512)

    init(_ a: ChecksumAlgorithm) {
        switch a {
        case let .crc(p): self = .crc(CRCEngine(p))
        case let .additive(p, _): self = .additive(AdditiveChecksum(p))
        case .md2: self = .md2(MD2Hasher())
        case .md4: self = .md4(MD4Hasher())
        case .md5: self = .md5(Insecure.MD5())
        case .sha1: self = .sha1(Insecure.SHA1())
        case .sha256: self = .sha256(SHA256())
        case .sha384: self = .sha384(SHA384())
        case .sha512: self = .sha512(SHA512())
        }
    }

    mutating func update(_ buf: UnsafeRawBufferPointer) {
        switch self {
        case var .crc(e): e.update(buf); self = .crc(e)
        case var .additive(e): e.update(buf); self = .additive(e)
        case var .md2(e): e.update(buf); self = .md2(e)
        case var .md4(e): e.update(buf); self = .md4(e)
        case var .md5(e): e.update(bufferPointer: buf); self = .md5(e)
        case var .sha1(e): e.update(bufferPointer: buf); self = .sha1(e)
        case var .sha256(e): e.update(bufferPointer: buf); self = .sha256(e)
        case var .sha384(e): e.update(bufferPointer: buf); self = .sha384(e)
        case var .sha512(e): e.update(bufferPointer: buf); self = .sha512(e)
        }
    }

    func finalize() throws -> [UInt8] {
        switch self {
        case let .crc(e): return bigEndianBytes(e.finalize(), count: e.parameters.byteWidth)
        case let .additive(e): return bigEndianBytes(try e.finalize(), count: e.parameters.accumulatorBits / 8)
        case let .md2(e): return e.finalize()
        case let .md4(e): return e.finalize()
        case let .md5(e): return Array(e.finalize())
        case let .sha1(e): return Array(e.finalize())
        case let .sha256(e): return Array(e.finalize())
        case let .sha384(e): return Array(e.finalize())
        case let .sha512(e): return Array(e.finalize())
        }
    }
}
