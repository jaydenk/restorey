import Darwin
import Foundation
import Synchronization
import Testing
import TestSupport
@testable import RestoreyCore

/// What restic cost the Mac, for the run log (owner, 25 Nov 2026: is a backup's walk of 1.66 million files spent on the
/// processor or waiting for the disk?). `Process` reaps restic the moment it exits, which discards its usage, so the
/// agent reads it while restic runs and keeps the last reading.
struct ProcessUsageTests {
    /// `proc_pid_rusage` gives processor time in Mach ticks on Apple silicon, not nanoseconds: the reading of this test
    /// process must agree with `getrusage`, which uses its own units, read just before and just after.
    @Test func aReadingAgreesWithTheKernelsOtherClock() throws {
        func selfSeconds() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
            return seconds(usage.ru_utime) + seconds(usage.ru_stime)
        }
        let before = selfSeconds()
        let reading = try #require(ProcessUsage.read(pid: getpid()))
        let after = selfSeconds()
        // getrusage rounds to the microsecond and the two clocks tick separately: allow a millisecond either side.
        #expect(reading.processorSeconds >= before - 0.001)
        #expect(reading.processorSeconds <= after + 0.001)
        #expect(reading.processStart > 0)
    }

    @Test func noProcessNoReading() {
        // pid 0 is the kernel, which proc_pid_rusage refuses; a pid past the limit has no process.
        #expect(ProcessUsage.read(pid: 999_999) == nil)
    }

    /// A pid freed by restic's exit may already be another process's: a reading whose start time differs from the
    /// first one is that other process, and is never kept.
    @Test func aReadingOfALaterProcessOnTheSamePidIsNotKept() {
        let readings = Mutex([usage(start: 1, user: 2), usage(start: 2, user: 50)])
        let clock = Mutex(0.0)
        let sampler = ProcessUsageSampler(
            pid: 42, read: { _ in readings.withLock { $0.isEmpty ? nil : $0.removeFirst() } },
            now: { clock.withLock { $0 } })
        sampler.sample(force: true)
        clock.withLock { $0 = 5 }
        sampler.sample(force: true)
        #expect(sampler.latest == usage(start: 1, user: 2))
    }

    /// At most one reading a second from status lines (restic sends two), and always one for the summary, which restic
    /// prints just before it exits.
    @Test func statusLinesReadAtMostOnceASecondAndTheSummaryAlways() {
        let reads = Mutex(0)
        let clock = Mutex(0.0)
        let sampler = ProcessUsageSampler(
            pid: 42,
            read: { _ in
                reads.withLock { $0 += 1 }
                return usage(start: 1, user: Double(reads.withLock { $0 }))
            },
            now: { clock.withLock { $0 } })
        sampler.sample(force: false)
        clock.withLock { $0 = 0.5 }
        sampler.sample(force: false)
        #expect(reads.withLock { $0 } == 1)
        clock.withLock { $0 = 1.0 }
        sampler.sample(force: false)
        #expect(reads.withLock { $0 } == 2)
        clock.withLock { $0 = 1.2 }
        sampler.sample(force: true)
        #expect(reads.withLock { $0 } == 3)
        #expect(sampler.latest?.userSeconds == 3)
    }

    @Test func aReadingThatFailsKeepsTheLastOne() {
        let readings = Mutex<[ProcessUsage?]>([usage(start: 1, user: 2), nil])
        let sampler = ProcessUsageSampler(pid: 42, read: { _ in readings.withLock { $0.removeFirst() } }, now: { 0 })
        sampler.sample(force: true)
        sampler.sample(force: true)
        #expect(sampler.latest == usage(start: 1, user: 2))
    }

    /// Under the vendored restic: a small backup reports what it used, read by its summary.
    @Test(.runsRestic) func realResticsBackupReportsWhatItUsed() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        try "hello".write(to: repo.source.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try await repo.initialise()
        let run = try await repo.run(.backup)
        #expect(run.termination.exitCode == 0, "\(run.termination.stderrTail)")
        // Read by its summary, unless restic exited before the drain thread got there (likelier under load): then an
        // earlier reading marked incomplete, or none. Never a complete 0, which is what this test once caught.
        if let reading = run.termination.usage, reading.complete {
            #expect(reading.usage.processorSeconds > 0)
        }
    }

    /// The reading at spawn is taken before restic has done anything: alone, it is no figure.
    @Test func theStartReadingAloneIsNoFigure() {
        let readings = Mutex<[ProcessUsage?]>([usage(start: 1, user: 0.001), nil])
        let sampler = ProcessUsageSampler(pid: 42, read: { _ in readings.withLock { $0.removeFirst() } }, now: { 0 })
        sampler.sampleStart()
        sampler.sample(force: true)
        #expect(sampler.result == nil)
    }

    @Test func aReadingAtTheSummaryIsComplete() {
        let readings = Mutex<[ProcessUsage?]>([usage(start: 1, user: 0.001), usage(start: 1, user: 3)])
        let sampler = ProcessUsageSampler(pid: 42, read: { _ in readings.withLock { $0.removeFirst() } }, now: { 0 })
        sampler.sampleStart()
        sampler.sample(force: true)
        #expect(sampler.result == .init(usage: usage(start: 1, user: 3), complete: true))
    }

    /// restic gone by its summary: the last status line's reading stands, marked incomplete.
    @Test func aMissedSummaryLeavesTheLastStatusReadingIncomplete() {
        let readings = Mutex<[ProcessUsage?]>([usage(start: 1, user: 0.001), usage(start: 1, user: 2), nil])
        let clock = Mutex(0.0)
        let sampler = ProcessUsageSampler(
            pid: 42, read: { _ in readings.withLock { $0.removeFirst() } }, now: { clock.withLock { $0 } })
        sampler.sampleStart()
        clock.withLock { $0 = 1 }
        sampler.sample(force: false)
        sampler.sample(force: true)
        #expect(sampler.result == .init(usage: usage(start: 1, user: 2), complete: false))
    }

    /// The other drain thread's status reading arriving after the summary's doesn't undo it.
    @Test func aLateStatusReadingKeepsTheSummarysComplete() {
        let readings = Mutex<[ProcessUsage?]>([usage(start: 1, user: 0.001), usage(start: 1, user: 3), usage(start: 1, user: 3)])
        let clock = Mutex(0.0)
        let sampler = ProcessUsageSampler(
            pid: 42, read: { _ in readings.withLock { $0.removeFirst() } }, now: { clock.withLock { $0 } })
        sampler.sampleStart()
        sampler.sample(force: true)
        clock.withLock { $0 = 2 }
        sampler.sample(force: false)
        #expect(sampler.result == .init(usage: usage(start: 1, user: 3), complete: true))
    }

    private static func usage(start: UInt64, user: Double) -> ProcessUsage {
        ProcessUsage(userSeconds: user, systemSeconds: 0, diskBytesRead: 0, diskBytesWritten: 0, processStart: start)
    }

    private func usage(start: UInt64, user: Double) -> ProcessUsage { Self.usage(start: start, user: user) }
}
