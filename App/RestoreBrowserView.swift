import RestoreyCore
import SwiftUI

/// The chosen backup's contents in the Restore Files window (design of 8 Dec 2026, "The window"): a search field, "Show
/// hidden items" and what is ticked, then the folders in AppKit's column browser (`RestoreColumnsView`), or the
/// search's results while there is text to search for.
///
/// The columns are the system's (owner's hand check, 9 Dec 2026): up and down arrows within a column, right arrow (or
/// Return) into the folder chosen, left arrow back to its parent's column, type-to-select, Space ticks the row chosen,
/// and a click on a tick box ticks without choosing. In search results, Return or a double-click shows the result in
/// the columns, and Space ticks it.
struct RestoreBrowserView: View {
    let model: RestoreFilesModel
    /// The search result chosen, for Space and Return. Choosing one doesn't leave the results.
    @State private var chosenResult: BackupTree.Node?

    static let height: CGFloat = 280

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                TextField(
                    "Search this backup", text: Binding(get: { model.searchText }, set: { model.searchText = $0 }),
                    prompt: Text("Search this backup"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 260)
                    .accessibilityLabel("Search this backup by name")
                // While a search runs; the space stays so the row doesn't shift.
                ProgressView().controlSize(.small)
                    .opacity(model.searching ? 1 : 0)
                    .accessibilityLabel("Searching")
                    .accessibilityHidden(!model.searching)
                Toggle("Show hidden items", isOn: Binding(get: { model.showsHidden }, set: { model.showsHidden = $0 }))
                    .toggleStyle(.checkbox)
                    .help("Items whose names begin with a dot, which Finder hides")
                Spacer()
                Text(model.browser.summary).foregroundStyle(.secondary).monospacedDigit()
            }
            if model.browser.isSearching {
                results
            } else {
                columns
            }
            if let hidden = model.browser.hiddenNote { Text(hidden).explanatoryNote() }
            if let dropped = model.browser.droppedText { SeverityText(dropped, severity: .warning) }
        }
    }

    // MARK: Columns

    private var columns: some View {
        RestoreColumnsView(
            model: model, columns: model.browser.columns, chosenFile: model.browser.chosenFile,
            tickChange: model.browser.tickChange, showsHidden: model.browser.showsHidden)
            .frame(height: Self.height)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(nsColor: .separatorColor)))
    }

    // MARK: Search results

    private var results: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let found = model.browser.searchResults {
                if found.isEmpty {
                    Text("Nothing in this backup has a name with that in it.").explanatoryNote()
                        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .center)
                } else {
                    List(selection: $chosenResult) {
                        ForEach(found, id: \.self) { node in
                            BrowserRow(row: model.browser.searchRow(node, format: model.rowFormat)) {
                                model.toggle(node)
                            }
                            .tag(node)
                        }
                    }
                    .listStyle(.bordered)
                    .alternatingRowBackgrounds()
                    .frame(height: Self.height)
                    // Double-click or Return shows the result in the columns; the context menu says so too.
                    .contextMenu(forSelectionType: BackupTree.Node.self) { nodes in
                        if let node = nodes.first, nodes.count == 1 {
                            Button("Show in Folder") { model.reveal(node) }
                        }
                    } primaryAction: { nodes in
                        if let node = nodes.first { model.reveal(node) }
                    }
                    .onKeyPress(.space) {
                        guard let node = chosenResult else { return .ignored }
                        model.toggle(node)
                        return .handled
                    }
                    .onKeyPress(.return) {
                        guard let node = chosenResult else { return .ignored }
                        model.reveal(node)
                        return .handled
                    }
                }
                if let capped = model.browser.searchCappedText { Text(capped).explanatoryNote() }
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Searching…").explanatoryNote()
                }
                .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .center)
            }
        }
    }

}

/// One search result: its tick box (none for a name that can't be ticked by itself, which says why), an icon for its
/// kind, its name (dimmed when hidden), its folder, and a file's size and date. VoiceOver reads it as one element.
private struct BrowserRow: View {
    let row: RestoreBrowser.Row
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if row.canTick {
                TickBox(state: row.tick, action: toggle)
            } else {
                // No box: the space stays so names line up.
                Color.clear.frame(width: 16, height: 16)
            }
            Image(systemName: Self.symbol(row.kind))
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .opacity(row.isHidden ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 1) {
                // Dimmed when hidden, as Finder dims hidden items.
                Text(row.name).lineLimit(1).truncationMode(.middle)
                    .opacity(row.isHidden ? 0.5 : 1)
                if let folder = row.folder {
                    Text(folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer(minLength: 4)
            if let size = row.size {
                Text(size).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                if let modified = row.modified {
                    Text(modified).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .help(row.help ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint(row.help ?? "")
        .accessibilityActions {
            if row.canTick {
                Button(row.tick == .ticked ? "Untick" : "Tick", action: toggle)
            }
        }
    }

    private static func symbol(_ kind: IndexEntry.Kind) -> String {
        switch kind {
        case .folder: "folder"
        case .file: "doc"
        case .link: "link"
        case .other: "square.dashed"
        }
    }
}

/// A tick box with three states: SwiftUI's `Toggle` has no mixed state on macOS, so the box is drawn with the system's
/// square symbols, filled with the accent colour when ticked or partly ticked. The row carries the words for
/// VoiceOver.
private struct TickBox: View {
    let state: BackupTree.TickState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundStyle(state == .clear ? Color.secondary : Color.accentColor)
                .font(.body)
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.borderless)
        .accessibilityHidden(true)
    }

    private var symbol: String {
        switch state {
        case .ticked: "checkmark.square.fill"
        case .mixed: "minus.square.fill"
        case .clear: "square"
        }
    }
}
