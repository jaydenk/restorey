import Foundation
import Testing
@testable import RestoreyCore

/// The sentences for how a restore ended (design of 8 Dec 2026), shared by the window and the notification.
struct RestoreTextTests {
    private static let locale = Locale(identifier: "en_AU")
    private static let selection = RestoreSelection(snapshotID: String(repeating: "ab", count: 32), path: "/a/b")!

    private func text(_ ending: RestoreEnding, destination: String? = "/Users/k/Downloads/Restored b") -> RestoreText.Ending {
        RestoreText.ending(
            RestoreReport(
                items: Self.selection.items, snapshotTime: Date(timeIntervalSince1970: 0), destination: destination,
                startedAt: Date(timeIntervalSince1970: 0), endedAt: Date(timeIntervalSince1970: 1), ending: ending),
            locale: Self.locale)
    }

    @Test func restored() {
        #expect(text(.restored(items: 4646, bytes: 1)) == .init(title: "Restored 4,646 items to Downloads", detail: nil, severity: nil))
        #expect(text(.restored(items: 1, bytes: 1)).title == "Restored 1 item to Downloads")
    }

    @Test func withFailures() {
        let failed = [RestoreFailedItem(path: "/a", message: "m")]
        #expect(text(.withFailures(items: 4634, failed: failed, more: 11)) == .init(
            title: "Restored 4,634 items; 12 couldn’t be restored",
            detail: "What arrived is in “Restored b” in Downloads. A file listed below may be there with the wrong contents.",
            severity: .warning))
        #expect(text(.withFailures(items: 0, failed: failed, more: 0)).title == "Restored 0 items; 1 couldn’t be restored")
    }

    @Test func nothingThere() {
        #expect(text(.nothingThere, destination: nil) == .init(
            title: "Nothing at that path in this backup",
            detail: "Check the path’s spelling and capitals: they must match exactly.", severity: .warning))
    }

    @Test func cancelledAndInterruptedSayWhereWhatArrivedIs() {
        #expect(text(.cancelled) == .init(
            title: "Restore cancelled", detail: "What had arrived is in “Restored b” in Downloads.", severity: .warning))
        #expect(text(.cancelled, destination: nil) == .init(title: "Restore cancelled", detail: nil, severity: .warning))
        #expect(text(.interrupted) == .init(
            title: "The restore was interrupted", detail: "What had arrived is in “Restored b” in Downloads.",
            severity: .error))
    }

    /// restic stopped part-way after some items failed: a failure, saying where what arrived is, with the items listed.
    @Test func failedPartWayAfterItemsFailed() {
        let items = RestoreFailedItems(items: [RestoreFailedItem(path: "/a", message: "m")], more: 2)
        let ending = RestoreEnding.failed("Restorey couldn’t restore: unable to load index.", failedItems: items)
        #expect(text(ending) == .init(
            title: "Restore failed",
            detail: "Restorey couldn’t restore: unable to load index. What had arrived is in “Restored b” in Downloads. "
                + "A file listed below may be there with the wrong contents.",
            severity: .error))
        #expect(ending.failedItems == items)
        #expect(RestoreEnding.withFailures(items: 1, failed: items.items, more: 2).failedItems == items)
        #expect(RestoreEnding.failed("x").failedItems == nil)
    }

    @Test func failed() {
        #expect(text(.failed("Restorey couldn’t restore: the repository password is wrong."), destination: nil) == .init(
            title: "Restore failed", detail: "Restorey couldn’t restore: the repository password is wrong.", severity: .error))
    }
}
