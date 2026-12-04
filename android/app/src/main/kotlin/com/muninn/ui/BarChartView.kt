package com.muninn.ui

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.util.AttributeSet
import android.util.TypedValue
import android.view.MotionEvent
import android.view.View
import android.view.animation.DecelerateInterpolator
import java.time.LocalDate
import java.time.format.TextStyle
import kotlin.math.min

/**
 * Minimal vertical bar chart drawn with [Canvas]; no chart library and no axes clutter.
 * Every bar carries its own count, weekday ticks tie bars to days, and touching or hovering a bar
 * highlights it with a tooltip bubble. Bars are [barColor], labels and the baseline are
 * [labelColor], and the tooltip uses [surfaceColor]/[textColor] so it stays readable in both themes.
 */
class BarChartView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
    defStyleAttr: Int = 0
) : View(context, attrs, defStyleAttr) {

    private var counts: IntArray = IntArray(0)
    private var barColor: Int = 0xFF299EF2.toInt()
    private var labelColor: Int = 0xFF7A7A7A.toInt()
    private var surfaceColor: Int = 0xFFFFFFFF.toInt()
    private var textColor: Int = 0xFF000000.toInt()
    private var selected = -1
    private var dayNames: Array<String> = Array(0) { "" }
    private var tickNames: Array<String> = Array(0) { "" }
    private var growProgress = 1f
    private var growAnimator: ValueAnimator? = null

    private val barPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val stubPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val highlightPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val baselinePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
    }
    private val countPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        textAlign = Paint.Align.CENTER
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
    }
    private val dayPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val emptyPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val tooltipBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val tooltipStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    private val tooltipTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        textAlign = Paint.Align.CENTER
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
    }
    private val tooltipPath = Path()
    private val clearSelection = Runnable {
        if (selected >= 0) {
            selected = -1
            invalidate()
        }
    }

    private fun dp(v: Float): Float = v * resources.displayMetrics.density

    private fun sp(v: Float): Float =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, v, resources.displayMetrics)

    private fun withAlpha(color: Int, alpha: Int): Int =
        Color.argb(alpha, Color.red(color), Color.green(color), Color.blue(color))

    fun setData(
        counts: IntArray,
        barColor: Int,
        labelColor: Int,
        surfaceColor: Int = 0xFFFFFFFF.toInt(),
        textColor: Int = 0xFF17251F.toInt()
    ) {
        val changed = !counts.contentEquals(this.counts) || barColor != this.barColor
        this.counts = counts
        this.barColor = barColor
        this.labelColor = labelColor
        this.surfaceColor = surfaceColor
        this.textColor = textColor
        barPaint.color = barColor
        countPaint.color = barColor
        baselinePaint.color = labelColor
        dayPaint.color = labelColor
        emptyPaint.color = labelColor
        stubPaint.color = withAlpha(labelColor, 70)
        highlightPaint.color = withAlpha(barColor, 26)
        selected = -1
        removeCallbacks(clearSelection)
        // Bars grow from the baseline once, only when the data actually changed (0.3s easeOut).
        if (changed) {
            growAnimator?.cancel()
            growAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
                duration = 300
                interpolator = DecelerateInterpolator()
                addUpdateListener {
                    growProgress = it.animatedValue as Float
                    invalidate()
                }
                start()
            }
            growProgress = 0f
        } else {
            growProgress = 1f
        }
        refreshDayNames()
        contentDescription = if (counts.isEmpty()) "Messages received per day"
        else "Messages received per day, last ${counts.size} days: " +
            counts.indices.joinToString(", ") { "${dayNames[it]} ${counts[it]}" }
        invalidate()
    }

    /** Weekday ticks (two letters) and full names for the tooltip, oldest day first, today last. */
    private fun refreshDayNames() {
        val locale = resources.configuration.locales[0]
        val today = LocalDate.now()
        val n = counts.size
        dayNames = Array(n) { i ->
            today.minusDays((n - 1 - i).toLong()).dayOfWeek
                .getDisplayName(TextStyle.SHORT, locale)
                .replaceFirstChar { if (it.isLowerCase()) it.titlecase(locale) else it.toString() }
        }
        tickNames = Array(n) { i -> dayNames[i].take(2) }
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return

        dayPaint.textSize = sp(10f)
        val dayMetrics = dayPaint.fontMetrics
        val dayLabelBaseline = h - dp(2f)
        val chartBottom = dayLabelBaseline + dayMetrics.ascent - dp(5f)
        val plotTop = dp(18f)
        if (chartBottom - plotTop < dp(24f)) return

        baselinePaint.strokeWidth = dp(1.5f)
        canvas.drawLine(0f, chartBottom, w, chartBottom, baselinePaint)

        if (counts.isEmpty()) {
            drawEmpty(canvas, w, plotTop, chartBottom)
            return
        }

        val n = counts.size
        val slot = w / n
        val barWidth = min(slot * 0.62f, dp(30f))
        val gap = (slot - barWidth) / 2f
        val radius = barWidth / 2f
        val usableHeight = chartBottom - plotTop
        val maxCount = counts.maxOrNull() ?: 0

        if (selected in 0 until n) {
            val left = selected * slot + gap - dp(4f)
            val right = selected * slot + gap + barWidth + dp(4f)
            canvas.drawRoundRect(
                RectF(left, plotTop - dp(6f), right, chartBottom), dp(8f), dp(8f), highlightPaint
            )
        }

        countPaint.textSize = sp(10f)
        for (i in 0 until n) {
            val count = counts[i]
            val center = i * slot + slot / 2f
            val left = i * slot + gap
            if (count <= 0) {
                canvas.drawRoundRect(
                    RectF(left, chartBottom - dp(2.5f), left + barWidth, chartBottom), radius, radius, stubPaint
                )
                continue
            }
            val barHeight = usableHeight * count / maxCount.toFloat() * growProgress
            val top = chartBottom - barHeight
            barPaint.alpha = if (selected < 0 || selected == i) 255 else 190
            canvas.drawRoundRect(RectF(left, top, left + barWidth, chartBottom), radius, radius, barPaint)
            barPaint.alpha = 255
            // The selected bar swaps its count for the tooltip bubble, so nothing is drawn twice.
            if (i != selected) {
                countPaint.alpha = (growProgress * 255).toInt().coerceIn(0, 255)
                canvas.drawText(count.toString(), center, top - dp(3f), countPaint)
                countPaint.alpha = 255
            }
        }

        for (i in 0 until n) {
            val today = i == n - 1
            dayPaint.color = if (today) barColor else labelColor
            dayPaint.typeface = if (today) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
            canvas.drawText(tickNames[i], i * slot + slot / 2f, dayLabelBaseline, dayPaint)
        }

        if (maxCount <= 0) drawEmpty(canvas, w, plotTop, chartBottom)
        if (selected in 0 until n) {
            val barTop = if (counts[selected] <= 0) chartBottom
            else chartBottom - usableHeight * counts[selected] / maxCount.toFloat() * growProgress
            drawTooltip(canvas, selected, selected * slot + slot / 2f, barTop, chartBottom, w)
        }
    }

    private fun drawEmpty(canvas: Canvas, w: Float, plotTop: Float, chartBottom: Float) {
        emptyPaint.textSize = sp(13f)
        val metrics = emptyPaint.fontMetrics
        val y = (plotTop + chartBottom) / 2f - (metrics.ascent + metrics.descent) / 2f
        canvas.drawText("No messages yet", w / 2f, y, emptyPaint)
    }

    private fun drawTooltip(canvas: Canvas, index: Int, centerX: Float, barTop: Float, chartBottom: Float, w: Float) {
        tooltipTextPaint.textSize = sp(11f)
        val metrics = tooltipTextPaint.fontMetrics
        val textHeight = metrics.descent - metrics.ascent
        val label = "${dayNames.getOrElse(index) { "" }} · ${counts[index]}"
        val bubbleW = tooltipTextPaint.measureText(label) + dp(20f)
        val bubbleH = textHeight + dp(10f)
        val maxLeft = (w - bubbleW - dp(2f)).coerceAtLeast(dp(2f))
        val left = (centerX - bubbleW / 2f).coerceIn(dp(2f), maxLeft)
        val anchorBottom = if (barTop < chartBottom - dp(4f)) barTop - dp(6f) else chartBottom - dp(6f)
        val top = (anchorBottom - bubbleH).coerceAtLeast(0f)
        val bubble = RectF(left, top, left + bubbleW, top + bubbleH)

        tooltipBgPaint.color = surfaceColor
        tooltipStrokePaint.color = withAlpha(labelColor, 90)
        tooltipStrokePaint.strokeWidth = dp(1f)
        canvas.drawRoundRect(bubble, dp(10f), dp(10f), tooltipBgPaint)
        canvas.drawRoundRect(bubble, dp(10f), dp(10f), tooltipStrokePaint)

        val tipX = centerX.coerceIn(bubble.left + dp(9f), bubble.right - dp(9f))
        if (bubble.bottom + dp(5f) <= chartBottom) {
            tooltipPath.reset()
            tooltipPath.moveTo(tipX - dp(5f), bubble.bottom - dp(0.5f))
            tooltipPath.lineTo(tipX + dp(5f), bubble.bottom - dp(0.5f))
            tooltipPath.lineTo(tipX, bubble.bottom + dp(5f))
            tooltipPath.close()
            canvas.drawPath(tooltipPath, tooltipBgPaint)
        }

        tooltipTextPaint.color = textColor
        canvas.drawText(label, bubble.centerX(), bubble.top + dp(5f) - metrics.ascent, tooltipTextPaint)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_MOVE -> {
                selectAt(event.x)
                return true
            }
            MotionEvent.ACTION_UP -> {
                selectAt(event.x)
                performClick()
                scheduleSelectionClear()
                return true
            }
            MotionEvent.ACTION_CANCEL -> {
                scheduleSelectionClear()
                return true
            }
        }
        return super.onTouchEvent(event)
    }

    override fun onHoverEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_HOVER_ENTER, MotionEvent.ACTION_HOVER_MOVE -> {
                selectAt(event.x)
                return true
            }
            MotionEvent.ACTION_HOVER_EXIT -> {
                clearSelectionNow()
                return true
            }
        }
        return super.onHoverEvent(event)
    }

    override fun performClick(): Boolean {
        super.performClick()
        return true
    }

    private fun selectAt(x: Float) {
        if (counts.isEmpty()) return
        val slot = width.toFloat() / counts.size
        if (slot <= 0f) return
        val index = (x / slot).toInt().coerceIn(0, counts.size - 1)
        if (index != selected) {
            removeCallbacks(clearSelection)
            selected = index
            invalidate()
        }
    }

    /** Keep the last tapped bar readable for a moment, then drop the highlight. */
    private fun scheduleSelectionClear() {
        removeCallbacks(clearSelection)
        postDelayed(clearSelection, 1_800L)
    }

    private fun clearSelectionNow() {
        removeCallbacks(clearSelection)
        if (selected >= 0) {
            selected = -1
            invalidate()
        }
    }

    override fun onDetachedFromWindow() {
        removeCallbacks(clearSelection)
        growAnimator?.cancel()
        super.onDetachedFromWindow()
    }
}
