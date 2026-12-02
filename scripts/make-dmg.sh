#!/usr/bin/env bash
# make-dmg.sh <app> <dmg>
# A compressed, read-only DMG with the volume name "Restorey", holding the app and a link to /Applications, so the
# app can be dragged across in Finder. hdiutil only; no third-party tool. The DMG is unsigned: release.sh signs it.
set -euo pipefail

[[ $# -eq 2 && -d "$1" ]] || { echo "usage: make-dmg.sh <app> <dmg>" >&2; exit 2; }
APP="${1%/}"; DMG="$2"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/$(basename "$APP")"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "Restorey" -srcfolder "$STAGE" -format UDZO "$DMG"
