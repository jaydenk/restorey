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

- Restore Files restores from the app. Choose a backup, then one folder or file (by path, or picked on this Mac) or
  everything, and Restore to Downloads puts it in a new folder in Downloads, with progress, Cancel Restore and a list
  of anything that couldn't be restored. Nothing on the Mac is replaced; a restore that didn't bring everything back
  leaves its folder marked "(incomplete)". It runs in the background process, waits its turn with the plan's backups,
  is in History, and raises no backup alert.

### Changed

- The list of backups in Restore Files no longer waits for a running backup: it arrives in a few seconds whatever
  else is running, and a list the window has already had shows at once while it is checked for newer backups.
- The restic commands in Restore Files are under "Show restic Commands". They, and the recovery kit, are unchanged.

### Fixed

- A plan whose "Back up anyway" list holds a path that doesn't start with `/` (possible only by editing
  `config.json` by hand) is now reported as a problem with the plan, naming the entry. Before, every backup of that
  plan failed with restic's error.
- A secret followed at once by a combining mark or variation selector is removed from logs and failure pings on
  the fallback path too, and a secret that is another secret plus such a mark is removed whole.
- An `rclone:` repository address that carries credentials as rclone's own parameters
  (`rclone::sftp,host=…,pass=…:path`) no longer shows them in Copy as restic Command or in a diagnostic report: every
  parameter's value is hidden.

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
