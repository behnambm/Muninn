@file:Suppress("DEPRECATION")
package com.muninn.transport.ble

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.*
import android.bluetooth.le.*
import android.content.Context
import android.content.pm.PackageManager
import android.os.*
import com.muninn.pairing.*
import com.muninn.noise.*
import com.muninn.delivery.DeliveryCoordinator
import com.muninn.filtering.FilterRule
import com.muninn.filtering.MatchType
import com.muninn.filtering.RuleTarget
import com.muninn.filtering.RuleType
import com.muninn.storage.SettingKeys
import com.muninn.storage.SqliteSmsStore
import java.util.UUID
import java.util.WeakHashMap
import java.util.Base64
import com.muninn.transport.ble.Field.*
import com.muninn.transport.ble.TraceEvent as E

internal enum class Stage { IDLE, PERMISSION, RADIO, STORAGE, PAUSED, SCAN, BACKOFF, CONNECT, SERVICES, HINT, SECURE, APPROVAL, PROBE, RESUME, READY, SENDING, PING, TEST }

/** The queue may synchronously start its next record from ACK handling before Central returns to READY. */
internal fun canTransmitQueuedSms(stage: Stage, writesBusy: Boolean): Boolean =
    !writesBusy && (stage == Stage.READY || stage == Stage.SENDING)

internal data class Screen(val stage: Stage, val status: String, val hint: String, val nearby: List<Mac>, val paired: Mac?, val provisional: Boolean, val diagnosticFailure: String, val smsPending: Int)
internal interface Central {
    fun copyableLogs(): String; fun pairClick(mac: Mac); fun permissionEvent(result: Boolean); fun bondChanged(device: BluetoothDevice?, previous: Int, current: Int)
    fun observe(update: ((Screen) -> Unit)?); fun unobserve(update: ((Screen) -> Unit)); var onBackgroundIdle: () -> Unit
    fun foreground(visible: Boolean); fun environmentChanged()
    fun scan(); fun stopScan(); fun pair(mac: Mac); fun reconnect(); fun disconnect(); fun prune(); fun test(); fun smsArrived(); fun close()
    fun startQrPairing(macPublicKey: ByteArray, invitation: ByteArray)
    fun sendLiveSms(payload: SmsPayload)
}

