import Foundation
import Synchronization
import Testing
@testable import AgentCore
@testable import RestoreyCore

/// What a backup read whole (owner, 26 Nov 2026: build 846's backup read 16 GB from disk to add 2.7 GB). restic reads
/// every new or changed file from start to end, including one whose date changed but whose bytes didn't, and its
/// verbose line says neither how big the file is nor what it read (`data_size` is only new data, restic 0.20.0
/// `internal/archiver/file_saver.go`). So the agent looks each one's size up as its line arrives.
struct FilesReadTests {
    private func item(_ action: String, _ path: String, added: Int64 = 0) -> ResticMessage {
        .verboseStatus(VerboseItem(action: action, item: path, dataSizeInRepo: added))
    }

    /// New and changed files count, even one that added nothing; folders, unchanged items and other lines don't.
    @Test func newAndChangedFilesAreMeasuredBiggestFirst() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-read-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sizes = ["small": 10, "big": 3000, "touched": 500]
        for (name, size) in sizes { try Data(count: size).write(to: dir.appendingPathComponent(name)) }
        let path = { (name: String) in dir.appendingPathComponent(name).path }

        let collector = FilesReadCollector(gate: FilesReadGate())
        collector.collect(item("new", path("small"), added: 10))
        collector.collect(item("modified", path("big"), added: 3000))
        collector.collect(item("modified", path("touched")))
        collector.collect(item("modified", dir.path + "/"))
        collector.collect(item("unchanged", path("small")))
        collector.collect(item("new", path("gone")))
        collector.collect(.verboseStatus(VerboseItem(action: "scan_finished", item: "", dataSizeInRepo: 0)))
        collector.collect(.unparseable("x"))

        let read = try #require(await collector.measure(deadline: 10))
        #expect(read.totalBytes == 3510)
        #expect(read.files == 3)
        #expect(read.biggest.map(\.path) == [path("big"), path("touched"), path("small")])
        #expect(read.biggest.map(\.bytes) == [3000, 500, 10])
        #expect(read.notFound == 1)
        #expect(read.notMeasured == 0)
    }

    /// The look-up happens while restic runs, just after it read the file, while the kernel still has the file's
    /// details in memory. After a walk of 1.36 million files it doesn't (26 Nov 2026: `kern.maxvnodes` 263168), and
    /// looking 37017 files up after the backup took longer than 10 s.
    @Test func eachFileIsLookedUpAsItsLineArrives() async {
        let looked = Atomic(false)
        let collector = FilesReadCollector(size: { _ in looked.store(true, ordering: .sequentiallyConsistent); return 1 }, gate: FilesReadGate())
        collector.collect(item("new", "/s/a"))
        for _ in 0..<100 where !looked.load(ordering: .sequentiallyConsistent) { try? await Task.sleep(for: .milliseconds(50)) }
        let lookedBeforeTheEnd = looked.load(ordering: .sequentiallyConsistent)
        #expect(lookedBeforeTheEnd)
        _ = await collector.measure(deadline: 10)
    }

    @Test func pathsPastTheLimitAreCountedNotMeasured() async {
        let collector = FilesReadCollector(limit: 2, size: { _ in 1 }, gate: FilesReadGate())
        for name in ["a", "b", "c"] { collector.collect(item("new", "/s/\(name)")) }
        let read = await collector.measure(deadline: 10)
        #expect(read?.files == 2)
        #expect(read?.notMeasured == 1)
    }

    /// A file system that stops answering holds up only the look-ups: what was measured by the deadline is reported,
    /// and the rest are counted.
    @Test func aLookUpThatHangsLeavesTheRestNotMeasured() async {
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let collector = FilesReadCollector(
            size: { path in
                if path == "/s/stuck" { release.wait() }
                return 1
            }, gate: FilesReadGate())
        for name in ["a", "stuck", "c"] { collector.collect(item("new", "/s/\(name)")) }
        let read = await collector.measure(deadline: 0.3)
        #expect(read?.files == 1)
        #expect(read?.totalBytes == 1)
        #expect(read?.notMeasured == 2)
    }

    /// At most one look-up thread is ever stuck: while an earlier backup's is still waiting on the disk, the next
    /// backup measures nothing and says so.
    @Test func anEarlierLookUpStillWaitingMeansNoMeasurement() async {
        let gate = FilesReadGate()
        let release = DispatchSemaphore(value: 0)
        let first = FilesReadCollector(size: { _ in release.wait(); return 1 }, gate: gate)
        first.collect(item("new", "/s/stuck"))
        _ = await first.measure(deadline: 0.1)

        let second = FilesReadCollector(size: { _ in 1 }, gate: gate)
        second.collect(item("new", "/s/b"))
        #expect(await second.measure(deadline: 1) == nil)
        release.signal()
    }

    @Test func nothingReadIsNothingToSay() async {
        #expect(await FilesReadCollector(gate: FilesReadGate()).measure(deadline: 10) == FilesRead(totalBytes: 0, files: 0, biggest: []))
    }

    @Test func theLineSaysWhatWasReadAndTheBiggest() {
        let read = FilesRead(
            totalBytes: 14_200_000_000, files: 17789,
            biggest: [.init(path: "/Users/k/VM.img", bytes: 8_000_000_000), .init(path: "/Users/k/a.sqlite", bytes: 88_000_000)],
            notFound: 12, notMeasured: 0)
        #expect(FilesRead.logLine(read)
            == "Files read whole (new or changed): 14 GB in 17789 files, by their size as restic read them (12 no longer there); "
                + "biggest: /Users/k/VM.img 8 GB, /Users/k/a.sqlite 88 MB")
        #expect(FilesRead.logLine(FilesRead(totalBytes: 5, files: 1, biggest: [.init(path: "/a", bytes: 5)], notMeasured: 3))
            == "Files read whole (new or changed): 5 B in 1 files, by their size as restic read them (3 more not measured); biggest: /a 5 B")
        #expect(FilesRead.logLine(nil)
            == "Files read whole (new or changed): not measured, an earlier backup’s look-up is still waiting on the disk")
        #expect(FilesRead.logLine(FilesRead(totalBytes: 0, files: 0, biggest: []))
            == "Files read whole (new or changed): none")
    }
}
