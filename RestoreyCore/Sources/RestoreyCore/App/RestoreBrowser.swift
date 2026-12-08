import Foundation

/// The Restore Files window's browser (design of 8 Dec 2026, "The window"): the chosen backup's contents in
/// Finder-style columns, tick boxes, search by name, and what a restore of the ticked items is asked for.
///
/// Every rule lives here, with no window: the model only asks the agent for the index, opens it off the main actor
/// and hands the tree in (`arrived`), and the views only read rows. An answer for a backup that is no longer the one
/// chosen is ignored, by snapshot ID. Choosing another backup holds the ticks and the open place as paths (never the
/// old tree, which can be a hundred megabytes) and carries them over when the new backup's contents arrive.
public struct RestoreBrowser: Sendable {
    public typealias Node = BackupTree.Node

    public enum Contents: Sendable {
        /// No backup's contents asked for yet (`backupChanged` hasn't been called). Never `reading`: nothing would
        /// answer, and the window would say "Reading…" for ever.
        case notAsked
        /// Asked for; the agent is reading them (its progress is in the status: `progressText`).
        case reading
        case ready(BackupTree)
        /// They can't be shown, and the sentence for why.
        case unavailable(String)

        public var unavailableSentence: String? {
            if case .unavailable(let sentence) = self { sentence } else { nil }
        }
    }

    /// The backup whose contents are shown or awaited.
    public private(set) var snapshotID: String?
    public private(set) var contents: Contents = .notAsked
    /// The open folders, the backup's top first: each column lists the children of one.
    public private(set) var columns: [Node] = []
    /// A file chosen in the last column, marked there. Nil when the last thing chosen was a folder.
    public private(set) var chosenFile: Node?
    public private(set) var ticks = BackupTree.Ticks()
    /// Ticked items the backup just chosen doesn't have, left out when the ticks were carried over.
    public private(set) var dropped = 0
    /// What a restore of the ticks from `snapshotID` is asked for (`selection`), worked out once each time the ticks or
    /// the contents change (`refreshSelection`): the window asks on every render, and building the paths of tens of
    /// thousands of ticked entries each time would make it lag.
    private var tickedSelection: Result<RestoreSelection, RestoreForm.Problem> = .failure(.noBackup)

    /// Each column's children, worked out once when it opens: a folder can hold 10,000 entries, and the views read
    /// them on every change.
    private var columnChildren: [[Node]] = []
    private var held: Held?
    private let home: String
    private let locale: Locale

    /// What carries from one backup to the next, by path.
    private struct Held: Sendable {
        var everything: Bool
        var paths: [String]
        var place: String?
    }

    public init(home: String, locale: Locale) {
        self.home = home
        self.locale = locale
    }

    public var tree: BackupTree? {
        if case .ready(let tree) = contents { tree } else { nil }
    }

    // MARK: The backup chosen

    /// Another backup was chosen: its contents are to be read. The ticks and the open place are held (those already
    /// held stay, if the backup before never arrived) and the search's results go; its text stays.
    public mutating func backupChanged(to snapshotID: String) {
        guard snapshotID != self.snapshotID else { return }
        if let tree {
            held = Held(
                everything: ticks.isEverything, paths: ticks.isEverything ? [] : ticks.selectedPaths(in: tree),
                place: (chosenFile ?? columns.last).map(tree.path(of:)))
        }
        self.snapshotID = snapshotID
        contents = .reading
        columns = []
        columnChildren = []
        chosenFile = nil
        ticks = BackupTree.Ticks()
        dropped = 0
        searchResults = nil
        searchCapped = false
        refreshSelection()
    }

    /// The contents of `snapshotID`, read. Opens at the place held from the backup before, or the nearest folder
    /// above it this backup has; else at the home folder when the backup holds it, with the folders above it there to
    /// go up; else at the top. Held ticks are carried where this backup has the same paths.
    public mutating func arrived(_ tree: BackupTree, for snapshotID: String) {
        guard snapshotID == self.snapshotID else { return }
        contents = .ready(tree)
        ticks = BackupTree.Ticks()
        dropped = 0
        if let held {
            if held.everything {
                ticks.set(BackupTree.root, ticked: true, in: tree)
            } else {
                for path in held.paths {
                    if let node = tree.node(atPath: path), tree.canTick(node) {
                        ticks.set(node, ticked: true, in: tree)
                    } else {
                        dropped += 1
                    }
                }
            }
        }
        let place = held?.place ?? home
        held = nil
        open(Self.nearest(place, in: tree))
        refreshSelection()
    }

