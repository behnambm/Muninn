# Muninn — Product & Technical Specification

**Document version:** 1.1  
**Status:** Finalized MVP specification  
**Platforms:** Android and macOS  
**Product type:** Local-first, cross-device SMS forwarding utility

## 1. Product summary

Muninn forwards selected incoming SMS messages from one Android phone to one paired Mac. The Mac displays native macOS notifications and keeps a searchable history of successfully received messages.

The product is designed to work locally without a backend, user accounts, cloud synchronization, or an internet connection. The user manually selects the connection transport: Bluetooth Low Energy (BLE) or local Wi-Fi.

### 1.1 Product goals

- Forward selected incoming SMS messages from Android to macOS.
- Deliver queued messages after temporary disconnections.
- Display native macOS notifications.
- Keep a permanent, searchable message history on macOS.
- Support sender allowlist and blocklist rules.
- Detect likely OTP messages locally and optionally forward only OTPs.
- Support one paired Mac per Android installation.
- Keep message processing and transport independent.
- Minimize data collection and exposure.

### 1.2 Non-goals

The MVP does not include:

- Sending SMS from the Mac.
- Reading or importing historical SMS.
- Forwarding MMS or RCS messages (SMS only).
- Multiple paired Macs.
- Multiple Android phones per Mac.
- Cloud services, accounts, or remote access.
- Internet-based forwarding.
- General Android notification mirroring.
- Contact synchronization.
- Full SMS conversation management.
- AI/cloud-based OTP classification.
- Automatic clipboard copying of OTPs.

## 2. Product decisions

| Area | Decision |
|---|---|
| Distribution | Private installation first; public release may follow |
| Android implementation | Native Kotlin |
| macOS implementation | Native Swift |
| Android UI | Jetpack Compose |
| macOS UI | SwiftUI menu-bar application |
| Transports | BLE and local Wi-Fi |
| Transport selection | Manual; no automatic fallback |
| SMS scope | Incoming SMS only (no MMS/RCS) |
| Filtering | Allowlist and blocklist |
| OTP detection | Local, rule-based |
| OTP-only + explicit allow | An explicit allow match is always forwarded, even in OTP-only mode |
| Offline behavior | Persist and queue accepted messages |
| Android queue retention | 7 days by default; configurable, including indefinite |
| Acknowledged queue records | Content cleared on acknowledgement; row kept as minimal metadata (not deleted) |
| macOS history | Retain all successfully received messages until user deletes them |
| Notification preview default | Full content (sender + body) shown by default; hideable in settings |
| Paired Macs | One |
| Backend | None |
| Account system | None |
| Internet dependency | None |

## 3. User experience

### 3.1 Android application

The Android app is responsible for:

- Pairing with one Mac.
- Receiving incoming SMS.
- Evaluating sender rules.
- Classifying likely OTP messages.
- Persisting accepted messages in an outbound queue.
- Managing the selected transport.
- Delivering queued messages and processing acknowledgements.
- Showing connection, queue, and permission status.

Suggested screens:

1. **Dashboard:** paired Mac, selected transport, connection status, queued message count, forwarding status.
2. **Pairing:** start pairing, show confirmation code, revoke paired Mac.
3. **Filters:** default mode, allowlist, blocklist, exact/contains/regex matching.
4. **OTP:** enable detection, OTP-only mode, detection preferences.
5. **Connection:** choose BLE or Wi-Fi; configure Wi-Fi discovery or manual address.
6. **Settings:** queue retention, privacy, diagnostics, permissions.

### 3.2 macOS application

The Mac app is a menu-bar utility. It is responsible for:

- Pairing with the Android phone.
- Connecting using the selected transport.
- Receiving and validating messages.
- Persisting messages before acknowledging them.
- Deduplicating retransmissions.
- Displaying native macOS notifications.
- Maintaining searchable message history.
- Managing notification and privacy settings.

Suggested menu-bar items:

