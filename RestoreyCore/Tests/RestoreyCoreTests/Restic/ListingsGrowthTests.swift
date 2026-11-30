import Foundation
import Testing
@testable import RestoreyCore

struct ListingsGrowthTests {
    private let mb: Int64 = 1_000_000

    private func backup(_ stored: Int64?, growth: ListingsGrowth? = nil, first: Bool = false,
                        operation: ResticOperation = .backup) -> RunRecord {
        RunRecord(
            id: UUID(), planID: UUID(), operation: operation, trigger: .manual,
            startedAt: Date(timeIntervalSince1970: 0), endedAt: Date(timeIntervalSince1970: 1),
            outcome: .success(snapshotID: "s"), summary: nil, logFile: "",
            listingsStored: stored, listingsGrowth: growth, isFirstBackup: first)
    }

    @Test func theFirstBackupIsNeverFlagged() {
        #expect(ListingsGrowth.of(bytes: 2_000 * mb, isFirstBackup: true, baseline: []) == nil)
    }

    @Test func earlyPlansUseTheFiveHundredLine() {
        let baseline = [10 * mb, 12 * mb]
        #expect(ListingsGrowth.of(bytes: 400 * mb, isFirstBackup: false, baseline: baseline) == nil)
        #expect(ListingsGrowth.of(bytes: 600 * mb, isFirstBackup: false, baseline: baseline)
            == ListingsGrowth(bytes: 600 * mb, usual: nil))
    }

    @Test func smallListingsAreNeverFlagged() {
        let baseline = Array(repeating: 1 * mb, count: 5)
        #expect(ListingsGrowth.of(bytes: 99 * mb, isFirstBackup: false, baseline: baseline) == nil)
    }

    /// "Over 100 MB" (spec): exactly 100 MB isn't, whatever the multiple; a byte more is.
    @Test func theMinimumIsStrictlyOver() {
        let baseline = Array(repeating: 1 * mb, count: 5)
        #expect(ListingsGrowth.of(bytes: 100_000_000, isFirstBackup: false, baseline: baseline) == nil)
        #expect(ListingsGrowth.of(bytes: 100_000_001, isFirstBackup: false, baseline: baseline)
            == ListingsGrowth(bytes: 100_000_001, usual: 1 * mb))
    }

    @Test func fiveTimesTheUsual() {
        let baseline = [20 * mb, 22 * mb, 24 * mb]
        #expect(ListingsGrowth.of(bytes: 110 * mb, isFirstBackup: false, baseline: baseline)
            == ListingsGrowth(bytes: 110 * mb, usual: 22 * mb))
        #expect(ListingsGrowth.of(bytes: 109 * mb, isFirstBackup: false, baseline: baseline) == nil)
    }

    @Test func theMedianOfAnEvenCountIsTheLowerMiddle() {
        let baseline = [20 * mb, 30 * mb, 40 * mb, 50 * mb]
        #expect(ListingsGrowth.of(bytes: 150 * mb, isFirstBackup: false, baseline: baseline)
            == ListingsGrowth(bytes: 150 * mb, usual: 30 * mb))
        #expect(ListingsGrowth.of(bytes: 149 * mb, isFirstBackup: false, baseline: baseline) == nil)
    }

    @Test func lastingBloatKeepsBeingFlagged() {
        var recent: [RunRecord] = []  // newest first
        var flagged = 0
        let figures: [Int64] = [1_500] + Array(repeating: 15, count: 3) + Array(repeating: 1_100, count: 8)
        for (index, figure) in figures.enumerated() {
            let bytes = figure * mb
            let first = index == 0
            let growth = ListingsGrowth.of(
                bytes: bytes, isFirstBackup: first, baseline: ListingsGrowth.baseline(recent))
            if index >= 4 {
                #expect(growth != nil)
                if growth != nil { flagged += 1 }
            }
            recent.insert(backup(bytes, growth: growth, first: first), at: 0)
        }
        #expect(flagged == 8)
    }

    @Test func aOneOffIsFlaggedOnce() {
        var recent = (0..<3).map { _ in backup(15 * mb) }
        let big = ListingsGrowth.of(bytes: 900 * mb, isFirstBackup: false, baseline: ListingsGrowth.baseline(recent))
        #expect(big == ListingsGrowth(bytes: 900 * mb, usual: 15 * mb))
        recent.insert(backup(900 * mb, growth: big), at: 0)
        #expect(ListingsGrowth.of(bytes: 16 * mb, isFirstBackup: false, baseline: ListingsGrowth.baseline(recent)) == nil)
    }

    @Test func theBaselineSkipsRecordsWithoutAFigure() {
        var recent: [RunRecord] = [
            backup(nil),
            backup(5 * mb, operation: .check),
            backup(7 * mb, growth: ListingsGrowth(bytes: 7 * mb, usual: nil)),
            backup(8 * mb, first: true),
            backup(9 * mb),
        ]
        #expect(ListingsGrowth.baseline(recent) == [9 * mb])
        recent = (1...12).map { backup(Int64($0) * mb) }
        #expect(ListingsGrowth.baseline(recent) == (1...10).map { Int64($0) * mb })
    }
}
