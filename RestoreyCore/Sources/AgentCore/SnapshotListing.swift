import Foundation
import RestoreyCore

/// Reads `restic snapshots --json` output (one JSON array on one line): into what `adopt` reports, and into the
/// Restore Files list's entries. The one parser of that output.
enum SnapshotListing {
    struct Entry: Decodable {
        /// Nil when restic gives none: adoption then counts the snapshot as its oldest, and the list leaves it out.
        let time: String?
        let hostname: String
        let paths: [String]
        /// Nil only in a listing written without it (a test's); restic always gives one.
        let id: String?
        let tags: [String]?
        /// What the backup counted (restic 0.17 and later). Nil for an older snapshot.
        let summary: Summary?

        struct Summary: Decodable {
            let totalFilesProcessed: Int?
            let dirsNew: Int?
            let dirsChanged: Int?
            let dirsUnmodified: Int?

            private enum CodingKeys: String, CodingKey {
                case totalFilesProcessed = "total_files_processed", dirsNew = "dirs_new", dirsChanged = "dirs_changed"
                case dirsUnmodified = "dirs_unmodified"
            }

            /// Files and folders together, as `ls` lists them. Nil without a file count.
            var items: Int? {
                totalFilesProcessed.map { $0 + (dirsNew ?? 0) + (dirsChanged ?? 0) + (dirsUnmodified ?? 0) }
            }
        }
    }

    /// True for the line that carries the listing; restic prints nothing else starting with `[`.
    static func isListing(_ line: String) -> Bool { line.hasPrefix("[") }

    /// Every host, sorted; the paths of the newest snapshot whose host is `hostLabel` (empty when that
    /// host has none); and the total count. Throws when `line` is not a snapshot listing.
    static func report(from line: String, hostLabel: String) throws -> AdoptReport {
        let entries = try JSONDecoder().decode([Entry].self, from: Data(line.utf8))
        let newest = entries.filter { $0.hostname == hostLabel }
            .max { ($0.time.flatMap(date) ?? .distantPast) < ($1.time.flatMap(date) ?? .distantPast) }
        return AdoptReport(
            hosts: Set(entries.map(\.hostname)).sorted(),
            latestPathsForHost: newest?.paths ?? [],
            snapshotCount: entries.count)
    }

    /// The listing's snapshots for the Restore Files list, newest first, and how many were left out: one whose ID isn't
    /// `SnapshotEntry.isValidID` (it would go into a command a person pastes) or whose time can't be read (it would be
    /// listed at a date it wasn't made). Throws when `line` is not a snapshot listing.
    ///
    /// A snapshot is this plan's when it carries the plan's tag; from before this plan when it has no Restorey tag and
    /// is no later than the plan's adoption; otherwise another's. That is looser than `EarlierSnapshots`, which also
    /// wants the plan's own folders: this only describes a row, and removes nothing.
    static func entries(from line: String, plan: Plan) throws -> (entries: [SnapshotEntry], dropped: Int) {
        let listed = try JSONDecoder().decode([Entry].self, from: Data(line.utf8))
        let ownTag = "restorey:\(plan.id.uuidString)"
        let entries = listed.compactMap { entry -> SnapshotEntry? in
            guard let id = entry.id, SnapshotEntry.isValidID(id), let time = entry.time.flatMap(date) else { return nil }
            let tags = entry.tags ?? []
            let origin: SnapshotOrigin =
                if tags.contains(ownTag) {
                    .thisPlan
                } else if !tags.contains(where: { $0.hasPrefix("restorey:") }), let adoptedAt = plan.adoptedAt, time <= adoptedAt {
                    .beforeThisPlan
                } else {
                    .other
                }
            return SnapshotEntry(id: id, time: time, paths: entry.paths, origin: origin, itemCount: entry.summary?.items)
        }
        // Newest first; the ID settles two made in the same instant, so the order never depends on restic's.
        let sorted = entries.sorted { ($0.time, $0.id) > ($1.time, $1.id) }
        return (sorted, listed.count - entries.count)
    }

    /// restic writes RFC 3339 with up to nine fractional digits (`2026-11-11T03:11:48.216226123+10:30`);
    /// the formatter takes at most three, so the rest are dropped.
    static func date(_ text: String) -> Date? {
        var trimmed = text
        if let dot = text.firstIndex(of: "."),
            let end = text[text.index(after: dot)...].firstIndex(where: { !$0.isNumber })
        {
            let digits = text[text.index(after: dot)..<end].prefix(3)
            trimmed = String(text[..<dot]) + (digits.isEmpty ? "" : "." + digits) + String(text[end...])
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = trimmed.contains(".")
            ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter.date(from: trimmed)
    }
}
