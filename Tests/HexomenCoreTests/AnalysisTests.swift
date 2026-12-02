import XCTest
@testable import HexomenCore

final class AnalysisTests: XCTestCase {
    private let check = Array("123456789".utf8)

    private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    private func pseudoRandom(_ n: Int, seed: UInt64 = 0x9E3779B97F4A7C15) -> [UInt8] {
        var x = seed
        return (0..<n).map { _ in
            x ^= x << 13; x ^= x >> 7; x ^= x << 17
            return UInt8(truncatingIfNeeded: x >> 24)
        }
    }

    private func result(_ alg: ChecksumAlgorithm, _ bytes: [UInt8], chunkSize: Int = 1 << 20) throws -> ChecksumResult {
        let r = MemoryReader(bytes)
        return try ChecksumAlgorithm.compute([alg], reader: r, range: 0..<r.count, cancel: nil, progress: nil, chunkSize: chunkSize)[0]
    }

    // MARK: CRC

    func testCatalogCheckValues() {
        XCTAssertGreaterThanOrEqual(CRCParameters.catalog.count, 13)
        for p in CRCParameters.catalog {
            guard let expected = p.check else { XCTFail("\(p.name) has no check value"); continue }
            XCTAssertEqual(CRCEngine.checksum(p, of: check), expected, p.name)
        }
        XCTAssertEqual(Set(CRCParameters.catalog.map(\.name)).count, CRCParameters.catalog.count, "names must be unique")
    }

    func testRequiredCatalogEntriesPresent() {
        let names = CRCParameters.catalog.map(\.name)
        for required in ["CRC-8/SMBUS", "CRC-16/ARC", "CRC-16/CCITT-FALSE", "CRC-16/XMODEM", "CRC-16/KERMIT",
                         "CRC-16/MODBUS", "CRC-16/IBM-SDLC", "CRC-32/ISO-HDLC", "CRC-32C/ISCSI", "CRC-32/BZIP2",
                         "CRC-32/MPEG-2", "CRC-64/ECMA-182", "CRC-64/XZ"] {
            XCTAssertTrue(names.contains { $0.hasPrefix(required) }, required)
        }
    }

    func testAcceptanceFixture() throws {
        let r = MemoryReader(check)
        let results = try ChecksumAlgorithm.compute([.crc(.crc32ISOHDLC), .crc(.crc32ISCSI), .crc(.crc16IBM3740)],
                                                    reader: r, range: 0..<r.count)
        XCTAssertEqual(results.map(\.hex), ["CBF43926", "E3069283", "29B1"])
        XCTAssertEqual(results[0].bytes, [0xCB, 0xF4, 0x39, 0x26])
        XCTAssertEqual(results[0].integerValue, 0xCBF43926)
        XCTAssertEqual(results[0].range, 0..<9)
    }

    /// Custom CRCs, including non-byte widths and refin != refout (reveng catalogue values).
    func testCustomCRCs() throws {
        let custom: [CRCParameters] = [
            .init(name: "CRC-3/GSM", width: 3, poly: 0x3, initial: 0x0, reflectIn: false, reflectOut: false, xorOut: 0x7, check: 0x4),
            .init(name: "CRC-3/ROHC", width: 3, poly: 0x3, initial: 0x7, reflectIn: true, reflectOut: true, xorOut: 0x0, check: 0x6),
            .init(name: "CRC-5/USB", width: 5, poly: 0x05, initial: 0x1F, reflectIn: true, reflectOut: true, xorOut: 0x1F, check: 0x19),
            .init(name: "CRC-6/G-704", width: 6, poly: 0x03, initial: 0, reflectIn: true, reflectOut: true, xorOut: 0, check: 0x06),
            .init(name: "CRC-7/MMC", width: 7, poly: 0x09, initial: 0, reflectIn: false, reflectOut: false, xorOut: 0, check: 0x75),
            .init(name: "CRC-12/UMTS", width: 12, poly: 0x80F, initial: 0, reflectIn: false, reflectOut: true, xorOut: 0, check: 0xDAF),
            .init(name: "CRC-15/CAN", width: 15, poly: 0x4599, initial: 0, reflectIn: false, reflectOut: false, xorOut: 0, check: 0x059E),
            .init(name: "CRC-31/PHILIPS", width: 31, poly: 0x04C11DB7, initial: 0x7FFFFFFF, reflectIn: false, reflectOut: false, xorOut: 0x7FFFFFFF, check: 0x0CE9E46C),
            .init(name: "CRC-40/GSM", width: 40, poly: 0x0004820009, initial: 0, reflectIn: false, reflectOut: false, xorOut: 0xFFFFFFFFFF, check: 0xD4164FC646),
        ]
        for p in custom {
            XCTAssertEqual(CRCEngine.checksum(p, of: check), p.check, p.name)
        }
        // Result bytes: width rounded up to whole bytes, big-endian.
        XCTAssertEqual(try result(.crc(custom[2]), check).bytes, [0x19])
        XCTAssertEqual(try result(.crc(custom[5]), check).hex, "0DAF")
        XCTAssertEqual(try result(.crc(custom[8]), check).hex, "D4164FC646")
    }

