import AppKit
import Foundation
import Observation
import RestoreyCore

/// One opening of the Restore Files window (UI design §5; design of 8 Dec 2026): the plan's backups by date, the
/// chosen one's contents to browse and tick (`RestoreBrowser`: the agent reads them into an encrypted listing and
/// sends its compressed contents, parsed here off the main actor), a restore of what is ticked into a new folder in Downloads (or, while the contents can't be
/// shown, of a path typed in `RestoreForm`; the agent runs it and this window shows its progress and ending from the
/// agent's status), and, for those who want them, a plan's restic restore commands
/// (`RestoreCommands`), masked. "Show Passwords and Keys" keeps them shown until hidden, the window stops being key
/// or closes; holding Option shows them while held (`SecretReveal`). The copy buttons copy the real command.
/// The first reveal or copy of a secret asks for Touch ID or the login password, once per opening, and only then
/// are the plan's secrets fetched (the agent's `recoveryKit`). They are held for the plan shown and go when
/// another plan is picked and when the window closes (`close`).
@MainActor
@Observable
final class RestoreFilesModel {
    var planID: UUID {
        didSet {
            guard planID != oldValue else { return }
            dropSecrets()
            // A list being fetched for the plan shown before answers for that plan, and is ignored.
            snapshots = RestoreSnapshotList(planID: planID, kept: listCache.lists[planID])
            restoreProblem = nil
            // Another plan is another repository: nothing of this one's ticks or place carries over.
            stopReadingContents()
            browser = RestoreBrowser(home: NSHomeDirectory(), locale: .current)
        }
    }
    /// The chosen backup's contents, ticks and search.
    private(set) var browser = RestoreBrowser(home: NSHomeDirectory(), locale: .current)
    /// The path to restore while the browser can't show the contents.
    var form = RestoreForm()
    /// Why the last press of Restore or Cancel didn't take, in the agent's words.
    private(set) var restoreProblem: String?
    /// A press of Restore or Cancel is on its way to the agent.
    private(set) var askingAgent = false
    /// The restic commands are shown (the disclosure is open).
    var commandsShown = false
    /// The plan's backups to choose from (`loadSnapshots`); the commands restore the one chosen.
    private(set) var snapshots: RestoreSnapshotList
    /// What shows: the button's kept reveal and Option's peek.
    private(set) var reveal = SecretReveal()
    private(set) var working = false
    private(set) var problem: String?
    private(set) var copied: String?

    /// The owner was confirmed in this opening: the button no longer asks.
    private(set) var authenticated = false
    /// The owner declined (or the Mac couldn't ask) in this opening: Option no longer prompts by itself.
    private(set) var declined = false
    @ObservationIgnored private var secrets: RecoveryKitSecrets?
    /// The opening: bumped by `dropSecrets` (the plan changed or the window closed). Taken before a prompt and checked
    /// before and after the fetch, so a closed opening never asks the agent and a late answer is thrown away.
    @ObservationIgnored private var generation = 0
    /// Observed copy of whether the secrets for the plan shown are here.
    private(set) var hasSecrets = false
    @ObservationIgnored private let supervisor: AgentSupervisor
    /// Bumped when the backup chosen changes, the plan changes or the window closes: an answer for an earlier one is
    /// dropped (the browser also checks the snapshot ID).
    @ObservationIgnored private var contentsGeneration = 0
    /// The window's requests to the agent to read contents not yet answered, so a change of backup or a close stops
    /// the read (`cancelIndexing`) only when there is one of the window's to stop.
    @ObservationIgnored private var windowReads = 0
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// The rows' date formatters, made once for the opening.
    @ObservationIgnored let rowFormat = RestoreBrowser.RowFormat(calendar: .current, locale: .current, now: Date())
    /// The window's key state, fed by `OptionKeyMonitor`, for the reveal's wait.
    @ObservationIgnored private let keyWaiter = KeyWaiter()

