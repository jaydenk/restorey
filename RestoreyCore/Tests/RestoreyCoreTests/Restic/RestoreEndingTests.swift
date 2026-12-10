import Foundation
import Testing
@testable import RestoreyCore

/// How a restore ended, read from what restic said (design of 8 Dec 2026). The messages are restic 0.20.0's own.
struct RestoreEndingTests {
    private static let id = String(repeating: "ab", count: 32)
    private static let item = RestoreSelection(snapshotID: id, path: "/a/b/name")!
    private static let everything = RestoreSelection(snapshotID: id, path: nil)!

    private func read(
        _ outcome: RunOutcome, summary: RestoreSummary? = nil, errors: [ResticItemError] = [], dropped: Int = 0,
        exit: String? = nil, selection: RestoreSelection = RestoreEndingTests.item
    ) -> RestoreEnding {
        RestoreEnding.read(
            outcome: outcome, summary: summary, errors: errors, droppedErrors: dropped, exitErrorMessage: exit,
            selection: selection, failureSentence: "It failed.")
    }

    private func summary(_ restored: Int, bytes: Int = 10) -> RestoreSummary {
        RestoreSummary(totalFiles: 5, filesRestored: restored, filesSkipped: 0, totalBytes: 10, bytesRestored: bytes)
    }

    private func error(_ item: String?, _ message: String = "boom", during: String? = "restore") -> ResticItemError {
        ResticItemError(message: message, during: during, item: item)
    }

    @Test func itemsRestoredIsRestored() {
        #expect(read(.success(snapshotID: nil), summary: summary(5)) == .restored(items: 5, bytes: 10))
    }

    @Test func nothingRestoredIsNothingThere() {
        // restic prints a bare summary, which is no restore summary at all.
        #expect(read(.success(snapshotID: nil)) == .nothingThere)
        #expect(read(.success(snapshotID: nil), summary: summary(0, bytes: 0)) == .nothingThere)
    }

    @Test(arguments: [
        "path private/tmp/r/missing: not found",
        "path private/tmp/r/src/d/three: not a directory",
    ])
    func aPathResticCannotFollowIsNothingThere(_ message: String) {
        #expect(read(.failed(exitCode: 1, reason: message), exit: message) == .nothingThere)
    }

    @Test func anotherFailureIsTheSentenceGiven() {
        let message = "Fatal: unable to open config file: not found"
        #expect(read(.failed(exitCode: 1, reason: message), exit: message) == .failed("It failed."))
        for outcome in [RunOutcome.wrongPassword, .repositoryMissing, .locked, .credentialsUnavailable] {
            #expect(read(outcome) == .failed("It failed."))
        }
    }

    @Test func stopsAreCancelledOrInterrupted() {
        #expect(read(.cancelled, errors: [error("/x")]) == .cancelled)
        for outcome in [RunOutcome.paused, .interrupted, .stoppedBySystem] {
            #expect(read(outcome, summary: summary(2)) == .interrupted)
        }
    }

