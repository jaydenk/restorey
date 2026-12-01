import Foundation
import Testing
import TestSupport
@testable import AgentCore
@testable import RestoreyCore

/// The size of restic's cache folder in Diagnostics: measured at most once an hour, and never reported as 0 for a
/// folder that couldn't be read.
struct CacheSizeMeterTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-cache-meter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func meter(_ folder: URL, _ clock: ManualClock) -> CacheSizeMeter {
        CacheSizeMeter(directory: folder, now: {
            start.addingTimeInterval(TimeInterval(clock.now.offset.components.seconds))
        })
    }

    private static func write(_ folder: URL, _ name: String, bytes: Int) throws {
        let file = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: file)
    }

    @Test func theFirstCallMeasuresTheWholeFolder() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.write(folder, "abc/data/ab/pack1", bytes: 1000)
        try Self.write(folder, "abc/index/idx", bytes: 234)
        let meter = Self.meter(folder, ManualClock())
        #expect(await meter.bytes == nil)
        await meter.measureIfDue()
        #expect(await meter.bytes == 1234)
    }

    @Test func aSecondCallWithinTheHourDoesNotMeasureAgain() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.write(folder, "a", bytes: 100)
        let clock = ManualClock()
        let meter = Self.meter(folder, clock)
        await meter.measureIfDue()
        try Self.write(folder, "b", bytes: 50)
        clock.advance(by: .seconds(30 * 60))
        await meter.measureIfDue()
        #expect(await meter.bytes == 100)
        clock.advance(by: .seconds(31 * 60))
        await meter.measureIfDue()
        #expect(await meter.bytes == 150)
    }

    /// After a prune, which is what shrinks the cache, the hour doesn't hold the measurement back.
    @Test func aForcedCallMeasuresWithinTheHour() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.write(folder, "a", bytes: 100)
        let clock = ManualClock()
        let meter = Self.meter(folder, clock)
        await meter.measureIfDue()
        try FileManager.default.removeItem(at: folder.appendingPathComponent("a"))
        try Self.write(folder, "b", bytes: 40)
        clock.advance(by: .seconds(5 * 60))
        await meter.measureIfDue(force: true)
        #expect(await meter.bytes == 40)
    }

    @Test func aMissingFolderMeasuresAsEmpty() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-no-such-\(UUID().uuidString)")
        let meter = Self.meter(folder, ManualClock())
        await meter.measureIfDue()
        #expect(await meter.bytes == 0)
    }

    /// A read problem keeps the earlier figure, and doesn't count as a measurement, so the next call tries again.
    @Test func anUnreadableFolderKeepsTheEarlierFigureAndTriesAgain() async throws {
        let folder = try Self.folder()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        try Self.write(folder, "a", bytes: 100)
        try Self.write(folder, "sub/b", bytes: 10)
        let clock = ManualClock()
        let meter = Self.meter(folder, clock)
        await meter.measureIfDue()
        #expect(await meter.bytes == 110)

        clock.advance(by: .seconds(2 * 3600))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: folder.appendingPathComponent("sub").path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: folder.appendingPathComponent("sub").path)
        }
        await meter.measureIfDue()
        #expect(await meter.bytes == 110)

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: folder.appendingPathComponent("sub").path)
        try Self.write(folder, "c", bytes: 5)
        await meter.measureIfDue()  // No time has passed, but the failed read wasn't a measurement.
        #expect(await meter.bytes == 115)
    }
}
