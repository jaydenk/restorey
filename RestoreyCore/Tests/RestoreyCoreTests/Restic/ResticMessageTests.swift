import Foundation
import Testing
@testable import RestoreyCore

struct ResticMessageTests {
    private func messages(_ fixture: String) throws -> [ResticMessage] {
        try Fixtures.lines(fixture).map(ResticMessageParser.parse)
    }

    @Test func parsesStatusFromFixture() throws {
        let all = try messages("backup-progress.ndjson")
        let statuses = all.compactMap { message -> BackupStatus? in
            if case .status(let s) = message { return s }
            return nil
        }
        #expect(statuses.count >= 3)
        let last = try #require(statuses.last)
        // Real restic never prints a final status at 1.0: the summary is the completion signal.
        #expect(last.percentDone > 0.9 && last.percentDone <= 1)
        #expect(last.totalFiles == 30)
        #expect(last.filesDone == 28)
        #expect(last.totalBytes == 1_200_000_000)
        #expect(last.bytesDone == 1_185_276_558)
        #expect(last.currentFiles == ["/fixture/src/f8.bin", "/fixture/src/f9.bin"])
        #expect(last.errorCount == 0)
        // seconds_remaining is absent from the last status.
        #expect(last.secondsRemaining == nil)
        #expect(statuses.first?.secondsRemaining == 1)
    }

    @Test func parsesSummaryWithSnapshotID() throws {
        let all = try messages("backup-progress.ndjson")
        guard case .summary(let s)? = all.last else {
            Issue.record("last line is not a summary: \(String(describing: all.last))")
            return
        }
        #expect(s.snapshotID == "c6a2e5efd5c15e162dabcb31c2ca53d3a2315d1e5a024ff87e9f0d726b1a1fe6")
        #expect(s.filesNew == 30)
        #expect(s.filesChanged == 0)
        #expect(s.filesUnmodified == 0)
        #expect(s.dataAdded == 1_200_068_348)
        #expect(s.dataAddedPacked == 1_200_128_251)
        #expect(s.totalFilesProcessed == 30)
        #expect(s.totalBytesProcessed == 1_200_000_000)
        #expect(abs(s.totalDuration - 3.350771417) < 1e-9)
        // "2026-11-10T18:33:42.939137+10:30" is 08:03:42.939137 UTC.
        let start = try #require(s.backupStart)
        #expect(abs(start.timeIntervalSince1970 - utc(2026, 11, 10, 8, 3, 42.939137)) < 1e-3)
        let end = try #require(s.backupEnd)
        #expect(abs(end.timeIntervalSince1970 - utc(2026, 11, 10, 8, 3, 46.289919)) < 1e-3)
    }

    @Test func unchangedSummaryHasNilSnapshotID() throws {
        let all = try messages("backup-unchanged.ndjson")
        #expect(all.count == 1)
        guard case .summary(let s)? = all.first else {
            Issue.record("not a summary: \(all)")
            return
        }
        #expect(s.snapshotID == nil)
        #expect(s.filesUnmodified == 4)
        #expect(s.dataAdded == 0)
    }

    @Test func unchangedDirectorySourceFixtureHasNoSnapshotAndNoChangedDirs() throws {
        let text = try Fixtures.text("backup-unchanged.ndjson")
        #expect(text.contains("\"dirs_unmodified\":12"))
        #expect(text.contains("\"dirs_changed\":0"))
        #expect(!text.contains("snapshot_id"))
        let single = try messages("backup-unchanged-file.ndjson")
        guard case .summary(let s)? = single.first else { Issue.record("not a summary"); return }
        #expect(s.snapshotID == nil)
        #expect(s.filesUnmodified == 1)
    }

    @Test func parsesStderrItemError() throws {
        let all = try messages("backup-unreadable.stderr.ndjson")
        guard case .error(let e) = all[0] else {
            Issue.record("first line is not an error: \(all)")
            return
        }
        #expect(e.message == "open /fixture/src/secret.txt: permission denied")
        #expect(e.during == "archival")
        #expect(e.item == "/fixture/src/secret.txt")
        #expect(all[1] == .exitError(code: 3, message: "Warning: at least one source file could not be read"))
    }

    @Test func unreadableBackupStillHasASummaryOnStdout() throws {
        let all = try messages("backup-unreadable.stdout.ndjson")
        guard case .summary(let s)? = all.last else {
            Issue.record("no summary: \(all)")
            return
        }
        #expect(s.snapshotID != nil)
    }

    @Test func parsesExitError() throws {
        let all = try messages("wrong-password.stderr.ndjson")
        #expect(all == [.exitError(code: 12, message: "Fatal: wrong password or no key found")])
    }

