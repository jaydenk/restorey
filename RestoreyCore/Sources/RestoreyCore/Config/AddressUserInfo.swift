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

    static func hiding(in address: String, as form: Form) -> String {
        guard let scheme = address.range(of: "://") else { return address }
        let rest = address[scheme.upperBound...]
        guard let at = rest.lastIndex(of: "@") else { return address }
        let start = String(address[..<scheme.upperBound])
        switch form {
        case .masked:
            let userOnly = !rest[..<at].contains { ":/?#".contains($0) }
            return start + (userOnly ? "<user>" : "<user>:<password>") + String(rest[at...])
        case .removed:
            return start + String(rest[rest.index(after: at)...])
        }
    }
}