    /// The contents of `snapshotID` couldn't be had. Held ticks stay held for the next backup chosen.
    public mutating func failed(_ sentence: String, for snapshotID: String) {
        guard snapshotID == self.snapshotID else { return }
        contents = .unavailable(sentence)
        refreshSelection()
    }

    /// Try Again: the contents are being asked for afresh.
    public mutating func retry() {
        guard case .unavailable = contents else { return }
        contents = .reading
    }

    private static func nearest(_ path: String, in tree: BackupTree) -> Node {
        var parts = path.split(separator: "/", omittingEmptySubsequences: true)
        while !parts.isEmpty {
            if let node = tree.node(atPath: "/" + parts.joined(separator: "/")) { return node }
            parts.removeLast()
        }
        return BackupTree.root
    }

    // MARK: Columns

    /// Shows `node` in the columns: a folder opens as the last column, a file is marked in its folder's. Columns that
    /// were deeper go.
    public mutating func open(_ node: Node) {
        guard let tree, Self.isNode(node, in: tree) else { return }
        let folder = tree.isFolder(node) ? node : tree.parent(of: node)
        chosenFile = tree.isFolder(node) ? nil : node
        var chain: [Node] = [folder]
        while chain[0] != BackupTree.root { chain.insert(tree.parent(of: chain[0]), at: 0) }
        // The columns that stay as they were keep their children.
        var kept = 0
        while kept < min(chain.count, columns.count), chain[kept] == columns[kept] { kept += 1 }
        columnChildren = Array(columnChildren.prefix(kept)) + chain.dropFirst(kept).map(tree.children(of:))
        columns = chain
    }

    /// The entries in a column, in the backup's order.
    public func children(inColumn column: Int) -> [Node] {
        columnChildren.indices.contains(column) ? columnChildren[column] : []
    }

    private static func isNode(_ node: Node, in tree: BackupTree) -> Bool {
        node == BackupTree.root || (node >= 0 && Int(node) < tree.count)
    }

    // MARK: Ticks

    /// Ticks or unticks an entry. One that can’t be ticked by itself (`BackupTree.canTick`) is left as it is.
    public mutating func toggle(_ node: Node) {
        guard let tree, node != BackupTree.root, Self.isNode(node, in: tree), tree.canTick(node) else { return }
        ticks.set(node, ticked: ticks.state(of: node, in: tree) != .ticked, in: tree)
        refreshSelection()
    }

    /// "3 items ticked, 1.2 GB": every entry the ticks cover, folders and what is in them.
    public var summary: String {
        guard let tree, !ticks.isEmpty else { return "Nothing ticked" }
        let totals = ticks.totals(in: tree)
        return "\(RestoreText.count(totals.items, locale: locale)) ticked, \(DisplayFormat.size(totals.bytes, locale: locale))"
    }

    public var droppedText: String? {
        guard dropped > 0 else { return nil }
        let count = RestoreText.number(dropped, locale: locale)
        return dropped == 1
            ? "1 ticked item isn’t in this backup, so it was left out."
            : "\(count) ticked items aren’t in this backup, so they were left out."
    }

    /// What a restore of the ticked items from `snapshotID` is asked for, or why there is none. As worked out when the
    /// ticks last changed, so it costs nothing however often it is asked.
    public func selection(snapshotID: String) -> Result<RestoreSelection, RestoreForm.Problem> {
        snapshotID == self.snapshotID ? tickedSelection : .failure(.noBackup)
    }

    /// Works out `tickedSelection` for the ticks and contents as they are now.
    private mutating func refreshSelection() {
        tickedSelection = Self.selection(of: ticks, in: tree, snapshotID: snapshotID)
    }

    /// The count comes first: ticks over the item limit are refused without building a single path.
    private static func selection(
        of ticks: BackupTree.Ticks, in tree: BackupTree?, snapshotID: String?
    ) -> Result<RestoreSelection, RestoreForm.Problem> {
        guard let tree, let snapshotID else { return .failure(.noBackup) }
        let paths: [String]
        if ticks.isEverything {
            paths = []
        } else {
            guard !ticks.isEmpty else { return .failure(.nothingTicked) }
            guard ticks.count <= RestoreSelection.itemLimit else { return .failure(.tooManyItems) }
            paths = ticks.selectedPaths(in: tree)
        }
        return RestoreSelection.checked(snapshotID: snapshotID, paths: paths).mapError(problem(for:))
    }

    /// What the window says for a selection restic can't be given. Only its size is "too many items": a tickable
    /// entry's path is one restic's command line carries (`BackupTree.canTick`), so anything else means the ticks and
    /// that rule disagree, and is said as it is.
    public static func problem(for refusal: RestoreSelection.Refusal) -> RestoreForm.Problem {
        switch refusal {
        case .notASnapshotID: .noBackup
        case .tooManyItems, .patternsTooLong: .tooManyItems
        case .unsafeCharacter: .unsafeName
        case .notAPath, .inside: .notRestorable
        }
    }

