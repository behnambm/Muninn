#!/bin/bash
# Requires a local Kotlin CLI, JDK, and Xcode Swift compiler (no radio needed).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"
if ! java -version >/dev/null 2>&1; then
    echo 'A Java runtime is required for the Kotlin–Swift interop harness.' >&2
    exit 2
fi
bin="$(mktemp -d "${TMPDIR:-/tmp}/muninn-interop.XXXXXXXX")"
cleanup() { case "$bin" in "${TMPDIR:-/tmp}"/muninn-interop.????????) [[ -d "$bin" && ! -L "$bin" ]] && /bin/rm -rf -- "$bin" ;; esac; }
trap cleanup EXIT
arch="${ARCH:-$(uname -m)}"
case "$arch" in
    arm64) rust_target=aarch64-apple-darwin ;;
    x86_64) rust_target=x86_64-apple-darwin ;;
    *) echo 'ARCH must be arm64 or x86_64' >&2; exit 2 ;;
esac
crate="$root/protocol/noise-bridge"
export MACOSX_DEPLOYMENT_TARGET=13.0
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$crate/target}"
cargo build --manifest-path "$crate/Cargo.toml" --release --target "$rust_target" --quiet
noise_lib="$CARGO_TARGET_DIR/$rust_target/release/libmuninn_noise_bridge.a"
swift_sources=(
    macos/Muninn/Domain/Messages/MessageModels.swift
    macos/Muninn/Domain/Pairing/{PairingModels,RecordCipher}.swift
    macos/Muninn/Infrastructure/History/InMemoryMessageStore.swift
    macos/Muninn/Transport/BLE/RecordBuffer.swift
    macos/Muninn/Pairing/{Session,QrPairPayload,PairInvitation,PairingProtocol,NoiseBridge,MacPairing,NoiseKeychainStore}.swift
)
swiftc -swift-version 5 -I "$crate/include" "${swift_sources[@]}" "$noise_lib" \
    -lc -lm -liconv protocol/tests/main.swift -o "$bin/mac"
kotlinc android/app/src/main/kotlin/com/muninn/transport/ble/Wire.kt android/app/src/main/kotlin/com/muninn/pairing/{Recovery,PruneConnection}.kt protocol/tests/Interop.kt -include-runtime -d "$bin/android.jar"
python3 - "$bin/android.jar" "$bin/mac" <<'PY'
import subprocess, sys
# Fail rather than hang CI if an expected fragment or acknowledgement never arrives.
subprocess.run(['java', '-jar', sys.argv[1], sys.argv[2], 'protocol/test-vectors/resume-v1.properties'], check=True, timeout=45)
PY
