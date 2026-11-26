import Foundation
import Testing
@testable import RestoreyCore

/// The default folder list's revisions (owner, 20 Nov 2026): what each one added, so the agent can add a later default
/// to a plan made before it, once.
struct DefaultExclusionsTests {
    private static let home = URL(fileURLWithPath: "/Users/me")

    private static let beeper = [
        "/Users/me/Library/Application Support/BeeperTexts/worker-log.log*",
        "/Users/me/Library/Application Support/BeeperTexts/logs",
        "/Users/me/Library/Application Support/BeeperTexts/logs-*",
    ]

    @Test func revisionTwoAddsTheCoreSpeechCaches() {
        #expect(DefaultExclusions.additions(after: 1, home: Self.home).first
            == "/Users/me/Library/Group Containers/group.com.apple.CoreSpeech/Caches")
    }

    /// Owner, 26 Nov 2026: Beeper's worker log, 1.7 GB, was read whole by every backup (the run log's "Files read whole"
    /// line). Its logs folders go with it; the rest of Beeper's folder is the person's.
    @Test func revisionThreeAddsBeepersLogs() {
        #expect(DefaultExclusions.revision == 3)
        #expect(DefaultExclusions.additions(after: 2, home: Self.home) == Self.beeper)
        #expect(DefaultExclusions.additions(after: 1, home: Self.home).count == 4)
    }

    @Test func thereIsNothingAfterTheCurrentRevision() {
        #expect(DefaultExclusions.additions(after: DefaultExclusions.revision, home: Self.home).isEmpty)
        #expect(DefaultExclusions.additions(after: DefaultExclusions.revision + 1, home: Self.home).isEmpty)
    }

    /// The two lists can't drift: every pattern a revision adds is in the list a new plan starts with, and the newest
    /// revision adds something (so `revision` was moved on with the last addition).
    @Test func everyAdditionIsADefault() {
        let paths = DefaultExclusions.paths(home: Self.home)
        for revision in 0..<DefaultExclusions.revision {
            for pattern in DefaultExclusions.additions(after: revision, home: Self.home) {
                #expect(paths.contains(pattern), "\(pattern) (after revision \(revision))")
            }
        }
        #expect(!DefaultExclusions.additions(after: DefaultExclusions.revision - 1, home: Self.home).isEmpty)
    }

    /// The home path is escaped as `paths(home:)` escapes it.
    @Test func additionsEscapeTheHomeFolder() {
        let home = URL(fileURLWithPath: "/Users/x[1]")
        #expect(DefaultExclusions.additions(after: 1, home: home).first
            == "/Users/x\\[1\\]/Library/Group Containers/group.com.apple.CoreSpeech/Caches")
        #expect(DefaultExclusions.additions(after: 2, home: home).first
            == "/Users/x\\[1\\]/Library/Application Support/BeeperTexts/worker-log.log*")
    }
}
