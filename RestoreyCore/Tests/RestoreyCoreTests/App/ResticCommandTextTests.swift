import Foundation
import Testing
import TestSupport

@testable import RestoreyCore

/// "Copy as restic Command" (release design, "Copy as restic command"): a plan's backup as shell text, with every secret
/// a placeholder. One test per rule, each on the text rendered from an invocation `makeInvocation` built.
@Suite struct ResticCommandTextTests {
    static let resticPath = "/Applications/Restorey.app/Contents/Helpers/restic"
    static let cache = "/Users/me/Library/Application Support/Restorey/cache"

    static func context(rawEnvironment: [String: String] = [:]) -> ResticContext {
        ResticContext(
            cacheDirectory: URL(fileURLWithPath: cache, isDirectory: true),
            helperExecutable: URL(fileURLWithPath: "/Applications/Restorey.app/Contents/MacOS/RestoreyAgent"),
            credentialsFile: URL(fileURLWithPath: "/Users/me/Library/Application Support/Restorey/credentials/x"),
            rawEnvironment: rawEnvironment, homeDirectory: URL(fileURLWithPath: "/Users/me", isDirectory: true),
            markedKeepFile: URL(fileURLWithPath: "/private/tmp/keep"),
            markedReportFile: URL(fileURLWithPath: "/private/tmp/report"))
    }

    static func rawPlan(
        name: String = "Home", repository: String = "/Volumes/Backup/restic", names: [String] = [],
        sources: [String] = ["/Users/me"], exclusions: [String] = ["*.tmp"]
    ) -> Plan {
        Plan.newHotPlan(
            name: name, repository: .raw(repository: repository, environmentNames: names), origin: .created,
            hostLabel: "pepper", sources: sources, exclusions: exclusions, now: Date())
    }

    static func s3Plan() -> Plan {
        Plan.newHotPlan(
            name: "Cloud",
            repository: .s3(S3Location(
                provider: .b2, endpoint: URL(string: "https://s3.us-west-004.backblazeb2.com")!,
                bucket: "my-bucket", prefix: "macs/pepper")),
            origin: .created, hostLabel: "pepper", sources: ["/Users/me"], exclusions: [], now: Date())
    }

    static func render(_ plan: Plan, _ invocation: ResticInvocation, resticPath: String = resticPath) -> String {
        ResticCommandText.backup(
            plan: plan, invocation: invocation, resticPath: resticPath, appVersion: "0.1.0",
            resticVersion: "0.20.0-restorey.2")
    }

    static func render(_ plan: Plan, context: ResticContext = context()) -> String {
        render(plan, makeInvocation(.backup, plan: plan, context: context))
    }

    static func lines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    @Test func theFirstLineNamesThePlanAndVersions() {
        let text = Self.render(Self.rawPlan(name: "Jayden’s Mac"))
        #expect(Self.lines(text).first == "# Restorey 0.1.0 (restic 0.20.0-restorey.2): the backup of “Jayden’s Mac”")
    }

    /// A name can't end the comment: a line break in it would make the rest of the name a command.
    @Test func aLineBreakInThePlansNameStaysInTheComment() {
        let text = Self.render(Self.rawPlan(name: "Home\nrm -rf ~\rx"))
        #expect(Self.lines(text).first == "# Restorey 0.1.0 (restic 0.20.0-restorey.2): the backup of “Home rm -rf ~ x”")
        #expect(!text.contains("\nrm -rf"))
    }

    @Test func theCommandIsTheBundledResticByItsFullPath() throws {
        let text = Self.render(Self.rawPlan())
        let last = try #require(Self.lines(text).last)
        #expect(last.hasPrefix("'\(Self.resticPath)' backup "))
        #expect(!Self.lines(text).contains { $0.hasPrefix("restic ") })
    }

    @Test func jsonAndCacheDirAreDropped() throws {
        let plan = Self.rawPlan()
        let invocation = makeInvocation(.backup, plan: plan, context: Self.context())
        #expect(invocation.arguments.contains("--json"))
        #expect(invocation.arguments.contains("--cache-dir"))
        let kept = invocation.arguments.filter { $0 != "--json" && $0 != "--cache-dir" && $0 != Self.cache }

        var joined = invocation
        let index = try #require(joined.arguments.firstIndex(of: "--cache-dir"))
        joined.arguments.replaceSubrange(index...(index + 1), with: ["--cache-dir=\(Self.cache)"])

        for variant in [invocation, joined] {
            let text = Self.render(plan, variant)
            #expect(!text.contains("--json"))
            #expect(!text.contains("--cache-dir"))
            #expect(!text.contains("Restorey/cache"))
            let last = try #require(Self.lines(text).last)
            #expect(last == "'\(Self.resticPath)' " + kept.map(displayQuoted).joined(separator: " "))
        }
    }

