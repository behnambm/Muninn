package com.muninn.ui

import android.Manifest
import android.animation.ObjectAnimator
import android.animation.PropertyValuesHolder
import android.animation.ValueAnimator
import android.app.Activity
import android.app.AlertDialog
import android.bluetooth.BluetoothAdapter
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.provider.Settings
import android.text.InputType
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.widget.*
import com.muninn.BuildConfig
import com.muninn.R
import com.muninn.filtering.*
import com.muninn.ingestion.ACTION_SMS_INGESTED
import com.muninn.otp.OtpMode
import com.muninn.service.MuninnService
import com.muninn.storage.SettingKeys
import com.muninn.storage.SqliteSmsStore
import com.muninn.transport.ble.*
import java.util.UUID

class MainActivity : Activity() {
    private enum class Tab { SETTINGS, HOME, FILTERS }

    private companion object { const val QR_SCAN_REQUEST = 4101 }

    /** Stages whose status dot breathes: actively working toward a link. */
    private val BUSY_STAGES = setOf(
        Stage.SCAN, Stage.SENDING, Stage.PING, Stage.TEST, Stage.BACKOFF,
        Stage.CONNECT, Stage.PROBE, Stage.RESUME, Stage.APPROVAL, Stage.HINT,
        Stage.SECURE, Stage.SERVICES
    )

