import Foundation

/// One backup's contents in memory, for the Restore Files browser (design of 8 Dec 2026): each folder's children,
/// tick boxes, and search by name, with no call to restic or the agent.
///
/// Built once from the index (`SnapshotIndex.readPacked`) off the main actor, then only read. A home folder is about
/// 1.4 million entries, so there are no objects per entry: the index's columns, plus five more of the same length
/// worked out in one pass over restic's depth-first order.
public struct BackupTree: Sendable {
    /// An entry, by its place in the index. `root` is the backup itself, above every entry.
    public typealias Node = Int32
    public static let root: Node = -1

    private let index: PackedIndex
    private let parents: [Node]
    private let firstChildren: [Node]
    private let nextSiblings: [Node]
    /// The entry after the last one inside this entry: its subtree is `node + 1 ..< ends[node]`.
    private let ends: [Node]
    /// Bytes of every entry before this one, with the total at the end.
    private let bytesBefore: [Int64]
    /// Whether the entry can be named to restic by itself: its own name and every folder's above it are ones restic's
    /// command line carries (`canTick`). Worked out once here, since a row asks for every entry it shows.
    private let tickable: [Bool]
    /// Whether the entry is hidden or inside a hidden folder (`isConcealed`), worked out in the same pass: with hidden
    /// items not shown, search leaves these out, since showing one would need a hidden folder open in the columns.
    private let concealed: [Bool]

    public var count: Int { index.count }

    public init(entries: [IndexEntry]) {
        self.init(PackedIndex(entries: entries))
    }

    public init(_ index: PackedIndex) {
        let count = index.count
        var parents = [Node](repeating: Self.root, count: count)
        var firstChildren = [Node](repeating: -1, count: count)
        var nextSiblings = [Node](repeating: -1, count: count)
        var ends = [Node](repeating: 0, count: count)
        var bytesBefore = [Int64](repeating: 0, count: count + 1)
        var tickable = [Bool](repeating: false, count: count)
        var concealed = [Bool](repeating: false, count: count)
        // The open folders on the way down to the entry being read, and the newest child seen in each (and at the top).
        var stack: [Node] = []
        var lastChild: [Node] = [-1]
        var rootFirst: Node = -1
        for position in 0..<count {
            let node = Node(position)
            // An entry's depth says how many folders it is inside. One deeper than its place allows is taken as a
            // child of the entry before it; restic never prints one.
            let depth = min(max(Int(index.depths[position]), 1), stack.count + 1)
            while stack.count > depth - 1 {
                ends[Int(stack.removeLast())] = node
                lastChild.removeLast()
            }
            let parent = stack.last ?? Self.root
            parents[position] = parent
            let previous = lastChild[lastChild.count - 1]
            if previous >= 0 {
                nextSiblings[Int(previous)] = node
            } else if parent >= 0 {
                firstChildren[Int(parent)] = node
            } else {
                rootFirst = node
            }
            lastChild[lastChild.count - 1] = node
            stack.append(node)
            lastChild.append(-1)
            bytesBefore[position + 1] = bytesBefore[position] + index.sizes[position]
            // A folder comes before what is in it, so its answer is already here.
            tickable[position] = (parent < 0 || tickable[Int(parent)]) && Self.isSafeName(index.nameBytes(position))
            concealed[position] = (parent >= 0 && concealed[Int(parent)]) || Self.isHiddenName(index.nameBytes(position))
        }
        for open in stack { ends[Int(open)] = Node(count) }
        self.index = index
        self.parents = parents
        self.firstChildren = firstChildren
        self.nextSiblings = nextSiblings
        self.ends = ends
        self.bytesBefore = bytesBefore
        self.tickable = tickable
        self.concealed = concealed
        self.rootFirst = rootFirst
    }

    private let rootFirst: Node

    // MARK: Browsing

    public func entry(_ node: Node) -> IndexEntry { index.entry(Int(node)) }

    public func isFolder(_ node: Node) -> Bool {
        node == Self.root || index.kinds[Int(node)] == IndexEntry.Kind.folder.rawValue
    }

    public func parent(of node: Node) -> Node { node == Self.root ? Self.root : parents[Int(node)] }

    public func children(of node: Node) -> [Node] {
        var children: [Node] = []
        var child = node == Self.root ? rootFirst : firstChildren[Int(node)]
        while child >= 0 {
            children.append(child)
            child = nextSiblings[Int(child)]
        }
        return children
    }

