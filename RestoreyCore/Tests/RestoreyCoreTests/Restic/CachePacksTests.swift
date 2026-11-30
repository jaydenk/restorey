import Foundation
import Testing
@testable import RestoreyCore

struct CachePacksTests {
    private func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-cachepacks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ bytes: Int, to relative: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
    }

    @Test func newFilesAreCounted() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(10, to: "ab/1", in: folder)
        let before = try #require(CachePacks.list(folder))
        try write(25, to: "cd/2", in: folder)
        let after = try #require(CachePacks.list(folder))
        #expect(after.sizes == ["ab/1": 10, "cd/2": 25])
        #expect(CachePacks.storedBytes(before: before, after: after) == 25)
    }

    @Test func filesRemovedDuringTheRunDontCount() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(10, to: "ab/1", in: folder)
        try write(20, to: "ab/2", in: folder)
        let before = try #require(CachePacks.list(folder))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("ab/2"))
        try write(7, to: "ef/3", in: folder)
        let after = try #require(CachePacks.list(folder))
        #expect(CachePacks.storedBytes(before: before, after: after) == 7)
    }

    @Test func aMissingFolderIsEmpty() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-cachepacks-missing-\(UUID().uuidString)")
        #expect(CachePacks.list(missing) == CachePacks(sizes: [:]))
    }

    @Test func anUnreadableFolderIsNil() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(10, to: "ab/1", in: folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        #expect(CachePacks.list(folder) == nil)
    }

    @Test func anEntryNeedsAPathUnderTheBaseAndAReadableSize() {
        #expect(CachePacks.entry(fullPath: "/b/ab/1", base: "/b", size: 10)?.0 == "ab/1")
        #expect(CachePacks.entry(fullPath: "/b/ab/1", base: "/b", size: 10)?.1 == 10)
        #expect(CachePacks.entry(fullPath: "/b/ab/1", base: "/b", size: nil) == nil)
        #expect(CachePacks.entry(fullPath: "/other/ab/1", base: "/b", size: 10) == nil)
        #expect(CachePacks.entry(fullPath: "/bb/ab/1", base: "/b", size: 10) == nil)
    }

    @Test func theDataFolderIsUnderTheRepositoryID() {
        let url = CachePacks.dataFolder(cacheDirectory: URL(fileURLWithPath: "/c"), repositoryID: "abc")
        #expect(url.path == "/c/abc/data")
    }

    @Test func repositoryIDFromCatConfig() {
        let id = String(repeating: "0123456789abcdef", count: 4)
        #expect(RepositoryConfig.id(fromCatConfig: #"{"version":2,"id":"\#(id)","chunker_polynomial":"3dea92648f6e83"}"#) == id)
        #expect(RepositoryConfig.id(fromCatConfig: #"{"id":"latest"}"#) == nil)
        #expect(RepositoryConfig.id(fromCatConfig: "not json") == nil)
        #expect(RepositoryConfig.id(fromCatConfig: #"{"version":2}"#) == nil)
        #expect(RepositoryConfig.id(fromCatConfig: #"{"id":"\#(id.uppercased())"}"#) == nil)
    }

    @Test func treeBlobsDecodes() throws {
        let with = #"{"message_type":"summary","files_new":1,"tree_blobs":12}"#
        let without = #"{"message_type":"summary","files_new":1}"#
        #expect(try JSONDecoder().decode(BackupSummary.self, from: Data(with.utf8)).treeBlobs == 12)
        #expect(try JSONDecoder().decode(BackupSummary.self, from: Data(without.utf8)).treeBlobs == 0)
    }
}
