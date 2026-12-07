import Foundation
import Testing
import TestSupport

@testable import RestoreyCore

/// The restic commands the recovery kit and the Restore Files window give (UI design §5, §7; Review Focus 4).
/// Each one is run through `/bin/sh` here, so what a person pastes into Terminal is what is checked.
@Suite struct RestoreCommandsTests {
    /// Spaces, both quote marks, a non-ASCII letter and a trailing newline.
    static let awkward = "pa ss\"wörd'\n"

    static let planID = UUID()

    static func s3Plan(hostLabel: String = "pepper") -> Plan {
        Plan.newHotPlan(
            name: "Home",
            repository: .s3(S3Location(
                provider: .b2, endpoint: URL(string: "https://s3.us-west-004.backblazeb2.com")!,
                bucket: "my-bucket", prefix: "macs/pepper")),
            origin: .created, hostLabel: hostLabel, sources: ["/Users/me"], exclusions: [], now: Date())
    }

    static func secrets(_ plan: Plan, password: String = awkward, keyID: String = "0045f00dkeyid",
                        secretKey: String = awkward) -> [SecretEntry] {
        [
            SecretEntry(key: .repositoryPassword(plan.id), value: password),
            SecretEntry(key: .s3AccessKeyID(plan.id), value: keyID),
            SecretEntry(key: .s3SecretAccessKey(plan.id), value: secretKey),
        ]
    }

    /// Runs `script` in a clean `/bin/sh` and returns its standard output, byte for byte. The script goes in a
    /// file, not `sh -c`: `Process` passes its arguments in their file-system representation, which decomposes
    /// "ö" (NFD), so an argument would no longer be the bytes a person pastes.
    static func sh(_ script: String, environment: [String: String] = [:]) async throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-sh-\(UUID().uuidString)")
        try Data(script.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let env = ["PATH=/usr/bin:/bin"] + environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        let output = try await Tool.run("/usr/bin/env", ["-i"] + env + ["/bin/sh", file.path])
        #expect(output.status == 0, "sh failed: \(output.stderr)")
        return output.stdout
    }

    // MARK: A chosen snapshot

    static let snapshotID = String(repeating: "0123456789abcdef", count: 4)

    @Test func withoutASnapshotTheCommandsAreAsBefore() {
        let plan = Self.s3Plan()
        let commands = RestoreCommands.make(plan: plan, secrets: [])
        #expect(commands == RestoreCommands.make(plan: plan, secrets: [], snapshot: nil))
        #expect(commands.count == 3)
        #expect(commands[2].title == "Restore the latest snapshot to Restored in your home folder")
        #expect(commands[2].text == "restic restore latest --host pepper --target ~/Restored")
    }

