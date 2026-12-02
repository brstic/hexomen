import Foundation

/// Deterministic proleptic-Gregorian calendar arithmetic (no Foundation calendars, locales
/// or time zones are involved, so output is identical on every machine).
enum CivilTime {
    struct DateTime: Equatable {
        var year: Int64, month: Int, day: Int, hour: Int, minute: Int, second: Int
        /// Sub-second part as a fixed-point fraction of `fractionDigits` digits.
        var fraction: Int64 = 0
        var fractionDigits: Int = 0
    }

    /// Days since 1970-01-01 for a civil date (Howard Hinnant's algorithm).
    static func daysFromCivil(_ y0: Int64, _ m: Int, _ d: Int) -> Int64 {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = Int64(m > 2 ? m - 3 : m + 9)
        let doy = (153 * mp + 2) / 5 + Int64(d) - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    static func civilFromDays(_ z0: Int64) -> (Int64, Int, Int) {
        let z = z0 + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = Int(doy - (153 * mp + 2) / 5 + 1)
        let m = Int(mp < 10 ? mp + 3 : mp - 9)
        return (m <= 2 ? y + 1 : y, m, d)
    }

    static func isLeap(_ y: Int64) -> Bool { (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 }

    static func daysInMonth(_ y: Int64, _ m: Int) -> Int {
        switch m {
        case 2: return isLeap(y) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// Seconds since the Unix epoch for 0001-01-01 00:00:00 and 9999-12-31 23:59:59.
    static let minDisplayableSeconds: Int64 = -62_135_596_800
    static let maxDisplayableSeconds: Int64 = 253_402_300_799

    /// Splits Unix seconds into civil fields. Returns nil outside years 1–9999.
    static func split(unixSeconds s: Int64) -> DateTime? {
        guard s >= minDisplayableSeconds, s <= maxDisplayableSeconds else { return nil }
        let days = s >= 0 ? s / 86400 : (s - 86399) / 86400
        let secs = Int(s - days * 86400)
        let (y, m, d) = civilFromDays(days)
        return DateTime(year: y, month: m, day: d, hour: secs / 3600, minute: secs / 60 % 60, second: secs % 60)
    }

    static func pad(_ v: Int64, _ n: Int) -> String {
        let s = String(v)
        return s.count >= n ? s : String(repeating: "0", count: n - s.count) + s
    }

    static func formatDate(_ t: DateTime) -> String {
        "\(pad(t.year, 4))-\(pad(Int64(t.month), 2))-\(pad(Int64(t.day), 2))"
    }

    static func formatTime(_ t: DateTime) -> String {
        var s = "\(pad(Int64(t.hour), 2)):\(pad(Int64(t.minute), 2)):\(pad(Int64(t.second), 2))"
        if t.fractionDigits > 0 { s += "." + pad(t.fraction, t.fractionDigits) }
        return s
    }

    static func format(_ t: DateTime) -> String { formatDate(t) + " " + formatTime(t) }

    static func isValid(_ t: DateTime) -> Bool {
        t.year >= 1 && t.year <= 9999 && (1...12).contains(t.month) && t.day >= 1 && t.day <= daysInMonth(t.year, t.month)
            && (0...23).contains(t.hour) && (0...59).contains(t.minute) && (0...59).contains(t.second)
    }

    static func unixSeconds(_ t: DateTime) -> Int64 {
        daysFromCivil(t.year, t.month, t.day) * 86400 + Int64(t.hour * 3600 + t.minute * 60 + t.second)
    }

    // MARK: Parsing

    /// Parses `yyyy-MM-dd`, `HH:mm:ss[.f…]`, or `yyyy-MM-dd HH:mm:ss[.f…]` (also with `T`),
    /// with an optional trailing ` UTC` / `Z` when `allowUTCSuffix` is set. Fraction digits
    /// are returned as written (at most `maxFractionDigits`).
    enum Shape { case date, time, dateTime }

    static func parse(_ text: String, shape: Shape, maxFractionDigits: Int, allowUTCSuffix: Bool) -> Result<DateTime, ConverterError> {
        var s = InspectorUtil.trimmed(text)
        if allowUTCSuffix {
            if s.uppercased().hasSuffix("UTC") { s = InspectorUtil.trimmed(String(s.dropLast(3))) }
            else if s.uppercased().hasSuffix("Z") { s = String(s.dropLast()) }
        }
        let expected: String
        switch shape {
        case .date: expected = "yyyy-MM-dd"
        case .time: expected = "HH:mm:ss"
        case .dateTime: expected = "yyyy-MM-dd HH:mm:ss"
        }
        let fail = ConverterError("Expected \(expected)\(maxFractionDigits > 0 ? "[.fraction]" : "")\(allowUTCSuffix ? " (UTC)" : "").")
        var t = DateTime(year: 1980, month: 1, day: 1, hour: 0, minute: 0, second: 0)
        var datePart: Substring? = nil
        var timePart: Substring? = nil
        switch shape {
        case .date: datePart = Substring(s)
        case .time: timePart = Substring(s)
        case .dateTime:
            guard let sep = s.firstIndex(where: { $0 == " " || $0 == "T" || $0 == "t" }) else { return .failure(fail) }
            datePart = s[..<sep]
            timePart = Substring(s[s.index(after: sep)...].trimmingCharacters(in: .whitespaces))
        }
        func number(_ x: Substring, digits: ClosedRange<Int>) -> Int64? {
            guard digits.contains(x.count), x.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int64(x)
        }
        if let d = datePart {
            let parts = d.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3, let y = number(parts[0], digits: 4...4), let m = number(parts[1], digits: 1...2),
                  let dd = number(parts[2], digits: 1...2) else { return .failure(fail) }
            t.year = y; t.month = Int(m); t.day = Int(dd)
        }
        if let tp = timePart {
            var main = tp
            if let dot = tp.firstIndex(of: ".") {
                main = tp[..<dot]
                let frac = tp[tp.index(after: dot)...]
                guard maxFractionDigits > 0 else { return .failure(ConverterError("Fractional seconds are not supported by this type.")) }
                guard let f = number(frac, digits: 1...maxFractionDigits) else { return .failure(fail) }
                t.fraction = f; t.fractionDigits = frac.count
            }
            let parts = main.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 3, let h = number(parts[0], digits: 1...2), let mi = number(parts[1], digits: 1...2),
                  let se = number(parts[2], digits: 1...2) else { return .failure(fail) }
            t.hour = Int(h); t.minute = Int(mi); t.second = Int(se)
        }
        guard isValid(t) else { return .failure(ConverterError("“\(InspectorUtil.trimmed(text))” is not a valid date/time.")) }
        return .success(t)
    }
}

// MARK: - DOS (FAT) date/time

/// MS-DOS / FAT date/time fields.
///
/// These values carry no time zone: FAT stores the *local wall-clock time* of whatever
/// machine wrote them. They are therefore displayed and parsed without a zone suffix and
/// are never converted. Resolution is 2 seconds; years 1980–2107.
enum DOSFields {
    static func date(_ v: UInt16) -> CivilTime.DateTime {
        CivilTime.DateTime(year: 1980 + Int64(v >> 9), month: Int(v >> 5 & 0x0F), day: Int(v & 0x1F), hour: 0, minute: 0, second: 0)
    }
    static func time(_ v: UInt16) -> (Int, Int, Int) { (Int(v >> 11), Int(v >> 5 & 0x3F), Int(v & 0x1F) * 2) }

    static func validateDate(_ t: CivilTime.DateTime) -> String? {
        guard (1...12).contains(t.month) else { return "Invalid DOS date: month \(t.month)" }
        guard t.day >= 1, t.day <= CivilTime.daysInMonth(t.year, t.month) else { return "Invalid DOS date: day \(t.day) of \(CivilTime.pad(t.year, 4))-\(CivilTime.pad(Int64(t.month), 2))" }
        return nil
    }
    static func validateTime(_ h: Int, _ m: Int, _ s: Int) -> String? {
        guard h < 24 else { return "Invalid DOS time: hour \(h)" }
        guard m < 60 else { return "Invalid DOS time: minute \(m)" }
        guard s < 60 else { return "Invalid DOS time: second \(s)" }
        return nil
    }

    static func encodeDate(_ t: CivilTime.DateTime) -> Result<UInt16, ConverterError> {
        guard (1980...2107).contains(t.year) else { return .failure(ConverterError("DOS dates cover years 1980–2107.")) }
        return .success(UInt16(t.year - 1980) << 9 | UInt16(t.month) << 5 | UInt16(t.day))
    }
    static func encodeTime(_ t: CivilTime.DateTime) -> Result<UInt16, ConverterError> {
        guard t.fractionDigits == 0 else { return .failure(ConverterError("DOS times have no fractional seconds.")) }
        guard t.second % 2 == 0 else { return .failure(ConverterError("DOS times have 2-second resolution; enter an even number of seconds.")) }
        return .success(UInt16(t.hour) << 11 | UInt16(t.minute) << 5 | UInt16(t.second / 2))
    }
}

/// 16-bit MS-DOS date (`yyyy-MM-dd`, local, no time zone). Bits: 15–9 year−1980, 8–5 month, 4–0 day.
public struct DOSDateConverter: DataConverter {
    public init() {}
    public var identifier: String { "dosdate" }
    public var displayName: String { "DOS date" }
    public var maxBytes: Int { 2 }
    public var usesByteOrder: Bool { true }
    public var isEditable: Bool { true }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard bytes.count >= 2 else { return .insufficientBytes(needed: 2) }
        let t = DOSFields.date(UInt16(InspectorUtil.unsigned(bytes[0..<2], options.byteOrder)))
        if let e = DOSFields.validateDate(t) { return .invalid(e) }
        return .value(CivilTime.formatDate(t), width: 2)
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        CivilTime.parse(text, shape: .date, maxFractionDigits: 0, allowUTCSuffix: false)
            .flatMap(DOSFields.encodeDate)
            .map { InspectorUtil.bytes(of: UInt64($0), width: 2, options.byteOrder) }
    }
}

/// 16-bit MS-DOS time (`HH:mm:ss`, local, no time zone). Bits: 15–11 hour, 10–5 minute, 4–0 second/2.
public struct DOSTimeConverter: DataConverter {
    public init() {}
    public var identifier: String { "dostime" }
    public var displayName: String { "DOS time" }
    public var maxBytes: Int { 2 }
    public var usesByteOrder: Bool { true }
    public var isEditable: Bool { true }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard bytes.count >= 2 else { return .insufficientBytes(needed: 2) }
        let (h, m, s) = DOSFields.time(UInt16(InspectorUtil.unsigned(bytes[0..<2], options.byteOrder)))
        if let e = DOSFields.validateTime(h, m, s) { return .invalid(e) }
        return .value(CivilTime.formatTime(.init(year: 1980, month: 1, day: 1, hour: h, minute: m, second: s)), width: 2)
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        CivilTime.parse(text, shape: .time, maxFractionDigits: 0, allowUTCSuffix: false)
            .flatMap(DOSFields.encodeTime)
            .map { InspectorUtil.bytes(of: UInt64($0), width: 2, options.byteOrder) }
    }
}

/// 32-bit MS-DOS date+time (`yyyy-MM-dd HH:mm:ss`, local, no time zone): date in the high
/// 16 bits, time in the low 16 bits (the layout of FAT directory entries and ZIP headers
/// when read as a little-endian UInt32).
public struct DOSDateTimeConverter: DataConverter {
    public init() {}
    public var identifier: String { "dosdatetime" }
    public var displayName: String { "DOS date+time" }
    public var maxBytes: Int { 4 }
    public var usesByteOrder: Bool { true }
    public var isEditable: Bool { true }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard bytes.count >= 4 else { return .insufficientBytes(needed: 4) }
        let v = UInt32(InspectorUtil.unsigned(bytes[0..<4], options.byteOrder))
        var t = DOSFields.date(UInt16(v >> 16))
        if let e = DOSFields.validateDate(t) { return .invalid(e) }
        let (h, m, s) = DOSFields.time(UInt16(v & 0xFFFF))
        if let e = DOSFields.validateTime(h, m, s) { return .invalid(e) }
        t.hour = h; t.minute = m; t.second = s
        return .value(CivilTime.format(t), width: 4)
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        CivilTime.parse(text, shape: .dateTime, maxFractionDigits: 0, allowUTCSuffix: false).flatMap { t in
            DOSFields.encodeDate(t).flatMap { d in
                DOSFields.encodeTime(t).map { tm in InspectorUtil.bytes(of: UInt64(d) << 16 | UInt64(tm), width: 4, options.byteOrder) }
            }
        }
    }
}

// MARK: - Absolute (UTC) timestamps

/// Unix time: signed seconds since 1970-01-01 00:00:00 UTC, 32- or 64-bit.
/// Displayed as `yyyy-MM-dd HH:mm:ss UTC`; 64-bit values outside years 1–9999 are invalid.
/// Input: `yyyy-MM-dd HH:mm:ss` interpreted as UTC (an optional ` UTC` suffix is accepted).
public struct UnixTimeConverter: DataConverter {
    public let width: Int
    public init(width: Int) {
        precondition(width == 4 || width == 8)
        self.width = width
    }
    public var identifier: String { "unixtime\(width * 8)" }
    public var displayName: String { "Unix time\(width * 8)" }
    public var maxBytes: Int { width }
    public var usesByteOrder: Bool { true }
    public var isEditable: Bool { true }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard bytes.count >= width else { return .insufficientBytes(needed: width) }
        let raw = InspectorUtil.unsigned(bytes[0..<width], options.byteOrder)
        let secs = width == 4 ? Int64(Int32(truncatingIfNeeded: raw)) : Int64(bitPattern: raw)
        guard let t = CivilTime.split(unixSeconds: secs) else { return .invalid("Out of range (\(secs) s)") }
        return .value(CivilTime.format(t) + " UTC", width: width)
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        CivilTime.parse(text, shape: .dateTime, maxFractionDigits: 0, allowUTCSuffix: true).flatMap { t in
            let s = CivilTime.unixSeconds(t)
            if width == 4 && (s < Int64(Int32.min) || s > Int64(Int32.max)) {
                return .failure(ConverterError("Out of range for 32-bit Unix time (1901-12-13 20:45:52 to 2038-01-19 03:14:07 UTC)."))
            }
            return .success(InspectorUtil.bytes(of: UInt64(bitPattern: s), width: width, options.byteOrder))
        }
    }
}

