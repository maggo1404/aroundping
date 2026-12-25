import Foundation

/// Notices for bundled third-party data, shown on the About screen.
public enum DataNotice {
    /// Source and licence of the vendor table; its licence requires shipping this text.
    public static let vendorData: String = Bundle.module.url(forResource: "about-data", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
}
