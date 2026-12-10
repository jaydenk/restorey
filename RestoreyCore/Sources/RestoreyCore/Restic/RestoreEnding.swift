import Foundation

/// The app's request to restore (design of 8 Dec 2026). The destination isn't in it: the agent chooses that.
public struct RestoreRequest: Codable, Sendable, Equatable {
    public var planID: UUID
    public var selection: RestoreSelection
    /// When the backup was made, as the app's list of backups gave it. The agent doesn't hold it; it goes only into
    /// the new folder's name and the report, so a wrong value can mislabel a folder and nothing else.
    public var snapshotTime: Date

    public init(planID: UUID, selection: RestoreSelection, snapshotTime: Date) {
        self.planID = planID
        self.selection = selection
        self.snapshotTime = snapshotTime
    }
}

/// One item a restore couldn't bring back, by its full path in the backup, with restic's first message about it.
public struct RestoreFailedItem: Codable, Sendable, Equatable {
    public var path: String
    public var message: String

    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }
}

/// The items a restore that failed outright had already reported it couldn't bring back (`RestoreEnding.failed`).
public struct RestoreFailedItems: Codable, Sendable, Equatable {
    public var items: [RestoreFailedItem]
    /// Failed items beyond the ones kept.
    public var more: Int

    public init(items: [RestoreFailedItem], more: Int) {
        self.items = items
        self.more = more
    }
}

/// How a restore ended. JSON: Swift's synthesised shape (`{"restored":{"items":5,"bytes":10}}`, `{"cancelled":{}}`).
public enum RestoreEnding: Codable, Sendable, Equatable {
    /// Counts are restic's, of items: folders are among them.
    case restored(items: Int, bytes: Int)
    /// The backup holds nothing at the path asked for.
    case nothingThere
    /// restic went on past items it couldn't restore, and may have left a failed file in place with wrong content.
    /// `more`: failed items beyond the ones kept.
    case withFailures(items: Int, failed: [RestoreFailedItem], more: Int)
    case cancelled
    /// Stopped by something other than Cancel: the Mac shut down, the plan was deleted, the agent died.
    case interrupted
    /// The sentence for why. `failedItems`: what restic had reported it couldn't restore before it stopped, when it
    /// had (a fatal error part-way). Optional, so a stored ending from before it existed still reads, and an earlier
    /// build reading a newer one ignores it.
    case failed(String, failedItems: RestoreFailedItems? = nil)

    /// The most failed items an ending keeps. It is stored in the plan's history and sent with every status.
    public static let failedItemLimit = 200

    /// Everything asked for came back. Any other ending that leaves something in the restore's folder leaves less than
    /// was asked for, or a file that isn't right, and the folder's name says so (`PlanRunner.settle`).
    public var isComplete: Bool {
        if case .restored = self { true } else { false }
    }

    /// The items to list under the ending: those restic couldn't restore, whether it went on past them or then stopped.
    public var failedItems: RestoreFailedItems? {
        switch self {
        case .withFailures(_, let failed, let more): RestoreFailedItems(items: failed, more: more)
        case .failed(_, let failedItems): failedItems
        case .restored, .nothingThere, .cancelled, .interrupted: nil
        }
    }

    /// The outcome the restore's History record carries, given the step's: History reads the record, and restic exits
    /// 0 when it found nothing to restore and names only a count of errors when items failed.
    public func recordOutcome(from outcome: RunOutcome) -> RunOutcome {
        var exitCode: Int32 = 0
        if case .failed(let code, _) = outcome { exitCode = code }
        switch self {
        case .nothingThere:
            return .failed(exitCode: exitCode, reason: "Nothing at that path in this backup")
        case .withFailures(_, let failed, let more):
            let count = failed.count + more
            return .failed(exitCode: exitCode, reason: "\(count) \(count == 1 ? "item" : "items") couldn’t be restored")
        case .restored, .cancelled, .interrupted, .failed:
            return outcome
        }
    }