    /// The entry's absolute path in the backup. `/` for the root.
    public func path(of node: Node) -> String {
        var parts: [ArraySlice<UInt8>] = []
        var current = node
        while current != Self.root {
            parts.append(index.nameBytes(Int(current)))
            current = parents[Int(current)]
        }
        guard !parts.isEmpty else { return "/" }
        var bytes: [UInt8] = []
        for part in parts.reversed() {
            bytes.append(UInt8(ascii: "/"))
            bytes.append(contentsOf: part)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The entry at an absolute path, compared byte for byte as restic stores names. Nil when the backup has none.
    public func node(atPath path: String) -> Node? {
        guard path.hasPrefix("/") else { return nil }
        var current = Self.root
        for part in path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true) {
            var child = current == Self.root ? rootFirst : firstChildren[Int(current)]
            while child >= 0, !index.nameBytes(Int(child)).elementsEqual(part) { child = nextSiblings[Int(child)] }
            guard child >= 0 else { return nil }
            current = child
        }
        return current
    }

    /// Whether the entry can be ticked by itself: one whose path restic's command line can safely carry
    /// (`RestoreSelection`), so neither its name nor any folder's above it holds a control character. A clean name
    /// inside a folder with such a name is restored only by ticking a folder above that one.
    public func canTick(_ node: Node) -> Bool {
        node == Self.root || tickable[Int(node)]
    }

    /// A name `RestoreSelection` takes: not empty, and no control character (general category Cc).
    private static func isSafeName(_ name: ArraySlice<UInt8>) -> Bool {
        var previous: UInt8 = 0
        for byte in name {
            // C0 controls and DEL, and the C1 controls (U+0080 to U+009F: `C2 80` to `C2 9F`).
            if byte < 0x20 || byte == 0x7F || (previous == 0xC2 && (0x80...0x9F).contains(byte)) { return false }
            previous = byte
        }
        return !name.isEmpty
    }

    /// Whether the entry's own name begins with a dot, as Finder takes a hidden file or folder to be. Its row is shown
    /// dimmed, marked "Hidden item"; ticking rules don't change (a ticked folder covers its hidden contents).
    public func isHidden(_ node: Node) -> Bool {
        node != Self.root && Self.isHiddenName(index.nameBytes(Int(node)))
    }

    /// Hidden, or inside a hidden folder: what can't be seen in the columns while hidden items aren't shown.
    public func isConcealed(_ node: Node) -> Bool {
        node != Self.root && concealed[Int(node)]
    }

    private static func isHiddenName(_ name: ArraySlice<UInt8>) -> Bool {
        name.first == UInt8(ascii: ".")
    }

    private func end(of node: Node) -> Node { node == Self.root ? Node(count) : ends[Int(node)] }

    /// Whether `node` is somewhere inside `ancestor` (not the same entry). Everything is inside the root.
    public func isInside(_ node: Node, _ ancestor: Node) -> Bool {
        ancestor == Self.root ? node != Self.root : node > ancestor && node < ends[Int(ancestor)]
    }

    // MARK: Ticks

    public enum TickState: Sendable, Equatable {
        case ticked
        case clear
        /// A folder with some of what is in it ticked.
        case mixed
    }

    public struct Totals: Sendable, Equatable {
        /// Entries ticked, folders and what is in them included.
        public var items: Int
        public var bytes: Int64

        public init(items: Int, bytes: Int64) {
            self.items = items
            self.bytes = bytes
        }
    }

    /// What is ticked, kept as the fewest entries that say it: a ticked folder stands for everything in it, and a
    /// folder whose every tickable child is ticked is the folder. So the set stays small however much it covers, and
    /// is what a restore is asked for (`selectedPaths`).
    public struct Ticks: Sendable, Equatable {
        /// No entry here is inside another.
        private var roots: Set<Node> = []

        public init() {}

        public var isEmpty: Bool { roots.isEmpty }
        /// The whole backup is ticked.
        public var isEverything: Bool { roots.contains(BackupTree.root) }
        /// How many separate entries a restore would name.
        public var count: Int { roots.count }

        /// Whether `node` is itself one of the entries the ticks are kept as (ticked, and not through a folder above).
        func isRoot(_ node: Node) -> Bool { roots.contains(node) }

        public func state(of node: Node, in tree: BackupTree) -> TickState {
            var current = node
            while true {
                if roots.contains(current) { return .ticked }
                if current == BackupTree.root { break }
                current = tree.parents[Int(current)]
            }
            return roots.contains { tree.isInside($0, node) } ? .mixed : .clear
        }

        public mutating func set(_ node: Node, ticked: Bool, in tree: BackupTree) {
            if ticked { tick(node, in: tree) } else { untick(node, in: tree) }
        }

        private mutating func tick(_ node: Node, in tree: BackupTree) {
            guard tree.canTick(node), state(of: node, in: tree) != .ticked else { return }
            roots = roots.filter { !tree.isInside($0, node) }
            roots.insert(node)
            // A folder whose every tickable child is now ticked is itself ticked, and so on up.
            var current = node
            while current != BackupTree.root {
                let parent = tree.parents[Int(current)]
                let siblings = tree.children(of: parent)
                guard tree.canTick(parent), siblings.allSatisfy({ roots.contains($0) || !tree.canTick($0) }) else { break }
                for sibling in siblings { roots.remove(sibling) }
                roots.insert(parent)
                current = parent
            }
        }

        private mutating func untick(_ node: Node, in tree: BackupTree) {
            // An entry that can't be ticked by itself can't be unticked by itself either: giving way to its siblings
            // would name paths restic can't carry.
            guard tree.canTick(node) else { return }
            if roots.remove(node) != nil { return }
            // Ticked through a folder above it: that folder gives way to everything in it but the way down to this.
            var ancestors: [Node] = []
            var current = node
            var covering: Node?
            while current != BackupTree.root {
                current = tree.parents[Int(current)]
                ancestors.append(current)
                if roots.contains(current) {
                    covering = current
                    break
                }
            }
            guard let covering else {
                // Not ticked itself: whatever is ticked inside it goes.
                roots = roots.filter { !tree.isInside($0, node) }
                return
            }
            roots.remove(covering)
            var keepOut = node
            for ancestor in ancestors {
                for child in tree.children(of: ancestor) where child != keepOut && tree.canTick(child) { roots.insert(child) }
                keepOut = ancestor
            }
        }

        /// The ticked entries' paths, in the backup's order: what a restore names. Empty when nothing is ticked and
        /// when everything is (`isEverything`).
        public func selectedPaths(in tree: BackupTree) -> [String] {
            guard !isEverything else { return [] }
            return roots.sorted().map(tree.path(of:))
        }

        public func totals(in tree: BackupTree) -> Totals {
            var totals = Totals(items: 0, bytes: 0)
            for node in roots {
                let start = node == BackupTree.root ? 0 : Int(node)
                let end = Int(tree.end(of: node))
                totals.items += end - start
                totals.bytes += tree.bytesBefore[end] - tree.bytesBefore[start]
            }
            return totals
        }

        /// The same ticks in another backup's tree, where it has those paths. `dropped`: ticked entries it hasn't.
        public func carried(from tree: BackupTree, to other: BackupTree) -> (ticks: Ticks, dropped: Int) {
            var carried = Ticks()
            var dropped = 0
            for node in roots.sorted() {
                if let match = other.node(atPath: tree.path(of: node)), other.canTick(match) {
                    carried.tick(match, in: other)
                } else {
                    dropped += 1
                }
            }
            return (carried, dropped)
        }
    }

    // MARK: Search

    /// Entries whose name contains `text`, ignoring case and accents, in the backup's order, at most `limit`.
    public func search(_ text: String, limit: Int) -> [Node] {
        scan(for: text, limit: limit).nodes
    }

    /// A search's answer, and what it cost: how many entries it looked at, and whether it was stopped (for the app's
    /// log, which never carries the text searched for).
    public struct Scan: Sendable, Equatable {
        public var nodes: [Node]
        /// Entries whose names were looked at.
        public var scanned: Int
        /// Stopped by `isCancelled` before the end: `nodes` are only those found so far.
        public var cancelled: Bool

        public init(nodes: [Node], scanned: Int, cancelled: Bool) {
            self.nodes = nodes
            self.scanned = scanned
            self.cancelled = cancelled
        }
    }

    /// How many entries a scan reads between asks of `isCancelled`: often enough that an obsolete search stops within
    /// a millisecond or so, seldom enough that asking costs nothing next to reading 1.4 million names.
    public static let cancellationStride = 4096

    /// `search`, with what it cost. `includingHidden` false leaves out hidden entries and what is inside hidden folders
    /// (`isConcealed`), counting the limit over what is left. `isCancelled` is asked every `cancellationStride` entries:
    /// a search the window no longer wants (the text changed) stops there rather than reading every name.
    public func scan(
        for text: String, limit: Int, includingHidden: Bool = true, isCancelled: () -> Bool = { false }
    ) -> Scan {
        let needle = Self.folded(text.trimmingCharacters(in: .whitespaces))
        guard !needle.isEmpty, limit > 0 else { return Scan(nodes: [], scanned: 0, cancelled: false) }
        let needleBytes = Array(needle.utf8)
        let needleIsASCII = needleBytes.allSatisfy { $0 < 0x80 }
        var found: [Node] = []
        var scratch: [UInt8] = []
        var scanned = 0
        var cancelled = false
        index.names.withUnsafeBufferPointer { names in
            for position in 0..<index.count {
                if position > 0, position % Self.cancellationStride == 0, isCancelled() {
                    cancelled = true
                    return
                }
                scanned += 1
                if !includingHidden, concealed[position] { continue }
                let start = Int(index.nameOffsets[position])
                let end = Int(index.nameOffsets[position + 1])
                guard end - start >= 1 else { continue }
                let name = UnsafeBufferPointer(rebasing: names[start..<end])
                let matches: Bool
                if !name.contains(where: { $0 >= 0x80 }) {
                    matches = needleIsASCII && Self.asciiContains(name, needleBytes)
                } else if Self.foldLatin(name, into: &scratch) {
                    // Accented Latin letters, precomposed or as a letter and a combining mark (as macOS stores names).
                    matches = needleIsASCII && scratch.withUnsafeBufferPointer { Self.asciiContains($0, needleBytes) }
                } else {
                    // Another script, or a letter the quick table doesn't know: folded as text.
                    matches = Self.folded(String(decoding: name, as: UTF8.self)).contains(needle)
                }
                if matches {
                    found.append(Node(position))
                    if found.count == limit { return }
                }
            }
        }
        return Scan(nodes: found, scanned: scanned, cancelled: cancelled)
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// `needle` (already lower-case ASCII) in an all-ASCII name, ignoring the name's case.
    private static func asciiContains(_ name: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool {
        guard name.count >= needle.count else { return false }
        let first = needle[0]
        for start in 0...(name.count - needle.count) {
            guard lowered(name[start]) == first else { continue }
            var offset = 1
            while offset < needle.count, lowered(name[start + offset]) == needle[offset] { offset += 1 }
            if offset == needle.count { return true }
        }
        return false
    }

    /// Base letters for U+00C0 to U+00FF (`C3 80` to `C3 BF`), 0 where there is none (`×`, `÷`) or folding keeps the
    /// letter (`Æ`, `Ø`, `ß`, `Ð`, `Þ`).
    private static let latin1Bases: [UInt8] = Array(
        "aaaaaa\0ceeeeiiii\0nooooo\0\0uuuuy\0\0aaaaaa\0ceeeeiiii\0nooooo\0\0uuuuy\0y".utf8)

    /// Writes `name` into `out` as lower-case ASCII with accents dropped, the way `folded` would, when every
    /// non-ASCII character in it is a Latin-1 accented letter or a combining mark. False when it holds anything
    /// else, and the caller folds it as text.
    private static func foldLatin(_ name: UnsafeBufferPointer<UInt8>, into out: inout [UInt8]) -> Bool {
        out.removeAll(keepingCapacity: true)
        var index = 0
        while index < name.count {
            let byte = name[index]
            if byte < 0x80 {
                out.append(lowered(byte))
                index += 1
                continue
            }
            guard index + 1 < name.count else { return false }
            let next = name[index + 1]
            switch byte {
            case 0xC3 where (0x80...0xBF).contains(next):
                let base = latin1Bases[Int(next - 0x80)]
                guard base != 0 else { return false }
                out.append(base)
            // U+0300 to U+036F, the combining marks: dropped.
            case 0xCC where (0x80...0xBF).contains(next), 0xCD where (0x80...0xAF).contains(next):
                break
            default:
                return false
            }
            index += 2
        }
        return true
    }

    private static func lowered(_ byte: UInt8) -> UInt8 {
        byte >= 65 && byte <= 90 ? byte + 32 : byte
    }
}