    func testCRCIncrementalUpdateAndEmptyInput() {
        var e = CRCEngine(.crc32ISOHDLC)
        e.update(Array(check[0..<4]))
        XCTAssertNotEqual(e.finalize(), 0xCBF43926)
        e.update(Array(check[4...]))
        XCTAssertEqual(e.finalize(), 0xCBF43926)
        XCTAssertEqual(e.finalize(), 0xCBF43926, "finalize must not change state")
        XCTAssertEqual(CRCEngine.checksum(.crc32ISOHDLC, of: []), 0)
        XCTAssertEqual(CRCEngine.checksum(.crc16IBM3740, of: []), 0xFFFF)
    }

    // MARK: Additive

    func testAdditiveChecksums() throws {
        XCTAssertEqual(try result(ChecksumAlgorithm.checksum8, check).hex, "DD")
        XCTAssertEqual(try result(ChecksumAlgorithm.checksum16, check).hex, "01DD")
        XCTAssertEqual(try result(ChecksumAlgorithm.checksum32, check).hex, "000001DD")
        XCTAssertEqual(try result(ChecksumAlgorithm.checksum64, check).hex, "00000000000001DD")
        let neg8 = AdditiveChecksumParameters(wordBytes: 1, accumulatorBits: 8, negate: true)
        XCTAssertEqual(try result(.additive(neg8, name: "neg"), check).hex, "23")
        // Overflow wraps modulo 2^8.
        XCTAssertEqual(try result(ChecksumAlgorithm.checksum8, [0xFF, 0x02]).hex, "01")
    }

