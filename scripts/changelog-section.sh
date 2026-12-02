#!/usr/bin/env bash
# changelog-section.sh <version> [changelog]
# Prints the body of the changelog's "## [<version>]" section: the lines after its heading, up to the next "## ["
# heading (or a link reference such as "[0.1.0]: https://…"), without leading or trailing blank lines. A release's
# notes are this text. The changelog is CHANGELOG.md at the repository's top unless a file is given (a relative path is
# from the current folder). Exits 1 with a message when the section is missing, empty, or holds only sub-headings.
set -euo pipefail

[[ ($# -eq 1 || $# -eq 2) && -n "$1" ]] || { echo "usage: changelog-section.sh <version> [changelog]" >&2; exit 2; }
version="$1"
file="${2:-}"
if [[ -n "$file" && "$file" != /* ]]; then file="$PWD/$file"; fi
cd "$(dirname "$0")/.."
file="${file:-CHANGELOG.md}"
name=$(basename "$file")
[[ -f "$file" ]] || { echo "error: $file not found" >&2; exit 1; }

# index() is a literal match, so the version's dots match only dots, and the closing bracket stops 0.1.0 matching 0.1.01
# or 0.1.0-beta.
section=$(awk -v heading="## [$version]" '
  index($0, heading) == 1 { found = 1; print "found"; next }
  found && (/^## \[/ || /^\[[^]]+\]: /) { exit }
  found { print "line " $0 }
' "$file")

if [[ "$section" != found* ]]; then
  echo "error: $name has no section for $version (a heading starting '## [$version]')" >&2
  exit 1
fi
# Drop the marker and the prefixes, then the leading and trailing blank lines.
body=$(sed -e '1d' -e 's/^line //' <<<"$section" | awk '
  NF { while (blanks > 0) { print ""; blanks-- } started = 1; print; next }
  started { blanks++ }
')
if [[ -z "$body" ]]; then
  echo "error: $name's section for $version is empty" >&2
  exit 1
fi
# Sub-headings (### Added) with nothing under them say nothing about the release. A heading is #s then a space, as
# Markdown has it, so an entry such as "#12 …" is still an entry.
if ! grep -qvE '^[[:space:]]*(#+[[:space:]]|#+$|$)' <<<"$body"; then
  echo "error: $name's section for $version has no entries" >&2
  exit 1
fi
printf '%s\n' "$body"
