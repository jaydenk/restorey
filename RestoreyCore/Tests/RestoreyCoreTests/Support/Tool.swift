import Foundation
import RestoreyCore

/// Runs a command-line tool (`dd`, `hdiutil`, `cc`) to completion without blocking a thread of Swift's
/// cooperative pool (Ruling R71). That pool has only as many threads as the machine has cores, and Swift
/// Testing runs suites in parallel on it: a helper that sat in `readDataToEndOfFile()` or a blocking wait for
/// the exit held one for seconds, starving the timing-sensitive tests running beside it on a low-core CI runner.
/// The blocking reads happen on dispatch queues of their own (which GCD gives their own threads), and the exit
/// is awaited through the termination handler (`ProcessExit`), so no thread waits for it.
///
/// (A copy lives in each test target's `Support/`; test targets can't depend on one another.)
enum Tool {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    struct Output: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: String
        /// stdout then stderr, for messages.
        var text: String { String(decoding: stdout, as: UTF8.self) + stderr }
    }

    /// Runs `path` with `arguments` and returns its status and output.
    static func run(_ path: String, _ arguments: [String]) async throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let exit = try ProcessExit.run(process)
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()
        // Both pipes at once, so neither can fill and stall the tool.
        async let outputData = readToEnd(out.fileHandleForReading)
        async let errorData = readToEnd(err.fileHandleForReading)
        let ending = await exit.ending
        return Output(status: ending.status, stdout: await outputData, stderr: String(decoding: await errorData, as: UTF8.self))
    }

    /// Everything `handle` gives until end of file, read on a dispatch queue of its own.
    private static func readToEnd(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue(label: "restorey.tests.tool.read").async {
                continuation.resume(returning: handle.readDataToEndOfFile())
            }
        }
    }

    /// `run`, throwing with the output when the tool exits non-zero.
    @discardableResult
    static func succeed(_ path: String, _ arguments: [String]) async throws -> Output {
        let output = try await run(path, arguments)
        guard output.status == 0 else {
            throw Failure(description: "\(path) \(arguments.joined(separator: " ")) exited \(output.status): \(output.text)")
        }
        return output
    }

    /// `count` files of `megabytes` each of random (incompressible) data, `random-<i>.bin` in `directory`.
    static func writeRandomFiles(count: Int, megabytes: Int, in directory: URL) async throws {
        for i in 0..<count {
            let file = directory.appendingPathComponent("random-\(i).bin")
            try await succeed("/bin/dd", ["if=/dev/urandom", "of=\(file.path)", "bs=1048576", "count=\(megabytes)"])
        }
    }
}
