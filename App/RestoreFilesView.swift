import RestoreyCore
import SwiftUI

/// "Restore Files…" (UI design §5; design of 8 Dec 2026): the plan's backups by date (`RestoreSnapshotList`), the
/// chosen one's contents in columns to tick (`RestoreBrowserView`), and a restore of what is ticked into a new folder
/// in Downloads. While the contents are being read, or when they can't be, a path field stands in, so a restore by
/// path never waits. The agent runs the restore; this window shows its progress, Cancel and how it ended
/// (`RestoreFilesModel`), and it carries on with the window closed.
///
/// Under a disclosure, the plan's restic commands, as the recovery kit's "Restore without Restorey" has them, with a
/// copy button each. Passwords and keys show as dots; "Show Passwords and Keys" keeps them shown and holding Option
/// shows them while held (`OptionKeyMonitor`), after Touch ID or the login password once per opening. Until the list
/// of backups is here, and when it can't be had, the commands restore the latest backup, as the kit's do.
struct RestoreFilesView: View {
    let model: RestoreFilesModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.plans.isEmpty {
                Text(model.statusKnown ? "No plan has finished setup yet, so there’s nothing to restore." : "Waiting for Restorey’s background process…")
                    .foregroundStyle(.secondary)
            } else {
                if model.plans.count > 1 || model.plan == nil {
                    Picker("Plan", selection: Binding(get: { model.planID }, set: { model.planID = $0 })) {
                        ForEach(model.plans) { Text($0.name).tag($0.id) }
                    }
                    .fixedSize()
                }
                if model.plan != nil {
                    backups
                    restore
                    DisclosureGroup("Show restic Commands", isExpanded: Binding(
                        get: { model.commandsShown }, set: { model.commandsShown = $0 })
                    ) {
                        VStack(alignment: .leading, spacing: 12) { commands }.padding(.top, 8)
                    }
                } else {
                    Text("Pick a plan.").foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
        // Wide enough for three columns of the browser.
        .frame(width: 760, alignment: .topLeading)
        .frame(minHeight: 240, alignment: .topLeading)
        // Again whenever the plan shown changes, and once a plan is known (the status can arrive after the window).
        .task(id: SnapshotRequest(planID: model.planID, known: model.plan != nil)) { await model.loadSnapshots() }
        // The chosen backup's contents, read again whenever another plan or backup is chosen. Keyed on both: two plans on
        // one repository can have the same backup chosen, and a new plan starts a new browser that must be asked again.
        .task(id: ContentsRequest(planID: model.planID, snapshotID: model.snapshots.selectedID)) {
            await model.loadContents()
        }
        .background(OptionKeyMonitor(
            onChange: { model.optionChanged($0) }, onResignKey: { model.resignedKey() }, onBecomeKey: { model.becameKey() }))
    }

    @ViewBuilder private var commands: some View {
        Text("restic restores this plan’s files from Terminal, with or without Restorey: install restic (restic.net), then paste these in order. The recovery kit has the same commands.")
            .fixedSize(horizontal: false, vertical: true)
        ForEach(model.commands) { command in
            VStack(alignment: .leading, spacing: 4) {
                Text(command.title).font(.callout).foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 8) {
                    Text(model.revealed ? command.revealedDisplayText : command.text)
                        .font(.system(.callout, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                    Button(model.copied == command.title ? "Copied" : "Copy") { let title = command.title; Task { await model.copy(title) } }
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
    }

    /// What to restore from the backup chosen, then the restore's progress or how the last one ended.
    @ViewBuilder private var restore: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What to restore").font(.callout).foregroundStyle(.secondary)
            if model.snapshots.chosenEntry != nil {
                switch model.browser.contents {
                case .notAsked:
                    // For the moment between choosing a plan and its backup being asked about.
                    EmptyView()
                case .ready:
                    RestoreBrowserView(model: model)
                case .reading:
                    reading
                case .unavailable:
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        SeverityText(model.browser.unavailableText ?? "", severity: .warning)
                        Spacer()
                        Button("Try Again") { model.retryContents() }
                    }
                }
            }
            if model.showsPathField { pathField }
            if let problem = model.formProblem { SeverityText(problem, severity: .warning) }
        }

        if let text = model.progressText {
            VStack(alignment: .leading, spacing: 4) {
                if let fraction = model.progressFraction {
                    ProgressView(value: fraction).accessibilityLabel("Restore progress")
                } else {
                    ProgressView().progressViewStyle(.linear).accessibilityLabel("Restore progress")
                }
                Text(text).explanatoryNote().monospacedDigit()
            }
        } else if let ending = model.ending {
            lastRestore(ending)
        }
        if let problem = model.restoreProblem { SeverityText(problem) }

        HStack(spacing: 8) {
            Text("Goes into a new folder in Downloads. Nothing on this Mac is replaced, and it carries on if you close this window.")
                .explanatoryNote()
            Spacer()
            if model.restoreState != nil {
                Button("Cancel Restore") { Task { await model.cancelRestore() } }.disabled(model.askingAgent)
            } else {
                Button("Restore to Downloads") { Task { await model.restore() } }
                    // Return belongs to the browser while it shows (it goes into a folder), so it can't start a
                    // restore by accident; with the path field it restores, as before.
                    .keyboardShortcut(model.showsPathField ? .defaultAction : nil)
                    .disabled(!model.canRestore)
            }
        }
    }

    /// While the chosen backup's contents are read: a bar, determinate with a percentage when the backup gave its own
    /// count (the count itself is the bar's tooltip and VoiceOver value), indeterminate with the count otherwise. Under
    /// it, while "Keep new backups ready to browse" is off, where to turn it on (owner's hand check, 9 Dec 2026).
    @ViewBuilder private var reading: some View {
        let progress = model.contentsProgress
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let fraction = progress?.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            .accessibilityLabel("Reading this backup’s contents")
            .accessibilityValue(progress?.detail ?? progress?.text ?? "")
            .help(progress?.detail ?? "")
            Text(progress?.text ?? "").explanatoryNote().monospacedDigit()
                .help(progress?.detail ?? "")
                .accessibilityHidden(true)
            if let pointer = model.settingPointer {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(pointer).explanatoryNote().fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Open Settings…") { model.openGeneralSettings() }
                        .accessibilityHint("Opens Settings at General, where Keep new backups ready to browse is")
                }
            }
        }
    }

