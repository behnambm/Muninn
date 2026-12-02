# Muninn — Architecture

**Document version:** 1.1  
**Status:** Finalized MVP architecture  
**Scope:** Android-to-macOS SMS forwarding over BLE or local Wi-Fi (SMS only; MMS and RCS are out of scope)

## 1. Architectural overview

Muninn is a local-first, two-application system.

- The Android application is the source of truth for SMS ingestion, filtering, OTP classification, and pending delivery.
- The macOS application is the destination of forwarded messages, the permanent message-history store, and the notification endpoint.
- BLE and local Wi-Fi are interchangeable transports for one versioned application protocol.
- There is no backend, account system, cloud relay, or internet dependency.

The architecture prioritizes reliable delivery, privacy, native operating-system integration, and a small implementation surface.

## 2. Context and container view

```mermaid
flowchart TB
    subgraph Android["Android application — Kotlin"]
        SMS["SMS ingestion"]
        FILTER["Sender filtering"]
        OTP["OTP detector"]
        QUEUE[("Room outbound queue")]
        DELIVERY["Delivery coordinator"]
        ATM["Transport manager"]
        BLE_S["BLE GATT server"]
        WIFI_S["Local TCP server"]

        SMS --> FILTER --> OTP --> QUEUE
        QUEUE --> DELIVERY --> ATM
        ATM --> BLE_S
        ATM --> WIFI_S
    end

    subgraph Mac["macOS application — Swift"]
        BLE_C["CoreBluetooth client"]
        WIFI_C["Network.framework client"]
        MUX["Transport receiver"]
        VALIDATE["Protocol validation"]
        MDB[("SQLite history")]
        NOTIFY["Notification manager"]

        BLE_C --> MUX
        WIFI_C --> MUX
        MUX --> VALIDATE --> MDB
        MDB --> NOTIFY
    end

    BLE_S <-->|BLE GATT| BLE_C
    WIFI_S <-->|Authenticated TCP| WIFI_C
    MDB -->|"ACK after durable commit"| DELIVERY
```

## 3. Architectural principles

### 3.1 Transport independence

Business logic must not depend on BLE or Wi-Fi.

The filtering engine, OTP detector, queue, message identity, acknowledgement semantics, and history model are transport-independent.

Transport-specific code is limited to:

- Connection establishment and teardown.
- Discovery.
- Framing and fragmentation.
- Byte transport.
- Transport-specific connection state and errors.

### 3.2 Persist before sending

Android must persist an accepted SMS before attempting delivery.

macOS must persist a received message before acknowledging it.

This ordering is the foundation of recoverable delivery.

### 3.3 Stable identity and idempotency

Every accepted SMS receives a stable UUID on Android. Retries reuse that UUID.

The Mac enforces a unique constraint on the message ID. A duplicate transmission is acknowledged but does not create a second history record or notification.

### 3.4 Local-first privacy

No message content leaves the local phone-to-Mac connection. No account or cloud service is required.

Rejected messages are not transmitted. Message content and OTP values must not appear in logs. Because Muninn does not need to be the default SMS app, a message that is rejected by a filter rule or withheld by OTP-only mode is not deleted or altered on the phone — it remains in the device's native Messages app exactly as it would without Muninn installed.

### 3.5 Prefer simple, explicit components

Use platform-native APIs and a small number of components. Avoid generic frameworks, excessive abstraction, and premature plugin systems.

### 3.6 Replaceable components

Both apps must depend on narrow, stable contracts at major component boundaries: Kotlin interfaces on Android and Swift protocols on macOS. This applies to SMS ingestion, sender filtering, OTP detection, queue and history storage, delivery coordination, pairing and authentication, transport, protocol validation, and notification delivery. The UI uses these contracts rather than calling storage or transport implementations directly.

Define each contract in terms its caller needs: inputs, results, errors, and behavioral guarantees. Keep framework types such as Room entities and CoreBluetooth objects inside their implementations. Each app selects concrete implementations at startup and passes them to their consumers; individual components do not construct each other's dependencies. Private helpers and plain data types do not need interfaces.

