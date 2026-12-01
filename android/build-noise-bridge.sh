#!/bin/bash
# Build the pinned Snow Noise bridge for the Android ABIs and stage the .so files into jniLibs.
# Requires Rust with aarch64-linux-android and x86_64-linux-android targets, and the NDK.
set -euo pipefail
app="$(cd "$(dirname "$0")" && pwd -P)"
root="$(cd "$app/.." && pwd -P)"
crate="$root/protocol/noise-bridge"
ndk="${ANDROID_NDK:-$HOME/Library/Android/sdk/ndk/29.0.14206865}"
bin="$ndk/toolchains/llvm/prebuilt/darwin-x86_64/bin"
out="$app/app/src/main/jniLibs"

export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$crate/target}"
export CC_aarch64_linux_android="$bin/aarch64-linux-android31-clang"
export AR_aarch64_linux_android="$bin/llvm-ar"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$bin/aarch64-linux-android31-clang"
export CC_x86_64_linux_android="$bin/x86_64-linux-android31-clang"
export AR_x86_64_linux_android="$bin/llvm-ar"
export CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER="$bin/x86_64-linux-android31-clang"

cargo build --manifest-path "$crate/Cargo.toml" --release --target aarch64-linux-android --features jni
cargo build --manifest-path "$crate/Cargo.toml" --release --target x86_64-linux-android --features jni

mkdir -p "$out/arm64-v8a" "$out/x86_64"
cp "$CARGO_TARGET_DIR/aarch64-linux-android/release/libmuninn_noise_bridge.so" "$out/arm64-v8a/"
cp "$CARGO_TARGET_DIR/x86_64-linux-android/release/libmuninn_noise_bridge.so" "$out/x86_64/"
printf 'Noise bridge staged: %s\n' "$out"
