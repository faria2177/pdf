package dev.doclens.doclens

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Moves every side of the live box onto the real edge of the paper.
 *
 * The detectors often lock on to the wrong straight line: a stripe of a
 * bedsheet (the box runs out over the cloth), a sheet lying under the page,
 * or the edge of the text block (the box sits inside the page). Each side is
 * therefore searched again: both of its ends slide along the side's normal
 * (up to ~40 % of the page size) and every position is scored by what a real
 * paper edge looks like —
 *  - a brightness step from the paper inside to the background outside,
 *  - just inside, a band that is paper-bright (stripes and cloth are not),
 *  - just outside, a band that is *not* paper (a table rule or a printed bar
 *    has paper on both sides).
 * A side moves only when the new line is clearly better; then the corners are
 * the crossings of the new sides. Two rounds, as moving one side changes how
 * long its neighbours are.
 */
internal object LivePaperSnap {
    private const val SAMPLES = 32
    private const val COARSE_SAMPLES = 16
    private const val STEP = 10          // luma step of an edge
    private const val REACH = 0.42f      // search range, share of the page size
    private const val GAIN = 0.15        // needed improvement over the old side
    private const val FLOOR = 0.40       // needed score of the new side
    private const val KEEP = 0.85        // a side this good is not searched

    fun snap(q: Quad, luma: ByteArray, w: Int, h: Int, rounds: Int = 2): Quad {
        if (w < 32 || h < 32 || luma.size < w * h) return q
        var cur = q
        repeat(rounds) { cur = once(cur, luma, w, h) ?: return cur }
        return cur
    }

    private fun once(q: Quad, luma: ByteArray, w: Int, h: Int): Quad? {
        val x = floatArrayOf(q.topLeft.x * w, q.topRight.x * w, q.bottomRight.x * w, q.bottomLeft.x * w)
        val y = floatArrayOf(q.topLeft.y * h, q.topRight.y * h, q.bottomRight.y * h, q.bottomLeft.y * h)
        val cx = x.average().toFloat(); val cy = y.average().toFloat()
        val top = hypot(x[1] - x[0], y[1] - y[0]); val left = hypot(x[3] - x[0], y[3] - y[0])
        val size = min(top, left)
        if (size < 24f) return null
        val paper = paperLevel(luma, w, h, x, y)
        val back = backgroundLevel(luma, w, h, x, y, cx, cy) ?: (paper - 40)
        val pol = if (paper >= back) 1 else -1
        val tol = max(18f, 0.1f * paper)
        val reach = (REACH * size).roundToInt().coerceAtLeast(6)

        val lx = FloatArray(8); val ly = FloatArray(8)  // side i: (2i) -> (2i+1)
        var changed = false
        for (i in 0..3) {
            val j = (i + 1) % 4
            val ax = x[i]; val ay = y[i]; val bx = x[j]; val by = y[j]
            lx[2 * i] = ax; ly[2 * i] = ay; lx[2 * i + 1] = bx; ly[2 * i + 1] = by
            if (LiveQuadEvidence.onBorder(ax, ay, bx, by, w, h)) continue
            val len = hypot(bx - ax, by - ay)
            if (len < 10f) continue
            var nx = -(by - ay) / len; var ny = (bx - ax) / len
            if ((cx - (ax + bx) / 2) * nx + (cy - (ay + by) / 2) * ny < 0) { nx = -nx; ny = -ny }
            fun score(d0: Int, d1: Int, n: Int) = sideScore(
                luma, w, h, ax + nx * d0, ay + ny * d0, bx + nx * d1, by + ny * d1,
                nx, ny, paper, pol, tol, n)
            val old = score(0, 0, SAMPLES)
            // Already a clean paper edge: leave it (and save the search).
            if (old >= KEEP) continue
            // Coarse grid, then finer around the best spot.
            var best = -1.0; var b0 = 0; var b1 = 0
            var d0 = -reach
            while (d0 <= reach) {
                var d1 = -reach
                while (d1 <= reach) {
                    val s = score(d0, d1, COARSE_SAMPLES)
                    if (s > best) { best = s; b0 = d0; b1 = d1 }
                    d1 += 6
                }
                d0 += 6
            }
            var c0 = b0; var c1 = b1
            best = -1.0
            var e0 = b0 - 6
            while (e0 <= b0 + 6) {
                var e1 = b1 - 6
                while (e1 <= b1 + 6) {
                    val s = score(e0, e1, COARSE_SAMPLES)
                    if (s > best) { best = s; c0 = e0; c1 = e1 }
                    e1 += 2
                }
                e0 += 2
            }
            best = -1.0
            var f0 = c0; var f1 = c1
            for (g0 in c0 - 1..c0 + 1) for (g1 in c1 - 1..c1 + 1) {
                val s = score(g0, g1, SAMPLES)
                if (s > best) { best = s; f0 = g0; f1 = g1 }
            }
            if (best >= FLOOR && best >= old + GAIN) {
                lx[2 * i] = ax + nx * f0; ly[2 * i] = ay + ny * f0
                lx[2 * i + 1] = bx + nx * f1; ly[2 * i + 1] = by + ny * f1
                changed = true
            }
        }
        if (!changed) return null
        val px = FloatArray(4); val py = FloatArray(4)
        for (i in 0..3) {
            val p = (i + 3) % 4
            val c = cross(lx[2 * p], ly[2 * p], lx[2 * p + 1], ly[2 * p + 1],
                lx[2 * i], ly[2 * i], lx[2 * i + 1], ly[2 * i + 1]) ?: return null
            px[i] = c.first; py[i] = c.second
        }
        val out = Quad(
            PointF(px[0] / w, py[0] / h), PointF(px[1] / w, py[1] / h),
            PointF(px[2] / w, py[2] / h), PointF(px[3] / w, py[3] / h),
        )
        return if (sane(out, w, h)) out else null
    }