    @Test func aChosenSnapshotIsRestoredByItsID() {
        let plan = Self.s3Plan()
        let chosen = RestoreCommands.ChosenSnapshot(id: Self.snapshotID, when: "7 Dec 2026, 09:51")
        let commands = RestoreCommands.make(plan: plan, secrets: Self.secrets(plan), snapshot: chosen)
        #expect(commands.count == 4)
        #expect(Array(commands[..<2]) == Array(RestoreCommands.make(plan: plan, secrets: Self.secrets(plan))[..<2]))
        #expect(commands[2].title == "Restore the backup from 7 Dec 2026, 09:51 to Restored in your home folder")
        #expect(commands[2].text == "restic restore \(Self.snapshotID) --target ~/Restored")
        #expect(commands[3].title == "Or restore one folder from it")
        #expect(commands[3].text
            == "restic restore \(Self.snapshotID) --target ~/Restored --include '/full/path/of/the/folder'")
        for command in commands[2...] {
            #expect(command.revealedText == command.text)
            #expect(command.revealedDisplayText == command.text)
            #expect(!command.needsSecrets)
            #expect(command.pasteProblem == nil)
        }
        #expect(Set(commands.map(\.id)).count == 4, "each command is its own row")
    }

    /// Only restic's own form of an ID goes into a command; anything else restores the latest, as before.
    @Test func anInvalidSnapshotIDFallsBackToLatest() {
        let plan = Self.s3Plan()
        for id in ["latest; rm -rf ~", String(repeating: "A", count: 64), "01234567", ""] {
            let commands = RestoreCommands.make(
                plan: plan, secrets: [], snapshot: .init(id: id, when: "7 Dec 2026, 09:51"))
            #expect(commands == RestoreCommands.make(plan: plan, secrets: []), "\(id)")
        }
    }

    /// The date is words in a title, never part of a command, and is shown safely.
    @Test func theDateGoesOnlyIntoTheTitleShownSafely() {
        let chosen = RestoreCommands.ChosenSnapshot(id: Self.snapshotID, when: "7 Dec\u{1B}[201~ 2026")
        let commands = RestoreCommands.make(plan: Self.s3Plan(), secrets: [], snapshot: chosen)
        #expect(commands[2].title == "Restore the backup from 7 Dec\u{FFFD}[201~ 2026 to Restored in your home folder")
        #expect(!commands.contains { $0.text.contains("7 Dec") || $0.revealedText.contains("7 Dec") })
    }

    /// The printed kit can't hold a list, so it keeps the latest snapshot and has no one-folder command.
    @Test func theRecoveryKitsCommandsAreUnchanged() {
        let plan = Self.s3Plan()
        let document = RecoveryKitDocument.make(
            RecoveryKitSecrets(plan: plan, secrets: Self.secrets(plan)), createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        let fields = document.sections.first { $0.title == "Restore without Restorey" }?.fields ?? []
        #expect(fields.count == 3)
        #expect(fields.contains { $0.value == "restic restore latest --host pepper --target ~/Restored" })
        #expect(!fields.contains { $0.value.contains("--include") })
    }

    // MARK: Quoting

    @Test func shellQuotingRoundTripsByteForByte() async throws {
        let quoted = shellQuoted(Self.awkward)
        let printed = try await Self.sh("printf %s \(quoted)")
        #expect(printed == Data(Self.awkward.utf8))
    }

    @Test func shellQuotingRoundTripsAnEmptyStringAndLoneQuotes() async throws {
        for text in ["", "'", "''", "\\", "$HOME `id` *", "\n"] {
            let printed = try await Self.sh("printf %s \(shellQuoted(text))")
            #expect(printed == Data(text.utf8), "\(text.debugDescription)")
        }
    }

    /// A backslash is closed out of the quotes and escaped (`'\\'`), as an apostrophe is (`'\''`): sh reads the same
    /// bytes either way, and fish, which takes `\\` and `\'` as escapes inside single quotes, does too.
    @Test func shellQuotingTakesBackslashesOutsideTheQuotes() async throws {
        #expect(shellQuoted(#"a\'b"#) == #"'a'\\''\''b'"#)
        #expect(shellQuoted(#"ends\"#) == #"'ends'\\''"#)
        #expect(shellQuoted(#"\\"#) == #"''\\''\\''"#)
        for text in [#"a\'b"#, #"ends\"#, #"\\"#, #"\'"#, #"x\'; touch y #"#, #"Mum's \ Mac\'s \\"#] {
            let printed = try await Self.sh("printf %s \(shellQuoted(text))")
            #expect(printed == Data(text.utf8), "\(text.debugDescription)")
        }
    }

    /// The escaping is by Unicode scalar, as the shell reads bytes: an apostrophe or a backslash followed by a combining
    /// mark is one Swift `Character`, yet still a raw `'` or `\` to the shell. Compared as scalars, since `String`'s `==`
    /// is canonical equivalence, not bytes.
    @Test func shellQuotingEscapesByScalarNotByCharacter() async throws {
        func scalars(_ s: String) -> [Unicode.Scalar] { Array(s.unicodeScalars) }
        #expect(scalars(shellQuoted("'\u{301}; touch x")) == scalars("'" + #"'\''"# + "\u{301}; touch x'"))
        #expect(scalars(shellQuoted("\\\u{301}")) == scalars("'" + #"'\\'"# + "\u{301}'"))
        #expect(scalars(shellQuoted("\r\n")) == scalars("'\r\n'"))
        for text in ["'\u{301}; touch x", "\\\u{301}", "\r\n", "x'\u{301}\\\u{301}'"] {
            let printed = try await Self.sh("printf %s \(shellQuoted(text))")
            #expect(printed == Data(text.utf8), "\(text.debugDescription)")
        }
    }

    /// Safe only if every scalar is: a letter with a combining mark, or `=` with one, is quoted.
    @Test func displayQuotingDecidesByScalar() {
        func scalars(_ s: String) -> [Unicode.Scalar] { Array(s.unicodeScalars) }
        #expect(scalars(displayQuoted("a\u{301}")) == scalars("'a\u{301}'"))
        #expect(scalars(displayQuoted("=\u{301}x")) == scalars("'=\u{301}x'"))
    }

    /// A word starting with `=` is quoted: interactive zsh would read it as a command's path. A backslash already
    /// makes a word quoted.
    @Test func displayQuotingQuotesALeadingEqualsAndBackslashes() {
        #expect(displayQuoted("=/Volumes/x") == "'=/Volumes/x'")
        #expect(displayQuoted("a=b") == "a=b")
        #expect(displayQuoted("--exclude=x") == "--exclude=x")
        #expect(displayQuoted(#"a\b"#) == #"'a'\\'b'"#)
    }

    /// zsh expands `=word` after a `:` in an assignment's value too (`export R=sftp:nas:=backups` looks up a command
    /// called backups and leaves R empty; `rclone:remote:=ls` becomes `rclone:remote:/bin/ls`): a word holding `:`
    /// immediately followed by `=` is quoted. A `:` or `=` alone, or the two the other way round, leave it bare.
    @Test func displayQuotingQuotesAColonFollowedByEquals() {
        #expect(displayQuoted("sftp:nas:=backups") == "'sftp:nas:=backups'")
        #expect(displayQuoted("rclone:remote:=ls") == "'rclone:remote:=ls'")
        #expect(displayQuoted("a:=") == "'a:='")
        #expect(displayQuoted("sftp:nas:/backups") == "sftp:nas:/backups")
        #expect(displayQuoted("--exclude=a:b") == "--exclude=a:b")
        #expect(displayQuoted("a=:b") == "a=:b")
        #expect(displayQuoted("a:b=c") == "a:b=c")
    }

    // MARK: The commands

    @Test func s3CommandsSetTheRepositoryAndKeysThenListAndRestoreThisMacsLatest() throws {
        let plan = Self.s3Plan()
        let commands = RestoreCommands.make(plan: plan, secrets: Self.secrets(plan))
        #expect(commands.map(\.title) == [
            "Tell restic where the repository is", "List this Mac’s snapshots",
            "Restore the latest snapshot to Restored in your home folder",
        ])
        #expect(commands[0].revealedText.contains(
            "export RESTIC_REPOSITORY=s3:https://s3.us-west-004.backblazeb2.com/my-bucket/macs/pepper"))
        #expect(commands[0].revealedText.contains("export AWS_ACCESS_KEY_ID=" + shellQuoted("0045f00dkeyid")))
        #expect(commands[1].revealedText == "restic snapshots --host pepper")
        #expect(commands[2].revealedText == "restic restore latest --host pepper --target ~/Restored")
        // Nothing secret in the last two, so they read the same either way.
        #expect(commands[1].text == commands[1].revealedText)
        #expect(commands[2].text == commands[2].revealedText)
    }

    @Test func theRevealedSetupCommandHandsResticEverySecretByteForByte() async throws {
        let plan = Self.s3Plan()
        let setup = RestoreCommands.make(plan: plan, secrets: Self.secrets(plan))[0].revealedText
        for (name, expected) in [
            ("RESTIC_REPOSITORY", "s3:https://s3.us-west-004.backblazeb2.com/my-bucket/macs/pepper"),
            ("AWS_ACCESS_KEY_ID", "0045f00dkeyid"),
            ("AWS_SECRET_ACCESS_KEY", Self.awkward),
            // restic trims what its password command prints, so the repository's password is the trimmed one
            // (`RestoreCommands.resticPassword`); the end-to-end test below opens a real repository with it.
            ("RESTIC_PASSWORD", "pa ss\"wörd'"),
        ] {
            let printed = try await Self.sh(setup + "\nprintf %s \"$\(name)\"")
            #expect(printed == Data(expected.utf8), "\(name)")
        }
    }

    @Test func theMaskedTextHoldsNoSecretValue() {
        let plan = Self.s3Plan()
        let secrets = Self.secrets(plan, password: "correct horse battery", keyID: "0045f00dkeyid",
                                   secretKey: "K005supersecretkey")
        let masked = RestoreCommands.make(plan: plan, secrets: secrets).map(\.text).joined(separator: "\n")
        for secret in secrets { #expect(!masked.contains(secret.value), "\(secret.key.account)") }
        #expect(masked.contains("export RESTIC_PASSWORD=••••••••"))
        #expect(masked.contains("export AWS_SECRET_ACCESS_KEY=••••••••"))
        #expect(masked.contains("export RESTIC_REPOSITORY=s3:https://s3.us-west-004.backblazeb2.com/my-bucket/macs/pepper"))
    }

    @Test func theMaskedTextIsTheSameBeforeTheSecretsAreFetched() {
        let plan = Self.s3Plan()
        let fetched = RestoreCommands.make(plan: plan, secrets: Self.secrets(plan)).map(\.text)
        let before = RestoreCommands.make(plan: plan, secrets: []).map(\.text)
        #expect(before == fetched)
        // A secret that isn't there can't be revealed: it stays dots, never an empty value.
        let unrevealed = RestoreCommands.make(plan: plan, secrets: [])[0].revealedText
        #expect(unrevealed.contains("export RESTIC_PASSWORD=••••••••"))
    }

    /// Whether a command needs the secrets comes from the plan, not from what has been fetched: before any
    /// fetch the masked and revealed texts are the same dots, and a copy then must still ask and fetch first.
    @Test func theFirstCommandNeedsSecretsEvenBeforeTheyAreFetched() {
        let plan = Self.s3Plan()
        for secrets in [[], Self.secrets(plan)] {
            #expect(RestoreCommands.make(plan: plan, secrets: secrets).map(\.needsSecrets) == [true, false, false])
        }
        let local = Plan.newHotPlan(
            name: "Drive", repository: .raw(repository: "/Volumes/Backup/restic", environmentNames: []),
            origin: .created, hostLabel: "pepper", sources: ["/Users/me"], exclusions: [], now: Date())
        // The password alone is a secret.
        #expect(RestoreCommands.make(plan: local, secrets: []).map(\.needsSecrets) == [true, false, false])
    }

    @Test func aHostLabelWithSpacesIsQuoted() async throws {
        let plan = Self.s3Plan(hostLabel: "Jayden's MacBook Pro")
        let commands = RestoreCommands.make(plan: plan, secrets: Self.secrets(plan))
        #expect(commands[1].revealedText == "restic snapshots --host " + shellQuoted("Jayden's MacBook Pro"))
        let printed = try await Self.sh("printf %s " + commands[1].revealedText.dropFirst("restic snapshots --host ".count))
        #expect(printed == Data("Jayden's MacBook Pro".utf8))
    }

    @Test func aRawPlanExportsEachEnvironmentVariableInThePlansOrder() async throws {
        let plan = Plan.newHotPlan(
            name: "NAS", repository: .raw(repository: "rest:https://nas.local:8000/mac",
                                          environmentNames: ["RESTIC_REST_USERNAME", "RESTIC_REST_PASSWORD"]),
            origin: .adopted, hostLabel: "pepper", sources: ["/Users/me"], exclusions: [], now: Date())
        let secrets = [
            SecretEntry(key: .repositoryPassword(plan.id), value: "pw"),
            SecretEntry(key: .environment(plan.id, name: "RESTIC_REST_USERNAME"), value: "me"),
            SecretEntry(key: .environment(plan.id, name: "RESTIC_REST_PASSWORD"), value: Self.awkward),
        ]
        let setup = RestoreCommands.make(plan: plan, secrets: secrets)[0]
        #expect(setup.text == """
            export RESTIC_REPOSITORY=rest:https://nas.local:8000/mac
            export RESTIC_PASSWORD=••••••••
            export RESTIC_REST_USERNAME=••••••••
            export RESTIC_REST_PASSWORD=••••••••
            """)
        let printed = try await Self.sh(setup.revealedText + "\nprintf %s \"$RESTIC_REST_PASSWORD\"")
        #expect(printed == Data(Self.awkward.utf8))
    }

    @Test func resticsPasswordIsTheStoredOneWithoutSurroundingWhiteSpace() {
        #expect(RestoreCommands.resticPassword(Self.awkward) == "pa ss\"wörd'")
        #expect(RestoreCommands.resticPassword(" \t pw  word \r\n") == "pw  word")
        // Go's unicode.IsSpace: no-break and ideographic spaces count, a combining mark doesn't.
        #expect(RestoreCommands.resticPassword("\u{00A0}pw\u{3000}") == "pw")
        #expect(RestoreCommands.resticPassword("pw \u{0301}") == "pw \u{0301}")
        #expect(RestoreCommands.resticPassword("plain") == "plain")
    }

    // MARK: A control character: not offered for pasting

    static func pasteProblem(_ what: String) -> String {
        "Restorey doesn’t offer this command for pasting: \(what) has a character that a terminal would read as a "
            + "keystroke. Type it into Terminal by hand, without pasting any of it."
    }

    /// Displayed text never holds a character `PasteSafety` refuses: each is shown as U+FFFD, and the command's line
    /// breaks are its own.
    static func expectDisplaySafe(_ command: RestoreCommands.Command, sourceLocation: SourceLocation = #_sourceLocation) {
        for text in [command.text, command.revealedDisplayText] {
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                #expect(PasteSafety.unsafeScalar(in: String(line)) == nil, "\(text.debugDescription)",
                        sourceLocation: sourceLocation)
            }
        }
    }

    /// A host label stored before the form refused control characters: the two commands passing it can't be pasted, and
    /// say so; what they would paste is unchanged, so `sh` still reads the label byte for byte.
    @Test func aHostLabelWithAControlCharacterGivesCommandsThatCantBePasted() async throws {
        let label = "pep\u{15}per"
        let plan = Self.s3Plan(hostLabel: label)
        let commands = RestoreCommands.make(plan: plan, secrets: Self.secrets(plan, password: "pw", secretKey: "sk"))
        #expect(commands[0].pasteProblem == nil)
        for command in commands.dropFirst() {
            #expect(command.pasteProblem == Self.pasteProblem("the host label “pep\u{FFFD}per”"))
            Self.expectDisplaySafe(command)
        }
        #expect(commands[1].text == "restic snapshots --host 'pep\u{FFFD}per'")
        #expect(commands[1].revealedText == "restic snapshots --host " + shellQuoted(label))
        #expect(commands[2].revealedText == "restic restore latest --host \(shellQuoted(label)) --target ~/Restored")
        let printed = try await Self.sh("printf %s " + commands[1].revealedText.dropFirst("restic snapshots --host ".count))
        #expect(printed == Data(label.utf8))
    }

    @Test func aRepositoryAddressWithAControlCharacterGivesASetupCommandThatCantBePasted() async throws {
        let address = "sftp:nas:/x\u{1B}[201~y"
        let plan = Plan.newHotPlan(
            name: "NAS", repository: .raw(repository: address, environmentNames: []), origin: .adopted,
            hostLabel: "pepper", sources: ["/Users/me"], exclusions: [], now: Date())
        for secrets in [[], [SecretEntry(key: .repositoryPassword(plan.id), value: "pw")]] {
            let commands = RestoreCommands.make(plan: plan, secrets: secrets)
            #expect(commands[0].pasteProblem == Self.pasteProblem("the repository address “sftp:nas:/x\u{FFFD}[201~y”"))
            #expect(commands.dropFirst().map(\.pasteProblem) == [nil, nil])
            Self.expectDisplaySafe(commands[0])
            #expect(commands[0].text.hasPrefix("export RESTIC_REPOSITORY='sftp:nas:/x\u{FFFD}[201~y'\n"))
        }
        let setup = RestoreCommands.make(plan: plan, secrets: [SecretEntry(key: .repositoryPassword(plan.id), value: "pw")])[0]
        let printed = try await Self.sh(setup.revealedText + "\nprintf %s \"$RESTIC_REPOSITORY\"")
        #expect(printed == Data(address.utf8))
    }

    /// A secret's paste problem names the kind of secret, never its value, and is known only once the secrets are here.
    @Test func aSecretWithAControlCharacterIsNamedByKindNeverByValue() async throws {
        let plan = Self.s3Plan()
        let secret = "K005sec\u{15}ret-value"
        #expect(RestoreCommands.make(plan: plan, secrets: [])[0].pasteProblem == nil)
        let cases: [([SecretEntry], String)] = [
            (Self.secrets(plan, password: "pw\u{9}x", secretKey: "sk"), "the repository password"),
            (Self.secrets(plan, password: "pw", keyID: "id\u{7F}", secretKey: "sk"), "the key ID"),
            (Self.secrets(plan, password: "pw", secretKey: secret), "the secret key"),
        ]
        for (secrets, kind) in cases {
            let setup = RestoreCommands.make(plan: plan, secrets: secrets)[0]
            #expect(setup.pasteProblem == Self.pasteProblem(kind))
            Self.expectDisplaySafe(setup)
            for entry in secrets { #expect(setup.pasteProblem?.contains(entry.value) == false) }
        }
        let raw = Plan.newHotPlan(
            name: "NAS", repository: .raw(repository: "rest:https://nas.local:8000/mac", environmentNames: ["RESTIC_REST_PASSWORD"]),
            origin: .adopted, hostLabel: "pepper", sources: ["/Users/me"], exclusions: [], now: Date())
        let rawSetup = RestoreCommands.make(plan: raw, secrets: [
            SecretEntry(key: .repositoryPassword(raw.id), value: "pw"),
            SecretEntry(key: .environment(raw.id, name: "RESTIC_REST_PASSWORD"), value: secret),
        ])[0]
        #expect(rawSetup.pasteProblem == Self.pasteProblem("the value of RESTIC_REST_PASSWORD"))
        // What would be pasted is unchanged: `sh` reads the secret byte for byte.
        let setup = RestoreCommands.make(plan: plan, secrets: Self.secrets(plan, password: "pw", secretKey: secret))[0]
        #expect(setup.revealedDisplayText.contains("export AWS_SECRET_ACCESS_KEY='K005sec\u{FFFD}ret-value'"))
        let printed = try await Self.sh(setup.revealedText + "\nprintf %s \"$AWS_SECRET_ACCESS_KEY\"")
        #expect(printed == Data(secret.utf8))
        // Its description and mirror still never hold a revealed text.
        var mirrored = ""
        dump(setup, to: &mirrored)
        #expect(!String(describing: setup).contains("K005"))
        #expect(!mirrored.contains("K005"))
    }

    /// A raw plan's variable name with a control character (a hand-edited `config.json`; only the form checks names):
    /// the setup command can't be pasted, the name shown safely, while `sh` would still read it as before.
    @Test func aVariableNameWithAControlCharacterGivesASetupCommandThatCantBePasted() {
        let name = "X\u{15}touch y\n"
        let plan = Plan.newHotPlan(
            name: "NAS", repository: .raw(repository: "rest:https://nas.local:8000/mac", environmentNames: [name]),
            origin: .adopted, hostLabel: "pepper", sources: ["/Users/me"], exclusions: [], now: Date())
        for secrets in [[], [SecretEntry(key: .repositoryPassword(plan.id), value: "pw"),
                             SecretEntry(key: .environment(plan.id, name: name), value: "v")]] {
            let commands = RestoreCommands.make(plan: plan, secrets: secrets)
            #expect(commands[0].pasteProblem == Self.pasteProblem("the variable name “X\u{FFFD}touch y\u{FFFD}”"))
            #expect(commands.dropFirst().map(\.pasteProblem) == [nil, nil])
            Self.expectDisplaySafe(commands[0])
            #expect(commands[0].revealedText.contains("export \(name)="))
        }
    }

    /// Without a control character, nothing changes: no paste problem, and the revealed text displayed is the one copied.
    @Test func commandsWithoutAControlCharacterAreUnchanged() {
        let plan = Self.s3Plan(hostLabel: "Jayden’s MacBook Pro 👩‍💻")
        let secrets = Self.secrets(plan, password: "correct horse", keyID: "0045f00dkeyid", secretKey: "K005 é \u{200E}")
        for commands in [RestoreCommands.make(plan: plan, secrets: secrets), RestoreCommands.make(plan: plan, secrets: [])] {
            #expect(commands.map(\.pasteProblem) == [nil, nil, nil])
            #expect(commands.map(\.revealedDisplayText) == commands.map(\.revealedText))
            #expect(commands[1].text == commands[1].revealedText)
        }
    }

    // MARK: End to end

    /// A repository made the way the agent makes one (the password through `RESTIC_PASSWORD_COMMAND`, from the
    /// stored bytes, trailing newline and all), then opened and restored with nothing but the kit's commands,
    /// pasted into a clean shell.
    @Test(.runsRestic) func theCommandsRestoreARepositoryResticMadeFromTheStoredPassword() async throws {
        let restic = try TestBinaries.requireRestic()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("restorey-commands-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let home = root.appendingPathComponent("home")
        let cache = root.appendingPathComponent("cache")
        for dir in [source, home, cache] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        try Data("restored byte for byte\n".utf8).write(to: source.appendingPathComponent("file.txt"))
        let stored = root.appendingPathComponent("stored-password")
        try Data(Self.awkward.utf8).write(to: stored)
        let helper = root.appendingPathComponent("helper.sh")
        try "#!/bin/sh\ncat \(shellQuoted(stored.path))\n".write(to: helper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        let repository = root.appendingPathComponent("repo").path
        let agentLike = [
            "RESTIC_REPOSITORY": repository, "RESTIC_PASSWORD_COMMAND": helper.path, "RESTIC_CACHE_DIR": cache.path,
            "HOME": home.path,
        ]
        _ = try await Self.sh("\(shellQuoted(restic.path)) init -q", environment: agentLike)
        _ = try await Self.sh(
            "\(shellQuoted(restic.path)) backup -q --host 'Jayden'\\''s Mac' \(shellQuoted(source.path))",
            environment: agentLike)

        let plan = Plan.newHotPlan(
            name: "Local", repository: .raw(repository: repository, environmentNames: []), origin: .created,
            hostLabel: "Jayden's Mac", sources: [source.path], exclusions: [], now: Date())
        let commands = RestoreCommands.make(
            plan: plan, secrets: [SecretEntry(key: .repositoryPassword(plan.id), value: Self.awkward)])
        let script = commands.map(\.revealedText).joined(separator: "\n")
        _ = try await Self.sh(script, environment: [
            "HOME": home.path, "RESTIC_CACHE_DIR": cache.path,
            "PATH": restic.deletingLastPathComponent().path + ":/usr/bin:/bin",
        ])

        let restored = home.appendingPathComponent("Restored").appendingPathComponent(source.path)
            .appendingPathComponent("file.txt")
        #expect(try Data(contentsOf: restored) == Data("restored byte for byte\n".utf8))
    }
}
