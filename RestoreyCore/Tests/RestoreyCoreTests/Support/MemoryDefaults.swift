import Foundation

/// `UserDefaults` kept in memory, for tests of the types that take a `UserDefaults`. Nothing reaches the preferences
/// daemon, so no file is left in `~/Library/Preferences` (a named suite leaves one per test run even after
/// `removePersistentDomain(forName:)`: `TestDefaultsGuardTests`). One instance per test; a lock because
/// `UserDefaults` is documented as thread-safe and a subclass should stay so.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    init() { super.init(suiteName: nil)! }

    override func object(forKey defaultName: String) -> Any? {
        lock.withLock { values[defaultName] }
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        lock.withLock { values[defaultName] = value }
    }

    override func removeObject(forKey defaultName: String) {
        lock.withLock { _ = values.removeValue(forKey: defaultName) }
    }
}
