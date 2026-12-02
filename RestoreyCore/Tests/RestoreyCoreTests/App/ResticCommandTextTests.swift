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
        #expect(Self.lines(text).first == ": 'Restorey 0.1.0 (restic 0.20.0-restorey.2): the backup of “Jayden’s Mac”'")
    }

    /// A name stays on the first line: its line breaks and control characters become spaces.
    @Test func aLineBreakInThePlansNameStaysOnTheFirstLine() {
        let text = Self.render(Self.rawPlan(name: "Home\nrm -rf ~\rx"))
        #expect(Self.lines(text).first == ": 'Restorey 0.1.0 (restic 0.20.0-restorey.2): the backup of “Home rm -rf ~ x”'")
        #expect(!text.contains("\nrm -rf"))
    }

    /// Line breaks are flattened by scalar: `"\r\n"` is one `Character`, and a combining mark after a line break
    /// mustn't hide it.
    @Test func lineBreaksInsideGraphemeClustersAreFlattenedToo() {
        func first(_ name: String) -> [Unicode.Scalar] { Array((Self.lines(Self.render(Self.rawPlan(name: name))).first ?? "").unicodeScalars) }
        func expected(_ shown: String) -> [Unicode.Scalar] {
            Array(": 'Restorey 0.1.0 (restic 0.20.0-restorey.2): the backup of “\(shown)”'".unicodeScalars)
        }
        #expect(first("a\n\u{301}b") == expected("a \u{301}b"))
        #expect(first("a\r\nb") == expected("a  b"))
        #expect(Self.lines(Self.render(Self.rawPlan(name: "a\r\nb"))).count
            == Self.lines(Self.render(Self.rawPlan(name: "ab"))).count)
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
            ": 'Restorey’s own backups also skip items apps mark as not for backup. This command doesn’t.'"))
        let attributes = DefaultExclusions.extendedAttributes.joined(separator: ",")
        #expect(Self.lines(text).contains("export \(excludedAttributesVariable)=\(displayQuoted(attributes))"))

        // A plan that doesn't skip them has nothing to say.
        var keeps = plan
        keeps.skipsItemsMarkedNotForBackup = false
        #expect(!Self.render(keeps).contains("mark as not for backup"))
    }

    /// Pasted into a Terminal without Full Disk Access, restic can't read some folders, and the incomplete snapshot lands
    /// in the plan's own history: a note line says so, beside the other note, before the command. The first line and
    /// the command are as they were.
    @Test func itSaysTerminalNeedsFullDiskAccess() throws {
        let line = ": 'Terminal needs Full Disk Access (System Settings ▸ Privacy & Security), or restic can’t read some "
            + "folders and the snapshot is incomplete.'"
        var keeps = Self.rawPlan()
        keeps.skipsItemsMarkedNotForBackup = false
        for plan in [Self.rawPlan(), keeps, Self.s3Plan()] {
            let invocation = makeInvocation(.backup, plan: plan, context: Self.context())
            let lines = Self.lines(Self.render(plan, invocation))
            #expect(lines.filter { $0 == line }.count == 1)
            #expect(lines.count >= 3 && lines[lines.count - 2] == line)
            #expect(lines.first == ": 'Restorey 0.1.0 (restic 0.20.0-restorey.2): the backup of “\(plan.name)”'")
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

    // MARK: Pasted into an interactive shell

    /// The shells a person pastes into: Terminal's default zsh as it comes (no rc files, so `interactivecomments` is
    /// off and a `#` line is a command, not a comment), bash and sh. Each is interactive (`-i`) and reads the pasted
    /// text on standard input, which in zsh parses it as an interactive paste does: a `# … (a & b)` line is a parse
    /// error there, and a plan name in it would run (`pastedTextWithHashLinesFailsInStockZsh` keeps that harness honest).
    static let interactiveShells: [[String]] = [
        ["/bin/zsh", "-f", "-i"], ["/bin/bash", "--noprofile", "--norc", "-i"], ["/bin/sh", "-i"],
    ]

    /// fish, the owner's login shell, isn't on every Mac or runner: its test is skipped where it is absent.
    static let fishPath = ["/opt/homebrew/bin/fish", "/usr/local/bin/fish", "/usr/bin/fish"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    /// Names that would run something, open a quote or expand history if the first line weren't inert data.
    /// The backslashes are for fish, which reads `\'` and `\\` as escapes inside single quotes.
    static let hostileNames = [
        "x; touch injected-a",
        "Mum's Mac & (Work) `touch injected-b` $(touch injected-c) it’s !! !-1 !touch",
        "Home\ntouch injected-d",
        #"a\'; touch injected-e #"#,
        #"a\'b"#,
        #"ends in a backslash\"#,
        #"\\"#,
        #"Mum's \ Mac\'s \\ ’n' \"#,
        // An apostrophe or backslash with a combining mark: one Swift Character, still a raw byte to the shell.
        "x'\u{301}; touch injected-f #",
        "y\\\u{301}'; touch injected-g #",
    ]

    /// Arguments that need the same care: a folder and an exclusion with `\'` or a final `\`, and a repository and a
    /// folder starting with `=` (interactive zsh reads `=word` as a command's path, in an assignment's value too).
    static func hostileArgumentsPlan() -> Plan {
        rawPlan(
            repository: "=/Volumes/Backup/eq",
            sources: [#"/Users/me/a\'b"#, #"/Users/me/ends\"#, "=/Users/me/eq"],
            exclusions: [#"/Users/me/x\'y/*"#, #"/Users/me/z\"#, "/Users/me/q'\u{301}r", "/Users/me/s\\\u{301}'t"])
    }

    /// What happened when `text` was pasted into `shell`: what the stand-in restic recorded (one block per run), what
    /// the shell printed, and what is left in the folder the shell ran in (it starts empty).
    struct Paste {
        var record: String
        var output: Tool.Output
        var leftInFolder: [String]
    }

    /// Pastes `text` into `shell`, started in an empty folder with a minimal environment and a home of its own (so no
    /// rc file or history of this Mac's is read or written). `standIn` is where `text` expects its restic.
    static func paste(_ text: String, into shell: [String], standIn: URL, record: URL) async throws -> Paste {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-paste-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("cwd"), home = root.appendingPathComponent("home")
        for url in [folder, home] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: root) }
        // A last line after the command: an unclosed quote above would swallow it.
        let input = text + "\nprintf 'end\\n' >> \(shellQuoted(record.path))\n"
        let file = root.appendingPathComponent("paste.txt")
        try Data(input.utf8).write(to: file)
        // A UTF-8 locale, as Terminal sets: without one, bash's readline reads each byte of `“` as a Meta key.
        let environment = ["PATH=/usr/bin:/bin", "HOME=\(home.path)", "TERM=dumb", "LANG=en_AU.UTF-8",
                           "XDG_CONFIG_HOME=\(home.path)", "XDG_DATA_HOME=\(home.path)"]
        let launcher = #"cd "$1" || exit 97; f=$2; shift 2; exec "$@" <"$f""#
        let output = try await Tool.run(
            "/usr/bin/env", ["-i"] + environment + ["/bin/sh", "-c", launcher, "launcher", folder.path, file.path] + shell)
        let recorded = (try? String(contentsOf: record, encoding: .utf8)) ?? ""
        return Paste(
            record: recorded, output: output,
            leftInFolder: try FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    /// A stand-in for restic that records each run's arguments and the two variables it is given, one per line.
    static func standIn(in folder: URL) throws -> (standIn: URL, record: URL) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let standIn = folder.appendingPathComponent("restic stand-in"), record = folder.appendingPathComponent("record")
        let script = """
            #!/bin/sh
            {
              echo run
              for a in "$@"; do printf 'arg=%s\\n' "$a"; done
              printf 'RESTIC_REPOSITORY=%s\\n' "$RESTIC_REPOSITORY"
              printf 'RESTIC_PASSWORD=%s\\n' "$RESTIC_PASSWORD"
            } >> \(shellQuoted(record.path))

            """
        try Data(script.utf8).write(to: standIn)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: standIn.path)
        return (standIn, record)
    }

    /// The text for each hostile name, pasted into `shell`: the stand-in ran once, with the arguments and variables
    /// the backup has, the line after the command ran too, and nothing else did.
    static func expectPastesRunOnlyTheCommand(in shell: [String]) async throws {
        // zsh expands `=word` after a `:` in an assignment's value, so these addresses must arrive exactly.
        let colonEquals = ["sftp:nas:=x", "rclone:remote:=ls"].map { rawPlan(repository: $0) }
        for plan in hostileNames.map({ rawPlan(name: $0) }) + [hostileArgumentsPlan()] + colonEquals {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-standin-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let (standIn, record) = try standIn(in: folder)
            let name = plan.name
            let invocation = makeInvocation(.backup, plan: plan, context: context())
            let text = render(plan, invocation, resticPath: standIn.path)
            let pasted = try await paste(text, into: shell, standIn: standIn, record: record)

            var arguments = invocation.arguments.filter { $0 != "--json" }
            let index = try #require(arguments.firstIndex(of: "--cache-dir"))
            arguments.removeSubrange(index...(index + 1))
            let expected = (["run"] + arguments.map { "arg=\($0)" }
                + ["RESTIC_REPOSITORY=\(plan.repository.resticRepository)", "RESTIC_PASSWORD=<repository password>",
                   "end", ""])
                .joined(separator: "\n")
            let context = "\(shell.joined(separator: " ")), plan named \(name.debugDescription): \(pasted.output.text)"
            // As bytes: `String`'s `==` would accept a canonically equivalent but different spelling.
            #expect(Array(pasted.record.utf8) == Array(expected.utf8), "\(context)")
            #expect(pasted.leftInFolder.isEmpty, "something else ran: \(pasted.leftInFolder); \(context)")
            for complaint in ["parse error", "not found", "unmatched", "syntax error", "event not found"] {
                #expect(!pasted.output.stderr.contains(complaint), "\(context)")
            }
        }
    }

    /// The harness reproduces what a paste into stock zsh does with `#` lines; otherwise the tests below could pass by
    /// accident.
    @Test func pastedTextWithHashLinesFailsInStockZsh() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-standin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let (standIn, record) = try Self.standIn(in: folder)
        let zsh = Self.interactiveShells[0]
        let probe = try await Self.paste(
            "[[ -o interactivecomments ]] && print ic=on || print ic=off", into: zsh, standIn: standIn, record: record)
        #expect(String(decoding: probe.output.stdout, as: UTF8.self).contains("ic=off"), "\(probe.output.text)")
        let hash = try await Self.paste(
            "# Terminal (System Settings ▸ Privacy & Security)\n# the backup of “x; touch injected”", into: zsh,
            standIn: standIn, record: record)
        #expect(hash.output.stderr.contains("zsh: parse error near `)'"), "\(hash.output.text)")
        #expect(!hash.leftInFolder.isEmpty, "the name's command ran: \(hash.output.text)")
    }

    /// A folder name that ends the restic line early when pasted: U+0015 is readline's "discard line" (^U) in bash and
    /// sh, which macOS's bash 3.2 reads as a keystroke even inside quotes, since it has no bracketed paste.
    static let keystrokeFolder = "/Users/me/x\u{15}touch injected-h\n"

    /// The harness sees a control character read as a keystroke: text shaped like what Copy as restic Command gave
    /// before it refused such names (the folder single-quoted, as `shellQuoted` still does), pasted into bash and sh,
    /// runs the folder name's command. Otherwise the refusal below could be tested against a harness blind to it.
    @Test(arguments: [interactiveShells[1], interactiveShells[2]])
    func aControlCharacterInAQuotedFolderRunsACommandInBashAndSh(_ shell: [String]) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-standin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let (standIn, record) = try Self.standIn(in: folder)
        let text = "\(shellQuoted(standIn.path)) backup --host=pepper -- \(shellQuoted(Self.keystrokeFolder))"
        let pasted = try await Self.paste(text, into: shell, standIn: standIn, record: record)
        #expect(pasted.leftInFolder == ["injected-h"], "\(shell.joined(separator: " ")): \(pasted.output.text)")
    }

    @Test(arguments: interactiveShells)
    func pastedIntoAnInteractiveShellOnlyTheCommandRuns(_ shell: [String]) async throws {
        try await Self.expectPastesRunOnlyTheCommand(in: shell)
    }

    /// Skipped where fish isn't installed; the suite never depends on it.
    @Test(.enabled(if: fishPath != nil, "fish isn't installed"))
    func pastedIntoFishOnlyTheCommandRuns() async throws {
        try await Self.expectPastesRunOnlyTheCommand(in: [try #require(Self.fishPath), "--no-config", "-i"])
    }
}
