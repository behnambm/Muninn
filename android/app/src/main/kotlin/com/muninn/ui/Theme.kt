package com.muninn.ui

import android.content.res.Configuration

/**
 * Light/dark/system theme via a small palette. No Material3 or external theme dependency.
 *
 * Dictator design language: monochrome surfaces (canvas/card/sunken), grayscale text, and
 * hue reserved for state only — accent (busy/action), mint (ready), amber (warning),
 * rose (error). Container fields are the hue at 15% over the card surface.
 */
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
        val ready: Int,
        val readyContainer: Int,
        val onReadyContainer: Int,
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

    // Dictator tokens: canvas #F3F3F3, card #FFFFFF, sunken #EFEFEF, ink #000, secondary #7A7A7A.
    // Hues: accent #299EF2, mint #33CC9E, rose #F55C6B, amber #FAB033. Containers = 15% hue over card.
    private val LIGHT = Palette(
        background = 0xFFF3F3F3.toInt(),
        surface = 0xFFFFFFFF.toInt(),
        surfaceVariant = 0xFFEFEFEF.toInt(),
        textPrimary = 0xFF000000.toInt(),
        textSecondary = 0xFF7A7A7A.toInt(),
        accent = 0xFF299EF2.toInt(),
        onAccent = 0xFFFFFFFF.toInt(),
        accentContainer = 0xFFDFF0FD.toInt(),
        onAccentContainer = 0xFF299EF2.toInt(),
        ready = 0xFF33CC9E.toInt(),
        readyContainer = 0xFFE2F7F1.toInt(),
        onReadyContainer = 0xFF33CC9E.toInt(),
        error = 0xFFF55C6B.toInt(),
        dangerContainer = 0xFFFDE7E9.toInt(),
        onDangerContainer = 0xFFF55C6B.toInt(),
        warning = 0xFFFAB033.toInt(),
        warningContainer = 0xFFFEF3E0.toInt(),
        onWarningContainer = 0xFFFAB033.toInt(),
        border = 0xFFE3E3E3.toInt(),
        outline = 0xFFA0A0A0.toInt()
    )

    // Dictator dark: canvas #000, card #121212, sunken #1F1F1F, ink #FFF, secondary #8A8A8A.
    private val DARK = Palette(
        background = 0xFF000000.toInt(),
        surface = 0xFF121212.toInt(),
        surfaceVariant = 0xFF1F1F1F.toInt(),
        textPrimary = 0xFFFFFFFF.toInt(),
        textSecondary = 0xFF8A8A8A.toInt(),
        accent = 0xFF299EF2.toInt(),
        onAccent = 0xFFFFFFFF.toInt(),
        accentContainer = 0xFF152734.toInt(),
        onAccentContainer = 0xFF299EF2.toInt(),
        ready = 0xFF33CC9E.toInt(),
        readyContainer = 0xFF15352D.toInt(),
        onReadyContainer = 0xFF33CC9E.toInt(),
        error = 0xFFF55C6B.toInt(),
        dangerContainer = 0xFF341D1F.toInt(),
        onDangerContainer = 0xFFF55C6B.toInt(),
        warning = 0xFFFAB033.toInt(),
        warningContainer = 0xFF352A17.toInt(),
        onWarningContainer = 0xFFFAB033.toInt(),
        border = 0xFF262626.toInt(),
        outline = 0xFF6E6E6E.toInt()
    )
}
