# QR-verified Bluetooth pairing — protocol (unreleased)

Status: implemented in code and covered by automated tests; **not yet verified on physical Android–Mac hardware**. This document is a protocol specification, not evidence that the feature shipped.

Android remains the BLE central and macOS the peripheral. This protocol replaces the first-pair bootstrap that sent a shared secret over a plaintext BLE application channel. It is offline-only: no accounts, cloud, or internet.

## QR content

The Mac renders a QR containing exactly 65 bytes:

```
version(1) ‖ macStaticPublicKey(32) ‖ invitation(32)
```

Text form: `muninn1:` followed by unpadded URL-safe base64 of those 65 bytes. Only a version, the Mac's long-term public identity key, and a cryptographically random single-use invitation are present. No private key, shared key, or session key is ever encoded.

The invitation is sensitive: it is never advertised over BLE, never sent in plaintext, never logged, and never persisted. It expires after 90 seconds, is invalidated on cancel/deny, and is consumed exactly once on successful pairing. Reopening the QR generates a fresh invitation and fresh QR.

## Key exchange: Noise XK

The handshake is `Noise_XK_25519_ChaChaPoly_SHA256` (prologue `muninn-pairing-v1`), implemented once in the pinned `snow` 0.10.0 Rust crate and consumed from Kotlin via JNI and from Swift via a C ABI (`protocol/noise-bridge`). Android (initiator) pins the exact Mac static key from the QR; a different nearby Mac fails the handshake. XK authenticates the phone's static identity in its final message, so the invitation and approval are protected even though the GATT link itself is unencrypted.

Messages are binary and carried over the existing LF-delimited ASCII GATT channel as `N <standard-base64>`. The legacy `PAIR`/`PROBE`/`RESUME` and `E ` records remain for the old protocol only; a QR-paired session never accepts those, and the old flow never accepts `N ` records.

Handshake flow (initiator = Android, responder = Mac):

1. Android → Mac: XK message 1 (`e, es`), empty payload.
2. Mac → Android: XK message 2 (`e, ee`), empty payload.
3. Android → Mac: XK message 3 (`s, se`), payload = the invitation on first pair, or empty on reconnect.

After message 3 both sides hold an authenticated Noise transport. The phone enters transport mode but **does not** report “Paired” or drain the SMS queue yet.

## Approval and reconnect

After reading message 3 the Mac authenticates the phone's static identity and decides:

- **First pair:** the invitation payload matches the open invitation → show the phone and require explicit **Approve phone** / **Decline**. Approval saves the peer identity to Keychain, consumes the invitation, and sends `APPROVE` as an encrypted transport record. Decline invalidates the invitation and sends `DENY`. A Mac that is already paired with a different phone does not silently replace it; it declines.
- **Reconnect:** no invitation, but the authenticated identity matches the saved peer → authenticated session established immediately, `READY` sent, no new pairing, no approval.
- **Otherwise:** `DENY`.

The phone enables SMS delivery only after `APPROVE` (first pair) or a confirmed reconnect. A lost `APPROVE` reply recovers through an authenticated reconnect: the Mac already persisted the peer, so a retry completes XK against the saved key without a second pairing or a new QR.

## Identity storage and session freshness

- Android stores its static identity wrapped by Android Keystore and the saved Mac public key; macOS stores the static identity and the saved phone public key in Keychain.
- Each reconnect runs a fresh XK handshake (new ephemerals) and derives fresh session keys; nonces are sequential per session and replay within a session is rejected by the AEAD.
- Plaintext application records, invalid or replayed records, and the legacy wire format are rejected on an authenticated Noise session. SMS is never sent before the peer is authenticated.

## Security boundary

This change protects only the **Android-to-Mac hop** in transit. Original carrier SMS, notification previews, and message storage on disk are outside this change. No “100% safe” claim is made. The Snow dependency carries an upstream no-formal-audit notice; see ADR-019 for the production-readiness gate.
