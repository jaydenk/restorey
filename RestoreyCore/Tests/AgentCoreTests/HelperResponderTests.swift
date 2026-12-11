import Foundation
import Synchronization
import Testing
@testable import AgentCore
import RestoreyCore

/// What the agent replies to `print-password` and `s3-credentials`, without XPC.
struct HelperResponderTests {
    private static let caller: pid_t = 4242
    private static let restic: pid_t = 4243
    private static let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
    private static let resticStart = KernelProcessInfo.StartTime(seconds: 1_799_999_000, microseconds: 7)
    /// The supervised restic the caller's failures are kept for.
    private static let supervisedRestic = SupervisedRestic(pid: restic, startTime: resticStart)

    /// The caller's parent is the restic; the restic started at `resticStart`.
    @Sendable private static func lookup(_ pid: pid_t) -> KernelProcessInfo? {
        switch pid {
        case caller: KernelProcessInfo(parentPID: restic, startTime: .init(seconds: 1_799_999_100, microseconds: 0))
        case restic: KernelProcessInfo(parentPID: 1, startTime: resticStart)
        default: nil
        }
    }

    /// Counts reads, so a test can show a refused request never touched the keychain.
    final class CountingSecretStore: SecretStore {
        let inner = InMemorySecretStore()
        let reads = Mutex(0)
        let failReads = Mutex(false)

        func read(_ key: SecretKey) throws -> String? {
            reads.withLock { $0 += 1 }
            if failReads.withLock({ $0 }) {
                throw SecretStoreError.keychain(status: -25308, message: "User interaction is not allowed.")
            }
            return try inner.read(key)
        }
        func write(_ value: String, for key: SecretKey) throws { try inner.write(value, for: key) }
        func delete(_ key: SecretKey) throws { try inner.delete(key) }
        func deleteAll(planID: UUID) throws { try inner.deleteAll(planID: planID) }
    }

    final class Fixture: Sendable {
        let directory: URL
        let secrets = CountingSecretStore()
        let supervised = SupervisedProcesses()
        let state: AgentState
        let planID = UUID()

        init(secrets entries: [SecretKey: String]? = nil) async throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("restorey-helper-\(UUID().uuidString)", isDirectory: true)
            state = await AgentState(directory: directory, secrets: secrets, now: { HelperResponderTests.fixedNow })
            var plan = Plan.newHotPlan(
                name: "Home",
                repository: .s3(S3Location(
                    provider: .b2, endpoint: URL(string: "https://s3.us-west-004.backblazeb2.com")!,
                    bucket: "bucket", prefix: "mac")),
                origin: .created, hostLabel: "mac", sources: ["/Users/me/Documents"], exclusions: [],
                now: HelperResponderTests.fixedNow)
            plan.id = planID
            _ = try await state.savePlan(SavePlanRequest(plan: plan, secrets: []))
            let values = entries ?? [
                .repositoryPassword(planID): "pa ss\"wörd\n",
                .s3AccessKeyID(planID): "key-id",
                .s3SecretAccessKey(planID): "se\"cret\\/",
            ]
            for (key, value) in values { try secrets.inner.write(value, for: key) }
            // Saving reads the keychain (a plan saved without a check-in URL has any stored one removed).
            // The tests count only the helper request's reads.
            secrets.reads.withLock { $0 = 0 }
        }

        deinit { try? FileManager.default.removeItem(at: directory) }

        var responder: HelperResponder {
            HelperResponder(
                state: state, secrets: secrets, supervised: supervised,
                lookup: HelperResponderTests.lookup,
                now: { HelperResponderTests.fixedNow })
        }

        func superviseRestic(for plan: UUID? = nil) async {
            await supervised.insert(
                pid: HelperResponderTests.restic, planID: plan ?? planID, startTime: HelperResponderTests.resticStart)
        }