    @Test func thePasswordCommandBecomesAPlaceholder() {
        let text = Self.render(Self.rawPlan())
        #expect(!text.contains("RESTIC_PASSWORD_COMMAND"))
        #expect(!text.contains("print-password"))
        #expect(Self.lines(text).contains("export RESTIC_PASSWORD='<repository password>'"))
    }

    @Test func anS3PlanGetsKeyPlaceholders() {
        let text = Self.render(Self.s3Plan())
        #expect(!text.contains("AWS_SHARED_CREDENTIALS_FILE"))
        #expect(!text.contains("AWS_CONFIG_FILE"))
        // The profile names one in Restorey's credentials file, which the command doesn't use.
        #expect(!text.contains("AWS_PROFILE"))
        #expect(Self.lines(text).contains("export AWS_ACCESS_KEY_ID='<access key ID>'"))
        #expect(Self.lines(text).contains("export AWS_SECRET_ACCESS_KEY='<secret access key>'"))
        #expect(Self.lines(text).contains("export RESTIC_REPOSITORY=s3:https://s3.us-west-004.backblazeb2.com/my-bucket/macs/pepper"))
    }

    @Test func aRawPlansKeychainVariablesArePlaceholders() {
        let plan = Self.rawPlan(repository: "rest:https://host/repo", names: ["RESTIC_REST_USERNAME", "RESTIC_REST_PASSWORD"])
        let secret = "s3cr3t-value-not-to-show"
        let text = Self.render(
            plan, context: Self.context(rawEnvironment: ["RESTIC_REST_USERNAME": secret, "RESTIC_REST_PASSWORD": secret]))
        let names = RestoreCommands.variables(plan).map(\.name).filter { $0 != "RESTIC_PASSWORD" }
        #expect(names == ["RESTIC_REST_USERNAME", "RESTIC_REST_PASSWORD"])
        for name in names {
            #expect(Self.lines(text).contains("export \(name)='<value of \(name)>'"))
        }
        #expect(!text.contains(secret))
    }

    /// The address is carried in `RESTIC_REPOSITORY` (`makeInvocation`), never as an argument.
    @Test func userInfoInTheRepositoryAddressIsMasked() {
        let plan = Self.rawPlan(repository: "rest:https://sam:hunter2@host/repo")
        let invocation = makeInvocation(.backup, plan: plan, context: Self.context())
        #expect(invocation.environment["RESTIC_REPOSITORY"] == "rest:https://sam:hunter2@host/repo")
        #expect(!invocation.arguments.contains { $0.contains("hunter2") })
        let text = Self.render(plan, invocation)
        #expect(Self.lines(text).contains("export RESTIC_REPOSITORY='rest:https://<user>:<password>@host/repo'"))
        #expect(!text.contains("hunter2"))
        #expect(!text.contains("sam"))

        // A user with no password (a token, say) is masked too; an address with none is left as it is.
        let token = Self.render(Self.rawPlan(repository: "rest:https://t0ken@host:8000/repo"))
        #expect(Self.lines(token).contains("export RESTIC_REPOSITORY='rest:https://<user>@host:8000/repo'"))
        #expect(!token.contains("t0ken"))
        let plain = Self.render(Self.rawPlan(repository: "rest:https://host:8000/repo"))
        #expect(Self.lines(plain).contains("export RESTIC_REPOSITORY=rest:https://host:8000/repo"))
    }

    /// An unencoded `/`, `?` or `#` in the password doesn't end the user-info early: everything after `://` up to the
    /// last `@`, wherever it is, is masked, failing closed.
    @Test func aPasswordWithASlashIsStillMasked() {
        let text = Self.render(Self.rawPlan(repository: "rest:https://sam:hun/ter@host/repo"))
        #expect(Self.lines(text).contains("export RESTIC_REPOSITORY='rest:https://<user>:<password>@host/repo'"))
        #expect(!text.contains("hun"))
        #expect(!text.contains("ter@"))
        #expect(!text.contains("/ter"))

        let query = Self.render(Self.rawPlan(repository: "rest:https://sam:a?b#c@host/repo"))
        #expect(Self.lines(query).contains("export RESTIC_REPOSITORY='rest:https://<user>:<password>@host/repo'"))
        #expect(!query.contains("a?b#c"))
    }

