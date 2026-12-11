import AppKit
import RestoreyCore
import SwiftUI
import UniformTypeIdentifiers

/// The chosen backup's folders in columns, as AppKit's own column browser (`NSBrowser`) shows them (owner's hand check,
/// 9 Dec 2026: the hand-built columns weren't the system's, and scrolled sideways for ever). So the look, the sideways
/// scrolling, column resizing, type-to-select and the arrow keys are the system's.
///
/// `RestoreBrowser` stays the one source of truth: the browser reads rows and tick states from it through the
/// item-based delegate methods (`browser(_:numberOfChildrenOfItem:)`, `browser(_:child:ofItem:)`, `isLeafItem`,
/// `objectValueForItem`, `rootItem(for:)`) and sends back what is opened (its action, also sent for the arrow keys) and
/// ticked. Nothing walks the tree: a folder's entries are asked for only when its column shows, and their items are
/// kept only while it shows.
///
/// NSBrowser's rows are cells, not views (`NSBrowserCell`; the item-based columns are private), so each row is drawn by
/// `RestoreBrowserCell`: a three-state tick box (a system checkbox cell), the system's icon for its kind, the name, and
/// a file's size and date when the name has room for them (`BrowserRowLayout`). A click on the box ticks without
/// choosing the row (`TickingBrowser`); Space ticks the row chosen and Return goes into it as the right arrow does (a key
/// monitor while the browser has the keys).
struct RestoreColumnsView: NSViewRepresentable {
    let model: RestoreFilesModel
    /// What the columns follow, passed so SwiftUI asks for an update whenever one changes.
    let columns: [BackupTree.Node]
    let chosenFile: BackupTree.Node?
    let tickChange: RestoreBrowser.TickChange
    let showsHidden: Bool

    func makeCoordinator() -> RestoreColumnsCoordinator { RestoreColumnsCoordinator(model: model) }

    func makeNSView(context: Context) -> TickingBrowser {
        let browser = TickingBrowser()
        browser.setCellClass(RestoreBrowserCell.self)
        browser.delegate = context.coordinator
        browser.target = context.coordinator
        browser.action = #selector(RestoreColumnsCoordinator.browserChose(_:))
        // The arrow keys move the choice and send the action, so the model follows the keys as it follows clicks.
        browser.sendsActionOnArrowKeys = true
        browser.allowsMultipleSelection = false
        browser.allowsBranchSelection = true
        browser.allowsEmptySelection = true
        browser.allowsTypeSelect = true
        browser.isTitled = false
        browser.separatesColumns = true
        browser.hasHorizontalScroller = true
        browser.autohidesScroller = true
        // Finder's: columns keep their width as the window grows, and the user can drag them wider or narrower.
        browser.columnResizingType = .userColumnResizing
        browser.minColumnWidth = 160
        browser.setDefaultColumnWidth(230)
        // Room for the 16 pt box and icon (the default is 17).
        browser.rowHeight = 20
        browser.backgroundColor = .controlBackgroundColor
        context.coordinator.attach(browser)
        return browser
    }

    func updateNSView(_ browser: TickingBrowser, context: Context) {
        context.coordinator.model = model
        context.coordinator.sync()
    }

    static func dismantleNSView(_ browser: TickingBrowser, coordinator: RestoreColumnsCoordinator) {
        coordinator.detach()
    }
}

/// One entry, as the item-based browser needs it: an object, the same one each time it is asked for while its column
/// shows (`RestoreColumnsCoordinator.items(in:)`).
final class BrowserItem: NSObject {
    let node: BackupTree.Node

    init(_ node: BackupTree.Node) {
        self.node = node
    }
}

/// The browser's delegate, target and tooltip owner: reads `RestoreBrowser` for every row and tells it what was opened
/// and ticked, then brings the browser in line with it (`sync`).
@MainActor
final class RestoreColumnsCoordinator: NSObject, NSBrowserDelegate, NSViewToolTipOwner {
    var model: RestoreFilesModel
    private weak var browser: TickingBrowser?
    private let root = BrowserItem(BackupTree.root)
    /// Each shown folder's entries as items, made when its column first asks and dropped once it no longer shows: a
    /// folder can hold 10,000 entries, the tree 1.4 million.
    private var items: [BackupTree.Node: [BrowserItem]] = [:]
    /// The tick change the rows were last drawn for, and whether hidden items were shown.
    private var drawnTicks = 0
    private var drawnShowsHidden = true
    private var keyMonitor: Any?
    /// The system's icons by file type, asked for once each: never by touching a file, since these aren't on disk.
    private var icons: [String: NSImage] = [:]