    /// How the plan's last restore ended, with where it went and anything it couldn't bring back.
    @ViewBuilder private func lastRestore(_ ending: RestoreText.Ending) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if let severity = ending.severity {
                    SeverityText(ending.title, severity: severity)
                } else {
                    Label(ending.title, systemImage: "checkmark.circle.fill").font(.callout)
                }
                Spacer()
                if model.lastRestore?.destination != nil {
                    Button("Show in Finder") { model.showInFinder() }
                }
            }
            if let detail = ending.detail {
                Text(detail).explanatoryNote().fixedSize(horizontal: false, vertical: true)
            }
            if let failed = model.failedItems {
                List(failed.items, id: \.path) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.path).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        Text(item.message).explanatoryNote().lineLimit(2)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(item.path): \(item.message)")
                }
                .listStyle(.bordered)
                .frame(height: 120)
                if failed.more > 0 {
                    Text("And \(failed.more) more. The run’s log in History has every one.").explanatoryNote()
                }
            }
        }
    }

    /// The stand-in for the browser: a path typed or chosen.
    @ViewBuilder private var pathField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField(
                    "Path", text: Binding(get: { model.form.path }, set: { model.form.path = $0 }),
                    prompt: Text("/Users/you/Documents/A Folder"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                    .accessibilityLabel("The folder’s or file’s full path")
                Button("Choose…") { choose() }
            }
            Text("Choose it on this Mac, or type the path it had when it was backed up if it has since gone. / restores everything in the backup.")
                .explanatoryNote()
        }
        .disabled(model.restoreState != nil)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder or file to restore from the backup."
        Task { @MainActor in
            guard await panel.presentForKeyWindow() == .OK, let url = panel.url else { return }
            model.choose(url)
        }
    }

    /// "Backup to restore": the list, or the line for why there isn't one (yet).
    @ViewBuilder private var backups: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Backup to restore").font(.callout).foregroundStyle(.secondary)
            switch model.snapshots.state {
            case .fetching:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(RestoreSnapshotList.fetchingText).explanatoryNote()
                }
            case .listed:
                List(selection: Binding(
                    get: { model.snapshots.selectedID }, set: { if let id = $0 { model.select(snapshot: id) } })
                ) {
                    ForEach(model.snapshotRows) { row in
                        HStack(spacing: 12) {
                            Text(row.when).monospacedDigit().frame(width: 170, alignment: .leading)
                            Text(row.folders).lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(row.madeBy).foregroundStyle(.secondary)
                        }
                        .tag(row.id)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(row.when), \(row.folders), \(row.madeBy)")
                    }
                }
                .listStyle(.bordered)
                .alternatingRowBackgrounds()
                // About eight rows; longer lists scroll.
                .frame(height: 196)
                // The list kept from last time shows at once; the fresh one follows in a few seconds.
                if model.snapshots.refreshing {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Checking for newer backups…").explanatoryNote()
                    }
                } else if let problem = model.snapshots.refreshProblem {
                    SeverityText(problem, severity: .warning)
                }
            case .unavailable(let sentence):
                Text(sentence).explanatoryNote()
            }
        }
    }
}

/// What the list is asked for again on: the plan shown, and whether its status is here yet.
private struct SnapshotRequest: Hashable {
    var planID: UUID
    var known: Bool
}

/// What the chosen backup's contents are asked for again on: the plan shown and the backup chosen in it.
private struct ContentsRequest: Hashable {
    var planID: UUID
    var snapshotID: String?
}