        func request(_ kind: HelperRequest.Kind, planID: String? = nil) throws -> Data {
            try XPCCoding.encode(HelperRequest(kind: kind, planID: planID ?? self.planID.uuidString))
        }
    }

    private static func refusal(_ result: Result<Data, HelperResponder.Refusal>) -> HelperResponder.Refusal? {
        if case .failure(let refusal) = result { refusal } else { nil }
    }

    // MARK: Served

    @Test func passwordIsTheStoredBytesWithNothingAdded() async throws {
        let f = try await Fixture()
        await f.superviseRestic()
        let result = await f.responder.respond(to: try f.request(.repositoryPassword), callerPID: Self.caller)
        #expect(try result.get() == Data("pa ss\"wörd\n".utf8))
    }

    /// While Settings checks typed credentials (`AgentState.probeRepository(_:candidates:)`), the check's restic gets
    /// them, not the keychain's; once the check ends, the keychain's again.
    @Test func candidatePasswordAndKeysAreServedOnlyWhileTheyAreBeingChecked() async throws {
        let f = try await Fixture()
        await f.superviseRestic()
        f.state.candidates.set(
            [.repositoryPassword(f.planID): "new pässword", .s3SecretAccessKey(f.planID): "new-secret"], for: f.planID)
        var result = await f.responder.respond(to: try f.request(.repositoryPassword), callerPID: Self.caller)
        #expect(try result.get() == Data("new pässword".utf8))
        // A key not typed comes from the keychain, the typed one from the check.
        result = await f.responder.respond(to: try f.request(.s3Credentials), callerPID: Self.caller)
        #expect(try result.get() == makeCredentialProcessJSON(accessKeyID: "key-id", secret: "new-secret", now: Self.fixedNow))
        f.state.candidates.set(nil, for: f.planID)
        result = await f.responder.respond(to: try f.request(.repositoryPassword), callerPID: Self.caller)
        #expect(try result.get() == Data("pa ss\"wörd\n".utf8))
    }

    /// A candidate is checked like the keychain's value: an unsupervised caller still gets nothing.
    @Test func aCandidatePasswordIsRefusedToAnUnsupervisedCaller() async throws {
        let f = try await Fixture()
        f.state.candidates.set([.repositoryPassword(f.planID): "new"], for: f.planID)
        let result = await f.responder.respond(to: try f.request(.repositoryPassword), callerPID: Self.caller)
        #expect(Self.refusal(result) == .notSupervised)
    }

    @Test func s3CredentialsAreTheCredentialProcessJSON() async throws {
        let f = try await Fixture()
        await f.superviseRestic()
        let result = await f.responder.respond(to: try f.request(.s3Credentials), callerPID: Self.caller)
        let expected = try makeCredentialProcessJSON(accessKeyID: "key-id", secret: "se\"cret\\/", now: Self.fixedNow)
        #expect(try result.get() == expected)
    }

    /// The plan's listing key (`SecretKey.listingKey`) is in the same Keychain, under the same plan: no answer of the
    /// helper's carries it, served or refused.
    @Test func theListingKeyIsNeverInTheHelpersAnswers() async throws {
        let key = SnapshotIndex.text(of: SnapshotIndex.makeKey())
        let f = try await Fixture()
        try f.secrets.inner.write(key, for: .listingKey(f.planID))
        await f.superviseRestic()
        for kind in [HelperRequest.Kind.repositoryPassword, .s3Credentials] {
            let answer = try await f.responder.respond(to: try f.request(kind), callerPID: Self.caller).get()
            #expect(answer.range(of: Data(key.utf8)) == nil)
        }
        try f.secrets.inner.delete(.repositoryPassword(f.planID))
        let refused = await f.responder.respond(to: try f.request(.repositoryPassword), callerPID: Self.caller)
        let reason = try #require(Self.refusal(refused)).description
        #expect(!reason.contains(key))
    }

    // MARK: Refused

    @Test func unsupervisedCallerIsRefusedWithoutReadingTheKeychain() async throws {
        let f = try await Fixture()
        let result = await f.responder.respond(to: try f.request(.repositoryPassword), callerPID: Self.caller)
        #expect(Self.refusal(result) == .notSupervised)
        #expect(f.secrets.reads.withLock { $0 } == 0)
        #expect(await f.state.takeHelperFailure(planID: f.planID, restic: Self.supervisedRestic) == nil)
    }

    @Test func resticForAnotherPlanIsRefused() async throws {
        let f = try await Fixture()
        await f.superviseRestic(for: UUID())
        let result = await f.responder.respond(to: try f.request(.s3Credentials), callerPID: Self.caller)
        #expect(Self.refusal(result) == .notSupervised)
        #expect(f.secrets.reads.withLock { $0 } == 0)
    }

    @Test func malformedRequestIsRefused() async throws {
        let f = try await Fixture()
        await f.superviseRestic()
        let result = await f.responder.respond(to: Data("{\"kind\":\"other\"}".utf8), callerPID: Self.caller)
        #expect(Self.refusal(result) == .malformedRequest)
        #expect(f.secrets.reads.withLock { $0 } == 0)
    }

    @Test(arguments: ["", "not-a-uuid", "../plan"])
    func planIDThatIsNotAUUIDIsRefused(_ planID: String) async throws {
        let f = try await Fixture()
        await f.superviseRestic()
        let result = await f.responder.respond(
            to: try f.request(.repositoryPassword, planID: planID), callerPID: Self.caller)
        #expect(Self.refusal(result) == .invalidPlanID)
        #expect(f.secrets.reads.withLock { $0 } == 0)
    }

    @Test func supervisedButUnconfiguredPlanIsRefused() async throws {
        let f = try await Fixture()
        let other = UUID()
        try f.secrets.inner.write("other", for: .repositoryPassword(other))
        await f.superviseRestic(for: other)
        let result = await f.responder.respond(
            to: try f.request(.repositoryPassword, planID: other.uuidString), callerPID: Self.caller)
        #expect(Self.refusal(result) == .unknownPlan)
        #expect(f.secrets.reads.withLock { $0 } == 0)
    }

    // MARK: Keychain failures

    @Test func missingPasswordIsAnErrorAndRecordedForThePlan() async throws {
        let f = try await Fixture(secrets: [:])
        await f.superviseRestic()
        let result = await f.responder.respond(to: try f.request(.repositoryPassword), callerPID: Self.caller)
        guard case .secretUnavailable(let reason)? = Self.refusal(result) else {
            Issue.record("expected secretUnavailable, got \(result)")
            return
        }
        #expect(reason == "The repository password isn’t in the Keychain")
        #expect(!reason.contains(f.planID.uuidString))
        #expect(await f.state.takeHelperFailure(planID: f.planID, restic: Self.supervisedRestic) == reason)
    }

    @Test func missingS3SecretKeyIsAnErrorAndRecordedForThePlan() async throws {
        let f = try await Fixture(secrets: [.s3AccessKeyID(UUID()): "unrelated"])
        await f.superviseRestic()
        try f.secrets.inner.write("key-id", for: .s3AccessKeyID(f.planID))
        let result = await f.responder.respond(to: try f.request(.s3Credentials), callerPID: Self.caller)
        guard case .secretUnavailable(let reason)? = Self.refusal(result) else {
            Issue.record("expected secretUnavailable, got \(result)")
            return
        }
        #expect(reason == "The S3 secret access key isn’t in the Keychain")
        #expect(!reason.contains(f.planID.uuidString))
        #expect(await f.state.takeHelperFailure(planID: f.planID, restic: Self.supervisedRestic) == reason)
    }

    @Test func keychainErrorIsAnErrorAndRecordedForThePlan() async throws {
        let f = try await Fixture()
        await f.superviseRestic()
        f.secrets.failReads.withLock { $0 = true }
        let result = await f.responder.respond(to: try f.request(.repositoryPassword), callerPID: Self.caller)
        guard case .secretUnavailable(let reason)? = Self.refusal(result) else {
            Issue.record("expected secretUnavailable, got \(result)")
            return
        }
        #expect(reason == "Restorey couldn’t read the repository password from the Keychain: keychain error -25308 (User interaction is not allowed.)")
        #expect(!reason.contains(f.planID.uuidString))
        #expect(await f.state.takeHelperFailure(planID: f.planID, restic: Self.supervisedRestic) == reason)
        #expect(await f.state.takeHelperFailure(planID: f.planID, restic: Self.supervisedRestic) == nil)
    }

    // MARK: credential_process JSON

    @Test func credentialProcessJSONAlwaysCarriesVersionKeysAndExpirationIn12Hours() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15T08:00:00Z
        let data = try makeCredentialProcessJSON(accessKeyID: "AKID", secret: "pa\"ss\\word", now: now)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["Version"] as? Int == 1)
        #expect(object["AccessKeyId"] as? String == "AKID")
        #expect(object["SecretAccessKey"] as? String == "pa\"ss\\word")
        #expect(object["Expiration"] as? String == "2027-01-15T20:00:00Z")
        #expect(Set(object.keys) == ["Version", "AccessKeyId", "SecretAccessKey", "Expiration"])
        let expiration = try Date.ISO8601FormatStyle().parse(try #require(object["Expiration"] as? String))
        #expect(expiration == now.addingTimeInterval(12 * 3600))
    }
}
