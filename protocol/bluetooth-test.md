# Foreground Bluetooth protocol — 0.3

Android is the central, macOS the peripheral. This protocol carries the fixed test command and real SMS. A Bluetooth address is a routing hint, **not a device identity**. A successful connection, bond, or ATT write is not application approval. SMS bodies and OTP codes are application data: never log them.

| UUID | Role |
| --- | --- |
| `6b960001-12ab-4cd3-9012-789abcde0001` | Advertised service (discovery filter) |
| `6b960002-12ab-4cd3-9012-789abcde0001` | RX on Mac: encrypted writes with response |
| `6b960003-12ab-4cd3-9012-789abcde0001` | TX on Mac: encrypted notifications targeted to the subscribed central |
| `6b960004-12ab-4cd3-9012-789abcde0001` | Read-only candidate hint, intentionally readable before bonding. No user or device name. |

## Discover the paired Mac

An already-paired Android phone can try its last address or discover devices advertising the service. It reads the hint **before** enabling replies on a candidate. Unpaired Macs return the single byte `00`. A paired Mac returns `01 || nonce8 || tag8`: 8 fresh random bytes followed by the first 8 bytes of HMAC-SHA256 under the saved pairing key over the UTF-8 string `muninn-hint-v1|<lowercase hex nonce8>`. An unreadable store is an error, not permission to create a new pairing. A mismatch means skip this candidate: do not send a credential, display an approval prompt, or erase the saved pairing. A matching hint permits attempting a connection, not sending a test. A legacy Mac lacking the hint characteristic cannot be paired; update Muninn on the Mac. No permanent identifying tag is broadcast.

## Pair vs. resume

For control frames, subscribe to TX, serialize acknowledged writes on RX, chunk both ways at ≤20 bytes and accumulate bounded ASCII records through LF (`0a`). A logical message may span several callbacks. The hint is binary and is not framed this way. Reassembly buffers accept up to **16384 bytes** per record so a long multipart SMS fits; longer input is dropped and, for SMS, rejected.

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

**Link security (0.2.3):** the GATT characteristics intentionally do **not** require link-layer encryption, because Android↔macOS OS-level pairing is unreliable and its failure made service discovery time out before any data moved. Authentication is the HMAC challenge-response plus explicit Mac approval; no test or SMS can be sent without both. This is a local prototype over a plain Bluetooth link — before wide use, payload encryption and a reviewed transport security design are required. **Upgrade:** install 0.2/0.3 on both ends without uninstalling; existing app pairing keys remain usable and no Bluetooth address migration is needed. A new phone build must not fall back to sending an old raw bearer key to an unverified Mac.
