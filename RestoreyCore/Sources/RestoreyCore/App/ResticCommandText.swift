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
/// - user-info in the repository address becomes `<user>:<password>@`;
/// - the marked-items keep and report files are per-run temporary files: left out, and with them the skip, which needs
///   both; a comment says so.
///
/// `displayCommand` renders the same invocation for run logs, with other rules; this is a separate renderer.
public enum ResticCommandText {
    /// `invocation` is `makeInvocation(.backup, …)`'s. `resticPath` is the bundled binary's full path.
    public static func backup(
        plan: Plan, invocation: ResticInvocation, resticPath: String, appVersion: String, resticVersion: String
    ) -> String {
        var lines = ["# Restorey \(appVersion) (restic \(resticVersion)): the backup of “\(oneLine(plan.name))”"]
        var environment = invocation.environment

        // Only the environment carries the repository address (`makeInvocation`; pinned by
        // `userInfoInTheRepositoryAddressIsMasked`), so the arguments aren't masked.
        if let address = environment.removeValue(forKey: "RESTIC_REPOSITORY") {
            lines.append("export RESTIC_REPOSITORY=\(displayQuoted(maskingUserInfo(address)))")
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
            lines.append("# Restorey’s own backups also skip items apps mark as not for backup. This command doesn’t.")
        }
        lines.append(([shellQuoted(resticPath)] + arguments(invocation.arguments).map(displayQuoted)).joined(separator: " "))
        return lines.joined(separator: "\n")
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

    /// `scheme://user:password@host/…` → `scheme://<user>:<password>@host/…`, and a user alone (a token, say) →
    /// `<user>@`. Fails closed: a password may hold an unencoded `/`, `?` or `#`, so everything after `://` up to the
    /// last `@` is masked, wherever it is. An `@` in a path or query with no user-info is masked too: the copied address
    /// is then wrong, never a secret shown. `<user>@` only when the masked part has no `:`, `/`, `?` or `#` and so can
    /// only be a user. An address without `://` has none.
    static func maskingUserInfo(_ address: String) -> String {
        guard let scheme = address.range(of: "://") else { return address }
        let rest = address[scheme.upperBound...]
        guard let at = rest.lastIndex(of: "@") else { return address }
        let userOnly = !rest[..<at].contains { ":/?#".contains($0) }
        return String(address[..<scheme.upperBound]) + (userOnly ? "<user>" : "<user>:<password>") + String(rest[at...])
    }

    /// The plan's name on one line: a line break would end the comment and make the rest of the name a command.
    private static func oneLine(_ name: String) -> String {
        String(name.unicodeScalars.map { scalar -> Character in
            CharacterSet.newlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar)
                ? " " : Character(scalar)
        })
    }
}
