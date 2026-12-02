#!/usr/bin/env bash
# changelog-section.sh <version>
# Prints the body of CHANGELOG.md's "## [<version>]" section: the lines after its heading, up to the next "## ["
# heading (or a link reference such as "[0.1.0]: https://…"), without leading or trailing blank lines. A release's
# notes are this text. Exits 1 with a message when the section is missing or has nothing in it.
set -euo pipefail
cd "$(dirname "$0")/.."

[[ $# -eq 1 && -n "$1" ]] || { echo "usage: changelog-section.sh <version>" >&2; exit 2; }
version="$1"
[[ -f CHANGELOG.md ]] || { echo "error: CHANGELOG.md not found" >&2; exit 1; }

# index() is a literal match, so the version's dots match only dots, and the closing bracket stops 0.1.0 matching 0.1.01.
section=$(awk -v heading="## [$version]" '
  index($0, heading) == 1 { found = 1; print "found"; next }
  found && (/^## \[/ || /^\[[^]]+\]: /) { exit }
  found { print "line " $0 }
' CHANGELOG.md)

if [[ "$section" != found* ]]; then
  echo "error: CHANGELOG.md has no section for $version (a heading starting '## [$version]')" >&2
  exit 1
fi
# Drop the marker and the prefixes, then the leading and trailing blank lines.
body=$(sed -e '1d' -e 's/^line //' <<<"$section" | awk '
  NF { while (blanks > 0) { print ""; blanks-- } started = 1; print; next }
  started { blanks++ }
')
if [[ -z "$body" ]]; then
  echo "error: CHANGELOG.md's section for $version is empty" >&2
  exit 1
fi
printf '%s\n' "$body"