    /** Convex, inside (a little past) the frame, not tiny. */
    private fun sane(q: Quad, w: Int, h: Int): Boolean {
        val p = listOf(q.topLeft, q.topRight, q.bottomRight, q.bottomLeft)
        if (p.any { it.x < -0.05f || it.x > 1.05f || it.y < -0.05f || it.y > 1.05f }) return false
        var sign = 0
        for (i in 0..3) {
            val a = p[i]; val b = p[(i + 1) % 4]; val c = p[(i + 2) % 4]
            val z = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            val s = if (z > 0) 1 else if (z < 0) -1 else 0
            if (s == 0) return false
            if (sign == 0) sign = s else if (s != sign) return false
        }
        var area = 0f
        for (i in 0..3) { val a = p[i]; val b = p[(i + 1) % 4]; area += a.x * b.y - b.x * a.y }
        return abs(area) / 2 * w * h >= 0.04f * w * h
    }

    private fun cross(x1: Float, y1: Float, x2: Float, y2: Float,
                      x3: Float, y3: Float, x4: Float, y4: Float): Pair<Float, Float>? {
        val d = (x1 - x2) * (y3 - y4) - (y1 - y2) * (x3 - x4)
        if (abs(d) < 1e-6f) return null
        val a = x1 * y2 - y1 * x2; val b = x3 * y4 - y3 * x4
        return Pair((a * (x3 - x4) - (x1 - x2) * b) / d, (a * (y3 - y4) - (y1 - y2) * b) / d)
    }

    private fun at(luma: ByteArray, w: Int, h: Int, x: Float, y: Float): Int {
        if (x < -0.5f || y < -0.5f) return -1
        val xi = (x + 0.5f).toInt(); val yi = (y + 0.5f).toInt()
        if (xi < 0 || yi < 0 || xi >= w || yi >= h) return -1
        return luma[yi * w + xi].toInt() and 0xFF
    }

