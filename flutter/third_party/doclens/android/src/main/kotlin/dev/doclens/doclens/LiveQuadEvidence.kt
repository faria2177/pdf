package dev.doclens.doclens

import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Last check before a live outline is shown: is there really an object edge
 * under each side of the box?
 *
 * With no document in view (carpet, an arm, a sofa) the detectors can still
 * assemble four lines out of texture and the green box appeared over nothing.
 * A real page or card has, along each side, a *consistent* step in brightness
 * (paper brighter than the table, or the other way round). Texture gives
 * steps too, but with random direction from point to point. A side running
 * off the camera frame (a page photographed from close up) counts as
 * supported.
 */
internal object LiveQuadEvidence {
    private const val STEP = 12            // luma step that counts as an edge
    private const val SOFT_STEP = 6        // white page on white pages: faint edges
    private const val PAPER = 0.70         // share of bright "paper" pixels inside
    private const val SAMPLES = 24         // points per side
    private const val STRONG = 0.60        // share of points with the same step
    private const val WEAK = 0.50

    fun supported(q: Quad, luma: ByteArray, width: Int, height: Int): Boolean {
        if (width < 16 || height < 16 || luma.size < width * height) return true
        val xs = floatArrayOf(q.topLeft.x, q.topRight.x, q.bottomRight.x, q.bottomLeft.x)
        val ys = floatArrayOf(q.topLeft.y, q.topRight.y, q.bottomRight.y, q.bottomLeft.y)
        for (i in 0..3) { xs[i] *= width; ys[i] *= height }
        val cx = xs.average(); val cy = ys.average()
        var strong = 0
        var weak = 0
        var softStrong = 0
        var offFrameSides = 0
        for (i in 0..3) {
            val j = (i + 1) % 4
            val dx = xs[j] - xs[i]; val dy = ys[j] - ys[i]
            val len = hypot(dx, dy)
            if (len < 10f) return false
            var nx = -dy / len; var ny = dx / len
            val mx = (xs[i] + xs[j]) / 2; val my = (ys[i] + ys[j]) / 2
            if ((cx - mx) * nx + (cy - my) * ny < 0) { nx = -nx; ny = -ny }
            if (onBorder(xs[i], ys[i], xs[j], ys[j], width, height)) {
                // A page running off the frame: this side can't be seen.
                offFrameSides++
                continue
            }
            // The smoothed outline may sit a few pixels off the true edge.
            var best = 0.0
            var soft = 0.0
            for (shift in intArrayOf(-3, 0, 3)) {
                best = max(best, sideScore(luma, width, height, xs[i], ys[i], dx, dy, nx, ny, shift))
                soft = max(soft, sideScore(luma, width, height, xs[i], ys[i], dx, dy, nx, ny, shift, step = SOFT_STEP))
            }
            if (best >= STRONG) strong++ else if (best >= WEAK) weak++
            if (soft >= STRONG) softStrong++
        }
        // A box hugging the whole frame (or most of it) says nothing about a
        // document.
        if (offFrameSides > 2) return false
        val visible = 4 - offFrameSides
        // Every visible side backed: three clear ones, or two clear ones plus
        // a partly hidden one (a hand or glare over it).
        if (strong >= 2 && strong + weak == visible && strong >= (if (visible == 4) 3 else 2)) return true
        // A white page lying on other white pages or paper has faint edges on
        // some sides. Accept it when at least two sides are (faintly) real
        // and the inside really is paper — bright and mostly uniform — which
        // carpet, clothes or a table never are.
        return softStrong >= 2 && paperShare(xs, ys, luma, width, height) >= PAPER
    }

    /** Share of the box's inside (10 % inset) that is as bright as paper. */
    private fun paperShare(xs: FloatArray, ys: FloatArray, luma: ByteArray, w: Int, h: Int): Double {
        val hist = IntArray(256)
        var n = 0
        var y = 0
        while (y < h) {
            var x = 0
            while (x < w) { hist[luma[y * w + x].toInt() and 0xFF]++; n++; x += 4 }
            y += 4
        }
        var acc = 0
        var p95 = 255
        for (v in 0..255) { acc += hist[v]; if (acc >= n * 0.95) { p95 = v; break } }
        val threshold = max(90.0, 0.72 * p95)
        var bright = 0
        var total = 0
        for (a in 0 until 24) {
            val u = 0.1f + 0.8f * a / 23
            val tx = xs[0] + (xs[1] - xs[0]) * u; val ty = ys[0] + (ys[1] - ys[0]) * u
            val bx = xs[3] + (xs[2] - xs[3]) * u; val by = ys[3] + (ys[2] - ys[3]) * u
            for (b in 0 until 24) {
                val v = 0.1f + 0.8f * b / 23
                val px = (tx + (bx - tx) * v).toInt().coerceIn(0, w - 1)
                val py = (ty + (by - ty) * v).toInt().coerceIn(0, h - 1)
                total++
                if ((luma[py * w + px].toInt() and 0xFF) >= threshold) bright++
            }
        }
        return if (total == 0) 0.0 else bright.toDouble() / total
    }

