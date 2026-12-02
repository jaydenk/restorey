import Foundation
import Testing

@testable import RestoreyCore

/// Create Diagnostic Report (release design, "Diagnostic report"): what goes in the zip, redacted, from a temporary logs
/// folder. The fixture home is `/Users/sam`, never the real one.
@Suite struct DiagnosticReportTests {
    static let home = "/Users/sam"
    /// 2026-12-01T00:00:00Z
    static let now = Date(timeIntervalSince1970: 1_796_083_200)
    static let day: TimeInterval = 86_400

    /// A fresh logs folder in the temporary directory, removed by the caller.
    static func logsFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("diagnostic-report-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func write(_ text: String, to url: URL) throws {
        try write(Data(text.utf8), to: url)
    }

    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// `20261130T000000Z`, as `RunLogStore` names a run log.
    static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(dateSeparator: .omitted, timeSeparator: .omitted, timeZone: .gmt))
    }

    static func plan(repository: String = "/Volumes/Backup/restic", sources: [String] = ["\(home)/Documents"]) -> Plan {
        Plan.newHotPlan(
            name: "Home", repository: .raw(repository: repository, environmentNames: ["B2_ACCOUNT_KEY"]),
            origin: .created, hostLabel: "pepper", sources: sources, exclusions: [], now: now)
    }

    static func record(startedAt: Date) -> RunRecord {
        RunRecord(
            id: UUID(), planID: UUID(), operation: .backup, trigger: .scheduled, startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(60), outcome: .unchanged, summary: nil, logFile: "")
    }

    static func extract(_ plans: [Plan] = [plan()], history: [RunRecord] = []) -> DiagnosticReport.PlansExtract {
        DiagnosticReport.PlansExtract(plans: plans, network: .defaults, history: history)
    }

    static func entries(
        _ logs: URL, summary: String = "Restorey 0.1.0 (1)", plans: DiagnosticReport.PlansExtract? = extract(),
        unavailable: DiagnosticReport.PlansUnavailable = .noAnswer, now: Date = now
    ) throws -> [String: String] {
        let entries = try DiagnosticReport.entries(
            logs: logs, summary: summary, plans: plans, unavailable: unavailable, now: now, home: home)
        #expect(Set(entries.map(\.path)).count == entries.count, "no path twice")
        return Dictionary(uniqueKeysWithValues: entries.map { ($0.path, String(decoding: $0.data, as: UTF8.self)) })
    }

    static func decodePlans(_ text: String?) throws -> DiagnosticReport.PlansExtract {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DiagnosticReport.PlansExtract.self, from: Data(try #require(text).utf8))
    }

    // MARK: Redaction

    @Test func theHomeFolderBecomesATilde() {
        #expect(DiagnosticReport.redact("Couldn’t read /Users/sam/Documents/a.pdf", home: Self.home)
            == "Couldn’t read ~/Documents/a.pdf")
        #expect(DiagnosticReport.redact("cd /Users/sam; ls \"/Users/sam\"", home: Self.home) == "cd ~; ls \"~\"")
        #expect(DiagnosticReport.redact("/Users/sam", home: "/Users/sam/") == "~")
        // Another person's folder that only starts with the same letters is left alone.
        #expect(DiagnosticReport.redact("/Users/samantha/x", home: Self.home) == "/Users/samantha/x")
    }

    @Test func userInfoIsRemovedFromEveryURL() {
        func redact(_ s: String) -> String { DiagnosticReport.redact(s, home: Self.home) }
        #expect(redact("https://sam:hunter2@host/x") == "https://host/x")
        #expect(redact("repository rest:https://sam:hunter2@host:8000/x opened")
            == "repository rest:https://host:8000/x opened")
        #expect(redact("https://token@host/x") == "https://host/x")
        // The agent's own redaction leaves a placeholder; the report removes that too.
        #expect(redact("https://[redacted]@host/x") == "https://host/x")
        // Without user-info, unchanged; without `://`, unchanged.
        #expect(redact("s3:https://s3.example.com/bucket/prefix") == "s3:https://s3.example.com/bucket/prefix")
        #expect(redact("sftp:sam@host:/p") == "sftp:sam@host:/p")
        // A password holding `/`, `?` or `#`: everything up to the last `@` goes, so none of it survives.
        #expect(redact("https://sam:pa/ss@host/x") == "https://host/x")
        #expect(redact("https://sam:p?a#s@host/x") == "https://host/x")
        // Each URL on a line on its own.
        #expect(redact("from https://a:p1@one/x to https://b:p2@two/y") == "from https://one/x to https://two/y")
    }

    /// `plans.json` is masked by field before it is encoded, the text pass then being the second layer: that pass reads
    /// a URL only as far as the first space, so a password holding one would keep what follows it. Every place a plan
    /// carries an address is covered: a raw plan's repository string and an S3 plan's endpoint.
    @Test func plansJSONMasksEachRepositoryAddressByField() throws {
        let logs = try Self.logsFolder()
        defer { try? FileManager.default.removeItem(at: logs) }
        let raw = Self.plan(repository: "rest:https://sam:hun ter@host/repo")
        var s3 = Self.plan()
        s3.repository = .s3(S3Location(
            provider: .s3, endpoint: try #require(URL(string: "https://AKIAKEY:s3cr%20et@s3.example.com")),
            bucket: "bucket", prefix: "macs"))
        let entries = try Self.entries(logs, plans: Self.extract([raw, s3]))
        let json = try #require(entries["plans.json"])
        #expect(!json.contains("hun"))
        #expect(!json.contains("ter@"))
        #expect(!json.contains("AKIAKEY"))
        #expect(!json.contains("s3cr"))
        let plans = try Self.decodePlans(json).plans
        #expect(plans.map(\.repository) == [
            .raw(repository: "rest:https://host/repo", environmentNames: ["B2_ACCOUNT_KEY"]),
            .s3(S3Location(
                provider: .s3, endpoint: try #require(URL(string: "https://s3.example.com")), bucket: "bucket",
                prefix: "macs")),
        ])
    }

    // MARK: Contents

    @Test func itHoldsTheLogsTheRecentRunLogsAndTheCrashFiles() throws {
        let logs = try Self.logsFolder()
        defer { try? FileManager.default.removeItem(at: logs) }
        let planID = UUID().uuidString
        let runs = logs.appendingPathComponent("runs/\(planID)", isDirectory: true)
        let recent = "\(Self.stamp(Self.now.addingTimeInterval(-Self.day)))-backup.log"
        let edge = "\(Self.stamp(Self.now.addingTimeInterval(-14 * Self.day + 60)))-forget.log"
        let old = "\(Self.stamp(Self.now.addingTimeInterval(-15 * Self.day)))-backup.log"
        for name in ["agent.log", "app.log", "agent.log.1", "app.log.2", "notes.txt"] {
            try Self.write(name, to: logs.appendingPathComponent(name))
        }
        for name in [recent, edge, old, "not-a-run.log"] {
            try Self.write(name, to: runs.appendingPathComponent(name))
        }
        for name in ["a.json", "b.json", "readme.txt"] {
            try Self.write("{}", to: logs.appendingPathComponent("diagnostics/\(name)"))
        }
        // A run log's age is its name's stamp, not when the file last changed.
        let fm = FileManager.default
        try fm.setAttributes([.modificationDate: Self.now], ofItemAtPath: runs.appendingPathComponent(old).path)
        try fm.setAttributes(
            [.modificationDate: Self.now.addingTimeInterval(-30 * Self.day)],
            ofItemAtPath: runs.appendingPathComponent(recent).path)

        // Nothing in it to redact, so it comes back as it went in.
        let plans = Self.extract([Self.plan(sources: ["/Volumes/Data"])])
        let entries = try Self.entries(logs, plans: plans)
        #expect(Set(entries.keys) == [
            "summary.txt", "agent.log", "app.log", "agent.log.1", "app.log.2",
            "runs/\(planID)/\(recent)", "runs/\(planID)/\(edge)",
            "diagnostics/a.json", "diagnostics/b.json", "plans.json",
        ])
        #expect(entries["summary.txt"] == "Restorey 0.1.0 (1)")
        #expect(entries["agent.log"] == "agent.log")
        #expect(entries["runs/\(planID)/\(recent)"] == recent)
        #expect(try Self.decodePlans(entries["plans.json"]) == plans)
    }

    @Test func aLogThatIsNotUTF8IsKeptWithItsBadBytesReplaced() throws {
        let logs = try Self.logsFolder()
        defer { try? FileManager.default.removeItem(at: logs) }
        try Self.write(Data("before ".utf8) + Data([0xFF, 0xFE]) + Data(" after /Users/sam/x".utf8),
                       to: logs.appendingPathComponent("agent.log"))
        let entries = try Self.entries(logs)
        #expect(entries["agent.log"] == "before \u{FFFD}\u{FFFD} after ~/x")
    }

    @Test func everyEntryIsRedacted() throws {
        let logs = try Self.logsFolder()
        defer { try? FileManager.default.removeItem(at: logs) }
        let line = "Couldn’t read /Users/sam/Documents/a.pdf from https://sam:hunter2@host/x\n"
        let planID = UUID().uuidString
        let run = "runs/\(planID)/\(Self.stamp(Self.now.addingTimeInterval(-Self.day)))-backup.log"
        for path in ["agent.log", "app.log", "agent.log.1", run, "diagnostics/a.json"] {
            try Self.write(line, to: logs.appendingPathComponent(path))
        }
        let plans = Self.extract([Self.plan(repository: "rest:https://sam:hunter2@host/x")])

        let entries = try Self.entries(logs, summary: "Logs: /Users/sam/Library/Logs/Restorey", plans: plans)
        #expect(entries.count == 7)
        for (path, text) in entries {
            #expect(!text.contains("hunter2"), "\(path)")
            #expect(!text.contains("/Users/sam"), "\(path)")
        }
        for path in ["agent.log", "app.log", "agent.log.1", run, "diagnostics/a.json"] {
            #expect(entries[path] == "Couldn’t read ~/Documents/a.pdf from https://host/x\n", "\(path)")
        }
        #expect(entries["summary.txt"] == "Logs: ~/Library/Logs/Restorey")
        let extract = try Self.decodePlans(entries["plans.json"])
        #expect(extract.plans.first?.repository
            == .raw(repository: "rest:https://host/x", environmentNames: ["B2_ACCOUNT_KEY"]))
        #expect(extract.plans.first?.sources == ["~/Documents"])
    }

    /// Each kind of secret a plan has, written the way a careless log line would. Redaction removes only user-info
    /// (and the home folder); everything else is absent because the real writers, `AppLog` and `RunLogStore` with the
    /// agent's `Redactor`, never write it. A future log path that leaks one fails here.
    @Test func noKindOfSecretSurvives() async throws {
        let logs = try Self.logsFolder()
        defer { try? FileManager.default.removeItem(at: logs) }
        let password = "correct-horse-battery-staple-42"
        let accessKeyID = "AKIAIOSFODNN7EXAMPLE"
        let secretAccessKey = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
        let environmentValue = "env-token-9f8e7d6c"
        let checkInID = "1f0c8a3e-5d2b-4c6e-9a7f-0b1c2d3e4f5a"
        let checkInURL = "https://hc-ping.com/\(checkInID)"
        let secrets = [password, accessKeyID, secretAccessKey, environmentValue, checkInID]
        let careless = [
            "password=\(password)",
            "AWS_ACCESS_KEY_ID=\(accessKeyID) AWS_SECRET_ACCESS_KEY=\(secretAccessKey)",
            "B2_ACCOUNT_KEY=\(environmentValue)",
            "pinging \(checkInURL)",
            "opening rest:https://sam:\(password)@host/repo",
        ]

        // What redaction removes on its own: user-info. A bare secret it can't know is left to the writers.
        #expect(DiagnosticReport.redact("rest:https://sam:\(password)@host/repo", home: Self.home)
            == "rest:https://host/repo")
        #expect(DiagnosticReport.redact("password=\(password)", home: Self.home).contains(password))

        // The agent's redactor, built as `PlanRunner.redactor(for:)` builds it, through the real writers.
        let redactor = Redactor(
            secrets: [password, accessKeyID, secretAccessKey, environmentValue], checkInURLs: [checkInURL])
        let agentLog = AppLog(root: logs, kind: .agent, subsystem: "com.example.test", redactor: redactor)
        // The app has none of the plan's secrets: its log redacts check-in URLs and user-info only.
        let appLog = AppLog(root: logs, kind: .app, subsystem: "com.example.test")
        let writer = try await RunLogStore(root: logs, subsystem: "com.example.test").begin(
            planID: UUID(), operation: .backup, startedAt: Self.now.addingTimeInterval(-Self.day), redactor: redactor)
        for line in careless {
            agentLog.info(line)
            agentLog.error(line)
            writer.line(line)
        }
        appLog.info("pinging \(checkInURL)")
        appLog.info("opening rest:https://sam:\(password)@host/repo")
        writer.close()

        let plans = Self.extract([
            Self.plan(repository: "rest:https://sam:\(password)@host/repo"),
            Plan.newHotPlan(
                name: "Cloud",
                repository: .s3(S3Location(
                    provider: .b2, endpoint: URL(string: "https://s3.us-west-004.backblazeb2.com")!,
                    bucket: "my-bucket", prefix: "macs/pepper")),
                origin: .created, hostLabel: "pepper", sources: ["\(Self.home)"], exclusions: [], now: Self.now),
        ])
        let entries = try Self.entries(logs, plans: plans)
        // The careless lines did reach each file (their non-secret parts), so an empty file can't pass.
        let run = try #require(entries.first { $0.key.hasPrefix("runs/") }?.value)
        for text in [try #require(entries["agent.log"]), run] {
            for marker in ["password=", "AWS_ACCESS_KEY_ID=", "AWS_SECRET_ACCESS_KEY=", "B2_ACCOUNT_KEY=",
                           "pinging https://hc-ping.com/", "opening rest:https://host/repo"] {
                #expect(text.contains(marker), "\(marker)")
            }
        }
        let app = try #require(entries["app.log"])
        #expect(app.contains("pinging https://hc-ping.com/"))
        #expect(app.contains("opening rest:https://host/repo"))
        for (path, text) in entries {
            for secret in secrets {
                #expect(!text.contains(secret), "\(path) holds a secret")
            }
        }
    }

    @Test func withoutTheAgentItStillHoldsTheLogs() throws {
        let logs = try Self.logsFolder()
        defer { try? FileManager.default.removeItem(at: logs) }
        for name in ["agent.log", "app.log"] { try Self.write(name, to: logs.appendingPathComponent(name)) }

        let entries = try Self.entries(logs, plans: nil)
        #expect(Set(entries.keys) == ["summary.txt", "agent.log", "app.log", "plans.json"])
        let plans = try JSONDecoder().decode([String: String].self, from: Data(try #require(entries["plans.json"]).utf8))
        #expect(plans == ["unavailable": "Restorey’s background process didn’t answer, so the plans aren’t included."])
    }

    /// The agent answered, but its status has no settings: `config.json` couldn't be read, which is a different reason.
    @Test func withUnreadableSettingsThePlansSaySo() throws {
        let logs = try Self.logsFolder()
        defer { try? FileManager.default.removeItem(at: logs) }
        try Self.write("agent.log", to: logs.appendingPathComponent("agent.log"))

        let entries = try Self.entries(logs, plans: nil, unavailable: .settingsUnreadable)
        #expect(Set(entries.keys) == ["summary.txt", "agent.log", "plans.json"])
        let plans = try JSONDecoder().decode([String: String].self, from: Data(try #require(entries["plans.json"]).utf8))
        #expect(plans == ["unavailable": "Restorey’s settings couldn’t be read, so the plans aren’t included."])
    }

    /// Why the plans are missing, from what the app has: no status is no answer; a status without network settings is
    /// unreadable settings; a status with them (the history didn't come) is no answer.
    @Test func whyThePlansAreMissingComesFromTheStatus() {
        let readable = AgentStatus(
            plans: [], configError: nil, fdaMissing: nil, generatedAt: Self.now, network: .defaults)
        let unreadable = AgentStatus(
            plans: [], configError: "config.json is damaged", fdaMissing: nil, generatedAt: Self.now, network: nil)
        #expect(DiagnosticReport.PlansUnavailable(status: nil) == .noAnswer)
        #expect(DiagnosticReport.PlansUnavailable(status: unreadable) == .settingsUnreadable)
        #expect(DiagnosticReport.PlansUnavailable(status: readable) == .noAnswer)
    }

    /// The current `agent.log` and `app.log` always go in; a rotated one last changed before the 14 days is left out,
    /// as the alert says the logs are the last 14 days'.
    @Test func aRotatedLogOlderThanFourteenDaysIsLeftOut() throws {
        let logs = try Self.logsFolder()
        defer { try? FileManager.default.removeItem(at: logs) }
        let fm = FileManager.default
        let dates: [String: Date] = [
            "agent.log": Self.now.addingTimeInterval(-30 * Self.day),
            "app.log": Self.now.addingTimeInterval(-30 * Self.day),
            "agent.log.1": Self.now.addingTimeInterval(-2 * Self.day),
            "agent.log.2": Self.now.addingTimeInterval(-15 * Self.day),
            "app.log.1": Self.now.addingTimeInterval(-14 * Self.day + 60),
            "app.log.2": Self.now.addingTimeInterval(-20 * Self.day),
        ]
        for (name, date) in dates {
            let url = logs.appendingPathComponent(name)
            try Self.write(name, to: url)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }

        let entries = try Self.entries(logs)
        #expect(Set(entries.keys) == ["summary.txt", "agent.log", "app.log", "agent.log.1", "app.log.1", "plans.json"])
    }

    @Test func aLinkInTheLogsFolderIsNeverFollowed() throws {
        let logs = try Self.logsFolder()
        let outside = try Self.logsFolder()
        defer {
            try? FileManager.default.removeItem(at: logs)
            try? FileManager.default.removeItem(at: outside)
        }
        let fm = FileManager.default
        let name = "\(Self.stamp(Self.now.addingTimeInterval(-Self.day)))-backup.log"
        let outsideFile = outside.appendingPathComponent("secret.log")
        try Self.write("OUTSIDE", to: outsideFile)
        try Self.write("OUTSIDE", to: outside.appendingPathComponent(name))
        try Self.write("OUTSIDE", to: outside.appendingPathComponent("a.json"))
        try Self.write("inside", to: logs.appendingPathComponent("agent.log"))
        let planID = UUID().uuidString
        try fm.createDirectory(at: logs.appendingPathComponent("runs/\(planID)"), withIntermediateDirectories: true)

        func link(_ path: String, to destination: URL) throws {
            try fm.createSymbolicLink(at: logs.appendingPathComponent(path), withDestinationURL: destination)
        }
        try link("runs/x.log", to: outsideFile)
        try link("runs/\(planID)/\(name)", to: outsideFile)
        try link("runs/\(UUID().uuidString)", to: outside)
        try link("diagnostics", to: outside)
        try link("app.log", to: outsideFile)
        try link("agent.log.1", to: outsideFile)

        let entries = try Self.entries(logs)
        #expect(Set(entries.keys) == ["summary.txt", "agent.log", "plans.json"])
        #expect(!entries.values.contains { $0.contains("OUTSIDE") })
    }

    @Test func theHistoryIsCutToFourteenDays() throws {
        let logs = try Self.logsFolder()
        defer { try? FileManager.default.removeItem(at: logs) }
        let kept = [Self.record(startedAt: Self.now.addingTimeInterval(-Self.day)),
                    Self.record(startedAt: Self.now.addingTimeInterval(-14 * Self.day + 60))]
        let dropped = Self.record(startedAt: Self.now.addingTimeInterval(-15 * Self.day))

        let entries = try Self.entries(logs, plans: Self.extract(history: kept + [dropped]))
        #expect(try Self.decodePlans(entries["plans.json"]).history == kept)
    }

    /// The extract comes from the agent's status and its history; either missing means the agent didn't answer.
    @Test func theExtractNeedsTheStatusAndTheHistory() {
        let status = AgentStatus(
            plans: [], configError: nil, fdaMissing: nil, generatedAt: Self.now, network: .defaults)
        let history = [Self.record(startedAt: Self.now)]
        #expect(DiagnosticReport.PlansExtract(status: status, history: history)
            == DiagnosticReport.PlansExtract(plans: [], network: .defaults, history: history))
        #expect(DiagnosticReport.PlansExtract(status: nil, history: history) == nil)
        #expect(DiagnosticReport.PlansExtract(status: status, history: nil) == nil)
    }

    @Test func theDefaultFileNameCarriesTheLocalDate() throws {
        // 30 November 14:00 UTC is already 1 December in Adelaide (UTC+10:30 in summer).
        let at = Date(timeIntervalSince1970: 1_796_083_200 - 10 * 3_600)
        let adelaide = try #require(TimeZone(identifier: "Australia/Adelaide"))
        #expect(DiagnosticReport.defaultFileName(now: at, timeZone: adelaide) == "Restorey Diagnostics 2026-12-01.zip")
        #expect(DiagnosticReport.defaultFileName(now: at, timeZone: .gmt) == "Restorey Diagnostics 2026-11-30.zip")
    }

    /// Copy Diagnostics' text (the versions, the macOS version, the menu) with the Mac's model and name after it.
    @Test func theSummaryIsCopyDiagnosticsWithTheMac() {
        #expect(DiagnosticReport.summary(
            diagnostics: "Restorey 0.1.0 (1)\nmacOS Version 27.2 (Build 27C60)", model: "MacBookPro18,3",
            macName: "Sam’s MacBook Pro")
            == """
            Restorey 0.1.0 (1)
            macOS Version 27.2 (Build 27C60)
            Mac model: MacBookPro18,3
            Mac name: Sam’s MacBook Pro
            """)
    }

    @Test func theAlertSaysWhatTheReportHolds() {
        #expect(DiagnosticReport.alertTitle == "Create a diagnostic report?")
        #expect(DiagnosticReport.alertBody == """
            The report is a zip file saved where you choose. Nothing is sent anywhere.

            It holds Restorey’s logs from the last 14 days, crash reports and your plans’ settings. Those include the \
            names and paths of files and folders the logs mention, your repository addresses and bucket names, the \
            Wi-Fi names in your network settings and this Mac’s name.

            It never holds passwords, access keys or check-in URLs. Read the file before you post it anywhere public.
            """)
        #expect(DiagnosticReport.issuesURL.absoluteString == "https://github.com/jaydenk/restorey/issues/new")
    }
}