    func testAdditivePartialWordRules() throws {
        func sum16(_ be: Bool, _ rule: PartialWordRule?) throws -> String {
            let p = AdditiveChecksumParameters(wordBytes: 2, accumulatorBits: 16, bigEndian: be, partialWord: rule)
            return try result(.additive(p, name: "w16"), check).hex
        }
        // BE words 3132 3334 3536 3738 + partial 39.
        XCTAssertEqual(try sum16(true, nil), "09D4")            // default: 0x3900 (trailing zero)
        XCTAssertEqual(try sum16(true, .padZeroLow), "09D4")
        XCTAssertEqual(try sum16(true, .padZeroHigh), "D10D")   // 0x0039
        XCTAssertEqual(try sum16(true, .ignore), "D0D4")
        // LE words 3231 3433 3635 3837 + partial 39.
        XCTAssertEqual(try sum16(false, nil), "D509")           // default: 0x0039 (trailing zero)
        XCTAssertEqual(try sum16(false, .padZeroLow), "0DD0")   // 0x3900
        XCTAssertEqual(try sum16(false, .ignore), "D4D0")
        XCTAssertThrowsError(try sum16(false, .reject)) { error in
            XCTAssertEqual(error as? ChecksumError, .partialWord(trailingBytes: 1, wordBytes: 2))
        }
        // Exact multiple of the word size never triggers .reject.
        let p = AdditiveChecksumParameters(wordBytes: 4, accumulatorBits: 32, bigEndian: true, partialWord: .reject)
        XCTAssertEqual(try result(.additive(p, name: "w32"), Array(check[0..<8])).hex, "66686A6C") // 31323334+35363738
        // Default rule resolves to trailing zeros for each byte order.
        XCTAssertEqual(AdditiveChecksumParameters(wordBytes: 4, bigEndian: true).partialWord, .padZeroLow)
        XCTAssertEqual(AdditiveChecksumParameters(wordBytes: 4, bigEndian: false).partialWord, .padZeroHigh)
        // 4-byte words with 3 trailing bytes, wider accumulator than needed.
        let p3 = AdditiveChecksumParameters(wordBytes: 4, accumulatorBits: 64, bigEndian: false)
        XCTAssertEqual(try result(.additive(p3, name: "w32le"), [1, 0, 0, 0, 0xAA, 0xBB, 0xCC]).integerValue, 1 + 0x00CCBBAA)
        // 8-byte words wider than an 8-bit accumulator contribute their low bits.
        let p8 = AdditiveChecksumParameters(wordBytes: 8, accumulatorBits: 8, bigEndian: true)
        XCTAssertEqual(try result(.additive(p8, name: "w64"), [0, 0, 0, 0, 0, 0, 0x12, 0x34]).hex, "34")
    }

    // MARK: Hashes

