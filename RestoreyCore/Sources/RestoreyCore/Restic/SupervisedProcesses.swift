import Foundation

/// One restic process the agent started: its pid and kernel start time, which together tell it apart from a later
/// process that reuses the pid. What a helper request is from (`supervisedParent`, AgentCore) and what a run's
/// termination says it was (`ResticTermination.supervised`), so a helper failure reaches the run it happened in.
public struct SupervisedRestic: Sendable, Hashable {
    public let pid: pid_t
    public let startTime: KernelProcessInfo.StartTime

    public init(pid: pid_t, startTime: KernelProcessInfo.StartTime) {
        self.pid = pid
        self.startTime = startTime
    }
}

/// The restic processes the agent started and is still supervising, with the plan each belongs to.
///
/// The password and S3 credential helper (`authoriseHelper`, AgentCore) is answered only when its
/// parent is one of these, for the plan it names. Each entry is bound to the process's kernel start
/// time as well as its pid, so a later process that reuses the pid never matches: a recycled pid is
/// never trusted. `ResticProcess` inserts restic just after spawning it (only once it has confirmed
/// that pid is its own live child) and removes it as soon as restic's termination arrives, without
/// waiting for its output pipes to drain (a grandchild holding stdout open can keep those open long
/// after restic itself is gone).
public actor SupervisedProcesses {
    /// The agent's shared registry. Tests use their own instances.
    public static let shared = SupervisedProcesses()

    private struct Entry {
        let planID: UUID
        let startTime: KernelProcessInfo.StartTime
    }

    private var entries: [pid_t: Entry] = [:]

    public init() {}

    public func insert(pid: pid_t, planID: UUID, startTime: KernelProcessInfo.StartTime) {
        entries[pid] = Entry(planID: planID, startTime: startTime)
    }

    /// Removes the entry for this process only: one with the same pid and start time. A later process
    /// that reused the pid (and was inserted meanwhile) keeps its own entry.
    public func remove(pid: pid_t, startTime: KernelProcessInfo.StartTime) {
        guard entries[pid]?.startTime == startTime else { return }
        entries[pid] = nil
    }

    /// True only when `pid` is supervised for exactly this plan and `startTime` is the recorded one,
    /// i.e. it is still the same process.
    public func isSupervised(pid: pid_t, planID: UUID, startTime: KernelProcessInfo.StartTime) -> Bool {
        guard let entry = entries[pid] else { return false }
        return entry.planID == planID && entry.startTime == startTime
    }

    public func all() -> [pid_t] {
        entries.keys.sorted()
    }
}