    /// Reads the ending from the step's outcome and what restic printed.
    /// - Parameters:
    ///   - summary: restic's restore summary. A restore that restores nothing prints one with no counts, which isn't
    ///     read as a summary at all (`ResticMessageParser`), so nil with a success is "nothing there".
    ///   - errors: restic's `error` lines. Only those about an item of the restore count as failed items: restic also
    ///     prints its backend's complaints, with no item.
    ///   - failureSentence: what to say for a failure that isn't one of the cases above.
    public static func read(
        outcome: RunOutcome, summary: RestoreSummary?, errors: [ResticItemError], droppedErrors: Int,
        exitErrorMessage: String?, selection: RestoreSelection, missing: [String] = [], failureSentence: String
    ) -> RestoreEnding {
        switch outcome {
        case .cancelled: return .cancelled
        case .paused, .interrupted, .stoppedBySystem: return .interrupted
        default: break
        }
        var failed: [RestoreFailedItem] = []
        var seen: Set<String> = []
        var more = 0
        for error in errors where error.during == "restore" {
            guard let item = error.item, seen.insert(item).inserted else { continue }
            if failed.count < failedItemLimit {
                failed.append(RestoreFailedItem(path: fullPath(of: item, in: selection), message: error.message))
            } else {
                more += 1
            }
        }
        // An item restic was asked for and didn't bring back, without a word: an `--include` that matches nothing is
        // no error to restic. The runner looks for each one afterwards (`RestoreFolder.missing`).
        if case .success = outcome {
            for path in missing where seen.insert("missing:" + path).inserted {
                if failed.count < failedItemLimit {
                    failed.append(RestoreFailedItem(path: path, message: notInBackup))
                } else {
                    more += 1
                }
            }
        }
        if !failed.isEmpty {
            // Nothing arrived at all and nothing but absences to report: the plain "nothing there".
            if case .success = outcome, (summary?.filesRestored ?? 0) == 0, failed.allSatisfy({ $0.message == notInBackup }) {
                return .nothingThere
            }
            // restic went on past the failed items to the end only when it exits 0 or with its own count of them. Any
            // other ending stopped it part-way, with more than the failed items left behind: the restore failed.
            let wentOn = if case .success = outcome { true } else { isItemErrorsEnding(outcome, exitErrorMessage) }
            guard wentOn else {
                return .failed(failureSentence, failedItems: RestoreFailedItems(items: failed, more: more + droppedErrors))
            }
            return .withFailures(items: summary?.filesRestored ?? 0, failed: failed, more: more + droppedErrors)
        }
        switch outcome {
        case .success:
            guard let summary, summary.filesRestored > 0 else { return .nothingThere }
            return .restored(items: summary.filesRestored, bytes: summary.bytesRestored)
        case .failed:
            if let exitErrorMessage, isPathNotThere(exitErrorMessage) { return .nothingThere }
            return .failed(failureSentence)
        default:
            return .failed(failureSentence)
        }
    }

    /// What a failed item says when restic was asked for it and the backup didn't hold it.
    public static let notInBackup = "Not in this backup"

    /// restic 0.20.0 names an item relative to the folder it was given (`<id>:<folder>`), with a leading slash.
    private static func fullPath(of item: String, in selection: RestoreSelection) -> String {
        guard let folder = selection.sharedFolder, folder != "/" else { return item }
        return folder + item
    }

    /// restic 0.20.0's ending of a restore that went on past items it couldn't restore: `cmd_restore.go` counts them
    /// and returns `errors.Fatalf("There were %d errors\n", totalErrors)` after the restore finished, so exit 1 with
    /// that message. A fatal error part-way returns restic's own error instead, also exit 1 (`restic restore --help`:
    /// "Exit status is 1 if there was any error"), so the message is what tells the two apart. The failed fixture
    /// (`restore-failed.stderr.ndjson`) is the vendored restic's.
    static func isItemErrorsEnding(_ outcome: RunOutcome, _ exitErrorMessage: String?) -> Bool {
        guard case .failed(exitCode: 1, _) = outcome, let message = exitErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return false }
        return message.wholeMatch(of: /Fatal: There were \d+ errors/) != nil
    }

    /// restic 0.20.0's two messages for a folder it can't follow to (`path <p>: not found`, `path <p>: not a
    /// directory`): a part of the path before the last isn't in the backup, or is a file. Its wording, so
    /// `RestoreRunnerTests` pins both against the vendored restic.
    static func isPathNotThere(_ message: String) -> Bool {
        message.hasPrefix("path ") && (message.hasSuffix(": not found") || message.hasSuffix(": not a directory"))
    }
}

/// A restore that has ended: what was asked, where it went and how it ended. Kept in the plan's history
/// (`PlanRunHistory.lastRestore`) until the plan's next restore starts, so the window can show it later.
public struct RestoreReport: Codable, Sendable, Equatable {
    public var items: RestoreItems
    public var snapshotTime: Date
    /// The folder as it is now named. Nil when it was removed, or never made.
    public var destination: String?
    public var startedAt: Date
    public var endedAt: Date
    public var ending: RestoreEnding

    public init(
        items: RestoreItems, snapshotTime: Date, destination: String?, startedAt: Date, endedAt: Date,
        ending: RestoreEnding
    ) {
        self.items = items
        self.snapshotTime = snapshotTime
        self.destination = destination
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.ending = ending
    }
}

/// A restore under way, in the plan's status.
public struct RestoreState: Codable, Sendable, Equatable {
    public var items: RestoreItems
    public var startedAt: Date
    /// Still waiting its turn in the repository's queue, behind a backup or another repository action.
    public var waiting: Bool
    /// restic's latest progress. Nil until it reports any.
    public var progress: RestoreStatus?

    public init(items: RestoreItems, startedAt: Date, waiting: Bool, progress: RestoreStatus? = nil) {
        self.items = items
        self.startedAt = startedAt
        self.waiting = waiting
        self.progress = progress
    }
}
