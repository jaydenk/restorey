import Foundation
import Testing

@testable import RestoreyCore

/// Text a person pastes into a terminal never holds a control character (general category Cc) or a line or paragraph
/// separator: a terminal's line editor reads them as keystrokes, even inside quotes. Decided by Unicode scalar.
@Suite struct PasteSafetyTests {
    static let unsafe: [Unicode.Scalar] =
        (0x00...0x1F).map { Unicode.Scalar($0)! } + [Unicode.Scalar(0x7F)!]
        + (0x80...0x9F).map { Unicode.Scalar($0)! } + ["\u{2028}", "\u{2029}"]

    @Test func everyControlCharacterAndBothSeparatorsAreUnsafe() {
        #expect(Self.unsafe.count == 32 + 1 + 32 + 2)
        for scalar in Self.unsafe {
            #expect(PasteSafety.isUnsafe(scalar), "U+\(String(scalar.value, radix: 16, uppercase: true))")
            #expect(PasteSafety.unsafeScalar(in: "a\(Character(scalar))b") == scalar)
        }
    }

    @Test func ordinaryTextEmojiMarksAndBidirectionalMarksAreNotRefusedByThisRule() {
        for text in [
            "", "/Users/me/Documents", "Jayden’s Mac", "a b'c\"d$`!", "é", "e\u{301}", "👩‍💻", "🇦🇺", "日本語",
            "\u{200E}left-to-right mark", "\u{202E}override", "\u{200B}zero width", "\u{FEFF}", "\u{FFFD}", "ESC[201~",
        ] {
            #expect(PasteSafety.unsafeScalar(in: text) == nil, "\(text.debugDescription)")
        }
    }

    /// By scalar: a line break followed by a combining mark is one `Character`, `"\r\n"` is another; both are found.
    @Test func itLooksAtScalarsNotCharacters() {
        #expect(PasteSafety.unsafeScalar(in: "a\n\u{301}b") == "\n")
        #expect(PasteSafety.unsafeScalar(in: "a\r\nb") == "\r")
        #expect(PasteSafety.unsafeScalar(in: "x\u{1B}[201~") == "\u{1B}")
    }

    /// Shown with each unsafe scalar as U+FFFD, so a sentence naming the value is itself safe to show and to log.
    @Test func theShownFormReplacesEachUnsafeScalar() {
        func scalars(_ s: String) -> [Unicode.Scalar] { Array(s.unicodeScalars) }
        #expect(scalars(PasteSafety.shown("x\u{15}touch y\n")) == scalars("x\u{FFFD}touch y\u{FFFD}"))
        #expect(scalars(PasteSafety.shown("a\r\n\u{301}b")) == scalars("a\u{FFFD}\u{FFFD}\u{301}b"))
        #expect(PasteSafety.shown("plain é 👩‍💻") == "plain é 👩‍💻")
        let everything = String(String.UnicodeScalarView(Self.unsafe))
        #expect(PasteSafety.unsafeScalar(in: PasteSafety.shown(everything)) == nil)
    }
}