    /// The lists the window has had, kept for as long as the app runs: reopening the window, or coming back to a
    /// plan, shows its list at once while the fresh one is fetched.
    @ObservationIgnored private let listCache: SnapshotListCache

    init(planID: UUID, supervisor: AgentSupervisor, listCache: SnapshotListCache) {
        self.planID = planID
        self.listCache = listCache
        self.snapshots = RestoreSnapshotList(planID: planID, kept: listCache.lists[planID])
        self.supervisor = supervisor
    }

    /// Every plan with commands to give: all but an unfinished one, which has no confirmed kit and may have no
    /// repository yet (as the menu's Restore Files… lists them).
    var plans: [Plan] {
        (supervisor.lastKnownStatus?.plans ?? []).filter { $0.setupState != .unfinished }.map(\.plan)
    }

    var plan: Plan? { plans.first { $0.id == planID } }
    var statusKnown: Bool { supervisor.lastKnownStatus != nil }

    var commands: [RestoreCommands.Command] {
        guard let plan else { return [] }
        return RestoreCommands.make(
            plan: plan, secrets: hasSecrets ? secrets?.secrets ?? [] : [],
            snapshot: snapshots.chosen(calendar: .current, locale: .current))
    }

    /// The list's rows, in local time, with folders named against this Mac's home folder.
    var snapshotRows: [RestoreSnapshotList.Row] {
        snapshots.rows(home: NSHomeDirectory(), calendar: .current, locale: .current)
    }

    /// A backup of the plan shown is running, so the list, which waits its turn in the repository's queue, follows it.
    var backupRunning: Bool {
        guard let status = supervisor.lastKnownStatus?.plans.first(where: { $0.plan.id == planID }) else { return false }
        if case .running = status.phase { return true }
        return false
    }

    // MARK: Restoring from the app

    private var planStatus: PlanStatus? {
        supervisor.lastKnownStatus?.plans.first { $0.plan.id == planID }
    }

    /// The plan's restore under way, waiting or running, as the agent's latest status has it.
    var restoreState: RestoreState? { planStatus?.restore }
    /// How the plan's newest restore ended. Shown until its next one starts, across closing the window.
    var lastRestore: RestoreReport? { planStatus?.lastRestore }

    /// The ticked items once the browser shows the chosen backup's contents; the path field until then, and when they
    /// can't be shown. A browser still showing the backup chosen before answers `noBackup` for the new one.
    private var formSelection: Result<RestoreSelection, RestoreForm.Problem> {
        guard let entry = snapshots.chosenEntry else { return .failure(.noBackup) }
        if browser.tree != nil { return browser.selection(snapshotID: entry.id) }
        return form.selection(for: entry, home: NSHomeDirectory())
    }

    /// Why Restore can't be pressed as things stand, when there is something to point at.
    var formProblem: String? {
        if case .failure(let problem) = formSelection { problem.sentence } else { nil }
    }

    var canRestore: Bool {
        guard restoreState == nil, !askingAgent, case .success = formSelection else { return false }
        return true
    }

    var progressText: String? {
        restoreState.map { RestoreForm.progressText($0, backupRunning: backupRunning, locale: .current) }
    }

    var progressFraction: Double? { restoreState.flatMap(RestoreForm.fraction) }

    var ending: RestoreText.Ending? {
        guard restoreState == nil, let lastRestore else { return nil }
        return RestoreText.ending(lastRestore, locale: .current)
    }

    /// The items the last restore couldn't bring back, and how many more it didn't keep.
    var failedItems: (items: [RestoreFailedItem], more: Int)? {
        guard restoreState == nil, case .withFailures(_, let failed, let more)? = lastRestore?.ending else { return nil }
        return (failed, more)
    }

