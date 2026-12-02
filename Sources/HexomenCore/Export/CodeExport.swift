import Foundation

/// Source-code array exporters ("Copy As / Export As" C, C#, Java, Pascal, VB.NET, PureBasic).
///
/// Literal conventions:
/// - Java `byte` is signed, so values ≥ 0x80 are written as `(byte) 0xNN` casts; values below 0x80 as `0xNN`.
/// - PureBasic uses a `DataSection` with unsigned `Data.a` (ascii/unsigned byte) values `$NN`, plus a label.
/// - VB.NET uses `&HNN` and `_` line continuations; Pascal uses `$NN` with a zero-based typed constant.
public enum CodeLanguage: String, CaseIterable, Sendable {
    case c, csharp, java, pascal, vbnet, purebasic
    public var displayName: String {
        switch self {
        case .c: return "C"
        case .csharp: return "C#"
        case .java: return "Java"
        case .pascal: return "Pascal"
        case .vbnet: return "Visual Basic .NET"
        case .purebasic: return "PureBasic"
        }
    }
    public var fileExtension: String {
        switch self { case .c: return "c"; case .csharp: return "cs"; case .java: return "java"; case .pascal: return "pas"; case .vbnet: return "vb"; case .purebasic: return "pb" }
    }
}

public struct CodeExportOptions: Sendable {
    public var bytesPerLine = 16
    public var uppercaseHex = true
    public var arrayName = "data"
    public init(bytesPerLine: Int = 16, uppercaseHex: Bool = true, arrayName: String = "data") {
        self.bytesPerLine = bytesPerLine; self.uppercaseHex = uppercaseHex; self.arrayName = arrayName
    }
}

public enum CodeExport {
    static let reserved: Set<String> = ["int", "char", "byte", "class", "for", "if", "do", "end", "begin", "data", "dim", "as", "new", "var", "type", "const"]

    /// Makes a valid identifier: letters, digits and underscore, not starting with a digit.
    public static func sanitizeIdentifier(_ name: String, language: CodeLanguage) -> String {
        var s = String(name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "_" })
        if s.isEmpty { s = "data" }
        if s.first!.isNumber { s = "_" + s }
        if reserved.contains(s.lowercased()) && s.lowercased() != "data" { s += "_" }
        if language == .pascal || language == .vbnet, s.hasPrefix("_") { s = "a" + s }
        return s
    }

    public static func render(reader: any ByteReader, range: Range<Int64>? = nil, language: CodeLanguage,
                              options: CodeExportOptions = CodeExportOptions(), cancel: CancellationToken? = nil,
                              limit: Int64? = ExportLimits.maxBytesForPasteboard) throws -> String {
        var out = ""
        try render(reader: reader, range: range, language: language, options: options, cancel: cancel, cap: limit) { out += $0 }
        return out
    }

    /// Predicted output size for a byte count (upper bound), used before copying to the pasteboard.
    public static func predictedSize(byteCount: Int64, language: CodeLanguage) -> Int64 {
        let perByte: Int64 = language == .java ? 14 : 7
        return byteCount * perByte + 256
    }

    public static func render(reader: any ByteReader, range: Range<Int64>? = nil, language: CodeLanguage,
                              options: CodeExportOptions = CodeExportOptions(), cancel: CancellationToken? = nil,
                              cap: Int64? = nil, sink: @escaping (String) throws -> Void) throws {
        let r = try resolveRange(range, reader)
        if let cap { let p = predictedSize(byteCount: r.length, language: language); if p > cap { throw ExportError.tooLargeForPasteboard(predictedSize: p) } }
        guard options.bytesPerLine > 0 else { throw ExportError.invalidOption("Bytes per line must be positive.") }
        let name = sanitizeIdentifier(options.arrayName, language: language)
        let n = r.length
        let out = TextBatcher(cap: cap, capReport: predictedSize(byteCount: n, language: language), sink: sink)
        let hex = options.uppercaseHex ? Array("0123456789ABCDEF") : Array("0123456789abcdef")
        func lit(_ b: UInt8) -> String {
            let h = String([hex[Int(b >> 4)], hex[Int(b & 0xF)]])
            switch language {
            case .c, .csharp: return "0x" + h
            case .java: return b >= 0x80 ? "(byte) 0x" + h : "0x" + h
            case .pascal, .purebasic: return "$" + h
            case .vbnet: return "&H" + h
            }
        }
        switch language {
        case .c: try out.append("unsigned char \(name)[\(n)] = {\n")
        case .csharp: try out.append("byte[] \(name) = {\n")
        case .java: try out.append("byte[] \(name) = {\n")
        case .pascal:
            if n == 0 { try out.append("\(name): array of Byte = ();\n"); try out.flush(); return }
            try out.append("\(name): array[0..\(n - 1)] of Byte = (\n")
        case .vbnet: try out.append("Dim \(name) As Byte() = { _\n")
        case .purebasic: try out.append("DataSection\n  \(name):\n")
        }
        var index: Int64 = 0
        let bpl = Int64(options.bytesPerLine)
        try reader.forEachChunk(in: r, chunkSize: 1 << 16, cancel: cancel) { _, buf in
            for b in buf {
                let col = index % bpl
                let last = index == n - 1
                if language == .purebasic {
                    if col == 0 { try out.append("  Data.a ") } else { try out.append(", ") }
                    try out.append(lit(b))
                    if col == bpl - 1 || last { try out.append("\n") }
                } else {
                    if col == 0 { try out.append("    ") }
                    try out.append(lit(b))
                    if !last { try out.append(col == bpl - 1 ? "," : ", ") }
                    if col == bpl - 1 || last {
                        try out.append(language == .vbnet ? " _\n" : "\n")
                    }
                }
                index += 1
            }
        }
        switch language {
        case .c, .csharp, .java: try out.append("};\n")
        case .pascal: try out.append(");\n")
        case .vbnet: try out.append("}\n")
        case .purebasic: try out.append("EndDataSection\n")
        }
        try out.flush()
    }
}
