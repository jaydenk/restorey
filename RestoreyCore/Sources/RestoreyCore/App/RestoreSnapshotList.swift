import Foundation

/// The Restore Files window's list of backups for one plan (design of 7 Dec 2026): what is known of the repository's
/// snapshots, which one is chosen, and the words for each. The window's commands restore the chosen one
/// (`RestoreCommands.make(plan:secrets:snapshot:)`); until a list is here, and whenever one can't be had, nothing is
/// chosen and the commands restore the latest, as the recovery kit's do.
public struct RestoreSnapshotList: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// Asked for, not here yet. It may be waiting behind a backup.
        case fetching
        /// The snapshots under the plan's host label, newest first. Never empty.
        case listed([SnapshotEntry])
        /// No list, and the sentence that says why.
        case unavailable(String)
    }

    /// What came back from the request: the list, or the sentence for why there is none.
    public enum Answer: Sendable, Equatable {
        case list(SnapshotListReply)
        case failed(String)
    }

    public private(set) var planID: UUID
    public private(set) var state: State = .fetching
    /// The chosen snapshot's ID, one of the listed. Nil unless listed.
    public private(set) var selectedID: String?

    /// A list kept from last time is shown while the fresh one is fetched (`init(planID:kept:)`).
    public private(set) var refreshing = false
    /// Why the list shown, kept from last time, couldn't be checked against the repository. Nil once it has been.
    public private(set) var refreshProblem: String?

    public init(planID: UUID) {
        self.planID = planID
    }

    /// With the list the window last had for this plan, shown at once and chosen from as usual while the fresh one is
    /// fetched: a row may be of a backup tidied away since, and the fresh list then drops it. Nothing kept, or an
    /// empty list, fetches as a new list does.
    public init(planID: UUID, kept: SnapshotListReply?) {
        self.planID = planID
        guard let kept, !kept.entries.isEmpty else { return }
        arrived(.list(kept), for: planID)
        refreshing = true
    }

    /// The answer to the request made for `planID`. Ignored when this list is another plan's: the plan shown changed
    /// while it was being fetched. Chosen at first: the newest this plan made, or the newest of all if it made none.
    /// An answer after the first (the list can be asked for twice for one plan) keeps the choice already made, as long
    /// as the newer list still holds it.
    public mutating func arrived(_ answer: Answer, for planID: UUID) {
        guard planID == self.planID else { return }
        refreshing = false
        refreshProblem = nil
        // The fresh list couldn't be had: the one kept from last time stays, said to be from earlier.
        if case .failed(let sentence) = answer, case .listed = state {
            refreshProblem = "This list is from earlier and couldn’t be checked: \(sentence)"
            return
        }
        let kept = selectedID
        selectedID = nil
        switch answer {
        case .list(let reply) where reply.entries.isEmpty:
            state = .unavailable(Self.emptyText)
        case .list(let reply):
            state = .listed(reply.entries)
            selectedID =
                reply.entries.contains { $0.id == kept }
                ? kept : (reply.entries.first { $0.origin == .thisPlan } ?? reply.entries.first)?.id
        case .failed(let sentence):
            // The sentence says what went wrong, in the agent's words or the connection's; this adds what follows.
            state = .unavailable("\(sentence) These commands restore the latest backup instead.")
        }
    }

    /// Chooses a listed snapshot. Anything else is ignored.
    public mutating func select(_ id: String) {
        guard entries.contains(where: { $0.id == id }) else { return }
        selectedID = id
    }

    public struct Row: Sendable, Equatable, Identifiable {
        /// The snapshot's ID: two backups made in the same minute read alike and are still two rows.
        public var id: String
        public var when: String
        public var folders: String
        public var madeBy: String

        public init(id: String, when: String, folders: String, madeBy: String) {
            self.id = id
            self.when = when
            self.folders = folders
            self.madeBy = madeBy
        }
    }

    /// The listed snapshots as rows, newest first; none unless listed. Times are in the calendar's time zone.
    public func rows(home: String, calendar: Calendar, locale: Locale) -> [Row] {
        entries.map { entry in
            Row(
                id: entry.id, when: DisplayFormat.dateAndTime(entry.time, calendar: calendar, locale: locale),
                folders: Self.folders(entry.paths, home: home), madeBy: Self.madeBy(entry.origin))
        }
    }

    /// The chosen snapshot for the commands, with the date its row shows. Nil unless one is chosen.
    public func chosen(calendar: Calendar, locale: Locale) -> RestoreCommands.ChosenSnapshot? {
        guard let entry = entries.first(where: { $0.id == selectedID }) else { return nil }
        return .init(id: entry.id, when: DisplayFormat.dateAndTime(entry.time, calendar: calendar, locale: locale))
    }

    /// The chosen snapshot itself, for a restore from the app. Nil unless one is chosen.
    public var chosenEntry: SnapshotEntry? {
        entries.first { $0.id == selectedID }
    }

    private var entries: [SnapshotEntry] {
        if case .listed(let entries) = state { entries } else { [] }
    }

    // MARK: Words

    /// The line under the heading while the list is fetched. It takes a few seconds whatever else is running.
    public static let fetchingText = "Listing this plan’s backups…"

    public static let emptyText = "This repository has no backups from this Mac yet, so there’s nothing to choose."

    public static func madeBy(_ origin: SnapshotOrigin) -> String {
        switch origin {
        case .thisPlan: "this plan"
        case .beforeThisPlan: "before this plan"
        case .other: "another install or plan"
        }
    }

    /// A snapshot's folders in a few words: the home folder is "Home", a folder inside it goes by its name, and one
    /// outside it is written in full without its leading slash ("Volumes/Photos"). On whole path components:
    /// `/Users/samantha` isn't inside `/Users/sam`.
    public static func folders(_ paths: [String], home: String) -> String {
        let home = trimmed(home)
        return paths.map { path in
            let path = trimmed(path)
            if path == home { return "Home" }
            if path.hasPrefix(home + "/") { return String(path.split(separator: "/").last ?? "") }
            return path == "/" ? path : String(path.drop { $0 == "/" })
        }
        .joined(separator: ", ")
    }

    private static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
