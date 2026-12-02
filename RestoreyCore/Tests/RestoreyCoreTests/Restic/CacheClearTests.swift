import Foundation
import Testing
@testable import RestoreyCore

/// Clearing restic's cache (release design, "Clear restic's cache"): what is in the folder goes, entry by entry, and
/// nothing else does: never the folder itself, never what a link in it points to. Real files in a temporary folder.
struct CacheClearTests {
    private let fm = FileManager.default

    /// A temporary folder holding `cache` (the folder cleared) and `outside` (a sibling it must never reach).
    private func makeRoot() throws -> (root: URL, cache: URL, outside: URL) {
        let root = fm.temporaryDirectory
            .appendingPathComponent("restorey-cacheclear-\(UUID().uuidString)", isDirectory: true)
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        return (root, cache, outside)
    }

    private func write(_ bytes: Int, to relative: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
    }

    private func contents(_ folder: URL) throws -> [String] {
        try fm.contentsOfDirectory(atPath: folder.path)
    }

    @Test func anEntryNameIsOnlyValidUTF8() {
        #expect(CacheClear.entryName([0x61, 0xFF]) == nil)
        #expect(CacheClear.entryName(Array("data".utf8)) == "data")
        #expect(CacheClear.entryName(Array("café-日本".utf8)) == "café-日本")
        // A truncated multi-byte sequence is invalid too, and an empty name decodes to an empty string.
        #expect(CacheClear.entryName([0xE6, 0x97]) == nil)
        #expect(CacheClear.entryName([]) == "")
    }

    @Test func itEmptiesTheFolderAndKeepsIt() throws {
        let (root, cache, _) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let id = String(repeating: "ab", count: 32)
        try write(100, to: "\(id)/data/00/0011", in: cache)
        try write(250, to: "\(id)/data/ff/ff22", in: cache)
        try write(30, to: "\(id)/index/3344", in: cache)
        try write(7, to: "CACHEDIR.TAG", in: cache)
        try fm.createDirectory(at: cache.appendingPathComponent("\(id)/snapshots"), withIntermediateDirectories: true)

        let freed = try CacheClear.clear(cache)

        #expect(freed == 387)
        var isDirectory: ObjCBool = false
        #expect(fm.fileExists(atPath: cache.path, isDirectory: &isDirectory), "the folder stays")
        #expect(isDirectory.boolValue)
        #expect(try contents(cache).isEmpty)
    }

    /// Review Focus 5: a link in the cache is removed as a link; what it points to is never touched.
    @Test func aLinkIsRemovedAndItsTargetIsNot() throws {
        let (root, cache, outside) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        try write(500, to: "keep.txt", in: outside)
        try write(10, to: "inside/file", in: cache)
        try fm.createSymbolicLink(at: cache.appendingPathComponent("folder-link"), withDestinationURL: outside)
        try fm.createSymbolicLink(
            at: cache.appendingPathComponent("inside/file-link"),
            withDestinationURL: outside.appendingPathComponent("keep.txt"))

        let freed = try CacheClear.clear(cache)

        #expect(freed == 10, "a link's target isn't counted")
        #expect(try contents(cache).isEmpty)
        #expect(try contents(outside) == ["keep.txt"])
        #expect(try Data(contentsOf: outside.appendingPathComponent("keep.txt")).count == 500)
    }

    @Test func aMissingFolderFreesNothing() throws {
        let (root, cache, _) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        try fm.removeItem(at: cache)

        #expect(try CacheClear.clear(cache) == 0)
        #expect(!fm.fileExists(atPath: cache.path), "a missing folder isn't made")
    }

    @Test func whatCannotBeRemovedIsReported() throws {
        let (root, cache, _) = try makeRoot()
        let locked = cache.appendingPathComponent("locked", isDirectory: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? fm.removeItem(at: root)
        }
        try write(40, to: "locked/stuck", in: cache)
        try write(60, to: "other/gone", in: cache)
        try write(5, to: "loose", in: cache)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)

        #expect {
            try CacheClear.clear(cache)
        } throws: { error in
            guard let incomplete = error as? CacheClear.Incomplete else { return false }
            return incomplete.freed == 65 && incomplete.paths == ["locked/stuck"]
                && "\(incomplete)".contains("locked/stuck")
        }
        #expect(try contents(cache) == ["locked"], "the rest is removed")
        #expect(try contents(locked) == ["stuck"])
    }

    /// A sub-folder that can't be opened is reported as not removed, never counted as removed.
    @Test func aSubfolderThatCannotBeListedIsReported() throws {
        let (root, cache, _) = try makeRoot()
        let sealed = cache.appendingPathComponent("sealed", isDirectory: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sealed.path)
            try? fm.removeItem(at: root)
        }
        try write(40, to: "sealed/inside", in: cache)
        try write(9, to: "other/gone", in: cache)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sealed.path)

        #expect {
            try CacheClear.clear(cache)
        } throws: { error in
            guard let incomplete = error as? CacheClear.Incomplete else { return false }
            return incomplete.freed == 9 && incomplete.paths == ["sealed"] && "\(incomplete)".contains("sealed")
        }
        #expect(try contents(cache) == ["sealed"], "the rest is removed")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sealed.path)
        #expect(try contents(sealed) == ["inside"], "what it holds is untouched")
    }

    /// The folder itself a link: refused, and neither the link nor what it points to is touched.
    @Test func aFolderThatIsALinkIsRefused() throws {
        let (root, cache, outside) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        try write(5, to: "keep", in: outside)
        try fm.removeItem(at: cache)
        try fm.createSymbolicLink(at: cache, withDestinationURL: outside)

        #expect(throws: CacheClear.Unreadable.self) { try CacheClear.clear(cache) }
        #expect(try contents(outside) == ["keep"])
    }
}
