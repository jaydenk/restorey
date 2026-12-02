import Foundation

/// "Copy as restic Command" (release design, "Copy as restic command"): a plan's backup as shell text a person pastes
/// into Terminal. The agent renders it from the invocation a backup would get now (`makeInvocation(.backup, …)`), so it
/// can't drift from what runs, changed only so that no secret appears and it runs outside the agent:
/// - the command is Restorey's own restic by its full path: a stock restic would ignore the attribute exclusion while
///   writing snapshots under the plan's host and tag;
/// - `--json` (for the agent's parser) and `--cache-dir` are dropped, so restic uses its own default cache and can never
///   be reading Restorey's while Clear empties it;
/// - `RESTIC_PASSWORD_COMMAND` (the agent's helper, which answers only the agent's own restic) becomes a
///   `RESTIC_PASSWORD` placeholder; an S3 plan's credentials file (and the profile in it) becomes key placeholders; a
///   raw plan's Keychain-held variables, and any variable this renderer doesn't know, become `'<value of NAME>'`;
/// - user-info in the repository address becomes `<user>:<password>@` (`AddressUserInfo`, shared with the diagnostic
///   report);
/// - a note says Terminal needs Full Disk Access, without which the snapshot is incomplete;
/// - the marked-items keep and report files are per-run temporary files: left out, and with them the skip, which needs
///   both; a note says so.
///
/// Every explanatory line (the first, naming the plan, and the notes) is a no-op command, `: '<text>'`, never a `#`
/// comment: Terminal's default zsh leaves `interactivecomments` off, so a pasted `#` line is parsed as a command (an
/// `&` in it is a parse error that stops the whole paste, and a plan's name in it would run). Single-quoted by
/// `shellQuoted` (which also takes backslashes outside the quotes, for fish), the text is data: `;`, `&`, parentheses,
/// backticks, `$(…)`, apostrophes, backslashes and `!` (history expansion doesn't reach inside single quotes) stay
/// inert. `ResticCommandTextTests` pastes the text into interactive zsh, bash and sh, and into fish when it is
/// installed.
///
/// No quoting makes a control character inert in a pasted line: a terminal's line editor reads it as a keystroke
/// (`PasteSafety`). So the text is refused (`ResticCommandRefusal`, naming the item at fault) when a rendered argument
/// or exported value holds one: a folder or an exclusion (on APFS a name may hold any character but `/` and NUL), the
/// repository address, the host label, another file system's mount point or the repository's link target (found from
/// the disk), or anything else. The plan's name is flattened instead (`oneLine`). Backups from Restorey are unaffected.
///
/// `displayCommand` renders the same invocation for run logs, with other rules; this is a separate renderer.
public enum ResticCommandText {
    /// `invocation` is `makeInvocation(.backup, …)`'s. `resticPath` is the bundled binary's full path.
    /// `otherFileSystemMountPoints` and `repositoryLinkTarget` are the context's look-ups the invocation was built
    /// with, so a refusal can say which of them is at fault; without them it still refuses, naming "an option".
    public static func backup(
        plan: Plan, invocation: ResticInvocation, resticPath: String, appVersion: String, resticVersion: String,
        otherFileSystemMountPoints: [String] = [], repositoryLinkTarget: String? = nil
    ) throws(ResticCommandRefusal) -> String {
        var lines = [note("Restorey \(appVersion) (restic \(resticVersion)): the backup of “\(oneLine(plan.name))”")]
        var environment = invocation.environment
        let kept = arguments(invocation.arguments)
        let address = environment.removeValue(forKey: "RESTIC_REPOSITORY").map { AddressUserInfo.hiding(in: $0, as: .masked) }
        try refuseUnsafe(
            plan: plan, arguments: kept, address: address, environment: environment,
            mountPoints: otherFileSystemMountPoints, linkTarget: repositoryLinkTarget)

        // Only the environment carries the repository address (`makeInvocation`; pinned by
        // `userInfoInTheRepositoryAddressIsMasked`), so the arguments aren't masked.
        if let address {
            lines.append("export RESTIC_REPOSITORY=\(displayQuoted(address))")
        }
        // The secrets restic reads, in the recovery kit's order, each a placeholder whether or not the invocation has it.
        for (name, key) in RestoreCommands.variables(plan) {
            environment[name] = nil
            lines.append("export \(name)=\(shellQuoted(placeholder(for: key, name: name)))")
        }
        for name in replacedVariables { environment[name] = nil }
        for name in environment.keys.sorted() {
            let value = shownVariables.contains(name) ? displayQuoted(environment[name] ?? "") : shellQuoted("<value of \(name)>")
            lines.append("export \(name)=\(value)")
        }
        if plan.skipsItemsMarkedNotForBackup {
            lines.append(note("Restorey’s own backups also skip items apps mark as not for backup. This command doesn’t."))
        }
        // The snapshot goes into the plan's own history, so an incomplete one isn't harmless.
        lines.append(note(
            "Terminal needs Full Disk Access (System Settings ▸ Privacy & Security), or restic can’t read some folders "
                + "and the snapshot is incomplete."))
        lines.append(([shellQuoted(resticPath)] + kept.map(displayQuoted)).joined(separator: " "))
        // The items above were checked by what they are; this catches whatever the renderer doesn't know of.
        for line in lines {
            if PasteSafety.unsafeScalar(in: line) != nil { throw ResticCommandRefusal(item: .option, value: line) }
        }
        return lines.joined(separator: "\n")
    }