    /** Brightness of the paper: 75th percentile of the box's middle. */
    private fun paperLevel(luma: ByteArray, w: Int, h: Int, x: FloatArray, y: FloatArray): Float {
        val hist = IntArray(256); var n = 0
        for (a in 0 until 20) {
            val u = 0.2f + 0.6f * a / 19
            val tx = x[0] + (x[1] - x[0]) * u; val ty = y[0] + (y[1] - y[0]) * u
            val bx = x[3] + (x[2] - x[3]) * u; val by = y[3] + (y[2] - y[3]) * u
            for (b in 0 until 20) {
                val v = 0.2f + 0.6f * b / 19
                val p = at(luma, w, h, tx + (bx - tx) * v, ty + (by - ty) * v)
                if (p >= 0) { hist[p]++; n++ }
            }
        }
        if (n == 0) return 180f
        var acc = 0
        for (v in 0..255) { acc += hist[v]; if (acc >= n * 0.75) return v.toFloat() }
        return 255f
    }

    /** Median brightness just outside the box (null when it is all off frame). */
    private fun backgroundLevel(luma: ByteArray, w: Int, h: Int, x: FloatArray, y: FloatArray,
                                cx: Float, cy: Float): Float? {
        val vals = ArrayList<Int>()
        for (i in 0..3) {
            val j = (i + 1) % 4
            for (k in 0 until 16) {
                val t = (k + 0.5f) / 16
                val px = x[i] + (x[j] - x[i]) * t; val py = y[i] + (y[j] - y[i]) * t
                val vx = px - cx; val vy = py - cy; val n = hypot(vx, vy)
                if (n < 1f) continue
                val v = at(luma, w, h, px + vx / n * 12, py + vy / n * 12)
                if (v >= 0) vals.add(v)
            }
        }
        if (vals.isEmpty()) return null
        vals.sort()
        return vals[vals.size / 2].toFloat()
    }

    private fun sideScore(
        luma: ByteArray, w: Int, h: Int, ax: Float, ay: Float, bx: Float, by: Float,
        nx0: Float, ny0: Float, paper: Float, pol: Int, tol: Float, samples: Int,
    ): Double {
        val dx = bx - ax; val dy = by - ay
        val len = hypot(dx, dy)
        if (len < 10f) return 0.0
        // normal of the moved line, still pointing inward
        var nx = -dy / len; var ny = dx / len
        if (nx * nx0 + ny * ny0 < 0) { nx = -nx; ny = -ny }
        var edge = 0; var band = 0.0; var total = 0; var off = 0
        for (k in 0 until samples) {
            val t = 0.06f + 0.88f * k / (samples - 1)
            val px = ax + dx * t; val py = ay + dy * t
            var inSum = 0; var outSum = 0; var bad = false; var offHere = false
            for (d in 1..3) {
                val a = at(luma, w, h, px + nx * d, py + ny * d)
                val b = at(luma, w, h, px - nx * d, py - ny * d)
                if (b < 0) offHere = true
                if (a < 0) bad = true
                inSum += a; outSum += b
            }
            if (offHere) { off++; continue }
            if (bad) continue
            total++
            if ((inSum - outSum) / 3f * pol >= STEP) edge++
            var bright = 0; var cnt = 0
            var d = 2
            while (d <= 12) {
                val v = at(luma, w, h, px + nx * d, py + ny * d)
                cnt++
                if (v >= 0 && (v - paper) * pol >= -tol) bright++
                d += 2
            }
            var outPaper = 0; var outCnt = 0
            d = 3
            while (d <= 13) {
                val v = at(luma, w, h, px - nx * d, py - ny * d)
                if (v >= 0) { outCnt++; if ((v - paper) * pol >= -tol) outPaper++ }
                d += 2
            }
            val op = if (outCnt == 0) 0.0 else outPaper.toDouble() / outCnt
            band += bright.toDouble() / cnt * (1 - 0.7 * op)
        }
        // A side pushed off the frame proves nothing.
        if (off > samples / 4) return 0.0
        if (total < samples / 3) return 0.0
        return edge.toDouble() / total * (band / total)
    }
}
