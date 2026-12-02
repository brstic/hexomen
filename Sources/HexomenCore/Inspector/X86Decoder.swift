import Foundation

// x86 instruction preview for the Data Inspector.
//
// A full decoder is out of scope for this module. Recommended drop-in for the real thing:
// **Zydis** (MIT licence, C99, no dependencies, no dynamic allocation, actively maintained,
// complete x86/x86-64 incl. AVX-512/APX) — it can be added as a C target / SwiftPM package
// and wrapped behind `InstructionDecoder`. Capstone (BSD-3-Clause) is a multi-architecture
// alternative but is considerably larger. Neither is vendored here.

public enum X86Mode: Sendable, CaseIterable, Equatable {
    case bits16, bits32, bits64
}

public struct DecodedInstruction: Equatable, Sendable {
    /// Number of bytes the instruction occupies.
    public var length: Int
    /// Intel-syntax text, e.g. `mov eax, 0x1`.
    public var text: String
    /// The instruction bytes (`length` bytes).
    public var bytes: [UInt8]

    public init(length: Int, text: String, bytes: [UInt8]) {
        self.length = length
        self.text = text
        self.bytes = bytes
    }
}

/// Decodes a single instruction at the start of `bytes`. Returns nil for unsupported or
/// truncated input (the UI shows "unsupported opcode").
public protocol InstructionDecoder: Sendable {
    func decodeOne(_ bytes: [UInt8], mode: X86Mode) -> DecodedInstruction?
}

/// LIMITED STOPGAP decoder. It only understands a handful of ModRM-free opcodes:
/// NOP, PAUSE, HLT, LEAVE, RET/RET imm16, INT3, INT imm8, PUSH/POP reg (50–5F),
/// INC/DEC reg (40–4F, 16/32-bit modes only), MOV reg8,imm8 (B0–B7), MOV reg,imm (B8–BF incl.
/// REX.W imm64), JMP/CALL rel8/rel16/rel32, Jcc rel8 (70–7F) and Jcc rel16/32 (0F 80–8F).
/// Supported prefixes: 0x66 (operand size) and REX (64-bit mode). Everything else returns nil.
/// Branch targets are shown relative to the start of the instruction (`$+0x7`), since the
/// decoder has no address context. Replace with a Zydis-backed decoder (see file header).
public struct BasicX86Decoder: InstructionDecoder {
    public init() {}

    private static let reg64 = ["rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15"]
    private static let reg32 = ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi", "r8d", "r9d", "r10d", "r11d", "r12d", "r13d", "r14d", "r15d"]
    private static let reg16 = ["ax", "cx", "dx", "bx", "sp", "bp", "si", "di", "r8w", "r9w", "r10w", "r11w", "r12w", "r13w", "r14w", "r15w"]
    private static let reg8Legacy = ["al", "cl", "dl", "bl", "ah", "ch", "dh", "bh"]
    private static let reg8Rex = ["al", "cl", "dl", "bl", "spl", "bpl", "sil", "dil", "r8b", "r9b", "r10b", "r11b", "r12b", "r13b", "r14b", "r15b"]
    private static let cc = ["o", "no", "b", "ae", "e", "ne", "be", "a", "s", "ns", "p", "np", "l", "ge", "le", "g"]

