import Foundation

/// A mapped address region of an offline memory snapshot and where its bytes live in the file.
public struct MemoryRegion: Equatable, Sendable {
    public var address: UInt64
    public var size: UInt64          // virtual size
    public var fileOffset: Int64
    public var fileLength: Int64     // bytes present in the file (≤ size)
    public var name: String
    public var protection: String
    public init(address: UInt64, size: UInt64, fileOffset: Int64, fileLength: Int64, name: String = "", protection: String = "") {
        self.address = address; self.size = size; self.fileOffset = fileOffset; self.fileLength = fileLength
        self.name = name; self.protection = protection
    }
}

public enum SnapshotError: Error, Equatable, CustomStringConvertible {
    case unsupported(String)
    case malformed(String)
    public var description: String {
        switch self {
        case let .unsupported(m): return "Unsupported snapshot: \(m)"
        case let .malformed(m): return "Malformed snapshot: \(m)"
        }
    }
}

/// Reads region maps from offline snapshots: Mach-O 64-bit core files (`MH_CORE`, LC_SEGMENT_64) and
/// ELF64 little-endian core files (PT_LOAD). Regions are sorted by address; regions whose file bytes
/// are absent are kept in the map with `fileLength == 0` (shown as folded gaps).
public enum MemorySnapshot {
    public static func regions(of reader: any ByteReader) throws -> (format: String, regions: [MemoryRegion]) {
        guard reader.count >= 64 else { throw SnapshotError.unsupported("file too small") }
        let head = try reader.bytes(0..<64)
        func u32(_ b: [UInt8], _ o: Int) -> UInt32 { UInt32(b[o]) | UInt32(b[o+1]) << 8 | UInt32(b[o+2]) << 16 | UInt32(b[o+3]) << 24 }
        func u64(_ b: [UInt8], _ o: Int) -> UInt64 { UInt64(u32(b, o)) | UInt64(u32(b, o + 4)) << 32 }
        func u16(_ b: [UInt8], _ o: Int) -> UInt16 { UInt16(b[o]) | UInt16(b[o+1]) << 8 }

        if u32(head, 0) == 0xFEEDFACF { // MH_MAGIC_64 little-endian
            guard u32(head, 12) == 4 else { throw SnapshotError.unsupported("Mach-O file is not a core file (MH_CORE)") }
            let ncmds = Int(u32(head, 16)), sizeofcmds = Int64(u32(head, 20))
            guard 32 + sizeofcmds <= reader.count else { throw SnapshotError.malformed("load commands exceed file size") }
            let cmds = try reader.bytes(32..<(32 + sizeofcmds))
            var off = 0
            var out: [MemoryRegion] = []
            for _ in 0..<ncmds {
                guard off + 8 <= cmds.count else { throw SnapshotError.malformed("truncated load command") }
                let cmd = u32(cmds, off), size = Int(u32(cmds, off + 4))
                guard size >= 8, off + size <= cmds.count else { throw SnapshotError.malformed("bad load command size") }
                if cmd == 0x19, size >= 72 { // LC_SEGMENT_64
                    let nameBytes = cmds[(off + 8)..<(off + 24)].prefix { $0 != 0 }
                    let vmaddr = u64(cmds, off + 24), vmsize = u64(cmds, off + 32)
                    let fileoff = u64(cmds, off + 40), filesize = u64(cmds, off + 48)
                    let prot = u32(cmds, off + 60)
                    guard fileoff <= UInt64(reader.count), filesize <= UInt64(reader.count) - fileoff else { throw SnapshotError.malformed("segment outside the file") }
                    out.append(MemoryRegion(address: vmaddr, size: vmsize, fileOffset: Int64(fileoff), fileLength: Int64(min(filesize, vmsize)),
                                            name: String(decoding: nameBytes, as: UTF8.self), protection: protString(prot)))
                }
                off += size
            }
            return ("Mach-O core", out.sorted { $0.address < $1.address })
        }
        if head[0] == 0x7F, head[1] == 0x45, head[2] == 0x4C, head[3] == 0x46 { // ELF
            guard head[4] == 2, head[5] == 1 else { throw SnapshotError.unsupported("only 64-bit little-endian ELF is supported") }
            guard u16(head, 16) == 4 else { throw SnapshotError.unsupported("ELF file is not a core file (ET_CORE)") }
            let phoff = Int64(u64(head, 32)), phentsize = Int64(u16(head, 54)), phnum = Int64(u16(head, 56))
            guard phentsize >= 56, phoff + phentsize * phnum <= reader.count else { throw SnapshotError.malformed("program headers exceed file size") }
            let ph = try reader.bytes(phoff..<(phoff + phentsize * phnum))
            var out: [MemoryRegion] = []
            for i in 0..<Int(phnum) {
                let b = i * Int(phentsize)
                guard u32(ph, b) == 1 else { continue } // PT_LOAD
                let flags = u32(ph, b + 4)
                let offset = u64(ph, b + 8), vaddr = u64(ph, b + 16), filesz = u64(ph, b + 32), memsz = u64(ph, b + 40)
                guard offset <= UInt64(reader.count), filesz <= UInt64(reader.count) - offset else { throw SnapshotError.malformed("segment outside the file") }
                let prot = (flags & 4 != 0 ? 1 : 0) | (flags & 2 != 0 ? 2 : 0) | (flags & 1 != 0 ? 4 : 0)
                out.append(MemoryRegion(address: vaddr, size: memsz, fileOffset: Int64(offset), fileLength: Int64(min(filesz, memsz)), name: "LOAD", protection: protString(UInt32(prot))))
            }
            return ("ELF core", out.sorted { $0.address < $1.address })
        }
        throw SnapshotError.unsupported("not a Mach-O or ELF core file")
    }

    static func protString(_ p: UInt32) -> String {
        (p & 1 != 0 ? "r" : "-") + (p & 2 != 0 ? "w" : "-") + (p & 4 != 0 ? "x" : "-")
    }

    /// Builds a minimal synthetic Mach-O core file for tests and demos.
    public static func makeSyntheticMachOCore(regions: [(address: UInt64, bytes: [UInt8])]) -> [UInt8] {
        func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) } }
        func le64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8((v >> (8 * UInt64($0))) & 0xFF) } }
        let cmdSize = 72
        let headerSize = 32 + cmdSize * regions.count
        var dataOffset = UInt64((headerSize + 4095) / 4096 * 4096)
        var out = le32(0xFEEDFACF) + le32(0x0100000C) + le32(0) + le32(4) + le32(UInt32(regions.count)) + le32(UInt32(cmdSize * regions.count)) + le32(0) + le32(0)
        var payload: [(UInt64, [UInt8])] = []
        for (i, r) in regions.enumerated() {
            var name = Array("REGION\(i)".utf8); name += [UInt8](repeating: 0, count: 16 - name.count)
            out += le32(0x19) + le32(UInt32(cmdSize)) + name
            out += le64(r.address) + le64(UInt64(r.bytes.count)) + le64(dataOffset) + le64(UInt64(r.bytes.count))
            out += le32(3) + le32(3) + le32(0) + le32(0)
            payload.append((dataOffset, r.bytes))
            dataOffset += UInt64(r.bytes.count)
        }
        for (off, bytes) in payload {
            if out.count < Int(off) { out += [UInt8](repeating: 0, count: Int(off) - out.count) }
            out += bytes
        }
        return out
    }
}
