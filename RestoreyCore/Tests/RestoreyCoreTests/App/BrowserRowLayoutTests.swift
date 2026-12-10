import CoreGraphics
import Foundation
import Testing
@testable import RestoreyCore

/// What a row of the Restore Files columns has room for beside its name (owner's report, 10 Dec 2026: a 42-character
/// name showed as "A r…df" in a column of the default width, as the size and date took most of the row). The name comes
/// first, as in Finder's columns, which show only names: the date goes when the name and both don't fit, then the size.
struct BrowserRowLayoutTests {
    /// Widths near the real ones: 13 pt system font, small monospaced digits. The space is from the name's start to the
    /// cell's trailing inset in a column of the default 230 pt (about 160 pt).
    private static let space: CGFloat = 160
    private static let sizeAndDate: CGFloat = 78   // "12.3 MB  2 Dec"
    private static let size: CGFloat = 42          // "12.3 MB"

    private func detail(name: CGFloat, space: CGFloat = space, file: Bool = true) -> BrowserRowLayout.Detail {
        BrowserRowLayout.detail(
            space: space, nameWidth: name, sizeAndDateWidth: file ? Self.sizeAndDate : nil, sizeWidth: file ? Self.size : nil)
    }

    @Test func aShortNameHasItsSizeAndDate() {
        #expect(detail(name: 60) == .sizeAndDate)
        // Exactly fitting, with the gap between them.
        #expect(detail(name: Self.space - Self.sizeAndDate - BrowserRowLayout.gap) == .sizeAndDate)
    }

    @Test func aLongerNameKeepsTheSizeAndLosesTheDate() {
        #expect(detail(name: Self.space - Self.sizeAndDate - BrowserRowLayout.gap + 0.5) == .size)
        #expect(detail(name: Self.space - Self.size - BrowserRowLayout.gap) == .size)
    }

    /// The 42-character name of the report (about 260 pt) and a 200-character one: the whole row is the name's,
    /// middle-truncated by the cell.
    @Test func aNameThatDoesNotFitWithTheSizeHasTheRowToItself() {
        #expect(detail(name: Self.space - Self.size - BrowserRowLayout.gap + 0.5) == .none)
        #expect(detail(name: 260) == .none)
        #expect(detail(name: 1_250) == .none)
    }

    /// A column dragged wider gives the details back.
    @Test func aWiderColumnShowsThemAgain() {
        #expect(detail(name: 260, space: 400) == .sizeAndDate)
        #expect(detail(name: 260, space: 310) == .size)
    }

    /// Folders, links and other entries have no size or date.
    @Test func anythingButAFileHasNoDetail() {
        #expect(detail(name: 10, file: false) == .none)
        #expect(BrowserRowLayout.detail(space: 500, nameWidth: 10, sizeAndDateWidth: nil, sizeWidth: 40) == .none)
    }

    /// A narrow or empty space never shows a detail and never fails.
    @Test func noRoomIsNoDetail() {
        #expect(detail(name: 0, space: 0) == .none)
        #expect(detail(name: 10, space: -20) == .none)
    }
}
