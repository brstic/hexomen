import Foundation

/// Formatted hex dumps ("Offset(h) 00 01 … Decoded text") as plain text, HTML, RTF or TeX.
public enum DumpFormat: String, CaseIterable, Sendable {
    case plainText, html, rtf, tex
    public var displayName: String {
        switch self { case .plainText: return "Plain Text"; case .html: return "HTML"; case .rtf: return "Rich Text (RTF)"; case .tex: return "TeX" }
    }
    public var fileExtension: String {
        switch self { case .plainText: return "txt"; case .html: return "html"; case .rtf: return "rtf"; case .tex: return "tex" }
    }
}

public struct DumpOptions {
    public var bytesPerRow = 16
    /// Minimum address digits (grows when needed).
    public var addressDigits = 8
    public var baseAddress: UInt64 = 0
    public var decode: (UInt8) -> Character? = { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : nil }
    public var title = "Hex dump"
    public var uppercaseHex = true
    public init() {}
}

public enum FormattedExport {

    public static func predictedSize(byteCount: Int64, format: DumpFormat, bytesPerRow: Int = 16) -> Int64 {
        let rows = (byteCount + Int64(bytesPerRow) - 1) / Int64(max(1, bytesPerRow))
        let perRow = Int64(12 + bytesPerRow * 4 + 2) * (format == .plainText ? 1 : 2)
        return rows * perRow + 1024
    }

    public static func render(reader: any ByteReader, range: Range<Int64>? = nil, format: DumpFormat,
                              options: DumpOptions = DumpOptions(), cancel: CancellationToken? = nil,
                              limit: Int64? = ExportLimits.maxBytesForPasteboard) throws -> String {
        var out = ""
        try render(reader: reader, range: range, format: format, options: options, cancel: cancel, cap: limit) { out += $0 }
        return out
    }

    public static func escapeHTML(_ s: String) -> String {
        var o = ""
        for c in s {
            switch c { case "&": o += "&amp;"; case "<": o += "&lt;"; case ">": o += "&gt;"; case "\"": o += "&quot;"; default: o.append(c) }
        }
        return o
    }

    public static func escapeRTF(_ s: String) -> String {
        var o = ""
        for u in s.unicodeScalars {
            switch u {
            case "\\": o += "\\\\"
            case "{": o += "\\{"
            case "}": o += "\\}"
            default:
                if u.value < 0x80 { o.unicodeScalars.append(u) }
                else if u.value <= 0xFFFF { o += "\\u\(Int16(bitPattern: UInt16(u.value)))?" }
                else {
                    for cu in String(u).utf16 { o += "\\u\(Int16(bitPattern: cu))?" }
                }
            }
        }
        return o
    }

    public static func escapeTeX(_ s: String) -> String {
        var o = ""
        for c in s {
            switch c {
            case "\\": o += "\\textbackslash{}"
            case "#", "$", "%", "&", "_", "{", "}": o += "\\" + String(c)
            case "~": o += "\\textasciitilde{}"
            case "^": o += "\\textasciicircum{}"
            case " ": o += "\\ "
            default: o.append(c)
            }
        }
        return o
    }

    public static func render(reader: any ByteReader, range: Range<Int64>? = nil, format: DumpFormat,
                              options: DumpOptions = DumpOptions(), cancel: CancellationToken? = nil,
                              cap: Int64? = nil, sink: @escaping (String) throws -> Void) throws {
        let r = try resolveRange(range, reader)
        let bpr = options.bytesPerRow
        guard bpr > 0 else { throw ExportError.invalidOption("Bytes per row must be positive.") }
        if let cap { let p = predictedSize(byteCount: r.length, format: format, bytesPerRow: bpr); if p > cap { throw ExportError.tooLargeForPasteboard(predictedSize: p) } }
        let out = TextBatcher(cap: cap, sink: sink)
        let maxAddr = options.baseAddress &+ UInt64(max(0, r.upperBound))
        let digits = max(options.addressDigits, String(maxAddr, radix: 16).count)
        let hexDigits = options.uppercaseHex ? Array("0123456789ABCDEF") : Array("0123456789abcdef")
        func hx(_ b: UInt8) -> String { String([hexDigits[Int(b >> 4)], hexDigits[Int(b & 0xF)]]) }
        func addr(_ a: UInt64) -> String { let s = String(a, radix: 16, uppercase: options.uppercaseHex); return String(repeating: "0", count: max(0, digits - s.count)) + s }

        var header = "Offset(h)".padding(toLength: max(digits, 9), withPad: " ", startingAt: 0) + " "
        header += (0..<bpr).map { String(format: options.uppercaseHex ? "%02X" : "%02x", $0 % 256) }.joined(separator: " ")
        header += "  Decoded text"

        func esc(_ s: String) -> String {
            switch format { case .plainText: return s; case .html: return escapeHTML(s); case .rtf: return escapeRTF(s); case .tex: return escapeTeX(s) }
        }
        func line(_ s: String) throws {
            switch format {
            case .plainText: try out.append(s + "\n")
            case .html: try out.append(esc(s) + "\n")
            case .rtf: try out.append(esc(s) + "\\line\n")
            case .tex: try out.append(esc(s) + "\\\\\n")
            }
        }
        switch format {
        case .plainText: break
        case .html: try out.append("<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><title>\(escapeHTML(options.title))</title></head>\n<body><pre style=\"font-family: ui-monospace, Menlo, monospace\">\n")
        case .rtf: try out.append("{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0\\fmodern Menlo;}}\\f0\\fs20\n")
        case .tex: try out.append("\\documentclass{article}\n\\usepackage[T1]{fontenc}\n\\begin{document}\n{\\ttfamily\\noindent\n")
        }
        try line(header)
        var rowBytes: [UInt8] = []
        rowBytes.reserveCapacity(bpr)
        var rowStart = r.lowerBound
        func emitRow() throws {
            guard !rowBytes.isEmpty else { return }
            var s = addr(options.baseAddress &+ UInt64(rowStart)).padding(toLength: max(digits, 9), withPad: " ", startingAt: 0) + " "
            var hexPart = rowBytes.map(hx).joined(separator: " ")
            let fullHexWidth = bpr * 3 - 1
            hexPart += String(repeating: " ", count: fullHexWidth - hexPart.count)
            s += hexPart + "  "
            s += String(rowBytes.map { options.decode($0) ?? "." })
            try line(s)
            rowStart += Int64(rowBytes.count)
            rowBytes.removeAll(keepingCapacity: true)
        }
        try reader.forEachChunk(in: r, chunkSize: 1 << 16, cancel: cancel) { _, buf in
            for b in buf {
                rowBytes.append(b)
                if rowBytes.count == bpr { try emitRow() }
            }
        }
        try emitRow()
        switch format {
        case .plainText: break
        case .html: try out.append("</pre></body></html>\n")
        case .rtf: try out.append("}\n")
        case .tex: try out.append("}\n\\end{document}\n")
        }
        try out.flush()
    }
}