    // MARK: Rows

    /// What the rows' dates are written with: made once per window, since a date formatter is slow to make.
    public struct RowFormat {
        public let locale: Locale
        let calendar: Calendar
        let now: Date
        private let dayAndMonth: DateFormatter
        private let date: DateFormatter

        public init(calendar: Calendar, locale: Locale, now: Date) {
            self.locale = locale
            self.calendar = calendar
            self.now = now
            dayAndMonth = Self.formatter("dMMM", calendar: calendar, locale: locale)
            date = Self.formatter("dMMMy", calendar: calendar, locale: locale)
        }

        /// "2 Dec" this year, "1 Jan 1970" otherwise.
        func modified(_ when: Date) -> String {
            calendar.isDate(when, equalTo: now, toGranularity: .year) ? dayAndMonth.string(from: when) : date.string(from: when)
        }

        private static func formatter(_ template: String, calendar: Calendar, locale: Locale) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.setLocalizedDateFormatFromTemplate(template)
            return formatter
        }
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public var id: Node
        /// The name as shown: a control character in it is written as its visible symbol.
        public var name: String
        public var kind: IndexEntry.Kind
        /// A file's size and modified date. Nil for anything else.
        public var size: String?
        public var modified: String?
        public var tick: BackupTree.TickState
        public var canTick: Bool
        /// Why there is no tick box. Nil when there is one.
        public var cantTickReason: String?
        /// The way down in the columns, or the file chosen.
        public var isOpen: Bool
        /// In search results, the folder it is in ("~/Documents"). Nil in the columns.
        public var folder: String?
        public var accessibilityLabel: String
    }

    public static let cantTickReason =
        "This name holds a character restic’s command line can’t carry safely. Tick the folder it’s in to restore it."

    /// Why there is no box on an entry inside a folder whose own name restic's command line can't carry: ticking the
    /// folder it is in can't be done either.
    public static let folderAboveCantTickReason =
        "A folder above this one has a name holding a character restic’s command line can’t carry safely. Tick a folder above that one to restore it."

    /// One entry's row. Made for each row as it is shown, never for a whole folder at once.
    public func row(_ node: Node, format: RowFormat) -> Row {
        guard let tree, node != BackupTree.root, Self.isNode(node, in: tree) else {
            return Row(
                id: node, name: "", kind: .other, size: nil, modified: nil, tick: .clear, canTick: false,
                cantTickReason: nil, isOpen: false, folder: nil, accessibilityLabel: "")
        }
        let entry = tree.entry(node)
        let name = Self.shown(entry.name)
        let isFile = entry.kind == .file
        let size = isFile ? DisplayFormat.size(entry.size, locale: format.locale) : nil
        let tick = ticks.state(of: node, in: tree)
        let canTick = tree.canTick(node)
        let isOpen = node == chosenFile || columns.dropFirst().contains(node)
        var label = [name, Self.kindWord(entry.kind)]
        if let size { label.append(size) }
        if canTick {
            switch tick {
            case .ticked: label.append("ticked")
            case .clear: label.append("not ticked")
            case .mixed: label.append("partly ticked")
            }
        } else {
            label.append(tick == .ticked ? "restored with its folder" : "can’t be ticked by itself")
        }
        return Row(
            id: node, name: name, kind: entry.kind, size: size, modified: isFile ? format.modified(entry.modified) : nil,
            tick: tick, canTick: canTick, cantTickReason: canTick ? nil : cantTickReason(node, in: tree), isOpen: isOpen,
            folder: nil, accessibilityLabel: label.joined(separator: ", "))
    }

    /// An entry that can't be ticked by itself: its own name is the trouble when its folder can be ticked, and a folder
    /// above it otherwise.
    private func cantTickReason(_ node: Node, in tree: BackupTree) -> String {
        tree.canTick(tree.parent(of: node)) ? Self.cantTickReason : Self.folderAboveCantTickReason
    }

    /// A column's rows. For tests and small folders: the views make each row as it is shown (`row`).
    public func rows(in column: Int, format: RowFormat) -> [Row] {
        children(inColumn: column).map { row($0, format: format) }
    }

    private static func kindWord(_ kind: IndexEntry.Kind) -> String {
        switch kind {
        case .folder: "folder"
        case .file: "file"
        case .link: "link"
        case .other: "item"
        }
    }

    /// C0 controls and DEL as their Control Pictures (`␊` for a newline), any other control as `�`: a row stays one
    /// line and the name still shows where the odd character is.
    static func shown(_ name: String) -> String {
        var shown = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            switch scalar.value {
            case 0x00..<0x20: shown.append(Unicode.Scalar(0x2400 + scalar.value)!)
            case 0x7F: shown.append("\u{2421}")
            case 0x80..<0xA0: shown.append("\u{FFFD}")
            default: shown.append(scalar)
            }
        }
        return String(shown)
    }

    /// A folder's path as a row names it: inside the home folder from `~`.
    private func folderText(_ path: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    // MARK: Search

    /// The most results shown. Search asks for one more, to know there were more.
    public static let searchLimit = 500

    /// What is typed in the search field. Cleared, the results go.
    public var searchText = "" {
        didSet {
            if !isSearching {
                searchResults = nil
                searchCapped = false
            }
        }
    }

    /// The newest search's results for the backup shown, at most `searchLimit`. Nil until it has answered. Results
    /// for the text before stay while a newer search runs, so the list doesn't blank on every key.
    public private(set) var searchResults: [Node]?
    public private(set) var searchCapped = false

    public var isSearching: Bool { !Self.trimmed(searchText).isEmpty }

    /// Entries whose name holds `text`, ignoring case and accents, one more than `searchLimit` at most. It scans every
    /// name (1.4 million in a home folder): run it off the main actor.
    public static func search(_ tree: BackupTree, _ text: String) -> [Node] {
        tree.search(text, limit: searchLimit + 1)
    }

    /// A search's answer. Taken only when it is for the text in the field now and the backup shown.
    public mutating func searchFound(_ nodes: [Node], for text: String, in snapshotID: String) {
        guard tree != nil, snapshotID == self.snapshotID, isSearching, Self.trimmed(text) == Self.trimmed(searchText)
        else { return }
        searchResults = Array(nodes.prefix(Self.searchLimit))
        searchCapped = nodes.count > Self.searchLimit
    }

    public var searchCappedText: String? {
        searchCapped
            ? "Showing the first \(RestoreText.number(Self.searchLimit, locale: locale)) matches. Type more of the name to narrow them."
            : nil
    }

    /// One result's row, with the folder it is in. Made for each row as it is shown.
    public func searchRow(_ node: Node, format: RowFormat) -> Row {
        var row = row(node, format: format)
        guard let tree, node != BackupTree.root, Self.isNode(node, in: tree) else { return row }
        row.isOpen = false
        row.folder = folderText(tree.path(of: tree.parent(of: node)))
        return row
    }

    /// The results as rows. For tests: the views make each row as it is shown (`searchRow`).
    public func searchRows(format: RowFormat) -> [Row] {
        (searchResults ?? []).map { searchRow($0, format: format) }
    }

    /// A search result chosen: shown in the columns, and the search put away.
    public mutating func reveal(_ node: Node) {
        searchText = ""
        open(node)
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces)
    }

    // MARK: Words

    /// The line in place of the columns while the contents are read. Nil once they aren't being read. Progress for
    /// another backup (a read the setting started) says nothing about this one.
    public func progressText(_ indexing: IndexProgress?) -> String? {
        guard case .reading = contents else { return nil }
        let lead = "Reading this backup’s contents…"
        guard let indexing, indexing.snapshotID == snapshotID, indexing.read > 0 else { return lead }
        if let expected = indexing.expected, expected >= indexing.read {
            return "\(lead) \(RestoreText.number(indexing.read, locale: locale)) of about \(about(expected)) items"
        }
        return "\(lead) \(RestoreText.count(indexing.read, locale: locale))"
    }

    /// The backup's own count, which is "about": two figures ("85,000"), or millions to one decimal ("1.4 million").
    private func about(_ count: Int) -> String {
        var rounded = count
        if count >= 100 {
            var magnitude = 1
            while count / magnitude >= 100 { magnitude *= 10 }
            rounded = Int((Double(count) / Double(magnitude)).rounded()) * magnitude
        }
        guard rounded >= 1_000_000 else { return RestoreText.number(rounded, locale: locale) }
        let millions = (Double(count) / 100_000).rounded() / 10
        return "\(millions.formatted(.number.locale(locale).precision(.fractionLength(0...1)))) million"
    }

    /// The sentence in place of the columns when they can't be shown, leading to the path field under it.
    public var unavailableText: String? {
        contents.unavailableSentence.map { "\($0) You can still restore a folder or file by typing its path." }
    }

    /// The agent said the index was in place but the app couldn't open it (removed or damaged since).
    public static func sentence(for error: SnapshotIndexError) -> String {
        "Restorey couldn’t open what it read of this backup’s contents."
    }
}
