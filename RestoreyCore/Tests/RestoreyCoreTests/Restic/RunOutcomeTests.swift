import Foundation
import Testing
@testable import RestoreyCore

struct RunOutcomeTests {
    private func summary(snapshotID: String?) -> BackupSummary {
        BackupSummary(snapshotID: snapshotID)
    }

    private func item(_ name: String) -> ResticItemError {
        ResticItemError(message: "open \(name): permission denied", during: "archival", item: name)
    }

    private func outcome(
        _ code: Int32,
        op: ResticOperation = .backup,
        intent: InterruptIntent? = nil,
        summary: BackupSummary? = nil,
        errors: [ResticItemError] = [],
        message: String? = nil,
        signal: Int32? = nil,
        killedByUs: Bool = false
    ) -> RunOutcome {
        classify(
            operation: op, exitCode: code, interruptedByUs: intent, terminatedBySignal: signal, killedByUs: killedByUs,
            summary: summary, errors: errors, exitErrorMessage: message)
    }

    /// restic 0.19.1's exit_error for an unreadable repository: the error, then the location on its own line.
    @Test func aFailuresReasonIsTheFirstLineOfResticsError() {
        let message = "Fatal: unable to open config file: stat /r/config: permission denied\n/r"
        #expect(outcome(1, op: .catConfig, message: message)
            == .failed(exitCode: 1, reason: "Fatal: unable to open config file: stat /r/config: permission denied"))
        #expect(outcome(1, message: "\n  one line  \n") == .failed(exitCode: 1, reason: "one line"))
    }

    // MARK: The system stopping the agent (Ruling R67)

    @Test func exit130AfterASystemStopIsStoppedBySystem() {
        #expect(outcome(130, intent: .systemStop) == .stoppedBySystem)
    }

    @Test func ourSIGKILLAfterASystemStopIsStoppedBySystem() {
        #expect(outcome(137, intent: .systemStop, signal: SIGKILL, killedByUs: true) == .stoppedBySystem)
    }

    @Test func aCrashDuringASystemStopIsStillAFailure() {
        #expect(outcome(139, intent: .systemStop, signal: SIGSEGV) == .failed(exitCode: 139, reason: "restic exited with status 139."))
    }

    @Test func aBackupThatFinishedBeforeTheSystemStopIsASuccess() {
        #expect(outcome(0, intent: .systemStop, summary: summary(snapshotID: "abc")) == .success(snapshotID: "abc"))
    }

    @Test func aStoppedBySystemRunSendsNoPing() {
        #expect(pingAtEnd(outcome: .stoppedBySystem, logTail: ["x"], redactor: Redactor(secrets: [])) == nil)
    }

    /// A value from a newer build is marked as such, so a history can drop just that record.
    @Test func unknownCasesAreMarkedAsUnknown() {
        for text in [#"{"type":"from_the_future"}"#, #"{"type":"skipped","reason":{"type":"x"}}"#] {
            do {
                _ = try JSONDecoder().decode(RunOutcome.self, from: Data(text.utf8))
                Issue.record("decoded \(text)")
            } catch {
                #expect(UnknownCase.isUnknownCase(error), "\(error)")
            }
        }
        do {
            _ = try JSONDecoder().decode(RunOutcome.self, from: Data(#"{"snapshotID":"a"}"#.utf8))
        } catch {
            #expect(!UnknownCase.isUnknownCase(error), "a missing type is corruption, not a newer case")
        }
    }

    @Test func exitZeroWithASnapshotIsSuccess() {
        #expect(outcome(0, summary: summary(snapshotID: "abc")) == .success(snapshotID: "abc"))
    }

    @Test func exitZeroWithoutASnapshotIsUnchanged() {
        #expect(outcome(0, summary: summary(snapshotID: nil)) == .unchanged)
    }

    @Test func backupExitZeroWithoutASummaryFails() {
        #expect(outcome(0, summary: nil)
            == .failed(exitCode: 0, reason: "restic finished without reporting a backup summary"))
    }

    @Test(arguments: [
        ResticOperation.initRepository, .forget(dryRun: false), .forget(dryRun: true), .prune, .check,
        .snapshots(allHosts: false), .snapshots(allHosts: true), .unlock, .catConfig, .stats,
    ])
    func nonBackupExitZeroIsSuccess(op: ResticOperation) {
        #expect(outcome(0, op: op) == .success(snapshotID: nil))
    }

    @Test func exitThreeIsAWarningCountingUnreadableItems() {
        #expect(outcome(3, summary: summary(snapshotID: "abc"), errors: [item("/a"), item("/b")])
            == .warning(unreadable: 2))
    }

    private func scan(_ name: String) -> ResticItemError {
        ResticItemError(message: "lstat \(name): no such file or directory", during: "scan", item: name)
    }

    /// Final review I1: only the archiver's errors mean a file is missing from the snapshot.
    @Test func scannerErrorsAreNotCounted() {
        #expect(outcome(3, summary: summary(snapshotID: "abc"), errors: [scan("/gone1"), scan("/gone2"), item("/real")])
            == .warning(unreadable: 1))
    }

    @Test func theSameItemInScanAndArchivalCountsOnce() {
        #expect(outcome(3, errors: [scan("/a"), item("/a")]) == .warning(unreadable: 1))
    }

    @Test func twoArchivalErrorsOnOneItemCountOnce() {
        #expect(outcome(3, errors: [item("/a"), item("/a"), item("/b")]) == .warning(unreadable: 2))
    }

    @Test func exitThreeWithOnlyScanErrorsStillReportsOne() {
        #expect(outcome(3, errors: [scan("/a"), scan("/b")]) == .warning(unreadable: 1))
        #expect(outcome(3, errors: []) == .warning(unreadable: 1))
    }

    @Test func exitZeroWithScanErrorsIsStillSuccess() {
        #expect(outcome(0, summary: summary(snapshotID: "abc"), errors: [scan("/a")]) == .success(snapshotID: "abc"))
    }

    /// Final review M9: exit 3 is "files couldn't be read" only for a backup.
    @Test func forgetExitThreeIsAFailureToRemoveSnapshots() {
        #expect(outcome(3, op: .forget(dryRun: false))
            == .failed(exitCode: 3, reason: "restic couldn’t remove every snapshot it was asked to forget"))
        #expect(outcome(3, op: .forget(dryRun: false), message: "Fatal: unable to remove snapshot abc")
            == .failed(exitCode: 3, reason: "Fatal: unable to remove snapshot abc"))
        #expect(outcome(3, op: .check) == .failed(exitCode: 3, reason: "restic exited with status 3."))
    }

    @Test func repositoryExitCodesMapToTheirCases() {
        #expect(outcome(10, message: "Fatal: repository does not exist") == .repositoryMissing)
        #expect(outcome(11, message: "Fatal: unable to create lock") == .locked)
        #expect(outcome(12, message: "Fatal: wrong password or no key found") == .wrongPassword)
    }

    @Test func exit130FollowsOurInterruptIntent() {
        #expect(outcome(130, intent: .pause) == .paused)
        #expect(outcome(130, intent: .cancel) == .cancelled)
        guard case .failed(let code, _) = outcome(130, intent: nil) else {
            Issue.record("an interrupt we did not ask for must be a failure")
            return
        }
        #expect(code == 130)
    }

    /// Rulings R12 and R15: restic ignored our SIGINT and `ResticProcess` sent SIGKILL (exit 128 + 9).
    @Test func aProcessWeInterruptedThenKilledStillPausesOrCancels() {
        #expect(outcome(137, intent: .pause, signal: SIGKILL, killedByUs: true) == .paused)
        #expect(outcome(137, intent: .cancel, signal: SIGKILL, killedByUs: true) == .cancelled)
        #expect(outcome(130, intent: .pause, signal: SIGINT) == .paused)
    }

    @Test func otherSignalDeathsAreFailuresEvenAfterOurInterrupt() {
        for (code, signal, ours) in [(Int32(134), SIGABRT, false), (139, SIGSEGV, false), (137, SIGKILL, false)] {
            guard case .failed(let reported, _) = outcome(code, intent: .pause, signal: signal, killedByUs: ours) else {
                Issue.record("signal \(signal) after our interrupt must be a failure")
                continue
            }
            #expect(reported == code)
        }
        // We never send SIGABRT, so the flag cannot excuse it.
        if case .failed = outcome(134, intent: .pause, signal: SIGABRT, killedByUs: true) {} else {
            Issue.record("only our SIGKILL is excused")
        }
    }

    @Test func aSignalDeathWeDidNotAskForIsAFailure() {
        guard case .failed(let code, _) = outcome(137, intent: nil, signal: SIGKILL) else {
            Issue.record("a process killed by a signal we did not send must be a failure")
            return
        }
        #expect(code == 137)
    }

    @Test func ourInterruptDoesNotHideAFinishedOrFailedRun() {
        // The signal arrived after restic had already finished, or restic failed for its own reason.
        #expect(outcome(0, intent: .cancel, summary: summary(snapshotID: "abc")) == .success(snapshotID: "abc"))
        #expect(outcome(12, intent: .pause) == .wrongPassword)
        if case .failed = outcome(1, intent: .cancel) {} else { Issue.record("exit 1 after cancel is a failure") }
    }

    @Test func missingCredentialsAreRecognisedOnExitOne() {
        let message = "Fatal: unable to open repository at s3:https://s3.example.invalid/b/p: s3.getCredentials: no credentials found. Use `-o s3.unsafe-anonymous-auth=true` for anonymous authentication"
        #expect(outcome(1, message: message) == .credentialsUnavailable)
        // Only exit 1; and only that message.
        if case .failed = outcome(1, message: "Fatal: something else") {} else { Issue.record("expected failed") }
        if case .failed = outcome(2, message: message) {} else { Issue.record("expected failed") }
    }

    @Test func otherExitCodesFailWithAReason() {
        for code: Int32 in [1, 2, 99, 255, -1, 4, 137] {
            guard case .failed(let c, let reason) = outcome(code, message: "Fatal: boom") else {
                Issue.record("exit \(code) was not a failure")
                continue
            }
            #expect(c == code)
            #expect(reason == "Fatal: boom")
        }
    }

    @Test func failureReasonFallsBackToTheFirstItemErrorThenTheExitCode() {
        #expect(outcome(1, errors: [item("/a")]) == .failed(exitCode: 1, reason: "open /a: permission denied"))
        #expect(outcome(2) == .failed(exitCode: 2, reason: "restic exited with status 2."))
    }

    @Test func exitCodesFromFixturesClassifyEndToEnd() throws {
        func parse(_ name: String) throws -> (summary: BackupSummary?, errors: [ResticItemError], exit: String?) {
            var summary: BackupSummary?, errors: [ResticItemError] = [], exit: String?
            for line in try Fixtures.lines(name) {
                switch ResticMessageParser.parse(line) {
                case .summary(let s): summary = s
                case .error(let e): errors.append(e)
                case .exitError(_, let m): exit = m
                default: break
                }
            }
            return (summary, errors, exit)
        }
        let creds = try parse("credentials-missing.stderr.ndjson")
        #expect(outcome(1, message: creds.exit) == .credentialsUnavailable)
        let pw = try parse("wrong-password.stderr.ndjson")
        #expect(outcome(12, message: pw.exit) == .wrongPassword)
        let unreadable = try parse("backup-unreadable.stderr.ndjson")
        #expect(outcome(3, errors: unreadable.errors, message: unreadable.exit) == .warning(unreadable: 1))
    }

    // MARK: JSON

    private func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func roundTrip<T: Codable & Equatable>(_ value: T, _ expected: String) throws {
        #expect(try json(value) == expected)
        #expect(try JSONDecoder().decode(T.self, from: Data(expected.utf8)) == value)
    }

    @Test func outcomeJSONIsExplicit() throws {
        try roundTrip(RunOutcome.success(snapshotID: "abc"), #"{"snapshotID":"abc","type":"success"}"#)
        try roundTrip(RunOutcome.success(snapshotID: nil), #"{"type":"success"}"#)
        try roundTrip(RunOutcome.unchanged, #"{"type":"unchanged"}"#)
        try roundTrip(RunOutcome.warning(unreadable: 3), #"{"type":"warning","unreadable":3}"#)
        try roundTrip(RunOutcome.paused, #"{"type":"paused"}"#)
        try roundTrip(RunOutcome.cancelled, #"{"type":"cancelled"}"#)
        try roundTrip(RunOutcome.repositoryMissing, #"{"type":"repositoryMissing"}"#)
        try roundTrip(RunOutcome.wrongPassword, #"{"type":"wrongPassword"}"#)
        try roundTrip(RunOutcome.credentialsUnavailable, #"{"type":"credentialsUnavailable"}"#)
        try roundTrip(RunOutcome.locked, #"{"type":"locked"}"#)
        try roundTrip(RunOutcome.interrupted, #"{"type":"interrupted"}"#)
        try roundTrip(RunOutcome.stoppedBySystem, #"{"type":"stoppedBySystem"}"#)
        try roundTrip(RunOutcome.skipped(.noNetwork), #"{"reason":{"type":"noNetwork"},"type":"skipped"}"#)
        try roundTrip(RunOutcome.failed(exitCode: 2, reason: "boom"),
                      #"{"exitCode":2,"reason":"boom","type":"failed"}"#)
    }

    @Test func skipReasonJSONIsExplicit() throws {
        try roundTrip(SkipReason.onBattery, #"{"type":"onBattery"}"#)
        try roundTrip(SkipReason.batteryBelow(20), #"{"percent":20,"type":"batteryBelow"}"#)
        try roundTrip(SkipReason.constrainedNetwork, #"{"type":"constrainedNetwork"}"#)
        try roundTrip(SkipReason.noNetwork, #"{"type":"noNetwork"}"#)
        try roundTrip(SkipReason.volumeNotMounted("Backup"), #"{"type":"volumeNotMounted","volume":"Backup"}"#)
        try roundTrip(SkipReason.agentUpdating, #"{"type":"agentUpdating"}"#)
        try roundTrip(SkipReason.skippedWiFi("Home"), #"{"name":"Home","type":"skippedWiFi"}"#)
    }

    /// The one wording of each skip, shared by the menu and the run log and alerts.
    @Test func skipReasonsReadAsSentences() {
        #expect(SkipReason.onBattery.summary == "Skipped while on battery")
        #expect(SkipReason.batteryBelow(20).summary == "Skipped: battery below 20%")
        #expect(SkipReason.constrainedNetwork.summary == "Skipped on a low data network")
        #expect(SkipReason.noNetwork.summary == "Skipped: no network")
        #expect(SkipReason.volumeNotMounted("Backup").summary == "Skipped: Backup isn’t connected")
        #expect(SkipReason.agentUpdating.summary == "Skipped: Restorey was updating")
        #expect(SkipReason.skippedWiFi("Café").summary == "Skipped on Wi-Fi “Café”")
    }

    @Test func triggerJSONIsAString() throws {
        try roundTrip(RunTrigger.scheduled, #""scheduled""#)
        try roundTrip(RunTrigger.catchUp, #""catchUp""#)
        try roundTrip(RunTrigger.manual, #""manual""#)
        try roundTrip(RunTrigger.retry, #""retry""#)
    }

    @Test func unknownTypesAreRefusedRatherThanGuessed() {
        for text in [#"{"type":"from_the_future"}"#, #"{"type":"skipped","reason":{"type":"x"}}"#, #"{"snapshotID":"a"}"#] {
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(RunOutcome.self, from: Data(text.utf8)) }
        }
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(SkipReason.self, from: Data(#"{"type":"x"}"#.utf8)) }
    }

    // MARK: A snapshot that can't be read (restic 0.20.0)

    /// restic 0.20.0's words when any snapshot file can't be loaded (`internal/data/snapshot.go` `LoadSnapshot`), captured
    /// from a real repository with one snapshot file overwritten: `snapshots`, `forget` and `stats` all exit 1 with it.
    private static let unreadable =
        "failed to load snapshot 337729cd: LoadRaw(<snapshot/337729cda7>): invalid data returned"

    @Test func theTidyUpThatCantReadASnapshotSaysSoPlainly() {
        #expect(outcome(1, op: .forget(dryRun: false), message: Self.unreadable) == .failed(
            exitCode: 1,
            reason: "Snapshot 337729cd in this repository can’t be read, so old backups aren’t being tidied away. "
                + "Restorey checks the repository next to find out more"))
    }

    @Test(arguments: [ResticOperation.snapshots(allHosts: true), .stats, .forgetPreview(.beforeAdoption), .backup])
    func anyOtherCommandThatCantReadASnapshotSaysSoToo(op: ResticOperation) {
        #expect(outcome(1, op: op, message: Self.unreadable) == .failed(
            exitCode: 1,
            reason: "Snapshot 337729cd in this repository can’t be read. The weekly repository check names any damaged snapshot"))
    }

    /// The check's own report of the damaged file (`cmd_check.go`, a `SnapshotError` per file), captured likewise:
    /// the reason names the snapshot and restic's repair, which Restorey never runs by itself.
    @Test func aCheckThatFindsADamagedSnapshotNamesItAndTheRepair() {
        let id = "337729cda784c7981927076d51c4ea3cca83af0351a851a01e2d135e97aed0e5"
        let errors = [
            ResticItemError(message: "snapshot error \(id): failed to load snapshot 337729cd: LoadRaw(<snapshot/337729cda7>): invalid data returned"),
            ResticItemError(message: "\nThe repository contains damaged snapshot files. These damaged files must be removed to repair the repository."),
            ResticItemError(message: "restic repair snapshots --forget \(id)\n\n"),
        ]
        #expect(outcome(1, op: .check, errors: errors, message: "Fatal: repository contains errors") == .failed(
            exitCode: 1,
            reason: "Snapshot 337729cd in this repository is damaged, and old backups aren’t tidied away until it’s removed. "
                + "restic removes it with “restic repair snapshots --forget \(id)”, which deletes only that snapshot; "
                + "Restorey doesn’t run it for you"))
    }

    @Test func aCheckThatFindsSeveralNamesThemAll() {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        let errors = [a, b].map { ResticItemError(message: "snapshot error \($0): failed to load snapshot \($0.prefix(8)): gone") }
        #expect(outcome(1, op: .check, errors: errors, message: "Fatal: repository contains errors") == .failed(
            exitCode: 1,
            reason: "Snapshots aaaaaaaa and bbbbbbbb in this repository are damaged, and old backups aren’t tidied away until "
                + "they’re removed. restic removes them with “restic repair snapshots --forget \(a) \(b)”, which deletes only "
                + "those snapshots; Restorey doesn’t run it for you"))
    }

    /// A check that fails for anything else keeps restic's own first line.
    @Test func aCheckWithOtherErrorsKeepsResticsWords() {
        #expect(outcome(1, op: .check, errors: [ResticItemError(message: "error for tree 1234abcd")],
                        message: "Fatal: repository contains errors")
            == .failed(exitCode: 1, reason: "Fatal: repository contains errors"))
    }
}
