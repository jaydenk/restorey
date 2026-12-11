import Foundation

// The app shell's decisions (UI design §5–§8): which window a launch or a reopen shows, the windows' kinds and
// titles, and what switching open-at-login on or off does. The app's `WindowRouter`, `AppDelegate` and
// `LoginItem` only carry these out.

/// The main window's sections (UI design §5–§6): what Restorey is doing and has done.
public enum MainSection: String, CaseIterable, Sendable, Equatable {
    case plans
    case history

    public var title: String {
        switch self {
        case .plans: "Plans"
        case .history: "History"
        }
    }

    /// The section remembered from an earlier run, `.plans` (where a new window has always started) when nothing
    /// was saved or the saved name isn't a section any more.
    public init(remembered rawValue: String?) {
        self = rawValue.flatMap(MainSection.init(rawValue:)) ?? MainRoute.initial.section
    }
}

/// The Settings window's panes (UI design §6): Mac-wide preferences, each saved as it is changed.
public enum SettingsPane: String, CaseIterable, Sendable, Equatable {
    case general
    case notifications
    case network

    /// The pane's name: the toolbar item's label and, as in Apple's Settings windows, the window's title while the
    /// pane shows (HIG Settings: "update the window's title to reflect the currently visible pane").
    public var title: String {
        switch self {
        case .general: "General"
        case .notifications: "Notifications"
        case .network: "Network"
        }
    }

    /// The SF Symbol on the pane's toolbar item.
    public var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .notifications: "bell.badge"
        case .network: "network"
        }
    }

    /// The pane remembered from an earlier run, General when nothing was saved or the saved name isn't a pane
    /// any more.
    public init(remembered rawValue: String?) {
        self = rawValue.flatMap(SettingsPane.init(rawValue:)) ?? .general
    }
}

/// Where the last-viewed main window section is kept between launches. Only the section: not the plan or its
/// tab, which a new window starts afresh.
public struct MainSectionPreference {
    static let key = "mainSection"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public func load() -> MainSection { MainSection(remembered: defaults.string(forKey: Self.key)) }

    public func save(_ section: MainSection) { defaults.set(section.rawValue, forKey: Self.key) }
}

/// Where the last-viewed Settings pane is kept between launches (HIG Settings: "restore the most recently
/// viewed pane"). The old combined window's `settingsSection` key is not read: its values named sections that
/// now live in the main window.
public struct SettingsPanePreference {
    static let key = "settingsPane"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public func load() -> SettingsPane { SettingsPane(remembered: defaults.string(forKey: Self.key)) }

    public func save(_ pane: SettingsPane) { defaults.set(pane.rawValue, forKey: Self.key) }
}

/// The app's windows. There is at most one window of each kind: asking for one that is open brings it to the
/// front (and, for a plan's window, shows that plan in it).
public enum AppWindowKind: String, CaseIterable, Sendable, Hashable {
    case setup
    case main
    case settings
    case recoveryKit
    case restoreFiles

    public var title: String {
        switch self {
        case .setup: "Set Up Restorey"
        case .main: "Restorey"
        case .settings: "Settings"
        case .recoveryKit: "Recovery Kit"
        case .restoreFiles: "Restore Files"
        }
    }

    /// Whether the window has a Minimise button. Settings has none (HIG Settings: "dim a settings window's minimize
    /// and maximize buttons"): it needs no place in the Dock. The main and task windows keep theirs.
    public var isMiniaturizable: Bool { self != .settings }
}

/// The note the General pane shows while the status item is hidden (UI design §8).
public let statusItemHiddenNote = "Restorey’s menu bar icon is hidden. Show it in System Settings → Menu Bar."

/// What this copy of the app is doing, as far as the shell is concerned.
public enum ShellMode: Sendable, Equatable {
    /// The installed copy, supervising the agent.
    case running
    /// A copy outside /Applications or translocated: it only asks to be moved (setup's first step, Task 11).
    case refused
    /// The identity keys are missing from Info.plist; nothing works but the message.
    case broken
}

