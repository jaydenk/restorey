import Foundation
import Testing
@testable import AgentCore
import RestoreyCore

/// `restic snapshots --json` read for the Restore Files list: each snapshot's ID, time and folders, classed by who made
/// it, and nothing let through that couldn't safely go into a pasted command.
struct SnapshotListingTests {
    private static let planID = UUID(uuidString: "6F1C2E1A-0000-4000-8000-000000000001")!
    private static let adoptedAt = Date(timeIntervalSince1970: 1_790_000_000)

    private static func plan(adoptedAt: Date? = adoptedAt) -> Plan {
        var plan = Plan.newHotPlan(
            name: "Home", repository: .raw(repository: "/Volumes/Disk/repo", environmentNames: []),
            origin: adoptedAt == nil ? .created : .adopted, hostLabel: "pepper", sources: ["/Users/me"], exclusions: [],
            now: Date(timeIntervalSince1970: 1_800_000_000))
        plan.id = planID
        plan.adoptedAt = adoptedAt
        return plan
    }

    private static func id(_ character: Character) -> String { String(repeating: character, count: 64) }

    private static func time(_ seconds: TimeInterval) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date(timeIntervalSince1970: seconds))
    }

    private static func snapshot(_ id: String, time: String, tags: [String]? = nil, paths: [String] = ["/Users/me"]) -> String {
        var fields = [
            "\"id\":\"\(id)\"", "\"short_id\":\"\(id.prefix(8))\"", "\"time\":\"\(time)\"", "\"hostname\":\"pepper\"",
            "\"paths\":[\(paths.map { "\"\($0)\"" }.joined(separator: ","))]",
        ]
        if let tags { fields.append("\"tags\":[\(tags.map { "\"\($0)\"" }.joined(separator: ","))]") }
        return "{\(fields.joined(separator: ","))}"
    }

    private static func line(_ snapshots: [String]) -> String { "[\(snapshots.joined(separator: ","))]" }

    @Test func entriesAreNewestFirstWithTheirOrigin() throws {
        let before = Self.adoptedAt.timeIntervalSince1970 - 3600, after = Self.adoptedAt.timeIntervalSince1970 + 3600
        let line = Self.line([
            Self.snapshot(Self.id("a"), time: Self.time(before)),
            Self.snapshot(Self.id("b"), time: Self.time(after + 30), tags: ["restorey:\(Self.planID.uuidString)", "mine"]),
            Self.snapshot(Self.id("c"), time: Self.time(after + 20), tags: ["restorey:6F1C2E1A-0000-4000-8000-000000000002"]),
            Self.snapshot(Self.id("d"), time: Self.time(after + 10), paths: ["/Users/me", "/Volumes/Photos"]),
        ])
        let (entries, dropped) = try SnapshotListing.entries(from: line, plan: Self.plan())
        #expect(dropped == 0)
        #expect(entries.map(\.id) == [Self.id("b"), Self.id("c"), Self.id("d"), Self.id("a")])
        #expect(entries.map(\.origin) == [.thisPlan, .other, .other, .beforeThisPlan])
        #expect(entries[0].time == Date(timeIntervalSince1970: after + 30))
        #expect(entries[2].paths == ["/Users/me", "/Volumes/Photos"])
    }

    /// The backup's own count of files and folders, from its summary; absent from an older snapshot without one.
    @Test func theItemCountIsTheSummarysFilesAndFolders() throws {
        let counted = Self.snapshot(Self.id("a"), time: Self.time(1_800_000_100)).dropLast()
            + #","summary":{"total_files_processed":10,"dirs_new":2,"dirs_changed":1,"dirs_unmodified":4,"files_new":10}}"#
        let line = Self.line([String(counted), Self.snapshot(Self.id("b"), time: Self.time(1_800_000_000))])
        let (entries, _) = try SnapshotListing.entries(from: line, plan: Self.plan())
        #expect(entries.map(\.itemCount) == [17, nil])
    }

    /// Exactly at the adoption is still before the plan; another tool's tag isn't a Restorey tag.
    @Test func beforeThisPlanIsNoLaterThanTheAdoptionAndHasNoRestoreyTag() throws {
        let at = Self.adoptedAt.timeIntervalSince1970
        let line = Self.line([
            Self.snapshot(Self.id("a"), time: Self.time(at), tags: ["nightly"]),
            Self.snapshot(Self.id("b"), time: Self.time(at - 10), tags: ["restorey:6F1C2E1A-0000-4000-8000-000000000002"]),
        ])
        let entries = try SnapshotListing.entries(from: line, plan: Self.plan()).entries
        #expect(entries.map(\.origin) == [.beforeThisPlan, .other])
    }

    @Test func anUntaggedSnapshotOfAPlanThatAdoptedNothingIsOther() throws {
        let line = Self.line([Self.snapshot(Self.id("a"), time: Self.time(1_780_000_000))])
        let entries = try SnapshotListing.entries(from: line, plan: Self.plan(adoptedAt: nil)).entries
        #expect(entries.map(\.origin) == [.other])
    }

    @Test func invalidIDsAndTimesAreDroppedAndCounted() throws {
        let now = Self.time(1_795_000_000)
        let line = Self.line([
            Self.snapshot(Self.id("A"), time: now),
            Self.snapshot("abcd1234", time: now),
            Self.snapshot(String(repeating: "a", count: 63) + "'", time: now),
            Self.snapshot(Self.id("a"), time: "yesterday"),
        ])
        let (entries, dropped) = try SnapshotListing.entries(from: line, plan: Self.plan())
        #expect(entries.isEmpty)
        #expect(dropped == 4)
    }

    /// One snapshot without a time doesn't cost the person the whole list: it is left out and counted.
    @Test func aSnapshotWithNoTimeIsDroppedAndTheRestListed() throws {
        let line = """
            [{"id":"\(Self.id("a"))","hostname":"pepper","paths":["/Users/me"]},\
            \(Self.snapshot(Self.id("b"), time: Self.time(1_795_000_000)))]
            """
        let (entries, dropped) = try SnapshotListing.entries(from: line, plan: Self.plan())
        #expect(entries.map(\.id) == [Self.id("b")])
        #expect(dropped == 1)
    }

    @Test func nineFractionalDigitsAndAnOffsetParse() throws {
        let line = Self.line([Self.snapshot(Self.id("a"), time: "2026-11-11T03:11:48.216226123+10:30")])
        let entry = try #require(try SnapshotListing.entries(from: line, plan: Self.plan()).entries.first)
        #expect(abs(entry.time.timeIntervalSince1970 - 1_794_328_908.216) < 0.001)
    }

    @Test func anEmptyListingIsEmpty() throws {
        let (entries, dropped) = try SnapshotListing.entries(from: "[]", plan: Self.plan())
        #expect(entries.isEmpty)
        #expect(dropped == 0)
    }

    @Test func textThatIsNotAListingThrows() {
        #expect(throws: (any Error).self) { try SnapshotListing.entries(from: "Fatal: nope", plan: Self.plan()) }
    }

    /// Adoption reads the same listing; the fields added for the list change nothing it reports, and a listing
    /// without them (an older fixture) still reads.
    @Test func theAdoptReportIsUnchangedByTheNewFields() throws {
        let with = Self.line([
            Self.snapshot(Self.id("a"), time: Self.time(1_780_000_000), tags: ["x"], paths: ["/old"]),
            Self.snapshot(Self.id("b"), time: Self.time(1_780_000_100), paths: ["/Users/me"]),
        ])
        let without = """
            [{"time":"\(Self.time(1_780_000_000))","hostname":"pepper","paths":["/old"]},\
            {"time":"\(Self.time(1_780_000_100))","hostname":"pepper","paths":["/Users/me"]}]
            """
        let expected = AdoptReport(hosts: ["pepper"], latestPathsForHost: ["/Users/me"], snapshotCount: 2)
        #expect(try SnapshotListing.report(from: with, hostLabel: "pepper") == expected)
        #expect(try SnapshotListing.report(from: without, hostLabel: "pepper") == expected)
    }
}
