# How long backups take now

Measured 22 Dec 2026 from the release app's run logs (`~/Library/Logs/Restorey/runs/`), with the owner's go-ahead.
The scripts read only timings and counts from fixed-format lines (`Summary:`, `restic used …`, `After …: looked at …`)
and print no log line, because other lines hold the names of the owner's files.

## What was measured

73 completed backups, 6 to 22 Dec 2026 (UTC stamps), by the installed release app (which version ran each backup
was not read). One plan, backing up every 4 hours, about 1.05 to 1.2 million files. All but the first ran with
`--no-scan`.

| Measure | Elapsed |
|---|---|
| Fastest | 232 s (3 min 52 s) |
| Median | 301 s (5 min 1 s) |
| Mean | 469 s (7 min 49 s) |
| 90th percentile | 609 s (10 min 9 s) |
| Longest | 7,206 s (2 h 0 min), a run that added 73 GB |

| Elapsed | Runs |
|---|---|
| Under 5 minutes | 35 |
| 5 to 10 minutes | 27 |
| Over 10 minutes | 11 |

restic's processor time: lowest 199 s, median 242 s.

## What skipping unchanged folders could save

The fastest runs write under 100 MB and still take about 3 min 50 s, with about 3 min 20 s of processor time. That is
close to the cost of walking the files and checking each one, and it is the most a perfect "skip unchanged folders"
could remove: about 4 minutes a run, six runs a day.

restic walks, reads and uploads at the same time, so a run cannot be split into phases that add up. The figure above
is a ceiling, not a measurement of the walk.

The 32-minute backup of 24 Nov 2026 that started this work was an hourly run of the dev build on stock restic 0.19.1,
over about 1.66 million files, before the Spotlight lookup, about 1,000 exclude patterns, about 1.1 GB of folder
listings per run and restic's counting walk were removed. It is not a baseline for today's app.

## The runs over 10 minutes

Progress samples (taken every 5 minutes) for the 11 slow runs show two patterns:

- **The whole walk ran slowly.** A normal run looks at all 1.1 million files inside 4 to 5 minutes. Slow runs had
  looked at 550,000 to 900,000 after 5 minutes. Nine of the eleven fall between 13 and 17 Dec.
- **Stalls on large files.** Some runs stop advancing in files while the bytes looked at keep rising, for example
  424,000 files at both 10 and 15 minutes on 14 Dec. In the 2-hour run of 18 Dec the count moved by about 30 files
  every 5 minutes for 80 minutes while it read and uploaded large files.

No slow run logged an error line.

Not explained: why the walk ran slowly from 13 to 17 Dec. RestoreyDev was backing up to the same repository on the
same Mac for part of that time and was stopped on 16 Dec; that would compete for disk and processor, but the logs
read here do not show it, and several slow runs came after it was stopped.

## Conclusion

Skipping unchanged folders would save at most about 4 minutes of background time a run, at the risk of a changed
folder being left out of a backup without anyone noticing. On 22 Dec 2026 the owner agreed not to design it now. The
research in [2026-11-25-fsevents-change-detection.md](2026-11-25-fsevents-change-detection.md) and
[2026-12-22-time-machine-change-detection.md](2026-12-22-time-machine-change-detection.md) stands if the question
comes back, for example for a much larger file count or an hourly schedule.
