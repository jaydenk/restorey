import Foundation

/// The Restore Files window's words (design of 8 Dec 2026): why Restore can't be pressed for what is ticked in the
/// browser (`RestoreBrowser.selection`), and the lines for a restore under way. The browser is the only way to say what
/// to restore (owner, 9 Dec 2026); the restore itself is the agent's (`RestoreRequest`).
public enum RestoreForm {
    public enum Problem: Error, Sendable, Equatable {
        /// No backup is chosen, or the browser doesn't show its contents (they are being read, or can't be).
        case noBackup
        /// The browser has nothing ticked.
        case nothingTicked
        /// The browser's ticks name more separate items than one restic command carries (`RestoreSelection.itemLimit`).
        case tooManyItems
        /// A ticked item's path holds a character restic's command line can't carry (`RestoreSelection.Refusal`).
        case unsafeName
        /// The ticks can't make one restore for another reason (a path inside another, or not a path at all).
        case notRestorable

        /// What to say under the browser. Nil when there is nothing wrong to point at, only something not yet done.
        public var sentence: String? {
            switch self {
            case .noBackup, .nothingTicked: nil
            case .tooManyItems:
                "That’s too many separate items for one restore. Tick the folder they’re in instead, and remove what you don’t want afterwards."
            case .unsafeName:
                "A ticked item’s path holds a character restic’s command line can’t carry safely. Tick a folder above it instead."
            case .notRestorable: "Restorey can’t make one restore of what’s ticked. Tick a folder above it instead."
            }
        }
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