/// A window the shell opens on its own.
public enum ShellOpening: Sendable, Equatable {
    case setup
    /// The main window, switched to this section, or left on whatever it shows when nil (`mainRoute`).
    case main(MainSection?)
    /// Settings, switched to this pane, or left on whatever it shows when nil.
    case settings(SettingsPane?)
    /// The damaged-build message, for a broken copy (there is no window to show it in).
    case damagedNotice
}

/// Opening the app again (Finder, Spotlight, `open`) while it runs. A menu bar app has nothing in the Dock, so
/// this is how someone who can't see the status item (hidden, or squeezed out of a full menu bar) still reaches
/// it (UI design §8). An open main window comes forward as it is; while the icon is hidden, Settings opens on
/// General, which holds the hidden-icon note.
public func shellOpeningOnReopen(mode: ShellMode, statusItemVisible: Bool) -> ShellOpening {
    switch mode {
    case .running: statusItemVisible ? .main(nil) : .settings(.general)
    case .refused: .setup
    case .broken: .damagedNotice
    }
}

/// At launch, once the status item has had its saved visibility applied: nothing while the icon shows, since
/// the icon is the way in. A hidden icon leaves no way in, so the window the reopen would show opens at once.
/// (Setup's own launch rule, P2-10, is Task 11's and comes first.)
public func shellOpeningAtLaunch(mode: ShellMode, statusItemVisible: Bool) -> ShellOpening? {
    statusItemVisible ? nil : shellOpeningOnReopen(mode: mode, statusItemVisible: false)
}

/// The windows Restorey opens by itself at launch (setup while a plan is unfinished, P2-10; a copy outside Applications'
/// move screen; Settings while the menu bar icon is hidden) wait for the app's first activation, not the launch
/// (review 17e, fix round 2). A launch the person makes (Finder, Spotlight, the Dock, `open`) activates the app:
/// LaunchServices activates by default (`NSWorkspace.OpenConfiguration.activates`, "The default value of this property
/// is true, which causes the system to bring the app to the foreground"). A launch that doesn't (`open -g`, "Do not
/// bring the application to the foreground", or a Shortcuts action run in the background, `supportedModes =
/// .background`) shows nothing until the person activates Restorey. Each window opens at most once per run, so coming
/// back to Restorey later doesn't open setup again.
public struct LaunchWindowGate: Sendable, Equatable {
    private var hasBeenActive = false
    private var pending: [ShellOpening] = []
    private var asked: [ShellOpening] = []

    public init() {}

    /// The launch wants `opening` shown; returns what to open now: it, once the app has been active, or nothing.
    public mutating func request(_ opening: ShellOpening) -> [ShellOpening] {
        guard !asked.contains(opening) else { return [] }
        asked.append(opening)
        guard hasBeenActive else {
            pending.append(opening)
            return []
        }
        return [opening]
    }

    /// The app became active (`applicationDidBecomeActive`); returns what was waiting, the first time only.
    public mutating func becameActive() -> [ShellOpening] {
        guard !hasBeenActive else { return [] }
        hasBeenActive = true
        defer { pending = [] }
        return pending
    }
}

// MARK: Main window section and plan

/// What the main window shows: a section, and in Plans, a plan.
public struct MainRoute: Sendable, Equatable {
    public var section: MainSection
    public var planID: UUID?

    public init(section: MainSection, planID: UUID? = nil) {
        self.section = section
        self.planID = planID
    }

    /// A new main window asked for nothing in particular.
    public static let initial = MainRoute(section: .plans)
}

/// What the main window shows after a request for `section` and `planID` (nil when not asked for). `open` is what
/// an open window shows, nil when there is none.
/// - Nothing asked for: an open window keeps what it shows (a reopen brings it forward unchanged); a new one
///   starts at `initial` (Plans, or the section last viewed).
/// - A plan asked for: that plan, in `section` or Plans.
/// - Only a section asked for: that section, with no plan selected.
/// `initial` is what a new window starts at when asked for nothing: the section last viewed.
public func mainRoute(
    open: MainRoute?, section: MainSection?, planID: UUID?, initial: MainRoute = .initial
) -> MainRoute {
    if section == nil, planID == nil { return open ?? initial }
    return MainRoute(section: section ?? .plans, planID: planID)
}

