import Foundation

/// User-info in an address (`scheme://user:password@host/…`), found by the one rule Copy as restic Command
/// (`ResticCommandText`) and Create Diagnostic Report (`DiagnosticReport`) share: everything after `://` up to the
/// last `@`, wherever it is. It fails closed: a password may hold an unencoded `/`, `?` or `#` (or a space), so the
/// first of those doesn't end it. An `@` in a path or query with no user-info is taken too: the address is then wrong,
/// never a secret shown. An address without `://` (`sftp:sam@host:/p`) has none.
///
/// An `rclone:` address may carry credentials another way, in rclone's connection string
/// (`rclone::sftp,host=h,user=u,pass=p:path`, `rclone:remote,pass=p:path`; rclone.org/docs, "Connection strings"), with
/// no `://` or `@`. Every parameter's value is hidden, whatever its name: any may be the secret (`pass`, `key`,
/// `token`, a URL), and a list of the secret ones would be out of date with the next rclone. A flag with no `=` has no
/// value. A value in `"` or `'` runs to its closing quote (a doubled quote is the quote itself) and so may hold `:`
/// and `,`; a quote that never closes takes the rest of the address with it.
enum AddressUserInfo {
    enum Form {
        /// `<user>:<password>@`, or `<user>@` when the user-info has no `:`, `/`, `?` or `#` and so can only be a user
        /// (a token, say): the copied command's form, which says what to put back.
        case masked
        /// Gone, with its `@`: the diagnostic report's form. A connection-string value goes and its `name=` stays.
        case removed
    }

    /// By Unicode scalar, never by Swift `Character`: restic reads bytes, so `://` or an `@` with a combining mark after
    /// it (one `Character`) is still that punctuation to it, and must be to this rule too.
    static func hiding(in address: String, as form: Form) -> String {
        let scalars = hidingConnectionStringValues(Array(address.unicodeScalars), as: form)
        guard let start = indexAfterSchemeSeparator(scalars), let at = scalars[start...].lastIndex(of: "@") else {
            return string(scalars[...])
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

    /// `rclone:<remote or :backend>,name=value,…:path` with each value hidden; any other address as it is.
    private static func hidingConnectionStringValues(_ scalars: [Unicode.Scalar], as form: Form) -> [Unicode.Scalar] {
        let scheme = Array("rclone:".unicodeScalars)
        guard scalars.starts(with: scheme) else { return scalars }
        func isEnd(_ scalar: Unicode.Scalar) -> Bool { scalar == "," || scalar == ":" }
        var index = scheme.count
        // `:backend`, a remote made on the spot.
        if index < scalars.count, scalars[index] == ":" { index += 1 }
        while index < scalars.count, !isEnd(scalars[index]) { index += 1 }
        var out = Array(scalars[..<index])
        while index < scalars.count, scalars[index] == "," {
            let nameStart = index
            index += 1
            while index < scalars.count, !isEnd(scalars[index]), scalars[index] != "=" { index += 1 }
            out += scalars[nameStart..<index]
            guard index < scalars.count, scalars[index] == "=" else { continue }
            out.append("=")
            if form == .masked { out += "<value>".unicodeScalars }
            index += 1
            if index < scalars.count, scalars[index] == "\"" || scalars[index] == "'" {
                let quote = scalars[index]
                index += 1
                var closed = false
                while index < scalars.count, !closed {
                    if scalars[index] != quote {
                        index += 1
                    } else if index + 1 < scalars.count, scalars[index + 1] == quote {
                        index += 2
                    } else {
                        index += 1
                        closed = true
                    }
                }
                // Never closed: nothing says where the value ends, so the rest goes with it.
                if !closed { return out }
            }
            // An unquoted value, or whatever follows a closing quote, up to the next parameter or the path.
            while index < scalars.count, !isEnd(scalars[index]) { index += 1 }
        }
        return out + scalars[index...]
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
