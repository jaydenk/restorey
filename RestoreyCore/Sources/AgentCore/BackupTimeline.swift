import Foundation
import RestoreyCore
import Synchronization

/// Where a backup's time went, for its run log (owner, 25 Nov 2026: a backup two hours after the last showed
/// "Checking for changes…" for about 30 minutes, and its log said only when it began and ended). Two kinds of line,
/// both from restic's own messages and clock:
///
/// - when restic's scanner finished counting, with what it counted (its `scan_finished` line; a backup run with
///   `--no-scan` has no scanner and so no such line);
/// - every `interval` seconds of restic's `seconds_elapsed`, what it has looked at so far, and while it is still
///   counting, what it has counted. A gap in restic's status messages over several intervals gives one line, not one
///   per interval missed.
///
/// restic's status messages say nothing of what has been uploaded, only what has been read; the summary's
/// `data_added` and the upload limit line at the top of the log cover that.
final class BackupTimeline: Sendable {
    /// Five minutes: a 30-minute backup gets six lines, a nightly two-minute one none.
    static let interval = 300
    private static let locale = Locale(identifier: "en_AU")

    private let nextReport = Mutex(BackupTimeline.interval)

    func lines(for message: ResticMessage) -> [String] {
        switch message {
        case .verboseStatus(let item?):
            guard let scan = item.scan else { return [] }
            return ["restic finished counting after \(Self.elapsed(scan.seconds)): \(scan.files) files (\(size(scan.bytes)))"]
        case .status(let status):
            guard let elapsed = status.secondsElapsed else { return [] }
            let due = nextReport.withLock { next in
                guard elapsed >= next else { return false }
                next = (elapsed / Self.interval + 1) * Self.interval
                return true
            }
            guard due else { return [] }
            var line = "After \(Self.elapsed(Double(elapsed))): looked at \(status.filesDone) files (\(size(status.bytesDone)))"
            if !status.scanFinished, status.totalFiles > 0 {
                line += "; counted \(status.totalFiles) files (\(size(status.totalBytes))) so far"
            }
            return [line]
        default:
            return []
        }
    }

    /// What restic used over the whole backup (`ResticTermination.usage`): processor time against the summary's
    /// "took" says whether the time went on work or on waiting, and the disk reads say how much of the waiting was
    /// for the disk (reads the file cache answered aren't counted). A reading from before the summary is said to be a
    /// lower bound, and no reading is said to be none, so a missed reading never passes for a measured one.
    static func usageLine(_ reading: ProcessUsageReading?) -> String {
        guard let reading else { return "What restic used wasn’t measured: it exited before it could be read" }
        let used = reading.usage
        let atLeast = reading.complete ? "" : "at least "
        return "restic used \(atLeast)\(elapsed(used.processorSeconds)) of processor time "
            + "(\(elapsed(used.userSeconds)) user, \(elapsed(used.systemSeconds)) system), "
            + "read \(atLeast)\(DisplayFormat.size(Int64(clamping: used.diskBytesRead), locale: locale)) from disk "
            + "and wrote \(atLeast)\(DisplayFormat.size(Int64(clamping: used.diskBytesWritten), locale: locale))"
            + (reading.complete ? "" : ": it exited before its last reading")
    }

    /// "45 s", "5 min", "24 min 10 s", "1 h 2 min 5 s": to the second, since these lines are for working out where
    /// the time went (`DisplayFormat.duration` rounds to the minute for the app).
    static func elapsed(_ seconds: Double) -> String {
        let whole = Int(max(seconds, 0).rounded(.down))
        let (hours, rest) = whole.quotientAndRemainder(dividingBy: 3600)
        let (minutes, secs) = rest.quotientAndRemainder(dividingBy: 60)
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) h") }
        if minutes > 0 { parts.append("\(minutes) min") }
        if secs > 0 || parts.isEmpty { parts.append("\(secs) s") }
        return parts.joined(separator: " ")
    }

    private func size(_ bytes: Int) -> String { size(Int64(bytes)) }
    private func size(_ bytes: Int64) -> String { DisplayFormat.size(bytes, locale: Self.locale) }
}