/** Main-looper owned. Activity recreation swaps only the view; Bluetooth objects never retain an Activity. */
@SuppressLint("MissingPermission")
internal class AndroidCentral(private val context: Context, store: PeerStore) : Central {
    private companion object {
        fun uuid(n: Int) = UUID.fromString("6b96000$n-12ab-4cd3-9012-789abcde0001")
        val SERVICE = uuid(1); val RX = uuid(2); val TX = uuid(3); val HINT = uuid(4)
        val CCCD = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
        val permissions = arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
    }
    private enum class Mode { NEW, DIRECT, CANDIDATE, QRPAIR }
    private val trace = ConnectionTrace(System::currentTimeMillis, SystemClock::elapsedRealtime)
    private var attempt = 0L
    private var lastScanAttempt = 0L
    private val linkIds = WeakHashMap<BluetoothGatt,Long>()
    private val advertised = mutableMapOf<String,String>() // lookup only; never export map keys
    private var chunkNumber = 0
    private var frameType = Symbol.UNKNOWN
    private fun log(event: E, fields: TraceFields.() -> Unit = {}) = trace.add(event,attempt,fields)
    override fun copyableLogs(): String {
        val app = context.packageManager.getPackageInfo(context.packageName,0)
        return trace.snapshot(app.versionName,app.longVersionCode,Build.VERSION.SDK_INT)
    }
    override fun permissionEvent(result: Boolean) { log(if(result) E.PERMISSION_RESULT else E.PERMISSION_REQUEST) { permissionFields() } }
    private fun TraceFields.permissionFields() {
        b(SCAN_PERMISSION,context.checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN)==PackageManager.PERMISSION_GRANTED)
        b(CONNECT_PERMISSION,context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT)==PackageManager.PERMISSION_GRANTED)
    }
    private fun bondOf(device: BluetoothDevice?) = runCatching { device?.bondState ?: -1 }.getOrDefault(-1)
    override fun bondChanged(device: BluetoothDevice?, previous: Int, current: Int) {
        // Only the active candidate matters; never collect an unrelated system bond event.
        if (device == null || gatt?.device != device) return
        log(E.BOND_CHANGE) { n(PREVIOUS,previous); e(OLD_BOND,TraceCodes.bond(previous)); n(CURRENT,current); e(BOND,TraceCodes.bond(current)) }
    }
    private val recovery = PairingRecovery(store)
    private val prefs = context.getSharedPreferences("connection-controls", Context.MODE_PRIVATE)
    private val pruner = PruneConnection(store, object : PruneJournal {
        override fun pending() = prefs.getBoolean("prune_incomplete", false)
        override fun begin() { check(prefs.edit().putBoolean("prune_incomplete", true).commit()) }
        override fun finish() { check(prefs.edit().remove("paused").remove("prune_incomplete").commit()) }
    })
    private var pruneIncomplete = false
    private var paused = prefs.getBoolean("paused", false)
    private val handler = Handler(Looper.getMainLooper())
    private val adapter get() = context.getSystemService(BluetoothManager::class.java)?.adapter
    private val discovery = DiscoveryState<BluetoothDevice>()
    private val plan get() = discovery.plan
    private val budget get() = discovery.budget
    private val observers = mutableListOf<(Screen) -> Unit>()
    override var onBackgroundIdle: () -> Unit = {}
    private var visible = false; private var closed = false
    private var stage = Stage.IDLE; private var status = "Ready to pair"; private var hint = ""
    // Only fixed application errors and numeric GATT statuses go here, never peer names or records.
    private var diagnosticFailure = "none"
    private var saved: Peer? = null; private var readable = true
    private val nearby get() = discovery.nearby
    private val devices get() = discovery.devices
    private var scanning: ScanCallback? = null; private var scanner: BluetoothLeScanner? = null
    private var mode: Mode? = null; private var target: Mac? = null
    private var gatt: BluetoothGatt? = null; private var rx: BluetoothGattCharacteristic? = null; private var tx: BluetoothGattCharacteristic? = null
    private var cachedSchema = false
    private var handshake: ResumeHandshake? = null
    private var sessionKey: ByteArray? = null
    private var qrPairing: PhonePairing? = null
    private var qrMacKey: ByteArray? = null
    private var qrInvitation: ByteArray? = null
    private val noiseIdentityStore by lazy { NoiseIdentityStore(context) }
    private var pairRetries = 0
    private val maxPairRetries = 2
    private var autoFailures = 0
    private var autoPairTarget: String? = null
    private var writes = Outbox(); private var lines = Lines()
    private val smsStore = SqliteSmsStore(context)
    private val autoConnect get() = smsStore.setting(SettingKeys.AUTO_CONNECT, "false") == "true"
    private val delivery = DeliveryCoordinator(
        smsStore,
        queueEnabled = { smsStore.setting(SettingKeys.SMS_QUEUE_ENABLED, "true") != "false" },
        transmit = ::transmitSms,
        trace = { log(it) }
    )
    private var task: Runnable? = null
    private val timeout = Runnable { log(E.TIMEOUT) { e(STAGE,stage) }; fail(Fault.TIMEOUT,if (stage == Stage.SECURE) "Mac did not confirm the reply subscription in time." else "Mac did not reply in time.") }
    private val scanTimeout = Runnable { finishScan() }
    private val heartbeat = Runnable {
        val g=gatt
        if (!closed && g != null && stage == Stage.READY && !writes.busy) {
            set(Stage.PING,"Connected • checking link…"); deadline(10_000)
            try { beginFrame(g,Symbol.PING,"PING") } catch (_: SecurityException) { fail(Fault.PERMISSION,"Bluetooth permission lost.") } catch (_: IllegalStateException) { fail(Fault.ILLEGAL_STATE,"Liveness check failed.") }
        }
    }
    private fun armHeartbeat() { handler.removeCallbacks(heartbeat); if (!closed && stage==Stage.READY) handler.postDelayed(heartbeat,30_000) }
    private fun ready(text: String) { autoFailures = 0; handler.removeCallbacks(timeout); set(Stage.READY,text); armHeartbeat(); if (gatt != null && !writes.busy) delivery.start() }
    init { log(E.START); load(); log(E.STORE_LOAD) { b(SAVED,saved!=null); b(PENDING,saved?.provisional==true); b(READABLE,readable); b(PAUSED,paused) } }
    private fun load() {
        try {
            pruneIncomplete = pruner.interrupted()
            if (!pruneIncomplete) saved = recovery.load()
            readable = !pruneIncomplete
        } catch (_: Exception) { readable = false }
    }
    private fun pause(value: Boolean) { paused = value; prefs.edit().putBoolean("paused", value).apply() }
    private fun publish() { val s = Screen(stage,status,hint,nearby.values.toList(),saved?.let { Mac(it.address,it.name) },saved?.provisional == true,diagnosticFailure,smsStore.pendingCount()); for (o in observers.toList()) runCatching { o(s) } }
    private fun set(s: Stage, text: String) { if (s != stage) log(E.STAGE) { e(FROM,stage); e(TO,s) }; stage = s; status = text; publish() }
    override fun observe(update: ((Screen) -> Unit)?) { if (update == null) observers.clear() else if (observers.none { it === update }) observers.add(update); log(E.VIEW_ATTACHED) { b(ATTACHED,update!=null) }; publish() }
    override fun unobserve(update: ((Screen) -> Unit)) { observers.removeAll { it === update } }
    override fun foreground(visible: Boolean) {
        if (closed) return
        log(E.FOREGROUND) { b(VISIBLE,visible) }; this.visible = visible
        if (!visible) {
            cancelTask(); endScan()
            // Keep an already-open link alive, and if there is a saved pairing but no live link,
            // keep reconnecting in the background (direct address + backoff, no scanning).
            when {
                gatt != null -> {} // keep the live link
                saved != null && !paused -> startRound()
                else -> maybeStopInBackground()
            }
        } else { environmentChanged(); armHeartbeat() }
    }
    private fun blocked(): Pair<Stage,String>? = when {
        pruneIncomplete -> Stage.STORAGE to "Prune incomplete. Reconnecting is blocked. Tap Prune connection to retry."
        !readable -> Stage.STORAGE to "Saved pairing is unreadable. Tap Prune connection to reset it explicitly."
        permissions.any { context.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED } -> Stage.PERMISSION to "Nearby devices permission is needed."
        !runCatching { adapter?.isEnabled == true }.getOrDefault(false) -> Stage.RADIO to "Bluetooth is off or unavailable. Turn it on to continue."
        else -> null
    }
    private fun allowed(): Boolean {
        if (closed) return false
        val b = blocked() ?: return true
        cancelTask(); endScan(); clearLink(); set(b.first,b.second); return false
    }
    private fun maybeStopInBackground() {
        if (!visible && (saved == null || paused) && gatt == null && scanning == null && task == null) onBackgroundIdle()
    }
    override fun environmentChanged() {
        val radio = runCatching { adapter?.state ?: -1 }.getOrDefault(-1)
        log(E.ENVIRONMENT) { permissionFields(); n(RADIO,radio); e(RADIO_NAME,TraceCodes.radio(radio)); b(VISIBLE,visible); e(STAGE,stage) }
        if (!allowed()) return
        if (task != null || scanning != null || gatt != null) return
        if (saved == null) set(Stage.IDLE,"Ready to scan for your first Mac")
        else if (paused) set(Stage.PAUSED,"Automatic reconnect paused") else startRound()
    }
    private fun cancelTask() { task?.let(handler::removeCallbacks); task = null }
    private fun later(ms: Long, action: () -> Unit) {
        cancelTask(); val next = object : Runnable { override fun run() { if (task !== this) return; task = null; if (allowed()) action() } }
        task = next; handler.postDelayed(next,ms)
    }
    private fun deadline(ms: Long) { log(E.TIMEOUT_ARMED) { n(DELAY_MS,ms); e(STAGE,stage) }; handler.removeCallbacks(timeout); handler.postDelayed(timeout,ms) }
    override fun reconnect() {
        if (!allowed() || saved == null || stage == Stage.READY || stage == Stage.TEST) return
        log(E.RETRY_NOW); pause(false); cancelTask(); endScan(); clearLink(); plan.reset(); hint = ""; startRound()
    }
    private fun startRound() {
        if (!allowed() || paused) return
        val peer = saved ?: return
        plan.begin(peer.address); open(Mac(peer.address,peer.name),Mode.DIRECT)
    }
    private fun retryRound() {
        if (!allowed() || paused || saved == null) return
        autoFailures++
        // Auto-connect's destructive last resort (prune + re-pair) needs a foreground scan, so only
        // do it while visible; in the background just keep retrying the saved address.
        if (visible && autoConnect && autoFailures >= 5) { lastResortRePair(); return }
        val ms = plan.backoffMs(); log(E.RETRY_SCHEDULED) { n(DELAY_MS,ms) }; set(Stage.BACKOFF,"Mac unavailable • retry in ${(ms+999)/1000}s")
        later(ms) { startRound() }
    }
    private fun lastResortRePair() {
        val addr = saved?.address ?: return
        log(E.PRUNE_REQUEST); advertised.clear()
        try {
            pruner.run {
                cancelTask(); endScan(); clearLink()
                // Same as prune(): late binder callbacks still check their original
                // ScanCallback/BluetoothGatt identity and cannot revive the link.
                handler.removeCallbacksAndMessages(null)
                discovery.prune()
                saved = null; paused = false; hint = ""; diagnosticFailure = "none"
            }
            log(E.PRUNE_DONE); readable = true; pruneIncomplete = false
            autoFailures = 0
            autoPairTarget = addr
            hint = "Auto-connect: pairing reset, searching for your Mac to re-pair…"
            val unavailable = blocked()
            if (unavailable != null) set(unavailable.first, unavailable.second)
            else startScan()
        } catch (_: Exception) {
            log(E.PRUNE_INCOMPLETE); trace.pinFailure(); readable = false; pruneIncomplete = true
            diagnosticFailure = "STORAGE: could not verify local prune"
            set(Stage.STORAGE, "Stopped using the link, but could not finish pruning local storage. Tap Prune connection to retry.")
        }
        maybeStopInBackground()
    }
    private fun nextCandidate() {
        if (!allowed() || paused) return
        val next = plan.next() ?: return retryRound()
        open(next,Mode.CANDIDATE)
    }
    override fun scan() {
        autoPairTarget = null
        if (!allowed() || saved != null || gatt != null || scanning != null) return
        startScan()
    }
    private fun startScan() {
        if (!allowed()) return
        val isRecovery = saved != null
        val now = SystemClock.elapsedRealtime(); val wait = budget.delayAt(now)
        if (wait > 0) { log(E.RETRY_SCHEDULED) { n(DELAY_MS,wait); e(STAGE,Stage.SCAN) }; set(Stage.BACKOFF,"Android scan cooldown • scanning in ${(wait+999)/1000}s"); later(wait) { startScan() }; return }
        val scanAttempt=trace.begin(!isRecovery); attempt=scanAttempt; lastScanAttempt=scanAttempt
        try {
            log(E.SCAN_START) { e(MODE,if(isRecovery) Symbol.RECOVERY else Symbol.PERSONAL) }; val le = adapter?.bluetoothLeScanner ?: return scanFailed(Fault.SCANNER_ABSENT,"Bluetooth scanner unavailable.")
            val cb = object : ScanCallback() {
                override fun onScanResult(type: Int, result: ScanResult) = enqueue(listOf(result))
                override fun onBatchScanResults(results: MutableList<ScanResult>) = enqueue(results.toList())
                private fun enqueue(results: List<ScanResult>) { handler.post {
                    if (scanning !== this) { trace.add(E.STALE_CALLBACK,scanAttempt) { e(CALLBACK,E.SCAN_RESULT) }; return@post }
                    try { var changed = false
                        for (r in results) {
                            val addr = r.device.address
                            if (addr !in nearby && nearby.size >= 64) continue
                            val publicLabel = r.scanRecord?.deviceName?.takeIf { Regex("M-[0-9A-Fa-f]{4}").matches(it) }
                            if(publicLabel != null) advertised[addr] = publicLabel
                            if(addr !in nearby) log(E.SCAN_RESULT) { n(COUNT,nearby.size+1); advertisedLabel(publicLabel) }
                            val mac = Mac(addr,r.scanRecord?.deviceName ?: r.device.name ?: "Muninn Mac")
                            devices[addr] = r.device
                            if (nearby.put(addr,mac) != mac) changed = true
                        }; if (changed) publish(); autoPairExact(); autoQrPair()
                    } catch (_: SecurityException) { scanFailed(Fault.PERMISSION,"Nearby devices permission was revoked.") }
                } }
                override fun onScanFailed(errorCode: Int) { handler.post { if (scanning === this) { log(E.SCAN_FAILURE) { n(STATUS,errorCode); e(STATUS_NAME,TraceCodes.scan(errorCode)) }; scanFailed(Fault.SCAN_CALLBACK_FAILED,"Android scanner returned error $errorCode.") } } }
            }
            advertised.clear(); nearby.clear(); devices.clear(); scanner=le; scanning=cb; budget.start(now)
            le.startScan(listOf(ScanFilter.Builder().setServiceUuid(ParcelUuid(SERVICE)).build()), ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(),cb)
            log(E.SCAN_ACCEPTED); set(Stage.SCAN,if (isRecovery) "Searching nearby for your paired Mac…" else "Scanning • select your Mac below")
            handler.postDelayed(scanTimeout,if (isRecovery) 5_500 else 14_000)
        } catch (_: SecurityException) { scanFailed(Fault.PERMISSION,"Nearby devices permission is required.") }
        catch (_: IllegalStateException) { scanFailed(Fault.SCANNER_STOPPED,"Bluetooth scanner stopped.") }
    }
    private fun endScan() {
        handler.removeCallbacks(scanTimeout); val cb = scanning; scanning = null
        if (cb != null) { log(E.SCAN_STOP) { n(COUNT,nearby.size) }; runCatching { scanner?.stopScan(cb) } }; scanner = null
    }
    private fun scanFailed(reason: Fault, why: String) { log(E.FAILURE) { e(STAGE,Stage.SCAN); e(REASON,reason) }; trace.pinFailure(); diagnosticFailure="SCAN: $why"; endScan(); autoPairTarget = null; hint=why; if (saved != null) retryRound() else set(Stage.IDLE,why) }
    private fun autoPairExact() {
        val target = autoPairTarget ?: return
        val mac = nearby[target] ?: return
        autoPairTarget = null
        pair(mac)
    }

    /** QR pairing does not know the Mac address up front; connect the first discovered Muninn Mac. */
    private fun autoQrPair() {
        if (qrMacKey == null) return
        val mac = nearby.values.firstOrNull() ?: return
        cancelTask(); endScan()
        pairRetries = 0
        pause(false); hint = ""
        open(mac, Mode.QRPAIR)
    }
    private fun finishScan() {
        endScan()
        if (autoPairTarget != null) {
            val mac = nearby.values.firstOrNull()
            autoPairTarget = null
            if (mac != null) { pair(mac); return }
            set(Stage.IDLE, "Auto-connect could not find your Mac to re-pair. Open Muninn on the Mac and scan again.")
            return
        }
        if (saved != null) { plan.collect(nearby.values); nextCandidate() }
        else set(Stage.IDLE,if (nearby.isEmpty()) "No Muninn Macs found. Open Muninn on the Mac and scan again." else "Choose the Mac you want to pair")
    }
    override fun stopScan() { if (saved == null) { autoPairTarget = null; cancelTask(); endScan(); set(Stage.IDLE,"Scan stopped") } }
    override fun pairClick(mac: Mac) { log(E.PAIR_CLICK) { permissionFields(); e(STAGE,stage); n(SCAN_ID,lastScanAttempt); advertisedLabel(advertised[mac.address]) } }
    override fun pair(mac: Mac) {
        autoPairTarget = null
        val decision = pairTapDecision(allowed(),saved!=null,gatt!=null,mac==nearby[mac.address])
        log(E.PAIR_TAP) { e(RESULT,decision); e(STAGE,stage); n(SCAN_ID,lastScanAttempt); advertisedLabel(advertised[mac.address]) }
        if (decision != PairTap.PROCEED) {
            if (decision==PairTap.STALE_SCAN_ROW) { hint="That scan result changed. Select the current Mac row or scan again."; publish() }
            return
        }
        pairRetries = 0
        pause(false); hint=""; cancelTask(); endScan(); open(mac,Mode.NEW)
    }

    /** Begin QR-verified pairing: scan, connect to the first Muninn Mac, and run Noise XK. */
    override fun startQrPairing(macPublicKey: ByteArray, invitation: ByteArray) {
        log(E.QR_PAIR_START) { b(SAVED, saved != null); e(STAGE, stage); b(RETURNED, allowed() && saved == null && gatt == null) }
        if (!allowed() || saved != null || gatt != null) return
        qrMacKey = macPublicKey.copyOf(); qrInvitation = invitation.copyOf()
        autoPairTarget = null; hint = ""; cancelTask(); endScan()
        startScan()
    }

    private fun handleNoiseFrame(g: BluetoothGatt, received: String) {
        val pairing = qrPairing
        val message = PairingProtocol.unframe(received) ?: return fail(Fault.INVALID_RECORD, "Malformed Noise frame.")
        if (pairing == null) return fail(Fault.INVALID_RECORD, "Unexpected Noise frame.")
        if (pairing.state == PhonePairing.State.CONFIRMED) {
            // Authenticated Noise transport carries application records.
            val plain = pairing.decryptIncoming(message) ?: return fail(Fault.INVALID_RECORD, "Noise record could not be authenticated.")
            handleAuthenticatedRecord(g, String(plain, Charsets.US_ASCII))
            return
        }
        val outgoing = pairing.advance(message)
        if (outgoing != null) beginFrame(g, Symbol.NOISE, PairingProtocol.frame(outgoing))
        when (pairing.state) {
            PhonePairing.State.CONFIRMED -> { persistNoisePeer(); ready("Connected • QR pairing verified") }
            PhonePairing.State.DENIED -> fail(Fault.PAIR_DENIED, "Mac declined pairing.")
            PhonePairing.State.FAILED -> fail(Fault.INVALID_RECORD, "QR pairing handshake failed.")
            else -> {}
        }
    }

    private fun handleAuthenticatedRecord(g: BluetoothGatt, line: String) {
        Wire.parseAck(line)?.let { id ->
            if (stage == Stage.SENDING) { delivery.onAck(id); if (!delivery.isBusy) ready("Connected • message delivered") }
            return
        }
        Wire.parseReject(line)?.let { r ->
            if (stage == Stage.SENDING) { delivery.onReject(r.id); if (!delivery.isBusy) ready("Connected • message rejected (${r.code})") }
            return
        }
        Wire.parseBlock(line)?.let { sender -> blockSender(g, sender); return }
        if (line == "PONG") { ready("Connected • link verified"); return }
        if (line == "RECEIVED") { ready("Connected • Mac confirmed the test message"); return }
        fail(Fault.UNEXPECTED_RECORD, "Unexpected authenticated record.")
    }

    private var qrConfirmed = false

    private fun persistNoisePeer() {
        val key = qrMacKey ?: return
        // Store the pinned, XK-authenticated Mac public key separately from the legacy token store.
        prefs.edit().putString("noise_peer", Base64.getEncoder().encodeToString(key)).commit()
        qrConfirmed = true
        qrInvitation = null; qrMacKey = null
        // Keep qrPairing alive: it holds the authenticated Noise transport for SMS/ACK.
    }
    private fun open(mac: Mac, kind: Mode) {
        attempt=trace.begin(kind==Mode.NEW); log(E.SELECT) { e(MODE,kind); if (mac.address in devices) n(SCAN_ID,lastScanAttempt); advertisedLabel(advertised[mac.address]) }
        mode=kind; target=mac; set(Stage.CONNECT,if (kind == Mode.NEW) "Connecting to ${mac.name} to pair…" else "Looking for your Mac • ${mac.address}")
        try {
            val device = devices[mac.address] ?: adapter?.getRemoteDevice(mac.address) ?: return fail(Fault.RADIO_ABSENT,"Bluetooth adapter unavailable.")
            log(E.CONNECT_GATT) { e(BOND,TraceCodes.bond(bondOf(device))) }; gatt = device.connectGatt(context,false,callbacks,BluetoothDevice.TRANSPORT_LE)
            gatt?.let { linkIds[it]=attempt }; log(E.CONNECT_RETURN) { b(RETURNED,gatt!=null) }; if (gatt == null) fail(Fault.OPEN_FAILED,"Could not open Bluetooth connection.") else deadline(if (kind == Mode.NEW) 20_000 else 8_000)
        } catch (_: SecurityException) { fail(Fault.PERMISSION,"Nearby devices permission is required.") }
        catch (_: IllegalArgumentException) { fail(Fault.ROUTE_INVALID,"Bluetooth address is unavailable.") }
        catch (_: IllegalStateException) { fail(Fault.RADIO_UNAVAILABLE,"Bluetooth adapter is not ready.") }
    }
    private fun event(link: BluetoothGatt, callback: E, action: () -> Unit) { handler.post {
        if (gatt !== link || closed) { trace.add(E.STALE_CALLBACK,linkIds[link] ?: 0L) { e(CALLBACK,callback) }; return@post }
        try { action() } catch (_: SecurityException) { fail(Fault.SECURITY_EXCEPTION,"Bluetooth permission was revoked.") }
        catch (_: IllegalArgumentException) { fail(Fault.INVALID_RECORD,"Invalid protocol record from candidate.") }
        catch (_: IllegalStateException) { fail(Fault.ILLEGAL_STATE,"Unexpected Bluetooth operation. Retrying safely.") }
    } }
    private val callbacks = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(g: BluetoothGatt, code: Int, state: Int) = event(g,E.LINK_CALLBACK) {
            log(E.LINK_CALLBACK) { n(STATUS,code); e(STATUS_NAME,TraceCodes.gatt(code,true)); n(STATE,state); e(STATE_NAME,TraceCodes.link(state)); e(BOND,TraceCodes.bond(bondOf(g.device))) }
            if (code != 0 || state == BluetoothProfile.STATE_DISCONNECTED) fail(Fault.LINK_LOST,"Bluetooth link lost ($code).")
            else if (state == BluetoothProfile.STATE_CONNECTED && stage == Stage.CONNECT) {
                set(Stage.SERVICES,"Discovering Muninn services…"); deadline(8_000); val started=g.discoverServices(); log(E.SERVICES_START) { b(RETURNED,started) }; if (!started) fail(Fault.DISCOVERY_NOT_STARTED,"Cannot discover services.")
            }
        }
        override fun onServiceChanged(g: BluetoothGatt) = event(g,E.SERVICE_CHANGED) { log(E.SERVICE_CHANGED); fail(Fault.SERVICE_CHANGED,"Mac Bluetooth services changed. Reconnecting with fresh services.") }
        override fun onServicesDiscovered(g: BluetoothGatt, code: Int) = event(g,E.SERVICES_CALLBACK) {
            log(E.SERVICES_CALLBACK) { n(STATUS,code); e(STATUS_NAME,TraceCodes.gatt(code)); b(EXPECTED,stage==Stage.SERVICES) }; if (stage != Stage.SERVICES) return@event
            val service=g.getService(SERVICE); val input=service?.getCharacteristic(RX); val output=service?.getCharacteristic(TX)
            log(E.SERVICES_CALLBACK) { b(Field.SERVICE,service!=null); b(RX_WRITE,input!=null && input.properties and BluetoothGattCharacteristic.PROPERTY_WRITE != 0); b(TX_NOTIFY,output!=null && output.properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY != 0); b(Field.CCCD,output?.getDescriptor(CCCD)!=null); b(HINT_READ,service?.getCharacteristic(HINT)?.let { it.properties and BluetoothGattCharacteristic.PROPERTY_READ != 0 }==true) }
            if (code != 0 || input == null || output == null || input.properties and BluetoothGattCharacteristic.PROPERTY_WRITE == 0 || output.properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY == 0) return@event fail(Fault.MISSING_SERVICE_OR_CAPABILITIES,"Muninn service or characteristics missing; check Mac app version.")
            rx=input; tx=output
            if (mode == Mode.QRPAIR) { subscribe(g); return@event }
            val ch=service.getCharacteristic(HINT)
            if (ch == null && mayProbeCachedService(mode==Mode.DIRECT,g.device.address==saved?.address,g.device.bondState==BluetoothDevice.BOND_BONDED)) {
                // The OS may retain the 0.1 GATT schema after updating both apps. Only the saved,
                // already-bonded direct link may proceed to a non-secret PROBE without the hint.
                log(E.SCHEMA_FALLBACK); cachedSchema=true; hint="Old Bluetooth service cache. Trying authenticated proof."
                subscribe(g); return@event
            }
            if (ch == null || ch.properties and BluetoothGattCharacteristic.PROPERTY_READ == 0) return@event fail(Fault.MISSING_HINT,"Candidate lacks secure reconnect. Update Muninn on your Mac.")
            set(Stage.HINT,"Checking Mac pairing status…"); deadline(5_000)
            val started=g.readCharacteristic(ch); log(E.HINT_READ_START) { b(RETURNED,started) }; if (!started) fail(Fault.HINT_NOT_STARTED,"Could not read discovery hint.")
        }
        override fun onCharacteristicRead(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray, s: Int) = hintRead(g,c,value.copyOf(),s)
        override fun onCharacteristicRead(g: BluetoothGatt, c: BluetoothGattCharacteristic, s: Int) { if (Build.VERSION.SDK_INT < 33) hintRead(g,c,c.value?.copyOf() ?: byteArrayOf(),s) }
        override fun onDescriptorWrite(g: BluetoothGatt, d: BluetoothGattDescriptor, code: Int) = event(g,E.CCCD_CALLBACK) {
            log(E.CCCD_CALLBACK) { n(STATUS,code); e(STATUS_NAME,TraceCodes.gatt(code)); b(EXPECTED,stage==Stage.SECURE && d.uuid==CCCD && d.characteristic.uuid==TX); e(BOND,TraceCodes.bond(bondOf(g.device))) }
            if (stage != Stage.SECURE || d.uuid != CCCD || d.characteristic.uuid != TX) return@event
            if (code != 0) return@event fail(Fault.SUBSCRIBE_CALLBACK_FAILED,"Reply subscription failed ($code).")
            if (mode == Mode.NEW) {
                val mac = checkNotNull(target)
                val peer = try { recovery.prepare(mac.address,mac.name,Wire::newToken) } catch (_: Exception) { return@event storageFailure() }
                saved=peer; set(Stage.APPROVAL,"Approve the new phone in Muninn on your Mac"); deadline(75_000)
                beginFrame(g,Symbol.PAIR,Wire.pair(peer.token,"${Build.MANUFACTURER} ${Build.MODEL}"))
            } else if (mode == Mode.QRPAIR) {
                val identity = noiseIdentityStore.loadOrCreate() ?: return@event storageFailure()
                val macKey = checkNotNull(qrMacKey); val invitation = checkNotNull(qrInvitation)
                val pairing = PhonePairing(RealNoiseCrypto)
                qrPairing = pairing
                val msg1 = pairing.beginFirstPair(identity.privateKey, macKey, invitation)
                if (pairing.state == PhonePairing.State.FAILED) return@event fail(Fault.INVALID_RECORD, "QR pairing handshake could not start.")
                set(Stage.APPROVAL,"Verifying the Mac from your QR code…"); deadline(75_000)
                beginFrame(g,Symbol.NOISE,PairingProtocol.frame(msg1))
            } else {
                val flow = ResumeHandshake(checkNotNull(saved).token); handshake=flow; set(Stage.PROBE,"Authenticating the saved Mac…"); deadline(8_000); beginFrame(g,Symbol.PROBE,flow.probe())
            }
        }
        override fun onCharacteristicWrite(g: BluetoothGatt, ch: BluetoothGattCharacteristic, code: Int) = event(g,E.WRITE_CALLBACK) {
            log(E.WRITE_CALLBACK) { n(STATUS,code); e(STATUS_NAME,TraceCodes.gatt(code)); n(CHUNK,chunkNumber); e(TYPE,frameType); b(EXPECTED,ch.uuid==RX && writes.busy) }
            if (ch.uuid != RX || code != 0 || !writes.busy) return@event fail(Fault.WRITE_CALLBACK_FAILED,"Bluetooth write failed ($code).")
            val next = writes.acknowledge(); if (next != null) send(g,next) else writes.takeReply()?.let { record(g,it) }
        }
        override fun onCharacteristicChanged(g: BluetoothGatt,ch: BluetoothGattCharacteristic,value: ByteArray)=notified(g,ch.uuid,value.copyOf())
        override fun onCharacteristicChanged(g: BluetoothGatt,ch: BluetoothGattCharacteristic) { if (Build.VERSION.SDK_INT < 33) notified(g,ch.uuid,ch.value?.copyOf() ?: byteArrayOf()) }
    }
    private fun hintRead(g: BluetoothGatt, ch: BluetoothGattCharacteristic, bytes: ByteArray, code: Int) = event(g,E.HINT_READ_CALLBACK) {
        log(E.HINT_READ_CALLBACK) { n(STATUS,code); e(STATUS_NAME,TraceCodes.gatt(code)); n(BYTES,bytes.size); b(EXPECTED,stage==Stage.HINT && ch.uuid==HINT) }
        if (stage != Stage.HINT || ch.uuid != HINT) return@event
        if (code != 0) return@event fail(Fault.HINT_CALLBACK_FAILED,"Could not verify discovery hint ($code).")
        val unpaired=bytes.contentEquals(byteArrayOf(0)); val matches=mode!=Mode.NEW && saved?.let { ResumeHint.match(it.token,bytes) }==true
        log(E.HINT_RESULT) { e(RESULT,if(unpaired) Symbol.UNPAIRED else if(matches) Symbol.MATCH else Symbol.MISMATCH) }
        if (mode == Mode.NEW) {
            if (bytes.contentEquals(byteArrayOf(0))) subscribe(g) else fail(Fault.PEER_NOT_AVAILABLE_FOR_FIRST_PAIR,"This Mac is already paired or incompatible. To start over, use Prune connection in Muninn on both devices.")
            return@event
        }
        if (bytes.contentEquals(byteArrayOf(0))) return@event fail(Fault.PEER_UNPAIRED,"Candidate has no saved pairing. Yours is retained. Check the Mac, or use Prune connection on both devices to start over.")
        if (!matches) return@event fail(Fault.HINT_MISMATCH,"Candidate is not your paired Mac. Searching other addresses.")
        subscribe(g)
    }
    private fun subscribe(g: BluetoothGatt) {
        val out = checkNotNull(tx); val desc = out.getDescriptor(CCCD) ?: return fail(Fault.NO_CCCD,"Missing reply subscription.")
        val registered=g.setCharacteristicNotification(out,true); log(E.LOCAL_NOTIFY) { b(RETURNED,registered); e(BOND,TraceCodes.bond(bondOf(g.device))) }; if (!registered) return fail(Fault.LOCAL_NOTIFY_FAILED,"Cannot enable notifications.")
        set(Stage.SECURE,"Subscribing to Mac replies…"); deadline(45_000)
        val v=BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
        val result=if(Build.VERSION.SDK_INT>=33) g.writeDescriptor(desc,v) else null
        val ok=if(result!=null) result==BluetoothStatusCodes.SUCCESS else { desc.value=v; g.writeDescriptor(desc) }
        log(E.CCCD_START) { b(RETURNED,ok); if(result!=null) { n(STATUS,result); e(STATUS_NAME,TraceCodes.initiation(result)) } }
        if(!ok) fail(Fault.CCCD_NOT_STARTED,"Cannot start reply subscription.")
    }
    private fun notified(g: BluetoothGatt,id: UUID,bytes: ByteArray) = event(g,E.NOTIFY_FRAGMENT) {
        log(E.NOTIFY_FRAGMENT) { n(BYTES,bytes.size); b(EXPECTED,id==TX) }
        if (id != TX) return@event
        for (line in lines.feed(bytes)) {
            log(E.FRAME_RX) { e(TYPE,TraceCodes.record(line)); b(WAITING_WRITE_ACK,writes.busy); e(STAGE,stage) }; writes.receive(line)?.let { record(g,it) }
            if (gatt !== g) return@event
        }
    }
    private fun record(g: BluetoothGatt,received: String) {
        if (received.startsWith(PairingProtocol.FRAME_PREFIX)) { handleNoiseFrame(g, received); return }
        val line = RecordCipher.openInbound(sessionKey, RecordCipher.AAD_MAC_TO_ANDROID, received)
            ?: return fail(Fault.INVALID_RECORD, "Reply was not authenticated or used a legacy plaintext record.")
        Wire.parseAck(line)?.let { id ->
            if (stage == Stage.SENDING) { delivery.onAck(id); if (!delivery.isBusy) ready("Connected • message delivered") }
            return
        }
        Wire.parseReject(line)?.let { r ->
            if (stage == Stage.SENDING) { delivery.onReject(r.id); if (!delivery.isBusy) ready("Connected • message rejected (${r.code})") }
            return
        }
        if (sessionKey != null) Wire.parseBlock(line)?.let { sender ->
            blockSender(g, sender); return
        }
        if (line == "BUSY") return fail(Fault.PEER_BUSY,"Mac is busy. Leave Muninn open; retrying with backoff.")
        if (line == "UNPAIRED") return fail(Fault.PEER_UNPAIRED,"Candidate reports no pairing. Local pairing was not removed.")
        if (line == "EXPIRED") return fail(Fault.LEASE_EXPIRED,"Mac session expired. Reconnecting without replaying any test.")
        if (line == "DENY") {
            if (mode == Mode.NEW && stage == Stage.APPROVAL) {
                try { recovery.deniedFirstPair(checkNotNull(saved)); saved=null } catch (_: Exception) { return storageFailure() }
                return fail(Fault.PAIR_DENIED,"Mac declined pairing. Choose the Mac again when ready.")
            }
            return fail(Fault.RESUME_DENIED,"Mac declined secure resume. Pairing retained; checking other candidates.")
        }
        when (stage) {
            Stage.PROBE -> {
                val proof=handshake?.respond(line) ?: return fail(Fault.PROOF_MISMATCH,"Candidate failed the Mac proof. No client proof sent.")
                set(Stage.RESUME,"Mac verified • confirming this phone…"); deadline(8_000); beginFrame(g,Symbol.RESUME,proof)
            }
            Stage.RESUME,Stage.APPROVAL -> {
                val approved=if(stage==Stage.RESUME) handshake?.accept(line)==true else mode==Mode.NEW && line=="OK"
                if(!approved) return fail(Fault.APPROVAL_INVALID,"Pairing or resume verification failed.")
                val peer=checkNotNull(saved); val mac=checkNotNull(target)
                try { saved=recovery.confirm(peer,mac.address,mac.name) } catch (_: Exception) { return storageFailure() }
                sessionKey = if (stage == Stage.RESUME) handshake?.sessionKey else RecordCipher.deriveSessionKey(peer.token, null, null)
                handshake=null; plan.reset(); hint=""; ready("Connected to ${mac.name}")
            }
            Stage.TEST -> if(line=="RECEIVED") ready("Connected • Mac confirmed the test message") else fail(Fault.INVALID_RECEIPT,"Unexpected test receipt.")
            Stage.PING -> if(line=="PONG") ready("Connected • link verified") else fail(Fault.INVALID_PONG,"Unexpected heartbeat reply.")
            else -> fail(Fault.UNEXPECTED_RECORD,"Unexpected message; session closed.")
        }
    }
    private fun beginFrame(g: BluetoothGatt,type: Symbol,line: String) {
        frameType=type; chunkNumber=0; log(E.FRAME_TX) { e(TYPE,type) }
        val wire = when {
            qrConfirmed && qrPairing?.state == PhonePairing.State.CONFIRMED ->
                PairingProtocol.frame(qrPairing!!.encryptOutgoing(line.toByteArray(Charsets.US_ASCII))
                    ?: return fail(Fault.INVALID_RECORD, "Noise transport unavailable."))
            else -> sessionKey?.let { RecordCipher.encrypt(it, RecordCipher.AAD_ANDROID_TO_MAC, line) } ?: line
        }
        send(g,writes.begin(wire))
    }
    private fun send(g: BluetoothGatt,bytes: ByteArray) {
        chunkNumber++; log(E.WRITE_START) { e(TYPE,frameType); n(CHUNK,chunkNumber); n(BYTES,bytes.size) }
        val ch=checkNotNull(rx); val type=BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        val result=if(Build.VERSION.SDK_INT>=33) g.writeCharacteristic(ch,bytes,type) else null
        val ok=if(result!=null) result==BluetoothStatusCodes.SUCCESS else { ch.writeType=type; ch.value=bytes; g.writeCharacteristic(ch) }
        log(E.WRITE_RESULT) { b(RETURNED,ok); n(CHUNK,chunkNumber); if(result!=null) { n(STATUS,result); e(STATUS_NAME,TraceCodes.initiation(result)) } }
        if(!ok) fail(Fault.WRITE_NOT_STARTED,"Bluetooth write could not start.")
    }
    override fun test() {
        val g=gatt ?: return; if(!allowed() || stage!=Stage.READY || writes.busy) return
        set(Stage.TEST,"Waiting for Mac receipt…"); deadline(15_000)
        try { beginFrame(g,Symbol.TEST,"TEST") } catch (_: SecurityException) { fail(Fault.PERMISSION,"Bluetooth permission lost.") } catch (_: IllegalStateException) { fail(Fault.ILLEGAL_STATE,"Bluetooth write failed.") }
    }
    private fun transmitSms(line: String) {
        val g=gatt ?: return
        if (!canTransmitQueuedSms(stage, writes.busy)) return
        set(Stage.SENDING,"Sending message…"); deadline(20_000)
        try { beginFrame(g,Symbol.SMS,line) } catch (_: SecurityException) { fail(Fault.PERMISSION,"Bluetooth permission lost.") } catch (_: IllegalStateException) { fail(Fault.ILLEGAL_STATE,"Bluetooth write failed.") }
    }
    /** Add an EXACT sender block rule requested by the Mac, then confirm or report the failure. */
    private fun blockSender(g: BluetoothGatt, sender: String) {
        val ok = try {
            if (sender.isBlank()) throw IllegalArgumentException("blank sender")
            smsStore.addRule(FilterRule(UUID.randomUUID().toString(), RuleType.BLOCK, RuleTarget.SENDER, null, MatchType.EXACT, sender, true))
            true
        } catch (_: Exception) { false }
        val reply = if (ok) Wire.blocked(sender) else Wire.blockFailed(sender)
        try { beginFrame(g, if (ok) Symbol.BLOCKED else Symbol.BLOCK_FAILED, reply) }
        catch (_: SecurityException) { fail(Fault.PERMISSION, "Bluetooth permission lost.") }
        catch (_: IllegalStateException) { fail(Fault.ILLEGAL_STATE, "Bluetooth write failed.") }
    }
    override fun smsArrived() { if (stage == Stage.READY && gatt != null && !writes.busy) delivery.start() }

    override fun sendLiveSms(payload: SmsPayload) {
        if (gatt == null || !allowed() || stage != Stage.READY || writes.busy) return
        // Queue-disabled messages are not persisted or retried; they are sent only on this live link.
        delivery.sendLive(payload)
    }
    private fun clearLink() {
        log(E.CLEANUP) { e(STAGE,stage); b(ATTACHED,gatt!=null) }
        delivery.onLinkLost()
        handler.removeCallbacks(timeout); handler.removeCallbacks(heartbeat)
        val old=gatt; gatt=null; if(old!=null){ runCatching { old.disconnect() }; runCatching { old.close() } }
        target=null; mode=null; rx=null; tx=null; handshake=null; sessionKey=null; cachedSchema=false; writes=Outbox(); lines=Lines()
        qrPairing?.close(); qrPairing=null; qrConfirmed=false; qrInvitation=null; qrMacKey=null
    }
    private fun storageFailure() {
        log(E.STORAGE_FAILURE) { e(STAGE,stage) }; trace.pinFailure()
        clearLink(); endScan(); cancelTask(); readable=false; set(Stage.STORAGE,"Could not save pairing safely. Restart Muninn to reload it; do not re-pair automatically.")
    }
    private fun fail(reason: Fault, why:String) {
        log(E.FAILURE) { e(STAGE,stage); e(REASON,reason) }; trace.pinFailure()
        diagnosticFailure = "${stage.name}: $why"
        val kind=mode; val wasLive=stage==Stage.READY || stage==Stage.TEST || stage==Stage.PING || stage==Stage.SENDING
        val repair=cachedSchema && !wasLive
        val retryTarget=target
        clearLink(); hint=if(repair) "$why Update Muninn on the Mac, then retry." else why
        if (!allowed()) { maybeStopInBackground(); return }
        // First pairing has no automatic retry loop, so a transient link drop during connect or
        // service discovery (the macOS-peripheral failure mode) must not strand the user. Only
        // retry before the credential exists; once a provisional pairing is saved, the normal
        // resume path recovers a lost approval and must not re-run prepare().
        if (kind==Mode.NEW && saved == null && retryTarget != null && isTransientLinkFailure(reason) && pairRetries < maxPairRetries) {
            pairRetries++
            set(Stage.BACKOFF,"Connection dropped during setup • retrying ${pairRetries}/$maxPairRetries")
            later(900) { open(retryTarget, Mode.NEW) }
            return
        }
        if (saved==null || paused) { set(if(paused) Stage.PAUSED else Stage.IDLE,why); maybeStopInBackground(); return }
        // Has a saved pairing and not paused: keep reconnecting, including in the background
        // (direct address + backoff; scanning stays a foreground-only step).
        if (!visible) { retryRound(); return }
        when {
            wasLive || kind==Mode.NEW -> retryRound()
            kind==Mode.DIRECT -> { set(Stage.BACKOFF,"Last address unavailable • starting discovery"); later(150){ startScan() } }
            else -> { set(Stage.BACKOFF,"Checking remaining candidates…"); later(150){ nextCandidate() } }
        }
    }
    private fun isTransientLinkFailure(reason: Fault) = reason == Fault.LINK_LOST || reason == Fault.TIMEOUT || reason == Fault.OPEN_FAILED || reason == Fault.ILLEGAL_STATE
    override fun disconnect() { log(E.DISCONNECT); pause(true); cancelTask(); endScan(); clearLink(); hint="Tap Reconnect now to resume automatic retries."; set(Stage.PAUSED,"Disconnected by you"); maybeStopInBackground() }
    override fun prune() {
        log(E.PRUNE_REQUEST); advertised.clear(); autoPairTarget = null
        // No allowed()/permission gate: deleting Muninn's own records never requires Bluetooth.
        try {
            pruner.run {
                cancelTask(); endScan(); clearLink()
                // This handler belongs solely to this central. Late binder callbacks still check
                // their original ScanCallback/BluetoothGatt identity and cannot revive the link.
                handler.removeCallbacksAndMessages(null)
                discovery.prune()
                saved = null; paused = false; hint = ""; diagnosticFailure = "none"
            }
            log(E.PRUNE_DONE); readable = true; pruneIncomplete = false
            hint = "Connection pruned on this phone. Prune on the Mac too, then tap Scan for Macs."
            val unavailable = blocked()
            if (unavailable != null) set(unavailable.first, unavailable.second)
            else set(Stage.IDLE, "Connection pruned • ready for a fresh scan")
        } catch (_: Exception) {
            log(E.PRUNE_INCOMPLETE); trace.pinFailure(); readable = false; pruneIncomplete = true
            diagnosticFailure = "STORAGE: could not verify local prune"
            set(Stage.STORAGE, "Stopped using the link, but could not finish pruning local storage. Tap Prune connection to retry.")
        }
        maybeStopInBackground()
    }
    override fun close() { log(E.CLOSED); closed=true; visible=false; cancelTask(); endScan(); clearLink(); handler.removeCallbacksAndMessages(null); observers.clear() }
}
