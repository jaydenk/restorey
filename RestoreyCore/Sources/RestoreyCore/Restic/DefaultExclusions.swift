import Foundation

/// The exclusions a new plan starts with (spec §5.7, Ruling R64), and what was added to them since (`revision`).
///
/// There is no Time Machine list to read: on macOS 27 `StdExclusions.plist` no longer exists (the list is
/// compiled into `/System/Library/CoreServices/TimeMachine/backupd`), so the folders below were found by
/// probing with `tmutil isexcluded` and by an EPERM survey of a whole home folder (Task 18). An earlier
/// reader for that plist silently applied nothing and was removed.
///
/// Patterns follow restic 0.20.0's rules (`internal/filter/filter.go`): matched against whole path
/// components, `*` doesn't cross `/`, `**` is a whole component, a leading `/` anchors at the root and a
/// relative pattern matches at any depth. `--exclude` expands neither `~` nor `$HOME`, so home paths are
/// written out in full, with any glob metacharacter in the home path escaped.
public enum DefaultExclusions {
    /// The folder list for `home`, without Restorey's own folders. Internal on purpose: production callers
    /// must use `paths(home:identity:)` so Restorey's own folders can't be forgotten.
    static func paths(home: URL) -> [String] {
        let h = escapedGlob(home.path)
        return [
            // Kept from v0.1's first list.
            "\(h)/Library/Caches",
            "\(h)/.Trash",
            "**/node_modules",
            // Docker Desktop and OrbStack keep multi-gigabyte VM disk images that change constantly.
            "\(h)/Library/Containers/com.docker.docker/Data/vms",
            "\(h)/Library/Group Containers/HUAQ24HBR6.dev.orbstack/data",
            // Time Machine's standard list (excluded with no per-item attribute set).
            "\(h)/Library/Logs",
            "\(h)/Library/Metadata/CoreSpotlight",
            "\(h)/Library/Mobile Documents/.Trash",
            // Time Machine's per-item exclusion attribute (com_apple_backup_excludeItem), set by macOS or
            // the owning app on these: rebuilt or re-downloaded state.
            "\(h)/Library/Saved Application State",
            "\(h)/Library/Developer/Xcode/DerivedData",
            "\(h)/Library/Developer/CoreSimulator",
            "\(h)/Library/Suggestions",
            "\(h)/Library/Biome",
            "\(h)/Library/Trial",
            "\(h)/Library/Application Support/CloudDocs/session/db",
            // Mail's index; the V<n> folder changes between macOS releases, and the file has -shm/-wal siblings.
            "**/Mail/V*/MailData/Envelope Index*",
            "\(h)/.cache",
            "\(h)/.npm",
            // Caches inside app containers (Time Machine excludes at least Mail's).
            "\(h)/Library/Containers/*/Data/Library/Caches",
            "\(h)/Library/Group Containers/*/Library/Caches",
            // The survey: these error on every run even with Full Disk Access.
            "\(h)/Library/Application Support/FileProvider/*/wharf",
            "\(h)/Library/Group Containers/group.com.apple.secure-control-center-preferences",
            // Not under a `Library/` level, so the Group Containers pattern above misses it; EPERM on every run.
            "\(h)/Library/Group Containers/group.com.apple.CoreSpeech/Caches",
        ] + beeperLogs(h)
    }

    /// Beeper's logs (owner, 26 Nov 2026): its worker log, 1.7 GB on the Mac this was measured on, grows all day, so
    /// every backup read it whole (the run log's "Files read whole" line). The rest of Beeper's folder (its accounts,
    /// messages and settings) is the person's, and is kept. Not logs in general: the owner keeps those.
    private static func beeperLogs(_ h: String) -> [String] {
        let beeper = "\(h)/Library/Application Support/BeeperTexts"
        return ["\(beeper)/worker-log.log*", "\(beeper)/logs", "\(beeper)/logs-*"]
    }

    /// The folder list's revision. Moves on by one with each folder added to `paths(home:)`, whose patterns go in
    /// `additions(after:home:)` under the new number; an old revision's entry is never edited. A plan records the
    /// revision its list was made from (`Plan.exclusionDefaultsRevision`), so the agent can add a later default to it
    /// once (owner, 20 Nov 2026). Defaults are never removed or changed in an existing plan.
    public static let revision = 3

    /// The patterns `paths(home:)` gained after `revision`, oldest first: what a plan made at that revision is given.
    /// Revision 1 is the list every plan saved before schema 4 started with.
    public static func additions(after revision: Int, home: URL) -> [String] {
        let h = escapedGlob(home.path)
        let added: [(revision: Int, patterns: [String])] = [
            // 17 Nov 2026 (final review m1).
            (2, ["\(h)/Library/Group Containers/group.com.apple.CoreSpeech/Caches"]),
            // 26 Nov 2026 (backup robustness, C).
            (3, beeperLogs(h)),
        ]
        return added.filter { $0.revision > revision }.flatMap(\.patterns)
    }

