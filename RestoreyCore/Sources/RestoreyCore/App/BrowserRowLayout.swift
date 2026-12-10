// CoreGraphics by name, not only through Foundation, as in `TickBoxLayout.swift`: with Foundation alone the optimised
// (Release) build of the app crashed the compiler reading such a file's functions across the module boundary.
import CoreGraphics
import Foundation

/// What a row of the Restore Files columns has room for beside its name. The name comes first, as in Finder's columns,
/// which show only names: a file's size and date are drawn at the row's trailing edge only when the name fits in full
/// beside them; otherwise the date goes, then the size, and the name has the row to itself, truncated in the middle
/// (owner's report, 10 Dec 2026: a 42-character name showed as "A r…df" beside its size and date). What is left out is
/// in the row's tooltip (`RestoreBrowser.Row.columnsToolTip`).
public enum BrowserRowLayout {
    /// Between the name and what follows it.
    public static let gap: CGFloat = 6

    public enum Detail: Sendable, Equatable {
        case sizeAndDate
        case size
        case none
    }

    /// `space`: from the name's start to the cell's trailing inset. `nameWidth`: the name's full width. The widths of
    /// a file's size and date together and of its size alone; nil for anything but a file.
    public static func detail(
        space: CGFloat, nameWidth: CGFloat, sizeAndDateWidth: CGFloat?, sizeWidth: CGFloat?
    ) -> Detail {
        guard let sizeAndDateWidth, let sizeWidth else { return .none }
        if nameWidth + gap + sizeAndDateWidth <= space { return .sizeAndDate }
        if nameWidth + gap + sizeWidth <= space { return .size }
        return .none
    }
}
