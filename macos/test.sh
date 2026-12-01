#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$(cd .. && pwd -P)"
mkdir -p build/test-module-cache

# Build the shared Rust Noise bridge for the host architecture.
export CARGO_HOME="${CARGO_HOME:-/tmp/muninn-cargo-home}"
export MACOSX_DEPLOYMENT_TARGET=13.0
arch="${ARCH:-$(uname -m)}"
case "$arch" in
    arm64) rust_target=aarch64-apple-darwin; swift_target=arm64-apple-macos13 ;;
    x86_64) rust_target=x86_64-apple-darwin; swift_target=x86_64-apple-macos13 ;;
    *) echo 'ARCH must be arm64 or x86_64' >&2; exit 2 ;;
esac
crate="$root/protocol/noise-bridge"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$crate/target}"
cargo build --manifest-path "$crate/Cargo.toml" --release --target "$rust_target" >/dev/null
lib="$CARGO_TARGET_DIR/$rust_target/release/libmuninn_noise_bridge.a"
noise_src="Muninn/Pairing/QrPairPayload.swift Muninn/Pairing/PairInvitation.swift Muninn/Pairing/PairingProtocol.swift Muninn/Pairing/NoiseBridge.swift Muninn/Pairing/MacPairing.swift Muninn/Pairing/NoiseKeychainStore.swift"
noise_flags="-I $crate/include $lib -lc -lm -liconv"
session_sources=(
    Muninn/Domain/Messages/MessageModels.swift
    Muninn/Domain/Pairing/{PairingModels,RecordCipher}.swift
    Muninn/Infrastructure/History/InMemoryMessageStore.swift
    Muninn/Transport/BLE/RecordBuffer.swift
    Muninn/Pairing/Session.swift
)

# Session and SMS tests compile the application state machine and its focused domain ports.
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -module-cache-path "$PWD/build/test-module-cache" \
    "${session_sources[@]}" Muninn/Pairing/KeychainStore.swift $noise_src Muninn/Transport/BLE/LinkState.swift Muninn/App/MuninnTheme.swift MuninnTests/SessionTests.swift \
    $noise_flags -o build/MuninnSessionTests
./build/MuninnSessionTests
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -module-cache-path "$PWD/build/test-module-cache" \
    "${session_sources[@]}" Muninn/Pairing/KeychainStore.swift $noise_src Muninn/Notifications/CodePattern.swift Muninn/Notifications/TestNotifications.swift NotificationContent/NotificationViewController.swift Muninn/App/MuninnTheme.swift MuninnTests/NotificationTests.swift \
    $noise_flags -o build/MuninnNotificationTests
./build/MuninnNotificationTests
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -module-cache-path "$PWD/build/test-module-cache" Muninn/Transport/BLE/ConnectionJournal.swift Muninn/App/MuninnTheme.swift MuninnTests/ConnectionJournalTests.swift -o build/MuninnConnectionJournalTests
./build/MuninnConnectionJournalTests
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -module-cache-path "$PWD/build/test-module-cache" \
    "${session_sources[@]}" Muninn/Pairing/KeychainStore.swift $noise_src Muninn/History/SQLiteMessageStore.swift Muninn/App/MuninnTheme.swift MuninnTests/SmsTests.swift \
    $noise_flags -lsqlite3 -o build/MuninnSmsTests
./build/MuninnSmsTests
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -module-cache-path "$PWD/build/test-module-cache" Muninn/Pairing/{QrPairPayload,PairInvitation,PairingProtocol}.swift MuninnTests/NoisePairingTests.swift -o build/MuninnNoisePairingTests
./build/MuninnNoisePairingTests

# Dashboard state is exercised without opening windows or touching system preferences/clipboard.
dashboard_sources=(
    "${session_sources[@]}" $noise_src
    Muninn/Transport/BLE/{LinkState,ConnectionJournal,Peripheral}.swift
    Muninn/App/{AppModels,DashboardModel,MuninnTheme}.swift
    Muninn/Infrastructure/{Clipboard/ClipboardClient,Preferences/DashboardPreferences,RuntimeInfo/RuntimeInfoProvider}.swift
    Muninn/Notifications/{CodePattern,TestNotifications}.swift
    MuninnTests/DashboardModelTests.swift
)
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -module-cache-path "$PWD/build/test-module-cache" \
    "${dashboard_sources[@]}" $noise_flags -o build/MuninnDashboardModelTests
./build/MuninnDashboardModelTests