    func testCryptoKitHashVectors() throws {
        let abc = Array("abc".utf8)
        XCTAssertEqual(hex(try result(.md5, abc).bytes), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(hex(try result(.md5, []).bytes), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(hex(try result(.sha1, abc).bytes), "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual(hex(try result(.sha256, abc).bytes), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(hex(try result(.sha256, []).bytes), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(hex(try result(.sha384, abc).bytes), "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7")
        XCTAssertEqual(hex(try result(.sha512, abc).bytes), "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f")
        XCTAssertEqual(try result(.md5, abc).hex, "900150983CD24FB0D6963F7D28E17F72", "hex is uppercase")
    }

    private let rfcInputs = [
        "", "a", "abc", "message digest", "abcdefghijklmnopqrstuvwxyz",
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789",
        String(repeating: "1234567890", count: 8),
    ]

    func testMD2RFC1319Vectors() throws {
        XCTAssertEqual(Set(MD2Hasher.s).count, 256, "S table must be a permutation")
        let expected = [
            "8350e5a3e24c153df2275c9f80692773", "32ec01ec4a6dac72c0ab96fb34c0b5d1",
            "da853b0d3f88d99b30283a69e6ded6bb", "ab4f496bfb2a530b219ff33031fe06b0",
            "4e8ddff3650292ab5a4108c3aa47940b", "da33def2a42df13975352846c30338cd",
            "d5976f79d83d3a0dc9806c3c66f3efd8",
        ]
        for (input, digest) in zip(rfcInputs, expected) {
            XCTAssertEqual(hex(try result(.md2, Array(input.utf8)).bytes), digest, "MD2(\"\(input)\")")
            XCTAssertEqual(hex(try result(.md2, Array(input.utf8), chunkSize: 5).bytes), digest, "MD2 chunked")
        }
    }

    func testMD4RFC1320Vectors() throws {
        let expected = [
            "31d6cfe0d16ae931b73c59d7e0c089c0", "bde52cb31de33e46245e05fbdbd6fb24",
            "a448017aaf21d8525fc10ae87aa6729d", "d9130a8164549fe818874806e1c7014b",
            "d79e1c308aa5bbcdeea8ed63df412da9", "043f8582f241db351ce627e153e7f0e4",
            "e33b4ddc9c38f2199c3e7b164fcc0536",
        ]
        for (input, digest) in zip(rfcInputs, expected) {
            XCTAssertEqual(hex(try result(.md4, Array(input.utf8)).bytes), digest, "MD4(\"\(input)\")")
            XCTAssertEqual(hex(try result(.md4, Array(input.utf8), chunkSize: 7).bytes), digest, "MD4 chunked")
        }
    }

    // MARK: Unified job

    func testStandardListAndDisplayNames() {
        let list = ChecksumAlgorithm.standardList
        XCTAssertEqual(list.count, 4 + CRCParameters.catalog.count + 7)
        XCTAssertEqual(Set(list).count, list.count)
        XCTAssertEqual(list.first?.displayName, "Checksum-8")
        XCTAssertEqual(ChecksumAlgorithm.sha256.displayName, "SHA-256")
        XCTAssertEqual(ChecksumAlgorithm.crc(.crc32ISOHDLC).displayName, "CRC-32/ISO-HDLC")
        XCTAssertEqual(ChecksumAlgorithm.additive(AdditiveChecksumParameters(), name: "Mine").displayName, "Mine")
    }

    func testChunkBoundaryIndependence() throws {
        let data = pseudoRandom(10_007)
        let r = MemoryReader(data)
        var algs = ChecksumAlgorithm.standardList
        for w in [2, 4, 8] {
            for be in [false, true] {
                algs.append(.additive(AdditiveChecksumParameters(wordBytes: w, accumulatorBits: 64, bigEndian: be), name: "w\(w)\(be)"))
            }
        }
        algs.append(.crc(CRCParameters(name: "CRC-12/UMTS", width: 12, poly: 0x80F, initial: 0, reflectIn: false, reflectOut: true, xorOut: 0)))
        let range: Range<Int64> = 3..<10_001
        let reference = try ChecksumAlgorithm.compute(algs, reader: r, range: range, cancel: nil, progress: nil, chunkSize: 1 << 20)
        for size in [1, 7] {
            let other = try ChecksumAlgorithm.compute(algs, reader: r, range: range, cancel: nil, progress: nil, chunkSize: size)
            XCTAssertEqual(other, reference, "chunk size \(size)")
        }
        // Matches a direct computation over the slice.
        let slice = Array(data[3..<10_001])
        XCTAssertEqual(reference[algs.firstIndex(of: .crc(.crc32ISOHDLC))!].integerValue, CRCEngine.checksum(.crc32ISOHDLC, of: slice))
        XCTAssertEqual(reference[0].integerValue, UInt64(slice.reduce(UInt8(0), &+)))
        // Histogram too.
        let h1 = try ByteHistogram.compute(reader: r, range: range, cancel: nil, progress: nil, chunkSize: 1)
        let h2 = try ByteHistogram.compute(reader: r, range: range, cancel: nil, progress: nil, chunkSize: 7)
        let h3 = try ByteHistogram.compute(reader: r, range: range)
        XCTAssertEqual(h1, h3)
        XCTAssertEqual(h2, h3)
    }

    func testProgressAndBounds() throws {
        let r = MemoryReader(pseudoRandom(100))
        var last: (Int64, Int64) = (0, 0)
        _ = try ChecksumAlgorithm.compute([.md5], reader: r, range: 10..<60, cancel: nil, progress: { last = ($0, $1) }, chunkSize: 16)
        XCTAssertEqual(last.0, 50)
        XCTAssertEqual(last.1, 50)
        XCTAssertThrowsError(try ChecksumAlgorithm.compute([.md5], reader: r, range: 0..<101))
    }

    func testCancellationThrows() {
        let r = MemoryReader(pseudoRandom(1000))
        let pre = CancellationToken()
        pre.cancel()
        XCTAssertThrowsError(try ChecksumAlgorithm.compute([.sha256], reader: r, range: 0..<r.count, cancel: pre)) {
            XCTAssertEqual($0 as? ByteSourceError, .cancelled)
        }
        XCTAssertThrowsError(try ByteHistogram.compute(reader: r, range: 0..<r.count, cancel: pre)) {
            XCTAssertEqual($0 as? ByteSourceError, .cancelled)
        }
        XCTAssertThrowsError(try PositionalCompare.compare(r, r, cancel: pre)) {
            XCTAssertEqual($0 as? ByteSourceError, .cancelled)
        }
        // Cancelled mid-way from the progress callback.
        let mid = CancellationToken()
        XCTAssertThrowsError(try ChecksumAlgorithm.compute([.crc(.crc32ISOHDLC)], reader: r, range: 0..<r.count, cancel: mid,
                                                           progress: { done, _ in if done >= 100 { mid.cancel() } }, chunkSize: 10)) {
            XCTAssertEqual($0 as? ByteSourceError, .cancelled)
        }
    }

    // MARK: Histogram

    func testHistogram() throws {
        let data = pseudoRandom(65_537) + [UInt8](repeating: 0x41, count: 1000)
        let r = MemoryReader(data)
        let range: Range<Int64> = 5..<r.count
        let h = try ByteHistogram.compute(reader: r, range: range)
        XCTAssertEqual(h.counts.count, 256)
        XCTAssertEqual(h.counts.reduce(0, +), UInt64(range.count), "sum(counts) == range.count")
        XCTAssertEqual(h.total, UInt64(range.count))
        XCTAssertEqual(h.top(1).first?.byte, 0x41)
        XCTAssertEqual((0...255).map { h.percentage(UInt8($0)) }.reduce(0, +), 100, accuracy: 1e-9)
        XCTAssertGreaterThan(h.entropyBitsPerByte, 7.5)
        XCTAssertLessThanOrEqual(h.entropyBitsPerByte, 8)

        let uniform = try ByteHistogram.compute(reader: MemoryReader((0..<1024).map { UInt8($0 & 0xFF) }), range: 0..<1024)
        XCTAssertEqual(uniform.entropyBitsPerByte, 8, accuracy: 1e-12)
        let single = try ByteHistogram.compute(reader: MemoryReader([7, 7, 7]), range: 0..<3)
        XCTAssertEqual(single.entropyBitsPerByte, 0)
        XCTAssertEqual(single.top(5).map(\.byte), [7])
        XCTAssertEqual(single.percentage(7), 100)
        let twoValues = try ByteHistogram.compute(reader: MemoryReader([1, 2, 2, 1, 3, 3]), range: 0..<6)
        XCTAssertEqual(twoValues.top(2).map(\.byte), [1, 2], "ties broken by byte value")
        let empty = try ByteHistogram.compute(reader: MemoryReader([1]), range: 0..<0)
        XCTAssertEqual(empty.total, 0)
        XCTAssertEqual(empty.entropyBitsPerByte, 0)
        XCTAssertEqual(empty.percentage(1), 0)
    }

    // MARK: Positional compare

    func testCompareIdentical() throws {
        let a = MemoryReader(pseudoRandom(5000))
        let r = try PositionalCompare.compare(a, MemoryReader(a.storage))
        XCTAssertEqual(r.ranges, [])
        XCTAssertFalse(r.truncated)
        XCTAssertEqual(try PositionalCompare.compare(MemoryReader([]), MemoryReader([])).ranges, [])
    }

    func testCompareOneMiBFixture() throws {
        let base = pseudoRandom(1 << 20)
        var edited = base
        for o in [0x120, 0x121, 0xFFF00] { edited[o] ^= 0xFF }
        let expected = [DiffRange(leftOffset: 0x120, leftLength: 2, rightOffset: 0x120, rightLength: 2),
                        DiffRange(leftOffset: 0xFFF00, leftLength: 1, rightOffset: 0xFFF00, rightLength: 1)]
        for chunk in [1 << 20, 0x121, 4096, 7] {
            let r = try PositionalCompare.compare(MemoryReader(base), MemoryReader(edited), cancel: nil, progress: nil,
                                                  limit: 1_000_000, chunkSize: chunk)
            XCTAssertEqual(r.ranges, expected, "chunk \(chunk)")
            XCTAssertFalse(r.truncated)
        }
        let pub = try PositionalCompare.compare(MemoryReader(base), MemoryReader(edited))
        XCTAssertEqual(pub.ranges, expected)
    }

    func testCompareDifferingLengths() throws {
        // Pure tail.
        var r = try PositionalCompare.compare(MemoryReader([1, 2, 3]), MemoryReader([1, 2, 3, 4, 5]))
        XCTAssertEqual(r.ranges, [DiffRange(leftOffset: 3, leftLength: 0, rightOffset: 3, rightLength: 2)])
        r = try PositionalCompare.compare(MemoryReader([1, 2, 3, 4, 5, 6]), MemoryReader([9, 2, 3]))
        XCTAssertEqual(r.ranges, [DiffRange(leftOffset: 0, leftLength: 1, rightOffset: 0, rightLength: 1),
                                  DiffRange(leftOffset: 3, leftLength: 3, rightOffset: 3, rightLength: 0)])
        // Tail directly after a differing run merges with it.
        r = try PositionalCompare.compare(MemoryReader([1, 9, 9]), MemoryReader([1, 2, 3, 4]), cancel: nil, progress: nil,
                                          limit: 100, chunkSize: 2)
        XCTAssertEqual(r.ranges, [DiffRange(leftOffset: 1, leftLength: 2, rightOffset: 1, rightLength: 3)])
        // Empty vs non-empty.
        r = try PositionalCompare.compare(MemoryReader([]), MemoryReader([1, 2]))
        XCTAssertEqual(r.ranges, [DiffRange(leftOffset: 0, leftLength: 0, rightOffset: 0, rightLength: 2)])
        // Difference running to the end with equal lengths.
        r = try PositionalCompare.compare(MemoryReader([1, 2, 3]), MemoryReader([1, 0, 0]))
        XCTAssertEqual(r.ranges, [DiffRange(leftOffset: 1, leftLength: 2, rightOffset: 1, rightLength: 2)])
    }

    func testCompareLimit() throws {
        let a = MemoryReader([UInt8](repeating: 0, count: 20))
        let b = MemoryReader((0..<20).map { UInt8($0 % 2) })   // diffs at every odd offset: 10 ranges
        var r = try PositionalCompare.compare(a, b, limit: 3)
        XCTAssertEqual(r.ranges.count, 3)
        XCTAssertTrue(r.truncated)
        r = try PositionalCompare.compare(a, b, limit: 10)
        XCTAssertEqual(r.ranges.count, 10)
        XCTAssertFalse(r.truncated, "exactly `limit` ranges is not truncated")
        r = try PositionalCompare.compare(MemoryReader([UInt8](repeating: 0, count: 22)), MemoryReader(b.storage + [0, 0, 0]), limit: 10)
        XCTAssertEqual(r.ranges.count, 10)
        XCTAssertTrue(r.truncated, "tail range beyond the limit")
    }

    func testDiffNavigation() {
        let ranges = [DiffRange(leftOffset: 10, leftLength: 2, rightOffset: 10, rightLength: 2),
                      DiffRange(leftOffset: 50, leftLength: 1, rightOffset: 50, rightLength: 1),
                      DiffRange(leftOffset: 90, leftLength: 0, rightOffset: 90, rightLength: 5)]
        XCTAssertEqual(ranges.nextDiff(after: -1)?.leftOffset, 10)
        XCTAssertEqual(ranges.nextDiff(after: 10)?.leftOffset, 50)
        XCTAssertEqual(ranges.nextDiff(after: 49)?.leftOffset, 50)
        XCTAssertNil(ranges.nextDiff(after: 90))
        XCTAssertEqual(ranges.previousDiff(before: 50)?.leftOffset, 10)
        XCTAssertEqual(ranges.previousDiff(before: 1000)?.leftOffset, 90)
        XCTAssertNil(ranges.previousDiff(before: 10))
        XCTAssertEqual(ranges.index(containing: 11), 0)
        XCTAssertNil(ranges.index(containing: 12))
        XCTAssertEqual(ranges.index(containing: 94), 2)
        XCTAssertNil(([] as [DiffRange]).nextDiff(after: 0))
    }
}
