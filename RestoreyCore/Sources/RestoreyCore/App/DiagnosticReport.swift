import Foundation

/// Create Diagnostic Report (release design, "Diagnostic report"): a zip of the logs, the crash files and the plans'
/// settings, saved where the person chooses, for them to attach to a GitHub issue themselves. Nothing is sent anywhere.
///
/// Every decision is here, where it is tested: which files go in, the plans' extract, the redaction and the words. The
/// app's `DiagnosticReportFlow` asks, gathers, writes `entries` to a folder and zips it.
///
/// Secrets are absent by construction: the agent writes its logs through a `Redactor` holding the plan's password, S3
/// keys, environment values and check-in URL, and the plans hold none. On top of that every file is passed through
/// `redact` as it is added, which removes user-info from URLs and puts `~` for the home folder.
public enum DiagnosticReport {
    /// How far back the run logs and the run history go.
    public static let days = 14
    public static let issuesURL = URL(string: "https://github.com/jaydenk/restorey/issues/new")!

    /// The Help menu's item and the button beside Logs in Settings ▸ General: "Create", not "Send", since nothing is
    /// sent.
    public static let menuItemTitle = "Create Diagnostic Report…"
    public static let alertTitle = "Create a diagnostic report?"
    public static let alertBody = """
        The report is a zip file saved where you choose. Nothing is sent anywhere.

        It holds Restorey’s logs from the last \(days) days, crash reports and your plans’ settings. Those include the \
        names and paths of files and folders the logs mention, your repository addresses and bucket names, the Wi-Fi \
        names in your network settings and this Mac’s name.

        It never holds passwords, access keys or check-in URLs. Read the file before you post it anywhere public.
        """
    public static let createButtonTitle = "Create Report…"
    public static let savedTitle = "The report is saved."
    public static let openIssuesButtonTitle = "Open GitHub Issues"
    public static let failedTitle = "Restorey couldn’t create the report."

