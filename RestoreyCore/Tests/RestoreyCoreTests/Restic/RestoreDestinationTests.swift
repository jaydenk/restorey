import Foundation
import Testing
@testable import RestoreyCore

/// The new folder in Downloads a restore goes into (design of 8 Dec 2026).
struct RestoreDestinationTests {
    private static let id = String(repeating: "ab", count: 32)
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Adelaide")!
        return calendar
    }
    private static let locale = Locale(identifier: "en_AU")
    // 7 Dec 2026, 09:51 in Adelaide (UTC+10:30).
    private static let time = Date(timeIntervalSince1970: 1_796_599_260)

    private func name(_ path: String?, plan: String = "Home") -> String {
        RestoreDestination.name(
            for: RestoreSelection(snapshotID: Self.id, path: path)!.items, planName: plan, snapshotTime: Self.time,
            calendar: Self.calendar, locale: Self.locale)
    }

    @Test func anItemsFolderIsNamedForItAndTheBackupsTime() {
        #expect(name("/Users/k/Documents/FabFilter") == "Restored FabFilter 7 Dec 2026 at 09.51")
    }

    @Test func everythingIsNamedForThePlan() {
        #expect(name(nil) == "Restored Home 7 Dec 2026 at 09.51")
    }

    @Test func charactersAFolderNameCannotHoldBecomeHyphens() {
        #expect(name(nil, plan: "A/B: C") == "Restored A-B- C 7 Dec 2026 at 09.51")
        #expect(name("/a/x:y") == "Restored x-y 7 Dec 2026 at 09.51")
    }

    @Test func severalItemsAreNamedByHowMany() {
        let items = RestoreItems(snapshotID: Self.id, sharedFolder: "/a", count: 3, names: ["x", "y", "z"])
        #expect(RestoreDestination.name(
            for: items, planName: "Home", snapshotTime: Self.time, calendar: Self.calendar, locale: Self.locale)
            == "Restored 3 items 7 Dec 2026 at 09.51")
    }

    @Test func aLongNameIsCutShort() {
        let long = String(repeating: "é", count: 300)
        #expect(name("/a/\(long)").utf8.count <= 255)
    }

    @Test func aNameAlreadyTakenGetsANumber() {
        let directory = URL(fileURLWithPath: "/d")
        var taken: Set<String> = []
        let exists: (URL) -> Bool = { taken.contains($0.lastPathComponent) }
        #expect(RestoreDestination.unused("Restored A", in: directory, exists: exists).path == "/d/Restored A")
        taken = ["Restored A"]
        #expect(RestoreDestination.unused("Restored A", in: directory, exists: exists).path == "/d/Restored A 2")
        taken = ["Restored A", "Restored A 2"]
        #expect(RestoreDestination.unused("Restored A", in: directory, exists: exists).path == "/d/Restored A 3")
    }

    @Test func anIncompleteFolderSaysSo() {
        let url = URL(fileURLWithPath: "/d/Restored A")
        #expect(RestoreDestination.incomplete(url, exists: { _ in false }).path == "/d/Restored A (incomplete)")
        #expect(RestoreDestination.incomplete(url, exists: { $0.lastPathComponent == "Restored A (incomplete)" }).path
            == "/d/Restored A (incomplete) 2")
    }
}
