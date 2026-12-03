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
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import androidx.core.content.ContextCompat
import com.muninn.R
import com.muninn.ingestion.ACTION_SMS_INGESTED
import com.muninn.ingestion.ACTION_SMS_LIVE_ONLY
import com.muninn.ingestion.EXTRA_SMS_BODY
import com.muninn.ingestion.EXTRA_SMS_ID
import com.muninn.ingestion.EXTRA_SMS_IS_OTP
import com.muninn.ingestion.EXTRA_SMS_OTP_CODE
import com.muninn.ingestion.EXTRA_SMS_RECEIVED_AT
import com.muninn.ingestion.EXTRA_SMS_SENDER
import com.muninn.pairing.PrivatePeerStore
import com.muninn.storage.SettingKeys
import com.muninn.storage.SqliteSmsStore
import com.muninn.transport.ble.AndroidCentral
import com.muninn.transport.ble.Central
import com.muninn.transport.ble.Screen
import com.muninn.transport.ble.SmsPayload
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
        private const val NOTIFICATION_AUDIT_MS = 10_000L

        /** Sent by the notification deleteIntent when the user swipes the connection notification away. */
        const val ACTION_RESTORE_NOTIFICATION = "com.muninn.RESTORE_NOTIFICATION"

        /** Sent by Settings when the "keep connection notification" toggle changes. */
        const val ACTION_REFRESH_NOTIFICATION = "com.muninn.REFRESH_NOTIFICATION"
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

    private val mainHandler = Handler(Looper.getMainLooper())

    /**
     * Safety net for Android 13+ where the user can dismiss the foreground-service notification:
     * while foregrounded with "keep" on, periodically re-attach it if the shade no longer has it.
     */
    private val notificationAudit = object : Runnable {
        override fun run() {
            if (!foregrounded) return
            if (keepNotificationEnabled()) reattachNotificationIfMissing()
            mainHandler.postDelayed(this, NOTIFICATION_AUDIT_MS)
        }
    }

    /** Delayed re-post after a swipe-away; the deleteIntent usually arrives before the shade settles. */
    private val restoreNotification = Runnable {
        if (foregrounded && keepNotificationEnabled()) reattachNotificationIfMissing()
    }

    private val smsReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                ACTION_SMS_INGESTED -> central.smsArrived()
                ACTION_SMS_LIVE_ONLY -> {
                    val id = intent.getStringExtra(EXTRA_SMS_ID) ?: return
                    val sender = intent.getStringExtra(EXTRA_SMS_SENDER) ?: return
                    val body = intent.getStringExtra(EXTRA_SMS_BODY) ?: return
                    val receivedAt = intent.getLongExtra(EXTRA_SMS_RECEIVED_AT, -1L)
                    if (receivedAt < 0) return
                    central.sendLiveSms(
                        SmsPayload(
                            id = id,
                            sender = sender,
                            body = body,
                            receivedAt = receivedAt,
                            isOtp = intent.getBooleanExtra(EXTRA_SMS_IS_OTP, false),
                            otpCode = intent.getStringExtra(EXTRA_SMS_OTP_CODE)
                        )
                    )
                }
            }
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
            stopNotificationAudit()
            stopSelf()
        }
        val smsFilter = IntentFilter(ACTION_SMS_INGESTED).apply { addAction(ACTION_SMS_LIVE_ONLY) }
        registerDynamicReceiver(smsReceiver, smsFilter, exported = false)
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
                startNotificationAudit()
            }
            acquireWakeLock()
        } else {
            if (foregrounded) {
                stopForeground(STOP_FOREGROUND_DETACH)
                foregrounded = false
                stopNotificationAudit()
            }
            releaseWakeLock()
        }
    }

    // Keep the process foreground and the CPU awake while there is a saved pairing to maintain
    // (connected, delivering, or reconnecting after a range drop), unless the user paused it or
    // the radio/permission/storage is blocked. This covers BACKOFF/CONNECT/etc. so the Handler
    // backoff timer can fire during Doze and the phone can reconnect while locked.
    private fun shouldMaintain(screen: Screen): Boolean {
        val hasLiveSession = screen.stage in setOf(Stage.READY, Stage.SENDING, Stage.PING, Stage.TEST)
        val hasConnectionToMaintain = screen.paired != null || hasLiveSession
        return hasConnectionToMaintain && screen.stage !in setOf(Stage.PAUSED, Stage.PERMISSION, Stage.RADIO, Stage.STORAGE)
    }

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
        val keep = keepNotificationEnabled()
        val builder = Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_muninn)
            .setContentTitle("Connected to your Mac")
            .setContentText("Forwarding messages…")
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setContentIntent(contentIntent)
        if (keep) {
            // Ongoing on pre-13 keeps it unswipeable; on 13+ the user can dismiss it, so the
            // deleteIntent asks the service to restore it and the periodic audit is the backstop.
            val deleteIntent = PendingIntent.getService(
                this, 1,
                Intent(this, MuninnService::class.java).setAction(ACTION_RESTORE_NOTIFICATION),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            builder.setOngoing(true).setDeleteIntent(deleteIntent)
        } else {
            builder.setOngoing(false)
        }
        return builder.build()
    }

    /** True unless the user turned off "keep connection notification" (default on). */
    private fun keepNotificationEnabled(): Boolean =
        store.setting(SettingKeys.KEEP_NOTIFICATION, "true") != "false"

    /** If notifications are off for the app/channel, re-posting would be a silent 10s loop. */
    private fun notificationsBlocked(): Boolean {
        val manager = getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return true
        return manager.getNotificationChannel(CHANNEL_ID)?.importance == NotificationManager.IMPORTANCE_NONE
    }

    private fun hasActiveNotification(): Boolean =
        getSystemService(NotificationManager::class.java).activeNotifications.any { it.id == NOTIF_ID }

    /** Re-attach the foreground-service notification after a swipe-away without disturbing the session. */
    private fun reattachNotificationIfMissing() {
        // With the feature off the notification is intentionally dismissible: never bring it back.
        if (!keepNotificationEnabled()) return
        if (hasActiveNotification() || notificationsBlocked()) return
        startForeground(NOTIF_ID, buildNotification())
    }

    private fun startNotificationAudit() {
        mainHandler.removeCallbacks(notificationAudit)
        if (keepNotificationEnabled()) mainHandler.postDelayed(notificationAudit, NOTIFICATION_AUDIT_MS)
    }

    private fun stopNotificationAudit() {
        mainHandler.removeCallbacks(notificationAudit)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_RESTORE_NOTIFICATION -> if (foregrounded && keepNotificationEnabled()) {
                mainHandler.removeCallbacks(restoreNotification)
                mainHandler.postDelayed(restoreNotification, 400L)
            }
            ACTION_REFRESH_NOTIFICATION -> if (foregrounded) {
                startForeground(NOTIF_ID, buildNotification())
                if (keepNotificationEnabled()) startNotificationAudit() else stopNotificationAudit()
            }
        }
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder = binder

    override fun onDestroy() {
        stopNotificationAudit()
        mainHandler.removeCallbacks(restoreNotification)
        if (receiverRegistered) {
            unregisterReceiver(smsReceiver)
            unregisterReceiver(bluetoothReceiver)
            receiverRegistered = false
        }
        releaseWakeLock()
        central.close()
        super.onDestroy()
    }

    private fun registerDynamicReceiver(receiver: BroadcastReceiver, filter: IntentFilter, exported: Boolean = true) {
        val flags = if (exported) ContextCompat.RECEIVER_EXPORTED else ContextCompat.RECEIVER_NOT_EXPORTED
        ContextCompat.registerReceiver(this, receiver, filter, flags)
    }
}
