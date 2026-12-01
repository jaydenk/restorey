import Foundation
import Testing
@testable import AgentCore
import RestoreyCore

/// A backup's run log says where its time went (owner, 25 Nov 2026: a backup two hours after the last spent about
/// 30 minutes before its progress showed): when restic finished counting, what it had looked at every five minutes,
/// and how long the whole backup took. Everything comes from restic's own messages and clock.
struct BackupTimelineTests {
    private func status(elapsed: Int?, files: Int = 412_000, bytes: Int = 38_000_000_000, totalFiles: Int = 0,
                        totalBytes: Int = 0) -> ResticMessage {
        .status(BackupStatus(totalFiles: totalFiles, filesDone: files, totalBytes: totalBytes, bytesDone: bytes,
                             secondsElapsed: elapsed))
    }

    @Test func nothingIsWrittenBeforeFiveMinutes() {
        let timeline = BackupTimeline()
        #expect(timeline.lines(for: status(elapsed: 0)).isEmpty)
        #expect(timeline.lines(for: status(elapsed: 299)).isEmpty)
    }

    @Test func aLineEveryFiveMinutesWithWhatWasCountedSoFar() {
        let timeline = BackupTimeline()
        let counting = status(elapsed: 300, totalFiles: 900_000, totalBytes: 300_000_000_000)
        #expect(timeline.lines(for: counting)
            == ["After 5 min: looked at 412000 files (38 GB); counted 900000 files (300 GB) so far"])
        #expect(timeline.lines(for: status(elapsed: 310)).isEmpty)
        #expect(timeline.lines(for: status(elapsed: 601)) == ["After 10 min 1 s: looked at 412000 files (38 GB)"])
    }

    /// restic's status messages come twice a second, but a busy Mac can hold them up: a gap over several intervals
    /// gives one line, at the time restic gives, not one per interval missed.
    @Test func aLongGapGivesOneLine() {
        let timeline = BackupTimeline()
        _ = timeline.lines(for: status(elapsed: 300))
        #expect(timeline.lines(for: status(elapsed: 1250)).count == 1)
        #expect(timeline.lines(for: status(elapsed: 1350)).isEmpty)
        #expect(timeline.lines(for: status(elapsed: 1500)).count == 1)
    }

    @Test func theCountsEndIsWrittenWithRestics() {
        let timeline = BackupTimeline()
        var item = VerboseItem(action: "scan_finished", item: "", dataSizeInRepo: 0)
        item.scan = ScanTotals(seconds: 1450.4, files: 1_665_374, bytes: 412_000_000_000)
        #expect(timeline.lines(for: .verboseStatus(item))
            == ["restic finished counting after 24 min 10 s: 1665374 files (412 GB)"])
    }

    @Test func otherMessagesWriteNothing() {
        let timeline = BackupTimeline()
        #expect(timeline.lines(for: status(elapsed: nil)).isEmpty)
        #expect(timeline.lines(for: .verboseStatus(VerboseItem(action: "new", item: "/a", dataSizeInRepo: 5))).isEmpty)
        #expect(timeline.lines(for: .verboseStatus(nil)).isEmpty)
        #expect(timeline.lines(for: .unparseable("x")).isEmpty)
    }

    @Test(arguments: [
        (0.4, "0 s"), (45, "45 s"), (300, "5 min"), (1450, "24 min 10 s"), (3725, "1 h 2 min 5 s"), (7200, "2 h"),
        (3605, "1 h 5 s"),
    ] as [(Double, String)])
    func elapsedTimesKeepTheirSeconds(seconds: Double, text: String) {
        #expect(BackupTimeline.elapsed(seconds) == text)
    }

    @Test func theSummarySaysHowLongTheBackupTook() {
        var summary = BackupSummary(filesNew: 1, filesChanged: 2, filesUnmodified: 3, dataAdded: 4, snapshotID: "abc")
        summary.totalDuration = 1939.2
        #expect(StepLog.text(for: .summary(summary))
            == "Summary: 1 new, 2 changed and 3 unchanged files, 4 bytes added, snapshot abc, took 32 min 19 s")
        summary.totalDuration = 0
        #expect(StepLog.text(for: .summary(summary))
            == "Summary: 1 new, 2 changed and 3 unchanged files, 4 bytes added, snapshot abc")
    }

    /// What restic used, for the line after the summary: processor time to the second, disk reads and writes as sizes.
    @Test func theUsageLineSaysWhatResticUsed() {
        let used = ProcessUsage(
            userSeconds: 598.7, systemSeconds: 125.2, diskBytesRead: 4_200_000_000, diskBytesWritten: 12_000_000,
            processStart: 1)
        #expect(BackupTimeline.usageLine(.init(usage: used, complete: true))
            == "restic used 12 min 3 s of processor time (9 min 58 s user, 2 min 5 s system), "
                + "read 4.2 GB from disk and wrote 12 MB")
    }

    /// When restic exited before its summary could be read, the last reading is from earlier: a lower bound, never
    /// passed off as the whole.
    @Test func aReadingFromBeforeTheSummaryIsALowerBound() {
        let used = ProcessUsage(
            userSeconds: 598.7, systemSeconds: 125.2, diskBytesRead: 4_200_000_000, diskBytesWritten: 12_000_000,
            processStart: 1)
        #expect(BackupTimeline.usageLine(.init(usage: used, complete: false))
            == "restic used at least 12 min 3 s of processor time (9 min 58 s user, 2 min 5 s system), "
                + "read at least 4.2 GB from disk and wrote at least 12 MB: it exited before its last reading")
    }

    /// No reading but the one at start-up: no figure, rather than a 0 that looks measured.
    @Test func noReadingSaysSo() {
        #expect(BackupTimeline.usageLine(nil)
            == "What restic used wasn’t measured: it exited before it could be read")
    }
}
