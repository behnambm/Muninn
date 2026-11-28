package com.muninn.ui

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.util.AttributeSet
import android.util.TypedValue
import android.view.View
import kotlin.math.min

/**
 * Minimal vertical bar chart drawn with [Canvas]; no chart library and no axes clutter.
 * Bars are [barColor], the baseline and empty-state label are [labelColor].
 */
class BarChartView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
    defStyleAttr: Int = 0
) : View(context, attrs, defStyleAttr) {

    private var counts: IntArray = IntArray(0)
    private var barColor: Int = 0xFF2E7D5B.toInt()
    private var labelColor: Int = 0xFF5F6E67.toInt()

    private val barPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val baselinePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
    }
    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }

    private fun dp(v: Float): Float = v * resources.displayMetrics.density
    private fun sp(v: Float): Float =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, v, resources.displayMetrics)

    fun setData(counts: IntArray, barColor: Int, labelColor: Int) {
        this.counts = counts
        this.barColor = barColor
        this.labelColor = labelColor
        barPaint.color = barColor
        baselinePaint.color = labelColor
        textPaint.color = labelColor
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        baselinePaint.strokeWidth = dp(1.5f)

        val baselineY = h - dp(1.5f)
        canvas.drawLine(0f, baselineY, w, baselineY, baselinePaint)

        val maxCount = counts.maxOrNull() ?: 0
        if (counts.isEmpty() || maxCount <= 0) {
            drawEmpty(canvas, w, baselineY)
            return
        }

        val n = counts.size
        val slot = w / n
        val barWidth = min(slot * 0.62f, dp(30f))
        val gap = (slot - barWidth) / 2f
        val radius = barWidth / 2f
        val usableHeight = baselineY - dp(2f)

        for (i in counts.indices) {
            val count = counts[i]
            if (count <= 0) continue
            val barHeight = usableHeight * count / maxCount.toFloat()
            val left = i * slot + gap
            val top = baselineY - barHeight
            canvas.drawRoundRect(RectF(left, top, left + barWidth, baselineY), radius, radius, barPaint)
        }
    }

    private fun drawEmpty(canvas: Canvas, w: Float, baselineY: Float) {
        textPaint.textSize = sp(13f)
        val y = baselineY / 2f - (textPaint.descent() + textPaint.ascent()) / 2f
        canvas.drawText("No messages yet", w / 2f, y, textPaint)
    }
}
