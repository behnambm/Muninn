# Foreground Bluetooth protocol — 0.4

Android is the central, macOS the peripheral. This protocol carries the fixed test command and real SMS. A Bluetooth address is a routing hint, **not a device identity**. A successful connection, bond, or ATT write is not application approval. SMS bodies and OTP codes are application data: never log them. Since 0.4, records exchanged after authentication are encrypted with AES-256-GCM (see [Encrypted session](#encrypted-session)); pairing and resume records remain plaintext because they are the bootstrap.

| UUID | Role |
| --- | --- |
| `6b960001-12ab-4cd3-9012-789abcde0001` | Advertised service (discovery filter) |
| `6b960002-12ab-4cd3-9012-789abcde0001` | RX on Mac: encrypted writes with response |
| `6b960003-12ab-4cd3-9012-789abcde0001` | TX on Mac: encrypted notifications targeted to the subscribed central |
| `6b960004-12ab-4cd3-9012-789abcde0001` | Read-only candidate hint, intentionally readable before bonding. No user or device name. |

## Discover the paired Mac

An already-paired Android phone can try its last address or discover devices advertising the service. It reads the hint **before** enabling replies on a candidate. Unpaired Macs return the single byte `00`. A paired Mac returns `01 || nonce8 || tag8`: 8 fresh random bytes followed by the first 8 bytes of HMAC-SHA256 under the saved pairing key over the UTF-8 string `muninn-hint-v1|<lowercase hex nonce8>`. An unreadable store is an error, not permission to create a new pairing. A mismatch means skip this candidate: do not send a credential, display an approval prompt, or erase the saved pairing. A matching hint permits attempting a connection, not sending a test. A legacy Mac lacking the hint characteristic cannot be paired; update Muninn on the Mac. No permanent identifying tag is broadcast.

## Pair vs. resume

For control frames, subscribe to TX, serialize acknowledged writes on RX, chunk both ways at ≤20 bytes and accumulate bounded ASCII records through LF (`0a`). A logical message may span several callbacks. The hint is binary and is not framed this way. Reassembly buffers accept up to **24576 bytes** per record: plaintext records stay ≤16384 bytes, while an encrypted SMS record expands to at most 21887 bytes on the wire after base64. Longer input is dropped and, for SMS, rejected.

| From | Record (LF omitted) | Meaning |
| --- | --- | --- |
| Android | `PAIR <key> <phone>` | Explicit **new pairing** on the Mac selected by the user. Key is 16 random bytes in lowercase hex. Phone is a UTF-8 model label encoded in standard base64. Explicit Mac approval is required. |
| Android | `PROBE <a>` | Resume a pairing; `a` is a fresh 16-byte nonce in lowercase hex. No application pairing prompt. |
| Mac | `CHALLENGE <m> <serverTag>` | Fresh 16-byte nonce `m` plus server proof. Android verifies this *before* issuing the client proof. |
| Android | `RESUME <clientTag>` | Client proof bound to both nonces. The Mac requires a fresh, unexpired challenge for that central. |
| Mac | `OK` / `UNPAIRED` / `DENY` / `BUSY` / `EXPIRED` | Only `OK` in the expected handshake state enables a test. Other responses must not silently replace the saved pairing. |
| Android → Mac | `PING` → `PONG` | Liveness check on an authenticated session, not a user message. |
| Android → Mac | `TEST` → `RECEIVED` | Acknowledges receipt of a user-initiated test. Never replay a test automatically after an ambiguous disconnect: the notification may already have fired. |
| Android → Mac | `SMS <b64>` | Deliver one SMS. `b64` is standard base64 (with padding) of the UTF-8 JSON envelope below. |
| Mac → Android | `ACK <uuid>` | The message id is durably persisted (or was a deduplicated retransmission). Android may then clear that row's body/OTP. |
| Mac → Android | `REJECT <uuid> <code>` | Permanent failure; `code` is `INVALID`, `VERSION` or `OVERSIZE`. Android must not retry this id indefinitely. |
| Mac → Android | `BLOCK <b64>` | Ask Android to add an `EXACT` sender block rule. `b64` is standard base64 of the UTF-8 sender (phone number, short code, or alphanumeric ID). |
| Android → Mac | `BLOCKED <b64>` | The sender was blocked (or was already blocked — idempotent). |
| Android → Mac | `BLOCK_FAILED <b64>` | Android could not add the block rule (blank sender or storage failure). |

Both proofs are full 32-byte HMAC-SHA256 results encoded as 64 lowercase hex digits. Key material is **decoded raw bytes**, not its ASCII hex rendering. The authenticated input is exactly `muninn-resume-v1|<role>|<a>|<m>` as UTF-8 with role `server` or `client` and no trailing newline. Use a timing-safe comparison. Challenges are per link and single use; after disconnect start over with new nonces. Old `OK` callbacks must not approve a replacement link. Do not log keys, proofs or challenge material. See the [public known-answer vector](test-vectors/resume-v1.properties).

## SMS envelope (v1)

The decoded `SMS` payload is UTF-8 JSON:

```json
{"v":1,"id":"019a5c2e-0000-7000-8000-000000000001","sender":"Bank","body":"Your code is 482913","received_at":1795781990,"is_otp":true,"otp_code":"482913"}
```

| Field | Type | Meaning |
| --- | --- | --- |
| `v` | int | Must equal `1`. |
| `id` | string | Stable message UUID; identical across retries; the Mac's dedup key. |
| `sender` | string | Original sender ID (phone number, short code, or alphanumeric). |
| `body` | string | Full SMS body (multipart already reassembled on Android). |
| `received_at` | int | Original SMS Unix epoch seconds. |
| `is_otp` | bool | Android's local OTP classification result. |
| `otp_code` | string or null | Extracted code when classified as OTP. |

Mac validates `v`, a well-formed UUID id, present non-empty sender/body, a body ≤ 8000 UTF-8 code points, and `received_at` within a sane window. New ids are inserted transactionally then acknowledged with `ACK id`; a duplicate id is acknowledged without a second history row or notification. Validation failures are answered with `REJECT id <code>`. Delivery remains at-least-once with idempotent persistence on the Mac.

## Block a sender

The Mac Messages list has a per-message **Block** action. It sends `BLOCK <b64-sender>` to Android, which adds an `EXACT` sender `BLOCK` rule (idempotent — re-blocking an already-blocked sender still answers `BLOCKED`), then confirms with `BLOCKED <b64-sender>` or reports `BLOCK_FAILED <b64-sender>`. The rule appears in the Android **Filters → Blocked numbers** list, where it is removed to unblock. No message content is included in the request — only the sender.

## Encrypted session (0.4)

Once both sides have authenticated (resume proof verified and the final `OK` chunk delivered, or a first pairing approved), every subsequent record is protected with **AES-256-GCM** under a per-session key.

| Item | Value |
| --- | --- |
| Key derivation | HKDF-SHA256 (RFC 5869), `IKM = token`, `salt = macNonce ‖ androidNonce`, `info = "muninn-session-v1"`, 32-byte output |
| First pairing | No resume nonces exist yet, so the salt is 32 zero bytes; the token itself is fresh per pairing |
| Nonce | Fresh random 96 bits per record, prepended |
| Tag | 128-bit, appended |
| AAD | Direction-bound: `muninn-record-v1|android->mac` or `muninn-record-v1|mac->android` |
| Wire form | `E <standard-base64( nonce12 ‖ ciphertext ‖ tag16 )>`, LF-terminated, chunked ≤20 bytes like any record |
| Scope | `SMS`, `ACK`, `REJECT`, `PING`, `PONG`, `TEST`, `RECEIVED`, plus post-auth `DENY`/`BUSY`/`EXPIRED` |

`PAIR`, `PROBE`, `CHALLENGE`, `RESUME`, and the pre-auth `OK`/`DENY`/`UNPAIRED`/`BUSY`/`EXPIRED` stay plaintext — they are the bootstrap and carry no message content. A record that fails authenticated decryption is answered with a plaintext `DENY` and dropped; it is never parsed. See the [public session-key vector](test-vectors/resume-v1.properties).

**Link security:** the GATT characteristics intentionally do **not** require link-layer encryption, because Android↔macOS OS-level pairing is unreliable and its failure made service discovery time out before any data moved. Authentication is the HMAC challenge-response plus explicit Mac approval, and since 0.4 every post-authentication record is additionally protected by the AES-256-GCM session above. The first-pair `PAIR` record still carries the raw token over a plain link — a passive observer of a *new* pairing could recover it — so the residual risk is the pairing bootstrap, not message delivery. Message content is still **not encrypted at rest**. **Upgrade:** install 0.4 on both ends without uninstalling; existing app pairing keys remain usable and no Bluetooth address migration is needed. Because post-auth framing changed, 0.4 and older builds must not deliver SMS to each other — update both apps together. A new phone build must not fall back to sending an old raw bearer key to an unverified Mac.
