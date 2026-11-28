#!/bin/bash
# No dependency resolver or signing identity required. Run with Apple's Xcode selected.
set -euo pipefail
cd "$(dirname "$0")"
arch="${ARCH:-$(uname -m)}"
case "$arch" in arm64|x86_64) ;; *) echo 'ARCH must be arm64 or x86_64' >&2; exit 2;; esac
app="$PWD/build/Muninn.app"
icon='../assets/Muninn.icns'
test -s "$icon" || { echo 'Required icon missing: assets/Muninn.icns' >&2; exit 1; }
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$PWD/build/module-cache"
xcrun --sdk macosx swiftc -swift-version 5 -O -parse-as-library -target "${arch}-apple-macos13.0" -module-cache-path "$PWD/build/module-cache" -module-name Muninn Muninn/App/{Main,MenuBarIcon,MuninnTheme}.swift Muninn/Pairing/{Session,KeychainStore}.swift Muninn/Transport/BLE/{LinkState,ConnectionJournal,Peripheral}.swift Muninn/History/SQLiteMessageStore.swift Muninn/Notifications/{CodePattern,TestNotifications}.swift -lsqlite3 -o "$app/Contents/MacOS/Muninn"
plutil -lint Info.plist
install -m 644 Info.plist "$app/Contents/Info.plist"
install -m 644 "$icon" "$app/Contents/Resources/Muninn.icns"
install -m 644 Resources/MenuBarCrowTemplate.pdf "$app/Contents/Resources/MenuBarCrowTemplate.pdf"
ext="$app/Contents/PlugIns/MuninnContent.appex"
mkdir -p "$ext/Contents/MacOS"
xcrun --sdk macosx swiftc -swift-version 5 -O -application-extension -parse-as-library -target "${arch}-apple-macos13.0" -module-cache-path "$PWD/build/module-cache" -module-name MuninnContent -Xlinker -e -Xlinker _NSExtensionMain NotificationContent/NotificationViewController.swift -o "$ext/Contents/MacOS/MuninnContent"
plutil -lint NotificationContent/{Info,entitlements}.plist
install -m 644 NotificationContent/Info.plist "$ext/Contents/Info.plist"
codesign --force --sign - --timestamp=none --entitlements NotificationContent/entitlements.plist "$ext"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
printf '%s\n' "$app"
