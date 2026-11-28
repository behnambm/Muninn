# ADR-018: Make the Android phone the scanner for the Bluetooth test build

**Scope:** the first installable Muninn prototype, not the full SMS MVP.

The user starts discovery and selects the Mac on the phone. To support that interaction directly, the Mac advertises a custom BLE service as a peripheral; the Android phone scans and connects as a central. The Mac remains responsible for approving the application pairing and receiving the test message. OS Bluetooth pairing prompts may also appear: a Bluetooth bond alone is not a Muninn approval.

This deliberately reverses the proposed BLE roles in the full MVP architecture. For this build the apps use the small [test protocol](../../protocol/bluetooth-test.md), **not** the versioned SMS envelope or its durable delivery contract. There is no SMS ingestion, message body transport, queue, permanent history, Wi-Fi, or background-delivery guarantee. In particular the test protocol does not provide the full architecture’s application-level authenticated encryption. Do not add sensitive message types to it. Design and review identity, application-level encryption, and restart/retry behavior before implementing real SMS.

Keep radio details behind platform interfaces. A replacement transport should not require the pairing UI or notification UI to call platform Bluetooth APIs directly.
