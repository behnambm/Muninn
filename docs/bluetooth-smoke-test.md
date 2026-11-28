# Connection recovery on a real phone and Mac

**First: keep the pairing.** Install both 0.2 builds in place and close any older running Mac copy. Open the Mac dashboard from the crow, check Bluetooth is enabled and permitted, unlock the Mac, and open the Android app with Nearby devices allowed. A previously accepted pairing should not ask you to approve the phone again. Android's foreground status is authoritative for whether a test can be sent; a saved device or a system Bluetooth bond alone is not a live connection.

## Recover without deleting data

| What you see | Try this first |
| --- | --- |
| Radio or permission unavailable | Turn Bluetooth on in system settings, grant Bluetooth/Nearby devices access, and return to Muninn. Find the Mac **in the app**, not by scanning in system Settings. |
| Mac absent, address changed, or sleeping | Wake the Mac, ensure the crow is running, and give discovery time to finish. Android can try the previous address and then search for a matching paired device. Use the reconnect control to request an immediate attempt. Don't repeatedly toggle Scan: Android rate-limits it. |
| Mac is running but not advertising, or still shows a stale session | Choose **Restart link** in the Mac dashboard, **not Prune connection**, then **Reconnect now** on Android. Restarting the receiver resets the live link, not its Keychain pairing. |
| Mismatched versions, Keychain locked or pairing really absent | Update both apps and unlock the Mac first. If you know a pairing was revoked or an app's credentials were deleted, deliberately forget the obsolete record and pair again. No failure by itself should cause Muninn to erase it. |
| Phone didn't receive confirmation after sending | The message may already appear on the Mac. Look there first; reconnecting should not send the test a second time. |

## Reading a pairing failure

Collect both reports with **Copy logs** immediately after **one** failed first-pair attempt, before restarting or pruning. The phone and Mac have separate clocks: compare UTC times approximately, then use the order of milestones and elapsed times within each report. The scan label is the Mac app’s temporary advertised label, not a permanent device identifier. An Android attempt number is local to the phone, not a shared Bluetooth connection ID.

| Last observation | What the two logs can establish |
| --- | --- |
| Android sees the right label, then fails during connect or service discovery | Seeing the advertisement is not a connection. macOS does not give the peripheral app a callback simply because a phone scanned it. A Mac trace showing only advertising is useful, not missing evidence to discard. |
| Android reads the discovery hint but never starts a pairing write | Compare the phone’s read result with the Mac’s read handling. First-time pairing checks that the Mac is unpaired before subscribing. A paired hint or inaccessible Keychain can prevent the request from being sent. |
| Android attempts to enable replies but the Mac never reports a subscription | Distinguish a local operation being *started* from the later callback reporting success. Compare the Android descriptor-write status. CoreBluetooth may not surface an OS-level refusal to the Mac app. |
| Android starts writing and the Mac receives only some chunks | Compare write-response statuses with Mac acceptance or rejection of those chunks. A partial record does not trigger an approval prompt. No packet contents are needed. |
| Mac assembles a complete pairing request | Look for the Mac’s decision: whether it raised a prompt, rejected the record, or reported that another request was pending. If a prompt was raised but not visible, report that distinction. |

These observations narrow the failing stage; a single generic GATT error, timeout, or lack of callbacks does not identify a hardware or OS root cause by itself.

## Device acceptance matrix

Run these checks with a physical Android 12+ phone and a Mac supporting BLE peripheral mode. They are **test instructions, not evidence that this hardware has passed**. If a check fails, tap **Copy logs** in each app and record the first failing step. **Copy connection status** is a short snapshot, not the event timeline. The reports are meant to be shareable; you do not need to capture pairing keys, Bluetooth addresses, or message contents.

| Scenario | Procedure | Expected result |
| --- | --- | --- |
| Diagnostic export without a pairing | Open Muninn on both devices before connecting. Click **Copy logs** on each, then attempt a single pairing and copy both reports again. | The first reports identify the builds and startup/radio state even without a peer. The second reports retain the initial attempt and its outcome, or show that the Mac saw no app callback. No report contains a permanent peer identifier, credential, notification body or clipboard code. |
| Prune from zero | Start with an existing or unfinished pairing. Turn off Bluetooth, cancel Prune once, then confirm **Prune connection** on both apps separately. Restart both apps and enable Bluetooth. | Cancel leaves the pairing intact. Confirmed prune leaves no saved peer and does not resume old attempts. A fresh scan and explicit Mac approval are needed before sending; earlier notification entries are not deleted by Prune itself. |
| In-place upgrade | Update both applications over the previous build, with their pairing still saved. | Resume without erasing the old credential or approving a new pairing request. |
| Accept/deny and lost reply | Decline the first request, then try again. On a later attempt interrupt Bluetooth immediately after Mac approval. | Denial does not enable Test. A saved/pending key can recover an approval even when its final OK was lost. |
| Rotation and cold restart | Rotate Android during connection; quit/relaunch the Mac; close and reopen the phone app. | No competing connection loops or stale Ready state. Reconnect without re-pairing and send one test. |
| Radio and permission recovery | Turn each device’s Bluetooth off/on separately; deny and regrant Nearby devices; return to the app. | Paused/unavailable is distinct from connected. Reconnect when usable again, without clearing pairing. |
| Range and sleep/wake | Move out of range or sleep the Mac, then bring it back. Also restart the receiver while Ready. | Return to a verified session. No need to choose or forget a differently addressed Mac. |
| Other Muninn Macs nearby | Place an unrelated Mac advertising the same service nearby, optionally while the paired one is off. | The phone should not approve the wrong peer, disclose its saved key, or ask that unrelated Mac to pair during rediscovery. |
| Intentional disconnect | Pause/disconnect from the phone during a reconnect attempt, wait for a normal retry interval, then reconnect manually. | No immediate unwanted reconnect, and a manual retry works. |
| Repeated delivery | Send once, disconnect mid-test, reconnect, and send another test deliberately. | An ambiguous delivery is not silently replayed. Test is enabled only on an authenticated link; independent notifications are preserved. |
