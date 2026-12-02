import Foundation
import Testing
@testable import RestoreyCore

struct FormValidationTests {
    // MARK: New repository password

    /// restic trims `RESTIC_PASSWORD_COMMAND` output, so a password with whitespace at an end can't round-trip.
    @Test(arguments: [" secret", "secret ", " secret ", "\tsecret", "secret\n", "  ", "secret\u{00A0}", "\u{2003}secret"])
    func aPasswordWithWhitespaceAtAnEndIsRefused(_ password: String) {
        #expect(FormValidation.newRepositoryPassword(password) == "A password can’t start or end with a space.")
    }

    @Test(arguments: ["secret", "two words", "correct-horse-battery-staple", "a b", "p@ss word!", "x"])
    func otherPasswordsPass(_ password: String) {
        #expect(FormValidation.newRepositoryPassword(password) == nil)
    }

    @Test func anEmptyPasswordHasNoSentenceHere() {
        #expect(FormValidation.newRepositoryPassword("") == nil)
    }

    // MARK: Bucket

    @Test(arguments: ["my-bucket", "backups.2026", "abc", "a1b2c3", String(repeating: "a", count: 63)])
    func validBucketsPass(_ bucket: String) {
        #expect(FormValidation.bucket(bucket) == nil)
    }

    @Test(arguments: ["MyBucket", "my bucket", "my-Bucket", "tab\tbucket"])
    func upperCaseAndSpacesAreRefusedWithTheBriefsSentence(_ bucket: String) {
        #expect(FormValidation.bucket(bucket) == "Bucket names are lower case, without spaces.")
    }

    @Test func spacesAroundABucketArePastingSlipsNotErrors() {
        #expect(FormValidation.bucket(" my-bucket ") == nil)
    }