    init(model: RestoreFilesModel) {
        self.model = model
    }

    func attach(_ browser: TickingBrowser) {
        self.browser = browser
        drawnTicks = model.browser.tickChange.count
        drawnShowsHidden = model.browser.showsHidden
        browser.tickBoxAt = { [weak self] row, column in self?.canTick(row: row, column: column) ?? false }
        browser.tick = { [weak self] row, column in self?.tick(row: row, column: column) }
        browser.toolTipOwner = self
        browser.loadColumnZero()
        sync()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.key(event) ?? event
        }
    }

    func detach() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        browser = nil
        items = [:]
    }

    private var state: RestoreBrowser { model.browser }

    private func node(_ item: Any?) -> BackupTree.Node {
        (item as? BrowserItem)?.node ?? BackupTree.root
    }

    func items(in folder: BackupTree.Node) -> [BrowserItem] {
        if let made = items[folder] { return made }
        let made = state.visibleChildren(of: folder).map(BrowserItem.init)
        items[folder] = made
        return made
    }

    /// The entry at a row of a column, as the browser shows it.
    private func entry(row: Int, column: Int) -> BackupTree.Node? {
        guard let browser else { return nil }
        let shown = items(in: node(browser.parentForItems(inColumn: column)))
        return shown.indices.contains(row) ? shown[row].node : nil
    }

    // MARK: The browser's data (item-based delegate methods)

    func rootItem(for browser: NSBrowser) -> Any? { root }

    func browser(_ browser: NSBrowser, numberOfChildrenOfItem item: Any?) -> Int {
        items(in: node(item)).count
    }

    func browser(_ browser: NSBrowser, child index: Int, ofItem item: Any?) -> Any {
        items(in: node(item))[index]
    }

    func browser(_ browser: NSBrowser, isLeafItem item: Any?) -> Bool {
        guard let tree = state.tree else { return true }
        return !tree.isFolder(node(item))
    }

    /// The name: what the cell's string is, so type-to-select matches names.
    func browser(_ browser: NSBrowser, objectValueForItem item: Any?) -> Any? {
        state.row(node(item), format: model.rowFormat).name
    }

    func browser(_ sender: NSBrowser, willDisplayCell cell: Any, atRow row: Int, column: Int) {
        guard let cell = cell as? RestoreBrowserCell, let node = entry(row: row, column: column) else { return }
        let shown = state.row(node, format: model.rowFormat)
        cell.representedObject = RestoreBrowserCell.Content(row: shown, icon: icon(for: shown))
        cell.isLeaf = shown.kind != .folder
        // VoiceOver: name, kind, size, hidden, tick state (`Row.accessibilityLabel`), why there is no box, and an action
        // to tick (NSCell's NSAccessibility properties; whether the private columns pass them on is unseen).
        cell.setAccessibilityLabel(shown.accessibilityLabel)
        cell.setAccessibilityHelp(shown.help)
        cell.setAccessibilityCustomActions(shown.canTick ? [
            NSAccessibilityCustomAction(name: shown.tick == .ticked ? "Untick" : "Tick") { [weak self] in
                self?.toggle(node)
                return true
            },
        ] : [])
    }

    /// A row with a tooltip of its own (a file's name, size and date; "Hidden item"; why there is no box) shows that
    /// rather than the expanded name.
    func browser(_ browser: NSBrowser, shouldShowCellExpansionForRow row: Int, column: Int) -> Bool {
        guard let node = entry(row: row, column: column) else { return true }
        return state.row(node, format: model.rowFormat).columnsToolTip == nil
    }

    private func icon(for row: RestoreBrowser.Row) -> NSImage {
        let type: UTType
        let key: String
        switch row.kind {
        case .folder: (type, key) = (.folder, "/folder")
        case .link: (type, key) = (.symbolicLink, "/link")
        case .other: (type, key) = (.item, "/item")
        case .file:
            let ext = (row.name as NSString).pathExtension.lowercased()
            (type, key) = (UTType(filenameExtension: ext) ?? .data, ext)
        }
        if let icon = icons[key] { return icon }
        let icon = NSWorkspace.shared.icon(for: type)
        icons[key] = icon
        return icon
    }

    // MARK: What the browser sends back

    /// A click, or an arrow key, chose a row: a folder opens in the next column (the browser has already shown it),
    /// a file is chosen in its folder's.
    @objc func browserChose(_ sender: NSBrowser) {
        if let path = sender.selectionIndexPath, path.count > 0, let item = sender.item(at: path) as? BrowserItem {
            model.open(item.node)
        } else {
            model.open(BackupTree.root)
        }
        sync()
    }

    private func canTick(row: Int, column: Int) -> Bool {
        guard let node = entry(row: row, column: column) else { return false }
        return state.row(node, format: model.rowFormat).canTick
    }

    private func tick(row: Int, column: Int) {
        guard let node = entry(row: row, column: column) else { return }
        toggle(node)
    }

    private func toggle(_ node: BackupTree.Node) {
        model.toggle(node)
        sync()
    }

    /// Space ticks the row chosen (Finder's Space is Quick Look, whatever was typed before it); Return goes into the
    /// folder chosen, by handing the browser a right arrow in its place (a local monitor may return another event).
    /// Only while the browser has the keys, with no modifier held.
    private func key(_ event: NSEvent) -> NSEvent? {
        guard let browser, let window = browser.window, event.window === window,
            let responder = window.firstResponder as? NSView, responder.isDescendant(of: browser)
        else { return event }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        guard modifiers.isEmpty else { return event }
        switch event.keyCode {
        case 49:
            if let path = browser.selectionIndexPath, path.count > 0, let item = browser.item(at: path) as? BrowserItem {
                toggle(item.node)
            }
            return nil
        case 36, 76:
            let right = String(Character(Unicode.Scalar(UInt16(NSRightArrowFunctionKey))!))
            return NSEvent.keyEvent(
                with: .keyDown, location: event.locationInWindow, modifierFlags: [.numericPad, .function],
                timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil, characters: right,
                charactersIgnoringModifiers: right, isARepeat: event.isARepeat, keyCode: 124) ?? event
        default:
            return event
        }
    }

    // MARK: Following the model

    /// Brings the browser in line with `RestoreBrowser`: hidden items shown or not (the columns' entries change, so
    /// they load again), the place open (a search result revealed, the place carried from another backup), and, after
    /// a tick, only the rows whose box may have changed (`RestoreBrowser.redraws(after:)`): never the whole browser,
    /// which would lose the choice and the scroll position.
    func sync() {
        guard let browser, state.tree != nil else { return }
        if state.showsHidden != drawnShowsHidden {
            drawnShowsHidden = state.showsHidden
            items = [:]
            browser.loadColumnZero()
        }
        let wanted = wantedPath()
        let current = browser.selectionIndexPath ?? IndexPath()
        if current != wanted {
            browser.selectionIndexPath = wanted.isEmpty ? nil : wanted
            browser.scrollColumnToVisible(browser.lastColumn)
            for (column, row) in wanted.enumerated() { browser.scrollRowToVisible(row, inColumn: column) }
        }
        redrawTicks(browser)
        dropHiddenColumns(browser)
    }

    /// The rows to choose, column by column: each open folder below the top, then the file chosen.
    private func wantedPath() -> IndexPath {
        let columns = state.columns
        let chain = Array(columns.dropFirst()) + [state.chosenFile].compactMap { $0 }
        var rows: [Int] = []
        for (depth, node) in chain.enumerated() {
            guard columns.indices.contains(depth),
                let row = items(in: columns[depth]).firstIndex(where: { $0.node == node })
            else { break }
            rows.append(row)
        }
        return IndexPath(indexes: rows)
    }

    private func redrawTicks(_ browser: NSBrowser) {
        let change = state.tickChange
        guard change.count != drawnTicks else { return }
        let redraws: [Int: RestoreBrowser.Redraw]
        if change.count == drawnTicks + 1, let top = change.top {
            redraws = state.redraws(after: top)
        } else {
            // More than one change since the last draw (or none known): every shown row of every column.
            redraws = Dictionary(uniqueKeysWithValues: state.columns.indices.map { ($0, .all) })
        }
        drawnTicks = change.count
        for (column, redraw) in redraws where column <= browser.lastColumn {
            let folder = state.columns[column]
            // Only a column showing the folder the model says it does.
            guard node(browser.parentForItems(inColumn: column)) == folder else { continue }
            let rows: IndexSet
            switch redraw {
            case .all: rows = IndexSet(integersIn: 0..<items(in: folder).count)
            case .row(let row): rows = IndexSet(integer: row)
            }
            // Only the rows on screen are asked for again and redrawn (NSBrowser's documentation).
            browser.reloadData(forRowIndexes: rows, inColumn: column)
        }
    }

    /// Items are kept only for folders a column shows, the model's and the browser's (the browser doesn't hold them).
    private func dropHiddenColumns(_ browser: NSBrowser) {
        var shown = Set(state.columns)
        if browser.lastColumn >= 0 {
            for column in 0...browser.lastColumn { shown.insert(node(browser.parentForItems(inColumn: column))) }
        }
        items = items.filter { shown.contains($0.key) }
    }

    // MARK: Tooltips

    /// A file's name, size and date, which the row may shorten or leave out (`BrowserRowLayout`), "Hidden item", and why
    /// a row has no tick box (`Row.columnsToolTip`), for the row under the pointer.
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?)
        -> String
    {
        guard let browser else { return "" }
        var row = -1
        var column = -1
        guard browser.getRow(&row, column: &column, for: point), row >= 0, column >= 0,
            let node = entry(row: row, column: column)
        else { return "" }
        return state.row(node, format: model.rowFormat).columnsToolTip ?? ""
    }
}

