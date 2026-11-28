#!/bin/bash
# Package the existing, signed build without launching or installing it.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
app="$root/macos/build/Muninn.app"
out="$root/dist"
[[ -x "$app/Contents/MacOS/Muninn" ]] || { printf 'Build the app with ./macos/build.sh first.\n' >&2; exit 1; }
/usr/bin/codesign --verify --deep --strict "$app"
mkdir -p "$out"
# Unique temporary staging; never package other files from the repository.
work="$(mktemp -d "${TMPDIR:-/tmp}/muninn-dmg.XXXXXXXX")"
cleanup() { case "$work" in "${TMPDIR:-/tmp}"/muninn-dmg.????????) [[ -d "$work" && ! -L "$work" ]] && /bin/rm -rf -- "$work" ;; esac; }
trap cleanup EXIT
mkdir "$work/stage"
/usr/bin/ditto "$app" "$work/stage/Muninn.app"
ln -s /Applications "$work/stage/Applications"
/usr/bin/hdiutil create -volname Muninn -srcfolder "$work/stage" -fs HFS+ -format UDZO "$work/Muninn.dmg"
/usr/bin/hdiutil verify "$work/Muninn.dmg"
/usr/bin/install -m 644 "$work/Muninn.dmg" "$out/Muninn.dmg"
printf 'Packaged %s\n' "$out/Muninn.dmg"