**Replacement test:** an implementation that honors the same contract can be swapped by changing only that component and the app's startup wiring. Verify this with contract tests. For example, a replacement Mac history store must still commit before reporting success and distinguish a new UUID from a duplicate. The receiver's ACK and notification logic should need no edits. If the contract itself must change, make the compatibility impact explicit rather than treating it as an internal upgrade.

## 4. Component responsibilities

### 4.1 Android

#### SMS ingestion

Responsibilities:

- Receive incoming SMS events.
- Reassemble multipart SMS.
- Extract sender, body, and received timestamp.
- Validate basic input.
- Hand the message to the filtering pipeline.
- Persist accepted messages before returning from the ingestion flow.

Constraints:

- Keep broadcast receiver work short.
- Do not perform network I/O in the receiver.
- Do not read historical SMS in the MVP.
- Do not process MMS or RCS; only standard SMS broadcast intents are in scope.
- Handle permission denial explicitly.

#### Filtering engine

Responsibilities:

- Apply enabled sender rules.
- Enforce block-overrides-allow precedence.
- Apply the default allowlist or blocklist mode.
- Return an explicit accept/reject decision and reason.

The filtering engine must be deterministic and independently unit-testable.

OTP-only forwarding mode is enforced downstream of this decision (by the delivery coordinator), not inside the filtering engine. An explicit allow match always forwards the message regardless of OTP-only mode; OTP-only mode only withholds messages that were accepted via the default mode (neither an explicit block nor an explicit allow match).

#### OTP detector

Responsibilities:

- Classify likely OTP messages.
- Optionally extract a likely code.
- Return confidence and matched rule metadata.
- Avoid cloud APIs and LLMs.

It must not override sender-block rules, and it must not override an explicit sender-allow match: OTP-only forwarding applies only to messages accepted via the default filtering mode, never to explicitly allowed senders.

#### Outbound queue

Responsibilities:

- When the **SMS Queue** setting is enabled (default), persist accepted messages, track status/attempts, apply expiration, and provide pending messages to the delivery coordinator.
- When disabled, do not persist accepted message content; route each newly received SMS to a one-shot send only if an authenticated link is already ready. Otherwise drop it rather than retaining it for later.
- Keep existing pending rows paused while queueing is disabled; resume them if re-enabled. An explicit clear action removes only pending `QUEUED`/`SENDING` rows.
- On a valid queued-message acknowledgement, clear that row's body and OTP code rather than deleting it; retain minimal metadata (id, sender, status, timestamps).

SQLite is the persistence boundary. Enabled queue state must survive process termination and device restart; live-only messages are never recoverable after a failed send.

#### Delivery coordinator

Responsibilities:

- Drain persisted messages only while queueing is enabled.
- Support a one-shot live send that is tracked in memory for ACK handling but is never stored or requeued.
- Process acknowledgements and move to the next queued message only when queueing remains enabled.
- Retry queued failures and avoid duplicate concurrent sends; live-only sends are dropped on link loss.
- Resume persisted work after reconnection or process restart.

Use bounded exponential backoff with jitter. Do not busy-loop.

Resuming delivery after a reconnection is automatic and does not depend on receiving a `sync.request` from the Mac. `sync.request` is an optional, Mac-initiated manual trigger (for example, a user-facing "Sync Now" action) and must not be required for normal operation.

#### Transport manager

Responsibilities:

- Instantiate the user-selected transport.
- Expose connection state.
- Start and stop transport sessions.
- Route outgoing protocol frames.
- Deliver incoming protocol frames to the protocol/session layer.

Manual selection is authoritative. Do not silently switch between BLE and Wi-Fi.

### 4.2 macOS

#### Transport clients

BLE and Wi-Fi clients establish a connection to the paired Android device and move protocol frames. They do not interpret SMS filtering or OTP policy.

#### Session and protocol receiver

Responsibilities:

- Authenticate the paired device.
- Validate protocol version and frame structure.
- Enforce message-size limits.
- Decode application envelopes.
- Route messages to persistence.

