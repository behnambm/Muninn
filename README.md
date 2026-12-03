# Muninn

Muninn forwards incoming SMS from one Android phone to one paired Mac over Bluetooth — local-first, no accounts, no cloud, no internet. The Mac shows native notifications and keeps a searchable history.

Current version: **1.1.1**

## Features

- **Real SMS forwarding** — incoming SMS (multipart reassembled) is filtered on the phone and delivered to the Mac.
- **Sender filtering** — allowlist or blocklist with `EXACT` / `CONTAINS` / `REGEX` rules; an explicit block always wins, an explicit allow always forwards.
- **Block numbers** — one tap to block a sender so its messages never reach the Mac.
- **Per-number logic** — for a specific number, "send only if the body contains a template" (e.g. `Your code is …`) or "block if the body contains …".
- **Background + auto-connect** — the phone keeps the Bluetooth link and SMS forwarding alive when the app is closed (a foreground service, only while connected); an optional **Auto-connect** toggle keeps retrying and, as a last resort after repeated failures, resets the pairing and re-pairs.
- **Local OTP detection** — rule-based (no cloud): highlights likely codes, and an "OTP only" mode forwards only codes (explicit allow-list senders still always forward).
- **Configurable SMS queue** — enabled by default, accepted messages persist on the phone and deliver on reconnect; retention is 7 days by default (configurable to 30 days or indefinite). Turn it off for live-only forwarding: SMS are sent only while connected, and offline messages are not stored. Existing queued messages stay paused until the queue is re-enabled or cleared.
- **Searchable Mac history** — SQLite-backed, survives relaunch; search sender/body, filter OTPs, delete one or clear all.
- **Copyable codes** — six-digit codes (with leading zeros) are copyable from the notification or the history list.
- **Configurable code patterns** — on the Mac, define one or more patterns (exact, case-insensitive, wildcard, or regex); each is tried in order and the first match wins.
- **Light / Dark / System theme** on both apps.

## Install and pair

1. **Mac:** open `dist/Muninn.dmg`, drag **Muninn** to Applications, launch it, and allow Bluetooth and notifications. The dashboard shows a temporary `M-XXXX` scan label. This is an ad-hoc signed private build — if Gatekeeper blocks it, use **System Settings → Privacy & Security → Open Anyway** only if you trust it.
2. **Android 12+:** install `dist/Muninn.apk` (or `adb install -r dist/Muninn.apk`). Grant **Nearby devices** and **SMS** when asked.
3. **Pair:** tap **Scan for Macs** on Android, select the `M-XXXX` label shown on the Mac, then **Accept phone** on the Mac. No OS Bluetooth pairing dialog is needed.
4. **Use:** incoming SMS matching your filters is forwarded and appears as a notification and in the Mac's **Messages** list. The **Send test message** button still sends a fixed test for connectivity checks.

## Android interface

Three bottom tabs:

- **Home** (center) — connection status with a colored indicator, statistics (queued, delivered, rejected, OTP, total), an **Auto-connect** toggle on the paired Mac, plus scan/reconnect and the test message.
- **Settings** (left, cog) — permissions (Nearby devices + SMS), default filtering mode, OTP mode, SMS Queue toggle, queue retention, clear-queue action, theme, and diagnostics.
- **Filters** (right) — block numbers, per-number body logic ("send only if contains…" / "block if contains…"), and sender allow rules.

## Troubleshooting

- **No prompt / connection drops:** use **Copy logs** on both apps (Android → Mac) and compare the timelines; the Mac app also shows its Bluetooth state and a **Restart link** button. If a pairing is truly broken, **Prune connection** on both apps and pair again.
- **Wrong device selected:** pair only the `M-XXXX` label shown on your Mac.

## Build locally

Requires macOS with full Xcode, JDK 17, Android SDK platform 36, and Android build-tools. On Apple Silicon:

```sh
export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
export ANDROID_HOME="$HOME/Library/Android/sdk"
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$PATH"
./scripts/package-connected-pair.sh --offline
```

This runs platform tests, the cross-language Kotlin↔Swift protocol test, and verifies matching versions and APK signing continuity before producing `dist/Muninn.apk` and `dist/Muninn.dmg`.

## Versioning

**Every change that touches either app must bump the app version in the same change.** This includes UI tweaks, copy fixes, test-only changes, and docs changes shipped with the apps — no exceptions.

Muninn uses `X.Y.Z` and both platforms always ship the same version:

| File | Fields | Current |
| --- | --- | --- |
| `android/app/build.gradle` | `versionName` / `versionCode` | `1.1.1` / `1010001` |
| `macos/Info.plist` | `CFBundleShortVersionString` / `CFBundleVersion` | `1.1.1` / `1010001` |
| `macos/NotificationContent/Info.plist` | `CFBundleShortVersionString` / `CFBundleVersion` | `1.1.1` / `1010001` |

- Bump `Z` for fixes, `Y` for features, and `X` for breaking or architectural changes.
- Derive the build number as `X * 1_000_000 + Y * 10_000 + Z` (1.0.1 → `1000001`, 1.1.1 → `1010001`). Never reuse or decrease a number.
- The notification-extension version must always match the host app version.
- `scripts/package-connected-pair.sh` refuses to package when the Android and macOS versions differ, and CI derives the release version from the macOS `Info.plist`.

## Scope and security

- The Bluetooth wire protocol and SMS envelope are specified in [protocol/bluetooth-test.md](protocol/bluetooth-test.md); the full product design is in [SPEC.md](SPEC.md) and [ARCHITECTURE.md](ARCHITECTURE.md).
- Authentication is an HMAC challenge-response plus explicit Mac approval. Once authenticated, every record — SMS, acknowledgements, heartbeats — is encrypted with AES-256-GCM under a per-session key derived from the pairing token and fresh resume nonces. The pairing bootstrap and handshake records are still plaintext, the GATT link layer itself is **not** encrypted (Android↔macOS OS pairing proved unreliable), and message content is **not** encrypted at rest yet — before wide use, add at-rest encryption and a reviewed transport security design.
- Android requests only `RECEIVE_SMS` (to receive new SMS) plus Bluetooth permissions — no `READ_SMS`, no location, no internet. Muninn does not need to be the default SMS app; rejected or withheld messages stay in the phone's own Messages app untouched.

## License

Muninn is distributed under the [PolyForm Noncommercial License 1.0.0](LICENSE).