/// NSBrowser, with a click on a row's tick box kept for the box: it ticks without choosing the row or opening the
/// folder. The columns are the browser's private subviews, so the browser claims the click in `hitTest(_:)` (which
/// AppKit asks, superview first, to find the view a click goes to) only when it lands on a box, and handles it in
/// `mouseDown(with:)`; every other click goes to the columns as usual.
final class TickingBrowser: NSBrowser {
    var tickBoxAt: ((_ row: Int, _ column: Int) -> Bool)?
    var tick: ((_ row: Int, _ column: Int) -> Void)?
    weak var toolTipOwner: (AnyObject & NSViewToolTipOwner)? {
        didSet { resetToolTip() }
    }

    /// The row and column whose box is at `point` (in the browser's coordinates), when it has one. The box is where the
    /// cell drew it (`TickBoxLayout`, from the frame the cell is drawn in), not measured from the row's edge.
    private func tickBox(at point: NSPoint) -> (row: Int, column: Int)? {
        var row = -1
        var column = -1
        guard getRow(&row, column: &column, for: point), row >= 0, column >= 0,
            let cell = cellFrame(at: point, row: row),
            TickBoxLayout.clickArea(inCellFrame: cell).contains(point),
            tickBoxAt?(row, column) == true
        else { return nil }
        return (row, column)
    }

