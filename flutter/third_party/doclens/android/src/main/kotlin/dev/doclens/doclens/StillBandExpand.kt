package dev.doclens.doclens

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * A page with a dark/coloured header (or footer) band along its edge.
 *
 * Detectors that look for "bright paper" stop at the band: the green
 * "CREDIT CARD KYC" title row was cut off the scan because the strong
 * green-to-white step under it looked like the page edge. For each side
 * whose immediate outside is *not* the table/background colour, this looks
 * a little further out (up to 12 % of the page) for a straight edge beyond
 * which the background starts. The strip in between must be a real band —
 * darker or more colourful than the paper — so a white page lying on other
 * white pages is never grown onto the page underneath.
 */
internal object StillBandExpand {
    private const val SAME = 60      // colour distance (sum |dR|+|dG|+|dB|) that counts as "same"
    private const val STEP = 12
    private const val ACCEPT = 0.75

    fun expand(q: Quad, argb: IntArray, w: Int, h: Int): Quad {
        if (w < 32 || h < 32 || argb.size < w * h) return q
        val x = floatArrayOf(q.topLeft.x * w, q.topRight.x * w, q.bottomRight.x * w, q.bottomLeft.x * w)
        val y = floatArrayOf(q.topLeft.y * h, q.topRight.y * h, q.bottomRight.y * h, q.bottomLeft.y * h)
        val cx = x.average().toFloat(); val cy = y.average().toFloat()
        val paper = paperLuma(argb, w, h, x, y)
        val nx = FloatArray(4); val ny = FloatArray(4)
        for (i in 0..3) {
            val j = (i + 1) % 4
            val dx = x[j] - x[i]; val dy = y[j] - y[i]
            val len = hypot(dx, dy)
            if (len < 1f) return q
            var ox = dy / len; var oy = -dx / len
            val mx = (x[i] + x[j]) / 2; val my = (y[i] + y[j]) / 2
            if ((mx - cx) * ox + (my - cy) * oy < 0) { ox = -ox; oy = -oy }
            nx[i] = ox; ny[i] = oy
        }
        val out = Array(4) { floatArrayOf(x[it], y[it]) }
        var changed = false
        for (i in 0..3) {
            val j = (i + 1) % 4
            if (LiveQuadEvidence.onBorder(x[i], y[i], x[j], y[j], w, h)) continue
            // background colour = just outside the other visible sides
            val bgSamples = ArrayList<Int>()
            for (s in 0..3) {
                if (s == i) continue
                val t = (s + 1) % 4
                if (LiveQuadEvidence.onBorder(x[s], y[s], x[t], y[t], w, h)) continue
                lineSamples(argb, w, h, x[s], y[s], x[t], y[t], nx[s], ny[s], 7f, bgSamples)
            }
            val bg = median(bgSamples) ?: continue
            val near = median(ArrayList<Int>().also { lineSamples(argb, w, h, x[i], y[i], x[j], y[j], nx[i], ny[i], 3f, it) }) ?: continue
            if (dist(near, bg) < SAME) continue // the side already meets the background
            val adjA = hypot(x[(i + 3) % 4] - x[i], y[(i + 3) % 4] - y[i])
            val adjB = hypot(x[(j + 1) % 4] - x[j], y[(j + 1) % 4] - y[j])
            val maxK = ((adjA + adjB) / 2 * 0.12f).toInt()
            var found = -1
            var k = 4
            while (k <= maxK) {
                val ax = x[i] + nx[i] * k; val ay = y[i] + ny[i] * k
                val bx = x[j] + nx[i] * k; val by = y[j] + ny[i] * k
                if (!inside(ax, ay, w, h) || !inside(bx, by, w, h)) break
                if (stepScore(argb, w, h, ax, ay, bx, by, nx[i], ny[i]) >= ACCEPT) {
                    val beyond = median(ArrayList<Int>().also { lineSamples(argb, w, h, ax, ay, bx, by, nx[i], ny[i], 5f, it) })
                    if (beyond != null && dist(beyond, bg) < SAME) {
                        val strip = ArrayList<Int>()
                        for (f in floatArrayOf(0.3f, 0.5f, 0.7f)) {
                            lineSamples(argb, w, h, x[i], y[i], x[j], y[j], nx[i], ny[i], k * f, strip)
                        }
                        val sc = median(strip)
                        if (sc != null && dist(sc, bg) >= SAME && isBand(sc, paper)) {
                            found = k
                            break
                        }
                    }
                }
                k++
            }
            if (found < 0) continue
            // settle on the strongest edge just around the first hit
            var bestK = found
            var best = -1.0
            for (kk in found..found + 3) {
                val ax = x[i] + nx[i] * kk; val ay = y[i] + ny[i] * kk
                val bx = x[j] + nx[i] * kk; val by = y[j] + ny[i] * kk
                if (!inside(ax, ay, w, h) || !inside(bx, by, w, h)) break
                val s = stepScore(argb, w, h, ax, ay, bx, by, nx[i], ny[i])
                if (s > best) { best = s; bestK = kk }
            }
            val e = bestK - 1f // the band's outer pixel row
            out[i][0] = out[i][0] + nx[i] * e
            out[i][1] = out[i][1] + ny[i] * e
            out[j][0] = out[j][0] + nx[i] * e
            out[j][1] = out[j][1] + ny[i] * e
            changed = true
        }
        if (!changed) return q
        fun p(k: Int) = PointF((out[k][0] / w).coerceIn(0f, 1f), (out[k][1] / h).coerceIn(0f, 1f))
        return Quad(p(0), p(1), p(2), p(3))
    }

