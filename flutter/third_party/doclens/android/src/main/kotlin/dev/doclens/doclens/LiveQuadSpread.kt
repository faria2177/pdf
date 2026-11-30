package dev.doclens.doclens

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Open booklet / two-page form: keep the page that is fully in view.
 *
 * When a folded form or an open book is photographed, the second page often
 * runs off the camera frame. The detectors then outline both pages together
 * (the box spans the fold and one side lies on the frame edge). The fold is
 * a straight line across the box, parallel to that off-frame side, where the
 * brightness dips (a shadow valley) or steps (one page brighter than the
 * other) along its whole length — printed text and table rules don't do that
 * from one edge to the other. When such a line is found the side on the
 * frame edge moves onto the fold, so only the complete page remains.
 */
internal object LiveQuadSpread {
    private const val SAMPLES = 28
    private const val VALLEY = 8
    private const val STEP = 10
    private const val ACCEPT = 0.6

    fun split(q: Quad, luma: ByteArray, w: Int, h: Int): Quad {
        if (w < 32 || h < 32 || luma.size < w * h) return q
        val x = floatArrayOf(q.topLeft.x * w, q.topRight.x * w, q.bottomRight.x * w, q.bottomLeft.x * w)
        val y = floatArrayOf(q.topLeft.y * h, q.topRight.y * h, q.bottomRight.y * h, q.bottomLeft.y * h)
        val d = max(2, (max(w, h) / 170f).roundToInt())
        var bestScore = 0.0
        var best: FloatArray? = null
        for (i in 0..3) {
            // side i -> i+1 runs off the frame; the opposite side is (i+2 -> i+3)
            val j = (i + 1) % 4
            if (!LiveQuadEvidence.onBorder(x[i], y[i], x[j], y[j], w, h)) continue
            val oj = (i + 2) % 4 // neighbour of j on the far side
            val oi = (i + 3) % 4 // neighbour of i on the far side
            // An off-frame side with the opposite side off-frame too is not a spread.
            if (LiveQuadEvidence.onBorder(x[oj], y[oj], x[oi], y[oi], w, h)) continue
            var t1 = 0.30f
            while (t1 <= 0.86f) {
                var dt = -0.06f
                while (dt <= 0.061f) {
                    val t2 = t1 + dt
                    // points at fraction t from the far side towards the off-frame side
                    val ax = x[oi] + (x[i] - x[oi]) * t1; val ay = y[oi] + (y[i] - y[oi]) * t1
                    val bx = x[oj] + (x[j] - x[oj]) * t2; val by = y[oj] + (y[j] - y[oj]) * t2
                    val s = foldScore(luma, w, h, ax, ay, bx, by, d)
                    if (s > bestScore) {
                        bestScore = s
                        best = floatArrayOf(i.toFloat(), ax, ay, bx, by)
                    }
                    dt += 0.01f
                }
                t1 += 0.01f
            }
        }
        val b = best ?: return q
        if (bestScore < ACCEPT) return q
        val i = b[0].toInt(); val j = (i + 1) % 4
        val nx = x.copyOf(); val ny = y.copyOf()
        nx[i] = b[1]; ny[i] = b[2]; nx[j] = b[3]; ny[j] = b[4]
        if (!plausiblePage(nx, ny)) return q
        return Quad(
            PointF(nx[0] / w, ny[0] / h), PointF(nx[1] / w, ny[1] / h),
            PointF(nx[2] / w, ny[2] / h), PointF(nx[3] / w, ny[3] / h),
        )
    }

    /** Page-like proportions (A-series, letter, legal, receipts excluded). */
    private fun plausiblePage(x: FloatArray, y: FloatArray): Boolean {
        val top = hypot(x[1] - x[0], y[1] - y[0]); val bottom = hypot(x[2] - x[3], y[2] - y[3])
        val left = hypot(x[3] - x[0], y[3] - y[0]); val right = hypot(x[2] - x[1], y[2] - y[1])
        val a = (top + bottom) / 2; val c = (left + right) / 2
        if (min(a, c) < 24f) return false
        val r = max(a, c) / min(a, c)
        return r in 1.05f..1.9f
    }

    /** Share of points along a-b with a consistent valley or step across the line. */
    internal fun foldScore(luma: ByteArray, w: Int, h: Int, ax: Float, ay: Float, bx: Float, by: Float, d: Int): Double {
        val dx = bx - ax; val dy = by - ay
        val len = hypot(dx, dy)
        if (len < 20f) return 0.0
        val nx = -dy / len; val ny = dx / len
        fun at(px: Float, py: Float): Int {
            val ix = px.roundToInt(); val iy = py.roundToInt()
            return if (ix in 0 until w && iy in 0 until h) luma[iy * w + ix].toInt() and 0xFF else -1
        }
        var total = 0; var valley = 0; var pos = 0; var neg = 0
        for (s in 0 until SAMPLES) {
            val t = (s + 0.5f) / SAMPLES
            val px = ax + dx * t; val py = ay + dy * t
            var found = false
            var bestMag = -1; var bestV = 0; var bestSt = 0
            for (sh in -2..2) {
                val cx = px + nx * sh; val cy = py + ny * sh
                val c = at(cx, cy); val l = at(cx - nx * d, cy - ny * d); val r = at(cx + nx * d, cy + ny * d)
                if (c < 0 || l < 0 || r < 0) continue
                found = true
                val v = min(l, r) - c
                val st = r - l
                val mag = max(v, abs(st))
                if (mag > bestMag) { bestMag = mag; bestV = v; bestSt = st }
            }
            if (!found) continue
            total++
            if (bestV >= VALLEY) valley++
            else if (bestSt >= STEP) pos++
            else if (bestSt <= -STEP) neg++
        }
        if (total < SAMPLES * 0.7) return 0.0
        return (valley + max(pos, neg)).toDouble() / total
    }
}
