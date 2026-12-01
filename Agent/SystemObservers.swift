import AgentCore
import AppKit
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import Network
import RestoreyCore
import Synchronization

/// The machine as the agent sees it: the network path (a long-lived `NWPathMonitor`), the power state
/// and mount points (read on demand), wake and mount notifications, and the idle-sleep assertion held
/// while restic runs (spec §5.5, §8).
final class SystemObservers: Sendable {
    private let monitor = NWPathMonitor()
    private let network = NetworkPath()
    /// Called when the path comes back or changes while satisfied; set once the scheduler is running.
    private let networkChange = Mutex<(@Sendable (NetworkPath.Change) -> Void)?>(nil)
    /// Whether the Mac is on battery, and the handler for mains power coming back.
    private let power = PowerSourceWatch()
    private let powerConnected = Mutex<(@Sendable () -> Void)?>(nil)

    /// `IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep)`: idle sleep only, so the
    /// display still sleeps.
    static let sleepAssertions = SleepPrevention.AssertionAPI(
        create: { name in
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                name as CFString, &id)
            return result == kIOReturnSuccess ? id : nil
        },
        release: { id in _ = IOPMAssertionRelease(id) })

    /// The Debug-only Wi-Fi name line in `wiFiName()`.
    private let log: AppLog
    /// The name that line last gave (nil: none logged yet), so the daily speed test's check on every tick with a
    /// percentage set doesn't log the same name each minute.
    private let lastLoggedWiFiName = Mutex<String??>(nil)

    /// Starts watching the network path.
    init(log: AppLog) {
        self.log = log
        monitor.pathUpdateHandler = { [network, weak self] path in
            let interface: NetworkInterface =
                path.usesInterfaceType(.wifi) ? .wiFi : path.usesInterfaceType(.wiredEthernet) ? .wired : .other
            let change = network.record(
                path.status == .satisfied
                    ? .satisfied(constrained: path.isConstrained, expensive: path.isExpensive, interface: interface)
                    : .unsatisfied)
            if let change, let handler = self?.networkChange.withLock({ $0 }) { handler(change) }
        }
        monitor.start(queue: DispatchQueue(label: "com.jaydenkerr.restorey.agent.network"))
        // The first reading, so the first notification is compared with something.
        power.update(onBattery: SystemConditions.currentPowerState().onBattery)
    }

    /// Calls `handler` each time the Mac goes from battery to mains power. Call once, on the main thread: the
    /// notification is delivered on its run loop. `IOPSNotificationCreateRunLoopSource` fires whenever the power
    /// sources' information changes (the charge too), so `PowerSourceWatch` picks out the change that matters. The
    /// handler must hand off rather than do the work, as for the network.
    @MainActor
    func onPowerConnected(_ handler: @escaping @Sendable () -> Void) {
        powerConnected.withLock { $0 = handler }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<SystemObservers>.fromOpaque(context).takeUnretainedValue().powerSourcesChanged()
        }, context)?.takeRetainedValue() else {
            log.error("Couldn't watch the power source, so a backup skipped on battery waits for its next scheduled time")
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
    }

    private func powerSourcesChanged() {
        guard power.update(onBattery: SystemConditions.currentPowerState().onBattery) else { return }
        powerConnected.withLock { $0 }?()
    }

    deinit { monitor.cancel() }

    /// What `preflight` checks before each run.
    func preflightEnvironment() -> PreflightEnvironment {
        PreflightEnvironment(
            power: SystemConditions.currentPowerState(),
            network: network.forPreflight,
            isMountPoint: { SystemConditions.isMountPoint($0) },
            fileExists: { FileManager.default.fileExists(atPath: $0) },
            // Read only when a networked plan meets a non-empty Wi-Fi list, and on Wi-Fi when the Mac-wide limit is a
            // percentage (the measurement belongs to the network). Nil without Location permission or off Wi-Fi,
            // which never skips (Ruling P2-8) and shares the "Wi-Fi (name unknown)" measurement.
            currentWiFiName: { [self] in wiFiName() })
    }

    private func wiFiName() -> String? {
        let name = WiFiName.current()
        #if DEBUG
        // For the live check only: a Release log never logs this read, which says where the user is. Logged when
        // the name changes.
        if lastLoggedWiFiName.withLock({ last in defer { last = .some(name) }; return last != .some(name) }) {
            log.info("Preflight read the Wi-Fi name: \(name.map { "\"\($0)\"" } ?? "none")")
        }
        #endif
        return name
    }

    /// Calls `handler` on the monitor's queue each time the network comes back (unsatisfied to satisfied,
    /// never for the first path after start-up) or changes while satisfied. The handler must hand off rather than do
    /// the work: the scheduler's `nudge` starts a task, as it does for a wake or a volume mounting.
    func onNetworkChange(_ handler: @escaping @Sendable (NetworkPath.Change) -> Void) {
        networkChange.withLock { $0 = handler }
    }

    /// Returns once the network path is satisfied, at once if it already is, or when cancelled.
    func waitForNetwork() async {
        await network.waitUntilSatisfied()
    }
}

/// Wake and mount notifications from `NSWorkspace`, which posts them on the main thread.
@MainActor
final class WorkspaceObserver {
    private var tokens: [any NSObjectProtocol] = []

    /// - Parameters:
    ///   - onWake: called after the Mac wakes from sleep.
    ///   - onMount: called with the mount path of each volume mounted (`/Volumes/<name>`).
    func start(onWake: @escaping @Sendable () -> Void, onMount: @escaping @Sendable (String) -> Void) {
        let center = NSWorkspace.shared.notificationCenter
        tokens.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            onWake()
        })
        tokens.append(center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { note in
            guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            onMount(url.path)
        })
    }
}
