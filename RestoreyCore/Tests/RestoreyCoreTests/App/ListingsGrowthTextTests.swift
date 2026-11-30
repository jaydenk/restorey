import Foundation
import Testing

@testable import RestoreyCore

/// The sentences for a backup whose folder listings are unusually large (`ListingsGrowth`), in Australian English.
struct ListingsGrowthTextTests {
    private static let locale = Locale(identifier: "en_AU")

    @Test func theHistoryNoteNamesTheMultipleAndTheUsualSize() {
        // 1.1 GB / 18 MB = 61.1, rounded to the nearest whole number.
        let growth = ListingsGrowth(bytes: 1_100_000_000, usual: 18_000_000)
        #expect(ListingsGrowthText.historyNote(growth, locale: Self.locale)
            == "Folder listings 1.1 GB, about 61 times the usual 18 MB")
    }

    @Test func withoutAUsualSizeTheNoteSaysUnusuallyLarge() {
        let growth = ListingsGrowth(bytes: 1_100_000_000, usual: nil)
        #expect(ListingsGrowthText.historyNote(growth, locale: Self.locale)
            == "Folder listings 1.1 GB, unusually large for this plan")
    }

    /// A usual size of nothing can't be divided by: it reads as no usual size.
    @Test func aUsualSizeOfNothingReadsAsNone() {
        let growth = ListingsGrowth(bytes: 1_100_000_000, usual: 0)
        #expect(ListingsGrowthText.historyNote(growth, locale: Self.locale)
            == "Folder listings 1.1 GB, unusually large for this plan")
        #expect(ListingsGrowthText.alertBody(growth, locale: Self.locale)
            == "This backup stored 1.1 GB of folder listings, unusually large for this plan. History shows the backup.")
    }

    @Test func theMultipleRoundsToTheNearestWholeNumber() {
        #expect(ListingsGrowthText.times(bytes: 1_100_000_000, usual: 18_000_000) == 61)
        #expect(ListingsGrowthText.times(bytes: 150, usual: 100) == 2)
        #expect(ListingsGrowthText.times(bytes: 149, usual: 100) == 1)
    }

    @Test func theAlertBodyNamesTheSizeAndWhereToLook() {
        let with = ListingsGrowth(bytes: 1_100_000_000, usual: 18_000_000)
        #expect(ListingsGrowthText.alertBody(with, locale: Self.locale)
            == "This backup stored 1.1 GB of folder listings, about 61 times the usual 18 MB. History shows the backup.")
        let without = ListingsGrowth(bytes: 1_100_000_000, usual: nil)
        #expect(ListingsGrowthText.alertBody(without, locale: Self.locale)
            == "This backup stored 1.1 GB of folder listings, unusually large for this plan. History shows the backup.")
    }
}