    /// `paths(home:)` plus Restorey's own logs and Application Support folders for `identity`.
    ///
    /// Restorey writes to these on every run. Left in a home-folder source they would change each
    /// hour and defeat `--skip-if-unchanged`, giving a new snapshot every run. The logs folder is listed
    /// even though `~/Library/Logs` covers it, so this rule never depends on the rest of the list. The
    /// caches folder is covered by `~/Library/Caches`.
    public static func paths(home: URL, identity: Identity) -> [String] {
        var result = paths(home: home)
        for own in ownFolders(home: home, identity: identity) where !result.contains(own) { result.append(own) }
        return result
    }

    /// Restorey's own logs and Application Support folders for `identity`, as exclusion patterns. The
    /// exclusions editor keeps these: removing one would defeat `--skip-if-unchanged` (above).
    public static func ownFolders(home: URL, identity: Identity) -> [String] {
        let h = escapedGlob(home.path)
        return [
            "\(h)/Library/Logs/\(escapedGlob(identity.logsDirectoryName))",
            "\(h)/Library/Application Support/\(escapedGlob(identity.rootID))",
        ]
    }

    /// The exclusion pattern for a folder the user picks: its path with glob characters escaped, so it
    /// matches only itself. Standardised without reading the disk (`SourcePaths.standardised`): the plan runner builds
    /// the repository's exclusion with it, and one actor serves every plan (final review round 2).
    public static func pattern(forFolder path: String) -> String {
        escapedGlob(SourcePaths.standardised(path))
    }

    /// An exclusion pattern as the editor lists it: `~` for the home folder, otherwise as restic gets it (an
    /// escape stays visible, so a literal `*` can be told from a wildcard).
    public static func displayPattern(_ pattern: String, home: URL) -> String {
        let h = escapedGlob(home.path)
        if pattern == h { return "~" }
        if pattern.hasPrefix(h + "/") { return "~" + pattern.dropFirst(h.count) }
        return pattern
    }

    /// File-type exclusions a new plan starts with (Ruling R64b), Backblaze-style: extensions without the
    /// dot, in lower case, matched case-insensitively at any depth (`--iexclude=*.<ext>`), so a VM bundle
    /// directory such as `Windows.pvm` is excluded whole. The person can add and remove entries per plan.
    /// Logs, Windows binaries, `.o` and sparse bundles are deliberately not on it.
    public static let fileTypes: [String] = [
        // Disk images.
        "dmg", "iso", "sparseimage",
        // Virtual machine disks, bundles and their state.
        "vmdk", "vhd", "vhdx", "vdi", "qcow2", "hdd", "hds", "pvm", "pvs", "pvi", "pva", "fdd", "vmc",
        "vmx", "vmxf", "vmsn", "vmsd", "vmem", "nvram", "mem", "vsv",
    ]

    /// Extended attributes a backup never stores, by exact name, passed to Restorey's build of restic as
    /// `RESTIC_BACKUP_EXCLUDE_XATTR` (`patches/restic-0.20.0-restorey.1.patch`; upstream restic can only leave
    /// attributes out when restoring; asked for in its issue #21775, closed in favour of #3643, a change to the repository
    /// format that would store such attributes once. When a restic release has that, the patch and this list go).
    ///
    /// `com.apple.data-container-personality` is on the folders of apps in `~/Library/Containers`: a binary property list
    /// macOS keeps there with the app's icon and its name in every language, from hundreds of kilobytes to several
    /// megabytes each (866 MB over 630 folders on the Mac this was measured on, 23 Nov 2026). restic stores a
    /// file's attributes inside the listing of the folder that holds it, so the one listing of `~/Library/Containers`
    /// was about 1 GB, and it changed, and was uploaded and kept again, whenever any app's container did: about 1 GB
    /// more upload, repository and local cache for every backup. It describes the app, not the person's data in the
    /// container. macOS doesn't write it again when the app is next opened, and the app doesn't need it: tested on
    /// macOS 27.2.1 on 24 Nov 2026 by removing it from TextEdit's container, which then opened, edited and quit as
    /// usual, the attribute still absent. About half the container folders on that Mac (extensions and helpers) have
    /// never had it. So a restore leaves the folders without it, and nothing else differs.
    public static let extendedAttributes: [String] = ["com.apple.data-container-personality"]

    /// `path` with the characters restic's matcher (Go's `filepath.Match`) treats specially escaped with a
    /// backslash, so a literal path matches only itself. Done per Unicode scalar, as Go reads runes: a `[` followed by
    /// a combining mark is one Swift `Character` but still a `[` to restic (review I1, Task 15c).
    static func escapedGlob(_ path: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in path.unicodeScalars {
            if "\\*?[]".unicodeScalars.contains(scalar) { result.append("\\") }
            result.append(scalar)
        }
        return String(result)
    }
}