- Connection status.
- Paired Android device.
- Selected transport.
- Synchronization status.
- Open message history.
- Preferences.
- Quit.

Message history should support:

- Search by sender and message body.
- Filter OTP messages.
- Sort by received time.
- View complete message details.
- Copy an OTP manually.
- Delete an individual message.
- Clear all history.

## 4. Functional requirements

### 4.1 SMS ingestion

- Receive new incoming SMS using Android's supported SMS reception APIs.
- Support multipart SMS and reconstruct the complete message.
- Preserve the sender and original received timestamp.
- Persist accepted messages before attempting network delivery.
- Keep broadcast-receiver work short; do not perform transport I/O inside the receiver.
- Do not read historical SMS in the MVP.
- Handle permission denial clearly and do not silently claim forwarding is active.

### 4.2 Sender filtering

Support two default modes:

- **Allowlist mode:** forward only messages matching an enabled allow rule.
- **Blocklist mode:** forward all messages except those matching an enabled block rule.

Supported match types:

- `EXACT`
- `CONTAINS`
- `REGEX`

Sender IDs may be phone numbers, short codes, or alphanumeric sender IDs. Do not assume every sender is an international phone number.

Rule precedence:

1. An explicit block match always rejects the message.
2. Otherwise, an explicit allow match accepts the message.
3. Otherwise, apply the configured default mode.

Filtering is evaluated on Android before a message enters the outbound queue. Rejected messages should not be transmitted to the Mac.

OTP-only forwarding (§4.3) is evaluated after this precedence and only restricts messages accepted under step 3 (the default mode). A message accepted by an explicit allow match (step 2) is always forwarded, even when OTP-only mode is enabled and the message is not classified as an OTP.

Because Muninn does not need to be the default SMS app, a message that is rejected by a rule or withheld by OTP-only mode is not deleted or altered on the phone — it remains visible in the device's own Messages app exactly as it would without Muninn installed.

### 4.3 OTP detection

OTP detection is local and rule-based. It must not require a cloud API or LLM.

The detector returns a classification result rather than making the sender-filtering decision.

Example result:

```json
{
  "isOtp": true,
  "code": "482913",
  "confidence": 0.96,
  "matchedRule": "verification_phrase_numeric_code"
}
```

Initial detection signals may include:

- Phrases such as `verification code`, `one-time password`, `OTP`, `login code`, and `security code`.
- Numeric codes, typically 4–8 digits.
- Configurable service-specific patterns.
- Context indicating the code is used for authentication or verification.

Avoid classifying arbitrary account numbers, transaction IDs, phone numbers, or unrelated numeric strings as OTPs. Be conservative when confidence is low.

User settings:

- **Highlight OTPs:** forward normally and mark likely OTPs.
- **OTP only:** forward only messages classified as OTPs, except messages accepted via an explicit allow rule, which are always forwarded regardless of OTP classification.
- **Detection disabled:** do not classify messages.

Default: detection enabled, OTP-only disabled.

An explicit sender block always wins over OTP classification. An explicit sender allow match always forwards the message, even in OTP-only mode. OTP-only mode only withholds messages that reached the queue via the default filtering mode (not via an explicit allow rule). OTP detection never bypasses sender block rules.

### 4.4 Queue and offline behavior

The Android **SMS Queue** setting defaults to enabled.

- **Queue enabled:** accepted messages are persisted before delivery, survive process termination and device restart, remain pending while the Mac is disconnected, and resume automatically on reconnect. Delivery is at-least-once; the Mac deduplicates by stable message ID.
- Android clears a queued message's content only after a valid acknowledgement; the row remains as minimal delivery metadata (§6.1).
- Failed or interrupted queued delivery is retried.
- Queue expiration defaults to seven days. Users may choose 30 days or indefinite retention; expired, unacknowledged messages are removed according to that policy.
- **Queue disabled:** accepted SMS are not written to the outbound queue. A newly received message is sent only if an authenticated link is already ready; otherwise it is dropped and is not sent later. An in-flight live-only message may finish, but is not retried after a link loss.
- Disabling queueing pauses existing queued messages without deleting them. Re-enabling the setting resumes them. The explicit **Clear queued SMS** action deletes pending `QUEUED`/`SENDING` rows but retains acknowledged delivery metadata; an already transmitted message may still arrive at the Mac.

