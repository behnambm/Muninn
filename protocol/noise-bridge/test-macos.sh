#!/bin/bash
# Build the pinned Snow static library for macOS 13, then exercise its C and Swift ABIs.
set -euo pipefail
crate="$(cd "$(dirname "$0")" && pwd -P)"
root="$(cd "$crate/../.." && pwd -P)"
arch="${ARCH:-$(uname -m)}"
case "$arch" in
    arm64) rust_target=aarch64-apple-darwin; swift_target=arm64-apple-macos13 ;;
    x86_64) rust_target=x86_64-apple-darwin; swift_target=x86_64-apple-macos13 ;;
    *) echo 'ARCH must be arm64 or x86_64' >&2; exit 2 ;;
esac
export MACOSX_DEPLOYMENT_TARGET=13.0
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$crate/target}"

cargo build --manifest-path "$crate/Cargo.toml" --release --target "$rust_target"
lib="$CARGO_TARGET_DIR/$rust_target/release/libmuninn_noise_bridge.a"

xcrun --sdk macosx clang -target "$swift_target" -mmacosx-version-min=13.0 \
    -I "$crate/include" "$crate/tests/c_abi_smoke.c" "$lib" \
    -lc -lm -liconv -o "$CARGO_TARGET_DIR/muninn_noise_c_smoke"
"$CARGO_TARGET_DIR/muninn_noise_c_smoke"

xcrun --sdk macosx swiftc -target "$swift_target" -module-cache-path "$CARGO_TARGET_DIR/module-cache" \
    -I "$crate/include" "$crate/tests/SwiftSmoke.swift" "$lib" \
    -lc -lm -liconv -o "$CARGO_TARGET_DIR/muninn_noise_swift_smoke"
"$CARGO_TARGET_DIR/muninn_noise_swift_smoke"

# End-to-end macOS responder coordinator over the real Rust bridge.
xcrun --sdk macosx swiftc -target "$swift_target" -module-cache-path "$CARGO_TARGET_DIR/module-cache" \
    -I "$crate/include" \
    "$root/macos/Muninn/Pairing/QrPairPayload.swift" \
    "$root/macos/Muninn/Pairing/PairInvitation.swift" \
    "$root/macos/Muninn/Pairing/PairingProtocol.swift" \
    "$root/macos/Muninn/Pairing/NoiseBridge.swift" \
    "$root/macos/Muninn/Pairing/MacPairing.swift" \
    "$crate/tests/MacPairingSmoke.swift" "$lib" \
    -lc -lm -liconv -o "$CARGO_TARGET_DIR/muninn_mac_pairing_smoke"
"$CARGO_TARGET_DIR/muninn_mac_pairing_smoke"
