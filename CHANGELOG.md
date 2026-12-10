# Changelog

All notable changes to Restorey are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and version numbers follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). A release's notes are its section below.

## [0.2.0] - 2026-12-11

Restoring without Terminal: Restore Files now restores from the app, and lets you browse a backup and tick what you
want. Still an alpha, for Apple silicon Macs running macOS 27. Don't rely on it as your only backup yet.

### Added

- Restore Files lists the repository's backups for the plan's host label by date and time, with each one's folders and
  who made it (this plan, before this plan, or another install or plan). The list arrives in a few seconds whatever
  else is running, and a list the window has already had shows at once while it is checked for newer backups.
- Restore Files shows the chosen backup's contents in macOS's own column browser, so they look, scroll and resize as
  Finder's, with Finder's keys: arrows within and between columns, type-to-select, Space to tick, Return into a
  folder. Every folder and file has a tick box (mixed when only some of a folder is ticked) and the system's icon for
  its kind. A file's row shows its size and date when its name leaves room; a name too long for the column is
  shortened in the middle, and the file's tooltip has its full name, size and date.
- A backup's contents are read from restic once, about a minute for a home folder, with a progress bar and a
  percentage, then kept, so the backup opens at once after that. The backup opened most recently is also kept in
  memory while the app runs. When the contents can't be read, the window says so, with Try Again and the restic
  commands beside it.
- Search finds items by name anywhere in the chosen backup.
- Hidden items (names beginning with a dot) are shown dimmed with the tooltip "Hidden item", and "Show hidden items"
  beside the search field leaves them out of the columns and the search. Ticking a folder still restores them.
- Restore to Downloads restores everything ticked, up to 1,000 separate items, into one new folder in Downloads, laid
  out from the folder they share, with progress and Cancel Restore. Ticking the top is everything. Nothing on the Mac
  is replaced. Each ticked item is checked for afterwards; one that didn't arrive is listed, and a restore that didn't
  bring everything back leaves its folder marked "(incomplete)". A restore runs in the background process, waits its
  turn with the plan's backups, is in History, and raises no backup alert. One that was running when the Mac restarted
  is reported once, by a notification, on the next start.
- "Keep new backups ready to browse" in Settings ▸ General (off by default) reads each backup's contents as soon as
  it finishes, so Restore Files opens it at once. It costs about a minute after each backup of a home folder.
- File ▸ Show restic Commands… (⌥⌘R) in the menu bar opens the restic commands for the backup chosen in Restore
  Files. It is dimmed unless the Restore Files window is in front with a backup chosen.

### Changed

- The restic commands, which were all Restore Files showed, are now in a sheet: Show restic Commands… on a backup's
  context menu (VoiceOver has it in the row's Actions), in the File menu, or beside the line shown when a backup's
  contents can't be read. The commands restore the backup you chose, by its ID, and a second restores one folder from
  it. They, and the recovery kit's, are otherwise unchanged.
- Clear… beside restic's cache in Settings ▸ General also removes the backup listings Restore Files keeps, and the
  size shown includes them.
- Pause Backups and Cancel Backup leave Restore Files alone: they don't stop a list of backups being fetched or a
  backup's contents being read.

### Fixed

- At login the menu bar icon could show the error badge and the menu "Backups aren’t running" for about 11 seconds,
  because Restorey had started before macOS started its background process. Until the background process first
  answers, Restorey now says "Connecting to Restorey’s background process…" for up to 30 seconds, and only then that
  backups aren't running. Once it has answered, a background process that stops is still reported as before.
- The upload speed test could, rarely, wait forever after the test tool had already exited, and backups to a
  networked repository then waited behind it. It now learns of the tool's exit as it happens.
- A plan whose "Back up anyway" list holds a path that doesn't start with `/` (possible only by editing
  `config.json` by hand) is now reported as a problem with the plan, naming the entry. Before, every backup of that
  plan failed with restic's error.
- A secret followed at once by a combining mark or variation selector is removed from logs and failure pings on
  the fallback path too, and a secret that is another secret plus such a mark is removed whole.
- An `rclone:` repository address that carries credentials as rclone's own parameters
  (`rclone::sftp,host=…,pass=…:path`) no longer shows them in Copy as restic Command or in a diagnostic report: every
  parameter's value is hidden.

### Security

- The backup listings Restore Files keeps in `~/Library/Caches` (the name, size and date of everything backed up) are
  encrypted with AES-256-GCM under a key per plan kept in the Keychain, and only the background process opens them.
  The app never reads the key, but could: the app and the background process share a Keychain access group, so the
  encryption doesn't protect the listings from code running inside Restorey.

## [0.1.0] - 2026-12-03

The first release: an alpha, for Apple silicon Macs running macOS 27. Don't rely on it as your only backup yet.

### Added

- A menu bar app that shows the state of every backup plan, with live progress, Back Up Now, Pause, Resume and Cancel Backup.
- Backups run from a background agent, so they keep running with the app closed and catch up after sleep.
- Several independent backup plans, each with its own repository, folders, schedule, retention and upload limit.
- Setup that takes a plan from nothing to its first backup: Full Disk Access, where backups go (B2, S3, a folder or drive, or any other restic location), the repository password, a recovery kit, what to back up and the schedule.
- Adopting an existing restic repository, keeping its history.
- A recovery kit and a Restore Files window with the restic commands that restore a plan's files, behind Touch ID or your login password.
- A main window with each plan's settings (Overview, Folders, Schedule, Storage, Retention and History) and a History of every run, with its log.
- Retention with hourly, daily, weekly and monthly counts, prune, and a weekly `restic check` of each repository.
- Alerts when backups fail or stop: macOS notifications, a Healthchecks-style check-in URL, and "no successful backup in N days".
- Network rules: a shared upload limit, skipping backups on a phone hotspot or in Low Data Mode, and Wi-Fi networks to skip.
- Shortcuts and Spotlight actions: Back Up Now, Pause Backups, Cancel Backup, Resume Backups and Get Last Backup.
- Files that exist only in iCloud are skipped and counted, and the plan says so.
- Copy as restic Command (a plan's Overview in the main window) copies a plan's backup as a Terminal command, with the secrets as placeholders.
- Create Diagnostic Report (Help menu and Settings ▸ General) saves a zip of the logs, crash reports and plans where you choose, and sends nothing.
- Clear restic's cache (Settings ▸ General), refused while restic is running.