    private fun isBand(c: Int, paperLuma: Int): Boolean {
        val r = (c shr 16) and 0xFF; val g = (c shr 8) and 0xFF; val b = c and 0xFF
        val l = (r * 77 + g * 150 + b * 29) shr 8
        val chroma = max(r, max(g, b)) - minOf(r, g, b)
        return l < paperLuma - 30 || chroma > 45
    }

    private fun paperLuma(argb: IntArray, w: Int, h: Int, x: FloatArray, y: FloatArray): Int {
        val cx = x.average(); val cy = y.average()
        val v = ArrayList<Int>()
        for (a in -6..6) for (b in -6..6) {
            val px = (cx + a * (x[1] - x[0]) / 30).roundToInt(); val py = (cy + b * (y[3] - y[0]) / 30).roundToInt()
            if (px in 0 until w && py in 0 until h) v.add(luma(argb[py * w + px]))
        }
        if (v.isEmpty()) return 200
        v.sort()
        return v[(v.size * 0.75).toInt().coerceAtMost(v.size - 1)] // paper, not text
    }

    private fun inside(px: Float, py: Float, w: Int, h: Int) = px >= 1 && py >= 1 && px < w - 1 && py < h - 1

    private fun luma(c: Int): Int = ((((c shr 16) and 0xFF) * 77 + ((c shr 8) and 0xFF) * 150 + (c and 0xFF) * 29) shr 8)

    private fun dist(a: Int, b: Int): Int =
        abs(((a shr 16) and 0xFF) - ((b shr 16) and 0xFF)) + abs(((a shr 8) and 0xFF) - ((b shr 8) and 0xFF)) + abs((a and 0xFF) - (b and 0xFF))

    /** Colours at [off] px outside the middle 70 % of the segment. */
    private fun lineSamples(argb: IntArray, w: Int, h: Int, ax: Float, ay: Float, bx: Float, by: Float,
                            nx: Float, ny: Float, off: Float, out: MutableList<Int>) {
        for (s in 0 until 15) {
            val t = 0.15f + 0.7f * s / 14f
            val px = (ax + (bx - ax) * t + nx * off).roundToInt(); val py = (ay + (by - ay) * t + ny * off).roundToInt()
            if (px in 0 until w && py in 0 until h) out.add(argb[py * w + px])
        }
    }

    /** Per-channel median colour. */
    private fun median(v: List<Int>): Int? {
        if (v.size < 5) return null
        fun med(sh: Int): Int { val c = v.map { (it shr sh) and 0xFF }.sorted(); return c[c.size / 2] }
        return (0xFF shl 24) or (med(16) shl 16) or (med(8) shl 8) or med(0)
    }

    /** Share of points with a consistent luma step across the line. */
    private fun stepScore(argb: IntArray, w: Int, h: Int, ax: Float, ay: Float, bx: Float, by: Float,
                          nx: Float, ny: Float, d: Int = 3, n: Int = 24): Double {
        var c = 0; var pos = 0; var neg = 0
        for (s in 0 until n) {
            val t = 0.1f + 0.8f * (s + 0.5f) / n
            val px = ax + (bx - ax) * t; val py = ay + (by - ay) * t
            var best = 0
            var ok = false
            for (sh in -1..1) {
                val ix = (px - nx * (d - sh)).roundToInt(); val iy = (py - ny * (d - sh)).roundToInt()
                val ox = (px + nx * (d + sh)).roundToInt(); val oy = (py + ny * (d + sh)).roundToInt()
                if (ix !in 0 until w || iy !in 0 until h || ox !in 0 until w || oy !in 0 until h) continue
                ok = true
                val diff = luma(argb[iy * w + ix]) - luma(argb[oy * w + ox])
                if (abs(diff) > abs(best)) best = diff
            }
            if (!ok) continue
            c++
            if (best >= STEP) pos++ else if (best <= -STEP) neg++
        }
        return if (c == 0) 0.0 else max(pos, neg).toDouble() / c
    }
}
