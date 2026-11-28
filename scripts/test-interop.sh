#!/bin/bash
# Requires a local Kotlin CLI, JDK, and Xcode Swift compiler (no radio needed).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"
bin="$(mktemp -d "${TMPDIR:-/tmp}/muninn-interop.XXXXXXXX")"
cleanup() { case "$bin" in "${TMPDIR:-/tmp}"/muninn-interop.????????) [[ -d "$bin" && ! -L "$bin" ]] && /bin/rm -rf -- "$bin" ;; esac; }
trap cleanup EXIT
swiftc macos/Muninn/Pairing/Session.swift protocol/tests/main.swift -o "$bin/mac"
kotlinc android/app/src/main/kotlin/com/muninn/transport/ble/Wire.kt android/app/src/main/kotlin/com/muninn/pairing/{Recovery,PruneConnection}.kt protocol/tests/Interop.kt -include-runtime -d "$bin/android.jar"
python3 - "$bin/android.jar" "$bin/mac" <<'PY'
import subprocess, sys
# Fail rather than hang CI if an expected fragment or acknowledgement never arrives.
subprocess.run(['java', '-jar', sys.argv[1], sys.argv[2], 'protocol/test-vectors/resume-v1.properties'], check=True, timeout=45)
PY
