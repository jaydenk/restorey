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

    /// rclone's connection strings (`remote,parameter=value:path`, `:backend,parameter=value:path`; rclone.org/docs,
    /// "Connection strings") carry credentials with no `://` or `@`. Every parameter's value goes, since any of them
    /// may be the secret (`pass`, `key`, `token`, a URL); a flag with no value has nothing to hide.
    @Test func rcloneConnectionStringValuesAreHidden() {
        let cases: [(String, String, String)] = [
            (
                "rclone::sftp,host=nas.example,user=sam,pass=hunter2:backups/mac",
                "rclone::sftp,host=<value>,user=<value>,pass=<value>:backups/mac",
                "rclone::sftp,host=,user=,pass=:backups/mac"
            ),
            // A quoted value may hold `:` and `,`, and its own quote doubled.
            (
                "rclone:nas,pass=\"hun:ter,2\"\"x\",env_auth,key='a''b:c':dir",
                "rclone:nas,pass=<value>,env_auth,key=<value>:dir", "rclone:nas,pass=,env_auth,key=:dir"
            ),
            // A quote that never closes: everything after it goes, path and all.
            ("rclone::sftp,user=sam,pass=\"hunter2:dir", "rclone::sftp,user=<value>,pass=<value>", "rclone::sftp,user=,pass="),
            // Text after a closing quote is still the value's.
            ("rclone::sftp,pass=\"hun\"ter2:dir", "rclone::sftp,pass=<value>:dir", "rclone::sftp,pass=:dir"),
            // A combining mark after the `=` or the `,` doesn't hide the punctuation.
            ("rclone::sftp,pass=\u{301}hunter2,\u{301}x=hunter2:dir", "rclone::sftp,pass=<value>,\u{301}x=<value>:dir", "rclone::sftp,pass=,\u{301}x=:dir"),
            // Nothing to hide.
            ("rclone:nas:backups/mac", "rclone:nas:backups/mac", "rclone:nas:backups/mac"),
            ("rclone::s3,env_auth:bucket/mac", "rclone::s3,env_auth:bucket/mac", "rclone::s3,env_auth:bucket/mac"),
            ("rclone:nas", "rclone:nas", "rclone:nas"),
            // Only restic's `rclone:` addresses are read this way.
            ("sftp:sam@host:/a,b=c:d", "sftp:sam@host:/a,b=c:d", "sftp:sam@host:/a,b=c:d"),
        ]
        for (address, masked, removed) in cases {
            #expect(Self.scalars(AddressUserInfo.hiding(in: address, as: .masked)) == Self.scalars(masked), "\(address)")
            #expect(Self.scalars(AddressUserInfo.hiding(in: address, as: .removed)) == Self.scalars(removed), "\(address)")
        }
    }

    /// Through the report: by field in `plans.json`; in a log line that quotes a plan's address, spaces and all; and
    /// in a line holding an address no plan has.
    @Test func theReportHidesRcloneConnectionStringValues() throws {
        let logs = FileManager.default.temporaryDirectory.appendingPathComponent("address-rclone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: logs) }
        let address = "rclone::sftp,host=nas.example,user=sam,pass=\"hunter2 and more\":backups"
        try Data("Fatal: unable to open repository at \(address): boom\nold rclone::sftp,pass=0ldSecret:x gone\n".utf8)
            .write(to: logs.appendingPathComponent("agent.log"))
        let plan = Plan.newHotPlan(
            name: "Home", repository: .raw(repository: address, environmentNames: []),
            origin: .created, hostLabel: "pepper", sources: ["/Volumes/Data"], exclusions: [], now: Date())
        let entries = try DiagnosticReport.entries(
            logs: logs, summary: "s", plans: .init(plans: [plan], network: .defaults, history: []), now: Date(),
            home: "/Users/sam")
        for entry in entries {
            for secret in ["hunter2", "and more", "0ldSecret", "nas.example"] {
                #expect(entry.data.range(of: Data(secret.utf8)) == nil, "\(entry.path) holds \(secret)")
            }
        }
        let log = String(decoding: try #require(entries.first { $0.path == "agent.log" }).data, as: UTF8.self)
        #expect(log == "Fatal: unable to open repository at rclone::sftp,host=,user=,pass=:backups: boom\nold rclone::sftp,pass=:x gone\n")
    }
}