    @Test func parsesCredentialHelperFailure() throws {
        let all = try messages("credentials-missing.stderr.ndjson")
        guard case .exitError(let code, let message)? = all.first else {
            Issue.record("not an exit_error: \(all)")
            return
        }
        #expect(code == 1)
        #expect(message.contains("s3.getCredentials: no credentials found"))
        #expect(message.contains("s3.example.invalid"))
    }

    @Test func checkSummaryIsToldApartFromBackupSummary() throws {
        let ok = try messages("check.ndjson")
        #expect(ok == [.checkSummary(CheckSummary(
            numErrors: 0, brokenPacks: nil, suggestRepairIndex: false, suggestPrune: false))])

        let bad = try messages("check-failed.ndjson")
        #expect(bad == [.checkSummary(CheckSummary(
            numErrors: 1,
            brokenPacks: ["615113e8c43a24b98a5a716f9cf247d325fe4548956f3a1344739746778a64d5"],
            suggestRepairIndex: false, suggestPrune: false))])

        // Neither shape is mistaken for the other, whichever fields are missing.
        if case .summary = ResticMessageParser.parse(#"{"message_type":"summary","files_new":1}"#) {} else {
            Issue.record("a backup summary was not parsed as one")
        }
        if case .checkSummary = ResticMessageParser.parse(#"{"message_type":"summary","num_errors":2}"#) {} else {
            Issue.record("a check summary was not parsed as one")
        }
    }

    @Test func backupMarkersWinOverNumErrors() {
        let both = ResticMessageParser.parse(#"{"message_type":"summary","num_errors":0,"files_new":3,"snapshot_id":"x"}"#)
        guard case .summary(let s) = both else { Issue.record("not a backup summary: \(both)"); return }
        #expect(s.snapshotID == "x")
        #expect(s.filesNew == 3)
    }

    @Test func badNumErrorsWithoutBackupMarkersIsUnparseable() {
        for line in [
            #"{"message_type":"summary","num_errors":null}"#,
            #"{"message_type":"summary","num_errors":"2"}"#,
            #"{"message_type":"summary"}"#,
            #"{"message_type":"summary","num_errors":null,"broken_packs":null}"#,
        ] {
            #expect(ResticMessageParser.parse(line) == .unparseable(line), "\(line)")
        }
    }

    @Test func aBadDateKeepsTheSnapshotID() {
        let line = #"{"message_type":"summary","files_new":2,"backup_start":"not-a-date","backup_end":5,"snapshot_id":"abc"}"#
        guard case .summary(let s) = ResticMessageParser.parse(line) else { Issue.record("discarded"); return }
        #expect(s.snapshotID == "abc")
        #expect(s.filesNew == 2)
        #expect(s.backupStart == nil)
        #expect(s.backupEnd == nil)
    }

    @Test func negativeOffsetWithoutFractionParses() {
        let line = #"{"message_type":"summary","files_new":1,"backup_start":"2026-11-10T07:00:00-05:00","snapshot_id":"x"}"#
        guard case .summary(let s) = ResticMessageParser.parse(line) else { Issue.record("not parsed"); return }
        // 07:00 at UTC-5 is 12:00 UTC.
        #expect(s.backupStart == Date(timeIntervalSince1970: utc(2026, 11, 10, 12, 0, 0)))
    }

    @Test func checkErrorsUseAFlatMessageField() throws {
        // `check --json` writes {"message_type":"error","message":"..."}, unlike backup's nested error.
        let all = try messages("check-failed.stderr.ndjson")
        #expect(all.count == 5)
        guard case .error(let e) = all[0] else {
            Issue.record("not an error: \(all[0])")
            return
        }
        #expect(e.message.hasPrefix("pack 615113e8"))
        #expect(e.during == nil)
        #expect(e.item == nil)
        #expect(all.last == .exitError(code: 1, message: "Fatal: repository contains errors"))
    }

    @Test func unknownTypeIsKept() {
        #expect(ResticMessageParser.parse(#"{"message_type":"from_the_future","x":1}"#)
            == .unknown(type: "from_the_future"))
    }

    @Test func initialisedIsKeptAsUnknown() throws {
        // `init --json` prints one of these; the parser has no use for it but must not fail.
        #expect(ResticMessageParser.parse(#"{"message_type":"initialized","id":"abc","repository":"/fixture/repo"}"#)
            == .unknown(type: "initialized"))
    }

    @Test func verboseStatusIsRecognised() {
        #expect(ResticMessageParser.parse(#"{"message_type":"verbose_status","action":"new","item":"/fixture/a","duration":0.1,"data_size":5,"data_size_in_repo":90,"metadata_size":0,"metadata_size_in_repo":0,"total_files":1}"#)
            == .verboseStatus(VerboseItem(action: "new", item: "/fixture/a", dataSizeInRepo: 90)))
        // restic 0.19.1 always prints the size (no `omitempty`); a line without it has nothing to read.
        #expect(ResticMessageParser.parse(#"{"message_type":"verbose_status","action":"new","item":"/fixture/a","duration":0.1,"data_size":5,"metadata_size":0,"total_files":1}"#)
            == .verboseStatus(nil))
    }

    @Test func unknownFieldsAreIgnored() {
        let line = #"{"message_type":"exit_error","code":10,"message":"Fatal: repository does not exist","extra":{"a":[1,2]},"more":null}"#
        #expect(ResticMessageParser.parse(line) == .exitError(code: 10, message: "Fatal: repository does not exist"))
        let status = #"{"message_type":"status","percent_done":0.5,"total_files":2,"files_done":1,"total_bytes":10,"bytes_done":5,"future":true}"#
        guard case .status(let s) = ResticMessageParser.parse(status) else {
            Issue.record("status with an extra field was not parsed")
            return
        }
        #expect(s.percentDone == 0.5)
        #expect(s.currentFiles.isEmpty)
    }

    @Test func malformedAndTruncatedLinesAreUnparseable() {
        let lines = [
            #"{"message_type":"status","percent_do"#,
            "",
            "   ",
            "not json at all",
            "[1,2,3]",
            "null",
            #"{"no_message_type":true}"#,
            #"{"message_type":42}"#,
            #"{"message_type":"exit_error","code":"twelve","message":"x"}"#,
            #"{"message_type":"exit_error","code":12}"#,
            #"{"message_type":"error"}"#,
            #"{"message_type":"summary","files_new":"many"}"#,
            "{\"message_type\":\"status\",\"percent_done\":\u{0}",
        ]
        for line in lines {
            #expect(ResticMessageParser.parse(line) == .unparseable(line), "\(line)")
        }
    }

    @Test func aTrailingCarriageReturnIsTolerated() {
        #expect(ResticMessageParser.parse("{\"message_type\":\"exit_error\",\"code\":11,\"message\":\"m\"}\r")
            == .exitError(code: 11, message: "m"))
    }

    @Test func summaryDatesAcceptZAndOffsets() throws {
        let z = ResticMessageParser.parse(#"{"message_type":"summary","backup_start":"2027-01-15T08:00:00.5Z","backup_end":"2027-01-15T08:00:01Z","snapshot_id":"x"}"#)
        guard case .summary(let s) = z else {
            Issue.record("not a summary: \(z)")
            return
        }
        #expect(s.backupStart == Date(timeIntervalSince1970: utc(2027, 1, 15, 8, 0, 0.5)))
        #expect(s.backupEnd == Date(timeIntervalSince1970: utc(2027, 1, 15, 8, 0, 1)))
    }

    private func utc(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Double) -> Double {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let base = calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
        return base.timeIntervalSince1970 + s
    }

    // MARK: stats (Ruling P2-9)

    /// Captured from restic 0.19.1 `stats --mode raw-data --json` on a throwaway repository.
    @Test func decodesStatsFromRestic0191() throws {
        let line = try Fixtures.text("stats-raw-data.json").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(StatsSummary.isStats(line))
        #expect(try StatsSummary.parse(line) == StatsSummary(totalSize: 62_620))
        // It has no message_type, so the stream parser keeps it as a plain line for the collector.
        #expect(ResticMessageParser.parse(line) == .unparseable(line))
    }

    @Test func statsWithoutATotalIsRefused() {
        #expect(throws: (any Error).self) { try StatsSummary.parse(#"{"total_blob_count":12}"#) }
        #expect(throws: (any Error).self) { try StatsSummary.parse(#"{"total_size":"big"}"#) }
        #expect(throws: (any Error).self) { try StatsSummary.parse("{\"total_size\":1") }
        #expect(!StatsSummary.isStats("[]"))
        #expect(!StatsSummary.isStats(#"{"message_type":"summary"}"#))
    }

    // MARK: forget

    /// Captured from restic 0.19.1 `forget --json --keep-last 1` (paths, host and user replaced).
    @Test func forgetReportIsSummarisedPerGroup() throws {
        let line = try Fixtures.text("forget.json").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(ForgetReport.isReport(line))
        let groups = try ForgetReport.groups(from: line)
        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(group.host == "fixturehost")
        #expect(group.paths == ["/fixture/src"])
        #expect(group.tags == ["restorey:00000000-0000-0000-0000-000000000001"])
        #expect(group.kept == 1)
        #expect(group.removedIDs == ["a18cb0e4", "6b65c8aa"])
        #expect(group.summary() == "Group host fixturehost, paths /fixture/src, "
            + "tags restorey:00000000-0000-0000-0000-000000000001: kept 1, removed 2 (a18cb0e4, 6b65c8aa)")
        #expect(group.summary(dryRun: true) == "Group host fixturehost, paths /fixture/src, "
            + "tags restorey:00000000-0000-0000-0000-000000000001: kept 1, would remove 2 (a18cb0e4, 6b65c8aa)")
    }

    /// restic writes `"remove":null` when a group loses nothing, and a short ID is cut from the full one
    /// when it is missing.
    @Test func forgetGroupWithNothingRemoved() throws {
        let line = #"[{"tags":null,"host":"mac","paths":["/a","/b"],"keep":[{"id":"0123456789abcdef"}],"remove":null,"reasons":[]}]"#
        let groups = try ForgetReport.groups(from: line)
        #expect(groups.map { $0.summary() } == ["Group host mac, paths /a, /b: kept 1, removed 0"])
        let cut = try ForgetReport.groups(
            from: #"[{"host":"mac","keep":[],"remove":[{"id":"0123456789abcdef"}]}]"#)
        #expect(cut.first?.removedIDs == ["01234567"])
        #expect(cut.first?.summary() == "Group host mac: kept 0, removed 1 (01234567)")
        #expect(try ForgetReport.groups(from: "[]").isEmpty)
        // Two groups, two lines, in restic's order.
        let two = try ForgetReport.groups(from: #"[{"host":"mac","paths":["/a"],"keep":[{"id":"aaaaaaaa1"}],"remove":null},"#
            + #"{"host":"mac","paths":["/b"],"keep":[{"id":"bbbbbbbb1"}],"remove":[{"id":"cccccccc1","short_id":"cccccccc"}]}]"#)
        #expect(two.map { $0.summary() } == [
            "Group host mac, paths /a: kept 1, removed 0", "Group host mac, paths /b: kept 1, removed 1 (cccccccc)",
        ])
        #expect(throws: (any Error).self) { try ForgetReport.groups(from: #"[{"keep":[{"short_id":"x"}]}]"#) }
    }

    // MARK: Restore (design of 8 Dec 2026)

    /// The summary line is as restic 0.20.0 printed it; the two status lines are written from restic's manual (a
    /// restore of the fixture's size ends before restic prints one).
    @Test func parsesARestoresStatusAndSummary() throws {
        let all = try messages("restore.ndjson")
        #expect(all == [
            .restoreStatus(RestoreStatus(
                percentDone: 0.4, totalFiles: 5, filesRestored: 2, totalBytes: 500_003, bytesRestored: 200_001,
                secondsElapsed: 1)),
            // No `files_restored` or `bytes_restored` yet: restic leaves out a zero. Not a restore's by its keys, so a
            // backup's status with nothing done, which a restore's feed reads the totals from all the same.
            .status(BackupStatus(
                percentDone: 0, totalFiles: 5, filesDone: 0, totalBytes: 500_003, bytesDone: 0, secondsRemaining: nil,
                errorCount: 0, currentFiles: [], secondsElapsed: nil)),
            .restoreSummary(RestoreSummary(
                totalFiles: 5, filesRestored: 5, filesSkipped: 0, totalBytes: 500_003, bytesRestored: 500_003)),
        ])
    }

    @Test func aFailedRestoresSummaryLeavesOutWhatIsZero() throws {
        let all = try messages("restore-failed.stdout.ndjson")
        #expect(all == [.restoreSummary(RestoreSummary(
            totalFiles: 5, filesRestored: 2, filesSkipped: 0, totalBytes: 500_003, bytesRestored: 0))])
    }

    @Test func aFailedRestoresErrorsNameTheirItems() throws {
        let all = try messages("restore-failed.stderr.ndjson")
        let items = all.compactMap { message -> String? in
            if case .error(let error) = message, error.during == "restore" { return error.item }
            return nil
        }
        #expect(items == ["/d/three", "/d/one", "/d/sub/two", "/d/one", "/d/sub/two", "/d/three"])
        #expect(all.last == .exitError(code: 1, message: "Fatal: There were 6 errors"))
    }

    /// What restic prints when a restore finds nothing to restore: no key says whose summary it is.
    @Test func aBareSummaryIsStillUnparseable() {
        #expect(ResticMessageParser.parse(#"{"message_type":"summary"}"#) == .unparseable(#"{"message_type":"summary"}"#))
    }

    @Test func aBackupsLinesAreNotTakenForARestores() throws {
        for message in try messages("backup-progress.ndjson") {
            if case .restoreStatus = message { Issue.record("a backup's status read as a restore's") }
            if case .restoreSummary = message { Issue.record("a backup's summary read as a restore's") }
        }
    }
}
