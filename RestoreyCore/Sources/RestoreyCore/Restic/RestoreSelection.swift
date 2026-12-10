import Foundation

/// What a restore is asked for (designs of 8 Dec 2026): one snapshot, by its full ID, and either everything in it or
/// some of its folders and files, each by its absolute path in the snapshot.
///
/// All of it goes onto restic's command line, so it is checked here and nowhere else: a value of this type is safe to
/// build an invocation from. Decoding runs the same check, so nothing unchecked arrives over XPC.
public struct RestoreSelection: Codable, Sendable, Equatable {
    /// The snapshot's full ID (`SnapshotEntry.isValidID`).
    public let snapshotID: String
    /// The items' absolute paths in the snapshot, in the order given. Empty: everything.
    public let paths: [String]

    /// The most items one restore names. They all go on one command line (never in a pattern file, which restic
    /// reads differently: it expands `$NAME` and trims a line's spaces), so there is a most that fits.
    public static let itemLimit = 1000
    /// The most bytes of patterns one restore carries: well inside the system's limit on a command's arguments.
    public static let patternByteLimit = 200_000

    /// The one item's path. Nil for everything and for several.
    public var path: String? { paths.count == 1 ? paths[0] : nil }

    /// Everything (`path` nil or `/`), or one item.
    public init?(snapshotID: String, path: String?) {
        guard let path, path != "/" else {
            self.init(snapshotID: snapshotID, paths: [])
            return
        }
        self.init(snapshotID: snapshotID, paths: [path])
    }

    /// Nil for anything `checked` refuses.
    public init?(snapshotID: String, paths: [String]) {
        guard case .success(let checked) = Self.checked(snapshotID: snapshotID, paths: paths) else { return nil }
        self = checked
    }

    private init(unchecked snapshotID: String, paths: [String]) {
        self.snapshotID = snapshotID
        self.paths = paths
    }

    /// Why a selection can't be made, so the window says what is true rather than blaming the number of items.
    public enum Refusal: Error, Sendable, Equatable {
        /// The ID isn't a full one.
        case notASnapshotID
        /// More than `itemLimit` items.
        case tooManyItems
        /// A path that isn't absolute, or has an empty, `.` or `..` part or a trailing slash; `/` among several.
        case notAPath
        /// A path holding a control character, which restic's command line can't safely carry.
        case unsafeCharacter
        /// A path given twice, or one inside another (a folder stands for what is in it).
        case inside
        /// More than `patternByteLimit` bytes of patterns.
        case patternsTooLong
    }

