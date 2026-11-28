package com.muninn.ui

import android.content.res.Configuration

/** Light/dark/system theme via a small palette. No Material3 or external theme dependency. */
object Theme {
    enum class Mode { SYSTEM, LIGHT, DARK }

    data class Palette(
        val background: Int,
        val surface: Int,
        val surfaceVariant: Int,
        val textPrimary: Int,
        val textSecondary: Int,
        val accent: Int,
        val onAccent: Int,
        val accentContainer: Int,
        val onAccentContainer: Int,
        val error: Int,
        val dangerContainer: Int,
        val onDangerContainer: Int,
        val warning: Int,
        val warningContainer: Int,
        val onWarningContainer: Int,
        val border: Int,
        val outline: Int
    )

    fun isNight(configuration: Configuration): Boolean =
        (configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

    fun palette(mode: Mode, night: Boolean): Palette {
        val dark = when (mode) {
            Mode.SYSTEM -> night
            Mode.LIGHT -> false
            Mode.DARK -> true
        }
        return if (dark) DARK else LIGHT
    }

    private val LIGHT = Palette(
        background = 0xFFF2F5F1.toInt(),
        surface = 0xFFFFFFFF.toInt(),
        surfaceVariant = 0xFFE7EDE9.toInt(),
        textPrimary = 0xFF17251F.toInt(),
        textSecondary = 0xFF5F6E67.toInt(),
        accent = 0xFF2E7D5B.toInt(),
        onAccent = 0xFFFFFFFF.toInt(),
        accentContainer = 0xFFBFE8D2.toInt(),
        onAccentContainer = 0xFF0B3B28.toInt(),
        error = 0xFFB3261E.toInt(),
        dangerContainer = 0xFFF9DEDC.toInt(),
        onDangerContainer = 0xFF60140F.toInt(),
        warning = 0xFF8A5A00.toInt(),
        warningContainer = 0xFFF5E0B7.toInt(),
        onWarningContainer = 0xFF4A2E00.toInt(),
        border = 0xFFDCE3DE.toInt(),
        outline = 0xFF7A8780.toInt()
    )

    private val DARK = Palette(
        background = 0xFF0E1412.toInt(),
        surface = 0xFF18201C.toInt(),
        surfaceVariant = 0xFF22302A.toInt(),
        textPrimary = 0xFFE3EAE6.toInt(),
        textSecondary = 0xFFA3B1AA.toInt(),
        accent = 0xFF5CC18B.toInt(),
        onAccent = 0xFF06271A.toInt(),
        accentContainer = 0xFF1E4A36.toInt(),
        onAccentContainer = 0xFFA5EBC2.toInt(),
        error = 0xFFFF8A80.toInt(),
        dangerContainer = 0xFF481612.toInt(),
        onDangerContainer = 0xFFFFB4AB.toInt(),
        warning = 0xFFF2BD57.toInt(),
        warningContainer = 0xFF3E2C00.toInt(),
        onWarningContainer = 0xFFFFDE9E.toInt(),
        border = 0xFF2A3630.toInt(),
        outline = 0xFF8C9992.toInt()
    )
}