    @Test func emptyAndMisshapenBucketsAreRefused() {
        #expect(FormValidation.bucket("") == "Enter the bucket name.")
        #expect(FormValidation.bucket("   ") == "Enter the bucket name.")
        #expect(FormValidation.bucket("ab") == "Bucket names are 3 to 63 characters of lower case letters, numbers, hyphens and dots.")
        #expect(FormValidation.bucket(String(repeating: "a", count: 64))
            == "Bucket names are 3 to 63 characters of lower case letters, numbers, hyphens and dots.")
        #expect(FormValidation.bucket("my_bucket")
            == "Bucket names are 3 to 63 characters of lower case letters, numbers, hyphens and dots.")
        #expect(FormValidation.bucket("a/b/c")
            == "Bucket names are 3 to 63 characters of lower case letters, numbers, hyphens and dots.")
    }

    @Test func bucketsMustStartAndEndWithALetterOrNumber() {
        for bucket in ["-abc", "abc-", ".abc", "abc."] {
            #expect(FormValidation.bucket(bucket) == "Bucket names can’t start or end with a hyphen or a dot.", "\(bucket)")
        }
    }

    @Test func bucketsCantHaveDoubleDotsOrLookLikeIPAddresses() {
        #expect(FormValidation.bucket("my..bucket") == "Bucket names can’t have two dots in a row.")
        #expect(FormValidation.bucket("192.168.5.4") == "Bucket names can’t look like an IP address.")
        #expect(FormValidation.bucket("192.168.5.four") == nil)
        #expect(FormValidation.bucket("a.b-c.d") == nil)
    }

    // MARK: Endpoint

    @Test func endpointsCarryNoPathUserInfoOrQuery() {
        #expect(FormValidation.endpoint("https://s3.example.com/my-bucket")
            == "Leave the folder out of the endpoint: the bucket and prefix have their own fields.")
        #expect(FormValidation.endpoint("s3.example.com/bucket/x")
            == "Leave the folder out of the endpoint: the bucket and prefix have their own fields.")
        #expect(FormValidation.endpoint("https://AKIA:secret@s3.example.com")
            == "Leave the user name and password out of the endpoint: the access keys have their own fields.")
        #expect(FormValidation.endpoint("https://user@s3.example.com")
            == "Leave the user name and password out of the endpoint: the access keys have their own fields.")
        #expect(FormValidation.endpoint("https://s3.example.com?x=1") == "The endpoint is just the server address, with no ? or #.")
        #expect(FormValidation.endpoint("https://s3.example.com#top") == "The endpoint is just the server address, with no ? or #.")
        #expect(FormValidation.endpoint("https://s3.example.com/") == nil)
        #expect(FormValidation.endpoint("s3.example.com:9000") == nil)
    }

    @Test func aBrokenSchemeIsRefusedNotPrefixed() {
        #expect(FormValidation.endpoint("https:/host") == "The endpoint must start with https:// or http://.")
        #expect(FormValidation.endpoint("ftp:host") == "The endpoint must start with https:// or http://.")
        #expect(FormValidation.normalisedEndpoint("https:/host") == nil)
    }

    @Test func plainHTTPIsForTheLocalNetworkOnly() {
        for host in ["http://localhost:9000", "http://127.0.0.1:9000", "http://10.0.0.5", "http://192.168.1.20:9000",
            "http://172.20.1.1", "http://nas.local:9000", "http://nas", "http://[::1]:9000", "http://169.254.1.1",
            "http://100.64.0.1", "http://100.127.255.254", "http://nas.tail1234.ts.net", "http://nas.lan",
            "http://nas.home.arpa", "http://nas.internal", "http://[febf::1]:9000", "http://[fe80::1]", "http://[fd12::1]"] {
            #expect(FormValidation.endpoint(host) == nil, "\(host)")
        }
        for host in ["http://s3.example.com", "http://8.8.8.8", "http://172.32.0.1", "http://11.0.0.1",
            "http://100.63.255.255", "http://100.128.0.1", "http://ts.net.example.com", "http://nas.lan.example.com",
            "http://[fec0::1]", "http://[fe7f::1]", "http://[2001:db8::1]"] {
            #expect(FormValidation.endpoint(host)
                == "http:// is only for a store on this Mac, your local network or Tailscale. Use https:// for anything else.", "\(host)")
        }
    }

    @Test func anEndpointWithoutASchemeGetsHTTPS() {
        #expect(FormValidation.endpoint("s3.us-west-004.backblazeb2.com") == nil)
        #expect(FormValidation.normalisedEndpoint("s3.us-west-004.backblazeb2.com") == "https://s3.us-west-004.backblazeb2.com")
        #expect(FormValidation.normalisedEndpoint("  s3.example.com:9000/ ") == "https://s3.example.com:9000")
    }

    @Test func httpAndHTTPSEndpointsAreKept() {
        #expect(FormValidation.endpoint("https://s3.example.com") == nil)
        #expect(FormValidation.endpoint("http://nas.local:9000") == nil)
        #expect(FormValidation.normalisedEndpoint("http://nas.local:9000") == "http://nas.local:9000")
        #expect(FormValidation.normalisedEndpoint("HTTPS://S3.example.com/") == "https://s3.example.com")
    }

    @Test func otherSchemesAndJunkAreRefused() {
        #expect(FormValidation.endpoint("ftp://x") == "The endpoint must start with https:// or http://.")
        #expect(FormValidation.endpoint("s3://bucket") == "The endpoint must start with https:// or http://.")
        #expect(FormValidation.endpoint("") == "Enter the endpoint.")
        #expect(FormValidation.endpoint("https://") == "That endpoint isn’t a web address.")
        #expect(FormValidation.endpoint("https://exa mple.com") == "That endpoint isn’t a web address.")
        #expect(FormValidation.normalisedEndpoint("ftp://x") == nil)
        #expect(FormValidation.normalisedEndpoint("") == nil)
    }

    // MARK: Host label

    @Test func hostLabelMustHaveSomethingInIt() {
        #expect(FormValidation.hostLabel("Jayden’s MacBook") == nil)
        #expect(FormValidation.hostLabel("") == "The host label can’t be empty.")
        #expect(FormValidation.hostLabel("  \n ") == "The host label can’t be empty.")
        #expect(FormValidation.hostLabel("two\nlines") == "The host label must be on one line.")
    }

    /// Restore commands pass the host label, and a terminal reads a control character in a pasted command as a
    /// keystroke (`PasteSafety`), so a new label can't hold one. Line breaks keep their own sentence; a Tab or line
    /// break at either end is a pasting slip, trimmed as the label is when saved.
    @Test func hostLabelRefusesControlCharacters() {
        let refused = "The host label can’t have a tab or another control character in it."
        for label in ["pep\u{15}per", "a\tb", "x\u{1B}[201~", "del\u{7F}", "c1\u{80}x", "\u{15}pepper"] {
            #expect(FormValidation.hostLabel(label) == refused, "\(label.debugDescription)")
        }
        for label in ["a\u{2028}b", "a\u{2029}b", "a\u{85}b", "a\rb"] {
            #expect(FormValidation.hostLabel(label) == "The host label must be on one line.", "\(label.debugDescription)")
        }
        for label in ["pepper\t", "pepper\n", " Jayden’s MacBook 👩‍💻 e\u{301} "] {
            #expect(FormValidation.hostLabel(label) == nil, "\(label.debugDescription)")
        }
    }

    // MARK: Upload limit (MB/s typed, KiB/s stored)

    @Test func emptyUploadLimitMeansNone() {
        #expect(FormValidation.uploadLimit("") == .success(nil))
        #expect(FormValidation.uploadLimit("   ") == .success(nil))
    }

    @Test func uploadLimitConvertsMegabytesToKiB() {
        #expect(FormValidation.uploadLimit("5") == .success(5120))
        #expect(FormValidation.uploadLimit("1.5") == .success(1536))
        #expect(FormValidation.uploadLimit(" 2 ") == .success(2048))
        #expect(FormValidation.uploadLimit("0.5") == .success(512))
    }

    @Test(arguments: ["0", "-1", "0.0", "-0.5", "0.0001"])
    func uploadLimitMustBeMoreThanZero(_ text: String) {
        #expect(FormValidation.uploadLimit(text) == .failure("The upload limit must be more than 0 MB/s. Leave it empty for no limit."))
    }

    @Test(arguments: ["fast", "5 MB", "1,5", "1.2.3", "NaN", "inf", "99999999999999999999999"])
    func uploadLimitMustBeANumber(_ text: String) {
        #expect(FormValidation.uploadLimit(text) == .failure("Enter the limit as a number of MB/s, such as 5 or 1.5."))
    }

    /// What the field shows for a saved limit: MB/s with up to two decimals and a full stop, whatever the region.
    @Test func uploadLimitTextIsTheStoredLimitInMegabytes() {
        #expect(FormValidation.uploadLimitText(kiB: nil) == "")
        #expect(FormValidation.uploadLimitText(kiB: 5120) == "5")
        #expect(FormValidation.uploadLimitText(kiB: 1536) == "1.5")
        #expect(FormValidation.uploadLimitText(kiB: 512) == "0.5")
        #expect(FormValidation.uploadLimitText(kiB: 1000) == "0.98")
        for kiB in [5120, 1536, 512, 256, 3072] {
            #expect(FormValidation.uploadLimit(FormValidation.uploadLimitText(kiB: kiB)) == .success(kiB))
        }
    }

    @Test func kilobytesAreReadAsKiB() {
        #expect(FormValidation.uploadLimit("512", unit: .kilobytes) == .success(512))
        #expect(FormValidation.uploadLimit(" 100 ", unit: .kilobytes) == .success(100))
        #expect(FormValidation.uploadLimit("", unit: .kilobytes) == .success(nil))
        #expect(FormValidation.uploadLimit("5", unit: .megabytes) == .success(5120))
    }

    @Test(arguments: ["0", "-1", "0.2"])
    func kilobyteLimitMustBeMoreThanZero(_ text: String) {
        #expect(FormValidation.uploadLimit(text, unit: .kilobytes)
            == .failure("The upload limit must be more than 0 KB/s. Leave it empty for no limit."))
    }

    @Test(arguments: ["fast", "5 KB", "1,5", "NaN"])
    func kilobyteLimitMustBeANumber(_ text: String) {
        #expect(FormValidation.uploadLimit(text, unit: .kilobytes)
            == .failure("Enter the limit as a number of KB/s, such as 512."))
    }

    @Test func uploadLimitTextFollowsTheUnit() {
        #expect(FormValidation.uploadLimitText(kiB: 512, unit: .kilobytes) == "512")
        #expect(FormValidation.uploadLimitText(kiB: 512, unit: .megabytes) == "0.5")
        #expect(FormValidation.uploadLimitText(kiB: nil, unit: .kilobytes) == "")
    }

    @Test func convertingATypedLimitBetweenUnits() {
        #expect(FormValidation.convertedLimitText("5", from: .megabytes, to: .kilobytes) == "5120")
        #expect(FormValidation.convertedLimitText("5120", from: .kilobytes, to: .megabytes) == "5")
        #expect(FormValidation.convertedLimitText("1.5", from: .megabytes, to: .kilobytes) == "1536")
        #expect(FormValidation.convertedLimitText("", from: .megabytes, to: .kilobytes) == "")
        #expect(FormValidation.convertedLimitText("fast", from: .megabytes, to: .kilobytes) == "fast")
        #expect(FormValidation.convertedLimitText("5", from: .megabytes, to: .megabytes) == "5")
    }

    // MARK: File types

    @Test func typedFileTypesAreNormalisedAndDeduplicated() {
        let result = FormValidation.addingFileTypes("DMG, iso  tar.gz\nDMG", to: ["zip", "iso"])
        #expect(result.types == ["zip", "iso", "dmg", "tar.gz"])
        #expect(result.rejected.isEmpty)
    }

    @Test func invalidFileTypesAreReportedAndNotAdded() {
        let result = FormValidation.addingFileTypes("dmg .iso *.zip a/b", to: [])
        #expect(result.types == ["dmg"])
        #expect(result.rejected == [".iso", "*.zip", "a/b"])
        #expect(FormValidation.fileTypeProblem(rejected: [".iso"])
            == "“.iso” isn’t a file type to exclude: give the extension alone, such as dmg or tar.gz, with no leading dot, slash, wildcard or space")
        #expect(FormValidation.fileTypeProblem(rejected: ["a/b", "*.zip"])
            == "“a/b”, “*.zip” aren’t file types to exclude: give the extension alone, such as dmg or tar.gz, with no leading dot, slash, wildcard or space")
    }

    @Test func nothingTypedAddsNothing() {
        let result = FormValidation.addingFileTypes("  , ,\n", to: ["dmg"])
        #expect(result.types == ["dmg"])
        #expect(result.rejected.isEmpty)
    }

    // MARK: Sources

    @Test func sourcesAreAddedOnceWhateverTheSpelling() {
        let added = FormValidation.addingSources(["/tmp", "/private/tmp/", "/Users/me/Docs/", "/Users/me/Docs"], to: [])
        #expect(added == ["/tmp", "/Users/me/Docs"])
        #expect(FormValidation.addingSources(["/private/tmp"], to: ["/tmp"]) == ["/tmp"])
        #expect(FormValidation.addingSources(["/Users/me/./Docs", "/Users/me/x/../Docs"], to: ["/Users/me/Docs"]) == ["/Users/me/Docs"])
        #expect(FormValidation.addingSources(["/Volumes/Backup"], to: ["/Users/me"]) == ["/Users/me", "/Volumes/Backup"])
    }

    /// L157: the form's rule compares paths as written and never reads the disk (it runs on the main actor, where a
    /// volume that stops answering would hang the app): a link and the folder it leads to are two entries here, as
    /// restic records them. Adding folders compares where links lead off the main actor (`FolderDrop.look`).
    @Test func sourcesAreComparedByPathWithoutFollowingLinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FormValidationTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("Folder")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: folder)
        #expect(FormValidation.addingSources([link.path], to: [folder.path]) == [folder.path, link.path])
        #expect(FormValidation.addingSources(["Relative/./x/"], to: []) == ["Relative/x"])
    }

    @Test func sourcePathsShowTheHomeFolderAsATilde() {
        #expect(FormValidation.displayPath("/Users/me/Documents", home: "/Users/me") == "~/Documents")
        #expect(FormValidation.displayPath("/Users/me", home: "/Users/me") == "~")
        #expect(FormValidation.displayPath("/Users/mellow/x", home: "/Users/me") == "/Users/mellow/x")
        #expect(FormValidation.displayPath("/Volumes/Backup", home: "/Users/me") == "/Volumes/Backup")
    }

    /// The agent's sentences, and `fileTypeProblem`, end without a full stop; forms show them with one.
    @Test func agentSentencesGetTheFormsFullStop() {
        #expect(FormValidation.sentence("A repository already exists there") == "A repository already exists there.")
        #expect(FormValidation.sentence("Already a sentence.") == "Already a sentence.")
        #expect(FormValidation.sentence("Really? ") == "Really?")
        #expect(FormValidation.sentence(FormValidation.fileTypeProblem(rejected: [".dmg"])).hasSuffix("or space."))
    }
}