    /// The frame the cell of `row` under `point` is drawn in, in the browser's coordinates: the frame the column's
    /// table gives it (`NSTableView.frameOfCell(atColumn:row:)`). Not `frame(ofRow:inColumn:)`, which is the whole row:
    /// on macOS 27 each column is an inset-style table (a private `NSTableView` subclass) that draws the cell 16 pt in
    /// from the row's leading edge and the system's arrow beside it, so a box measured from the row's edge was 16 pt to
    /// the left of the box drawn, and a click on the drawn box chose the row (owner's hand check of build 860). The
    /// table is the one AppKit's own hit test finds under the point, the view the click would otherwise go to.
    private func cellFrame(at point: NSPoint, row: Int) -> NSRect? {
        guard let superview else { return nil }
        var view = super.hitTest(convert(point, to: superview))
        while let found = view, !(found is NSTableView) {
            view = found === self ? nil : found.superview
        }
        guard let table = view as? NSTableView else { return nil }
        let inTable = table.convert(point, from: self)
        let column = table.column(at: inTable)
        guard column >= 0, table.row(at: inTable) == row else { return nil }
        return convert(table.frameOfCell(atColumn: column, row: row), from: table)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let superview, tickBox(at: convert(point, from: superview)) != nil { return self }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        if let box = tickBox(at: convert(event.locationInWindow, from: nil)) {
            tick?(box.row, box.column)
            return
        }
        super.mouseDown(with: event)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resetToolTip()
    }

    /// One tooltip area over the whole browser; its owner says what the row under the pointer has.
    private func resetToolTip() {
        removeAllToolTips()
        if let toolTipOwner { addToolTip(bounds, owner: toolTipOwner, userData: nil) }
    }
}

