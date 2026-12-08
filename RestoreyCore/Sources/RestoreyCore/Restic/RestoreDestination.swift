import Foundation

/// The new folder a restore goes into (design of 8 Dec 2026): named for what was restored and when it was backed up,
/// never a name already taken, so a restore replaces nothing.
public enum RestoreDestination {
    /// "Restored FabFilter 7 Dec 2026 at 09.51": the item's name (the plan's for everything) and the backup's local
    /// date and time. A Finder name can't hold `:` and a path part can't hold `/`, so the time is written with a
    /// full stop and either character in the name becomes a hyphen. Short enough to take a suffix.
    public static func name(
        for items: RestoreItems, planName: String, snapshotTime: Date, calendar: Calendar, locale: Locale
    ) -> String {
        let when = DisplayFormat.dateAndTime(snapshotTime, calendar: calendar, locale: locale)
        // One item by its name, everything by the plan's, several by how many.
        let label = items.count > 1 ? "\(items.count) items" : (items.itemName ?? planName)
        var what = label.map { "/:".contains($0) ? "-" : $0 }.reduce(into: "") { $0.append($1) }
        let suffix = " " + when.replacingOccurrences(of: ":", with: ".").replacingOccurrences(of: "/", with: "-")
        // 255 bytes is the most a name can be; the rest is left for " (incomplete) 99".
        while ("Restored " + what + suffix).utf8.count > 220, !what.isEmpty { what.removeLast() }
        return "Restored " + what + suffix
    }

    /// `name` in `directory`, or `name 2`, `name 3` … when that is taken.
    public static func unused(_ name: String, in directory: URL, exists: (URL) -> Bool) -> URL {
        var candidate = directory.appendingPathComponent(name, isDirectory: true)
        var number = 2
        while exists(candidate) {
            candidate = directory.appendingPathComponent("\(name) \(number)", isDirectory: true)
            number += 1
        }
        return candidate
    }

    /// The name a folder is given when its restore didn't bring everything back.
    public static func incomplete(_ url: URL, exists: (URL) -> Bool) -> URL {
        unused(url.lastPathComponent + " (incomplete)", in: url.deletingLastPathComponent(), exists: exists)
    }
}
