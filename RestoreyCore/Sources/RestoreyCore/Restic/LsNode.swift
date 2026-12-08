import Foundation

/// One entry of a backup, as the browser needs it (design of 8 Dec 2026): where it sits in the tree, what it is, and
/// the three things a row shows. No path: an entry's path is its ancestors' names, from the order restic lists in.
public struct IndexEntry: Sendable, Equatable {
    public enum Kind: UInt8, Sendable {
        case folder = 0
        case file = 1
        case link = 2
        /// A device, pipe or socket.
        case other = 3
    }

    /// 1 for an entry at the top of the backup.
    public var depth: UInt16
    public var kind: Kind
    /// Bytes, for a file. 0 for anything else.
    public var size: Int64
    /// To the second.
    public var modified: Date
    public var name: String

    public init(depth: UInt16, kind: Kind, size: Int64, modified: Date, name: String) {
        self.depth = depth
        self.kind = kind
        self.size = size
        self.modified = modified
        self.name = name
    }
}

/// Reads one line of `restic ls --json` (restic 0.20.0: a snapshot line, then one `node` line per entry, depth-first
/// with names sorted) into an `IndexEntry`.
///
/// A home folder is over a million lines, so this is a scanner over the line's bytes, not a decoder: it walks the
/// top-level keys in whatever order they come, takes `name`, `type`, `path`, `size`, `mtime` and `struct_type`, and
/// skips every other value.
public enum LsNode {
    /// What one line of output is.
    public enum Line: Sendable, Equatable {
        /// A node, whole.
        case entry(IndexEntry)
        /// A whole object whose `struct_type` is `snapshot`: the line restic prints before the nodes.
        case snapshot
        /// Nothing but spaces, tabs and a carriage return.
        case blank
        /// Anything else: a node cut short or missing what the tree needs, a value that can't be read, or another kind
        /// of line restic 0.20 doesn't print.
        case unreadable
    }

    /// The entry on a node line. Nil for the snapshot line and for anything that isn't a whole node.
    public static func entry(fromLine line: ArraySlice<UInt8>) -> IndexEntry? {
        if case .entry(let entry) = read(line) { entry } else { nil }
    }

