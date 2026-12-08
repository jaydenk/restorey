import Foundation
import Testing
@testable import RestoreyCore

/// The Restore Files window's form (design of 8 Dec 2026): what to restore from the backup chosen, and the lines for
/// a restore under way.
struct RestoreFormTests {
    private static let id = String(repeating: "ab", count: 32)
    private static let locale = Locale(identifier: "en_AU")
    private static let home = "/Users/k"

    private func snapshot(_ paths: [String] = ["/Users/k", "/Volumes/Photos"]) -> SnapshotEntry {
        SnapshotEntry(id: Self.id, time: Date(timeIntervalSince1970: 0), paths: paths, origin: .thisPlan)
    }

    private func form(_ path: String = "") -> RestoreForm {
        var form = RestoreForm()
        form.path = path
        return form
    }

    private func selection(_ form: RestoreForm, _ snapshot: SnapshotEntry?) -> Result<RestoreSelection, RestoreForm.Problem> {
        form.selection(for: snapshot, home: Self.home)
    }

    @Test func aNewFormHasNoPath() {
        #expect(RestoreForm().path.isEmpty)
    }

    @Test func noBackupChosenIsAProblemWithNothingToSay() {
        #expect(selection(form("/Users/k"), nil) == .failure(.noBackup))
        #expect(RestoreForm.Problem.noBackup.sentence == nil)
    }

    @Test func theTopOfTheBackupIsEverything() throws {
        // The path field is the fallback while the browser can't show the contents; `/` is the top, as ticking it is.
        #expect(try selection(form("/"), snapshot()).get() == RestoreSelection(snapshotID: Self.id, path: nil))
        #expect(try selection(form(" / "), snapshot()).get().paths.isEmpty)
    }

    @Test func theBrowsersProblems() {
        // Nothing ticked yet is not a mistake to point at; too many separate items is, with what to do instead.
        #expect(RestoreForm.Problem.nothingTicked.sentence == nil)
        #expect(RestoreForm.Problem.tooManyItems.sentence
            == "That’s too many separate items for one restore. Tick the folder they’re in instead, and remove what you don’t want afterwards.")
    }

    @Test func anItemUnderOneOfTheBackupsFoldersIsTaken() throws {
        #expect(try selection(form("/Users/k/Documents/FabFilter"), snapshot()).get().path == "/Users/k/Documents/FabFilter")
        // A backed-up folder itself, a trailing slash, spaces around it and `~` are all read as meant.
        #expect(try selection(form("/Users/k"), snapshot()).get().path == "/Users/k")
        #expect(try selection(form("  /Volumes/Photos/2026/ "), snapshot()).get().path == "/Volumes/Photos/2026")
        #expect(try selection(form("~/Documents"), snapshot()).get().path == "/Users/k/Documents")
        #expect(try selection(form("~"), snapshot()).get().path == "/Users/k")
    }

    @Test func anEmptyPathSaysNothingAndIsNotTaken() {
        #expect(selection(form("  "), snapshot()) == .failure(.noPath))
        #expect(RestoreForm.Problem.noPath.sentence == nil)
    }

    @Test func aPathThatIsNotAFullOneSaysSo() {
        for path in ["Documents/a", "/Users/k/../x", "/Users/k//a"] {
            #expect(selection(form(path), snapshot()) == .failure(.notAFullPath), "\(path)")
        }
        #expect(RestoreForm.Problem.notAFullPath.sentence == "Enter the item’s full path, starting with /.")
    }

    @Test func aPathOutsideTheBackupsFoldersNamesThem() {
        // Compared part by part: `/Users/kate` is not under `/Users/k`.
        for path in ["/Users/kate/a", "/Applications", "/Users"] {
            #expect(selection(form(path), snapshot()) == .failure(.notInBackup(folders: "Home, Volumes/Photos")), "\(path)")
        }
        #expect(RestoreForm.Problem.notInBackup(folders: "Home, Volumes/Photos").sentence
            == "This backup doesn’t hold that path. It holds: Home, Volumes/Photos.")
    }

    @Test func aBackupOfTheWholeDiskHoldsEveryPath() throws {
        #expect(try selection(form("/Applications/X.app"), snapshot(["/"])).get().path == "/Applications/X.app")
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
