import Foundation
import Testing

/// A test that opens a named `UserDefaults` suite leaves a file in `~/Library/Preferences` for good:
/// `removePersistentDomain(forName:)` empties the suite but the preferences daemon still writes its (empty) file. By
/// 16 Dec 2026 the suite had left 1,828 of them on this Mac. Tests use `MemoryDefaults` instead, and this pins it by
/// scanning every test file for the call, outside comments, as `ProcessExitGuardTests` does for its call.
struct TestDefaultsGuardTests {
    private static let testFolders = ["RestoreyCore/Tests/", "AgentHostedTests/"]

    /// Spelt in two halves so this file's own text doesn't hold what it looks for.
    private static let forbidden = "UserDefaults(suite" + "Name"

    static let files = ProcessExitGuardTests.files.filter { file in testFolders.contains { file.hasPrefix($0) } }

    @Test func scansTheTestsThatUseDefaults() {
        #expect(Self.files.contains("RestoreyCore/Tests/RestoreyCoreTests/App/SetupFlowTests.swift"))
        #expect(Self.files.contains("RestoreyCore/Tests/RestoreyCoreTests/App/AppShellTests.swift"))
    }

    @Test(arguments: files)
    func noTestOpensANamedSuite(file: String) throws {
        let raw = try String(contentsOf: ProcessExitGuardTests.root.appendingPathComponent(file, isDirectory: false), encoding: .utf8)
        let lines = StatusPathPurityTests.withoutComments(raw).split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() where line.contains(Self.forbidden) {
            Issue.record("\(file):\(index + 1) opens a named suite, which leaves a file in ~/Library/Preferences; use MemoryDefaults()")
        }
    }
}

struct MemoryDefaultsTests {
    /// The stores read with `data(forKey:)` and `string(forKey:)`, which must reach the overridden `object(forKey:)`.
    @Test func itKeepsWhatIsSetAndForgetsWhatIsRemoved() {
        let defaults: UserDefaults = MemoryDefaults()
        #expect(defaults.data(forKey: "a") == nil)
        #expect(defaults.string(forKey: "b") == nil)
        defaults.set(Data([1, 2]), forKey: "a")
        defaults.set("text", forKey: "b")
        #expect(defaults.data(forKey: "a") == Data([1, 2]))
        #expect(defaults.string(forKey: "b") == "text")
        defaults.removeObject(forKey: "a")
        #expect(defaults.data(forKey: "a") == nil)
    }

    @Test func twoInstancesShareNothingAndNothingReachesTheRealDefaults() {
        let key = "MemoryDefaultsTests.\(UUID().uuidString)"
        let one = MemoryDefaults(), two = MemoryDefaults()
        one.set("x", forKey: key)
        #expect(two.string(forKey: key) == nil)
        #expect(UserDefaults.standard.string(forKey: key) == nil)
    }
}
