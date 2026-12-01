import AppKit
import RestoreyCore
import SystemConfiguration
import UniformTypeIdentifiers

/// Create Diagnostic Report (release design, "Diagnostic report"), from the Help menu and Settings ▸ General: an alert
/// saying what the report holds and never holds, a save panel, then the zip, shown in Finder, and an offer to open
/// GitHub Issues. Nothing is sent anywhere: the person attaches the file themselves.
///
/// The AppKit side only. What goes in, the redaction, the names and the words are `DiagnosticReport`'s (tested).
@MainActor
enum DiagnosticReportFlow {
    /// How long the report waits for the agent's history before leaving the plans out.
    private static let historyTimeLimit: Duration = .seconds(5)

    static func run(supervisor: AgentSupervisor) async {
        let question = NSAlert()
        question.alertStyle = .informational
        question.messageText = DiagnosticReport.alertTitle
        question.informativeText = DiagnosticReport.alertBody
        question.addButton(withTitle: DiagnosticReport.createButtonTitle)
        question.addButton(withTitle: "Cancel")
        guard WindowActivation.runModal(question) == .alertFirstButtonReturn else { return }

        let now = Date()
        let panel = NSSavePanel()
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = DiagnosticReport.defaultFileName(now: now, timeZone: .current)
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        // The plans and the history from the agent; any failure leaves them out (`plans.json` says so).
        let history = try? await supervisor.connection.history(nil, timeout: historyTimeLimit).get()
        let status = supervisor.status ?? supervisor.lastKnownStatus
        let plans = DiagnosticReport.PlansExtract(status: status, history: history)
        let unavailable = DiagnosticReport.PlansUnavailable(status: status)
        let diagnostics = StatusItemController.diagnosticsText(supervisor)
        let logs = supervisor.identity.logsDirectory()
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        do {
            try await Task.detached {
                // Off the main actor, with the rest of the report's work.
                let summary = DiagnosticReport.summary(diagnostics: diagnostics, model: macModel(), macName: macName())
                try await write(
                    try DiagnosticReport.entries(
                        logs: logs, summary: summary, plans: plans, unavailable: unavailable, now: now, home: home),
                    to: destination)
            }.value
        } catch {
            let failure = NSAlert()
            failure.alertStyle = .warning
            failure.messageText = DiagnosticReport.failedTitle
            failure.informativeText = error.localizedDescription
            WindowActivation.runModal(failure)
            return
        }

        NSWorkspace.shared.activateFileViewerSelecting([destination])
        let saved = NSAlert()
        saved.alertStyle = .informational
        saved.messageText = DiagnosticReport.savedTitle
        saved.addButton(withTitle: DiagnosticReport.openIssuesButtonTitle)
        saved.addButton(withTitle: "Done")
        if WindowActivation.runModal(saved) == .alertFirstButtonReturn {
            NSWorkspace.shared.open(DiagnosticReport.issuesURL)
        }
    }

    /// `MacBookPro18,3`: the hardware model, as System Information shows it.
    nonisolated private static func macModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "unknown" }
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The Computer Name from System Settings ▸ General ▸ Sharing ("Sam’s MacBook Pro"), read from the system
    /// configuration store with a temporary session (`SCDynamicStoreCopyComputerName`), not looked up on the network;
    /// when that is unset or fails, the kernel's host name (`gethostname`).
    nonisolated private static func macName() -> String {
        if let name = SCDynamicStoreCopyComputerName(nil, nil) as String?, !name.isEmpty { return name }
        var bytes = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        guard gethostname(&bytes, bytes.count - 1) == 0 else { return "unknown" }
        let name = String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return name.isEmpty ? "unknown" : name
    }

    /// Writes `entries` into a folder named as the zip, under a staging folder (0700) where the system places replacement
    /// items for `destination` (`itemReplacementDirectory`), zips it with `ditto` and moves the zip to `destination` (the
    /// save panel has already asked about replacing a file there). The staging folder is removed whatever happens.
    /// `destination` is only touched by that last step. The staging folder is normally on the destination's volume, so
    /// the last step is normally a rename and a failure leaves no partial file; where it isn't, the move is a copy, and a
    /// copy that fails part-way can still leave a partial file. A file being replaced stays as it was until then.
    nonisolated private static func write(_ entries: [DiagnosticReport.Entry], to destination: URL) async throws {
        let fm = FileManager.default
        let staging = try fm.url(
            for: .itemReplacementDirectory, in: .userDomainMask,
            appropriateFor: destination.deletingLastPathComponent(), create: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)

        let name = destination.deletingPathExtension().lastPathComponent
        let folder = staging.appendingPathComponent(name.isEmpty ? "Restorey Diagnostics" : name, isDirectory: true)
        for entry in entries {
            let file = folder.appendingPathComponent(entry.path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try entry.data.write(to: file, options: .withoutOverwriting)
        }
        let zip = staging.appendingPathComponent("report.zip")
        try await ditto(folder, to: zip, errors: staging.appendingPathComponent("ditto-errors.txt"))
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: zip)
        } else {
            try fm.moveItem(at: zip, to: destination)
        }
    }

    /// `/usr/bin/ditto -c -k --norsrc --noextattr --keepParent <folder> <zip>`, run directly (no shell): no resource
    /// forks or extended attributes, so no AppleDouble (`._`) entries go into the zip (`man ditto`). Its error output goes to a file, so a
    /// long message can't fill a pipe and stall it, and becomes the error's reason when it fails.
    nonisolated private static func ditto(_ folder: URL, to zip: URL, errors: URL) async throws {
        guard FileManager.default.createFile(atPath: errors.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: errors.path])
        }
        let errorFile = try FileHandle(forWritingTo: errors)
        defer { try? errorFile.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--keepParent", folder.path, zip.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorFile
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        guard status == 0 else {
            let message = (try? String(contentsOf: errors, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw DittoFailure(status: status, message: message)
        }
    }

    private struct DittoFailure: LocalizedError {
        let status: Int32
        let message: String

        var errorDescription: String? {
            "Making the zip file failed (ditto exited with status \(status))" + (message.isEmpty ? "." : ": \(message)")
        }
    }
}