    /// Throws for the first item the command holds with a scalar `PasteSafety` refuses, named from the plan and the
    /// look-ups where it comes from one of them (each checked only where the command holds it), else as an option.
    private static func refuseUnsafe(
        plan: Plan, arguments: [String], address: String?, environment: [String: String], mountPoints: [String],
        linkTarget: String?
    ) throws(ResticCommandRefusal) {
        let folders = arguments.firstIndex(of: "--").map { Array(arguments[($0 + 1)...]) } ?? []
        let options = Set(arguments)
        let excluded = { (pattern: String) in options.contains("--exclude=\(pattern)") }
        var items: [(ResticCommandRefusal.Item, String)] = plan.sources.filter(folders.contains).map { (.folder, $0) }
        items += plan.exclusions.filter(excluded).map { (.exclusion, $0) }
        if let address { items.append((.repositoryAddress, address)) }
        if options.contains("--host=\(plan.hostLabel)") { items.append((.hostLabel, plan.hostLabel)) }
        items += mountPoints.filter { excluded(DefaultExclusions.pattern(forFolder: $0)) }.map { (.mountPoint, $0) }
        if let linkTarget, excluded(DefaultExclusions.pattern(forFolder: linkTarget)) {
            items.append((.repositoryLinkTarget, linkTarget))
        }
        items += arguments.map { (.option, $0) }
        // Every variable's name is rendered; only the shown ones' values are (the rest become placeholders).
        for name in environment.keys.sorted() {
            items.append((.option, name))
            if shownVariables.contains(name), let value = environment[name] { items.append((.option, value)) }
        }
        for (item, value) in items where PasteSafety.unsafeScalar(in: value) != nil {
            throw ResticCommandRefusal(item: item, value: value)
        }
    }

    /// Shown as they are: neither is a secret, and both change what the backup does.
    private static let shownVariables: Set<String> = ["RESTIC_PROGRESS_FPS", excludedAttributesVariable]

    /// Left out: replaced by the secrets' placeholders, or meaningful only to the agent's own run.
    private static let replacedVariables: Set<String> = [
        "RESTIC_PASSWORD_COMMAND", "AWS_SHARED_CREDENTIALS_FILE", "AWS_CONFIG_FILE", "AWS_PROFILE",
        skipMarkedVariable, markedKeepFileVariable, markedReportFileVariable,
    ]

    private static func placeholder(for key: SecretKey, name: String) -> String {
        switch key {
        case .repositoryPassword: "<repository password>"
        case .s3AccessKeyID: "<access key ID>"
        case .s3SecretAccessKey: "<secret access key>"
        default: "<value of \(name)>"
        }
    }

    /// The arguments without `--json` and `--cache-dir` (with its value, separate or joined by `=`). Only before `--`:
    /// what follows is the plan's folders, kept whatever they are called.
    private static func arguments(_ arguments: [String]) -> [String] {
        var kept: [String] = []
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            if argument == "--" {
                kept += arguments[index...]
                break
            }
            if argument == "--cache-dir" {
                index += 2
                continue
            }
            if argument != "--json", !argument.hasPrefix("--cache-dir=") { kept.append(argument) }
            index += 1
        }
        return kept
    }

    /// An explanatory line every shell parses the same way and runs as nothing: `:` with the text single-quoted.
    static func note(_ text: String) -> String { ": " + shellQuoted(text) }

    /// The plan's name on one line, so the first line stays one line (inside the quotes a line break would be data, but
    /// a one-line note is the design). By scalar: `"\r\n"` is one `Character`, and so is a break with a mark after it.
    private static func oneLine(_ name: String) -> String {
        String(name.unicodeScalars.map { scalar -> Character in
            CharacterSet.newlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar)
                ? " " : Character(scalar)
        })
    }
}

/// Why Copy as restic Command gave no text: an item in the command holds a character a terminal would read as a
/// keystroke (`PasteSafety`). The agent sends `message` to the app, which shows it under the button.
public struct ResticCommandRefusal: Error, Sendable, Equatable, CustomStringConvertible {
    public enum Item: String, Sendable, Equatable {
        /// A folder the plan backs up.
        case folder
        case exclusion
        case repositoryAddress
        case hostLabel
        /// Another file system mounted inside the plan's folders, left out with one file system on.
        case mountPoint
        /// Where the plan's local repository folder leads once links are followed.
        case repositoryLinkTarget
        /// Anything else in the command.
        case option
    }

    public var item: Item
    /// The value at fault with each unsafe scalar as U+FFFD (`PasteSafety.shown`): safe to show and to log.
    public var shownValue: String

    public init(item: Item, value: String) {
        self.item = item
        shownValue = PasteSafety.shown(value)
    }

    /// Two sentences, with their closing stops, shown as they are.
    public var message: String {
        let start = "Restorey can’t copy this plan’s command: "
        let keystroke = "a terminal would read as a keystroke"
        let value = "“\(shownValue)”"
        return switch item {
        case .folder:
            start + "the folder \(value) has a character in its name that \(keystroke). "
                + "Rename the folder, or run the backup from Restorey."
        case .exclusion:
            start + "the exclusion \(value) has a character that \(keystroke). "
                + "Change the exclusion, or run the backup from Restorey."
        case .repositoryAddress:
            start + "the repository address \(value) has a character that \(keystroke). Run the backup from Restorey."
        case .hostLabel:
            start + "the host label \(value) has a character that \(keystroke). Run the backup from Restorey."
        case .mountPoint:
            start + "the folder \(value), where another disk is mounted, has a character in its name that \(keystroke). "
                + "Rename the disk, or run the backup from Restorey."
        case .repositoryLinkTarget:
            start + "the folder the repository’s link leads to, \(value), has a character in its name that \(keystroke). "
                + "Rename that folder, or run the backup from Restorey."
        case .option:
            start + "one of its options, \(value), has a character that \(keystroke). Run the backup from Restorey."
        }
    }

    public var description: String { message }
}
