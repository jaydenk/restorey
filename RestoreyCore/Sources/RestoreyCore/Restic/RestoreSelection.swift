import Foundation

/// What a restore is asked for (design of 8 Dec 2026): one snapshot, by its full ID, and either everything in it or
/// one folder or file, by its absolute path in the snapshot.
///
/// Both go onto restic's command line, so both are checked here and nowhere else: a value of this type is safe to
/// build an invocation from. Decoding runs the same check, so nothing unchecked arrives over XPC or from a record.
public struct RestoreSelection: Codable, Sendable, Equatable {
    /// The snapshot's full ID (`SnapshotEntry.isValidID`).
    public let snapshotID: String
    /// The item's absolute path in the snapshot. Nil: everything.
    public let path: String?

    /// Nil for an ID that isn't a full one, and for a path that isn't absolute or has an empty, `.` or `..` part, a
    /// trailing slash or a control character. `/` alone means everything, as no path does.
    public init?(snapshotID: String, path: String?) {
        guard SnapshotEntry.isValidID(snapshotID) else { return nil }
        self.snapshotID = snapshotID
        guard let path, path != "/" else {
            self.path = nil
            return
        }
        guard path.hasPrefix("/") else { return nil }
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
            !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
        else { return nil }
        self.path = path
    }

    private enum CodingKeys: String, CodingKey { case snapshotID, path }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .snapshotID)
        let path = try c.decodeIfPresent(String.self, forKey: .path)
        guard let checked = RestoreSelection(snapshotID: id, path: path) else {
            throw DecodingError.dataCorruptedError(
                forKey: .snapshotID, in: c, debugDescription: "Not a snapshot ID and path a restore can use")
        }
        self = checked
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(snapshotID, forKey: .snapshotID)
        try c.encodeIfPresent(path, forKey: .path)
    }

    /// The item's own name: the path's last part. Nil for everything.
    public var itemName: String? {
        path.map { String($0[$0.index(after: $0.lastIndex(of: "/")!)...]) }
    }

    /// The folder the item is in, which restic takes as `<id>:<subfolder>` so the item arrives directly under the
    /// target. `/` for an item at the top. Nil for everything.
    var subfolder: String? {
        guard let path else { return nil }
        let parent = path[..<path.lastIndex(of: "/")!]
        return parent.isEmpty ? "/" : String(parent)
    }

    /// The `--include` pattern for the item, relative to `subfolder`: its name, with the characters restic's patterns
    /// give a meaning (`\`, `*`, `?`, `[`; `internal/filter`, Go's `filepath.Match`) each escaped, so the pattern
    /// matches that name and no other.
    var includePattern: String? {
        guard let itemName else { return nil }
        var pattern = "/"
        for character in itemName {
            if #"\*?["#.contains(character) { pattern.append("\\") }
            pattern.append(character)
        }
        return pattern
    }
}
