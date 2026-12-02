import Foundation

/// "ETL Extended" record format — intentionally **not implemented**.
///
/// HxD lists an "Extended Tektronix"-style ETL export, but no public specification or golden fixture
/// produced by a reference tool was available while this module was written. Guessing the record layout
/// (field widths, checksum algorithm, termination record) would create files that look valid but fail in
/// real tool chains, so Hexomen does not offer it. Supported address-image formats are Intel HEX and
/// Motorola S-record. Implement this only together with a specification and verified sample files.
public enum ETLExtended {
    public static let isSupported = false
    public static let compatibilityNote = """
    ETL Extended is not supported: no public specification or reference sample files were available, \
    and Hexomen does not guess file formats. Use Intel HEX or Motorola S-record instead.
    """
}
