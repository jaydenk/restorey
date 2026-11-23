import Foundation
import Testing

@testable import RestoreyCore

// Serialised only so `timeZoneChangeDoesNotShift`'s swap of the process-wide default time zone cannot
// overlap other tests in this suite; it does not guard against tests in other suites.
@Suite(.serialized)
struct ScheduleTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let hour: TimeInterval = 3600

    private func plan(
        interval: Int = 3600, confirmed: Bool = true, sources: [String] = ["/Users/me"]
    ) -> Plan {
        var plan = Plan.newHotPlan(
            name: "Home",
            repository: .raw(repository: "/tmp/repo", environmentNames: []),
            origin: .created, hostLabel: "mac", sources: sources, exclusions: [], now: Self.now)
        plan.schedule = .interval(seconds: interval)
        plan.recoveryKitConfirmedAt = confirmed ? Self.now : nil
        return plan
    }

    private func history(lastAttempt: Date?, latest: RunOutcome? = nil) -> PlanRunHistory {
        var history = PlanRunHistory()
        history.lastAttemptAt = lastAttempt
        if let latest, let lastAttempt {
            history.record(record(latest, at: lastAttempt))
        }
        return history
    }

    private func record(_ outcome: RunOutcome, at date: Date, operation: ResticOperation = .backup) -> RunRecord {
        RunRecord(
            id: UUID(), planID: UUID(), operation: operation, trigger: .scheduled,
            startedAt: date, endedAt: date, outcome: outcome, summary: nil, logFile: "l.log")
    }

    @Test func firstRunIsNow() {
        #expect(nextRunDate(plan: plan(), history: PlanRunHistory(), now: Self.now) == Self.now)
    }

    @Test func hourlyAfterAttempt() {
        let last = Self.now.addingTimeInterval(-600)
        #expect(nextRunDate(plan: plan(), history: history(lastAttempt: last), now: Self.now)
            == last.addingTimeInterval(Self.hour))
    }

    @Test func attemptCountsEvenWhenItFailed() {
        let last = Self.now.addingTimeInterval(-600)
        let failed = history(lastAttempt: last, latest: .failed(exitCode: 1, reason: "x"))
        #expect(nextRunDate(plan: plan(), history: failed, now: Self.now) == last.addingTimeInterval(Self.hour))
    }

    @Test func missedRunCatchesUpNow() {
        let last = Self.now.addingTimeInterval(-5 * Self.hour)
        #expect(nextRunDate(plan: plan(), history: history(lastAttempt: last), now: Self.now) == Self.now)
    }

    @Test func dueExactlyNowIsNow() {
        let last = Self.now.addingTimeInterval(-Self.hour)
        #expect(nextRunDate(plan: plan(), history: history(lastAttempt: last), now: Self.now) == Self.now)
    }

    @Test func pausedUntilWins() {
        var h = history(lastAttempt: Self.now.addingTimeInterval(-5 * Self.hour))
        let until = Self.now.addingTimeInterval(1800)
        h.pausedUntil = until
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == until)
    }

    /// Review focus 3: a stored `pausedUntil` never holds a plan more than a day after now.
    @Test func aPauseIsNeverLongerThanADayEvenIfTheClockWentBack() {
        var h = history(lastAttempt: Self.now)
        h.pausedUntil = Self.now.addingTimeInterval(3 * 86400)
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == Self.now.addingTimeInterval(86400))
        // Each length is kept as it is.
        for length in PauseLength.allCases {
            h.pausedUntil = Self.now.addingTimeInterval(length.seconds)
            #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == Self.now.addingTimeInterval(length.seconds))
        }
    }

    @Test func theLengthsAreOneHourFourHoursAndADay() {
        #expect(PauseLength.allCases.map(\.seconds) == [3600, 14400, 86400])
        #expect(PauseLength.allCases.map(\.menuTitle) == ["For 1 Hour", "For 4 Hours", "Until Tomorrow"])
        #expect(PauseLength.longest == .oneDay)
    }

    @Test func pausedUntilBeatsFirstRun() {
        var h = PlanRunHistory()
        let until = Self.now.addingTimeInterval(1800)
        h.pausedUntil = until
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == until)
    }

    @Test func expiredPauseIsACatchUpRunNow() {
        // The interval has not elapsed, but the pause ending means the plan is due at once.
        var h = history(lastAttempt: Self.now.addingTimeInterval(-60))
        h.pausedUntil = Self.now.addingTimeInterval(-1)
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == Self.now)
    }

    @Test func lockedRetriesIn15Minutes() {
        let last = Self.now.addingTimeInterval(-300)
        let h = history(lastAttempt: last, latest: .locked)
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == last.addingTimeInterval(15 * 60))
    }

    @Test func lockedRetryInThePastRunsNow() {
        let last = Self.now.addingTimeInterval(-3 * Self.hour)
        let h = history(lastAttempt: last, latest: .locked)
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == Self.now)
    }

    @Test func lockedAppliesOnlyWhenTheNewestBackupRecordIsLocked() {
        let last = Self.now.addingTimeInterval(-300)
        // A locked check is not a locked backup.
        var other = history(lastAttempt: last)
        other.record(record(.locked, at: last, operation: .check))
        #expect(nextRunDate(plan: plan(), history: other, now: Self.now) == last.addingTimeInterval(Self.hour))
        // An older locked backup behind a newer success is history, not a retry.
        var recovered = PlanRunHistory()
        recovered.lastAttemptAt = last
        recovered.record(record(.locked, at: last.addingTimeInterval(-1000)))
        recovered.record(record(.success(snapshotID: "a"), at: last))
        #expect(nextRunDate(plan: plan(), history: recovered, now: Self.now) == last.addingTimeInterval(Self.hour))
    }

    /// Ruling R58: an agent that died mid-backup leaves an `.interrupted` record; the plan retries soon,
    /// 15 minutes after the attempt, even once the next agent's recovery unlock is the newest record.
    @Test func interruptedRetriesIn15Minutes() {
        let last = Self.now.addingTimeInterval(-300)
        var h = history(lastAttempt: last, latest: .interrupted)
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == last.addingTimeInterval(15 * 60))
        h.record(record(.success(snapshotID: nil), at: Self.now, operation: .unlock))
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == last.addingTimeInterval(15 * 60))
        // Not now, and not a tight loop: an interruption long ago is a catch-up, not a burst.
        let old = history(lastAttempt: Self.now.addingTimeInterval(-3 * Self.hour), latest: .interrupted)
        #expect(nextRunDate(plan: plan(), history: old, now: Self.now) == Self.now)
    }

    /// A later successful backup puts the plan back on its interval.
    @Test func aSuccessAfterAnInterruptionUsesTheNormalInterval() {
        let last = Self.now.addingTimeInterval(-300)
        var h = PlanRunHistory()
        h.record(record(.interrupted, at: last.addingTimeInterval(-900)))
        h.record(record(.success(snapshotID: "a"), at: last))
        h.lastAttemptAt = last
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == last.addingTimeInterval(Self.hour))
    }

    /// An interrupted check (the agent died during maintenance) is not an interrupted backup.
    @Test func anInterruptedCheckIsNotAShortRetry() {
        let last = Self.now.addingTimeInterval(-300)
        var h = history(lastAttempt: last, latest: .success(snapshotID: "a"))
        h.record(record(.interrupted, at: last, operation: .check))
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == last.addingTimeInterval(Self.hour))
    }

    /// A backup skipped because the agent was being replaced never happened: the next agent runs it at
    /// once, even after its recovery's unlock has become the newest record (Ruling R55).
    @Test func aBackupSkippedForAnUpdateIsDueAtOnce() {
        let last = Self.now.addingTimeInterval(-60)
        var h = history(lastAttempt: last, latest: .skipped(.agentUpdating))
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == Self.now)
        h.record(record(.success(snapshotID: nil), at: Self.now, operation: .unlock))
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == Self.now)
        // Other skips still wait for the interval, and a pause still wins.
        let battery = history(lastAttempt: last, latest: .skipped(.onBattery))
        #expect(nextRunDate(plan: plan(), history: battery, now: Self.now) == last.addingTimeInterval(Self.hour))
        let until = Self.now.addingTimeInterval(600)
        h.pausedUntil = until
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == until)
        // A newer backup supersedes it.
        h.pausedUntil = nil
        h.record(record(.success(snapshotID: "a"), at: last))
        h.lastAttemptAt = last
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == last.addingTimeInterval(Self.hour))
    }

    @Test func pauseBeatsLockedRetry() {
        let last = Self.now.addingTimeInterval(-300)
        var h = history(lastAttempt: last, latest: .locked)
        // Later than the lock's retry (10 minutes from now), within the pause's hour.
        let until = Self.now.addingTimeInterval(1800)
        h.pausedUntil = until
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == until)
    }

    // MARK: A stopped plan is tried again once a day (`nextScheduledRun`)

    @Test func theSchedulerTriesAStoppedPlanAgainADayAfterItsLastAttempt() {
        let last = Self.now.addingTimeInterval(-2 * Self.hour)
        var h = history(lastAttempt: last, latest: .repositoryMissing)
        h.stoppedReason = "There’s no restic repository at this plan’s address"
        // The status still shows no next run.
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == .distantFuture)
        #expect(nextScheduledRun(plan: plan(), history: h, now: Self.now) == last.addingTimeInterval(24 * Self.hour))
        // A day on, it is due.
        let later = last.addingTimeInterval(25 * Self.hour)
        #expect(nextScheduledRun(plan: plan(), history: h, now: later) == later)
    }

    @Test func aPlanThatIsntStoppedIsScheduledAsBefore() {
        let last = Self.now.addingTimeInterval(-600)
        let h = history(lastAttempt: last)
        #expect(nextScheduledRun(plan: plan(), history: h, now: Self.now) == nextRunDate(plan: plan(), history: h, now: Self.now))
    }

    @Test func aStoppedPlanThatMayNotRunIsNeverScheduled() {
        var h = history(lastAttempt: Self.now.addingTimeInterval(-48 * Self.hour), latest: .wrongPassword)
        h.stoppedReason = "The repository password is wrong"
        #expect(nextScheduledRun(plan: plan(confirmed: false), history: h, now: Self.now) == .distantFuture)
        #expect(nextScheduledRun(plan: plan(sources: []), history: h, now: Self.now) == .distantFuture)
    }

    @Test func aStoppedPlansPauseIsHonouredFirst() {
        var h = history(lastAttempt: Self.now.addingTimeInterval(-48 * Self.hour), latest: .wrongPassword)
        h.stoppedReason = "The repository password is wrong"
        h.pausedUntil = Self.now.addingTimeInterval(2 * Self.hour)
        #expect(nextScheduledRun(plan: plan(), history: h, now: Self.now) == Self.now.addingTimeInterval(2 * Self.hour))
    }

    /// A clock that went backwards counts the day from now, as `nextRunDate` does for the interval.
    @Test func aStoppedPlansRetryIsCountedFromNowWhenTheClockWentBackwards() {
        var h = history(lastAttempt: Self.now.addingTimeInterval(72 * Self.hour), latest: .wrongPassword)
        h.stoppedReason = "The repository password is wrong"
        #expect(nextScheduledRun(plan: plan(), history: h, now: Self.now) == Self.now.addingTimeInterval(24 * Self.hour))
    }

    @Test func stoppedPlanNeverRuns() {
        var h = PlanRunHistory()
        h.stoppedReason = "Wrong password"
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == .distantFuture)
        h.pausedUntil = Self.now.addingTimeInterval(60)
        #expect(nextRunDate(plan: plan(), history: h, now: Self.now) == .distantFuture)
    }

    @Test func planWithoutRecoveryKitNeverRuns() {
        #expect(nextRunDate(plan: plan(confirmed: false), history: PlanRunHistory(), now: Self.now) == .distantFuture)
    }

    @Test func invalidPlanNeverRuns() {
        #expect(nextRunDate(plan: plan(sources: []), history: PlanRunHistory(), now: Self.now) == .distantFuture)
        #expect(nextRunDate(plan: plan(sources: ["relative"]), history: PlanRunHistory(), now: Self.now) == .distantFuture)
    }

    @Test func timeZoneChangeDoesNotShift() {
        // Intervals either side of both zones' daylight saving changes, as well as a plain one.
        let attempts = [
            Date(timeIntervalSince1970: 1_791_000_000),  // around Adelaide's 2026-10-04 change
            Date(timeIntervalSince1970: 1_793_400_000),  // around New York's 2026-11-01 change
            Self.now.addingTimeInterval(-600),
        ]
        let original = NSTimeZone.default
        defer { NSTimeZone.default = original }
        for last in attempts {
            var results: [Date] = []
            for identifier in ["Australia/Adelaide", "America/New_York"] {
                NSTimeZone.default = TimeZone(identifier: identifier)!
                results.append(nextRunDate(
                    plan: plan(interval: 86_400), history: history(lastAttempt: last),
                    now: last.addingTimeInterval(60)))
            }
            #expect(results[0] == results[1])
            // Exactly 24 hours of elapsed time, however long the local day was.
            #expect(results[0] == last.addingTimeInterval(86_400))
        }
    }

    @Test func clockJumpBackwardsStillRunsWithinOneInterval() {
        // The clock was set back a day: the last attempt now appears to be in the future.
        let last = Self.now.addingTimeInterval(24 * Self.hour)
        let next = nextRunDate(plan: plan(), history: history(lastAttempt: last), now: Self.now)
        #expect(next <= Self.now.addingTimeInterval(Self.hour))
        #expect(next >= Self.now)
    }

    @Test func clockJumpBackwardsClampsTheLockedRetryToo() {
        let last = Self.now.addingTimeInterval(24 * Self.hour)
        let next = nextRunDate(plan: plan(), history: history(lastAttempt: last, latest: .locked), now: Self.now)
        #expect(next <= Self.now.addingTimeInterval(15 * 60))
    }

    @Test func zeroIntervalPlanNeverRuns() {
        #expect(nextRunDate(plan: plan(interval: 0), history: PlanRunHistory(), now: Self.now) == .distantFuture)
    }

    // MARK: Cancel keeps the schedule (owner, 20 Nov 2026)

    private static let fourHours: TimeInterval = 4 * 3600
    /// 12:00 on the test day: the scheduled backup's time in the owner's example.
    private static let noon = Date(timeIntervalSince1970: 1_800_000_000)

    private func kept(previous: Date?, started: Date, cancelled: Date) -> Date {
        lastAttemptAfterCancel(
            previousAttempt: previous, startedAt: started, cancelledAt: cancelled, interval: Self.fourHours)
    }

    /// The owner's example: every 4 hours, the 12:00 backup is cancelled, and the 16:00 one runs as planned.
    @Test func cancellingTheScheduledBackupKeepsTheNextSlot() {
        let previous = Self.noon.addingTimeInterval(-Self.fourHours)  // 08:00
        let anchor = kept(previous: previous, started: Self.noon, cancelled: Self.noon.addingTimeInterval(300))
        #expect(anchor == Self.noon)
        #expect(anchor.addingTimeInterval(Self.fourHours) == Self.noon.addingTimeInterval(Self.fourHours))
    }

    /// A Back Up Now (or Resume) at 12:37, between the 12:24 backup and the 16:24 one, cancelled a minute later:
    /// the 16:24 backup still runs (live check on build 832 moved it to 16:37).
    @Test func cancellingAnEarlyBackupLeavesTheScheduleAlone() {
        let previous = Self.noon.addingTimeInterval(24 * 60)  // 12:24
        let started = Self.noon.addingTimeInterval(37 * 60)  // 12:37
        #expect(kept(previous: previous, started: started, cancelled: started.addingTimeInterval(60)) == previous)
    }

    /// A late start (the Mac was asleep at 12:00 and caught up at 13:10) still fills the 12:00 slot: 16:00 is next.
    @Test func cancellingACatchUpKeepsTheSlotItFilled() {
        let previous = Self.noon.addingTimeInterval(-Self.fourHours)
        let started = Self.noon.addingTimeInterval(70 * 60)
        #expect(kept(previous: previous, started: started, cancelled: started.addingTimeInterval(60)) == Self.noon)
    }

    /// A cancel after one or more slots went by (a long backup, or a catch-up hours late) lands on the newest slot that
    /// has passed, so the next backup is the next slot, never an immediate restart.
    @Test func cancellingAfterSlotsWentByWaitsForTheNextOne() {
        let previous = Self.noon.addingTimeInterval(-Self.fourHours)
        let cancelled = Self.noon.addingTimeInterval(6.5 * 3600)  // 18:30, after the 16:00 slot
        #expect(kept(previous: previous, started: Self.noon, cancelled: cancelled) == Self.noon.addingTimeInterval(Self.fourHours))
        let lateCatchUp = Self.noon.addingTimeInterval(8 * 3600)  // 20:00 exactly: that slot is the one filled
        #expect(kept(previous: previous, started: lateCatchUp, cancelled: lateCatchUp.addingTimeInterval(60)) == lateCatchUp)
    }

    /// With no earlier attempt there is no schedule to keep yet, and a clock that went backwards can't be trusted: the
    /// start time stands, as for any other attempt.
    @Test func cancellingWithNoUsableEarlierAttemptCountsFromTheStart() {
        let started = Self.noon
        #expect(kept(previous: nil, started: started, cancelled: started.addingTimeInterval(60)) == started)
        #expect(kept(previous: started.addingTimeInterval(3600), started: started, cancelled: started) == started)
        #expect(lastAttemptAfterCancel(
            previousAttempt: started.addingTimeInterval(-3600), startedAt: started, cancelledAt: started, interval: 0)
            == started)
    }
}