    public static func read(_ line: ArraySlice<UInt8>) -> Line {
        if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) { return .blank }
        var scanner = Scanner(bytes: line)
        guard scanner.take(UInt8(ascii: "{")) else { return .unreadable }
        var name: String?
        var kind: IndexEntry.Kind?
        var depth: Int?
        var size: Int64 = 0
        var modified: Date?
        var structType: String?
        scanner.skipSpace()
        if scanner.take(UInt8(ascii: "}")) { return .unreadable }
        while true {
            guard let key = scanner.string() else { return .unreadable }
            scanner.skipSpace()
            guard scanner.take(UInt8(ascii: ":")) else { return .unreadable }
            scanner.skipSpace()
            switch key {
            case "name":
                guard let value = scanner.string() else { return .unreadable }
                name = value
            case "type":
                guard let value = scanner.string() else { return .unreadable }
                switch value {
                case "dir": kind = .folder
                case "file": kind = .file
                case "symlink": kind = .link
                default: kind = .other
                }
            case "path":
                // A name can't hold a slash, so the path's slashes are its depth.
                guard let value = scanner.string() else { return .unreadable }
                depth = value.utf8.reduce(0) { $1 == UInt8(ascii: "/") ? $0 + 1 : $0 }
            case "size":
                guard let value = scanner.integer() else { return .unreadable }
                size = value
            case "mtime":
                guard let value = scanner.string(), let date = seconds(fromTimestamp: value) else { return .unreadable }
                modified = Date(timeIntervalSince1970: TimeInterval(date))
            case "struct_type":
                guard let value = scanner.string() else { return .unreadable }
                structType = value
            default:
                guard scanner.skipValue() else { return .unreadable }
            }
            scanner.skipSpace()
            if scanner.take(UInt8(ascii: ",")) {
                scanner.skipSpace()
                continue
            }
            guard scanner.take(UInt8(ascii: "}")) else { return .unreadable }
            break
        }
        // Only the end of the line says which it was: the keys come in any order.
        guard scanner.index == line.endIndex || line[scanner.index...].allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D })
        else { return .unreadable }
        if structType == "snapshot" { return .snapshot }
        guard structType == "node", let name, let kind, let depth, depth >= 1, depth <= Int(UInt16.max), let modified
        else { return .unreadable }
        return .entry(IndexEntry(
            depth: UInt16(depth), kind: kind, size: kind == .file ? max(size, 0) : 0, modified: modified, name: name))
    }

    /// Seconds since 1970 for restic's timestamp (`2026-12-08T14:05:58.46042782+10:30`, or with `Z`), by arithmetic:
    /// a date formatter is far too slow for a million lines. Fractions of a second are dropped.
    static func seconds(fromTimestamp text: String) -> Int64? {
        let bytes = Array(text.utf8)
        func number(_ range: Range<Int>) -> Int64? {
            guard range.upperBound <= bytes.count else { return nil }
            var value: Int64 = 0
            for byte in bytes[range] {
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int64(byte - 48)
            }
            return value
        }
        guard bytes.count >= 20, bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"), bytes[10] == UInt8(ascii: "T"),
            bytes[13] == UInt8(ascii: ":"), bytes[16] == UInt8(ascii: ":"),
            let year = number(0..<4), let month = number(5..<7), let day = number(8..<10), let hour = number(11..<13),
            let minute = number(14..<16), let second = number(17..<19), (1...12).contains(month), (1...31).contains(day)
        else { return nil }
        var index = 19
        if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
            index += 1
            while index < bytes.count, bytes[index] >= 48, bytes[index] <= 57 { index += 1 }
        }
        guard index < bytes.count else { return nil }
        var offset: Int64 = 0
        switch bytes[index] {
        case UInt8(ascii: "Z"):
            guard index + 1 == bytes.count else { return nil }
        case UInt8(ascii: "+"), UInt8(ascii: "-"):
            guard index + 6 == bytes.count, bytes[index + 3] == UInt8(ascii: ":"),
                let hours = number(index + 1..<index + 3), let minutes = number(index + 4..<index + 6)
            else { return nil }
            offset = (hours * 3600 + minutes * 60) * (bytes[index] == UInt8(ascii: "-") ? -1 : 1)
        default:
            return nil
        }
        // Days from 1970-01-01 to the civil date (Howard Hinnant's `days_from_civil`).
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        return days * 86_400 + hour * 3600 + minute * 60 + second - offset
    }

    /// A cursor over one line's bytes with just enough JSON to read the keys above and step over the rest.
    private struct Scanner {
        let bytes: ArraySlice<UInt8>
        var index: Int

        init(bytes: ArraySlice<UInt8>) {
            self.bytes = bytes
            index = bytes.startIndex
        }

        mutating func skipSpace() {
            while index < bytes.endIndex, bytes[index] == 0x20 || bytes[index] == 0x09 || bytes[index] == 0x0D { index += 1 }
        }

        mutating func take(_ byte: UInt8) -> Bool {
            guard index < bytes.endIndex, bytes[index] == byte else { return false }
            index += 1
            return true
        }

        /// A JSON string, its escapes undone. Nil when there isn't a whole, valid one here.
        mutating func string() -> String? {
            guard take(UInt8(ascii: "\"")) else { return nil }
            let start = index
            var plain = true
            while index < bytes.endIndex {
                let byte = bytes[index]
                if byte == UInt8(ascii: "\"") {
                    defer { index += 1 }
                    if plain { return String(validating: bytes[start..<index], as: UTF8.self) }
                    return Self.unescaped(bytes[start..<index])
                }
                if byte == UInt8(ascii: "\\") {
                    plain = false
                    index += 1
                }
                index += 1
            }
            return nil
        }

        private static func unescaped(_ raw: ArraySlice<UInt8>) -> String? {
            var out: [UInt8] = []
            out.reserveCapacity(raw.count)
            var index = raw.startIndex
            func hex(_ at: Int) -> UInt32? {
                guard at + 4 <= raw.endIndex else { return nil }
                return UInt32(String(decoding: raw[at..<at + 4], as: UTF8.self), radix: 16)
            }
            while index < raw.endIndex {
                let byte = raw[index]
                guard byte == UInt8(ascii: "\\") else {
                    out.append(byte)
                    index += 1
                    continue
                }
                guard index + 1 < raw.endIndex else { return nil }
                index += 2
                switch raw[index - 1] {
                case UInt8(ascii: "\""): out.append(UInt8(ascii: "\""))
                case UInt8(ascii: "\\"): out.append(UInt8(ascii: "\\"))
                case UInt8(ascii: "/"): out.append(UInt8(ascii: "/"))
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "u"):
                    guard var scalar = hex(index) else { return nil }
                    index += 4
                    if (0xD800...0xDBFF).contains(scalar) {
                        guard index + 6 <= raw.endIndex, raw[index] == UInt8(ascii: "\\"), raw[index + 1] == UInt8(ascii: "u"),
                            let low = hex(index + 2), (0xDC00...0xDFFF).contains(low)
                        else { return nil }
                        scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                        index += 6
                    }
                    guard let unicode = Unicode.Scalar(scalar) else { return nil }
                    out.append(contentsOf: Array(String(Character(unicode)).utf8))
                default:
                    return nil
                }
            }
            return String(validating: out, as: UTF8.self)
        }

        mutating func integer() -> Int64? {
            let start = index
            if index < bytes.endIndex, bytes[index] == UInt8(ascii: "-") { index += 1 }
            while index < bytes.endIndex, bytes[index] >= 48, bytes[index] <= 57 { index += 1 }
            guard index > start else { return nil }
            return Int64(String(decoding: bytes[start..<index], as: UTF8.self))
        }

        /// Steps over one value of any kind, nested ones included.
        mutating func skipValue() -> Bool {
            guard index < bytes.endIndex else { return false }
            switch bytes[index] {
            case UInt8(ascii: "\""):
                return string() != nil
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                var depth = 0
                while index < bytes.endIndex {
                    switch bytes[index] {
                    case UInt8(ascii: "\""):
                        guard string() != nil else { return false }
                        continue
                    case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                    case UInt8(ascii: "}"), UInt8(ascii: "]"):
                        depth -= 1
                        if depth == 0 {
                            index += 1
                            return true
                        }
                    default: break
                    }
                    index += 1
                }
                return false
            default:
                let start = index
                while index < bytes.endIndex, bytes[index] != UInt8(ascii: ","), bytes[index] != UInt8(ascii: "}") { index += 1 }
                return index > start
            }
        }
    }
}
