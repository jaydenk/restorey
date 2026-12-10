import Foundation

/// The sentences for a restore from the app (design of 8 Dec 2026), shared by the Restore Files window and the
/// notification the agent posts when one ends.
public enum RestoreText {
    public struct Ending: Sendable, Equatable {
        public var title: String
        public var detail: String?
        /// Nil: it went as asked.
        public var severity: Severity?

        public init(title: String, detail: String?, severity: Severity?) {
            self.title = title
            self.detail = detail
            self.severity = severity
        }
    }

    /// How the restore ended. restic counts folders with files, so the counts are of "items".
    public static func ending(_ report: RestoreReport, locale: Locale) -> Ending {
        let arrived = report.destination.map { "“\(URL(fileURLWithPath: $0).lastPathComponent)” in Downloads" }
        switch report.ending {
        case .restored(let items, _):
            return Ending(title: "Restored \(count(items, locale: locale)) to Downloads", detail: nil, severity: nil)
        case .withFailures(let items, let failed, let more):
            let detail = arrived.map {
                "What arrived is in \($0). A file listed below may be there with the wrong contents."
            }
            return Ending(
                title: "Restored \(count(items, locale: locale)); \(number(failed.count + more, locale: locale)) couldn’t be restored",
                detail: detail, severity: .warning)
        case .nothingThere:
            return Ending(
                title: "Nothing at that path in this backup",
                detail: "Check the path’s spelling and capitals: they must match exactly.", severity: .warning)
        case .cancelled:
            return Ending(title: "Restore cancelled", detail: arrived.map { "What had arrived is in \($0)." }, severity: .warning)
        case .interrupted:
            return Ending(
                title: "The restore was interrupted", detail: arrived.map { "What had arrived is in \($0)." },
                severity: .error)
        case .failed(let sentence, let failedItems):
            // restic stopped part-way: what had arrived is kept, and the items it had already failed are listed.
            guard failedItems != nil, let arrived else {
                return Ending(title: "Restore failed", detail: sentence, severity: .error)
            }
            return Ending(
                title: "Restore failed",
                detail: "\(sentence) What had arrived is in \(arrived). A file listed below may be there with the wrong contents.",
                severity: .error)
        }
    }

    /// "4,646 items", "1 item".
    static func count(_ items: Int, locale: Locale) -> String {
        "\(number(items, locale: locale)) \(items == 1 ? "item" : "items")"
    }

    static func number(_ value: Int, locale: Locale) -> String {
        value.formatted(.number.locale(locale))
    }
}
