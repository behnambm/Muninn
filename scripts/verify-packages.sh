#!/bin/bash
# Inspect packages, not a substitute for the two-device radio test.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
out="$root/dist"
android_tools="${ANDROID_HOME:-$HOME/Library/Android/sdk}/build-tools/${BUILD_TOOLS_VERSION:-36.0.0}"
"$android_tools/apksigner" verify --verbose "$out/Muninn.apk"
badging="$("$android_tools/aapt" dump badging "$out/Muninn.apk")"
[[ "$badging" == *"package: name='com.muninn'"* && "$badging" == *"application-label:'Muninn'"* ]]
permissions="$("$android_tools/aapt" dump permissions "$out/Muninn.apk")"
for perm in BLUETOOTH_SCAN BLUETOOTH_CONNECT RECEIVE_SMS FOREGROUND_SERVICE FOREGROUND_SERVICE_CONNECTED_DEVICE POST_NOTIFICATIONS; do [[ "$permissions" == *"android.permission.$perm'"* ]]; done
for perm in READ_SMS SEND_SMS ACCESS_FINE_LOCATION READ_LOGS READ_EXTERNAL_STORAGE MANAGE_EXTERNAL_STORAGE INTERNET; do [[ "$permissions" != *"android.permission.$perm'"* ]]; done
printf '%s\n' "$permissions"
/usr/bin/hdiutil verify "$out/Muninn.dmg"
mountpoint="$(mktemp -d "${TMPDIR:-/tmp}/muninn-verify.XXXXXXXX")"
mounted=false
cleanup() {
    if "$mounted"; then /usr/bin/hdiutil detach "$mountpoint" || return; fi
    case "$mountpoint" in "${TMPDIR:-/tmp}"/muninn-verify.????????) rmdir "$mountpoint" ;; esac
}
trap cleanup EXIT
/usr/bin/hdiutil attach -readonly -nobrowse -mountpoint "$mountpoint" "$out/Muninn.dmg"
mounted=true
app="$mountpoint/Muninn.app"
[[ "$(readlink "$mountpoint/Applications")" == /Applications ]]
[[ -x "$app/Contents/MacOS/Muninn" ]]
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$app"
cmp "$root/assets/Muninn.icns" "$app/Contents/Resources/Muninn.icns"
cmp "$root/macos/Resources/MenuBarCrowTemplate.pdf" "$app/Contents/Resources/MenuBarCrowTemplate.pdf"
ext="$app/Contents/PlugIns/MuninnContent.appex"
[[ -x "$ext/Contents/MacOS/MuninnContent" ]]
/usr/bin/codesign --verify --strict "$ext"
python3 - "$app/Contents/Info.plist" "$ext/Contents/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as f: host = plistlib.load(f)
with open(sys.argv[2], 'rb') as f: extension = plistlib.load(f)
assert extension['CFBundleVersion'] == host['CFBundleVersion']
assert extension['CFBundleIdentifier'].startswith(host['CFBundleIdentifier'] + '.')
config = extension['NSExtension']
assert config['NSExtensionPointIdentifier'] == 'com.apple.usernotifications.content-extension'
assert set(config['NSExtensionAttributes']['UNNotificationExtensionCategory']) == {'MUNINN_CODE', 'MUNINN_MESSAGE'}
print('Verified packaged Mac version', host['CFBundleShortVersionString'], 'and notification categories.')
PY
(cd "$out" && shasum -a 256 Muninn.apk Muninn.dmg)
