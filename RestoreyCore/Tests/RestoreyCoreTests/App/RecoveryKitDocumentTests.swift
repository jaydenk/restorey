import Foundation
import Testing

@testable import RestoreyCore

/// The recovery kit's contents (UI design §7, product spec §7): the repository address and password, the backend
/// credential names and values, the host label and the restic commands to restore without Restorey.
@Suite struct RecoveryKitDocumentTests {
    static let created = Date(timeIntervalSince1970: 1_794_000_000)

    static func s3Kit(checkIn: Bool) -> RecoveryKitSecrets {
        var plan = RestoreCommandsTests.s3Plan()
        plan.hasCheckInURL = checkIn
        var secrets = RestoreCommandsTests.secrets(plan, password: "correct horse battery", keyID: "0045f00dkeyid",
                                                   secretKey: "K005supersecretkey")
        if checkIn { secrets.append(SecretEntry(key: .checkInURL(plan.id), value: "https://hc-ping.com/abc-123")) }
        return RecoveryKitSecrets(plan: plan, secrets: secrets)
    }

    static func field(_ document: RecoveryKitDocument, _ section: String, _ label: String) -> RecoveryKitDocument.Field? {
        document.sections.first { $0.title == section }?.fields.first { $0.label == label }
    }

    @Test func anS3KitHasTheRepositoryKeysThisMacTheCommandsAndTheCheckInURL() {
        let kit = Self.s3Kit(checkIn: true)
        let document = RecoveryKitDocument.make(kit, createdAt: Self.created)
        #expect(document.sections.map(\.title) == [
            "Repository", "Storage keys", "This Mac", "Restore without Restorey", "Check-in URL",
        ])
        #expect(Self.field(document, "Repository", "Address") == RecoveryKitDocument.Field(
            label: "Address", value: "s3:https://s3.us-west-004.backblazeb2.com/my-bucket/macs/pepper", isSecret: false))
        #expect(Self.field(document, "Repository", "Password") == RecoveryKitDocument.Field(
            label: "Password", value: "correct horse battery", isSecret: true))
        #expect(Self.field(document, "Storage keys", "Key ID") == RecoveryKitDocument.Field(
            label: "Key ID", value: "0045f00dkeyid", isSecret: true))
        #expect(Self.field(document, "Storage keys", "Secret key") == RecoveryKitDocument.Field(
            label: "Secret key", value: "K005supersecretkey", isSecret: true))
        #expect(Self.field(document, "This Mac", "Host label") == RecoveryKitDocument.Field(
            label: "Host label", value: "pepper", isSecret: false))
        #expect(Self.field(document, "Check-in URL", "Check-in URL") == RecoveryKitDocument.Field(
            label: "Check-in URL", value: "https://hc-ping.com/abc-123", isSecret: true))
        #expect(document.planName == "Home")
        #expect(document.createdAt == Self.created)
    }

    @Test func theRestoreSectionIsTheRestoreCommands() {
        let kit = Self.s3Kit(checkIn: false)
        let document = RecoveryKitDocument.make(kit, createdAt: Self.created)
        let commands = RestoreCommands.make(plan: kit.plan, secrets: kit.secrets)
        let fields = document.sections.first { $0.title == "Restore without Restorey" }!.fields
        #expect(fields.map(\.label) == commands.map(\.title))
        #expect(fields.map(\.value) == commands.map(\.revealedText))
        #expect(fields.map(\.concealed) == commands.map(\.text))
        // Only the first command carries secrets.
        #expect(fields.map(\.isSecret) == [true, false, false])
    }

    @Test func theEnvironmentCommandIsSecretEvenWhenItsValuesAreMissing() {
        let plan = RestoreCommandsTests.s3Plan()
        let document = RecoveryKitDocument.make(RecoveryKitSecrets(plan: plan, secrets: []), createdAt: Self.created)
        let fields = document.sections.first { $0.title == "Restore without Restorey" }!.fields
        #expect(fields.map(\.isSecret) == [true, false, false])
    }

    @Test func noCheckInURLNoSection() {
        let document = RecoveryKitDocument.make(Self.s3Kit(checkIn: false), createdAt: Self.created)
        #expect(!document.sections.map(\.title).contains("Check-in URL"))
    }

    @Test func aRawKitListsEachEnvironmentNameAndValue() {
        let plan = Plan.newHotPlan(
            name: "NAS", repository: .raw(repository: "rest:https://nas.local:8000/mac",
                                          environmentNames: ["RESTIC_REST_USERNAME", "RESTIC_REST_PASSWORD"]),
            origin: .adopted, hostLabel: "pepper", sources: ["/Users/me"], exclusions: [], now: Date())
        let kit = RecoveryKitSecrets(plan: plan, secrets: [
            SecretEntry(key: .repositoryPassword(plan.id), value: "pw"),
            SecretEntry(key: .environment(plan.id, name: "RESTIC_REST_USERNAME"), value: "me"),
            SecretEntry(key: .environment(plan.id, name: "RESTIC_REST_PASSWORD"), value: "rest-secret"),
        ])
        let document = RecoveryKitDocument.make(kit, createdAt: Self.created)
        #expect(document.sections.map(\.title) == ["Repository", "Environment variables", "This Mac", "Restore without Restorey"])
        #expect(document.sections[1].fields == [
            RecoveryKitDocument.Field(label: "RESTIC_REST_USERNAME", value: "me", isSecret: true),
            RecoveryKitDocument.Field(label: "RESTIC_REST_PASSWORD", value: "rest-secret", isSecret: true),
        ])
    }

    @Test func aLocalFolderNeedsNoKeys() {
        let plan = Plan.newHotPlan(
            name: "Drive", repository: .raw(repository: "/Volumes/Backup/restic", environmentNames: []),
            origin: .created, hostLabel: "pepper", sources: ["/Users/me"], exclusions: [], now: Date())
        let kit = RecoveryKitSecrets(plan: plan, secrets: [SecretEntry(key: .repositoryPassword(plan.id), value: "pw")])
        let document = RecoveryKitDocument.make(kit, createdAt: Self.created)
        #expect(document.sections.map(\.title) == ["Repository", "This Mac", "Restore without Restorey"])
    }

    @Test func thePasswordIsTheOneResticUses() {
        // restic trims its password command's output, so a stored trailing newline was never part of the
        // repository's password, and a kit that kept it would fail at restic's prompt.
        let plan = RestoreCommandsTests.s3Plan()
        let kit = RecoveryKitSecrets(plan: plan, secrets: RestoreCommandsTests.secrets(plan))
        let document = RecoveryKitDocument.make(kit, createdAt: Self.created)
        #expect(Self.field(document, "Repository", "Password")?.value == "pa ss\"wörd'")
        // Backend keys reach restic as they are stored, so they stay byte for byte.
        #expect(Self.field(document, "Storage keys", "Secret key")?.value == RestoreCommandsTests.awkward)
    }

    @Test func aSecretFieldIsConcealedAsDotsAndAPlainOneIsShown() {
        let document = RecoveryKitDocument.make(Self.s3Kit(checkIn: true), createdAt: Self.created)
        let password = Self.field(document, "Repository", "Password")!
        #expect(password.concealed == "••••••••")
        let address = Self.field(document, "Repository", "Address")!
        #expect(address.concealed == address.value)
        let everything = document.sections.flatMap(\.fields).map(\.concealed).joined(separator: "\n")
        for secret in Self.s3Kit(checkIn: true).secrets { #expect(!everything.contains(secret.value)) }
    }

    @Test func itsDescriptionNamesNoSecret() {
        let kit = Self.s3Kit(checkIn: true)
        let document = RecoveryKitDocument.make(kit, createdAt: Self.created)
        let dumped = [String(describing: document), String(reflecting: document), "\(document.sections)"]
            .joined(separator: "\n")
        var mirrored = ""
        dump(document, to: &mirrored)
        for secret in kit.secrets {
            #expect(!dumped.contains(secret.value), "\(secret.key.account)")
            #expect(!mirrored.contains(secret.value), "\(secret.key.account)")
        }
    }

    // MARK: Digest

    /// Task 9: the kit's digest is made from the plan alone (its address, host label, the names of the keys the kit
    /// holds and `credentialsVersion`), so the app hashing the kit it showed and the agent hashing what it stores now
    /// agree without the agent reading a secret, and the digest can't carry one.
    @Test func theDigestIsTheShownPlansAndNeverASecretValue() {
        let kit = Self.s3Kit(checkIn: true)
        let document = RecoveryKitDocument.make(kit, createdAt: Self.created)
        #expect(document.digest == RecoveryKitDocument.digest(for: kit.plan))
        #expect(document.digest.count == 64)
        #expect(document.digest.allSatisfy { "0123456789abcdef".contains($0) })
        // The same plan with other secret values and another moment gives the same digest: values never go in.
        var other = kit
        other.secrets = other.secrets.map { SecretEntry(key: $0.key, value: $0.value + "-changed") }
        #expect(RecoveryKitDocument.make(other, createdAt: Self.created.addingTimeInterval(60)).digest == document.digest)
    }

    @Test func theDigestChangesWithWhatTheKitIsForButNotTheCheckInURLOrName() {
        let plan = Self.s3Kit(checkIn: false).plan
        let digest = RecoveryKitDocument.digest(for: plan)
        func changed(_ change: (inout Plan) -> Void) -> String {
            var copy = plan
            change(&copy)
            return RecoveryKitDocument.digest(for: copy)
        }
        #expect(changed { $0.hostLabel = "salt" } != digest)
        #expect(changed { $0.credentialsVersion += 1 } != digest)
        #expect(changed { $0.id = UUID() } != digest)
        #expect(changed {
            $0.repository = .s3(S3Location(
                provider: .b2, endpoint: URL(string: "https://s3.us-west-004.backblazeb2.com")!,
                bucket: "other-bucket", prefix: "macs/pepper"))
        } != digest)
        // Same address, other keys: a raw repository's environment names are the kit's key names.
        let raw = changed { $0.repository = .raw(repository: "rest:http://nas/repo", environmentNames: ["A"]) }
        #expect(changed { $0.repository = .raw(repository: "rest:http://nas/repo", environmentNames: ["B"]) } != raw)
        #expect(changed { $0.repository = .raw(repository: "rest:http://nas/repo", environmentNames: ["A", "B"]) } != raw)
        // Not needed to restore (product spec §7), and setup adds it after the kit step: no new kit for it.
        #expect(changed { $0.hasCheckInURL = true } == digest)
        #expect(changed { $0.name = "Work" } == digest)
        #expect(changed { $0.sources = ["/Users/me/Documents"] } == digest)
    }

    // MARK: A command that can't be pasted

    /// A plan with a fixed ID, whose host label holds a control character (stored before the form refused them).
    static func controlCharacterPlan() -> Plan {
        var plan = RestoreCommandsTests.s3Plan(hostLabel: "pep\u{15}per")
        plan.id = UUID(uuidString: "6F1D3C2A-0B4E-4C5D-9A8B-7E6F5D4C3B2A")!
        return plan
    }

    /// The kit still holds every command and every value: an affected command carries its sentence (which the screen
    /// and the printed kit show in place of a copy), and its value is the display form, with each character a terminal
    /// would read as a keystroke shown as U+FFFD, so copying it from the PDF can't paste one. The host label, address
    /// and keys are printed as stored, for typing by hand.
    @Test func anAffectedCommandCarriesItsNoteAndAShownValue() {
        let plan = Self.controlCharacterPlan()
        let secrets = RestoreCommandsTests.secrets(plan, password: "pw", keyID: "id", secretKey: "sk\u{15}x")
        let document = RecoveryKitDocument.make(RecoveryKitSecrets(plan: plan, secrets: secrets), createdAt: Self.created)
        let commands = RestoreCommands.make(plan: plan, secrets: secrets)
        let fields = document.sections.first { $0.title == "Restore without Restorey" }!.fields
        #expect(fields.map(\.label) == commands.map(\.title))
        #expect(fields.map(\.pasteProblem) == commands.map(\.pasteProblem))
        #expect(fields.allSatisfy { $0.pasteProblem != nil })
        #expect(fields[0].pasteProblem == RestoreCommandsTests.pasteProblem("the secret key"))
        #expect(fields[1].pasteProblem == RestoreCommandsTests.pasteProblem("the host label “pep\u{FFFD}per”"))
        #expect(fields.map(\.value) == commands.map(\.revealedDisplayText))
        #expect(fields.map(\.concealed) == commands.map(\.text))
        #expect(fields.map(\.isSecret) == [true, false, false])
        for field in fields {
            for line in field.value.split(separator: "\n") { #expect(PasteSafety.unsafeScalar(in: String(line)) == nil) }
        }
        #expect(Self.field(document, "This Mac", "Host label")?.value == "pep\u{15}per")
        #expect(Self.field(document, "Storage keys", "Secret key")?.value == "sk\u{15}x")
        // The fields holding those values can't be copied either (`aPlainFieldWithAControlCharacterIsNotCopied`); the
        // rest have nothing to say.
        let others = document.sections.filter { $0.title != "Restore without Restorey" }.flatMap(\.fields)
        #expect(others.filter { $0.pasteProblem != nil }.map(\.label) == ["Secret key", "Host label"])
        // A kit without such a character is as it was.
        let plain = RecoveryKitDocument.make(Self.s3Kit(checkIn: true), createdAt: Self.created)
        #expect(plain.sections.flatMap(\.fields).allSatisfy { $0.pasteProblem == nil })
    }

    static func copyProblem(_ what: String) -> String {
        "Restorey doesn’t offer \(what) for copying: it has a character that a terminal would read as a keystroke if "
            + "pasted. Type it by hand where it’s needed."
    }

    /// A plain field (address, password, key, environment value, host label, check-in URL) whose value holds a
    /// character a terminal would read as a keystroke has no copy either, with a sentence naming it (a secret by kind,
    /// never its value); the value itself is still shown and printed as stored.
    @Test func aPlainFieldWithAControlCharacterIsNotCopied() {
        var plan = Plan.newHotPlan(
            name: "NAS", repository: .raw(repository: "/Volumes/Back\u{15}up\n/restic", environmentNames: ["TOKEN"]),
            origin: .adopted, hostLabel: "pep\tper", sources: ["/Users/me"], exclusions: [], now: Date())
        plan.hasCheckInURL = true
        let secrets = [
            SecretEntry(key: .repositoryPassword(plan.id), value: "pass\u{1B}word"),
            SecretEntry(key: .environment(plan.id, name: "TOKEN"), value: "tok\u{7F}en"),
            SecretEntry(key: .checkInURL(plan.id), value: "https://hc-ping.com/a\u{85}b"),
        ]
        let document = RecoveryKitDocument.make(RecoveryKitSecrets(plan: plan, secrets: secrets), createdAt: Self.created)
        let expected = [
            ("Repository", "Address", Self.copyProblem("the repository address “/Volumes/Back\u{FFFD}up\u{FFFD}/restic”")),
            ("Repository", "Password", Self.copyProblem("the repository password")),
            ("Environment variables", "TOKEN", Self.copyProblem("the value of TOKEN")),
            ("This Mac", "Host label", Self.copyProblem("the host label “pep\u{FFFD}per”")),
            ("Check-in URL", "Check-in URL", Self.copyProblem("the check-in URL")),
        ]
        for (section, label, problem) in expected {
            #expect(Self.field(document, section, label)?.pasteProblem == problem, "\(label)")
        }
        #expect(Self.field(document, "Repository", "Address")?.value == "/Volumes/Back\u{15}up\n/restic")
        #expect(Self.field(document, "Repository", "Password")?.value == "pass\u{1B}word")
        for secret in secrets {
            let all = document.sections.flatMap(\.fields).compactMap(\.pasteProblem).joined(separator: "\n")
            #expect(!all.contains(secret.value))
        }
        // No sentence sends a person to copy a field: the commands' sentence says to type by hand.
        let commands = document.sections.first { $0.title == "Restore without Restorey" }!.fields
        #expect(commands.allSatisfy { $0.pasteProblem?.hasSuffix("Type it into Terminal by hand, without pasting any of it.") == true })
        #expect(document.digest == RecoveryKitDocument.digest(for: plan))
    }

    /// The kit's digest is the plan's alone, so the paste problems added to the kit leave it as it was: pinned to the
    /// value computed before they existed, so no kit already confirmed asks to be saved again.
    @Test func theDigestIsUnchangedByPasteProblems() {
        let plan = Self.controlCharacterPlan()
        let document = RecoveryKitDocument.make(
            RecoveryKitSecrets(plan: plan, secrets: RestoreCommandsTests.secrets(plan)), createdAt: Self.created)
        #expect(document.digest == RecoveryKitDocument.digest(for: plan))
        #expect(document.digest == "be0749fca41c6cc7fe91ba0766ee15284518d9239a652cf4f440815c0f625ff4")
    }

    // MARK: Where the PDF goes

    @Test func onlyAnInternalFixedDiskIsTheMacsOwn() {
        #expect(RecoveryKitLocation.isOnInternalDisk(isInternal: true, isRemovable: false))
        #expect(!RecoveryKitLocation.isOnInternalDisk(isInternal: false, isRemovable: false))
        #expect(!RecoveryKitLocation.isOnInternalDisk(isInternal: true, isRemovable: true))
        #expect(!RecoveryKitLocation.isOnInternalDisk(isInternal: false, isRemovable: true))
        // Unknown says so rather than staying quiet: the warning is the safe mistake.
        #expect(RecoveryKitLocation.isOnInternalDisk(isInternal: nil, isRemovable: nil))
        #expect(RecoveryKitLocation.isOnInternalDisk(isInternal: nil, isRemovable: false))
        #expect(!RecoveryKitLocation.isOnInternalDisk(isInternal: false, isRemovable: nil))
    }
}
