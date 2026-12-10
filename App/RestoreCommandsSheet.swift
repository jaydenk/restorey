import RestoreyCore
import SwiftUI

/// The plan's restic commands, as the recovery kit's "Restore without Restorey" has them, as a sheet on the Restore
/// Files window (owner's hand check of build 860: they don't need to be on the window itself, where they were under a
/// "Show restic Commands" disclosure). Opened by "Show restic Commands…" on a backup's context menu (or its VoiceOver
/// action), which chooses that backup first, and by the button beside the line by Restore when a backup's contents
/// can't be read. The commands restore the backup chosen; until the list of backups is here, and when it can't be had,
/// the latest, as the kit's do.
///
/// Each command has a copy button that copies the real command. Passwords and keys show as dots: "Show Passwords and
/// Keys" keeps them shown and holding Option shows them while held (`OptionKeyMonitor`, on this sheet's window, which
/// is the key window while the sheet is open), after Touch ID or the login password once per opening of the window.
/// They go back to dots when the sheet closes: the model says so itself when `commandsShown` goes false
/// (`SecretReveal.closed`), not only through the sheet window resigning key. Done, Return or Esc closes it.
struct RestoreCommandsSheet: View {
    let model: RestoreFilesModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Restore from Terminal").pageTitle()
            Text("restic restores this plan’s files from Terminal, with or without Restorey: install restic (restic.net), then paste these in order. The recovery kit has the same commands.")
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.commands) { CommandView(model: model, command: $0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 200, idealHeight: 420, maxHeight: 560)
            HStack(spacing: 8) {
                if model.working { ProgressView().controlSize(.small) }
                Text("Hold Option for a quick look at the passwords and keys. Copy puts the real command on the clipboard.")
                    .explanatoryNote()
                Spacer()
                Button(model.reveal.buttonTitle(authenticated: model.authenticated)) {
                    Task { await model.revealButtonPressed() }
                }
                .disabled(model.working)
            }
            if let problem = model.problem {
                SeverityText(problem)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .dismissesOnEscape()
        .frame(width: 720)
        .background(OptionKeyMonitor(
            onChange: { model.optionChanged($0) }, onResignKey: { model.resignedKey() }, onBecomeKey: { model.becameKey() }))
    }

    /// One command: what it does, the command (dots for secrets unless shown), and Copy.
    private struct CommandView: View {
        let model: RestoreFilesModel
        let command: RestoreCommands.Command

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(command.title).font(.callout).foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 8) {
                    Text(model.revealed ? command.revealedDisplayText : command.text)
                        .font(.system(.callout, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                    Button(model.copied == command.title ? "Copied" : "Copy") {
                        let title = command.title
                        Task { await model.copy(title) }
                    }
                    .disabled(model.working || command.pasteProblem != nil)
                    .accessibilityLabel("Copy \(command.title)")
                }
                // A command a terminal would read part of as keystrokes: said here, and not copied.
                if let problem = command.pasteProblem { SeverityText(problem, severity: .warning) }
                if command.text.contains(RestoreCommands.folderPlaceholder) {
                    Text("Replace \(RestoreCommands.folderPlaceholder) with the folder’s full path. It arrives inside Restored at that same path.")
                        .explanatoryNote()
                }
            }
        }
    }
}