/// One row of the columns: a three-state tick box (none for a name that can't be ticked by itself), the system's icon
/// for its kind, its name (dimmed when hidden, as Finder dims hidden items, and truncated in the middle), and a file's
/// size and date when the name fits in full beside them (`BrowserRowLayout`; the tooltip has them all). A folder's
/// arrow is the system's, drawn by the column beside the cell. What it draws is its `representedObject` (`Content`),
/// which NSCell's own copying keeps: a Swift stored property on an NSCell subclass isn't safely copied when the browser
/// copies its cells.
final class RestoreBrowserCell: NSBrowserCell {
    final class Content: NSObject {
        let row: RestoreBrowser.Row
        let icon: NSImage

        init(row: RestoreBrowser.Row, icon: NSImage) {
            self.row = row
            self.icon = icon
        }
    }

    private static let inset = TickBoxLayout.inset
    private static let box = TickBoxLayout.size

    /// The system's checkbox, drawn into each row: three states (`NSControl.StateValue.mixed` for a folder partly
    /// ticked), in the row's selected or plain style.
    @MainActor private static let checkbox: NSButtonCell = {
        let cell = NSButtonCell()
        cell.setButtonType(.switch)
        cell.allowsMixedState = true
        cell.title = ""
        cell.imagePosition = .imageOnly
        return cell
    }()

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard let content = representedObject as? Content else {
            super.drawInterior(withFrame: cellFrame, in: controlView)
            return
        }
        let row = content.row
        let emphasized = backgroundStyle == .emphasized
        let midY = cellFrame.midY
        var x = cellFrame.minX + Self.inset
        if row.canTick {
            let checkbox = Self.checkbox
            checkbox.state = switch row.tick {
            case .ticked: .on
            case .clear: .off
            case .mixed: .mixed
            }
            checkbox.backgroundStyle = backgroundStyle
            // Where `TickingBrowser` looks for it: both from this frame (`TickBoxLayout`).
            checkbox.draw(withFrame: TickBoxLayout.box(inCellFrame: cellFrame), in: controlView)
            // Drawing leaves the cell pointing at the view it drew in, and NSCell doesn't keep that view alive
            // (`controlView` is `assign`). This one cell outlives every column, so it must not remember one: the
            // columns are thrown away when hidden items are shown or not, and the next draw crashed on the dead view
            // (owner's hand check of build 861).
            checkbox.controlView = nil
        }
        x += Self.box + TickBoxLayout.gap
        let dim: CGFloat = row.isHidden ? 0.5 : 1
        content.icon.draw(
            in: NSRect(x: x, y: midY - Self.box / 2, width: Self.box, height: Self.box), from: .zero,
            operation: .sourceOver, fraction: dim, respectFlipped: true, hints: nil)
        x += Self.box + 5

        // No arrow here: on macOS 27 the column's table draws the system's arrow for a folder itself, beside this
        // cell's frame rather than inside it, so the size and date can run to the cell's trailing edge.
        var right = cellFrame.maxX - Self.inset
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let nameColor: NSColor = emphasized ? .alternateSelectedControlTextColor : .labelColor
        let nameAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: nameColor.withAlphaComponent(nameColor.alphaComponent * dim),
            .paragraphStyle: paragraph,
        ]
        if let size = row.size {
            let color: NSColor = emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
                .foregroundColor: color.withAlphaComponent(color.alphaComponent * dim),
            ]
            func width(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> CGFloat {
                ceil((text as NSString).size(withAttributes: attributes).width)
            }
            let sizeAndDate = [size, row.modified].compactMap { $0 }.joined(separator: "  ")
            // The name first (`BrowserRowLayout`): the date, then the size, give way to it; the tooltip has them all.
            let shown: String? = switch BrowserRowLayout.detail(
                space: right - x, nameWidth: width(row.name, nameAttributes),
                sizeAndDateWidth: width(sizeAndDate, attributes), sizeWidth: width(size, attributes)) {
            case .sizeAndDate: sizeAndDate
            case .size: size
            case .none: nil
            }
            if let shown {
                let detailWidth = width(shown, attributes)
                right -= detailWidth
                draw(shown, attributes: attributes, in: NSRect(x: right, y: cellFrame.minY, width: detailWidth, height: cellFrame.height))
                right -= BrowserRowLayout.gap
            }
        }
        draw(row.name, attributes: nameAttributes, in: NSRect(x: x, y: cellFrame.minY, width: max(0, right - x), height: cellFrame.height))
    }

    /// One line of text, centred in the row's height.
    private func draw(_ text: String, attributes: [NSAttributedString.Key: Any], in rect: NSRect) {
        let height = ceil((text as NSString).size(withAttributes: attributes).height)
        let line = NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        (text as NSString).draw(with: line, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }
}
