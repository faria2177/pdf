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

    private const val FAINT_ACCEPT = 0.65
    private const val INK = 0.01

    fun split(q: Quad, luma: ByteArray, w: Int, h: Int): Quad {
        if (w < 32 || h < 32 || luma.size < w * h) return q
        val x = floatArrayOf(q.topLeft.x * w, q.topRight.x * w, q.bottomRight.x * w, q.bottomLeft.x * w)
        val y = floatArrayOf(q.topLeft.y * h, q.topRight.y * h, q.bottomRight.y * h, q.bottomLeft.y * h)
        val d = max(2, (max(w, h) / 170f).roundToInt())
        val df = max(1, (max(w, h) / 512f).roundToInt())
        val cx = x.average().toFloat(); val cy = y.average().toFloat()
        var result: FloatArray? = null
        var resultT = -1f
        for (i in 0..3) {
            // side i -> i+1 runs off the frame; the opposite side is (i+2 -> i+3)
            val j = (i + 1) % 4
            // A side on the frame edge, or one with no real edge under it
            // (the box stopped where the other sheet's print begins).
            val border = LiveQuadEvidence.onBorder(x[i], y[i], x[j], y[j], w, h)
            if (!border && LiveQuadEvidence.lineScore(luma, w, h, x[i], y[i], x[j], y[j], cx, cy) >= 0.5) continue
            val oj = (i + 2) % 4 // neighbour of j on the far side
            val oi = (i + 3) % 4 // neighbour of i on the far side
            // An off-frame side with the opposite side off-frame too is not a spread.
            if (LiveQuadEvidence.onBorder(x[oj], y[oj], x[oi], y[oi], w, h)) continue
            fun line(t1: Float, t2: Float) = floatArrayOf(
                x[oi] + (x[i] - x[oi]) * t1, y[oi] + (y[i] - y[oi]) * t1,
                x[oj] + (x[j] - x[oj]) * t2, y[oj] + (y[j] - y[oj]) * t2,
            )
            // beyond a weak side: 10 % of the page width further out
            val ox = x[i] - x[oi]; val oy = y[i] - y[oi]
            val ext = 0.1f
            val ex = floatArrayOf(x[i] + ox * ext, y[i] + oy * ext, x[j] + ox * ext, y[j] + oy * ext)
            fun ok(l: FloatArray): Boolean = if (border) {
                inkBeyond(luma, w, h, l, x[i], y[i], x[j], y[j]) >= INK
            } else {
                // the other sheet's print lies beyond the weak side, on paper,
                // and between the fold line and that side there is paper too
                inkBeyond(luma, w, h, floatArrayOf(x[i], y[i], x[j], y[j]), ex[0], ex[1], ex[2], ex[3]) >= INK &&
                    inkBeyond(luma, w, h, l, x[i], y[i], x[j], y[j]) >= 0.0
            }
            fun score(l: FloatArray): Double = max(
                foldScore(luma, w, h, l[0], l[1], l[2], l[3], d),
                faintScore(luma, w, h, l[0], l[1], l[2], l[3], df) * (ACCEPT / FAINT_ACCEPT),
            )
            // Every position across the box whose line is a real edge with the
            // other sheet's print beyond it. Text-block margins of the top
            // page qualify too, so the outermost group wins: the page edge is
            // always outside its own text.
            val hits = ArrayList<FloatArray>() // t1, t2, score
            var t1 = 0.30f
            while (t1 <= 0.901f) {
                var bestS = 0.0; var bestT2 = t1
                var dt = -0.06f
                while (dt <= 0.061f) {
                    val s = score(line(t1, t1 + dt))
                    if (s > bestS) { bestS = s; bestT2 = t1 + dt }
                    dt += 0.01f
                }
                if (bestS >= ACCEPT && ok(line(t1, bestT2))) {
                    hits.add(floatArrayOf(t1, bestT2, bestS.toFloat()))
                }
                t1 += 0.01f
            }
            if (hits.isEmpty()) continue
            // outermost group of neighbouring positions
            var k = hits.size - 1
            while (k > 0 && hits[k][0] - hits[k - 1][0] <= 0.025f) k--
            val group = hits.subList(k, hits.size)
            val seed = group.maxByOrNull { it[2] }!!
            // fine search around the best position of that group
            var best = seed[2].toDouble(); var bt1 = seed[0]; var bt2 = seed[1]
            var a = -0.012f
            while (a <= 0.0121f) {
                var b = -0.012f
                while (b <= 0.0121f) {
                    val s = score(line(seed[0] + a, seed[1] + b))
                    if (s > best) { best = s; bt1 = seed[0] + a; bt2 = seed[1] + b }
                    b += 0.003f
                }
                a += 0.003f
            }
            if (bt1 > resultT) {
                val l = line(bt1, bt2)
                result = floatArrayOf(i.toFloat(), l[0], l[1], l[2], l[3])
                resultT = bt1
            }
        }
        val b = result ?: return q
        val i = b[0].toInt(); val j = (i + 1) % 4
        val nx = x.copyOf(); val ny = y.copyOf()
        nx[i] = b[1]; ny[i] = b[2]; nx[j] = b[3]; ny[j] = b[4]
        if (!plausiblePage(nx, ny)) return q
        return Quad(
            PointF(nx[0] / w, ny[0] / h), PointF(nx[1] / w, ny[1] / h),
            PointF(nx[2] / w, ny[2] / h), PointF(nx[3] / w, ny[3] / h),
        )
    }

    /**
     * Share of dark (printed) pixels between the line [l] and the off-frame
     * side a-b: the sheet beyond a real page edge carries print; a blank page
     * margin running off the frame does not.
     */
    private fun inkBeyond(luma: ByteArray, w: Int, h: Int, l: FloatArray,
                          ax: Float, ay: Float, bx: Float, by: Float): Double {
        val v = ArrayList<Int>()
        val n = 24
        for (u in 0 until n) for (s in 0 until n) {
            val fu = (u + 0.5f) / n; val fs = (s + 0.5f) / n
            // bilinear point in the quad (l0, a, b, l1)
            val tx = l[0] + (ax - l[0]) * fs; val ty = l[1] + (ay - l[1]) * fs
            val bx2 = l[2] + (bx - l[2]) * fs; val by2 = l[3] + (by - l[3]) * fs
            val px = (tx + (bx2 - tx) * fu).roundToInt(); val py = (ty + (by2 - ty) * fu).roundToInt()
            if (px in 0 until w && py in 0 until h) v.add(luma[py * w + px].toInt() and 0xFF)
        }
        if (v.size < 50) return 0.0
        val sorted = v.sorted()
        val paper = sorted[(sorted.size * 0.8).toInt().coerceAtMost(sorted.size - 1)]
        // beyond the line must be mostly paper (another sheet), not desk
        if (sorted[sorted.size / 2] < paper - 40) return -1.0
        return v.count { it < paper - 45 }.toDouble() / v.size
    }

    /**
     * Two white sheets, one on the other, with no shadow between them: the
     * brightness changes by only 2–3 levels across the top sheet's edge. Each
     * point compares the medians of short runs on both sides, so noise and
     * print cancel; the step must keep its sign along most of the line.
     */
    internal fun faintScore(luma: ByteArray, w: Int, h: Int, ax: Float, ay: Float, bx: Float, by: Float, d: Int): Double {
        val dx = bx - ax; val dy = by - ay
        val len = hypot(dx, dy)
        if (len < 20f) return 0.0
        val ux = dx / len; val uy = dy / len
        val nx = -uy; val ny = ux
        fun at(px: Float, py: Float): Int {
            val ix = px.roundToInt(); val iy = py.roundToInt()
            return if (ix in 0 until w && iy in 0 until h) luma[iy * w + ix].toInt() and 0xFF else -1
        }
        val n = 40
        // paper level around the line
        val ref = ArrayList<Int>()
        for (s in 0 until n) {
            val t = 0.05f + 0.9f * (s + 0.5f) / n
            for (o in intArrayOf(-6, 6)) {
                val p = at(ax + dx * t + nx * o, ay + dy * t + ny * o)
                if (p >= 0) ref.add(p)
            }
        }
        if (ref.size < 20) return 0.0
        ref.sort()
        val paper = ref[(ref.size * 0.8).toInt().coerceAtMost(ref.size - 1)]
        var total = 0; var pos = 0; var neg = 0
        val l = IntArray(5); val r = IntArray(5)
        for (s in 0 until n) {
            val t = 0.05f + 0.9f * (s + 0.5f) / n
            val px = ax + dx * t; val py = ay + dy * t
            // Only rows of blank paper count: where print comes close to the
            // line, the step is the print, not an edge (a block of text whose
            // lines all start at the same x looks like an edge otherwise).
            var printed = false
            loop@ for (o in -8..8) {
                if (abs(o) < 3) continue
                for (a in intArrayOf(-3, -1, 0, 1, 3)) {
                    val p = at(px + nx * o + ux * a, py + ny * o + uy * a)
                    if (p in 0 until paper - 40) { printed = true; break@loop }
                }
            }
            if (printed) continue
            var best = 0; var found = false
            for (sh in -1..1) {
                var c = 0
                for (a in -2..2) {
                    val cx = px + ux * a + nx * sh; val cy = py + uy * a + ny * sh
                    val v1 = at(cx - nx * d, cy - ny * d); val v2 = at(cx + nx * d, cy + ny * d)
                    if (v1 < 0 || v2 < 0) continue
                    l[c] = v1; r[c] = v2; c++
                }
                if (c < 3) continue
                found = true
                val st = median(r, c) - median(l, c)
                if (abs(st) > abs(best)) best = st
            }
            if (!found) continue
            total++
            if (best >= 2) pos++ else if (best <= -2) neg++
        }
        if (total < 16) return 0.0
        return max(pos, neg).toDouble() / total
    }

    private fun median(a: IntArray, n: Int): Int {
        val c = a.copyOf(n); c.sort(); return c[n / 2]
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