    /// The selection, or why there is none. The count is checked before anything is walked, so a selection far over the
    /// limit costs nothing to refuse.
    public static func checked(snapshotID: String, paths: [String]) -> Result<RestoreSelection, Refusal> {
        guard SnapshotEntry.isValidID(snapshotID) else { return .failure(.notASnapshotID) }
        guard paths.count <= itemLimit else { return .failure(.tooManyItems) }
        for path in paths {
            guard path.hasPrefix("/"), path != "/" else { return .failure(.notAPath) }
            let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return .failure(.notAPath) }
            guard !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
                return .failure(.unsafeCharacter)
            }
        }
        // Sorted, a path inside another comes straight after it or after others inside it.
        let sorted = paths.sorted()
        var folder: String?
        for path in sorted {
            if let folder, path == folder || path.hasPrefix(folder + "/") { return .failure(.inside) }
            folder = path
        }
        let selection = RestoreSelection(unchecked: snapshotID, paths: paths)
        guard selection.includePatterns.reduce(0, { $0 + $1.utf8.count }) <= patternByteLimit else {
            return .failure(.patternsTooLong)
        }
        return .success(selection)
    }

    private enum CodingKeys: String, CodingKey { case snapshotID, path, paths }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .snapshotID)
        var paths = try c.decodeIfPresent([String].self, forKey: .paths) ?? []
        if let path = try c.decodeIfPresent(String.self, forKey: .path) { paths.append(path) }
        guard let checked = RestoreSelection(snapshotID: id, paths: paths) else {
            throw DecodingError.dataCorruptedError(
                forKey: .snapshotID, in: c, debugDescription: "Not a snapshot ID and paths a restore can use")
        }
        self = checked
    }

    /// One item keeps the shape it had before several could be asked for.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(snapshotID, forKey: .snapshotID)
        if paths.count == 1 {
            try c.encode(paths[0], forKey: .path)
        } else if !paths.isEmpty {
            try c.encode(paths, forKey: .paths)
        }
    }

    /// The one item's own name: its path's last part. Nil for everything and for several.
    public var itemName: String? { path.map(Self.name) }

    /// The deepest folder that holds every item, which restic takes as `<id>:<folder>` so the items arrive under the
    /// target laid out from there down: one item directly, several each at its place below the folder they share, so
    /// two of the same name can't collide. `/` when they share none. Nil for everything.
    public var sharedFolder: String? {
        guard var shared = paths.first.map(Self.parts)?.dropLast() else { return nil }
        for path in paths.dropFirst() {
            let parents = Self.parts(path).dropLast()
            var common = 0
            while common < shared.count, common < parents.count, shared[common] == parents[common] { common += 1 }
            shared = shared.prefix(common)
        }
        return "/" + shared.joined(separator: "/")
    }

    /// The `--include` pattern for each item, relative to `sharedFolder`: its parts below that folder, with the
    /// characters restic's patterns give a meaning (`\`, `*`, `?`, `[`; `internal/filter`, Go's `filepath.Match`) each
    /// escaped, so a pattern matches that item and no other. Empty for everything.
    public var includePatterns: [String] {
        guard let sharedFolder else { return [] }
        let skip = sharedFolder == "/" ? 0 : Self.parts(sharedFolder).count
        return paths.map { path in
            var pattern = ""
            for part in Self.parts(path).dropFirst(skip) {
                pattern.append("/")
                for character in part {
                    if #"\*?["#.contains(character) { pattern.append("\\") }
                    pattern.append(character)
                }
            }
            return pattern
        }
    }

    /// What History and the status keep of the selection (`RestoreItems`).
    public var items: RestoreItems {
        RestoreItems(
            snapshotID: snapshotID, sharedFolder: sharedFolder, count: paths.count,
            names: paths.prefix(RestoreItems.namesKept).map(Self.name))
    }

    private static func parts(_ path: String) -> [Substring] {
        path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
    }

    private static func name(_ path: String) -> String {
        String(path[path.index(after: path.lastIndex(of: "/")!)...])
    }
}

/// What a restore brought back, as History and the status keep it: the snapshot, how many items, the folder they
/// share and the first few names. Never the whole list, which can be a thousand paths: that travels once, in the
/// request, and is in the run's log.
public struct RestoreItems: Codable, Sendable, Equatable {
    /// The most names kept.
    public static let namesKept = 5

    public var snapshotID: String
    /// Nil for everything.
    public var sharedFolder: String?
    /// 0: everything in the snapshot.
    public var count: Int
    /// The first `namesKept` items' names.
    public var names: [String]

    public init(snapshotID: String, sharedFolder: String?, count: Int, names: [String]) {
        self.snapshotID = snapshotID
        self.sharedFolder = sharedFolder
        self.count = count
        self.names = names
    }

    /// The one item's name. Nil for everything and for several.
    public var itemName: String? { count == 1 ? names.first : nil }

    private enum CodingKeys: String, CodingKey { case snapshotID, sharedFolder, count, names, path }

    /// Also reads what the first build that restored wrote: one `path`, or none for everything.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        snapshotID = try c.decode(String.self, forKey: .snapshotID)
        if let count = try c.decodeIfPresent(Int.self, forKey: .count) {
            self.count = count
            sharedFolder = try c.decodeIfPresent(String.self, forKey: .sharedFolder)
            names = try c.decodeIfPresent([String].self, forKey: .names) ?? []
        } else if let path = try c.decodeIfPresent(String.self, forKey: .path),
            let selection = RestoreSelection(snapshotID: snapshotID, path: path)
        {
            self = selection.items
        } else {
            count = 0
            sharedFolder = nil
            names = []
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(snapshotID, forKey: .snapshotID)
        try c.encode(count, forKey: .count)
        try c.encodeIfPresent(sharedFolder, forKey: .sharedFolder)
        try c.encode(names, forKey: .names)
    }
}
