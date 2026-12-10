import Foundation
import Testing

/// `Process.waitUntilExit()` called on a background thread sometimes never returns although the process has exited
/// (2 in 20,000 runs on this Mac; it hung CI run 48446197399 for 45 minutes: `docs/build-records/
/// 2026-12-10-waituntilexit-hang/`). Every wait goes through `ProcessExit` (the termination handler) instead, so this
/// pins the source: every `.swift` file under the folders below (not a hand-kept list, so a new file is covered the
/// day it is added) is scanned for the call, outside comments, as `StatusPathPurityTests` scans for disk reads.
///
/// `spike/` isn't scanned: it is the platform spike's throwaway code (README), built by nothing Restorey ships or tests.
struct ProcessExitGuardTests {
    /// The repository's root: four folders up from this file (`RestoreyCore/Tests/RestoreyCoreTests/Runs/`).
    private static let root = URL(fileURLWithPath: #filePath, isDirectory: false)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// The package's sources and tests, the app's and the agent's own code, and the agent's hosted tests.
    private static let directories = ["RestoreyCore/Sources", "RestoreyCore/Tests", "App", "Agent", "AgentHostedTests"]

    /// Spelt in two halves so this file's own text doesn't hold the word it looks for.
    private static let forbidden = "waitUntil" + "Exit"

    static let files: [String] = directories.flatMap { directory -> [String] in
        let folder = root.appendingPathComponent(directory, isDirectory: true)
        let found = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return found.filter { $0.pathExtension == "swift" }.map { url in
            "\(directory)/" + url.path.dropFirst(folder.path.count + 1)
        }.sorted()
    }

    @Test func scansEveryFolder() {
        #expect(Self.files.contains("RestoreyCore/Sources/RestoreyCore/Network/NetworkQuality.swift"))
        #expect(Self.files.contains("RestoreyCore/Sources/RestoreyCore/Runs/ProcessExit.swift"))
        #expect(Self.files.contains("RestoreyCore/Tests/RestoreyCoreTests/Support/Tool.swift"))
        #expect(Self.files.contains("RestoreyCore/Tests/AgentCoreTests/Support/Tool.swift"))
        for directory in Self.directories {
            #expect(Self.files.contains { $0.hasPrefix(directory + "/") }, "\(directory) was found")
        }
    }

    @Test(arguments: files)
    func neverWaitsWithWaitUntilExit(file: String) throws {
        let raw = try String(contentsOf: Self.root.appendingPathComponent(file, isDirectory: false), encoding: .utf8)
        let lines = StatusPathPurityTests.withoutComments(raw).split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() where line.contains(Self.forbidden) {
            Issue.record("\(file):\(index + 1) calls \(Self.forbidden)(); wait with ProcessExit instead: \(line.trimmingCharacters(in: .whitespaces))")
        }
    }

    /// The scan finds a call and ignores one in a comment.
    @Test func theScanFindsTheCallAndIgnoresComments() {
        func found(_ code: String) -> Bool { StatusPathPurityTests.withoutComments(code).contains(Self.forbidden) }
        #expect(found("process.\(Self.forbidden)()"))
        #expect(found("task\n    .\(Self.forbidden)()"))
        #expect(!found("// `\(Self.forbidden)()` would hang\nlet x = 1"))
        #expect(!found("/* \(Self.forbidden)() */ let x = 1"))
    }
}