#### History store

Responsibilities:

- Persist each new message transactionally.
- Enforce uniqueness on message UUID.
- Retain messages until explicit user deletion.
- Support search and filtering.
- Store notification bookkeeping separately from message delivery.

SQLite is preferred for explicit schema and transaction behavior.

#### Notification manager

Responsibilities:

- Request and respect macOS notification authorization.
- Display notifications according to privacy preferences.
- Avoid duplicate notifications for duplicate message IDs.
- Never block message persistence or acknowledgement.

## 5. Delivery protocol and state machine

### 5.1 Android queue state

```mermaid
stateDiagram-v2
    [*] --> QUEUED
    QUEUED --> SENDING: Selected for delivery
    SENDING --> ACKNOWLEDGED: Valid ACK received
    SENDING --> QUEUED: Timeout or transport failure
    QUEUED --> EXPIRED: Retention period elapsed
    ACKNOWLEDGED --> [*]
    EXPIRED --> [*]
```

`ACKNOWLEDGED` is a transient terminal state before the outbound queue row has its message content (body, OTP code) cleared and is reduced to a non-sensitive delivery-metadata record. The row itself is not deleted.

### 5.2 Mac persistence state

The Mac should use a transaction:

1. Validate the authenticated session and envelope.
2. Begin database transaction.
3. Insert the message if its UUID does not already exist.
4. Commit.
5. Send acknowledgement.
6. Schedule notification if the message was newly inserted and notification policy permits it.

If the UUID already exists, skip insertion and notification, then acknowledge it.

If validation in step 1 fails (unsupported protocol version, malformed envelope, or oversized payload), the Mac does not persist the message or proceed to the steps above. It responds with `message.reject`, naming the message ID and rejection reason, instead of silently dropping the frame or sending an acknowledgement. Android treats `message.reject` as a permanent failure for that message rather than retrying it indefinitely.

Notification presentation is not part of the acknowledgement contract. A denied notification permission must not cause message retransmission.

### 5.3 Delivery guarantee

The network provides at-least-once transmission. The Mac database provides idempotent persistence.

Do not claim exactly-once transport delivery. The desired user-visible behavior is one persistent history record and at most one notification attempt per message ID.

## 6. Application protocol

The application protocol is shared across BLE and Wi-Fi.

### 6.1 Envelope

```json
{
  "protocol_version": 1,
  "message_id": "uuid",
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

The protocol specification must define:

- Field types and required/optional fields.
- Timestamp units.
- UUID format.
- Maximum payload and frame sizes.
- Encoding (UTF-8 JSON for initial version).
- Error behavior.
- Version compatibility rules.
- Framing and fragmentation.
- Authentication and session establishment.

### 6.2 Message types

| Type | Direction | Description |
|---|---|---|
| `pairing.request` | Both | Begin pairing |
| `pairing.confirm` | Both | Confirm pairing |
| `connection.hello` | Both | Establish session |
| `sync.request` | Mac → Android | Optional manual request for pending messages (not required for normal reconnect-resume; see §4.1 Delivery coordinator) |
| `sms.received` | Android → Mac | Deliver SMS |
| `message.ack` | Mac → Android | Confirm durable persistence |
| `message.reject` | Mac → Android | Reject an invalid, malformed, or oversized envelope — a permanent failure, distinct from a dropped connection |
| `connection.ping` | Both | Heartbeat |
| `connection.pong` | Both | Heartbeat response |
| `device.revoke` | Both | Revoke pairing |

### 6.3 Framing

**Wi-Fi:**

- Use length-prefixed frames.
- Define byte order.
- Reject frames above the protocol maximum.
- Use TLS 1.3.
- Do not assume a TCP read corresponds to one complete application message.

**BLE:**

- Android hosts a custom GATT service.
- Mac connects as a GATT central.
- Define characteristics for control, message data, and acknowledgements.
- Negotiate payload limits.
- Fragment large frames and include sequence/fragment metadata.
- Reassemble before JSON decoding and validation.
- Handle disconnects during fragmentation by discarding incomplete in-memory frames and retrying the complete logical message.

## 7. Transport architecture

### 7.1 Common conceptual interface

The exact interface should reflect asynchronous platform APIs, but the boundary should provide equivalent capabilities:

```text
Transport
  connect()
  disconnect()
  send(frame)
  receive()
  connectionState()
