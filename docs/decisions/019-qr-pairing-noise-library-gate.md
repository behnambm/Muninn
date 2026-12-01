# ADR-019: Gate QR pairing on a production-suitable Noise implementation

**Status:** Implemented and automated-test-verified; physical-device verification outstanding  
**Date:** 2026-11-30

## Context

Muninn's current first-pair record sends a reusable pairing secret over an unencrypted BLE application channel. Replacing that flow requires a real authenticated key exchange: Android must pin the exact Mac static public key read from the QR, the Mac must authenticate the Android identity, the invitation must stay inside the encrypted channel, and approval must be bound to that handshake. The app also needs fresh authenticated sessions on reconnect and must reject legacy/plaintext records. A hand-rolled Noise implementation or a new ad-hoc handshake is not acceptable.

The requested candidate is `Noise_XK_25519_ChaChaPoly_SHA256` (or another explicitly chosen Noise suite). XK fits the QR trust direction: the initiator knows the responder's static public key in advance; it authenticates the responder before accepting a session and authenticates the initiator's static key in the final handshake message. Noise defines the three-message XK pattern and requires applications to validate identity keys and handshake state; the protocol itself does not define invitation expiry, approval, BLE framing, or persistence.

## Evaluation

- [Snow](https://github.com/mcginty/snow) 0.10.0 is the selected candidate for a bounded integration spike at the existing Android API 31/macOS 13 floors. It is a widely used, actively maintained Rust Noise implementation; its source includes XK and lists it in `SUPPORTED_HANDSHAKE_PATTERNS`, and its vector harness runs official/Cacophony vectors plus generated vectors for every supported pattern. Snow's README explicitly says **it has not received a formal audit**; adoption is therefore not production-approved. Its default provider retains private/session key material in process memory without an explicit zeroization guarantee, so persisted keys still require Android Keystore wrapping and Keychain storage and this memory-residency tradeoff needs security review. A small Rust FFI/JNI and Swift C-ABI bridge is required; its C ABI now serializes calls and rejects overlapping buffers. Six native Rust tests plus C and Swift smoke tests pass the Muninn XK key-pin, mutual identity, encrypted invitation, explicit encrypted approval, transport, replay, legacy plaintext, and prologue-mismatch checks. The library builds for macOS 13 (`aarch64-apple-darwin`), Android API 31 (`aarch64-linux-android`, `x86_64-linux-android`) with the NDK, and is packaged into the Android APK via a Gradle `buildNoiseBridge` task.
- [Torann](https://github.com/stonygrey/torann) is a technically viable Kotlin/Swift candidate, but its documented minimums (Android API 33 and macOS 15) exceed Muninn's Android `minSdk 31` and macOS 13 target (`android/app/build.gradle`, `macos/build.sh`). Raising those minimums would drop support, which the user declined. Its live XK interop gap and explicit not-production-ready/unaudited disclaimer are further reasons not to select it. Muninn also has no SwiftPM manifest or Xcode project, so package integration is nontrivial.
- [trancee/noise-protocol](https://github.com/trancee/noise-protocol) has separate Kotlin and Swift implementations and advertises XK plus shared vectors. The repository is newly created (2026-02-28), has no recorded stars, and its latest push was 2026-03-23. The README documents only 43 vectors and enumerates test-vector coverage for NN, NK, KK, IK, XX, and two PSK variants; it does not establish XK vector coverage. The Kotlin side also requires JVM 21+, while Muninn currently targets JVM 17. I found no independent audit or established production adoption for this candidate.
- [trancee/noise-protocol-v2](https://github.com/trancee/noise-protocol-v2) also advertises Kotlin and Swift implementations, including XK, but is similarly a newly created project (2026-03-16), has no recorded stars, and its README labels Maven Central publication as future (“when published”). Its README claims tests and security hardening but provides no independent audit evidence; its Android and Swift implementations are separately authored. I did not verify the implementation or reproduce its test claims.
- [swift-libp2p/swift-noise](https://github.com/swift-libp2p/swift-noise) advertises XK, but its own README calls it a proof of concept and it does not provide the matching Kotlin implementation needed by Muninn.
- [swift-noise-protocol](https://github.com/samueltangz/swift-noise-protocol) advertises XK, but its recorded latest push is 2021-10-28 and it does not provide the matching Kotlin implementation.
- [Noise-C](https://github.com/rweather/noise-c) is a reference C implementation and could theoretically be wrapped for both platforms, but its recorded latest push is 2024-07-18. It would also require Muninn to own and validate an NDK/JNI and macOS C integration, with no existing build integration in this repository. This review did not establish it as a maintained, ready-to-adopt mobile dependency.

Snow is a **candidate, not a production approval**. Keep Android API 31 and macOS 13; do not raise either minimum. A bounded spike must confirm the exact Snow source/version, both platform builds, remote-static-key verification, Android Keystore/Keychain persistence strategy, and Kotlin–Swift interoperability through Muninn's native bindings. Because Snow discloses that it has not had a formal audit, obtain a focused security review before shipping. The Noise pattern is suitable in principle; application approval, QR expiry, key persistence, BLE framing, downgrade rejection, and recovery remain Muninn responsibilities.

## Decision

Snow 0.10.0 is adopted as the shared Noise engine behind a Rust C ABI + JNI bridge, at the existing Android API 31/macOS 13 floors (no minimum bump). This is a code-level decision, **not a security approval**: Snow's README still says it has not had a formal audit, and no physical-device validation has been performed. The QR-verified pairing flow is implemented in code and passes automated tests; it is not yet release-verified on hardware.

## Verification status

- Rust bridge: 6 unit tests pass (XK key pinning, mutual identity, encrypted invitation/approval, transport, replay, wrong-key and prologue rejection).
- macOS: `macos/test.sh` passes 235 checks (136 session/auth, 38 notification, 20 diagnostics, 27 SMS, 14 QR/invitation/framing). The responder coordinator is exercised end-to-end against the real Rust bridge by `protocol/noise-bridge/test-macos.sh` (C ABI + Swift smoke tests and 17 MacPairing checks: first pair, approve, deny, wrong-peer, reconnect, reused-invitation).
- Android: `./gradlew testDebugUnitTest` passes 94 JVM tests (including 5 QR/invitation/framing/PhonePairing checks); `./gradlew assembleDebug` produces an APK containing `libmuninn_noise_bridge.so` for arm64-v8a and x86_64, with the scanner and pairing UI compiled.
- The cross-platform Snow library builds for `aarch64-linux-android`, `x86_64-linux-android`, and `aarch64-apple-darwin` (macOS 13 target).

## Remaining before release

1. Physical-device verification: scan → approve → send a test message → reconnect → confirm a queued SMS delivers exactly once; also cancel/deny leaving both apps unpaired. This cannot be run in the current environment (no Android phone attached, no Mac BLE peer test).
2. A focused security review of the pinned Snow source, the Rust FFI/JNI, and the Keystore/Keychain identity wrapping (Snow's no-formal-audit notice and in-memory key residency are the material risks).
3. Android automatic reconnect from the saved Noise peer is implemented in the coordinator (tested) but the `Central` reconnect loop still runs the legacy path; wiring Noise reconnect into `Central` is outstanding.

## Sources

- [Noise Protocol Framework, official specification](https://noiseprotocol.org/noise.html) (XK pattern, handshake responsibilities, protocol naming).
- [Snow README](https://github.com/mcginty/snow#readme) (Noise revision, XK implementation, supported crypto, Rust portability, and no-formal-audit notice); [Snow pattern table](https://github.com/mcginty/snow/blob/main/src/params/patterns.rs) (XK and supported patterns); [Snow vector harness](https://github.com/mcginty/snow/blob/main/tests/vectors.rs) (Cacophony and generated supported-pattern vectors); [Snow API](https://docs.rs/snow/0.10.0/snow/struct.Builder.html) (remote static key pinning) and [handshake API](https://docs.rs/snow/0.10.0/snow/struct.HandshakeState.html) (authenticated remote identity and transport transition); [repository metadata](https://api.github.com/repos/mcginty/snow) (activity and licensing).
- Muninn's [Snow spike manifest](../../protocol/noise-bridge/Cargo.toml) and [XK harness](../../protocol/noise-bridge/src/lib.rs).
- [Torann README](https://github.com/stonygrey/torann#readme) (cross-platform claims, XK/pattern/vector/interop claims, platform requirements, and explicit production-readiness disclaimer); [live interop runner](https://github.com/stonygrey/torann/blob/main/interop/run.py) (patterns covered by random-key interop); [Maven Central POM](https://repo1.maven.org/maven2/com/stonygrey/torann/0.3.2/torann-0.3.2.pom); [repository metadata](https://api.github.com/repos/stonygrey/torann) (creation, update, and last-push dates).
- Muninn's [Android build configuration](../../android/app/build.gradle#L14-L16) and [macOS build script](../../macos/build.sh#L11-L18) (current deployment floors and dependency integration shape).
- [trancee/noise-protocol README](https://github.com/trancee/noise-protocol#readme) (Kotlin/Swift API and XK claims, listed vector coverage, platform requirements); [repository metadata](https://api.github.com/repos/trancee/noise-protocol) (creation and last-push dates).
- [trancee/noise-protocol-v2 README](https://github.com/trancee/noise-protocol-v2#readme) (platform, XK, test, and publication claims); [repository metadata](https://api.github.com/repos/trancee/noise-protocol-v2) (creation and last-push dates).
- [swift-libp2p Noise README](https://github.com/swift-libp2p/swift-noise#readme) (XK support and proof-of-concept disclaimer).
- [swift-noise-protocol README](https://github.com/samueltangz/swift-noise-protocol#readme) (supported XK pattern); [repository metadata](https://api.github.com/repos/samueltangz/swift-noise-protocol) (last-push date).
- [Noise-C README](https://github.com/rweather/noise-c#readme) (reference C implementation and MIT license); [repository metadata](https://api.github.com/repos/rweather/noise-c) (last-push date and active/unarchived status).

This ADR records the candidate decision and remaining production-readiness gates. It is not a feature protocol specification or a security assurance statement.

## Consequences

- QR pairing is implemented in code: Mac "Pair with QR code" (QR sheet + countdown + Cancel), Mac approve/decline prompt, Android "Scan Mac QR code" (on-device ML Kit scanner + camera permission on tap), Noise XK handshake over `N <base64>` frames, and encrypted SMS/ACK/PING over the Noise transport.
- Authenticated 0.4 sessions reject inbound plaintext records; QR-paired Noise sessions reject the legacy `PAIR`/`PROBE`/`RESUME` and `E ` formats.
- Snow's six Rust tests, the macOS 235-check suite, the macOS responder smoke test, and the Android 94-test suite all pass; the Android APK packages the bridge `.so` for both ABIs.
- The current prototype's legacy plaintext first-pair bootstrap remains in the codebase as the fallback protocol; it is still a known risk and is superseded only for users who pair via QR.
- The user's requested physical scan/approval/SMS/reconnect/once-only delivery checks remain unrun and cannot be represented as passed.
- Existing queued SMS, filters, and history are not migrated or removed by this change.
- The hop protected is Android-to-Mac only. Original carrier SMS, notification previews, and message storage on disk remain outside scope.

No claim of “100% safe” is made.