/// Where a request to show a plan in the main window's Plans comes from (Task 14c).
public enum PlanRequestSource: Sendable, Equatable {
    /// The user picked the plan in the sidebar.
    case sidebarPick
    /// A route into the main window: the menu's plan line or "Add…" (a plan), or a reopen (none).
    case route(planID: UUID?)
}

/// Whether the request opens the plan on its first tab, the Overview, when it names no tab of its own: a plan
/// picked or asked for does; a route that asks for no plan keeps the tab shown (review minor 4).
public func planRequestLandsOnFirstTab(_ source: PlanRequestSource) -> Bool {
    switch source {
    case .sidebarPick: true
    case .route(let planID): planID != nil
    }
}

// MARK: Open at login

/// Open at login is on only when `SMAppService.mainApp` is `enabled`. `requiresApproval` means the user
/// switched Restorey off in System Settings → General → Login Items, so it won't open at login.
public func loginItemIsEnabled(_ status: AgentServiceStatus) -> Bool { status == .enabled }

public enum LoginItemChange: Sendable, Equatable {
    case none
    case register
    case unregister
}

/// What switching open at login to `enable` does from `status`. Never a call that can only fail: registering
/// an enabled app or unregistering one that isn't registered (`kSMErrorJobNotFound`). Registering again from
/// `requiresApproval` is allowed: it leaves the user's switch in Login Items as it is.
public func loginItemChange(from status: AgentServiceStatus, enable: Bool) -> LoginItemChange {
    switch (status, enable) {
    case (.enabled, true), (.notRegistered, false), (.notFound, false): .none
    case (.notRegistered, true), (.notFound, true), (.requiresApproval, true): .register
    case (.enabled, false), (.requiresApproval, false): .unregister
    }
}

// MARK: One window per kind

/// The open windows, at most one per key. The router asks for a key's window, makes one only when none is
/// open, and forgets it when it closes, so the next request makes a fresh one (a closed recovery kit's
/// secrets go with its window).
@MainActor
public final class WindowSlots<Key: Hashable, Window: AnyObject> {
    private var windows: [Key: Window] = [:]

    public init() {}

    /// The open window for `key`, or a new one from `make`. `isNew` tells the caller whether to set it up.
    public func window(for key: Key, make: () -> Window) -> (window: Window, isNew: Bool) {
        if let open = windows[key] { return (open, false) }
        let made = make()
        windows[key] = made
        return (made, true)
    }

    public func openWindow(for key: Key) -> Window? { windows[key] }

    /// Forgets `window` if it is the one held for `key`; a stale close of a replaced window is ignored.
    public func closed(_ window: Window, for key: Key) {
        if windows[key] === window { windows[key] = nil }
    }
}

/// File ▸ Show restic Commands… in the menu bar: the keyboard way to the Restore Files window's restic commands, which
/// otherwise open from a backup's context menu (which the menu bar lists too, HIG "Context menus"), its VoiceOver
/// action, or the button shown when a backup's contents can't be read. ⌥⌘R: free in the app's menus, and not one of
/// macOS's standard shortcuts (⌘R reloads in some apps; ⇧⌘R opens AirDrop in Finder). The title is the context menu's
/// own, ellipsis included, as the sheet asks for Touch ID or the password before it shows passwords and keys.
public enum ResticCommandsMenuItem {
    public static let title = RestoreBrowser.showCommandsTitle
    /// With Option and Command (the modifiers are AppKit's, so set where the item is made).
    public static let keyEquivalent = "r"

    /// The backup the item shows the commands for, exactly as the context menu does for the row clicked
    /// (`RestoreFilesModel.showCommands(for:)`): the one chosen in the Restore Files window, while that window is key
    /// and its sheet isn't already up. Nil dims the item.
    public static func backup(keyWindow: AppWindowKind?, chosen: String?, sheetShown: Bool) -> String? {
        guard keyWindow == .restoreFiles, !sheetShown else { return nil }
        return chosen
    }
}