### 4.5 macOS history and notifications

- Persist a received message before acknowledging it.
- Keep message history indefinitely unless the user deletes messages.
- Deduplicate by stable message UUID.
- Display native macOS notifications when permitted. By default, notifications show the full sender and message body (including any OTP code); users may opt into a sender-only or reduced-content preview.
- Message persistence must work even when notification permission is denied.
- Notification preferences must support hiding message content, disabling notifications, and controlling sound.
- Do not include SMS bodies or OTP values in application logs.

### 4.6 Pairing

- One Android installation may have one paired Mac at a time; pairing a new Mac while one is already paired is rejected until the existing pairing is revoked.
- Pairing requires explicit user confirmation on both devices.
- A device identity established during pairing is valid for both BLE and local Wi-Fi; switching transports later does not require re-pairing.
- Establish persistent device identities and authentication credentials.
- Reconnection must authenticate the paired device.
- The user can revoke the paired Mac.
- Revocation invalidates the credentials and prevents future delivery until pairing is completed again. It does not delete the Android outbound queue or the Mac's message history; queued messages continue to follow their normal retention/expiration policy and will deliver if the device is re-paired before they expire.

### 4.7 Transport selection

The user explicitly chooses one transport:

- Bluetooth Low Energy (BLE)
- Local Wi-Fi

There is no automatic transport switching in the MVP. Switching transport must not clear the queue or alter message identity.

**BLE roles:**

- Android: GATT server/peripheral.
- macOS: GATT client/central.
- Use a custom GATT service and characteristics for control, message data, and acknowledgements.
- Support payload fragmentation and reassembly.
- Validate complete messages before persistence.

**Wi-Fi roles:**

- Android: local TCP server.
- macOS: TCP client.
- Use authenticated, encrypted communication.
- Use Bonjour/mDNS and Android NSD for discovery where available.
- Provide manual IP/port configuration as a fallback.
- Account for network isolation and local-network privacy permissions.

## 5. Delivery protocol

### 5.1 Design goals

The protocol must be transport-independent. BLE and Wi-Fi carry the same application-level message envelope and delivery semantics.

The system provides:

- At-least-once transmission.
- Idempotent message persistence on macOS.
- Stable message IDs.
- Explicit acknowledgements.
- Retry after connection loss.

Do not claim exactly-once network delivery. Exactly-once user-visible persistence is achieved through deduplication and transactional storage.

### 5.2 Message envelope

Example:

```json
{
  "protocol_version": 1,
  "message_id": "019a5c2e-0000-7000-8000-000000000001",
  "type": "sms.received",
  "timestamp": 1795782000,
  "payload": {
    "sender": "Bank",
    "body": "Your verification code is 482913",
    "received_at": 1795781990,
    "is_otp": true,
    "otp_code": "482913"
  }
}
```

The timestamps are Unix epoch seconds. The message ID is stable across retries.

### 5.3 Message types

| Type | Direction | Purpose |
|---|---|---|
| `pairing.request` | Both | Begin pairing |
| `pairing.confirm` | Both | Confirm pairing |
| `connection.hello` | Both | Establish authenticated session |
| `sync.request` | Mac → Android | Optional manual request for pending messages (see §5.4 — not required for normal reconnect-resume) |
| `sms.received` | Android → Mac | Deliver SMS |
| `message.ack` | Mac → Android | Confirm durable persistence |
| `message.reject` | Mac → Android | Reject an invalid, malformed, or oversized envelope — a permanent failure, distinct from a dropped connection |
| `connection.ping` | Both | Heartbeat |
| `connection.pong` | Both | Heartbeat response |
| `device.revoke` | Both | Revoke pairing |

