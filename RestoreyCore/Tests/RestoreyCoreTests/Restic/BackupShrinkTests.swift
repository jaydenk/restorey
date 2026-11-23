import Foundation
import Testing

@testable import RestoreyCore

/// A warning backup that holds less than half of the last complete one is incomplete, not a success with a footnote:
/// restic counts a folder it can't open as one unreadable item, whatever is inside it.
struct BackupShrinkTests {
    private static let locale = Locale(identifier: "en_AU")

    private static func summary(files: Int, bytes: Int) -> BackupSummary {
        BackupSummary(totalFilesProcessed: files, totalBytesProcessed: bytes, snapshotID: "abcd1234")
    }

    private static func record(
        _ outcome: RunOutcome, files: Int, bytes: Int = 1_000_000_000, shrink: BackupShrink? = nil
    ) -> RunRecord {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        return RunRecord(
            id: UUID(), planID: UUID(), operation: .backup, trigger: .scheduled, startedAt: at, endedAt: at,
            outcome: outcome, summary: summary(files: files, bytes: bytes), logFile: "", shrink: shrink)
    }

    // MARK: The rule

    @Test func aWarningAtLessThanHalfTheFilesIsAShrink() {
        let baseline = BackupSize(files: 501, bytes: 2_000_000_000)
        let shrink = BackupShrink.of(
            outcome: .warning(unreadable: 1), summary: Self.summary(files: 1, bytes: 3), baseline: baseline)
        #expect(shrink == BackupShrink(files: 1, previousFiles: 501, bytes: 3, previousBytes: 2_000_000_000))
    }

    @Test(arguments: [(250, false), (251, false), (249, true), (0, true)])
    func exactlyHalfIsNotAShrink(files: Int, shrunk: Bool) {
        let baseline = BackupSize(files: 500, bytes: 10)
        let found = BackupShrink.of(
            outcome: .warning(unreadable: 1), summary: Self.summary(files: files, bytes: 10), baseline: baseline)
        #expect((found != nil) == shrunk)
    }