    /// Asks the agent to restore what the form says from the backup chosen. The agent names and makes the folder in
    /// Downloads; the answer is a status showing the restore waiting, and later statuses carry it on.
    func restore() async {
        guard canRestore, case .success(let selection) = formSelection, let snapshot = snapshots.chosenEntry else { return }
        askingAgent = true
        defer { askingAgent = false }
        restoreProblem = nil
        let request = RestoreRequest(planID: planID, selection: selection, snapshotTime: snapshot.time)
        if case .failure(let error) = await supervisor.connection.restore(request) {
            restoreProblem = Self.sentence(for: error)
        }
    }

    func cancelRestore() async {
        guard restoreState != nil, !askingAgent else { return }
        askingAgent = true
        defer { askingAgent = false }
        restoreProblem = nil
        if case .failure(let error) = await supervisor.connection.cancelRestore(planID) {
            restoreProblem = Self.sentence(for: error)
        }
    }

    /// A background process from before restoring existed doesn't know the request, and the call fails as unreachable
    /// or unreadable: the one thing that fixes it is said with the error.
    private static func sentence(for error: AgentCallError) -> String {
        let sentence = FormValidation.sentence(error.description)
        if case .refused = error { return sentence }
        return sentence + " If Restorey was just updated, quit it and open it again."
    }

    /// The open panel's choice: its path as the panel gave it, with no link followed, since a backup holds paths as
    /// they were written.
    func choose(_ url: URL) {
        form.path = url.path
    }

