import Foundation
import Testing

@testable import RestoreyCore

/// `AddressUserInfo`, the rule Copy as restic Command and the diagnostic report share, found by Unicode scalar: restic
/// reads bytes, so an `@` or a `/` with a combining mark after it (one Swift `Character`) is still an `@` or a `/`.
/// Compared as scalars and searched as bytes, since `String`'s `==` and `contains` work on `Character`s.
@Suite struct AddressUserInfoTests {
    static func scalars(_ s: String) -> [Unicode.Scalar] { Array(s.unicodeScalars) }
    static func holds(_ s: String, _ part: String) -> Bool { Data(s.utf8).range(of: Data(part.utf8)) != nil }

    @Test func anAtWithACombiningMarkStillEndsTheUserInfo() {
        let address = "rest:https://sam:hunter2@\u{301}host/repo"
        let masked = AddressUserInfo.hiding(in: address, as: .masked)
        #expect(Self.scalars(masked) == Self.scalars("rest:https://<user>:<password>@\u{301}host/repo"))
        #expect(!Self.holds(masked, "hunter2"))
        let removed = AddressUserInfo.hiding(in: address, as: .removed)
        #expect(Self.scalars(removed) == Self.scalars("rest:https://\u{301}host/repo"))
        #expect(!Self.holds(removed, "hunter2"))
    }

    @Test func aSlashWithACombiningMarkStillStartsTheUserInfo() {
        let address = "rest:https://\u{301}sam:hunter2@host/repo"
        #expect(Self.scalars(AddressUserInfo.hiding(in: address, as: .masked))
            == Self.scalars("rest:https://<user>:<password>@host/repo"))
        #expect(Self.scalars(AddressUserInfo.hiding(in: address, as: .removed)) == Self.scalars("rest:https://host/repo"))
    }

    /// The cases the renderers already pin, unchanged byte for byte.
    @Test func plainAddressesAreAsBefore() {
        let cases: [(String, String, String)] = [
            ("rest:https://sam:hunter2@host/repo", "rest:https://<user>:<password>@host/repo", "rest:https://host/repo"),
            ("rest:https://t0ken@host:8000/repo", "rest:https://<user>@host:8000/repo", "rest:https://host:8000/repo"),
            ("rest:https://host:8000/repo", "rest:https://host:8000/repo", "rest:https://host:8000/repo"),
            ("rest:https://sam:hun/ter@host/repo", "rest:https://<user>:<password>@host/repo", "rest:https://host/repo"),
            ("s3:https://host/bucket/a@b", "s3:https://<user>:<password>@b", "s3:https://b"),
            ("sftp:sam@host:/p", "sftp:sam@host:/p", "sftp:sam@host:/p"),
        ]
        for (address, masked, removed) in cases {
            #expect(Self.scalars(AddressUserInfo.hiding(in: address, as: .masked)) == Self.scalars(masked), "\(address)")
            #expect(Self.scalars(AddressUserInfo.hiding(in: address, as: .removed)) == Self.scalars(removed), "\(address)")
        }
    }

    /// Through the report: by field in `plans.json`, and in the text pass over a log line.
    @Test func theReportRemovesItByFieldAndInText() throws {
        let logs = FileManager.default.temporaryDirectory.appendingPathComponent("address-userinfo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: logs) }
        let plan = Plan.newHotPlan(
            name: "Home", repository: .raw(repository: "rest:https://sam:hunter2@\u{301}host/repo", environmentNames: []),
            origin: .created, hostLabel: "pepper", sources: ["/Volumes/Data"], exclusions: [], now: Date())
        let entries = try DiagnosticReport.entries(
            logs: logs, summary: "s", plans: .init(plans: [plan], network: .defaults, history: []), now: Date(),
            home: "/Users/sam")
        let json = try #require(entries.first { $0.path == "plans.json" }).data
        #expect(json.range(of: Data("hunter2".utf8)) == nil)

        for line in ["open rest:https://sam:hunter2@\u{301}host/repo now", "open rest:https://\u{301}sam:hunter2@host/repo now"] {
            let redacted = DiagnosticReport.redact(line, home: "/Users/sam")
            #expect(!Self.holds(redacted, "hunter2"), "\(line.debugDescription)")
            #expect(!Self.holds(redacted, "sam:"), "\(line.debugDescription)")
        }
    }
}
