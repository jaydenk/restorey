import Foundation

/// The Restore Files window's path field (design of 8 Dec 2026): what to restore from the backup chosen in the list
/// while the browser can't show its contents (they are being read, or can't be), and the lines for a restore under
/// way. The browser replaced stage 1's "One folder or file / Everything" choice: everything is ticking the top, and
/// here it is the path `/`. The restore itself is the agent's (`RestoreRequest`).
public struct RestoreForm: Sendable, Equatable {
    /// The item's path as typed, or as the open panel gave it.
    public var path = ""

    public init() {}

    public enum Problem: Error, Sendable, Equatable {
        case noBackup
        case noPath
        case notAFullPath
        /// The path isn't one of the backup's folders or inside one. `folders`: what it holds, as the list names them.
        case notInBackup(folders: String)
        /// The browser has nothing ticked.
        case nothingTicked
        /// The browser's ticks name more separate items than one restic command carries (`RestoreSelection.itemLimit`).
        case tooManyItems
        /// A ticked item's path holds a character restic's command line can't carry (`RestoreSelection.Refusal`).
        case unsafeName
        /// The ticks can't make one restore for another reason (a path inside another, or not a path at all).
        case notRestorable

        /// What to say under the form. Nil when there is nothing wrong to point at, only something not yet filled in.
        public var sentence: String? {
            switch self {
            case .noBackup, .noPath, .nothingTicked: nil
            case .notAFullPath: "Enter the item’s full path, starting with /."
            case .notInBackup(let folders): "This backup doesn’t hold that path. It holds: \(folders)."
            case .tooManyItems:
                "That’s too many separate items for one restore. Tick the folder they’re in instead, and remove what you don’t want afterwards."
            case .unsafeName:
                "A ticked item’s path holds a character restic’s command line can’t carry safely. Tick a folder above it instead."
            case .notRestorable: "Restorey can’t make one restore of what’s ticked. Tick a folder above it instead."
            }
        }
    }

    /// What the form asks to restore from `snapshot`, or why Restore can't be pressed yet. `/` is everything. The path
    /// is read as meant (spaces around it and a trailing slash dropped, `~` taken as `home`) and otherwise goes to
    /// restic as given: restic matches it exactly, capitals included, and links aren't followed.
    public func selection(for snapshot: SnapshotEntry?, home: String) -> Result<RestoreSelection, Problem> {
        guard let snapshot else { return .failure(.noBackup) }
        var path = self.path.trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return .failure(.noPath) }
        // The top of the backup: everything in it.
        if path == "/" {
            return RestoreSelection(snapshotID: snapshot.id, path: nil).map(Result.success) ?? .failure(.noBackup)
        }
        if path == "~" {
            path = home
        } else if path.hasPrefix("~/") {
            path = home + path.dropFirst(1)
        }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        guard path.hasPrefix("/"), let selection = RestoreSelection(snapshotID: snapshot.id, path: path) else {
            return .failure(.notAFullPath)
        }
        let held = snapshot.paths.contains { folder in
            folder == "/" || path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
        }
        guard held else {
            return .failure(.notInBackup(folders: RestoreSnapshotList.folders(snapshot.paths, home: home)))
        }
        return .success(selection)
    }

    // MARK: A restore under way

    /// The line under the progress bar. restic counts folders with files, so the count is of "items".
    public static func progressText(_ state: RestoreState, backupRunning: Bool, locale: Locale) -> String {
        if state.waiting {
            return backupRunning ? "Waiting for this plan’s backup to finish…" : "Waiting for its turn with the repository…"
        }
        guard let progress = state.progress else { return "Starting…" }
        var parts: [String] = []
        if progress.totalFiles > 0 {
            parts.append(
                "\(RestoreText.number(progress.filesRestored, locale: locale)) of \(RestoreText.count(progress.totalFiles, locale: locale))")
        }
        if progress.totalBytes > 0 {
            parts.append(DisplayFormat.progress(done: progress.bytesRestored, of: progress.totalBytes, locale: locale))
        }
        return parts.isEmpty ? "Starting…" : parts.joined(separator: " · ")
    }

    /// restic's fraction, 0 to 1. Nil while waiting and until restic reports.
    public static func fraction(_ state: RestoreState) -> Double? {
        guard !state.waiting, let progress = state.progress else { return nil }
        return min(max(progress.percentDone, 0), 1)
    }

    /// The menu's note on a plan that is restoring.
    public static func menuLine(_ state: RestoreState) -> String {
        if state.waiting { return "Waiting to restore files" }
        guard let fraction = fraction(state) else { return "Restoring files" }
        return "Restoring files — \(Int((fraction * 100).rounded()))%"
    }
}
