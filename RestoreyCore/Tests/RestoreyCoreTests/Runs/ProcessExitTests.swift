import Foundation
import Testing
@testable import RestoreyCore

/// `ProcessExit`: waiting for a process's exit through its termination handler.
struct ProcessExitTests {
    private func shell(_ command: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh", isDirectory: false)
        process.arguments = ["-c", command]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    @Test func anExitReportsItsStatus() async throws {
        let exit = try ProcessExit.run(shell("exit 3"))
        let ending = await exit.ending
        #expect(ending == ProcessExit.Ending(status: 3, reason: .exit))
        #expect(!ending.signalled)
    }

    @Test func aDeathBySignalReportsTheSignal() async throws {
        let ending = try await ProcessExit.run(shell("kill -9 $$")).ending
        #expect(ending == ProcessExit.Ending(status: SIGKILL, reason: .uncaughtSignal))
        #expect(ending.signalled)
    }

    /// The handler is set before the process starts, so an exit that came before anyone waited is still seen, and
    /// every waiter, early or late, gets it.
    @Test func everyWaiterGetsTheEndingWhenEverItWaits() async throws {
        let process = shell("exit 0")
        let exit = try ProcessExit.run(process)
        async let early = exit.ending
        while process.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        let late = await exit.ending
        #expect(await early == late)
        #expect(late == ProcessExit.Ending(status: 0, reason: .exit))
        #expect(await exit.ending == late)
    }

    /// A process that can't start throws, and leaves no handler behind.
    @Test func aProcessThatCannotStartThrows() {
        let process = Process()
        process.executableURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("restorey-missing-\(UUID().uuidString)", isDirectory: false)
        #expect(throws: (any Error).self) { try ProcessExit.run(process) }
        #expect(process.terminationHandler == nil)
    }

    /// Cancelling the waiting task doesn't end the wait: it still returns the real exit.
    @Test func cancellingTheWaiterStillWaitsForTheRealExit() async throws {
        let exit = try ProcessExit.run(shell("sleep 0.3; exit 4"))
        let waiter = Task { await exit.ending }
        waiter.cancel()
        #expect(await waiter.value == ProcessExit.Ending(status: 4, reason: .exit))
    }
}