/// Windows FILETIME: unsigned 64-bit count of 100 ns intervals since 1601-01-01 00:00:00 UTC.
/// Displayed as `yyyy-MM-dd HH:mm:ss[.fffffff] UTC` (fraction only when non-zero).
/// Input: the same form; up to 7 fraction digits; optional ` UTC` suffix.
public struct FileTimeConverter: DataConverter {
    public init() {}
    static let epochOffsetSeconds: Int64 = 11_644_473_600   // 1601-01-01 → 1970-01-01
    static let ticksPerSecond: UInt64 = 10_000_000

    public var identifier: String { "filetime" }
    public var displayName: String { "FILETIME" }
    public var maxBytes: Int { 8 }
    public var usesByteOrder: Bool { true }
    public var isEditable: Bool { true }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard bytes.count >= 8 else { return .insufficientBytes(needed: 8) }
        let ticks = InspectorUtil.unsigned(bytes[0..<8], options.byteOrder)
        let secs = Int64(ticks / Self.ticksPerSecond) - Self.epochOffsetSeconds
        guard var t = CivilTime.split(unixSeconds: secs) else { return .invalid("Out of range (after year 9999)") }
        let frac = ticks % Self.ticksPerSecond
        if frac != 0 { t.fraction = Int64(frac); t.fractionDigits = 7 }
        return .value(CivilTime.format(t) + " UTC", width: 8)
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        CivilTime.parse(text, shape: .dateTime, maxFractionDigits: 7, allowUTCSuffix: true).flatMap { t in
            let secs = CivilTime.unixSeconds(t) + Self.epochOffsetSeconds
            guard secs >= 0 else { return .failure(ConverterError("FILETIME cannot represent dates before 1601-01-01.")) }
            var frac = UInt64(t.fraction)
            for _ in t.fractionDigits..<7 { frac *= 10 }
            let ticks = UInt64(secs) * Self.ticksPerSecond + frac
            return .success(InspectorUtil.bytes(of: ticks, width: 8, options.byteOrder))
        }
    }
}