    /// "Restorey Diagnostics 2026-12-01.zip", the date where the person is.
    public static func defaultFileName(now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "Restorey Diagnostics %04d-%02d-%02d.zip", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    /// `summary.txt`: Copy Diagnostics' text (both versions, the macOS version, what the menu shows), then the Mac's
    /// model (`hw.model`) and its name.
    public static func summary(diagnostics: String, model: String, macName: String) -> String {
        [diagnostics, "Mac model: \(model)", "Mac name: \(macName)"].joined(separator: "\n")
    }

    // MARK: Redaction

    /// The home folder becomes `~` (only where it ends a path component: `/Users/samantha` isn't `/Users/sam`'s), and
    /// user-info goes from every URL. A URL is `://` and the non-space text after it, each on its own; everything after
    /// `://` up to and including that text's last `@` is removed, so a password holding `/`, `?` or `#` can't survive
    /// (`AddressUserInfo`, the rule Copy as restic Command masks it by). An `@` later in a path with no user-info takes
    /// the host with it: the text is then less useful, never a secret shown. Text without `://` (`sftp:sam@host:/p`)
    /// keeps its `@`. A space ends a URL here, so `plans.json`'s addresses are also cleared by field before encoding.
    ///
    /// An `rclone:` address's connection-string values go too (`AddressUserInfo`), in two passes: each of `addresses`
    /// (the plans' own) wherever it is quoted whole, which is the only way a value holding a space goes entirely, then
    /// every `rclone:` and the non-space text after it.
    public static func redact(_ text: String, home: String, addresses: [String] = []) -> String {
        var text = text
        // Longest first, so an address that begins with another is replaced whole.
        for address in addresses.sorted(by: { $0.utf8.count > $1.utf8.count }) {
            let hidden = AddressUserInfo.hiding(in: address, as: .removed)
            if hidden != address { text = text.replacingOccurrences(of: address, with: hidden, options: .literal) }
        }
        return removingUserInfo(replacingHome(text, home: home))
    }

    private static func replacingHome(_ text: String, home: String) -> String {
        var home = home
        while home.count > 1, home.hasSuffix("/") { home.removeLast() }
        guard home.count > 1, home.hasPrefix("/") else { return text }
        var out = ""
        var rest = text[...]
        while let found = rest.range(of: home) {
            let next = rest[found.upperBound...].first
            let endsComponent = next.map { !($0.isLetter || $0.isNumber || "._-".contains($0)) } ?? true
            out += rest[..<found.lowerBound]
            out += endsComponent ? "~" : String(rest[found])
            rest = rest[found.upperBound...]
        }
        return out + rest
    }

    private static func removingUserInfo(_ text: String) -> String {
        // By Unicode scalar, as `AddressUserInfo` reads: with the default grapheme semantics `://` followed by a
        // combining mark isn't found, and a whitespace scalar carrying a mark wouldn't end the token.
        text.replacing(#/rclone:\S*/#.matchingSemantics(.unicodeScalar)) { match in
            AddressUserInfo.hiding(in: String(match.output), as: .removed)
        }
        .replacing(#/:\/\/\S*/#.matchingSemantics(.unicodeScalar)) { match in
            AddressUserInfo.hiding(in: String(match.output), as: .removed)
        }
    }

    /// A plan with user-info removed from every address it carries (a raw plan's repository, an S3 plan's endpoint), by
    /// field, before `plans.json` is encoded: the text pass then only adds a second layer, and a password holding a
    /// space, which ends that pass's URL, can't keep its tail.
    static func removingUserInfo(from plan: Plan) -> Plan {
        var plan = plan
        switch plan.repository {
        case .raw(let repository, let names):
            plan.repository = .raw(repository: AddressUserInfo.hiding(in: repository, as: .removed), environmentNames: names)
        case .s3(var location):
            let endpoint = AddressUserInfo.hiding(in: location.endpoint.absoluteString, as: .removed)
            // Removing user-info leaves a URL; if it ever didn't, the endpoint goes rather than stays unmasked.
            location.endpoint = URL(string: endpoint) ?? URL(string: "https://user-info-removed.invalid")!
            plan.repository = .s3(location)
        }
        return plan
    }

    // MARK: Contents

    /// One file in the zip: its path inside the report folder and its redacted bytes.
    public struct Entry: Sendable, Equatable {
        public var path: String
        public var data: Data

        public init(path: String, data: Data) {
            self.path = path
            self.data = data
        }
    }

    /// `plans.json`: made for the report, not a stored file.
    public struct PlansExtract: Codable, Sendable, Equatable {
        public var plans: [Plan]
        public var network: NetworkSettings
        /// Every plan's run records, newest first as the agent gives them; `entries` keeps the last `days`.
        public var history: [RunRecord]

        public init(plans: [Plan], network: NetworkSettings, history: [RunRecord]) {
            self.plans = plans
            self.network = network
            self.history = history
        }

        /// From the agent's status and its history. Nil when either is missing (the agent didn't answer), or the
        /// status has no network settings (`config.json` couldn't be read).
        public init?(status: AgentStatus?, history: [RunRecord]?) {
            guard let status, let network = status.network, let history else { return nil }
            self.init(plans: status.plans.map(\.plan), network: network, history: history)
        }
    }

    /// Why `plans.json` holds no plans, and the sentence it says instead.
    public enum PlansUnavailable: Sendable, Equatable {
        /// No status, or no history within the time limit.
        case noAnswer
        /// The agent answered, but `config.json` couldn't be read (its status has no network settings).
        case settingsUnreadable

        /// From the status the app has, when no extract could be made.
        public init(status: AgentStatus?) {
            self = status != nil && status?.network == nil ? .settingsUnreadable : .noAnswer
        }

        var sentence: String {
            switch self {
            case .noAnswer: "Restorey’s background process didn’t answer, so the plans aren’t included."
            case .settingsUnreadable: "Restorey’s settings couldn’t be read, so the plans aren’t included."
            }
        }
    }

    /// Everything that goes in the zip, already redacted. `plans` nil: `plans.json` says `unavailable`'s sentence.
    ///
    /// `summary.txt`; `agent.log`, `app.log` and those of their rotated files (`agent.log.1`…) last changed within `days`
    /// of `now`; `runs/<plan>/<stamp>-<op>.log` whose UTC stamp is within `days` of `now` (the name's stamp, not the
    /// file's modification date); every
    /// `diagnostics/*.json`; `plans.json`. Plain files and folders only: a symbolic link anywhere in the logs folder is
    /// never followed. Bytes that aren't UTF-8 are replaced, not a reason to leave a file out. A file that can't be
    /// read (removed by a rotation meanwhile) is left out.
    public static func entries(
        logs: URL, summary: String, plans: PlansExtract?, unavailable: PlansUnavailable = .noAnswer, now: Date,
        home: String
    ) throws -> [Entry] {
        let cutoff = now.addingTimeInterval(-TimeInterval(days) * 86_400)
        let addresses = (plans?.plans ?? []).compactMap { plan -> String? in
            if case .raw(let repository, _) = plan.repository { repository } else { nil }
        }
        func entry(_ path: String, _ text: String) -> Entry {
            Entry(path: path, data: Data(redact(text, home: home, addresses: addresses).utf8))
        }
        func file(_ path: String) -> Entry? {
            readPlainFile(logs.appendingPathComponent(path)).map { entry(path, String(decoding: $0, as: UTF8.self)) }
        }

        var out = [entry("summary.txt", summary)]
        let top = plainNames(in: logs, kind: S_IFREG).filter { name in
            ["agent.log", "app.log"].contains { current in
                // A rotated file last written before the cutoff holds nothing from the last `days`.
                name == current || name.hasPrefix("\(current).")
                    && (modificationDate(logs.appendingPathComponent(name)) ?? .distantPast) >= cutoff
            }
        }
        out += top.compactMap(file)

        let runs = logs.appendingPathComponent("runs", isDirectory: true)
        for plan in plainNames(in: runs, kind: S_IFDIR) {
            let folder = runs.appendingPathComponent(plan, isDirectory: true)
            for name in plainNames(in: folder, kind: S_IFREG) {
                guard let started = runLogStart(name), started >= cutoff else { continue }
                if let run = file("runs/\(plan)/\(name)") { out.append(run) }
            }
        }

        let diagnostics = logs.appendingPathComponent("diagnostics", isDirectory: true)
        out += plainNames(in: diagnostics, kind: S_IFREG).filter { $0.hasSuffix(".json") }
            .compactMap { file("diagnostics/\($0)") }

        out.append(entry("plans.json", try plansJSON(plans, unavailable: unavailable, cutoff: cutoff)))
        return out
    }

    private static func plansJSON(_ plans: PlansExtract?, unavailable: PlansUnavailable, cutoff: Date) throws -> String {
        let encoder = JSONEncoder()
        // Slashes as they are, so `redact` sees every `://`.
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data: Data
        if var plans {
            plans.history = plans.history.filter { $0.startedAt >= cutoff }
            plans.plans = plans.plans.map(removingUserInfo(from:))
            data = try encoder.encode(plans)
        } else {
            data = try encoder.encode(["unavailable": unavailable.sentence])
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// `20261130T235959Z-backup.log` → its start, in UTC; nil for any other name.
    private static func runLogStart(_ name: String) -> Date? {
        guard name.hasSuffix(".log"), name.count > 17, name[name.index(name.startIndex, offsetBy: 16)] == "-" else {
            return nil
        }
        let stamp = String(name.prefix(16))
        return try? Date(stamp, strategy: Date.ISO8601FormatStyle(
            dateSeparator: .omitted, timeSeparator: .omitted, timeZone: .gmt))
    }

    /// The names in `folder` that are themselves (not through a link) of `kind` (`S_IFREG`, `S_IFDIR`), sorted. Nothing
    /// when `folder` is missing or is itself a link.
    private static func plainNames(in folder: URL, kind: mode_t) -> [String] {
        guard isPlain(folder, kind: S_IFDIR),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return [] }
        return names.filter { isPlain(folder.appendingPathComponent($0), kind: kind) }.sorted()
    }

    /// When the file itself (not a link's target) last changed.
    private static func modificationDate(_ url: URL) -> Date? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        let time = info.st_mtimespec
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }

    private static func isPlain(_ url: URL, kind: mode_t) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == kind
    }

    /// Reads a plain file without following a link at its end (`O_NOFOLLOW`), and without waiting on a FIFO put in its
    /// place (`O_NONBLOCK`, then `fstat`), so a swap after `plainNames` looked can't lead it elsewhere.
    private static func readPlainFile(_ url: URL) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return try? handle.readToEnd() ?? Data()
    }
}