    /**
     * Edge support (0..1) of the line a→b in pixel coordinates, with the
     * inside toward (cx, cy).
     */
    fun lineScore(luma: ByteArray, w: Int, h: Int, ax: Float, ay: Float, bx: Float, by: Float,
                  cx: Float, cy: Float): Double {
        val dx = bx - ax; val dy = by - ay
        val len = hypot(dx, dy)
        if (len < 10f) return 0.0
        var nx = -dy / len; var ny = dx / len
        val mx = (ax + bx) / 2; val my = (ay + by) / 2
        if ((cx - mx) * nx + (cy - my) * ny < 0) { nx = -nx; ny = -ny }
        var best = 0.0
        for (shift in intArrayOf(-3, 0, 3)) {
            best = max(best, sideScore(luma, w, h, ax, ay, dx, dy, nx, ny, shift))
        }
        return best
    }

    /** Both ends of the side within ~2.5 % of the same frame edge. */
    internal fun onBorder(ax: Float, ay: Float, bx: Float, by: Float, w: Int, h: Int): Boolean {
        val mx = w * 0.025f; val my = h * 0.025f
        return (ax < mx && bx < mx) || (ax > w - mx && bx > w - mx) ||
            (ay < my && by < my) || (ay > h - my && by > h - my)
    }

    private fun sideScore(
        luma: ByteArray, w: Int, h: Int, ax: Float, ay: Float, dx: Float, dy: Float,
        nx: Float, ny: Float, shift: Int, t0: Float = 0.1f, t1: Float = 0.9f, step: Int = STEP,
    ): Double {
        var pos = 0; var neg = 0; var total = 0; var offFrame = 0
        for (k in 0 until SAMPLES) {
            val t = t0 + (t1 - t0) * k / (SAMPLES - 1)
            val px = ax + dx * t + nx * shift
            val py = ay + dy * t + ny * shift
            val inside = mean(luma, w, h, px, py, nx, ny, 2, 6)
            val outside = mean(luma, w, h, px, py, -nx, -ny, 2, 6)
            if (outside < 0) { offFrame++; continue }
            if (inside < 0) continue
            total++
            val diff = inside - outside
            if (diff >= step) pos++ else if (diff <= -step) neg++
        }
        if (offFrame > SAMPLES / 2) return 1.0
        if (total < SAMPLES / 3) return 0.0
        return max(pos, neg).toDouble() / total
    }

    /**
     * Edge support of each side over the part [t0]..[t1] of its length
     * (0 = its first corner). Sides: 0 top (TL→TR), 1 right, 2 bottom, 3 left.
     */
    fun sideScores(q: Quad, luma: ByteArray, width: Int, height: Int,
                   t0: Float, t1: Float): DoubleArray {
        val out = DoubleArray(4) { 1.0 }
        if (width < 16 || height < 16 || luma.size < width * height) return out
        val xs = floatArrayOf(q.topLeft.x, q.topRight.x, q.bottomRight.x, q.bottomLeft.x)
        val ys = floatArrayOf(q.topLeft.y, q.topRight.y, q.bottomRight.y, q.bottomLeft.y)
        for (i in 0..3) { xs[i] *= width; ys[i] *= height }
        val cx = xs.average(); val cy = ys.average()
        for (i in 0..3) {
            val j = (i + 1) % 4
            val dx = xs[j] - xs[i]; val dy = ys[j] - ys[i]
            val len = hypot(dx, dy)
            if (len < 10f) { out[i] = 0.0; continue }
            var nx = -dy / len; var ny = dx / len
            val mx = (xs[i] + xs[j]) / 2; val my = (ys[i] + ys[j]) / 2
            if ((cx - mx) * nx + (cy - my) * ny < 0) { nx = -nx; ny = -ny }
            var best = 0.0
            for (shift in intArrayOf(-3, 0, 3)) {
                best = max(best, sideScore(luma, width, height, xs[i], ys[i], dx, dy, nx, ny, shift, t0, t1))
            }
            out[i] = best
        }
        return out
    }

    /**
     * How well each corner is backed by real edges: the weaker of its two
     * sides, measured only on the third of each side nearest the corner.
     */
    fun cornerScores(q: Quad, luma: ByteArray, width: Int, height: Int): DoubleArray {
        val starts = sideScores(q, luma, width, height, 0.04f, 0.34f)
        val ends = sideScores(q, luma, width, height, 0.66f, 0.96f)
        // Corner i starts side i and ends side i-1.
        return DoubleArray(4) { i -> minOf(starts[i], ends[(i + 3) % 4]) }
    }

    /** Mean luma along the normal from [from] to [to] px; -1 if off frame. */
    private fun mean(
        luma: ByteArray, w: Int, h: Int, px: Float, py: Float,
        nx: Float, ny: Float, from: Int, to: Int,
    ): Double {
        var sum = 0; var n = 0
        for (d in from..to) {
            val x = (px + nx * d).roundToInt()
            val y = (py + ny * d).roundToInt()
            if (x < 0 || y < 0 || x >= w || y >= h) return -1.0
            sum += luma[y * w + x].toInt() and 0xFF
            n++
        }
        return sum.toDouble() / n
    }
}
