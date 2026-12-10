// CoreGraphics by name, not only through Foundation: with Foundation alone the optimised (Release) build of the app
// crashed the compiler reading this file's functions across the module boundary (CGRect seen from two modules).
import CoreGraphics
import Foundation

/// Where a row of the Restore Files columns draws its tick box, and where a click ticks it: both measured from the
/// frame the row's cell is drawn in, so a click on the box always lands in the area (owner's hand check of build 860).
///
/// Never from the whole row (`NSBrowser.frame(ofRow:inColumn:)`): on macOS 27 each column is an inset-style table that
/// draws the cell 16 pt in from the row's leading edge, so an area measured from the row stopped short of the box and
/// a click on it chose the row instead of ticking it.
public enum TickBoxLayout {
    /// From the cell's leading edge to the box.
    public static let inset: CGFloat = 4
    /// The box's width and height, and the icon's.
    public static let size: CGFloat = 16
    /// From the box to the icon.
    public static let gap: CGFloat = 4

    /// The box, centred in the row's height.
    public static func box(inCellFrame cell: CGRect) -> CGRect {
        let y = cell.origin.y + (cell.size.height - size) / 2
        return CGRect(origin: CGPoint(x: cell.origin.x + inset, y: y), size: CGSize(width: size, height: size))
    }

    /// Where a click ticks: the cell's leading inset and the box, a little wider so it is easy to hit, the row's full
    /// height. It stops before the icon, so a click on the icon or the name chooses the row as usual.
    public static func clickArea(inCellFrame cell: CGRect) -> CGRect {
        CGRect(origin: cell.origin, size: CGSize(width: inset + size + 3, height: cell.size.height))
    }
}
