package dev.doclens.doclens

/**
 * Pulls a side of the live box in to the real page edge.
 *
 * When the page lies on other papers, the detectors often join it with the
 * sheet underneath: one corner runs out onto the other paper and that side
 * crosses printed text instead of following an edge. For every in-frame side
 * with little edge support, the two ends are slid inward along their
 * neighbouring sides (up to 40 %); if some position gives a clearly better,
 * straight, consistent edge, the side moves there.
 */
internal object LiveQuadTighten {
    private const val WEAK = 0.6
    private const val GOOD = 0.75
    private const val GAIN = 0.2

    fun tighten(q: Quad, luma: ByteArray, w: Int, h: Int): Quad {
        if (w < 16 || h < 16 || luma.size < w * h) return q
        val x = floatArrayOf(q.topLeft.x * w, q.topRight.x * w, q.bottomRight.x * w, q.bottomLeft.x * w)
        val y = floatArrayOf(q.topLeft.y * h, q.topRight.y * h, q.bottomRight.y * h, q.bottomLeft.y * h)
        val cx = x.average().toFloat(); val cy = y.average().toFloat()
        var changed = false
        for (i in 0..3) {
            val j = (i + 1) % 4
            val prev = (i + 3) % 4
            val next = (i + 2) % 4
            if (LiveQuadEvidence.onBorder(x[i], y[i], x[j], y[j], w, h)) continue
            val old = LiveQuadEvidence.lineScore(luma, w, h, x[i], y[i], x[j], y[j], cx, cy)
            if (old >= WEAK) continue
            var best = old
            var bt1 = 0f; var bt2 = 0f
            var t1 = 0f
            while (t1 <= 0.4f) {
                var t2 = 0f
                while (t2 <= 0.4f) {
                    if (t1 > 0f || t2 > 0f) {
                        // corner i slides toward corner prev, corner j toward next
                        val ax = x[i] + (x[prev] - x[i]) * t1; val ay = y[i] + (y[prev] - y[i]) * t1
                        val bx = x[j] + (x[next] - x[j]) * t2; val by = y[j] + (y[next] - y[j]) * t2
                        val s = LiveQuadEvidence.lineScore(luma, w, h, ax, ay, bx, by, cx, cy)
                        if (s > best + 1e-9) { best = s; bt1 = t1; bt2 = t2 }
                    }
                    t2 += 0.03f
                }
                t1 += 0.03f
            }
            if (best >= GOOD && best >= old + GAIN) {
                val ax = x[i] + (x[prev] - x[i]) * bt1; val ay = y[i] + (y[prev] - y[i]) * bt1
                val bx = x[j] + (x[next] - x[j]) * bt2; val by = y[j] + (y[next] - y[j]) * bt2
                x[i] = ax; y[i] = ay; x[j] = bx; y[j] = by
                changed = true
            }
        }
        if (!changed) return q
        return Quad(
            PointF(x[0] / w, y[0] / h), PointF(x[1] / w, y[1] / h),
            PointF(x[2] / w, y[2] / h), PointF(x[3] / w, y[3] / h),
        )
    }
}
