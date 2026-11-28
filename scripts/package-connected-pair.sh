#!/bin/bash
# Package both sides of the reconnect protocol from one tested checkout.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
tools="$sdk/build-tools/${BUILD_TOOLS_VERSION:-36.0.0}"
(cd android && ./gradlew "$@" :app:testDebugUnitTest :app:assembleDebug)
./macos/test.sh
./scripts/test-interop.sh
./macos/build.sh
apk=android/app/build/outputs/apk/debug/app-debug.apk
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' macos/build/Muninn.app/Contents/Info.plist)
badging=$("$tools/aapt" dump badging "$apk")
[[ "$badging" == *"versionName='$version'"* ]] || { echo 'Android and Mac release versions differ. Not packaging.' >&2; exit 1; }
cert() { "$tools/apksigner" verify --print-certs "$1" | awk -F ': ' '/Signer #1 certificate SHA-256 digest:/ {print $2}'; }
signer=$(cert "$apk")
[[ -n "$signer" ]] || { echo 'Cannot verify new APK signer.' >&2; exit 1; }
if [[ -f dist/Muninn.apk && "$(cert dist/Muninn.apk)" != "$signer" ]]; then
    echo 'APK key differs from the previous package; an in-place update would fail. Use the original development signing key.' >&2; exit 1
fi
./scripts/package-mac.sh
install -m 644 "$apk" dist/Muninn.apk
./scripts/verify-packages.sh
printf 'Matched Android/macOS release %s verified.\n' "$version"