### 5.4 Delivery sequence

1. Android creates a stable UUID and persists the accepted message.
2. Android sends the message.
3. Mac validates the authenticated session and message envelope.
4. Mac checks whether the UUID already exists.
5. If new, Mac inserts the message transactionally.
6. If already present, Mac does not create another history entry.
7. Mac sends an acknowledgement for that UUID.
8. Android validates the acknowledgement, clears the message body and OTP code from that row, and marks it `ACKNOWLEDGED` (the row itself is kept as a minimal metadata record; see §6.1).

If step 3 validation fails (unsupported protocol version, malformed envelope, or oversized payload), the Mac does not proceed to steps 4–7. It sends `message.reject` naming the message ID and failure reason instead of silently dropping the frame. Android treats this as a permanent failure for that message rather than retrying it indefinitely.

If the connection drops after Mac persistence but before Android receives the acknowledgement, Android retries. Mac recognizes the existing UUID and acknowledges it without generating a duplicate notification.

Resuming delivery after a reconnection is automatic on the Android side and does not depend on receiving a `sync.request`. `sync.request` is an optional, Mac-initiated manual trigger (for example, a user-facing "Sync Now" action) and is never required for normal operation.

### 5.5 Protocol framing

Define framing explicitly in `protocol/specification.md`.

- Wi-Fi: length-prefixed frames; define byte order and maximum frame size.
- BLE: fragment frames according to negotiated ATT payload size; include enough metadata to reassemble and validate the complete frame.
- Reject oversized, malformed, unsupported, or incomplete messages.
- Apply the same maximum logical message size across transports.

## 6. Data model

### 6.1 Android

#### `sms_messages`

| Field | Type | Notes |
|---|---|---|
| `id` | TEXT / UUID | Primary key, stable across retries |
| `sender` | TEXT | Original sender ID |
| `body` | TEXT nullable | SMS body; encrypt at rest; cleared once the row reaches `ACKNOWLEDGED` (see below) |
| `received_at` | INTEGER | Original SMS timestamp |
| `is_otp` | INTEGER | Boolean; retained after acknowledgement (classification only, not content) |
| `otp_code` | TEXT nullable | Extracted code; encrypt at rest; cleared once the row reaches `ACKNOWLEDGED` (see below) |
| `status` | TEXT | Queue state |
| `attempts` | INTEGER | Delivery attempts |
| `created_at` | INTEGER | Ingestion timestamp |
| `expires_at` | INTEGER nullable | Null for indefinite retention |
| `acknowledged_at` | INTEGER nullable | Set on acknowledgement |

Suggested states:

- `QUEUED`
- `SENDING`
- `ACKNOWLEDGED`

Once an acknowledgement has been durably processed, Android clears `body` and `otp_code` on that row rather than deleting the row outright. The row is retained as a minimal delivery record — `id`, `sender`, `is_otp`, `status` (`ACKNOWLEDGED`), `attempts`, `created_at`, `received_at`, and `acknowledged_at` — so the message content is never reconstructable from it after that point.

#### `filter_rules`

| Field | Type | Notes |
|---|---|---|
| `id` | TEXT / UUID | Primary key |
| `type` | TEXT | `ALLOW` or `BLOCK` |
| `match_type` | TEXT | `EXACT`, `CONTAINS`, `REGEX` |
| `pattern` | TEXT | Sender matching pattern |
| `enabled` | INTEGER | Boolean |

#### `app_settings`

Store:

- Default filtering mode.
- OTP detection enabled.
- OTP-only mode.
- Queue retention duration or indefinite flag.
- Selected transport.
- Paired Mac identity reference.
- Notification/privacy-related Android settings if needed.

### 6.2 macOS

#### `messages`

