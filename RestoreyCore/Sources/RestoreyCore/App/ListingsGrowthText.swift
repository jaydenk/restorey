import Foundation

/// The sentences for a backup whose folder listings are unusually large (`ListingsGrowth`): History's note and the
/// notification's body. Sizes are the app's own (`DisplayFormat.size`).
public enum ListingsGrowthText {
    /// "Folder listings 1.1 GB, about 61 times the usual 18 MB", or "Folder listings 1.1 GB, unusually large for this
    /// plan" when there is no usual size to compare with.
    public static func historyNote(_ growth: ListingsGrowth, locale: Locale) -> String {
        "Folder listings \(size(growth, locale: locale)), \(comparison(growth, locale: locale))"
    }

    /// "This backup stored 1.1 GB of folder listings, about 61 times the usual 18 MB. History shows the backup."
    public static func alertBody(_ growth: ListingsGrowth, locale: Locale) -> String {
        "This backup stored \(size(growth, locale: locale)) of folder listings, \(comparison(growth, locale: locale)). "
            + "History shows the backup."
    }

    /// `bytes` as a multiple of `usual`, rounded to the nearest whole number.
    static func times(bytes: Int64, usual: Int64) -> Int {
        Int((Double(bytes) / Double(usual)).rounded())
    }

    private static func size(_ growth: ListingsGrowth, locale: Locale) -> String {
        DisplayFormat.size(growth.bytes, locale: locale)
    }

    /// A usual size of nothing (a median of 0 is possible) can't be divided by, so it reads as no usual size.
    private static func comparison(_ growth: ListingsGrowth, locale: Locale) -> String {
        guard let usual = growth.usual, usual > 0 else { return "unusually large for this plan" }
        return "about \(times(bytes: growth.bytes, usual: usual)) times the usual \(DisplayFormat.size(usual, locale: locale))"
    }
}
