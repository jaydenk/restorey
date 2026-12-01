import Foundation
import Testing

@testable import RestoreyCore

/// restic's description of the lock that stopped a command, and when it is old enough to remove. The wording is
/// pinned against the vendored restic by `ResticUnhappyPathTests.staleLockBlocksCheckThenPlainUnlockClears`.
struct RepositoryLockTests {
    private static func message(_ age: String, exclusively: Bool = false) -> String {
        "unable to create lock in backend: repository is already locked \(exclusively ? "exclusively " : "")"
            + "by PID 41775 on pepper.home.example by me (UID 501, GID 20)\n"
            + "lock was created at 2026-11-23 21:33:44 (\(age) ago)\nstorage ID 7df9ccca\n"
            + "the `unlock` command can be used to remove stale locks"
    }

    @Test func readsResticsWords() {
        #expect(RepositoryLock.parse(Self.message("2.022977s"))
            == RepositoryLock(pid: 41775, host: "pepper.home.example", exclusive: false, age: 2.022977))
        #expect(RepositoryLock.parse(Self.message("1h2m3s", exclusively: true))
            == RepositoryLock(pid: 41775, host: "pepper.home.example", exclusive: true, age: 3723))
        // With "Fatal: " in front, as some commands print it.
        #expect(RepositoryLock.parse("Fatal: " + Self.message("5m0s"))?.age == 300)
    }

    @Test(arguments: [
        ("0s", 0.0), ("850ms", 0.85), ("1.5s", 1.5), ("1m30.5s", 90.5), ("49h2m3s", 176_523.0), ("2h0m0s", 7200.0),
        ("1.5µs", 0.0000015), ("12ns", 0.000000012),
    ])
    func readsGoDurations(text: String, seconds: Double) throws {
        let parsed = try #require(RepositoryLock.goDuration(text))
        #expect(abs(parsed - seconds) < 1e-9)
    }

    /// Anything that can't be read is no lock at all, so it never leads to an unlock.
    @Test(arguments: ["", "soon", "-5m0s", "5", "5x", "m", "1h-2m"])
    func refusesWhatIsntADuration(text: String) {
        #expect(RepositoryLock.goDuration(text) == nil)
        #expect(RepositoryLock.parse(Self.message(text)) == nil)
    }

    @Test func otherMessagesAreNoLock() {
        #expect(RepositoryLock.parse("Fatal: wrong password or no key found") == nil)
        #expect(RepositoryLock.parse("repository is already locked by PID x on host by me\nlock was created at t (5m0s ago)") == nil)
        #expect(RepositoryLock.parse("repository is already locked by PID 1 on host by me") == nil)
    }

    /// Stale only past restic's own 30 minutes plus a margin for two Macs' clocks.
    @Test func staleOnlyPastResticsTimeoutAndAMargin() {
        func lock(_ minutes: Double) -> RepositoryLock { RepositoryLock(pid: 1, host: "h", exclusive: false, age: minutes * 60) }
        #expect(!lock(5).isStale)
        #expect(!lock(30).isStale)
        #expect(!lock(39.9).isStale)
        #expect(lock(40).isStale)
        #expect(lock(60 * 24).isStale)
    }
}