| Field | Type | Notes |
|---|---|---|
| `id` | TEXT / UUID | Primary key; unique message ID |
| `sender` | TEXT | Original sender |
| `body` | TEXT | Encrypt at rest |
| `received_at` | INTEGER | Original SMS timestamp |
| `delivered_at` | INTEGER | Time persisted on Mac |
| `is_otp` | INTEGER | Boolean |
| `otp_code` | TEXT nullable | Encrypt at rest |
| `notification_state` | TEXT | Notification bookkeeping |

#### `paired_device`

Store:

- Device ID.
- Device display name.
- Public identity key or certificate reference.
- Pairing timestamp.
- Last connection timestamp.
- Revocation state.

### 6.3 Retention semantics

**Android:**

- Seven days by default.
- Configurable, including indefinite.
- Expiration applies to undelivered queue items.
- Successfully acknowledged messages have their content (`body`, `otp_code`) cleared and are retained only as minimal metadata rows (see §6.1); they are not deleted outright.
- Changing transport does not clear the queue.

**macOS:**

- No automatic expiration.
- Keep all successfully received messages.
- User may delete individual messages or clear all history.
- Deletion from Mac history does not recreate an Android queue item.

## 7. Security and privacy requirements

SMS may contain bank and account-verification codes. Treat message content as sensitive.

- Pairing requires explicit confirmation on both devices.
- Authenticate peers on every new session.
- Use established cryptographic protocols; do not invent cryptography.
- Store Android secrets using Android Keystore.
- Store macOS secrets using Keychain.
- Encrypt message bodies and OTP values at rest.
- Use TLS 1.3 for Wi-Fi transport.
- For BLE, use authenticated application-level encryption in addition to Bluetooth link security.
- Validate message IDs, protocol versions, frame sizes, and payload fields.
- Revoke credentials when a device is unpaired.
- Never log message bodies, OTP codes, private keys, or authentication tokens.
- Do not transmit rejected messages.
- Do not add analytics or telemetry that contains message content.
- Provide a privacy-conscious notification preview setting.

Pairing should use a standard authenticated key-exchange and device-authentication design. The exact protocol and key lifecycle must be documented and reviewed before release.

**Implementation status (BLE, in transit):** post-authentication records are encrypted with AES-256-GCM under a per-session key derived via HKDF-SHA256 from the pairing token and resume nonces (see [protocol/bluetooth-test.md](protocol/bluetooth-test.md)). The pairing bootstrap, handshake records, and the GATT link layer are still plaintext, and storage is still unencrypted.

## 8. Platform implementation

### 8.1 Android stack

| Concern | Technology |
|---|---|
| Language | Kotlin |
| UI | Jetpack Compose |
| Persistence | Room |
| Async | Kotlin Coroutines |
| Deferred retry | WorkManager |
| BLE | Android Bluetooth GATT APIs |
| Wi-Fi | Kotlin TCP server |
| Discovery | Android NSD |
| Secrets | Android Keystore |
| Tests | JUnit, coroutine test tools, Android instrumentation |

Background behavior must use supported Android mechanisms. Evaluate Companion Device Manager and the appropriate foreground-service type for an active connected-device session. Do not assume an ordinary background coroutine or process will remain alive indefinitely.

SMS reception requires the appropriate Android permission and runtime handling. Google Play restricts SMS permissions; cross-device SMS synchronization may be eligible for an exception but approval is not automatic. Validate the distribution policy before committing to a public release.

### 8.2 macOS stack

| Concern | Technology |
|---|---|
| Language | Swift |
| UI | SwiftUI |
| App experience | Menu-bar application |
| BLE | CoreBluetooth |
| Wi-Fi | Network.framework |
| Discovery | Bonjour |
| Persistence | SQLite |
| Secrets | Keychain |
| Notifications | UserNotifications |
| Tests | XCTest |

Handle macOS Bluetooth and Local Network privacy permissions. Notification permission denial must not prevent message persistence.

## 9. Reliability and failure handling