    /// The failed fixture's shape: several lines for one item, named from the folder restic was given.
    @Test func failedItemsAreListedOnceEachByFullPath() {
        let errors = [
            error("/d/three", "lchown"), error("/d/one", "first"), error("/d/sub/two"), error("/d/one", "second"),
            error("/d/sub/two"), error("/d/three"), error(nil, "ReadFull", during: nil),
        ]
        let ending = read(
            .failed(exitCode: 1, reason: "Fatal: There were 6 errors"), summary: summary(2), errors: errors,
            exit: "Fatal: There were 6 errors")
        #expect(ending == .withFailures(
            items: 2,
            failed: [
                RestoreFailedItem(path: "/a/b/d/three", message: "lchown"),
                RestoreFailedItem(path: "/a/b/d/one", message: "first"),
                RestoreFailedItem(path: "/a/b/d/sub/two", message: "boom"),
            ], more: 0))
    }

    /// restic 0.20.0's ending when it went on past items it couldn't restore (`cmd_restore.go`: exit 1, "There were %d
    /// errors"), as the failed fixture has it.
    private static let itemErrorsExit = "Fatal: There were 1 errors"
    private static let itemErrors = RunOutcome.failed(exitCode: 1, reason: itemErrorsExit)

    @Test func failedItemsOfAWholeRestoreKeepTheirPaths() {
        let ending = read(Self.itemErrors, errors: [error("/Users/k/a")], exit: Self.itemErrorsExit, selection: Self.everything)
        #expect(ending == .withFailures(items: 0, failed: [RestoreFailedItem(path: "/Users/k/a", message: "boom")], more: 0))
        let top = RestoreSelection(snapshotID: Self.id, path: "/Volumes")!
        #expect(read(Self.itemErrors, errors: [error("/Volumes/a")], exit: Self.itemErrorsExit, selection: top)
            == .withFailures(items: 0, failed: [RestoreFailedItem(path: "/Volumes/a", message: "boom")], more: 0))
    }

    /// restic stopped with a fatal error after it had reported some items: the restore failed, and those items are
    /// still listed. Not "some items couldn't be restored", which would say the rest arrived.
    @Test func aFatalExitAfterItemErrorsIsAFailureThatStillListsTheItems() {
        let errors = [error("/d/one", "first"), error("/d/sub/two"), error("/d/one", "second")]
        let listed = RestoreFailedItems(
            items: [
                RestoreFailedItem(path: "/a/b/d/one", message: "first"),
                RestoreFailedItem(path: "/a/b/d/sub/two", message: "boom"),
            ], more: 4)
        let fatal = "Fatal: load <index/0123abcd>: ciphertext verification failed"
        #expect(read(.failed(exitCode: 1, reason: fatal), summary: summary(2), errors: errors, dropped: 4, exit: fatal)
            == .failed("It failed.", failedItems: listed))
        // Killed by a signal we didn't send: no exit message at all.
        #expect(read(.failed(exitCode: 137, reason: "restic exited with status 137."), errors: errors, dropped: 4)
            == .failed("It failed.", failedItems: listed))
        // Any other ending that isn't restic's own "There were N errors".
        for outcome in [RunOutcome.locked, .wrongPassword, .credentialsUnavailable] {
            #expect(read(outcome, errors: errors, dropped: 4) == .failed("It failed.", failedItems: listed))
        }
        #expect(!RestoreEnding.failed("It failed.", failedItems: listed).isComplete)
    }

    /// A failure with items keeps them in History; an earlier build's stored ending, without them, still reads.
    @Test func aFailureWithItemsRoundTripsAndAnOlderFailureStillReads() throws {
        let ending = RestoreEnding.failed(
            "x", failedItems: RestoreFailedItems(items: [RestoreFailedItem(path: "/a", message: "m")], more: 1))
        #expect(try JSONDecoder().decode(RestoreEnding.self, from: JSONEncoder().encode(ending)) == ending)
        let older = Data(#"{"failed":{"_0":"x"}}"#.utf8)
        #expect(try JSONDecoder().decode(RestoreEnding.self, from: older) == .failed("x"))
    }

    @Test func onlySoManyFailedItemsAreKept() {
        let errors = (0...RestoreEnding.failedItemLimit).map { error("/f\($0)") }
        guard case .withFailures(_, let failed, let more) = read(Self.itemErrors, errors: errors, dropped: 7, exit: Self.itemErrorsExit)
        else {
            Issue.record("not failures")
            return
        }
        #expect(failed.count == RestoreEnding.failedItemLimit)
        #expect(more == 8)
    }

    @Test func errorsWithNoItemAreAFailureNotFailedItems() {
        #expect(read(.failed(exitCode: 1, reason: "x"), errors: [error(nil, "Load failed", during: nil)]) == .failed("It failed."))
    }

    @Test func onlyRestoredIsComplete() {
        let failures = RestoreEnding.withFailures(items: 1, failed: [], more: 0)
        let incomplete: [RestoreEnding] = [failures, .cancelled, .interrupted, .nothingThere, .failed("x")]
        #expect(incomplete.allSatisfy { !$0.isComplete })
        #expect(RestoreEnding.restored(items: 1, bytes: 1).isComplete)
    }

    @Test func aReportRoundTrips() throws {
        let report = RestoreReport(
            items: Self.item.items, snapshotTime: Date(timeIntervalSince1970: 1_794_000_000),
            destination: "/Users/k/Downloads/Restored name", startedAt: Date(timeIntervalSince1970: 1_794_000_100),
            endedAt: Date(timeIntervalSince1970: 1_794_000_200),
            ending: .withFailures(items: 3, failed: [RestoreFailedItem(path: "/a", message: "m")], more: 2))
        #expect(try JSONDecoder().decode(RestoreReport.self, from: JSONEncoder().encode(report)) == report)
        let request = RestoreRequest(planID: UUID(), selection: Self.item, snapshotTime: report.snapshotTime)
        #expect(try JSONDecoder().decode(RestoreRequest.self, from: JSONEncoder().encode(request)) == request)
    }

    /// History reads the run's record, so the record says what the ending found, not only how restic exited.
    @Test func theRecordsOutcomeSaysWhatTheEndingFound() {
        let ok = RunOutcome.success(snapshotID: nil)
        #expect(RestoreEnding.restored(items: 2, bytes: 1).recordOutcome(from: ok) == ok)
        #expect(RestoreEnding.nothingThere.recordOutcome(from: ok)
            == .failed(exitCode: 0, reason: "Nothing at that path in this backup"))
        #expect(RestoreEnding.nothingThere.recordOutcome(from: .failed(exitCode: 1, reason: "path a: not found"))
            == .failed(exitCode: 1, reason: "Nothing at that path in this backup"))
        let failed = [RestoreFailedItem(path: "/a", message: "m")]
        #expect(RestoreEnding.withFailures(items: 3, failed: failed, more: 2)
            .recordOutcome(from: .failed(exitCode: 1, reason: "Fatal: There were 6 errors"))
            == .failed(exitCode: 1, reason: "3 items couldn’t be restored"))
        #expect(RestoreEnding.withFailures(items: 3, failed: failed, more: 0).recordOutcome(from: ok)
            == .failed(exitCode: 0, reason: "1 item couldn’t be restored"))
        #expect(RestoreEnding.cancelled.recordOutcome(from: .cancelled) == .cancelled)
        #expect(RestoreEnding.failed("x").recordOutcome(from: .wrongPassword) == .wrongPassword)
    }

    // MARK: Several items (browsing, 8 Dec 2026)

    private static let several = RestoreSelection(snapshotID: id, paths: ["/a/b/x", "/a/c/y"])!

    /// restic exits 0 and says nothing when an item it was asked for isn't in the backup.
    @Test func anItemThatDidNotArriveIsAFailureThoughResticSucceeded() {
        let ending = RestoreEnding.read(
            outcome: .success(snapshotID: nil), summary: summary(3), errors: [], droppedErrors: 0, exitErrorMessage: nil,
            selection: Self.several, missing: ["/a/c/y"], failureSentence: "It failed.")
        #expect(ending == .withFailures(
            items: 3, failed: [RestoreFailedItem(path: "/a/c/y", message: "Not in this backup")], more: 0))
        #expect(!ending.isComplete)
    }

    @Test func whenNothingAskedForArrivedItIsNothingThere() {
        let ending = RestoreEnding.read(
            outcome: .success(snapshotID: nil), summary: nil, errors: [], droppedErrors: 0, exitErrorMessage: nil,
            selection: Self.several, missing: ["/a/b/x", "/a/c/y"], failureSentence: "It failed.")
        #expect(ending == .nothingThere)
    }

    @Test func aFailedItemsPathIsBelowTheFolderTheItemsShare() {
        let ending = RestoreEnding.read(
            outcome: .failed(exitCode: 1, reason: "x"), summary: summary(1),
            errors: [ResticItemError(message: "boom", during: "restore", item: "/b/x")], droppedErrors: 0,
            exitErrorMessage: "Fatal: There were 1 errors", selection: Self.several, missing: ["/a/c/y"],
            failureSentence: "It failed.")
        // What restic failed is listed; a look for missing items says nothing sure after a failure, so it isn't added.
        #expect(ending == .withFailures(items: 1, failed: [RestoreFailedItem(path: "/a/b/x", message: "boom")], more: 0))
    }
}
