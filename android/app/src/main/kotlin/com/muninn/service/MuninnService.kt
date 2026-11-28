package com.muninn.service

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.bluetooth.BluetoothAdapter
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Binder
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import com.muninn.R
import com.muninn.ingestion.ACTION_SMS_INGESTED
import com.muninn.pairing.PrivatePeerStore
import com.muninn.storage.SqliteSmsStore
import com.muninn.transport.ble.AndroidCentral
import com.muninn.transport.ble.Central
import com.muninn.transport.ble.Screen
import com.muninn.transport.ble.Stage
import com.muninn.ui.MainActivity

/**
 * Owns the [AndroidCentral] and the shared [SqliteSmsStore] so an active BLE session survives the
 * Activity being closed. It promotes to a foreground service only while the session is READY and
 * stops itself (via [Central.onBackgroundIdle]) once the app is backgrounded with nothing live.
 */
class MuninnService : Service() {
    companion object {
        private const val CHANNEL_ID = "muninn_connection"
        private const val NOTIF_ID = 1
    }

    internal inner class LocalBinder : Binder() {
        val central: Central get() = this@MuninnService.central
        val store: SqliteSmsStore get() = this@MuninnService.store
    }

    private val binder = LocalBinder()
    private lateinit var central: AndroidCentral
    private lateinit var store: SqliteSmsStore
    private var foregrounded = false
    private var receiverRegistered = false
    private var wakeLock: PowerManager.WakeLock? = null

    private val smsReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == ACTION_SMS_INGESTED) central.smsArrived()
        }
    }

    private val bluetoothReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) { central.environmentChanged() }
    }

    override fun onCreate() {
        super.onCreate()
        createChannel()
        store = SqliteSmsStore(applicationContext)
        central = AndroidCentral(applicationContext, PrivatePeerStore(applicationContext))
        central.observe { onScreen(it) }
        central.onBackgroundIdle = {
            stopForeground(STOP_FOREGROUND_DETACH)
            foregrounded = false
            stopSelf()
        }
        registerDynamicReceiver(smsReceiver, IntentFilter(ACTION_SMS_INGESTED))
        registerDynamicReceiver(bluetoothReceiver, IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED))
        receiverRegistered = true
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(CHANNEL_ID, "Muninn connection", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Shown while Muninn forwards SMS to your Mac"
            }
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
    }

    private fun onScreen(screen: Screen) {
        if (shouldMaintain(screen)) {
            if (!foregrounded) {
                startForeground(NOTIF_ID, buildNotification())
                foregrounded = true
            }
            acquireWakeLock()
        } else {
            if (foregrounded) {
                stopForeground(STOP_FOREGROUND_DETACH)
                foregrounded = false
            }
            releaseWakeLock()
        }
    }

    // Keep the process foreground and the CPU awake while there is a saved pairing to maintain
    // (connected, delivering, or reconnecting after a range drop), unless the user paused it or
    // the radio/permission/storage is blocked. This covers BACKOFF/CONNECT/etc. so the Handler
    // backoff timer can fire during Doze and the phone can reconnect while locked.
    private fun shouldMaintain(screen: Screen): Boolean =
        screen.paired != null && screen.stage !in setOf(Stage.PAUSED, Stage.PERMISSION, Stage.RADIO, Stage.STORAGE)

    // Doze sleeps the CPU even with a foreground service, which stops the 30s heartbeat Handler,
    // lets the Mac's 120s lease expire, and then blocks SMS delivery while the screen is off.
    // A partial wake lock keeps the CPU awake while connected so the heartbeat and delivery run.
    private fun acquireWakeLock() {
        if (wakeLock == null) {
            wakeLock = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Muninn:connected")
                .apply { setReferenceCounted(false); acquire() }
        }
    }

    private fun releaseWakeLock() {
        val wl = wakeLock ?: return
        wakeLock = null
        if (wl.isHeld) wl.release()
    }

    private fun buildNotification(): Notification {
        val contentIntent = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.muninn_crow)
            .setContentTitle("Connected to your Mac")
            .setContentText("Forwarding messages…")
            .setOngoing(true)
            .setContentIntent(contentIntent)
            .build()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_NOT_STICKY

    override fun onBind(intent: Intent?): IBinder = binder

    override fun onDestroy() {
        if (receiverRegistered) {
            unregisterReceiver(smsReceiver)
            unregisterReceiver(bluetoothReceiver)
            receiverRegistered = false
        }
        releaseWakeLock()
        central.close()
        super.onDestroy()
    }

    private fun registerDynamicReceiver(receiver: BroadcastReceiver, filter: IntentFilter) {
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED)
        else registerReceiver(receiver, filter)
    }
}
