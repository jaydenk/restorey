import Foundation
import Testing
@testable import RestoreyCore

/// The Restore Files window's words (design of 8 Dec 2026): why Restore can't be pressed for what is ticked, and the
/// lines for a restore under way.
struct RestoreFormTests {
    private static let id = String(repeating: "ab", count: 32)
    private static let locale = Locale(identifier: "en_AU")

    @Test func noBackupChosenIsAProblemWithNothingToSay() {
        #expect(RestoreForm.Problem.noBackup.sentence == nil)
    }

    @Test func theBrowsersProblems() {
        // Nothing ticked yet is not a mistake to point at; too many separate items is, with what to do instead.
        #expect(RestoreForm.Problem.nothingTicked.sentence == nil)
        #expect(RestoreForm.Problem.tooManyItems.sentence
            == "That’s too many separate items for one restore. Tick the folder they’re in instead, and remove what you don’t want afterwards.")
    }

    // MARK: A restore under way

    private func state(waiting: Bool = false, _ progress: RestoreStatus? = nil) -> RestoreState {
        RestoreState(
            items: RestoreSelection(snapshotID: Self.id, path: nil)!.items, startedAt: Date(timeIntervalSince1970: 0),
            waiting: waiting, progress: progress)
    }

    private func progress(_ percent: Double, files: Int, bytes: Int) -> RestoreStatus {
        RestoreStatus(percentDone: percent, totalFiles: 4646, filesRestored: files, totalBytes: 22_000_000, bytesRestored: bytes)
    }

    @Test func progressText() {
        #expect(RestoreForm.progressText(state(waiting: true), backupRunning: true, locale: Self.locale)
            == "Waiting for this plan’s backup to finish…")
        #expect(RestoreForm.progressText(state(waiting: true), backupRunning: false, locale: Self.locale)
            == "Waiting for its turn with the repository…")
        #expect(RestoreForm.progressText(state(), backupRunning: false, locale: Self.locale) == "Starting…")
        #expect(RestoreForm.progressText(state(progress(0.44, files: 1204, bytes: 9_800_000)), backupRunning: false, locale: Self.locale)
            == "1,204 of 4,646 items · 9.8 of 22 MB")
    }

    @Test func theFractionIsResticsWithinBounds() {
        #expect(RestoreForm.fraction(state(waiting: true)) == nil)
        #expect(RestoreForm.fraction(state()) == nil)
        #expect(RestoreForm.fraction(state(progress(0.44, files: 1, bytes: 1))) == 0.44)
        #expect(RestoreForm.fraction(state(progress(1.7, files: 1, bytes: 1))) == 1)
    }

    @Test func theMenusLine() {
        #expect(RestoreForm.menuLine(state(waiting: true)) == "Waiting to restore files")
        #expect(RestoreForm.menuLine(state()) == "Restoring files")
        #expect(RestoreForm.menuLine(state(progress(0.424, files: 1, bytes: 1))) == "Restoring files — 42%")
    }
}