    func showInFinder() {
        guard let destination = lastRestore?.destination else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: destination)])
    }

    /// Asks the agent for the plan's backups, when the window opens and when the plan shown changes. No secret comes
    /// back and nothing asks for Touch ID. The answer is for the plan asked about: if another is shown by then, the
    /// list ignores it. An agent that can't be reached or doesn't know the request leaves the commands restoring the
    /// latest backup, with the sentence for why.
    func loadSnapshots() async {
        let asked = planID
        guard plan != nil else { return }
        switch await supervisor.connection.listSnapshots(asked) {
        case .success(let reply):
            listCache.lists[asked] = reply
            snapshots.arrived(.list(reply), for: asked)
        case .failure(let error): snapshots.arrived(.failed(FormValidation.sentence(error.description)), for: asked)
        }
    }

    func select(snapshot id: String) {
        snapshots.select(id)
    }

    // MARK: Browsing the backup chosen

    /// The line in place of the columns while the chosen backup's contents are read, from the agent's status.
    var contentsProgressText: String? {
        browser.progressText(supervisor.lastKnownStatus?.indexing)
    }

    /// The path field shows while the browser can't show the contents, so a restore by path never waits.
    var showsPathField: Bool { browser.tree == nil }

    /// Asks the agent for the chosen backup's contents (it reads them first when it has no listing of them), then parses
    /// them and builds the tree off the main actor: a home folder is 1.4 million entries. The listing on disk is
    /// encrypted and only the agent opens it; what comes back is its compressed contents, about 21 MB. Run whenever the backup
    /// chosen changes. A read the window asked for earlier is stopped first; any answer for a backup no longer chosen
    /// is dropped. About a minute for a home folder the first time; the agent keeps the file.
    func loadContents() async {
        guard let entry = snapshots.chosenEntry else { return }
        let planID = self.planID
        browser.backupChanged(to: entry.id)
        guard case .reading = browser.contents else { return }
        contentsGeneration += 1
        let generation = contentsGeneration
        if windowReads > 0 { _ = await supervisor.connection.cancelIndexing() }
        guard generation == contentsGeneration else { return }
        windowReads += 1
        let answer = await supervisor.connection.loadIndex(
            IndexRequest(planID: planID, snapshotID: entry.id, itemCount: entry.itemCount))
        windowReads -= 1
        guard generation == contentsGeneration else { return }
        let compressed: Data
        switch answer {
        case .failure(let error):
            browser.failed(FormValidation.sentence(error.description), for: entry.id)
            return
        case .success(let contents): compressed = contents
        }
        let snapshotID = entry.id
        let opened = await Task.detached(priority: .userInitiated) { () -> Result<BackupTree, SnapshotIndexError> in
            do throws(SnapshotIndexError) {
                return .success(BackupTree(try SnapshotIndex.parse(compressed: compressed, expecting: snapshotID)))
            } catch {
                return .failure(error)
            }
        }.value
        guard generation == contentsGeneration else { return }
        switch opened {
        case .success(let tree):
            browser.arrived(tree, for: snapshotID)
            // Text typed while the contents were read is searched for now.
            if browser.isSearching { search(after: .zero) }
        case .failure(let error):
            browser.failed(RestoreBrowser.sentence(for: error), for: snapshotID)
        }
    }

    /// Try Again, after the contents couldn't be had.
    func retryContents() {
        browser.retry()
        Task { await loadContents() }
    }

    /// Drops any answer still to come and stops the read the window asked for, if one is under way. A read the
    /// "keep new backups ready" setting started carries on: the agent stops only the window's.
    private func stopReadingContents() {
        contentsGeneration += 1
        searchTask?.cancel()
        guard windowReads > 0 else { return }
        let connection = supervisor.connection
        Task { _ = await connection.cancelIndexing() }
    }

    func open(_ node: BackupTree.Node) { browser.open(node) }
    func toggle(_ node: BackupTree.Node) { browser.toggle(node) }
    func reveal(_ node: BackupTree.Node) { browser.reveal(node) }

    /// The search field. Each change searches again after a pause in typing, off the main actor; only the newest
    /// search's answer is shown (`RestoreBrowser.searchFound`).
    var searchText: String {
        get { browser.searchText }
        set {
            guard newValue != browser.searchText else { return }
            browser.searchText = newValue
            search(after: Self.searchPause)
        }
    }

    static let searchPause: Duration = .milliseconds(250)

    private func search(after pause: Duration) {
        searchTask?.cancel()
        guard browser.isSearching, let tree = browser.tree, let snapshotID = browser.snapshotID else { return }
        let text = browser.searchText
        searchTask = Task { [weak self] in
            if pause > .zero {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled else { return }
            }
            let found = await Task.detached(priority: .userInitiated) { RestoreBrowser.search(tree, text) }.value
            guard !Task.isCancelled else { return }
            self?.browser.searchFound(found, for: text, in: snapshotID)
        }
    }

    var revealed: Bool { reveal.visible && hasSecrets }

    /// Holding Option asks for the owner only until they decline once: after that, Option alone never brings
    /// the prompt back in this opening, and the button or a copy does.
    func optionChanged(_ held: Bool) {
        reveal.optionChanged(held)
        if held, !hasSecrets, !declined { Task { await fetchSecrets() } }
    }

    /// "Show Passwords and Keys(…)" / "Hide Passwords and Keys". Showing asks for the owner first if this opening
    /// hasn't yet; approving keeps them shown. After a prompt the window gets the key back only once macOS gives the
    /// front back to Restorey (`OwnerAuthentication`), so the order is `RevealOrder`'s: ask, wait for the window to be
    /// back (up to `keyWait`), fetch, then show only if it is still key (fix round 3, N1). The opening is taken
    /// before the prompt, so a window closed (or a plan changed) during the prompt or the wait never fetches; `close`
    /// also ends the wait at once (fix round 4, I1).
    func revealButtonPressed() async {
        if reveal.kept {
            reveal.toggle()
            return
        }
        if hasSecrets {
            reveal.approvedByButton()
            return
        }
        guard !working else { return }
        working = true
        defer { working = false }
        let opening = generation
        let show = await RevealOrder.reveal(
            waiter: keyWaiter, prompts: !authenticated, timeout: Self.keyWait,
            isCurrent: { opening == self.generation },
            approve: { await self.authenticate(opening) },
            fetch: { await self.fetchFromAgent(opening) })
        if show { reveal.approvedByButton() }
    }

    /// How long a reveal waits for the window to be key again after the prompt.
    static let keyWait: Duration = .seconds(1)

    func resignedKey() {
        reveal.resignedKey()
        keyWaiter.resignedKey()
    }

    func becameKey() {
        reveal.becameKey()
        keyWaiter.becameKey()
    }

    /// Copies the real command, by title, so the caller's copy (which may be the revealed one) isn't held here. A
    /// command that can't be pasted (`pasteProblem`) is never copied: a secret's is known only after the fetch, and the
    /// window then shows its sentence.
    func copy(_ title: String) async {
        guard let command = commands.first(where: { $0.title == title }), command.pasteProblem == nil else { return }
        if command.needsSecrets {
            guard await fetchSecrets(), let current = commands.first(where: { $0.title == title }),
                current.pasteProblem == nil
            else { return }
            ConcealedPasteboard.copy(current.revealedText)
        } else {
            ConcealedPasteboard.copy(command.revealedText, concealed: false)
        }
        showCopied(title)
    }

    /// "Copied" for a moment; only the title is kept.
    private func showCopied(_ title: String) {
        copied = title
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if self?.copied == title { self?.copied = nil }
        }
    }

    /// Whether the plan's secrets are here, asking for the owner first if this opening hasn't yet.
    @discardableResult
    private func fetchSecrets() async -> Bool {
        if hasSecrets { return true }
        guard !working else { return false }
        working = true
        defer { working = false }
        let opening = generation
        guard await authenticate(opening) else { return false }
        return await fetchFromAgent(opening)
    }

    /// Asks for the owner if this opening hasn't yet. True once confirmed, while `opening` is still the one shown.
    private func authenticate(_ opening: Int) async -> Bool {
        guard opening == generation, let plan else { return false }
        problem = nil
        if !authenticated {
            let outcome = await OwnerAuthentication.confirm(
                reason: "show the restore commands for “\(plan.name)”", returningTo: .restoreFiles)
            // The window closed or another plan was picked while macOS asked: the answer, whichever it was, was for
            // that opening, so nothing of it (`declined`, `problem`) is kept for this one.
            guard opening == generation else { return false }
            switch outcome {
            case .confirmed:
                declined = false
            case .declined:
                declined = true
                problem = "The passwords and keys stay hidden until you use Touch ID or enter your login password."
                return false
            case .unavailable(let sentence):
                declined = true
                problem = sentence
                return false
            }
            authenticated = true
        }
        return true
    }

    /// Fetches the plan's secrets from the agent (the owner already confirmed), only while `opening` is still the
    /// one shown: a closed window or a changed plan asks for nothing, and an answer that comes after is dropped.
    private func fetchFromAgent(_ opening: Int) async -> Bool {
        guard opening == generation else { return false }
        if hasSecrets { return true }
        guard let plan else { return false }
        switch await supervisor.connection.recoveryKit(plan.id) {
        case .success(let reply):
            guard opening == generation, reply.plan.id == planID else { return false }
            secrets = reply
            hasSecrets = true
            return true
        case .failure(let error):
            guard opening == generation else { return false }
            problem = FormValidation.sentence(error.description)
            return false
        }
    }

    /// Ends the opening: secrets go, and a reveal waiting for the window stops waiting (`KeyWaiter.cancel`).
    private func dropSecrets() {
        generation += 1
        keyWaiter.cancel()
        secrets = nil
        hasSecrets = false
        problem = nil
        reveal.reset()
    }

    func close() {
        stopReadingContents()
        dropSecrets()
        authenticated = false
        declined = false
        reveal.reset()
    }
}

/// Each plan's list of backups as the Restore Files window last had it. In memory only: it holds snapshot IDs, times
/// and folder paths, no secret, and a list from before the app last started is fetched afresh.
@MainActor
final class SnapshotListCache {
    var lists: [UUID: SnapshotListReply] = [:]
}
