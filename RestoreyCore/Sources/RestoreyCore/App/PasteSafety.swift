import Foundation

/// Whether text is safe for a person to paste into a terminal. A terminal's line editor reads a control character as
/// a keystroke even inside quotes: in macOS's bash 3.2 and sh, which have no bracketed paste, U+0015 discards the line
/// typed so far and a line break then runs what follows; a Tab triggers completion; in zsh, whose paste is bracketed,
/// `ESC[201~` ends the paste early and the rest is typed keys. No quoting every shell reads (zsh, bash, sh and fish)
/// makes such a character inert, so text holding one is never offered for pasting: Copy as restic Command refuses
/// (`ResticCommandText`), and a restore command says it can't be pasted (`RestoreCommands.Command.pasteProblem`).
///
/// Unsafe: every Unicode control character (general category Cc: U+0000–U+001F, U+007F, U+0080–U+009F) and the line
/// and paragraph separators (U+2028, U+2029), which terminals and editors may treat as line breaks. Decided by Unicode
/// scalar, never by `Character`: `"\r\n"` is one `Character` (UAX #29 GB3), which a check of single-scalar
/// Characters misses. (Every other control breaks a cluster on both sides, GB4 and GB5.)
public enum PasteSafety {
    public static func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control || scalar == "\u{2028}" || scalar == "\u{2029}"
    }

    /// The first unsafe scalar in `text`, or nil when it is safe to paste.
    public static func unsafeScalar(in text: String) -> Unicode.Scalar? {
        text.unicodeScalars.first(where: isUnsafe)
    }

    /// `text` with each unsafe scalar replaced by U+FFFD (the replacement character), to show or log a value that
    /// isn't safe to paste.
    public static func shown(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars { out.append(isUnsafe(scalar) ? "\u{FFFD}" : scalar) }
        return String(out)
    }
}
