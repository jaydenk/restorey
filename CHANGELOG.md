# Changelog

All notable changes to Restorey are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and version numbers follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). A release's notes are its section below.

## [Unreleased]

### Added

- Restore Files lists the repository's backups for the plan's host label by date and time, with each one's folders and
  who made it (this plan, before this plan, or another install or plan). The restore command restores the one you
  choose, by its ID, and a second command restores one folder from it. When the list can't be had, the window gives
  the earlier commands, restoring the latest. The recovery kit's commands are unchanged.

- Restore Files restores from the app. Choose a backup and what to restore from it (below), and Restore to
  Downloads puts it in a new folder in Downloads, with progress, Cancel Restore and a list of anything that couldn't
  be restored. Nothing on the Mac is replaced; a restore that didn't bring everything back
  leaves its folder marked "(incomplete)". It runs in the background process, waits its turn with the plan's backups,
  is in History, and raises no backup alert.

- Restore Files shows the chosen backup's contents in Finder-style columns, with a tick box on every folder and file
  (mixed when only some of a folder is ticked) and a search of the backup by name. A backup's contents are read from
  restic once, about a minute for a home folder, then kept, so it opens at once after that. You can restore once they
  have been read: until then Restore to Downloads is off, with a line saying why, and when they can't be read the line
  says restic can restore the backup from Terminal, with Show restic Commands… beside it.
- One restore brings back everything ticked, up to 1,000 separate items, into one new folder in Downloads, laid out
  from the folder they share. Each ticked item is checked for afterwards, and one that didn't arrive is listed and
  marks the folder "(incomplete)".
- "Keep new backups ready to browse" in Settings ▸ General (off by default) reads each backup's contents as soon as
  it finishes, so Restore Files opens it at once. It costs about a minute after each backup of a home folder.

### Changed

- Show restic Commands… is also in the menu bar, under File, with the shortcut ⌥⌘R: it opens the restic commands for
  the backup chosen in Restore Files, so they can be reached from the keyboard. It is dimmed unless the Restore Files
  window is in front with a backup chosen.
- What to restore is ticked in the browser, not chosen as "One folder or file" or "Everything in this backup":
  ticking the top is everything. There is no path field or Choose… button: the browser is the only way to say what
  to restore.
- Clear… beside restic's cache in Settings ▸ General also removes the backup listings Restore Files keeps, and the
  size shown includes them. It stops a backup's contents being read rather than refusing.

- The list of backups in Restore Files no longer waits for a running backup: it arrives in a few seconds whatever
  else is running, and a list the window has already had shows at once while it is checked for newer backups.
- The restic commands in Restore Files are in a sheet, opened by Show restic Commands… on a backup's context menu (it
  chooses that backup; VoiceOver has it in the row's Actions), or by the button beside the line under the columns
  when a backup's contents can't be read. They, and the recovery kit, are unchanged.
- Restore Files' columns are macOS's own column browser, so they look, scroll and resize as Finder's, and the keys are
  Finder's: arrows within and between columns, type-to-select, Space to tick, Return into a folder. Each row shows the
  system's icon for its kind or file type, and a click on its tick box ticks without opening the folder. Before, the
  columns were hand-built: the left and right arrows did nothing, and they could be scrolled sideways past the end.
- While a backup's contents are read, Restore Files shows a progress bar and a percentage when the backup gave its own
  count (the count is the bar's tooltip), and points to "Keep new backups ready to browse" in Settings ▸ General, with
  a button to open it, while that is off.
- Hidden items (names beginning with a dot) are shown dimmed with the tooltip "Hidden item", and "Show hidden items"
  beside the search field leaves them out of the columns and the search. Ticking a folder still restores them.
- The backup opened most recently in Restore Files is kept in memory while the app runs, so reopening it is instant
  and asks the background process nothing; it is given back when macOS runs short of memory, and Clear… in Settings ▸
  General drops it with the listings on disk.
- A search in Restore Files that more typing has overtaken stops at once instead of running to the end, and a spinner
  shows by the field while one runs. How long each search took (never its text) and each stage of opening a backup's
  contents go to the app's log.

### Fixed

- A long name in Restore Files' columns was cut to a few letters ("A r…df") to make room for the file's size and date.
  The name now comes first: the date, then the size, are left out of a row when the name wouldn't fit beside them, a
  name too long for the column is shortened in the middle as in Finder, and a file's tooltip shows its full name, size
  and date. Widening the column brings them back.
- At login the menu bar icon could show the error badge and the menu "Backups aren’t running" for about 11 seconds,
  because Restorey had started before macOS started its background process. Until the background process first
  answers, Restorey now says "Connecting to Restorey’s background process…" for up to 30 seconds, and only then that
  backups aren't running. Once it has answered, a background process that stops is still reported as before.
- A backup whose Keychain read failed could lose that reason to a list of backups Restore Files fetched at the same
  time, and then show an ordinary failure retried every hour instead of "Couldn't read the backup keys from the
  Keychain". The reason now stays with the restic run it happened in.
- Clear… in Settings ▸ General stopped a backup's contents being read even when it then refused (for example while a
  backup ran). It now stops the read only when it goes ahead. A read Restore Files asks for during a clear waits for
  it instead of making it refuse with "A backup is running", and a list of backups being fetched refuses it with its
  own sentence.
- Pause Backups and Cancel Backup stopped the list of backups Restore Files was fetching, and Cancel Backup then said
  it had stopped a backup. They now leave the list alone.
- A restore that was running when the Mac restarted or the background process stopped was marked interrupted on the
  next start without a word. A notification now says so once, and where what had arrived is kept.
- A restore that hit a fatal error after some items had failed said "Restored N items; M couldn't be restored", as if
  the rest had arrived. It now says the restore failed, still lists the items that failed, and keeps what arrived in
  the folder marked "(incomplete)".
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