/// OLE Automation date (`VT_DATE`, Excel/COM `DATE`): a Float64 count of days since
/// 1899-12-30 00:00. The integer part is the day and the *absolute value* of the fractional
/// part is the time of day, so negative values are not monotonic: −1.25 is 1899-12-29 06:00,
/// not 1899-12-28 18:00. Like DOS times it has no time zone (local wall time) and is shown
/// without a suffix. Valid range −657435.0 (0100-01-01) … 2958465.99999999 (9999-12-31).
/// Shown to millisecond precision when the fraction is not whole seconds. Read-only.
public struct OLEDateConverter: DataConverter {
    public init() {}
    public var identifier: String { "oledate" }
    public var displayName: String { "OLE date" }
    public var maxBytes: Int { 8 }
    public var usesByteOrder: Bool { true }
    public var isEditable: Bool { false }

    static let epochDays = CivilTime.daysFromCivil(1899, 12, 30)

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard bytes.count >= 8 else { return .insufficientBytes(needed: 8) }
        let d = Double(bitPattern: InspectorUtil.unsigned(bytes[0..<8], options.byteOrder))
        guard d.isFinite else { return .invalid("Not a finite number") }
        guard d >= -657_435.0, d < 2_958_466.0 else { return .invalid("Out of range (\(d))") }
        let whole = d.rounded(.towardZero)
        var day = Int64(whole) + Self.epochDays
        var ms = Int64((abs(d - whole) * 86_400_000).rounded())
        if ms >= 86_400_000 { ms -= 86_400_000; day += 1 }
        let (y, m, dd) = CivilTime.civilFromDays(day)
        let secs = Int(ms / 1000)
        var t = CivilTime.DateTime(year: y, month: m, day: dd, hour: secs / 3600, minute: secs / 60 % 60, second: secs % 60)
        if ms % 1000 != 0 { t.fraction = ms % 1000; t.fractionDigits = 3 }
        guard t.year <= 9999 else { return .invalid("Out of range (\(d))") }
        return .value(CivilTime.format(t), width: 8)
    }
}