    private fun startQrScanner() {
        startActivityForResult(android.content.Intent(this, QrScannerActivity::class.java), QR_SCAN_REQUEST)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == QR_SCAN_REQUEST && resultCode == Activity.RESULT_OK && data != null) {
            val macKey = data.getByteArrayExtra(QrScannerActivity.EXTRA_MAC_KEY)
            val invitation = data.getByteArrayExtra(QrScannerActivity.EXTRA_INVITATION)
            if (macKey == null || invitation == null) {
                toast("QR scan returned no pairing data. Scan again.")
                return
            }
            pendingQrMacKey = macKey
            pendingQrInvitation = invitation
            applyPendingQr()
        }
    }

    /**
     * Deliver a scanned QR pairing once the connection service is live. Opening the camera stops
     * MainActivity, which can stop the background service (nothing is paired yet); the scan result
     * then arrives while the previous service is torn down. Defer until the service is (re)bound.
     */
    private fun applyPendingQr() {
        val macKey = pendingQrMacKey ?: return
        val invitation = pendingQrInvitation ?: return
        if (!::central.isInitialized || !bound) return
        pendingQrMacKey = null
        pendingQrInvitation = null
        central.startQrPairing(macKey, invitation)
    }

    private lateinit var central: Central
    private lateinit var root: LinearLayout
    private lateinit var container: FrameLayout
    private lateinit var scroll: ScrollView
    private lateinit var content: LinearLayout
    private lateinit var bottomBar: LinearLayout
    private lateinit var bottomBorder: View
    private lateinit var store: SqliteSmsStore
    private var selectedTab = Tab.HOME
    private var animateTab = false
    private val statPrevious = mutableMapOf<String, Int>()
    private var themeMode: Theme.Mode = Theme.Mode.SYSTEM
    private lateinit var palette: Theme.Palette
    private var isDarkPalette = false
    private var screen: Screen? = null
    private var pending: (() -> Unit)? = null
    private var permissionDenied = false
    private var smsPermissionDenied = false
    private var bound = false
    private var started = false
    private var notificationRequested = false
    private var pendingQrMacKey: ByteArray? = null
    private var pendingQrInvitation: ByteArray? = null
    private val notificationPermission = Manifest.permission.POST_NOTIFICATIONS
    private val bluetoothPermissions = arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
    private val uiObserver: (Screen) -> Unit = { screen = it; render(it) }
    private val connection: ServiceConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            val local = binder as? MuninnService.LocalBinder ?: return
            central = local.central
            store = local.store
            bound = true
            central.observe(uiObserver)
            central.foreground(started)
            applyPendingQr()
            // The Activity may have been stopped before this async connect landed; mirror that.
            if (!started && bound) { unbindService(connection); bound = false }
        }
        override fun onServiceDisconnected(name: ComponentName?) { bound = false }
    }
    private val radio = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (!::central.isInitialized) return
            if (intent.action == android.bluetooth.BluetoothDevice.ACTION_BOND_STATE_CHANGED) {
                @Suppress("DEPRECATION")
                val device = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(android.bluetooth.BluetoothDevice.EXTRA_DEVICE, android.bluetooth.BluetoothDevice::class.java)
                else intent.getParcelableExtra<android.bluetooth.BluetoothDevice>(android.bluetooth.BluetoothDevice.EXTRA_DEVICE)
                central.bondChanged(device, intent.getIntExtra(android.bluetooth.BluetoothDevice.EXTRA_PREVIOUS_BOND_STATE, -1), intent.getIntExtra(android.bluetooth.BluetoothDevice.EXTRA_BOND_STATE, -1))
            } else central.environmentChanged()
        }
    }
    private val smsIngested = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) { refresh() }
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        store = SqliteSmsStore(applicationContext)
        themeMode = loadThemeMode()
        root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        container = FrameLayout(this)
        scroll = ScrollView(this).apply { isFillViewport = true }
        content = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(16), dp(12), dp(16), dp(24)) }
        scroll.addView(content, FrameLayout.LayoutParams(-1, -1))
        container.addView(scroll, FrameLayout.LayoutParams(-1, -1))
        bottomBar = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        bottomBorder = View(this)
        root.addView(container, LinearLayout.LayoutParams(-1, 0, 1f))
        root.addView(bottomBorder, LinearLayout.LayoutParams(-1, dp(1)))
        root.addView(bottomBar, LinearLayout.LayoutParams(-1, dp(60)))
        setContentView(root)
        window.setDecorFitsSystemWindows(false)
        refreshTheme()
        root.setOnApplyWindowInsetsListener { _, i ->
            val bars = i.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            container.setPadding(bars.left, bars.top, bars.right, 0)
            val lp = bottomBar.layoutParams as LinearLayout.LayoutParams
            lp.height = dp(60) + bars.bottom
            bottomBar.layoutParams = lp
            bottomBar.setPadding(bars.left, 0, bars.right, bars.bottom)
            i
        }
        val filter = IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED).apply { addAction(android.bluetooth.BluetoothDevice.ACTION_BOND_STATE_CHANGED) }
        registerDynamicReceiver(radio, filter)
        registerDynamicReceiver(smsIngested, IntentFilter(ACTION_SMS_INGESTED))
    }

    private fun registerDynamicReceiver(receiver: BroadcastReceiver, filter: IntentFilter) {
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED)
        else registerReceiver(receiver, filter)
    }

    private fun dp(n: Int) = (resources.displayMetrics.density * n + .5f).toInt()

    /** Dictator calm motion: respect the system animator scale (reduced motion). */
    private fun motionEnabled(): Boolean =
        Settings.Global.getFloat(contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) > 0f

    /** Infinite calm pulse (scale + fade, reverse) — status dot while busy. Cancels on detach. */
    private fun pulseDot(view: View) {
        if (!motionEnabled()) return
        val pulse = ObjectAnimator.ofPropertyValuesHolder(
            view,
            PropertyValuesHolder.ofFloat(View.SCALE_X, 1f, 1.3f),
            PropertyValuesHolder.ofFloat(View.SCALE_Y, 1f, 1.3f),
            PropertyValuesHolder.ofFloat(View.ALPHA, 1f, 0.4f)
        ).apply {
            duration = 700
            repeatMode = ValueAnimator.REVERSE
            repeatCount = ValueAnimator.INFINITE
        }
        view.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v: View) {}
            override fun onViewDetachedFromWindow(v: View) { pulse.cancel() }
        })
        pulse.start()
    }

    private fun refreshTheme() {
        val night = Theme.isNight(resources.configuration)
        isDarkPalette = themeMode == Theme.Mode.DARK || (themeMode == Theme.Mode.SYSTEM && night)
        palette = Theme.palette(themeMode, night)
        if (::root.isInitialized) {
            root.setBackgroundColor(palette.background)
            bottomBar.setBackgroundColor(palette.surface)
            bottomBorder.setBackgroundColor(palette.border)
        }
        val lightIcons = themeMode == Theme.Mode.LIGHT || (themeMode == Theme.Mode.SYSTEM && !night)
        val appearance = if (lightIcons) WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS else 0
        window.insetsController?.setSystemBarsAppearance(appearance, WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS)
    }

    private fun loadThemeMode(): Theme.Mode = when (store.setting(SettingKeys.THEME, Theme.Mode.SYSTEM.name)) {
        Theme.Mode.LIGHT.name -> Theme.Mode.LIGHT
        Theme.Mode.DARK.name -> Theme.Mode.DARK
        else -> Theme.Mode.SYSTEM
    }

    // ---- drawable / color helpers (plain android widgets only) ----

    private fun rounded(color: Int, radius: Int, strokeColor: Int? = null, strokeWidth: Int = 0): GradientDrawable =
        GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            setColor(color)
            cornerRadius = radius.toFloat()
            if (strokeColor != null) setStroke(strokeWidth, strokeColor)
        }

    private fun withAlpha(color: Int, alpha: Int): Int =
        Color.argb(alpha, Color.red(color), Color.green(color), Color.blue(color))

    private fun ripple(content: Drawable, rippleColor: Int): RippleDrawable =
        RippleDrawable(ColorStateList.valueOf(rippleColor), content, null)

    private fun transparent(): Drawable = ColorDrawable(Color.TRANSPARENT)

    private fun textColorState(enabled: Int, disabled: Int): ColorStateList =
        ColorStateList(arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()), intArrayOf(disabled, enabled))

    private fun dialogTheme(): Int =
        if (isDarkPalette) android.R.style.Theme_Material_Dialog_Alert else android.R.style.Theme_Material_Light_Dialog_Alert

    // Dictator state hues: mint = ready, rose = blocked by permission, gray = idle, accent = busy.
    private fun statusPalette(stage: Stage): Triple<Int, Int, Int> = when (stage) {
        Stage.READY -> Triple(palette.readyContainer, palette.ready, palette.onReadyContainer)
        Stage.PERMISSION, Stage.RADIO, Stage.STORAGE -> Triple(palette.dangerContainer, palette.error, palette.onDangerContainer)
        Stage.IDLE, Stage.PAUSED -> Triple(palette.surfaceVariant, palette.outline, palette.textSecondary)
        else -> Triple(palette.accentContainer, palette.accent, palette.onAccentContainer)
    }

    /** One icon per connection family: live link, searching/connecting, paused or blocked, idle/off. */
    private fun statusIcon(stage: Stage): Int = when (stage) {
        Stage.READY, Stage.SENDING, Stage.PING, Stage.TEST -> R.drawable.ic_status_connected
        Stage.IDLE, Stage.RADIO -> R.drawable.ic_status_idle
        Stage.PAUSED, Stage.PERMISSION, Stage.STORAGE -> R.drawable.ic_status_paused
        else -> R.drawable.ic_status_searching
    }

    // ---- small view builders (append to their LinearLayout receiver) ----

    private fun LinearLayout.sectionHeader(title: String): TextView {
        val tv = TextView(this@MainActivity).apply {
            text = title.uppercase()
            textSize = 11f
            setTextColor(palette.textSecondary)
            setTypeface(Typeface.DEFAULT, Typeface.BOLD)
            letterSpacing = 0.08f
            setPadding(0, dp(2), 0, dp(4))
        }
        addView(tv); return tv
    }

    private fun LinearLayout.body(text: String, secondary: Boolean = false): TextView {
        val tv = TextView(this@MainActivity).apply {
            this.text = text
            textSize = 15f
            setTextColor(if (secondary) palette.textSecondary else palette.textPrimary)
            setLineSpacing(0f, 1.15f)
            setPadding(0, dp(2), 0, dp(2))
        }
        addView(tv); return tv
    }

    private fun LinearLayout.caption(text: String): TextView {
        val tv = TextView(this@MainActivity).apply {
            this.text = text
            textSize = 12f
            setTextColor(palette.textSecondary)
            setLineSpacing(0f, 1.2f)
            setPadding(0, dp(4), 0, dp(2))
        }
        addView(tv); return tv
    }

    private fun LinearLayout.divider(): View {
        val v = View(this@MainActivity).apply { setBackgroundColor(palette.border) }
        addView(v, LinearLayout.LayoutParams(-1, dp(1)).apply { topMargin = dp(4); bottomMargin = dp(4) })
        return v
    }

    private fun LinearLayout.primaryButton(text: String, enabled: Boolean = true, action: () -> Unit): Button {
        val b = Button(this@MainActivity).apply {
            this.text = text; isAllCaps = false; isEnabled = enabled; textSize = 15f
            setTypeface(Typeface.DEFAULT, Typeface.BOLD); gravity = Gravity.CENTER
            stateListAnimator = null; elevation = 0f; minimumHeight = dp(48)
            setPadding(dp(16), dp(12), dp(16), dp(12))
            setTextColor(textColorState(palette.onAccent, withAlpha(palette.onAccent, 120)))
            background = ripple(rounded(if (enabled) palette.accent else withAlpha(palette.accent, 80), dp(12)), withAlpha(palette.onAccent, 50))
            setOnClickListener { if (enabled) action() }
        }
        addView(b, LinearLayout.LayoutParams(-1, dp(48)).apply { topMargin = dp(8) })
        return b
    }

    private fun LinearLayout.outlineButton(text: String, enabled: Boolean = true, action: () -> Unit): Button {
        val stroke = if (enabled) palette.border else palette.outline
        val b = Button(this@MainActivity).apply {
            this.text = text; isAllCaps = false; isEnabled = enabled; textSize = 15f
            setTypeface(Typeface.DEFAULT, Typeface.BOLD); gravity = Gravity.CENTER
            stateListAnimator = null; elevation = 0f; minimumHeight = dp(48)
            setPadding(dp(16), dp(12), dp(16), dp(12))
            setTextColor(textColorState(if (enabled) palette.textPrimary else palette.outline, palette.outline))
            background = ripple(rounded(Color.TRANSPARENT, dp(12), strokeColor = stroke, strokeWidth = dp(1)), withAlpha(palette.textPrimary, 20))
            setOnClickListener { if (enabled) action() }
        }
        addView(b, LinearLayout.LayoutParams(-1, dp(48)).apply { topMargin = dp(8) })
        return b
    }

    private fun LinearLayout.dangerButton(text: String, enabled: Boolean = true, action: () -> Unit): Button {
        val b = Button(this@MainActivity).apply {
            this.text = text; isAllCaps = false; isEnabled = enabled; textSize = 15f
            setTypeface(Typeface.DEFAULT, Typeface.BOLD); gravity = Gravity.CENTER
            stateListAnimator = null; elevation = 0f; minimumHeight = dp(48)
            setPadding(dp(16), dp(12), dp(16), dp(12))
            setTextColor(textColorState(palette.onDangerContainer, withAlpha(palette.onDangerContainer, 120)))
            background = ripple(rounded(if (enabled) palette.dangerContainer else withAlpha(palette.dangerContainer, 80), dp(12)), withAlpha(palette.onDangerContainer, 50))
            setOnClickListener { if (enabled) action() }
        }
        addView(b, LinearLayout.LayoutParams(-1, dp(48)).apply { topMargin = dp(8) })
        return b
    }

    private fun LinearLayout.textButton(text: String, enabled: Boolean = true, action: () -> Unit): TextView {
        val tv = TextView(this@MainActivity).apply {
            this.text = text; textSize = 14f
            alpha = if (enabled) 1f else 0.4f
            setTextColor(if (enabled) palette.accent else palette.outline)
            setTypeface(Typeface.DEFAULT, Typeface.BOLD)
            gravity = Gravity.CENTER
            minimumHeight = dp(48)
            setPadding(dp(8), dp(12), dp(8), dp(12))
            isClickable = enabled; isFocusable = enabled
            background = ripple(transparent(), withAlpha(palette.textPrimary, 20))
            setOnClickListener { if (enabled) action() }
        }
        addView(tv, LinearLayout.LayoutParams(-1, -2))
        return tv
    }

    private fun inlineAction(label: String, color: Int, onClick: () -> Unit): TextView =
        TextView(this).apply {
            text = label; textSize = 13f; setTextColor(color); setTypeface(Typeface.DEFAULT, Typeface.BOLD)
            gravity = Gravity.CENTER
            minimumWidth = dp(44); minimumHeight = dp(40)
            setPadding(dp(10), dp(8), dp(10), dp(8))
            isClickable = true; isFocusable = true
            background = ripple(transparent(), withAlpha(color, 42))
            setOnClickListener { onClick() }
        }

    private fun badge(text: String, bg: Int, fg: Int): TextView =
        TextView(this).apply {
            this.text = text; textSize = 11f
            setTypeface(Typeface.DEFAULT, Typeface.BOLD); setTextColor(fg)
            gravity = Gravity.CENTER; setPadding(dp(9), dp(3), dp(9), dp(3))
            background = rounded(bg, dp(999))
        }

    private fun LinearLayout.settingRow(title: String, value: String, onClick: () -> Unit): LinearLayout {
        val row = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(48); setPadding(dp(4), dp(10), dp(4), dp(10))
            isClickable = true; isFocusable = true
            background = ripple(rounded(Color.TRANSPARENT, dp(12)), withAlpha(palette.textPrimary, 20))
            setOnClickListener { onClick() }
        }
        row.addView(TextView(this@MainActivity).apply {
            text = title; textSize = 15f; setTextColor(palette.textPrimary)
        }, LinearLayout.LayoutParams(0, -2, 1f))
        row.addView(TextView(this@MainActivity).apply {
            text = value; textSize = 14f; setTextColor(palette.textSecondary)
        }, LinearLayout.LayoutParams(-2, -2).apply { rightMargin = dp(6) })
        row.addView(TextView(this@MainActivity).apply {
            text = "›"; textSize = 20f; setTextColor(palette.outline); setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        })
        addView(row)
        return row
    }

    private fun LinearLayout.deviceRow(mac: Mac, enabled: Boolean, onClick: () -> Unit): LinearLayout {
        val row = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(48); setPadding(dp(10), dp(10), dp(10), dp(10))
            isClickable = enabled; isFocusable = enabled
            alpha = if (enabled) 1f else 0.55f
            background = ripple(rounded(palette.surfaceVariant, dp(12)), withAlpha(palette.textPrimary, 20))
            setOnClickListener { if (enabled) onClick() }
        }
        val col = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL }
        col.addView(TextView(this@MainActivity).apply {
            text = mac.name; textSize = 15f; setTextColor(palette.textPrimary); setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        })
        col.addView(TextView(this@MainActivity).apply {
            text = mac.address; textSize = 12f; setTextColor(palette.textSecondary); setTypeface(Typeface.MONOSPACE)
        })
        row.addView(col, LinearLayout.LayoutParams(0, -2, 1f))
        row.addView(TextView(this@MainActivity).apply {
            text = "›"; textSize = 20f; setTextColor(palette.outline); setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        })
        addView(row, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) })
        return row
    }

    private fun LinearLayout.deviceInfoRow(name: String, address: String): LinearLayout {
        val col = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL; setPadding(0, dp(4), 0, dp(2)) }
        col.addView(TextView(this@MainActivity).apply {
            text = name; textSize = 15f; setTextColor(palette.textPrimary); setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        })
        col.addView(TextView(this@MainActivity).apply {
            text = "last address $address"; textSize = 12f; setTextColor(palette.textSecondary); setTypeface(Typeface.MONOSPACE)
        })
        addView(col); return col
    }

    private fun LinearLayout.autoConnectToggle() {
        val enabled = store.setting(SettingKeys.AUTO_CONNECT, "false") == "true"
        val row = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(48); setPadding(dp(4), dp(8), dp(4), dp(8))
        }
        val col = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL }
        col.addView(TextView(this@MainActivity).apply {
            text = "Auto-connect"; textSize = 15f; setTextColor(palette.textPrimary); setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        })
        col.addView(TextView(this@MainActivity).apply {
            text = "Keep trying and re-pair if needed"; textSize = 12f; setTextColor(palette.textSecondary)
        })
        row.addView(col, LinearLayout.LayoutParams(0, -2, 1f))
        row.addView(Switch(this@MainActivity).apply {
            isChecked = enabled
            thumbTintList = ColorStateList(arrayOf(intArrayOf(android.R.attr.state_checked), intArrayOf()), intArrayOf(palette.accent, palette.outline))
            trackTintList = ColorStateList(arrayOf(intArrayOf(android.R.attr.state_checked), intArrayOf()), intArrayOf(withAlpha(palette.accent, 110), withAlpha(palette.outline, 80)))
            setOnCheckedChangeListener { _, checked ->
                store.setSetting(SettingKeys.AUTO_CONNECT, if (checked) "true" else "false")
                refresh()
            }
        })
        addView(row)
        caption("Last resort: only after repeated failed reconnect attempts, this resets the pairing and asks your Mac to approve a fresh one.")
    }

    private fun LinearLayout.smsQueueToggle() {
        val enabled = store.setting(SettingKeys.SMS_QUEUE_ENABLED, "true") != "false"
        val row = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(56); setPadding(dp(4), dp(8), dp(4), dp(8))
        }
        val col = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL }
        col.addView(TextView(this@MainActivity).apply {
            text = "SMS queue"; textSize = 15f; setTextColor(palette.textPrimary); setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        })
        col.addView(TextView(this@MainActivity).apply {
            text = if (enabled) "Store accepted SMS until the Mac reconnects and acknowledges them."
            else "Send only new SMS while already connected. Offline SMS are not stored."
            textSize = 12f; setTextColor(palette.textSecondary)
        })
        row.addView(col, LinearLayout.LayoutParams(0, -2, 1f))
        row.addView(Switch(this@MainActivity).apply {
            isChecked = enabled
            thumbTintList = ColorStateList(arrayOf(intArrayOf(android.R.attr.state_checked), intArrayOf()), intArrayOf(palette.accent, palette.outline))
            trackTintList = ColorStateList(arrayOf(intArrayOf(android.R.attr.state_checked), intArrayOf()), intArrayOf(withAlpha(palette.accent, 110), withAlpha(palette.outline, 80)))
            setOnCheckedChangeListener { _, checked ->
                store.setSetting(SettingKeys.SMS_QUEUE_ENABLED, if (checked) "true" else "false")
                if (checked && ::central.isInitialized) central.smsArrived()
                refresh()
            }
        })
        addView(row)
        caption("Turning the queue off pauses the backlog; a message already in progress may finish. Turn it back on to resume queued SMS.")
    }

    private fun LinearLayout.keepNotificationToggle() {
        val enabled = store.setting(SettingKeys.KEEP_NOTIFICATION, "true") != "false"
        val row = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(56); setPadding(dp(4), dp(8), dp(4), dp(8))
        }
        val col = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL }
        col.addView(TextView(this@MainActivity).apply {
            text = "Keep connection notification"; textSize = 15f; setTextColor(palette.textPrimary); setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        })
        col.addView(TextView(this@MainActivity).apply {
            text = if (enabled) "Always show Muninn in the notification shade. Swiping it away brings it back."
            else "Allow dismissing the connection notification while Muninn runs."
            textSize = 12f; setTextColor(palette.textSecondary)
        })
        row.addView(col, LinearLayout.LayoutParams(0, -2, 1f))
        row.addView(Switch(this@MainActivity).apply {
            isChecked = enabled
            thumbTintList = ColorStateList(arrayOf(intArrayOf(android.R.attr.state_checked), intArrayOf()), intArrayOf(palette.accent, palette.outline))
            trackTintList = ColorStateList(arrayOf(intArrayOf(android.R.attr.state_checked), intArrayOf()), intArrayOf(withAlpha(palette.accent, 110), withAlpha(palette.outline, 80)))
            setOnCheckedChangeListener { _, checked ->
                store.setSetting(SettingKeys.KEEP_NOTIFICATION, if (checked) "true" else "false")
                startService(Intent(this@MainActivity, MuninnService::class.java).setAction(MuninnService.ACTION_REFRESH_NOTIFICATION))
                refresh()
            }
        })
        addView(row)
        caption("The status-bar icon stays while Muninn maintains the connection. Turn this off to allow dismissing the notification.")
    }

    private fun LinearLayout.statusPill(stage: Stage, status: String): LinearLayout {
        val (bg, dotColor, textColor) = statusPalette(stage)
        val pill = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(48); setPadding(dp(14), dp(12), dp(14), dp(12))
            background = rounded(bg, dp(12))
        }
        val dot = ImageView(this@MainActivity).apply {
            setImageResource(statusIcon(stage))
            imageTintList = ColorStateList.valueOf(dotColor)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        pill.addView(dot, LinearLayout.LayoutParams(dp(22), dp(22)).apply { rightMargin = dp(10) })
        pill.addView(TextView(this@MainActivity).apply {
            text = status; textSize = 15f; setTextColor(textColor); setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, -2, 1f))
        addView(pill, LinearLayout.LayoutParams(-1, -2))
        // Dictator state pulse: dot breathes only while busy (scanning, sending, testing, backoff).
        if (stage in BUSY_STAGES) pulseDot(dot)
        return pill
    }

    /** Dictator stat tile: 56dp, 12 radius, tabular 16sp value over 11sp caption. Monochrome. */
    private fun statTile(value: Int, label: String): LinearLayout {
        val tile = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            minimumHeight = dp(56)
            setPadding(dp(12), dp(8), dp(12), dp(8))
            background = rounded(palette.surfaceVariant, dp(12))
        }
        val valueText = TextView(this).apply {
            text = value.toString(); textSize = 16f; setTextColor(palette.textPrimary)
            setTypeface(Typeface.DEFAULT, Typeface.BOLD)
            fontFeatureSettings = "tnum"
        }
        tile.addView(valueText)
        // Calm count-up (0.25s) when the number changed since the last render.
        val prev = statPrevious[label]
        statPrevious[label] = value
        if (prev != null && prev != value && motionEnabled()) {
            ValueAnimator.ofInt(prev, value).apply {
                duration = 250
                addUpdateListener { valueText.text = it.animatedValue.toString() }
                start()
            }
        }
        tile.addView(TextView(this).apply {
            text = label; textSize = 11f; setTextColor(palette.textSecondary)
        })
        return tile
    }

    private fun card(title: String, init: LinearLayout.() -> Unit): LinearLayout {
        val c = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(14), dp(16), dp(16))
            background = rounded(palette.surface, dp(16), strokeColor = palette.border, strokeWidth = dp(1))
        }
        c.addView(TextView(this).apply {
            text = title; textSize = 17f; setTextColor(palette.textPrimary); setTypeface(Typeface.DEFAULT, Typeface.BOLD)
            setPadding(0, 0, 0, dp(6))
        })
        c.init()
        content.addView(c, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
        return c
    }

    // ---- dialog field helpers ----

    private fun dialogColumn(): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL; setPadding(dp(24), dp(8), dp(24), 0)
    }

    private fun label(text: String): TextView = TextView(this).apply {
        this.text = text; textSize = 13f; setTextColor(palette.textSecondary); setPadding(0, dp(8), 0, dp(4))
    }

    private fun editField(hint: String): EditText = EditText(this).apply {
        this.hint = hint
        inputType = InputType.TYPE_CLASS_TEXT
        setTextColor(palette.textPrimary); setHintTextColor(palette.outline)
        background = rounded(palette.surfaceVariant, dp(9))
        setPadding(dp(12), dp(10), dp(12), dp(10))
        minimumHeight = dp(48)
    }

    private fun phoneField(hint: String): EditText = EditText(this).apply {
        this.hint = hint
        inputType = InputType.TYPE_CLASS_PHONE
        setTextColor(palette.textPrimary); setHintTextColor(palette.outline)
        background = rounded(palette.surfaceVariant, dp(9))
        setPadding(dp(12), dp(10), dp(12), dp(10))
        minimumHeight = dp(48)
    }

    private fun spinner(items: List<String>, selection: Int = 0): Spinner = Spinner(this).apply {
        adapter = spinnerAdapter(items)
        setSelection(selection)
        setPadding(dp(12), dp(6), dp(12), dp(6))
        background = rounded(palette.surfaceVariant, dp(9))
        setPopupBackgroundDrawable(rounded(palette.surface, dp(12)))
    }

    private fun spinnerAdapter(items: List<String>): ArrayAdapter<String> =
        object : ArrayAdapter<String>(this, android.R.layout.simple_spinner_item, items) {
            override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
                val v = super.getView(position, convertView, parent) as TextView
                v.setTextColor(palette.textPrimary)
                return v
            }

            override fun getDropDownView(position: Int, convertView: View?, parent: ViewGroup): View {
                val v = super.getDropDownView(position, convertView, parent) as TextView
                v.setTextColor(palette.textPrimary)
                v.setBackgroundColor(palette.surface)
                v.setPadding(dp(16), dp(10), dp(16), dp(10))
                return v
            }
        }.apply { setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item) }

    // ---- tab bar ----

    private fun renderBottomBar() {
        bottomBar.removeAllViews()
        bottomBar.addView(tabButton(R.drawable.ic_tab_settings, "Settings", Tab.SETTINGS), LinearLayout.LayoutParams(0, -1, 1f))
        bottomBar.addView(tabButton(R.drawable.ic_tab_home, "Home", Tab.HOME), LinearLayout.LayoutParams(0, -1, 1f))
        bottomBar.addView(tabButton(R.drawable.ic_tab_filters, "Filters", Tab.FILTERS), LinearLayout.LayoutParams(0, -1, 1f))
    }

    private fun tabButton(iconRes: Int, label: String, tab: Tab): View {
        val selected = selectedTab == tab
        val color = if (selected) palette.accent else palette.textSecondary
        val item = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            isClickable = true; isFocusable = true
            minimumHeight = dp(48)
            setPadding(dp(4), dp(6), dp(4), dp(6))
            background = ripple(
                rounded(if (selected) withAlpha(palette.textPrimary, 20) else Color.TRANSPARENT, dp(12)),
                withAlpha(palette.textPrimary, 20)
            )
            setOnClickListener { selectTab(tab) }
        }
        item.addView(ImageView(this).apply {
            setImageResource(iconRes)
            imageTintList = ColorStateList.valueOf(color)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LinearLayout.LayoutParams(dp(24), dp(24)))
        item.addView(TextView(this).apply {
            text = label; textSize = 11f; setTextColor(color)
            setTypeface(Typeface.DEFAULT, if (selected) Typeface.BOLD else Typeface.NORMAL)
            gravity = Gravity.CENTER
            setPadding(0, dp(2), 0, 0)
        })
        return item
    }

    // ---- rendering ----

    private fun render(s: Screen) {
        renderBottomBar()
        renderActiveTab(s)
    }

    private fun renderActiveTab(s: Screen) {
        content.removeAllViews()
        when (selectedTab) {
            Tab.SETTINGS -> renderSettings(s)
            Tab.HOME -> renderHome(s)
            Tab.FILTERS -> renderFilters(s)
        }
        // Calm 0.2s fade + 8dp rise on tab switches only; live status updates render without motion.
        if (animateTab && motionEnabled()) {
            animateTab = false
            content.alpha = 0f
            content.translationY = dp(8).toFloat()
            content.animate().alpha(1f).translationY(0f).setDuration(200).start()
        }
    }

    private fun selectTab(tab: Tab) {
        if (selectedTab == tab) return
        selectedTab = tab
        animateTab = true
        renderBottomBar()
        screen?.let(::renderActiveTab)
    }

    private fun refresh() { screen?.let(::renderActiveTab) }

    private fun pageTitle(title: String, subtitle: String? = null) {
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(0, dp(4), 0, dp(8)) }
        col.addView(TextView(this).apply {
            text = title; textSize = 22f; setTextColor(palette.textPrimary); setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        })
        if (subtitle != null) col.addView(TextView(this).apply {
            text = subtitle; textSize = 13f; setTextColor(palette.textSecondary)
        })
        content.addView(col)
    }

    private fun renderHeader() {
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(4), 0, dp(8))
        }
        val iconWrap = LinearLayout(this).apply {
            gravity = Gravity.CENTER
            background = rounded(palette.accent, dp(16))
        }
        iconWrap.addView(ImageView(this).apply {
            // Crow silhouette only: the full app icon includes its own tile, and tinting
            // that flattens every path to one color, leaving no visible bird.
            setImageResource(R.drawable.ic_stat_muninn)
            imageTintList = ColorStateList.valueOf(palette.onAccent)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            setPadding(dp(10), dp(10), dp(10), dp(10))
        }, LinearLayout.LayoutParams(dp(56), dp(56)))
        header.addView(iconWrap, LinearLayout.LayoutParams(dp(56), dp(56)).apply { rightMargin = dp(14) })
        val titleCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        titleCol.addView(TextView(this).apply {
            text = "Muninn"; textSize = 22f; setTextColor(palette.textPrimary); setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        })
        titleCol.addView(TextView(this).apply {
            text = "SMS forwarding · Android → Mac"; textSize = 13f; setTextColor(palette.textSecondary)
        })
        header.addView(titleCol, LinearLayout.LayoutParams(0, -2, 1f))
        content.addView(header)
    }

    // ---- Home tab ----

    private fun renderHome(s: Screen) {
        renderHeader()
        renderConnection(s)
        renderStats()
        renderActivity()
        renderPrimaryActions(s)
        renderPaired(s)
        renderDiscovery(s)
    }

    private fun renderConnection(s: Screen) {
        card("Connection") {
            statusPill(s.stage, s.status)
            if (s.hint.isNotBlank() && s.hint != s.status) caption(s.hint)
        }
    }

    private fun renderStats() {
        val st = store.stats()
        card("Statistics") {
            val row1 = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.HORIZONTAL }
            row1.addView(statTile(st.queued, "Queued"), LinearLayout.LayoutParams(0, -2, 1f))
            row1.addView(statTile(st.delivered, "Delivered"), LinearLayout.LayoutParams(0, -2, 1f).apply { leftMargin = dp(8) })
            addView(row1)
            val row2 = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.HORIZONTAL }
            row2.addView(statTile(st.rejected, "Rejected"), LinearLayout.LayoutParams(0, -2, 1f))
            row2.addView(statTile(st.otp, "OTP"), LinearLayout.LayoutParams(0, -2, 1f).apply { leftMargin = dp(8) })
            addView(row2, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
            addView(statTile(st.total, "Total"), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
        }
    }

    private fun renderActivity() {
        card("Activity") {
            val chart = BarChartView(this@MainActivity)
            chart.setData(
                store.dailyCounts(7), palette.accent, palette.textSecondary,
                palette.surface, palette.textPrimary
            )
            addView(chart, LinearLayout.LayoutParams(-1, dp(136)).apply { topMargin = dp(4) })
            caption("Messages received per day (last 7 days) · tap a bar for its count")
        }
    }

    private fun renderPrimaryActions(s: Screen) {
        card("Actions") {
            val saved = s.paired
            val blocked = s.stage in listOf(Stage.PERMISSION, Stage.RADIO, Stage.STORAGE)
            if (saved == null) {
                val scanning = s.stage == Stage.SCAN
                primaryButton(if (scanning) "Stop scan" else "Scan for Macs", s.stage in listOf(Stage.SCAN, Stage.IDLE, Stage.PAUSED)) {
                    if (scanning) central.stopScan() else permitted { central.scan() }
                }
                outlineButton("Scan Mac QR code", s.stage in listOf(Stage.SCAN, Stage.IDLE, Stage.PAUSED)) { startQrScanner() }
            } else {
                primaryButton("Reconnect now", !blocked && s.stage in listOf(Stage.PAUSED, Stage.IDLE, Stage.SCAN, Stage.BACKOFF)) { permitted { central.reconnect() } }
                if (!blocked && s.stage != Stage.PAUSED) outlineButton("Disconnect and pause retries") { central.disconnect() }
            }
            if (s.stage == Stage.READY) primaryButton("Send test message") { permitted { central.test() } }
        }
    }

    private fun renderPaired(s: Screen) {
        card(if (s.provisional) "Pairing awaiting confirmation" else "Paired Mac") {
            val saved = s.paired
            when {
                s.stage == Stage.STORAGE -> body("Saved pairing could not be verified.")
                saved != null -> deviceInfoRow(saved.name, saved.address)
                else -> body("No Mac saved.")
            }
            if (s.provisional) caption("A request may already have reached the Mac. If it never approved, use Prune connection on both devices to start again.")
            autoConnectToggle()
            dangerButton("Prune connection…") { showPruneDialog() }
            textButton("System Bluetooth settings") { openBluetoothSettings() }
        }
    }

    private fun renderDiscovery(s: Screen) {
        val saved = s.paired
        card(if (saved == null) "Find a Mac" else "Discovery") {
            when (s.stage) {
                Stage.PERMISSION -> {
                    caption("Allow Nearby devices so Muninn can find and reconnect to your Mac.")
                    primaryButton("Allow Nearby devices") { permitted { central.environmentChanged() } }
                    if (permissionDenied) outlineButton("Open app settings") { openAppSettings() }
                }
                Stage.RADIO -> caption("Turn Bluetooth on in System Bluetooth settings, then return here.")
                else -> if (saved == null) {
                    caption("Open Muninn on the Mac. Select its advertised device only if you want to start a new pairing.")
                    for (mac in s.nearby) deviceRow(mac, enabled = s.stage == Stage.SCAN || s.stage == Stage.IDLE) {
                        central.pairClick(mac); permitted { central.pair(mac) }
                    }
                } else caption("Reconnect is automatic while Muninn is open. Addresses can change; Muninn verifies the Mac before resuming.")
            }
        }
    }

    // ---- Settings tab ----

    private fun renderSettings(s: Screen) {
        pageTitle("Settings", "Permissions, behavior and diagnostics")
        renderPermissions()
        card("Behavior") {
            settingRow("Default filtering mode", modeLabel(store.defaultMode())) { showDefaultModeDialog() }
            divider()
            settingRow("OTP detection", otpModeLabel(store.otpMode())) { showOtpDialog() }
            divider()
            smsQueueToggle()
            val queued = store.pendingCount()
            dangerButton("Clear queued SMS ($queued)…", enabled = queued > 0) { showClearQueueDialog() }
            divider()
            keepNotificationToggle()
            divider()
            settingRow("Queue retention", retentionLabel(store.retentionDays())) { showRetentionDialog() }
            divider()
            settingRow("Theme", themeLabel()) { showThemeDialog() }
        }
        card("Diagnostics") {
            val row = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.HORIZONTAL; setPadding(0, dp(2), 0, dp(2)) }
            row.addView(inlineAction("Copy logs", palette.accent) { copyLogs() }, LinearLayout.LayoutParams(0, -2, 1f))
            row.addView(inlineAction("Copy connection status", palette.accent) { copyStatus(s) }, LinearLayout.LayoutParams(0, -2, 1f).apply { leftMargin = dp(8) })
            addView(row)
        }
        card("Connection") {
            caption("Removes the saved Mac, pending approval, and reconnect state on this phone. Queued SMS are kept.")
            dangerButton("Prune connection…") { showPruneDialog() }
        }
        content.starLinkRow()
        content.addView(TextView(this).apply {
            text = "Muninn ${BuildConfig.VERSION_NAME}"
            textSize = 12f; setTextColor(palette.textSecondary); gravity = Gravity.CENTER
            setPadding(0, dp(14), 0, dp(8))
        })
    }

    /** Footer link to the project page; opens the browser with no network permission needed. */
    private fun LinearLayout.starLinkRow() {
        val row = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(52); setPadding(dp(16), dp(12), dp(16), dp(12))
            isClickable = true; isFocusable = true
            background = ripple(
                rounded(palette.surface, dp(16), strokeColor = palette.border, strokeWidth = dp(1)),
                withAlpha(palette.accent, 30)
            )
            setOnClickListener { openGitHub() }
        }
        row.addView(ImageView(this@MainActivity).apply {
            setImageResource(R.drawable.ic_star)
            imageTintList = ColorStateList.valueOf(palette.textPrimary)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LinearLayout.LayoutParams(dp(22), dp(22)).apply { rightMargin = dp(12) })
        row.addView(TextView(this@MainActivity).apply {
            text = "Star Muninn on GitHub"; textSize = 15f; setTextColor(palette.textPrimary)
            setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, -2, 1f))
        row.addView(TextView(this@MainActivity).apply {
            text = "›"; textSize = 20f; setTextColor(palette.outline); setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        })
        addView(row, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
    }

    private fun renderPermissions() {
        card("Permissions") {
            val bt = hasPermissions()
            permissionRow("Nearby devices (Bluetooth)", bt, { permitted { central.environmentChanged() } }, permissionDenied)
            divider()
            val sms = hasSmsPermission()
            permissionRow("SMS access", sms, { requestPermissions(arrayOf(Manifest.permission.RECEIVE_SMS), 43) }, smsPermissionDenied)
        }
    }

    private fun LinearLayout.permissionRow(title: String, granted: Boolean, grant: () -> Unit, showSettings: Boolean) {
        val row = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(48); setPadding(dp(4), dp(8), dp(4), dp(8))
        }
        row.addView(View(this@MainActivity).apply {
            background = rounded(if (granted) palette.accent else palette.error, dp(6))
        }, LinearLayout.LayoutParams(dp(11), dp(11)).apply { rightMargin = dp(12) })
        val col = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL }
        col.addView(TextView(this@MainActivity).apply {
            text = title; textSize = 15f; setTextColor(palette.textPrimary)
        })
        col.addView(TextView(this@MainActivity).apply {
            text = if (granted) "Granted" else "Denied"; textSize = 12f
            setTextColor(if (granted) palette.accent else palette.error)
        })
        row.addView(col, LinearLayout.LayoutParams(0, -2, 1f))
        if (!granted) {
            row.addView(inlineAction("Grant", palette.accent) { grant() })
            if (showSettings) row.addView(inlineAction("Settings", palette.textSecondary) { openAppSettings() })
        }
        addView(row)
    }

    // ---- Filters tab ----

    private fun renderFilters(s: Screen) {
        pageTitle("Filters", "Control what forwards from this phone")

        card("Blocked numbers") {
            val blocked = blockedNumbers()
            if (blocked.isEmpty()) caption("No numbers blocked. A blocked number never sends to your Mac.")
            for (r in blocked) blockedNumberRow(r)
            outlineButton("Block number…") { showBlockNumberDialog() }
        }

        card("Number content rules") {
            val grouped = numberContentRules().groupBy { it.sender }
            if (grouped.isEmpty()) caption("Scope a body rule to one number — for example, only forward messages from your bank that contain a code.")
            for ((sender, rules) in grouped) {
                subHeader(sender ?: "Unknown")
                for (r in rules) numberContentRuleRow(r)
            }
            outlineButton("Add number logic…") { showNumberLogicDialog() }
        }

        card("Global body block") {
            val global = globalBodyBlocks()
            if (global.isEmpty()) caption("Block any sender whose message body matches, regardless of number.")
            for (r in global) globalBodyBlockRow(r)
            outlineButton("Block if any message contains…") { showGlobalBodyBlockDialog() }
        }

        card("Sender allow rules") {
            val allows = senderAllows()
            if (allows.isEmpty()) caption("Explicitly allow a sender, even under an allowlist default.")
            for (r in allows) senderAllowRow(r)
            outlineButton("Add sender allow…") { showRuleDialog(null) }
        }
    }

    private fun LinearLayout.subHeader(text: String): TextView {
        val tv = TextView(this@MainActivity).apply {
            this.text = text; textSize = 13f; setTextColor(palette.textSecondary)
            setTypeface(Typeface.MONOSPACE, Typeface.BOLD)
            setPadding(0, dp(6), 0, dp(2))
        }
        addView(tv); return tv
    }

    private fun LinearLayout.blockedNumberRow(rule: FilterRule) {
        val row = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(4), dp(8), dp(4), dp(8))
        }
        row.addView(TextView(this@MainActivity).apply {
            text = rule.pattern; textSize = 14f; setTextColor(palette.textPrimary)
            setTypeface(Typeface.MONOSPACE); ellipsize = TextUtils.TruncateAt.END; isSingleLine = true
        }, LinearLayout.LayoutParams(0, -2, 1f))
        row.addView(inlineAction("Delete", palette.error) { store.deleteRule(rule.id); refresh() })
        addView(row)
    }

    private fun LinearLayout.numberContentRuleRow(rule: FilterRule) {
        val require = rule.type == RuleType.REQUIRE
        val (bg, fg) = if (require) palette.accentContainer to palette.onAccentContainer else palette.dangerContainer to palette.onDangerContainer
        val row = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(4), dp(8), dp(4), dp(8))
        }
        row.addView(badge(if (require) "Send only if" else "Block if", bg, fg), LinearLayout.LayoutParams(-2, -2).apply { rightMargin = dp(10) })
        val col = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL }
        col.addView(TextView(this@MainActivity).apply {
            text = rule.pattern; textSize = 14f; setTextColor(palette.textPrimary)
            setTypeface(Typeface.MONOSPACE); ellipsize = TextUtils.TruncateAt.END; isSingleLine = true
        })
        col.addView(TextView(this@MainActivity).apply {
            text = rule.matchType.name.lowercase(); textSize = 11f; setTextColor(palette.textSecondary)
        })
        row.addView(col, LinearLayout.LayoutParams(0, -2, 1f))
        row.addView(inlineAction("Delete", palette.error) { store.deleteRule(rule.id); refresh() })
        addView(row)
    }

    private fun LinearLayout.globalBodyBlockRow(rule: FilterRule) {
        val row = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(4), dp(8), dp(4), dp(8))
        }
        row.addView(badge("Block any", palette.dangerContainer, palette.onDangerContainer), LinearLayout.LayoutParams(-2, -2).apply { rightMargin = dp(10) })
        val col = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL }
        col.addView(TextView(this@MainActivity).apply {
            text = rule.pattern; textSize = 14f; setTextColor(palette.textPrimary)
            setTypeface(Typeface.MONOSPACE); ellipsize = TextUtils.TruncateAt.END; isSingleLine = true
        })
        col.addView(TextView(this@MainActivity).apply {
            text = rule.matchType.name.lowercase(); textSize = 11f; setTextColor(palette.textSecondary)
        })
        row.addView(col, LinearLayout.LayoutParams(0, -2, 1f))
        row.addView(inlineAction("Delete", palette.error) { store.deleteRule(rule.id); refresh() })
        addView(row)
    }

    private fun LinearLayout.senderAllowRow(rule: FilterRule) {
        val row = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(4), dp(8), dp(4), dp(8))
        }
        row.addView(badge("ALLOW", palette.accentContainer, palette.onAccentContainer), LinearLayout.LayoutParams(-2, -2).apply { rightMargin = dp(10) })
        val col = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL }
        col.addView(TextView(this@MainActivity).apply {
            text = rule.pattern; textSize = 14f; setTextColor(palette.textPrimary)
            setTypeface(Typeface.MONOSPACE); ellipsize = TextUtils.TruncateAt.END; isSingleLine = true
        })
        col.addView(TextView(this@MainActivity).apply {
            text = rule.matchType.name.lowercase(); textSize = 11f; setTextColor(palette.textSecondary)
        })
        row.addView(col, LinearLayout.LayoutParams(0, -2, 1f))
        row.addView(inlineAction("Edit", palette.accent) { showRuleDialog(rule) })
        row.addView(inlineAction("Delete", palette.error) { store.deleteRule(rule.id); refresh() })
        addView(row)
    }

    // ---- filter query helpers ----

    private fun rules(): List<FilterRule> = store.rules()

    private fun blockedNumbers(): List<FilterRule> =
        rules().filter { it.type == RuleType.BLOCK && it.target == RuleTarget.SENDER && it.matchType == MatchType.EXACT }

    private fun numberContentRules(): List<FilterRule> =
        rules().filter { it.target == RuleTarget.BODY && it.sender != null }

    private fun globalBodyBlocks(): List<FilterRule> =
        rules().filter { it.type == RuleType.BLOCK && it.target == RuleTarget.BODY && it.sender == null }

    private fun senderAllows(): List<FilterRule> =
        rules().filter { it.type == RuleType.ALLOW && it.target == RuleTarget.SENDER }

    // ---- diagnostics ----

    private fun copyLogs() {
        val clip = android.content.ClipData.newPlainText("Muninn Bluetooth diagnostics", central.copyableLogs())
        if (Build.VERSION.SDK_INT >= 33) clip.description.extras = android.os.PersistableBundle().apply { putBoolean(android.content.ClipDescription.EXTRA_IS_SENSITIVE, true) }
        getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(clip)
        Toast.makeText(this, "Log copied (no identifiers or message contents)", Toast.LENGTH_SHORT).show()
    }

    private fun copyStatus(s: Screen) {
        val version = packageManager.getPackageInfo(packageName, 0).versionName
        val diagnostic = "Muninn $version • Android API ${Build.VERSION.SDK_INT}\nPhase: ${s.stage.name}\nLast failure: ${s.diagnosticFailure}"
        getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(android.content.ClipData.newPlainText("Muninn connection status", diagnostic))
        Toast.makeText(this, "Connection status copied (no identifiers)", Toast.LENGTH_SHORT).show()
    }

    // ---- dialogs ----

    private fun showBlockNumberDialog() {
        val view = dialogColumn()
        val numberInput = phoneField("Phone number or short code")
        view.addView(label("Number")); view.addView(numberInput)
        AlertDialog.Builder(this, dialogTheme())
            .setTitle("Block number")
            .setView(view)
            .setNegativeButton("Cancel", null)
            .setPositiveButton("Block") { _, _ ->
                val num = numberInput.text.toString().trim()
                if (num.isEmpty()) { toast("Number cannot be empty"); return@setPositiveButton }
                store.addRule(FilterRule(UUID.randomUUID().toString(), RuleType.BLOCK, RuleTarget.SENDER, null, MatchType.EXACT, num, true))
                refresh()
            }.show()
    }

    private fun showNumberLogicDialog() = bodyRuleDialog("Add number logic", withNumber = true, positive = "Add")

    private fun showGlobalBodyBlockDialog() = bodyRuleDialog("Block if any message contains…", withNumber = false, positive = "Block")

    private fun bodyRuleDialog(title: String, withNumber: Boolean, positive: String) {
        val view = dialogColumn()
        val numberInput: EditText? = if (withNumber) {
            val f = phoneField("Phone number or short code")
            view.addView(label("Number")); view.addView(f); f
        } else null
        val modeSpinner: Spinner? = if (withNumber) {
            val sp = Spinner(this).apply { adapter = spinnerAdapter(listOf("Send only if body contains", "Block if body contains")) }
            view.addView(label("When")); view.addView(sp); sp
        } else null
        val matchSpinner = spinner(listOf("Contains", "Exact", "Regex"), 0)
        val patternInput = editField("Body text or pattern")
        view.addView(label("Match type")); view.addView(matchSpinner)
        view.addView(label("Body text")); view.addView(patternInput)
        AlertDialog.Builder(this, dialogTheme()).setTitle(title).setView(view)
            .setNegativeButton("Cancel", null)
            .setPositiveButton(positive) { _, _ ->
                val number = numberInput?.text?.toString()?.trim().orEmpty()
                if (withNumber && number.isEmpty()) { toast("Number cannot be empty"); return@setPositiveButton }
                val pattern = patternInput.text.toString().trim()
                if (pattern.isEmpty()) { toast("Body text cannot be empty"); return@setPositiveButton }
                val type: RuleType = when {
                    !withNumber -> RuleType.BLOCK
                    modeSpinner?.selectedItemPosition == 1 -> RuleType.BLOCK
                    else -> RuleType.REQUIRE
                }
                val match = when (matchSpinner.selectedItemPosition) { 0 -> MatchType.CONTAINS; 1 -> MatchType.EXACT; else -> MatchType.REGEX }
                if (match == MatchType.REGEX) { try { Regex(pattern) } catch (_: Exception) { toast("Invalid regular expression"); return@setPositiveButton } }
                store.addRule(FilterRule(UUID.randomUUID().toString(), type, RuleTarget.BODY, if (withNumber) number else null, match, pattern, true))
                refresh()
            }.show()
    }

    private fun showRuleDialog(existing: FilterRule?) {
        val view = dialogColumn()
        val matchSpinner = spinner(listOf("Exact", "Contains", "Regex"), if (existing != null) existing.matchType.ordinal else 0)
        val patternInput = editField("Sender pattern")
        patternInput.setText(existing?.pattern ?: "")
        view.addView(label("Match type")); view.addView(matchSpinner)
        view.addView(label("Sender pattern")); view.addView(patternInput)
        AlertDialog.Builder(this, dialogTheme())
            .setTitle(if (existing == null) "Add sender allow" else "Edit sender allow")
            .setView(view)
            .setNegativeButton("Cancel", null)
            .setPositiveButton("Save") { _, _ -> saveRule(existing, matchSpinner.selectedItemPosition, patternInput.text.toString().trim()) }.show()
    }

    private fun saveRule(existing: FilterRule?, matchPos: Int, pattern: String) {
        if (pattern.isEmpty()) { toast("Sender pattern cannot be empty"); return }
        val match = when (matchPos) { 0 -> MatchType.EXACT; 1 -> MatchType.CONTAINS; else -> MatchType.REGEX }
        if (match == MatchType.REGEX) { try { Regex(pattern) } catch (_: Exception) { toast("Invalid regular expression"); return } }
        val rule = FilterRule(existing?.id ?: UUID.randomUUID().toString(), RuleType.ALLOW, RuleTarget.SENDER, null, match, pattern, true)
        if (existing == null) store.addRule(rule) else store.updateRule(rule)
        refresh()
    }

    private fun showDefaultModeDialog() {
        AlertDialog.Builder(this, dialogTheme()).setTitle("Default filtering mode")
            .setSingleChoiceItems(arrayOf("Allowlist", "Blocklist"), if (store.defaultMode() == DefaultMode.ALLOWLIST) 0 else 1) { d, which ->
                store.setSetting(SettingKeys.DEFAULT_MODE, if (which == 0) DefaultMode.ALLOWLIST.name else DefaultMode.BLOCKLIST.name)
                d.dismiss(); refresh()
            }.setNegativeButton("Cancel", null).show()
    }

    private fun showOtpDialog() {
        AlertDialog.Builder(this, dialogTheme()).setTitle("OTP detection")
            .setSingleChoiceItems(arrayOf("Disabled", "Highlight", "OTP only"), store.otpMode().ordinal) { d, which ->
                store.setSetting(SettingKeys.OTP_MODE, when (which) { 0 -> OtpMode.OFF.name; 1 -> OtpMode.HIGHLIGHT.name; else -> OtpMode.OTP_ONLY.name })
                d.dismiss(); refresh()
            }.setNegativeButton("Cancel", null).show()
    }

    private fun showRetentionDialog() {
        AlertDialog.Builder(this, dialogTheme()).setTitle("Queue retention")
            .setSingleChoiceItems(arrayOf("7 days", "30 days", "Indefinite"), when (store.retentionDays()) { 30 -> 1; -1 -> 2; else -> 0 }) { d, which ->
                store.setSetting(SettingKeys.RETENTION_DAYS, when (which) { 0 -> "7"; 1 -> "30"; else -> "-1" })
                d.dismiss(); refresh()
            }.setNegativeButton("Cancel", null).show()
    }

    private fun showClearQueueDialog() {
        val queued = store.pendingCount()
        if (queued == 0) return
        AlertDialog.Builder(this, dialogTheme()).setTitle("Clear queued SMS?")
            .setMessage("Remove all $queued pending SMS from this phone? Delivered history is kept. A message already being sent may still reach your Mac.")
            .setNegativeButton("Cancel", null)
            .setPositiveButton("Clear queue") { _, _ ->
                val removed = store.clearPendingQueue()
                refresh()
                toast("Cleared $removed queued SMS")
            }.show()
    }

    private fun showThemeDialog() {
        AlertDialog.Builder(this, dialogTheme()).setTitle("Theme")
            .setSingleChoiceItems(arrayOf("System", "Light", "Dark"), themeMode.ordinal) { d, which ->
                themeMode = Theme.Mode.values()[which]
                store.setSetting(SettingKeys.THEME, themeMode.name)
                d.dismiss(); refreshTheme(); screen?.let(::render)
            }.setNegativeButton("Cancel", null).show()
    }

    private fun showPruneDialog() {
        AlertDialog.Builder(this, dialogTheme()).setTitle("Prune connection on this phone?")
            .setMessage("Disconnect and remove Muninn’s saved Mac, pending approval, and reconnect state on this phone. This cannot be undone. Queued SMS are kept.\n\nTo pair again from scratch, also choose Prune connection in Muninn on your Mac.")
            .setNegativeButton("Cancel", null).setPositiveButton("Prune connection") { _, _ ->
                pending = null; permissionDenied = false; central.prune()
            }.show()
    }

    // ---- misc helpers ----

    private fun modeLabel(mode: DefaultMode) = if (mode == DefaultMode.ALLOWLIST) "Allowlist" else "Blocklist"
    private fun themeLabel() = themeMode.name.lowercase().replaceFirstChar { it.uppercase() }
    private fun otpModeLabel(mode: OtpMode) = when (mode) { OtpMode.OFF -> "Disabled"; OtpMode.HIGHLIGHT -> "Highlight"; OtpMode.OTP_ONLY -> "OTP only" }
    private fun retentionLabel(days: Int) = if (days < 0) "Indefinite" else "$days days"
    private fun toast(text: String) = Toast.makeText(this, text, Toast.LENGTH_SHORT).show()

    private fun openBluetoothSettings() {
        try { startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS)) }
        catch (_: android.content.ActivityNotFoundException) { toast("Open Settings and choose Bluetooth or Connected devices.") }
        catch (_: SecurityException) { toast("Open Bluetooth settings manually on this device.") }
    }

    private fun openAppSettings() {
        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
    }

    private fun openGitHub() {
        try { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://github.com/behnambm/Muninn"))) }
        catch (_: android.content.ActivityNotFoundException) { toast("No browser is available to open GitHub.") }
    }

    private fun hasPermissions() = bluetoothPermissions.all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
    private fun hasSmsPermission() = checkSelfPermission(Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED
    private fun requestNotificationsIfNeeded() {
        if (Build.VERSION.SDK_INT >= 33 && !notificationRequested && checkSelfPermission(notificationPermission) != PackageManager.PERMISSION_GRANTED) {
            notificationRequested = true
            requestPermissions(arrayOf(notificationPermission), 44)
        }
    }
    private fun permitted(action: () -> Unit) {
        if (hasPermissions()) action() else { pending = action; central.permissionEvent(false); requestPermissions(bluetoothPermissions, 42) }
    }

    override fun onRequestPermissionsResult(code: Int, names: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, names, results)
        when (code) {
            42 -> {
                val action = pending; pending = null; permissionDenied = !hasPermissions(); central.permissionEvent(true); central.environmentChanged()
                if (!permissionDenied) action?.invoke(); screen?.let(::render)
            }
            43 -> { smsPermissionDenied = !hasSmsPermission(); screen?.let(::render) }
            44 -> { /* POST_NOTIFICATIONS result; the foreground service still runs either way */ }
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        refreshTheme(); screen?.let(::render)
    }

    override fun onStart() {
        super.onStart()
        started = true
        startService(Intent(this, MuninnService::class.java))
        bindService(Intent(this, MuninnService::class.java), connection, Context.BIND_AUTO_CREATE)
    }

    override fun onResume() {
        super.onResume()
        if (::central.isInitialized) central.environmentChanged()
        requestNotificationsIfNeeded()
    }

    override fun onStop() {
        started = false
        if (::central.isInitialized) central.foreground(false)
        if (bound) { unbindService(connection); bound = false }
        super.onStop()
    }

    override fun onDestroy() {
        pending = null
        unregisterReceiver(radio)
        unregisterReceiver(smsIngested)
        if (::central.isInitialized) central.unobserve(uiObserver)
        super.onDestroy()
    }
}
