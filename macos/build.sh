#!/bin/bash
# No dependency resolver or signing identity required. Run with Apple's Xcode selected.
set -euo pipefail
cd "$(dirname "$0")"
arch="${ARCH:-$(uname -m)}"
case "$arch" in
    arm64) rust_target=aarch64-apple-darwin ;;
    x86_64) rust_target=x86_64-apple-darwin ;;
    *) echo 'ARCH must be arm64 or x86_64' >&2; exit 2 ;;
esac
app="$PWD/build/Muninn.app"
icon='../assets/Muninn.icns'
noise_crate="$PWD/../protocol/noise-bridge"
noise_lib="$noise_crate/target/$rust_target/release/libmuninn_noise_bridge.a"
test -s "$icon" || { echo 'Required icon missing: assets/Muninn.icns' >&2; exit 1; }
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$PWD/build/module-cache"
export MACOSX_DEPLOYMENT_TARGET=13.0
export CARGO_TARGET_DIR="$noise_crate/target"
cargo build --manifest-path "$noise_crate/Cargo.toml" --release --target "$rust_target"
app_sources=(
    Muninn/App/{Main,AppDelegate,ApplicationContainer,DashboardWindowController,MenuBarController,AppModels,DashboardModel,MenuBarIcon,MuninnTheme}.swift
    Muninn/Features/{Dashboard/DashboardView,Home/HomeView,Messages/MessagesSection,Settings/SettingsView,Pairing/PairingViews}.swift
    Muninn/Infrastructure/{Clipboard/ClipboardClient,Preferences/DashboardPreferences,RuntimeInfo/RuntimeInfoProvider,History/InMemoryMessageStore}.swift
    Muninn/Domain/Messages/MessageModels.swift
    Muninn/Domain/Pairing/{PairingModels,RecordCipher}.swift
    Muninn/Pairing/{Session,KeychainStore,QrPairPayload,PairInvitation,PairingProtocol,NoiseBridge,MacPairing,NoiseKeychainStore,QRCodeRenderer}.swift
    Muninn/Transport/BLE/{LinkState,ConnectionJournal,Peripheral,RecordBuffer}.swift
    Muninn/History/SQLiteMessageStore.swift
    Muninn/Notifications/{CodePattern,TestNotifications}.swift
)
xcrun --sdk macosx swiftc -swift-version 5 -O -parse-as-library -target "${arch}-apple-macos13.0" -module-cache-path "$PWD/build/module-cache" -I "$noise_crate/include" -module-name Muninn "${app_sources[@]}" "$noise_lib" -lsqlite3 -lc -lm -liconv -o "$app/Contents/MacOS/Muninn"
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