| Failure | Expected behavior |
|---|---|
| Mac disconnected | Keep accepted messages queued on Android |
| Android process terminated | Recover queue from Room |
| Android device restarted | Recover queue and pairing state |
| Mac app restarted | Recover history and deduplication state |
| Connection drops during transfer | Retry with same message UUID |
| Mac persisted but ACK lost | Retransmission is deduplicated and acknowledged |
| Notification permission denied | Persist message; do not block ACK |
| Queue item expires | Delete according to configured retention |
| Pairing revoked | Reject future sessions |
| Invalid protocol payload | Reject via explicit `message.reject`; do not persist or acknowledge as successful; Android marks that item permanently failed rather than retrying indefinitely |
| Transport changed | Preserve queue and message IDs |

Retries should use bounded exponential backoff with jitter while connected/retrying. Avoid tight retry loops and excessive battery use.

## 10. MVP acceptance criteria

### Normal delivery

- Both applications are paired and connected.
- Android receives an SMS.
- The message passes filtering.
- Android persists and transmits it.
- Mac persists it before acknowledgement.
- A native notification is requested.
- The message appears exactly once in history.

### Offline queue

- Mac is disconnected.
- Android receives five allowed messages.
- All five are persisted.
- Mac reconnects using the selected transport.
- All five are delivered.
- No message is duplicated in Mac history.

### Interrupted acknowledgement

- Mac persists a message.
- The connection drops before Android receives the acknowledgement.
- Android retries with the same UUID.
- Mac recognizes the existing message.
- Mac acknowledges without creating a duplicate notification.

### Filtering

- Explicit block rules override allow rules and OTP classification.
- Allowlist mode rejects unmatched senders.
- Blocklist mode accepts unmatched senders.
- Exact, contains, and regex matching are tested.
- Alphanumeric sender IDs are supported.

### OTP

- Known OTP examples are classified.
- Common false positives are tested.
- OTP-only mode works.
- OTP detection does not bypass sender blocks.
- Explicit allow-listed senders are forwarded in OTP-only mode even when the message is not classified as an OTP.
- Detection works offline.

### Retention

- Android defaults to seven-day queue retention.
- Indefinite retention is supported.
- Expired unacknowledged items are removed.
- Acknowledged items have their content cleared and are retained on Android only as minimal metadata (id, sender, status, timestamps).
- Mac history survives app restarts and has no automatic expiration.

### Security

- Unpaired devices cannot receive messages.
- Revoked credentials cannot reconnect.
- Message bodies and OTPs do not appear in logs.
- Wi-Fi communication is authenticated and encrypted.
- Stored message content is protected at rest.

## 11. MVP exclusions and future work

Keep these out of the first release:

- SMS sending from Mac.
- Multiple phones or Macs.
- Cloud relay.
- Remote access.
- Android notification mirroring.
- Contact integration.
- Conversation threads.
- Automatic OTP clipboard copying.
- Advanced rule scripting.
- Analytics.

Potential future features should be evaluated only after the MVP's reliability and privacy requirements are met.

## 12. Release strategy

1. Private Android APK and macOS development build.
2. Validate permissions and background execution on real devices.
3. Private beta with signing and installation documentation.
4. Google Play permission-policy review for SMS access.
5. Signed and notarized macOS distribution.
6. Public release after security, privacy, and reliability checks.

## 13. Definition of MVP complete

The MVP is complete when one Android phone and one paired Mac can:

- Pair securely.
- Use either manually selected BLE or local Wi-Fi.
- Receive and filter incoming SMS.
- Detect likely OTPs locally.
- Queue messages while disconnected.
- Deliver pending messages after reconnection.
- Persist messages on Mac without duplicates.
- Display native notifications.
- Maintain permanent Mac history.
- Recover correctly after application and device restarts.

The most important release gate is successful real-device validation of SMS permissions, background execution, and transport reconnection. Do not treat these as solved merely because a foreground prototype works.
