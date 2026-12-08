import RestoreyCore
import SwiftUI

/// The chosen backup's contents in the Restore Files window (design of 8 Dec 2026, "The window"): a search field and
/// what is ticked, then Finder-style columns, or the search's results while there is text to search for.
///
/// Each column is a `List`, so only the rows on screen are made (a folder can hold 10,000 entries) and each row is
/// made from its node as it shows (`RestoreBrowser.row`); nothing here walks the tree. Choosing a row opens it: a
/// folder's contents show in the next column. Keyboard: up and down arrows move within a column, right arrow or Return
/// goes into the folder chosen, left arrow back to its parent's column, Space ticks the row chosen. In search results,
/// Return or a double-click shows the result in the columns.
struct RestoreBrowserView: View {
    let model: RestoreFilesModel
    @FocusState private var focusedColumn: Int?
    /// The search result chosen, for Space and Return. Choosing one doesn't leave the results.
    @State private var chosenResult: BackupTree.Node?

    /// Wide enough for a name with a size and date beside it; three fill the window, more scroll sideways.
    static let columnWidth: CGFloat = 240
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
                Spacer()
                Text(model.browser.summary).foregroundStyle(.secondary).monospacedDigit()
            }
            if model.browser.isSearching {
                results
            } else {
                columns
            }
            if let dropped = model.browser.droppedText { SeverityText(dropped, severity: .warning) }
        }
    }

    // MARK: Columns

    private var columns: some View {
        ScrollViewReader { scroller in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(model.browser.columns.enumerated()), id: \.element) { index, folder in
                        column(index)
                            .frame(width: Self.columnWidth)
                            .id(folder)
                        Divider()
                    }
                }
            }
            .frame(height: Self.height)
            .background(Color(nsColor: .controlBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(nsColor: .separatorColor)))
            // The deepest column in view, as Finder keeps it.
            .onChange(of: model.browser.columns) { _, columns in
                if let last = columns.last { withAnimation { scroller.scrollTo(last, anchor: .trailing) } }
            }
        }
    }

    /// The child open in a column: the next column's folder, or the file chosen in the last.
    private func chosen(in column: Int) -> BackupTree.Node? {
        let columns = model.browser.columns
        if column + 1 < columns.count { return columns[column + 1] }
        return column == columns.count - 1 ? model.browser.chosenFile : nil
    }

    private func column(_ index: Int) -> some View {
        let children = model.browser.children(inColumn: index)
        return List(selection: Binding(get: { chosen(in: index) }, set: { if let node = $0 { model.open(node) } })) {
            ForEach(children, id: \.self) { node in
                BrowserRow(row: model.browser.row(node, format: model.rowFormat), showsFolder: false) {
                    model.toggle(node)
                }
                .tag(node)
            }
        }
        .listStyle(.plain)
        .focused($focusedColumn, equals: index)
        .onMoveCommand { direction in
            switch direction {
            case .right: goInto(index)
            case .left: goBack(from: index)
            default: break
            }
        }
        .onKeyPress(.space) {
            guard let node = chosen(in: index) else { return .ignored }
            model.toggle(node)
            return .handled
        }
        .onKeyPress(.return) {
            goInto(index)
            return .handled
        }
        .accessibilityLabel(index == 0 ? "This backup" : model.browser.row(model.browser.columns[index], format: model.rowFormat).name)
    }

    /// Into the folder chosen in a column: its first entry is chosen in the next column, which takes the keys.
    private func goInto(_ index: Int) {
        guard index + 1 < model.browser.columns.count,
            let first = model.browser.children(inColumn: index + 1).first
        else { return }
        model.open(first)
        focusedColumn = index + 1
    }

    /// Back to the column before, with this column's folder chosen there and the columns after it gone.
    private func goBack(from index: Int) {
        guard index > 0 else { return }
        model.open(model.browser.columns[index])
        focusedColumn = index - 1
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
                            BrowserRow(row: model.browser.searchRow(node, format: model.rowFormat), showsFolder: true) {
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

/// One entry: its tick box (none for a name that can't be ticked by itself, which says why), an icon for its kind,
/// its name, a file's size and date, and a chevron for a folder. VoiceOver reads it as one element.
private struct BrowserRow: View {
    let row: RestoreBrowser.Row
    let showsFolder: Bool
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
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name).lineLimit(1).truncationMode(.middle)
                if showsFolder, let folder = row.folder {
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
            if row.kind == .folder, !showsFolder {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .help(row.cantTickReason ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint(row.cantTickReason ?? "")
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
