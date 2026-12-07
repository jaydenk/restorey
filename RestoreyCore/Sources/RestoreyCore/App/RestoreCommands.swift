import Foundation

/// The restic commands that restore a plan's backups without Restorey (UI design §5 "Restore Files…", §7 the
/// recovery kit's "restore without Restorey"; the README's section of that name gives the same three). Pasted
/// into Terminal in order, with restic installed, they open the plan's repository and restore this Mac's latest
/// snapshot into `~/Restored`.
///
/// Each command has a masked `text`, where every secret is `mask`, and a `revealedText` with the real values,
/// each single-quoted so `sh` reads it byte for byte (spaces, quote marks, non-ASCII letters, newlines). Only
/// the first command carries secrets; the other two are the same either way.
///
/// A value holding a character a terminal would read as a keystroke (`PasteSafety`: a control character, U+2028 or
/// U+2029) makes its command unsafe to paste, and no quoting fixes that in every shell. The commands are still made
/// (the recovery kit must always be producible, and restoring is the point), but such a command has a `pasteProblem`,
/// the sentence the Restore Files window and the kit show in place of offering it to copy, naming the value at fault:
/// the repository address, a kind of secret (never its value) or the host label. The texts shown (`text`,
/// `revealedDisplayText`) have each such character as U+FFFD; `revealedText` is still what would be pasted.
public enum RestoreCommands {
    public struct Command: Sendable, Equatable, Identifiable, CustomStringConvertible, CustomDebugStringConvertible,
        CustomReflectable
    {
        public var title: String
        /// Secrets shown as `mask`: safe to show on screen.
        public var text: String
        /// The command with every secret in it. Held only while the window or kit showing it is open.
        public var revealedText: String
        /// The plan's secrets go into this command, whether or not they have been fetched yet: copying or showing
        /// it needs them (and the owner's confirmation first). Decided from the plan, never by comparing the
        /// texts, which are the same dots before a fetch.
        public var needsSecrets: Bool
        /// Why the command isn't offered for pasting, or nil when it is: a value in it holds a character a terminal
        /// would read as a keystroke. For a secret, known only once the secrets are here.
        public var pasteProblem: String?
        /// `revealedText` as it is shown: the same, except each character `PasteSafety` refuses is U+FFFD. Holds
        /// secrets, like `revealedText`.
        public var revealedDisplayText: String

        public init(
            title: String, text: String, revealedText: String, needsSecrets: Bool, pasteProblem: String? = nil,
            revealedDisplayText: String? = nil
        ) {
            self.title = title
            self.text = text
            self.revealedText = revealedText
            self.needsSecrets = needsSecrets
            self.pasteProblem = pasteProblem
            self.revealedDisplayText = revealedDisplayText ?? revealedText
        }

        public var id: String { title }

        // Never the revealed text, so a command can be logged or dumped safely.
        public var description: String { "Command(\(title): \(text))" }
        public var debugDescription: String { description }
        public var customMirror: Mirror {
            Mirror(self, children: ["title": title, "text": text], displayStyle: .struct)
        }
    }

    /// What a secret looks like until it is revealed.
    public static let mask = "••••••••"

    /// The folder in the home folder the restore goes to. Left unquoted in the command so the shell expands `~`.
    public static let target = "~/Restored"

    /// The backup picked in the Restore Files window's list.
    public struct ChosenSnapshot: Sendable, Equatable {
        /// restic's full ID (`SnapshotEntry.isValidID`); any other text is not used.
        public var id: String
        /// When it was made, as the list shows it: "7 Dec 2026 at 09:51". Words for a title, never part of a command.
        public var when: String

        public init(id: String, when: String) {
            self.id = id
            self.when = when
        }
    }

    /// What stands for the folder in the one-folder command until the person puts their own path there.
    public static let folderPlaceholder = "/full/path/of/the/folder"