    /// An `@` in the path or query with no user-info can't be told from a password holding a `/`, `?` or `#`: it is
    /// masked too, so the copied address is wrong rather than a secret leaking.
    @Test func anAtInThePathIsMaskedToo() {
        let path = Self.render(Self.rawPlan(repository: "s3:https://host/bucket/a@b"))
        #expect(Self.lines(path).contains("export RESTIC_REPOSITORY='s3:https://<user>:<password>@b'"))
        let query = Self.render(Self.rawPlan(repository: "rest:https://host/repo?x=a@b"))
        #expect(Self.lines(query).contains("export RESTIC_REPOSITORY='rest:https://<user>:<password>@b'"))
    }

    @Test func perRunFilesAndTheMarkedSkipAreLeftOutWithANote() {
        let plan = Self.rawPlan()
        let invocation = makeInvocation(.backup, plan: plan, context: Self.context())
        for name in [skipMarkedVariable, markedKeepFileVariable, markedReportFileVariable] {
            #expect(invocation.environment[name] != nil)
        }
        let text = Self.render(plan, invocation)
        for name in [skipMarkedVariable, markedKeepFileVariable, markedReportFileVariable] {
            #expect(!text.contains(name))
        }
        #expect(Self.lines(text).contains(
            "# Restorey’s own backups also skip items apps mark as not for backup. This command doesn’t."))
        let attributes = DefaultExclusions.extendedAttributes.joined(separator: ",")
        #expect(Self.lines(text).contains("export \(excludedAttributesVariable)=\(displayQuoted(attributes))"))

        // A plan that doesn't skip them has nothing to say.
        var keeps = plan
        keeps.skipsItemsMarkedNotForBackup = false
        #expect(!Self.render(keeps).contains("mark as not for backup"))
    }

    /// Pasted into a Terminal without Full Disk Access, restic can't read some folders, and the incomplete snapshot lands
    /// in the plan's own history: a `#` line says so, beside the other comment, before the command. The first line and
    /// the command are as they were.
    @Test func itSaysTerminalNeedsFullDiskAccess() throws {
        let line = "# Terminal needs Full Disk Access (System Settings ▸ Privacy & Security), or restic can’t read some "
            + "folders and the snapshot is incomplete."
        var keeps = Self.rawPlan()
        keeps.skipsItemsMarkedNotForBackup = false
        for plan in [Self.rawPlan(), keeps, Self.s3Plan()] {
            let invocation = makeInvocation(.backup, plan: plan, context: Self.context())
            let lines = Self.lines(Self.render(plan, invocation))
            #expect(lines.filter { $0 == line }.count == 1)
            #expect(lines.count >= 3 && lines[lines.count - 2] == line)
            #expect(lines.first == "# Restorey 0.1.0 (restic 0.20.0-restorey.2): the backup of “\(plan.name)”")
            let kept = invocation.arguments.filter { $0 != "--json" && $0 != "--cache-dir" && $0 != Self.cache }
            #expect(lines.last == "'\(Self.resticPath)' " + kept.map(displayQuoted).joined(separator: " "))
        }
    }

    @Test func anUnknownVariableFailsClosed() {
        let plan = Self.rawPlan()
        var invocation = makeInvocation(.backup, plan: plan, context: Self.context())
        invocation.environment["SOMETHING_NEW"] = "maybe-a-secret"
        let text = Self.render(plan, invocation)
        #expect(Self.lines(text).contains("export SOMETHING_NEW='<value of SOMETHING_NEW>'"))
        #expect(!text.contains("maybe-a-secret"))
    }

    /// Review Focus 3: a folder and an exclusion with a space, both quote marks, a line break and a non-ASCII letter come
    /// back from `sh` byte for byte. The rendered text is run whole, its restic swapped for `printf '%s\0'`.
    @Test func shReadsBackEveryByte() async throws {
        let awkward = "/Users/me/a b'c\"d\né"
        let plan = Self.rawPlan(sources: [awkward, "/Users/me/plain"], exclusions: ["\(awkward)/*.tmp"])
        let invocation = makeInvocation(.backup, plan: plan, context: Self.context())
        let standIn = "/restic-stand-in"
        let text = Self.render(plan, invocation, resticPath: standIn)
        let script = text.replacing(shellQuoted(standIn), with: "printf '%s\\0'")
        #expect(script != text)

        let printed = try await RestoreCommandsTests.sh(script)
        let arguments = printed.split(separator: 0, omittingEmptySubsequences: false).dropLast()
            .map { String(decoding: $0, as: UTF8.self) }
        var expected = invocation.arguments.filter { $0 != "--json" }
        let index = try #require(expected.firstIndex(of: "--cache-dir"))
        expected.removeSubrange(index...(index + 1))
        #expect(arguments == expected)
        #expect(arguments.contains(awkward))
        #expect(arguments.contains("--exclude=\(awkward)/*.tmp"))
    }
}