    /// A folder of a few large files: the count barely moves, the size does.
    @Test func aWarningAtLessThanHalfTheBytesIsAShrink() {
        let baseline = BackupSize(files: 1000, bytes: 50_000_000_000)
        #expect(BackupShrink.of(
            outcome: .warning(unreadable: 1), summary: Self.summary(files: 990, bytes: 9_000_000_000), baseline: baseline) != nil)
        #expect(BackupShrink.of(
            outcome: .warning(unreadable: 1), summary: Self.summary(files: 990, bytes: 40_000_000_000), baseline: baseline) == nil)
    }

    /// A backup that read everything is never flagged, however small: what a person deleted is theirs to delete.
    @Test func onlyAWarningIsEverAShrink() {
        let baseline = BackupSize(files: 100_000, bytes: 50_000_000_000)
        let tiny = Self.summary(files: 1, bytes: 1)
        for outcome in [RunOutcome.success(snapshotID: "a"), .unchanged, .failed(exitCode: 1, reason: "x"), .paused] {
            #expect(BackupShrink.of(outcome: outcome, summary: tiny, baseline: baseline) == nil, "\(outcome)")
        }
        #expect(BackupShrink.of(outcome: .warning(unreadable: 1), summary: tiny, baseline: baseline) != nil)
    }

    @Test func nothingToMeasureAgainstIsNoShrink() {
        let tiny = Self.summary(files: 1, bytes: 1)
        #expect(BackupShrink.of(outcome: .warning(unreadable: 1), summary: tiny, baseline: nil) == nil)
        #expect(BackupShrink.of(outcome: .warning(unreadable: 1), summary: nil, baseline: BackupSize(files: 500, bytes: 5)) == nil)
        // A last backup too small for a halving to mean anything.
        #expect(BackupShrink.of(
            outcome: .warning(unreadable: 1), summary: tiny, baseline: BackupSize(files: 99, bytes: 99_000_000)) == nil)
    }

    @Test func theSentenceNamesBothCounts() {
        let one = BackupShrink(files: 1, previousFiles: 1_320_000, bytes: 1, previousBytes: 2)
        #expect(one.sentence(locale: Self.locale)
            == "Much smaller than the last complete backup: 1 file, down from 1,320,000. A folder may be missing or unreadable")
        let many = BackupShrink(files: 12_000, previousFiles: 30_000, bytes: 1, previousBytes: 2)
        #expect(many.sentence(locale: Self.locale)
            == "Much smaller than the last complete backup: 12,000 files, down from 30,000. A folder may be missing or unreadable")
    }

    // MARK: What it is measured against

    /// The measure is the last *complete* backup: a flagged one never becomes it, so the next run is flagged too, and
    /// a backup that read everything does, however small.
    @Test func aFlaggedBackupNeverBecomesTheMeasure() {
        var history = PlanRunHistory()
        history.record(Self.record(.success(snapshotID: "a"), files: 500))
        #expect(history.completeBackup == BackupSize(files: 500, bytes: 1_000_000_000))

        let shrink = BackupShrink(files: 1, previousFiles: 500, bytes: 1, previousBytes: 1_000_000_000)
        let flagged = Self.record(.warning(unreadable: 1), files: 1, bytes: 1, shrink: shrink)
        history.record(flagged)
        #expect(history.lastBackupRecord == flagged, "it is still the plan's last backup")
        #expect(history.completeBackup == BackupSize(files: 500, bytes: 1_000_000_000))

        // An ordinary warning, and an unchanged backup, are complete enough to measure against.
        history.record(Self.record(.warning(unreadable: 2), files: 480))
        #expect(history.completeBackup?.files == 480)
        history.record(Self.record(.unchanged, files: 470))
        #expect(history.completeBackup?.files == 470)
        // A failure or a skip measures nothing.
        history.record(Self.record(.failed(exitCode: 1, reason: "x"), files: 3))
        #expect(history.completeBackup?.files == 470)
        // The person deleted most of it, and the backup read everything: the new measure.
        history.record(Self.record(.success(snapshotID: "b"), files: 10))
        #expect(history.completeBackup?.files == 10)
    }

    /// State written before the field existed takes the measure from its last backup.
    @Test func olderStateTakesTheMeasureFromItsLastBackup() throws {
        var history = PlanRunHistory()
        history.record(Self.record(.success(snapshotID: "a"), files: 500))
        let encoder = JSONEncoder()
        var object = try #require(try JSONSerialization.jsonObject(with: encoder.encode(history)) as? [String: Any])
        #expect(object["completeBackup"] != nil)
        object["completeBackup"] = nil
        let decoded = try JSONDecoder().decode(PlanRunHistory.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.completeBackup == BackupSize(files: 500, bytes: 1_000_000_000))
    }

    // MARK: Records

    @Test func aRecordsShrinkRoundTripsAndIsOmittedWhenNil() throws {
        let shrink = BackupShrink(files: 1, previousFiles: 501, bytes: 3, previousBytes: 9)
        let flagged = Self.record(.warning(unreadable: 1), files: 1, shrink: shrink)
        let data = try JSONEncoder().encode(flagged)
        #expect(try JSONDecoder().decode(RunRecord.self, from: data) == flagged)
        let plain = try JSONEncoder().encode(Self.record(.warning(unreadable: 1), files: 1))
        #expect(!String(decoding: plain, as: UTF8.self).contains("shrink"))
    }

    @Test func theHeldBackTidysReasonRoundTripsAndReads() throws {
        let reason = SkipReason.forgetHeldBackShrunk(files: 1, previous: 501)
        let data = try JSONEncoder().encode(reason)
        #expect(String(decoding: data, as: UTF8.self).contains(#""type":"forgetHeldBackShrunk""#))
        #expect(try JSONDecoder().decode(SkipReason.self, from: data) == reason)
        #expect(reason.summary
            == "Old snapshots weren’t removed: the last backup is much smaller than the complete one before it (1 file, down from 501).")
        let held = RunRecord(
            id: UUID(), planID: UUID(), operation: .forget(dryRun: false), trigger: .scheduled, startedAt: Date(),
            endedAt: Date(), outcome: .skipped(reason), summary: nil, logFile: "")
        #expect(held.isForgetHeldBack)
        #expect(!reason.isForNetwork && !reason.isForPower)
    }

    // MARK: The check-in ping

    /// "Success" would keep a dead-man's switch quiet about a backup that may hold almost nothing.
    @Test func aShrunkBackupsPingIsAFailureThatSaysSo() {
        let redactor = Redactor(secrets: [], checkInURLs: [])
        let shrink = BackupShrink(files: 1, previousFiles: 501, bytes: 3, previousBytes: 9)
        let flagged = Self.record(.warning(unreadable: 1), files: 1, shrink: shrink)
        #expect(pingAtEnd(record: flagged, logTail: [], redactor: redactor)
            == .fail(body: "incomplete backup\nMuch smaller than the last complete backup: 1 file, down from 501. "
                + "A folder may be missing or unreadable"))
        // An ordinary warning is still a success.
        #expect(pingAtEnd(record: Self.record(.warning(unreadable: 1), files: 500), logTail: [], redactor: redactor) == .success)
        #expect(pingAtEnd(record: Self.record(.paused, files: 0), logTail: [], redactor: redactor) == nil)
    }
}