    public func decodeOne(_ bytes: [UInt8], mode: X86Mode) -> DecodedInstruction? {
        var i = 0
        var opsize = false
        var rex: UInt8? = nil
        // Prefixes: 0x66 then (64-bit only) a REX byte immediately before the opcode.
        while i < bytes.count, i < 4 {
            let b = bytes[i]
            if b == 0x66 && rex == nil { opsize = true; i += 1; continue }
            if mode == .bits64, (0x40...0x4F).contains(b), rex == nil { rex = b; i += 1; continue }
            break
        }
        guard i < bytes.count else { return nil }
        let op = bytes[i]; i += 1
        let rexW = (rex ?? 0) & 0x08 != 0
        let rexB = Int((rex ?? 0) & 0x01) << 3

        // Operand size for general-purpose register forms.
        var size: Int
        switch mode {
        case .bits16: size = opsize ? 32 : 16
        case .bits32: size = opsize ? 16 : 32
        case .bits64: size = rexW ? 64 : (opsize ? 16 : 32)
        }
        func reg(_ n: Int, _ sz: Int) -> String {
            switch sz { case 64: return Self.reg64[n]; case 32: return Self.reg32[n]; default: return Self.reg16[n] }
        }
        func imm(_ n: Int) -> UInt64? {
            guard i + n <= bytes.count else { return nil }
            let v = InspectorUtil.unsigned(bytes[i..<(i + n)], .little)
            i += n
            return v
        }
        func signedImm(_ n: Int) -> Int64? {
            guard let v = imm(n) else { return nil }
            let shift = UInt64(64 - 8 * n)
            return Int64(bitPattern: v << shift) >> Int64(shift)
        }
        func hex(_ v: UInt64) -> String { "0x" + String(v, radix: 16) }
        func done(_ text: String) -> DecodedInstruction {
            DecodedInstruction(length: i, text: text, bytes: Array(bytes[0..<i]))
        }
        func target(_ rel: Int64) -> String {
            let t = Int64(i) + rel
            return t >= 0 ? "$+" + hex(UInt64(t)) : "$-" + hex(UInt64(-t))
        }
        /// Width of rel16/rel32 branch displacements in this mode.
        var relWidth: Int { mode == .bits16 ? (opsize ? 4 : 2) : (mode == .bits32 && opsize ? 2 : 4) }

        switch op {
        case 0x90 where rexB == 0:
            return done("nop")
        case 0xF3 where i < bytes.count && bytes[i] == 0x90 && rex == nil && !opsize:
            i += 1; return done("pause")
        case 0xF4: return done("hlt")
        case 0xC9: return done("leave")
        case 0xC3: return done("ret")
        case 0xC2:
            guard let v = imm(2) else { return nil }
            return done("ret " + hex(v))
        case 0xCC: return done("int3")
        case 0xCD:
            guard let v = imm(1) else { return nil }
            return done("int " + hex(v))
        case 0x40...0x4F where mode != .bits64:   // REX in 64-bit mode
            return done((op < 0x48 ? "inc " : "dec ") + reg(Int(op & 7), size))
        case 0x50...0x5F:
            let n = Int(op & 7) | rexB
            let sz = mode == .bits64 ? (opsize ? 16 : 64) : size
            return done((op < 0x58 ? "push " : "pop ") + reg(n, sz))
        case 0xB0...0xB7:
            let n = Int(op & 7) | rexB
            guard let v = imm(1) else { return nil }
            return done("mov " + (rex != nil ? Self.reg8Rex[n] : Self.reg8Legacy[n]) + ", " + hex(v))
        case 0xB8...0xBF:
            let n = Int(op & 7) | rexB
            guard let v = imm(size / 8) else { return nil }
            return done("mov " + reg(n, size) + ", " + hex(v))
        case 0xEB:
            guard let r = signedImm(1) else { return nil }
            return done("jmp short " + target(r))
        case 0xE9, 0xE8:
            guard let r = signedImm(relWidth) else { return nil }
            return done((op == 0xE9 ? "jmp " : "call ") + target(r))
        case 0x70...0x7F:
            guard let r = signedImm(1) else { return nil }
            return done("j" + Self.cc[Int(op & 0x0F)] + " short " + target(r))
        case 0x0F:
            guard i < bytes.count, (0x80...0x8F).contains(bytes[i]) else { return nil }
            let cond = Int(bytes[i] & 0x0F); i += 1
            guard let r = signedImm(relWidth) else { return nil }
            return done("j" + Self.cc[cond] + " " + target(r))
        case let o where o < 0x40 && o & 7 <= 5:
            // ALU group: add/or/adc/sbb/and/sub/xor/cmp with ModRM (forms 0–3) or accumulator+imm (4–5).
            let mn = ["add", "or", "adc", "sbb", "and", "sub", "xor", "cmp"][Int(o >> 3)]
            let form = o & 7
            if form == 4 { guard let v = imm(1) else { return nil }; return done("\(mn) al, \(hex(v))") }
            if form == 5 {
                guard let v = imm(min(size, 32) / 8) else { return nil }
                return done("\(mn) \(reg(0, size)), \(hex(v))")
            }
            let opSize = (form == 0 || form == 2) ? 8 : size
            guard let m = modrm(opSize: opSize) else { return nil }
            return done(form <= 1 ? "\(mn) \(m.rm), \(m.reg)" : "\(mn) \(m.reg), \(m.rm)")
        default:
            return nil
        }

        /// Decodes a ModRM (+SIB/displacement) operand pair in Intel syntax.
        func modrm(opSize: Int) -> (rm: String, reg: String)? {
            guard i < bytes.count else { return nil }
            let b = bytes[i]; i += 1
            let mod = Int(b >> 6), regField = Int((b >> 3) & 7) | (Int((rex ?? 0) & 0x04) << 1), rmField = Int(b & 7)
            func gpr(_ n: Int, _ sz: Int) -> String {
                if sz == 8 { return rex != nil ? Self.reg8Rex[n] : Self.reg8Legacy[n & 7] }
                return reg(n, sz)
            }
            let regName = gpr(regField, opSize)
            if mod == 3 { return (gpr(rmField | rexB, opSize), regName) }
            func disp(_ n: Int) -> String? {
                guard let d = signedImm(n) else { return nil }
                return d == 0 ? "" : (d > 0 ? "+" + hex(UInt64(d)) : "-" + hex(UInt64(-d)))
            }
            if mode == .bits16 {
                let bases = ["bx+si", "bx+di", "bp+si", "bp+di", "si", "di", "bp", "bx"]
                if mod == 0 && rmField == 6 { guard let v = imm(2) else { return nil }; return ("[\(hex(v))]", regName) }
                var addr = bases[rmField]
                if mod == 1 { guard let d = disp(1) else { return nil }; addr += d }
                if mod == 2 { guard let d = disp(2) else { return nil }; addr += d }
                return ("[\(addr)]", regName)
            }
            let asz = mode == .bits64 ? 64 : 32
            var addr: String
            if rmField == 4 {
                guard i < bytes.count else { return nil }
                let sib = bytes[i]; i += 1
                let scale = 1 << Int(sib >> 6)
                let index = Int((sib >> 3) & 7) | (Int((rex ?? 0) & 0x02) << 2)
                let base = Int(sib & 7)
                var parts: [String] = []
                if base == 5 && mod == 0 { guard let v = imm(4) else { return nil }; parts.append(hex(v)) }
                else { parts.append(reg(base | rexB, asz)) }
                if index != 4 { parts.append(reg(index, asz) + (scale > 1 ? "*\(scale)" : "")) }
                addr = parts.joined(separator: "+")
            } else if rmField == 5 && mod == 0 {
                guard let d = signedImm(4) else { return nil }
                addr = mode == .bits64 ? "rip" + (d >= 0 ? "+" + hex(UInt64(d)) : "-" + hex(UInt64(-d))) : hex(UInt64(UInt32(truncatingIfNeeded: d)))
                return ("[\(addr)]", regName)
            } else {
                addr = reg(rmField | rexB, asz)
            }
            if mod == 1 { guard let d = disp(1) else { return nil }; addr += d }
            if mod == 2 { guard let d = disp(4) else { return nil }; addr += d }
            return ("[\(addr)]", regName)
        }
    }
}
