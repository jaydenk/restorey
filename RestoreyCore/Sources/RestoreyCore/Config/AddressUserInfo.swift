import Foundation

/// User-info in an address (`scheme://user:password@host/…`), found by the one rule Copy as restic Command
/// (`ResticCommandText`) and Create Diagnostic Report (`DiagnosticReport`) share: everything after `://` up to the
/// last `@`, wherever it is. It fails closed: a password may hold an unencoded `/`, `?` or `#` (or a space), so the
/// first of those doesn't end it. An `@` in a path or query with no user-info is taken too: the address is then wrong,
/// never a secret shown. An address without `://` (`sftp:sam@host:/p`) has none.
enum AddressUserInfo {
    enum Form {
        /// `<user>:<password>@`, or `<user>@` when the user-info has no `:`, `/`, `?` or `#` and so can only be a user
        /// (a token, say): the copied command's form, which says what to put back.
        case masked
        /// Gone, with its `@`: the diagnostic report's form.
        case removed
    }

    /// By Unicode scalar, never by Swift `Character`: restic reads bytes, so `://` or an `@` with a combining mark after
    /// it (one `Character`) is still that punctuation to it, and must be to this rule too.
    static func hiding(in address: String, as form: Form) -> String {
        let scalars = Array(address.unicodeScalars)
        guard let start = indexAfterSchemeSeparator(scalars), let at = scalars[start...].lastIndex(of: "@") else {
            return address
        }
        let prefix = string(scalars[..<start])
        switch form {
        case .masked:
            let userOnly = !scalars[start..<at].contains { ":/?#".unicodeScalars.contains($0) }
            return prefix + (userOnly ? "<user>" : "<user>:<password>") + string(scalars[at...])
        case .removed:
            return prefix + string(scalars[(at + 1)...])
        }
    }

    /// The index just after the first `://`, nil when there is none.
    private static func indexAfterSchemeSeparator(_ scalars: [Unicode.Scalar]) -> Int? {
        guard scalars.count >= 3 else { return nil }
        for index in 0...(scalars.count - 3) where scalars[index] == ":" && scalars[index + 1] == "/" && scalars[index + 2] == "/" {
            return index + 3
        }
        return nil
    }

    private static func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }
}
