import RestoreyCore
import SwiftUI

/// "Restore Files…" (UI design §5; design of 8 Dec 2026): the plan's backups by date (`RestoreSnapshotList`), the
/// chosen one's contents in columns to tick (`RestoreBrowserView`), and a restore of what is ticked into a new folder
/// in Downloads. The browser is the only way to say what to restore (owner, 9 Dec 2026): while the contents are being
/// read Restore waits, with a line saying why, and when they can't be read the line says restic can restore the backup
/// from Terminal, with "Show restic Commands…" beside it. The agent runs the restore; this window shows its progress,
/// Cancel and how it ended (`RestoreFilesModel`), and it carries on with the window closed.
///
/// The plan's restic commands are a sheet (`RestoreCommandsSheet`; owner's hand check of build 860), opened from a
/// backup's context menu or VoiceOver action, which chooses that backup, or from the button by the line above.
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
        .sheet(isPresented: Binding(get: { model.commandsShown }, set: { model.commandsShown = $0 })) {
            RestoreCommandsSheet(model: model)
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
                        SeverityText(model.browser.contents.unavailableSentence ?? "", severity: .warning)
                        Spacer()
                        Button("Try Again") { model.retryContents() }
                    }
                }
            }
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

        // Why Restore can't be pressed yet, by it: the contents are being read, or can't be (then the way to the
        // restic commands, which restore the backup chosen).
        if let note = model.restoreNote {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(note).explanatoryNote().fixedSize(horizontal: false, vertical: true)
                if model.browser.restoreNoteOffersCommands {
                    Spacer(minLength: 0)
                    Button(RestoreBrowser.showCommandsTitle) { model.commandsShown = true }
                }
            }
        }
        HStack(spacing: 8) {
            Text("Goes into a new folder in Downloads. Nothing on this Mac is replaced, and it carries on if you close this window.")
                .explanatoryNote()
            Spacer()
            if model.restoreState != nil {
                Button("Cancel Restore") { Task { await model.cancelRestore() } }.disabled(model.askingAgent)
            } else {
                // No Return shortcut: Restore can be pressed only while the browser shows, and Return belongs to the
                // browser there (it goes into a folder), so it can't start a restore by accident.
                Button("Restore to Downloads") { Task { await model.restore() } }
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
                        // The context menu's command for VoiceOver's Actions: a row offers no menu of its own to
                        // VoiceOver (only the list does), checked in the accessibility tree.
                        .accessibilityAction(named: "Show restic Commands") { model.showCommands(for: row.id) }
                    }
                }
                // The backup right-clicked, whether chosen or not (`forSelectionType` hands over the row clicked).
                .contextMenu(forSelectionType: String.self) { ids in
                    if let id = ids.first, ids.count == 1 {
                        Button(RestoreBrowser.showCommandsTitle) { model.showCommands(for: id) }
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