    /// The commands for `plan`. `secrets` are the plan's (the recovery kit's reply). A secret the plan needs that
    /// isn't among them stays `mask` in `revealedText` too: it can't be revealed, and an empty value would be a
    /// command that looks right and fails.
    ///
    /// Without `snapshot` (the recovery kit, and the window until its list arrives): three commands, the last
    /// restoring the host label's latest snapshot. With one: the last restores that snapshot by its ID, and a fourth
    /// restores one folder from it. A snapshot whose ID isn't restic's own form is as none: only that form goes into
    /// a command.
    public static func make(plan: Plan, secrets: [SecretEntry], snapshot: ChosenSnapshot? = nil) -> [Command] {
        let values = Dictionary(secrets.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
        let address = plan.repository.resticRepository
        var masked = ["export RESTIC_REPOSITORY=\(displayQuoted(PasteSafety.shown(address)))"]
        var revealed = ["export RESTIC_REPOSITORY=\(displayQuoted(address))"]
        var shown = masked
        // As pasted, but every secret as `mask`: what the last check reads, and safe to name in a sentence.
        var plain = revealed
        var setupProblem = pasteProblem("the repository address “\(PasteSafety.shown(address))”", in: address)
        let secretVariables = variables(plan)
        for (name, key) in secretVariables {
            // A raw plan's names are checked only by the form, so a hand-edited one may hold anything.
            let shownName = PasteSafety.shown(name)
            setupProblem = setupProblem ?? pasteProblem("the variable name “\(shownName)”", in: name)
            masked.append("export \(shownName)=\(mask)")
            plain.append("export \(name)=\(mask)")
            guard let value = values[key] else {
                revealed.append("export \(name)=\(mask)")
                shown.append("export \(shownName)=\(mask)")
                continue
            }
            let restic = key == .repositoryPassword(plan.id) ? resticPassword(value) : value
            revealed.append("export \(name)=\(shellQuoted(restic))")
            shown.append("export \(shownName)=\(shellQuoted(PasteSafety.shown(restic)))")
            setupProblem = setupProblem ?? pasteProblem(secretName(key, name: name), in: restic)
        }
        let label = plan.hostLabel
        let hostProblem = pasteProblem("the host label “\(PasteSafety.shown(label))”", in: label)
        func snapshots(_ host: String) -> String { "restic snapshots --host \(displayQuoted(host))" }
        func restore(_ host: String) -> String { "restic restore latest --host \(displayQuoted(host)) --target \(target)" }
        let shownLabel = PasteSafety.shown(label)
        // The items above were checked by what they are; this catches whatever isn't named there, line by line as
        // pasted with every secret masked (the secrets themselves were checked above, by kind).
        func caughtLine(_ lines: [String]) -> String? {
            lines.lazy.compactMap { pasteProblem("the line “\(PasteSafety.shown($0))”", in: $0) }.first
        }
        setupProblem = setupProblem ?? caughtLine(plain)
        let listingProblem = hostProblem ?? caughtLine([snapshots(label)])
        let restoreProblem = hostProblem ?? caughtLine([restore(label)])
        var commands = [
            Command(
                title: "Tell restic where the repository is", text: masked.joined(separator: "\n"),
                revealedText: revealed.joined(separator: "\n"), needsSecrets: !secretVariables.isEmpty,
                pasteProblem: setupProblem, revealedDisplayText: shown.joined(separator: "\n")),
            Command(
                title: "List this Mac’s snapshots", text: snapshots(shownLabel), revealedText: snapshots(label),
                needsSecrets: false, pasteProblem: listingProblem, revealedDisplayText: snapshots(shownLabel)),
            Command(
                title: "Restore the latest snapshot to Restored in your home folder", text: restore(shownLabel),
                revealedText: restore(label), needsSecrets: false, pasteProblem: restoreProblem,
                revealedDisplayText: restore(shownLabel)),
        ]
        guard let snapshot, SnapshotEntry.isValidID(snapshot.id) else { return commands }
        // The ID is hexadecimal digits and names one snapshot, so no host label and nothing to quote.
        let whole = "restic restore \(snapshot.id) --target \(target)"
        let folder = "\(whole) --include \(shellQuoted(folderPlaceholder))"
        commands[2] = Command(
            title: "Restore the backup from \(PasteSafety.shown(snapshot.when)) to Restored in your home folder",
            text: whole, revealedText: whole, needsSecrets: false, pasteProblem: caughtLine([whole]))
        commands.append(Command(
            title: "Or restore one folder from it", text: folder, revealedText: folder, needsSecrets: false,
            pasteProblem: caughtLine([folder])))
        return commands
    }

    /// The sentence for a command that `value` makes unsafe to paste, or nil. `what` names the value, shown safely.
    private static func pasteProblem(_ what: String, in value: String) -> String? {
        guard PasteSafety.unsafeScalar(in: value) != nil else { return nil }
        return "Restorey doesn’t offer this command for pasting: \(what) has a character that a terminal would read "
            + "as a keystroke. Type it into Terminal by hand, without pasting any of it."
    }

    /// A secret by its kind, never its value.
    private static func secretName(_ key: SecretKey, name: String) -> String {
        switch key {
        case .repositoryPassword: "the repository password"
        case .s3AccessKeyID: "the key ID"
        case .s3SecretAccessKey: "the secret key"
        default: "the value of \(PasteSafety.shown(name))"
        }
    }

    /// The environment variables restic reads the plan's secrets from, in the recovery kit's order: the
    /// password, then an S3 plan's two keys (B2 through its S3 endpoint too) or a raw plan's own variables.
    static func variables(_ plan: Plan) -> [(name: String, key: SecretKey)] {
        var variables: [(name: String, key: SecretKey)] = [("RESTIC_PASSWORD", .repositoryPassword(plan.id))]
        switch plan.repository {
        case .s3:
            variables.append(("AWS_ACCESS_KEY_ID", .s3AccessKeyID(plan.id)))
            variables.append(("AWS_SECRET_ACCESS_KEY", .s3SecretAccessKey(plan.id)))
        case .raw(_, let names):
            variables += names.map { ($0, .environment(plan.id, name: $0)) }
        }
        return variables
    }

    /// The repository's password as restic knows it. The agent gives restic the stored password through
    /// `RESTIC_PASSWORD_COMMAND`, and restic trims what that command prints (Go's `strings.TrimSpace`), so a
    /// password stored with surrounding white space made, and opens, a repository whose password is without it.
    /// `RESTIC_PASSWORD` is read as it is, so the kit and the commands give this form. Checked against restic
    /// 0.19.1: a repository made with a command printing " pw \n" opens with `RESTIC_PASSWORD=pw` and refuses
    /// " pw \n" (exit 12); `RestoreCommandsTests` repeats it end to end. Trimmed by Unicode scalar, as Go trims
    /// by rune, by the Unicode White_Space property, which is what Go's `unicode.IsSpace` tests.
    public static func resticPassword(_ stored: String) -> String {
        let scalars = stored.unicodeScalars
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }) else { return "" }
        let last = scalars.lastIndex(where: { !$0.properties.isWhitespace })!
        return String(String.UnicodeScalarView(scalars[first...last]))
    }
}
