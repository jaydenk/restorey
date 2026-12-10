import CoreGraphics
import Foundation
import Testing
@testable import RestoreyCore

/// Where a row of the Restore Files columns draws its tick box and where a click ticks it (owner's hand check of build
/// 860: a click on the box did nothing). Both are measured from the frame the row's cell is drawn in, never from the
/// whole row: on macOS 27 each column is an inset-style table that draws the cell 16 pt in from the row's edge.
struct TickBoxLayoutTests {
    /// Frames as the harness measured them for a file in the fourth column (browser coordinates, not flipped): the
    /// row (`NSBrowser.frame(ofRow:inColumn:)`) and the frame its cell is drawn in (`NSTableView.frameOfCell`).
    private static let row = CGRect(x: 490, y: 254, width: 229, height: 20)
    private static let cell = CGRect(x: 506, y: 254, width: 191.5, height: 20)

    @Test func theBoxSitsInsideTheCellAtTheInsetAndIsCentredInTheRow() {
        let box = TickBoxLayout.box(inCellFrame: Self.cell)
        #expect(box == CGRect(x: 510, y: 256, width: 16, height: 16))
    }

    @Test(arguments: [
        TickBoxLayoutTests.cell,
        CGRect(x: 0, y: 0, width: 200, height: 20),
        CGRect(x: -190, y: 234, width: 191.5, height: 20),
        CGRect(x: 42.5, y: 17.25, width: 150, height: 24),
    ])
    func aClickAnywhereOnTheDrawnBoxTicks(cell: CGRect) {
        let box = TickBoxLayout.box(inCellFrame: cell)
        let area = TickBoxLayout.clickArea(inCellFrame: cell)
        #expect(area.contains(box))
        #expect(area.minX == cell.minX)
        #expect(area.height == cell.height)
    }

    /// The click on the box's middle that build 860 dropped: an area measured from the row's edge stops short of it.
    @Test func theBoxsMiddleIsInTheAreaMeasuredFromTheCellNotTheRow() {
        let box = TickBoxLayout.box(inCellFrame: Self.cell)
        let middle = CGPoint(x: box.midX, y: box.midY)
        #expect(TickBoxLayout.clickArea(inCellFrame: Self.cell).contains(middle))
        #expect(!TickBoxLayout.clickArea(inCellFrame: Self.row).contains(middle))
    }

    /// The icon and the name aren't part of the box: a click there chooses the row as the browser does.
    @Test func theIconAndNameAreOutsideTheArea() {
        let area = TickBoxLayout.clickArea(inCellFrame: Self.cell)
        let icon = TickBoxLayout.box(inCellFrame: Self.cell).maxX + TickBoxLayout.gap + TickBoxLayout.size / 2
        #expect(!area.contains(CGPoint(x: icon, y: Self.cell.midY)))
        #expect(!area.contains(CGPoint(x: Self.cell.minX + 60, y: Self.cell.midY)))
    }
}