```

The interface should expose typed errors and connection state rather than leaking Android or CoreBluetooth types into shared application logic.

### 7.2 BLE

**Android:** GATT server/peripheral.  
**macOS:** CoreBluetooth central/client.

Responsibilities:

- Advertise/discover the custom service.
- Establish a connection.
- Authenticate the paired device at the application layer.
- Exchange control and data frames.
- Fragment/reassemble payloads.
- Detect disconnects and notify the delivery coordinator.

Background constraints:

- Do not assume the Android process or BLE connection remains alive indefinitely.
- Evaluate Android Companion Device Manager and the appropriate foreground-service behavior.
- Validate CoreBluetooth background and restoration behavior on real macOS hardware.
- Test sleep/wake, screen lock, process termination, and Bluetooth toggling.

### 7.3 Local Wi-Fi

**Android:** TCP server.  
**macOS:** Network.framework TCP client.

Responsibilities:

- Discover the Android endpoint through NSD/Bonjour where possible.
- Offer manual IP/port entry as a fallback.
- Authenticate the paired device.
- Establish TLS 1.3.
- Exchange length-prefixed protocol frames.
- Detect network changes and reconnect only while Wi-Fi remains the selected transport.

Considerations:

- Android local-network and background-execution restrictions.
- macOS Local Network privacy permission.
- Bonjour service declaration and discovery.
- Guest Wi-Fi and client isolation.
- Different subnets and multicast filtering.
- Firewall prompts and endpoint changes.

## 8. Pairing and security architecture

Pairing is a security-sensitive workflow.

### 8.1 Pairing flow

1. User starts pairing on Android.
2. Android makes itself discoverable through the selected transport.
3. Mac discovers or manually selects the phone.
4. Both apps display a short authentication value or equivalent confirmation.
5. User confirms the same pairing on both devices.
6. The devices establish and store persistent identities/credentials.
7. Future sessions authenticate the paired identity.
8. User can revoke the pairing from either application.

Pairing while an existing pairing is active is rejected; the user must revoke the current pairing first. A device identity established during pairing is valid across both transports — pairing over BLE does not need to be repeated when the user later switches to Wi-Fi, and vice versa. Revoking a pairing invalidates credentials for future sessions but does not delete the Android outbound queue or the Mac history store; queued messages simply continue to follow their normal expiration policy and will deliver if the device is re-paired in time.

### 8.2 Cryptographic requirements

- Use established authenticated key exchange and device authentication.
- Do not invent a cryptographic protocol.
- Use TLS 1.3 for Wi-Fi.
- Use authenticated application-level encryption for BLE in addition to link security. *(Implemented in the shipped BLE build: post-authentication records are AES-256-GCM under a per-session key derived via HKDF from the pairing token and resume nonces; the pairing/handshake bootstrap and the GATT link layer remain plaintext.)*
- Store Android private material in Android Keystore.
- Store macOS private material in Keychain.
- Bind sessions to the paired device identity.
- Revoke credentials on unpairing.
- Document key rotation and recovery behavior before public release.

### 8.3 Data protection

- Encrypt SMS bodies and OTP values at rest. *(Not yet implemented; the BLE link is now encrypted in transit, but storage remains plaintext.)*
- Keep logs free of message content and secrets.
- Do not transmit messages rejected by Android filtering.
- Provide notification-preview privacy controls.
- Avoid analytics that collect SMS metadata or content.
- Make Mac history deletion explicit and understandable.

## 9. Data ownership and retention

### Android owns

- SMS ingestion.
- Filtering rules and their evaluation.
- OTP classification.
- The SMS Queue preference.
- Pending outbound messages when queueing is enabled.
- Queue expiration and explicit pending-queue clearing.
- Live-only forwarding for new messages when queueing is disabled.

Default queue retention is seven days. The user may select indefinite retention. Successfully acknowledged messages have their content (body, OTP code) cleared and are retained only as minimal metadata rows; they are not deleted outright.

### macOS owns

- Successfully received message history.
- Search and history deletion.
- Notification bookkeeping.
- Local paired-device presentation/settings.

Mac history is retained indefinitely until the user deletes it. Mac deletion does not affect the Android queue or cause re-delivery.

## 10. Background execution and lifecycle

Background behavior is a major technical risk and must be validated early.

### Android

- The SMS receiver performs minimal work; it persists accepted messages only when queueing is enabled, otherwise it issues a one-shot live-send event that is dropped if no link is ready.
- Use WorkManager for deferred/recoverable work where appropriate.
- Use supported companion-device and foreground-service mechanisms for an active connected-device session where required.
- Do not rely on an always-running process.
- Recover pending queue items after process death and device restart.
- Document battery-optimization guidance only where necessary and justified by testing.

### macOS

- Implement a menu-bar application.
- Handle app launch, termination, sleep, wake, Bluetooth state changes, and network changes.
- Re-establish the selected transport when appropriate.
- Preserve history and deduplication state across restarts.
- Do not require the main settings window to remain open for delivery.

## 11. Suggested repository structure

```text
Muninn/
├── android/
│   └── app/src/main/kotlin/com/muninn/
│       ├── ingestion/
│       ├── filtering/
│       ├── otp/
│       ├── delivery/
│       ├── transport/
│       │   ├── ble/
│       │   └── wifi/
│       ├── pairing/
│       ├── storage/
│       └── ui/
│
├── macos/
│   ├── Muninn/
│   │   ├── App/
│   │   ├── Transport/
│   │   │   ├── BLE/
│   │   │   └── WiFi/
│   │   ├── Pairing/
│   │   ├── Receiver/
│   │   ├── History/
│   │   ├── Notifications/
│   │   └── Settings/
│   └── MuninnTests/
│
├── protocol/
│   ├── specification.md
│   ├── schemas/
│   ├── examples/
│   └── test-vectors/
│
├── docs/
│   ├── SPEC.md
│   ├── ARCHITECTURE.md
│   ├── security.md
│   └── decisions/
│
└── README.md
```

The protocol directory contains language-neutral documentation, schemas, examples, and test vectors. It is not a shared runtime library.

## 12. Testing architecture

### Unit tests

Android:

- Sender matching and precedence.
- OTP-only mode interaction with explicit allow rules.
- OTP detection and false positives.
- Queue state transitions.
- Content scrubbing (body/OTP code cleared, row retained) on acknowledgement.
- Retention/expiration.
- Retry/backoff behavior.
- Protocol encoding/decoding.
- Acknowledgement validation.
- `message.reject` handling for invalid/malformed envelopes.

macOS:

- Protocol validation.
- Database uniqueness and transactions.
- Duplicate-message handling.
- Notification policy.
- Search and history deletion.

### Integration tests

- BLE connection and frame exchange.
- Wi-Fi connection and frame exchange.
- Pairing and revocation.
- Queue delivery and acknowledgement.
- Transport interruption and retry.
- App restart recovery.

### End-to-end tests

1. Normal delivery.
2. Mac disconnected while several SMS messages arrive.
3. Connection drops after Mac persistence but before ACK.
4. Android process termination and restart.
5. Mac application termination and restart.
6. Android device restart.
7. Transport change with pending messages.
8. Notification permission denied.
9. Explicit sender block with OTP-like content.
10. Queue expiration.

### Real-device validation

Use the target Android phone and MacBook. Test:

- Android screen locked.
- Mac asleep and awake.
- Both apps backgrounded.
- Bluetooth toggled off/on.
- Wi-Fi changed or disconnected.
- Android battery restrictions.
- Process termination.
- Device restart.
- Reconnection after extended idle time.

## 13. Architecture decision records

The following decisions should be recorded and treated as constraints unless evidence justifies changing them.

| ID | Decision | Rationale |
|---|---|---|
| ADR-001 | Native Kotlin Android app | Direct access to SMS, BLE, background APIs |
| ADR-002 | Native Swift macOS app | Native menu-bar, CoreBluetooth, notifications |
| ADR-003 | No backend | Local-first privacy and lower operational cost |
| ADR-004 | Transport-independent protocol | BLE and Wi-Fi share delivery logic |
| ADR-005 | Manual transport selection | Explicit user control; predictable behavior |
| ADR-006 | Android persistent queue | Recoverable offline delivery |
| ADR-007 | Mac permanent history | User-requested message archive |
| ADR-008 | One paired Mac | Reduced pairing and synchronization complexity |
| ADR-009 | At-least-once send + idempotent persistence | Realistic recovery semantics |
| ADR-010 | Local OTP rules | Privacy, deterministic behavior, no external dependency |
| ADR-011 | Android owns filtering | Rejected messages never leave the phone |
| ADR-012 | Persist before ACK | Prevent loss when connection or notification fails |
| ADR-013 | Explicit allow rule overrides OTP-only mode | Predictable, user-controlled forwarding; avoids silently withholding trusted senders' routine messages |
| ADR-014 | Acknowledged outbound-queue rows are content-scrubbed, not deleted | Preserves minimal delivery diagnostics without retaining message content |
| ADR-015 | Mac notification previews show full content by default | Matches ordinary notification UX; sensitive-content hiding is an explicit opt-in |
| ADR-016 | Explicit `message.reject` protocol type | Lets Android distinguish a permanent rejection from a dropped connection instead of retrying indefinitely |
| ADR-017 | Major components depend on interfaces or protocols, not concrete implementations (§3.6) | A compatible replacement changes only its implementation and startup wiring, not its callers |

## 14. Technical validation gates

Do not build the complete product UI before these experiments pass.

### Gate 1 — SMS access

- Receive a new SMS without becoming the default SMS application.
- Verify required permissions and behavior on the target Android version.
- Assess Google Play policy eligibility for cross-device SMS synchronization.

### Gate 2 — BLE

- Exchange a test message with the phone screen locked.
- Test Mac sleep/wake and reconnection.
- Test Android process/background constraints.
- Record limitations rather than assuming permanent connectivity.

### Gate 3 — Wi-Fi

- Discover and connect on the same LAN.
- Connect through manual IP/port if discovery fails.
- Validate TLS identity and framing.
- Test network changes and local-network permissions.

### Gate 4 — Delivery

- Persist on Android.
- Deliver to Mac.
- Persist on Mac.
- Acknowledge.
- Interrupt before ACK and prove deduplication on retry.

A failed gate requires revisiting the design before expanding scope.

## 15. Implementation sequence

1. **M0 — Feasibility:** SMS permission experiment, BLE background experiment, Wi-Fi connection experiment.
2. **M1 — Protocol and pairing:** versioned envelope, identity, pairing, authenticated session.
3. **M2 — Transport prototypes:** BLE and Wi-Fi frame exchange.
4. **M3 — Android pipeline:** ingestion, filtering, OTP detection, Room queue.
5. **M4 — Mac receiver:** validation, SQLite persistence, deduplication, ACK.
6. **M5 — Notifications and history:** native notification behavior and searchable history.
7. **M6 — Reliability:** retries, expiration, process/device restart tests.
8. **M7 — Product UI and release:** settings, signing, notarization, Android distribution review.

## 16. Definition of done

The architecture is implemented when one Android phone and one paired Mac can securely use either manually selected transport to forward filtered incoming SMS, queue while disconnected, resume delivery after reconnection, persist messages without duplicates, display native notifications, and recover after application/device restarts.

The most important unresolved risks are Android SMS permission/distribution requirements and reliable background execution on both platforms. These must be demonstrated on real devices before public-release commitments.
