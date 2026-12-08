package dev.doclens.doclens

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.res.AssetManager
import android.graphics.Bitmap
import java.nio.FloatBuffer
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min

/**
 * AI page corners: DocCornerNet (MobileNetV2 + SimCC head, MIT licence,
 * github.com/mapo80/DocCornerNet-CoordClass), 1.9 MB ONNX in the assets.
 *
 * It looks at the whole picture at 224×224 and says where the four corners of
 * the page are and how sure it is that there is a page at all. It is not
 * fooled by bedsheet stripes or text blocks the way edge finders are, but it
 * is a few pixels coarse — [LivePaperSnap] then puts each side exactly on the
 * paper edge.
 */
internal object DocCornerAi {
    private const val ASSET = "doccorner/doccornernet_224.onnx"
    private const val SIZE = 224
    /** Below this the model thinks there is no page. */
    const val MIN_SCORE = 0.6f

    private val mean = floatArrayOf(0.485f, 0.456f, 0.406f)
    private val std = floatArrayOf(0.229f, 0.224f, 0.225f)

    @Volatile private var assets: AssetManager? = null
    private var env: OrtEnvironment? = null
    private var session: OrtSession? = null
    private var failed = false
    private val input = FloatArray(SIZE * SIZE * 3)

    fun attach(a: AssetManager) {
        assets = a
    }

    @Synchronized
    private fun ensure(): OrtSession? {
        session?.let { return it }
        if (failed) return null
        val a = assets ?: return null
        return try {
            val bytes = a.open(ASSET).use { it.readBytes() }
            val e = OrtEnvironment.getEnvironment()
            val opts = OrtSession.SessionOptions().apply {
                setIntraOpNumThreads(2)
                setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            }
            env = e
            e.createSession(bytes, opts).also { session = it }
        } catch (_: Throwable) {
            failed = true
            null
        }
    }

    /**
     * Live camera frame: [rgba] is in sensor orientation; [rotation] turns it
     * upright (the model was trained on upright photos). The answer is again
     * in sensor-normalized coordinates, TL/TR/BR/BL clockwise.
     */
    fun live(rgba: ByteArray, w: Int, h: Int, rotation: Int): Pair<Quad, Float>? {
        if (rgba.size < w * h * 4) return null
        val deg = ((rotation % 360) + 360) % 360
        // upright normalized (u, v) -> sensor normalized (x, y)
        fun toSensor(u: Float, v: Float): Pair<Float, Float> = when (deg) {
            90 -> Pair(v, 1f - u)
            180 -> Pair(1f - u, 1f - v)
            270 -> Pair(1f - v, u)
            else -> Pair(u, v)
        }
        return run({ u, v, out ->
            val (x, y) = toSensor(u, v)
            sampleRgba(rgba, w, h, x * w - 0.5f, y * h - 0.5f, out)
        }) { u, v -> val (x, y) = toSensor(u, v); PointF(x, y) }
    }

    /** Upright still picture, ARGB pixels. Normalized TL/TR/BR/BL. */
    fun still(px: IntArray, w: Int, h: Int): Pair<Quad, Float>? {
        if (px.size < w * h) return null
        return run({ u, v, out -> sampleArgb(px, w, h, u * w - 0.5f, v * h - 0.5f, out) }) { u, v -> PointF(u, v) }
    }

    @Synchronized
    private fun run(
        sample: (Float, Float, FloatArray) -> Unit,
        back: (Float, Float) -> PointF,
    ): Pair<Quad, Float>? {
        val s = ensure() ?: return null
        val e = env ?: return null
        val rgb = FloatArray(3)
        var i = 0
        for (yy in 0 until SIZE) {
            val v = (yy + 0.5f) / SIZE
            for (xx in 0 until SIZE) {
                val u = (xx + 0.5f) / SIZE
                sample(u, v, rgb)
                input[i++] = (rgb[0] / 255f - mean[0]) / std[0]
                input[i++] = (rgb[1] / 255f - mean[1]) / std[1]
                input[i++] = (rgb[2] / 255f - mean[2]) / std[2]
            }
        }
        return try {
            OnnxTensor.createTensor(e, FloatBuffer.wrap(input), longArrayOf(1, SIZE.toLong(), SIZE.toLong(), 3)).use { t ->
                s.run(mapOf(s.inputNames.first() to t)).use { res ->
                    var coords: FloatArray? = null
                    var logit = 0f
                    for (entry in res) {
                        val value = (entry.value as OnnxTensor).floatBuffer
                        val arr = FloatArray(value.remaining()).also { value.get(it) }
                        if (arr.size == 8) coords = arr else if (arr.size == 1) logit = arr[0]
                    }
                    val c = coords ?: return null
                    val score = (1.0 / (1.0 + exp(-logit.toDouble()))).toFloat()
                    val pts = List(4) { k -> back(c[2 * k].coerceIn(0f, 1f), c[2 * k + 1].coerceIn(0f, 1f)) }
                    val q = QuadOrdering.reorderClockwise(pts)
                    if (!plausible(q)) null else Pair(q, score)
                }
            }
        } catch (_: Throwable) {
            null
        }
    }

    /** Convex and big enough to be a page. */
    private fun plausible(q: Quad): Boolean {
        val p = listOf(q.topLeft, q.topRight, q.bottomRight, q.bottomLeft)
        var sign = 0
        for (i in 0..3) {
            val a = p[i]; val b = p[(i + 1) % 4]; val c = p[(i + 2) % 4]
            val z = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            val sg = if (z > 0) 1 else if (z < 0) -1 else 0
            if (sg == 0) return false
            if (sign == 0) sign = sg else if (sg != sign) return false
        }
        var area = 0f
        for (i in 0..3) { val a = p[i]; val b = p[(i + 1) % 4]; area += a.x * b.y - b.x * a.y }
        return abs(area) / 2 >= 0.06f
    }

    private fun sampleRgba(px: ByteArray, w: Int, h: Int, x: Float, y: Float, out: FloatArray) {
        val x0 = min(max(x.toInt(), 0), w - 1); val y0 = min(max(y.toInt(), 0), h - 1)
        val x1 = min(x0 + 1, w - 1); val y1 = min(y0 + 1, h - 1)
        val fx = (x - x0).coerceIn(0f, 1f); val fy = (y - y0).coerceIn(0f, 1f)
        for (c in 0..2) {
            val a = px[(y0 * w + x0) * 4 + c].toInt() and 0xFF
            val b = px[(y0 * w + x1) * 4 + c].toInt() and 0xFF
            val d = px[(y1 * w + x0) * 4 + c].toInt() and 0xFF
            val e = px[(y1 * w + x1) * 4 + c].toInt() and 0xFF
            out[c] = (a * (1 - fx) + b * fx) * (1 - fy) + (d * (1 - fx) + e * fx) * fy
        }
    }

    private fun sampleArgb(px: IntArray, w: Int, h: Int, x: Float, y: Float, out: FloatArray) {
        val x0 = min(max(x.toInt(), 0), w - 1); val y0 = min(max(y.toInt(), 0), h - 1)
        val x1 = min(x0 + 1, w - 1); val y1 = min(y0 + 1, h - 1)
        val fx = (x - x0).coerceIn(0f, 1f); val fy = (y - y0).coerceIn(0f, 1f)
        val p00 = px[y0 * w + x0]; val p01 = px[y0 * w + x1]
        val p10 = px[y1 * w + x0]; val p11 = px[y1 * w + x1]
        for (c in 0..2) {
            val sh = 16 - 8 * c
            val a = (p00 shr sh) and 0xFF; val b = (p01 shr sh) and 0xFF
            val d = (p10 shr sh) and 0xFF; val e = (p11 shr sh) and 0xFF
            out[c] = (a * (1 - fx) + b * fx) * (1 - fy) + (d * (1 - fx) + e * fx) * fy
        }
    }

    /**
     * Still photo: AI corners, then snapped onto the paper edge. Null when the
     * model is not sure (the classic detector then decides).
     */
    fun stillSnapped(bitmap: Bitmap): Quad? {
        return try {
            val scale = min(1.0, 384.0 / max(bitmap.width, bitmap.height))
            val dw = max(32, (bitmap.width * scale).toInt())
            val dh = max(32, (bitmap.height * scale).toInt())
            val small = Bitmap.createScaledBitmap(bitmap, dw, dh, true)
            val px = IntArray(dw * dh)
            try {
                small.getPixels(px, 0, dw, 0, 0, dw, dh)
            } finally {
                if (small !== bitmap) small.recycle()
            }
            val (q, score) = still(px, dw, dh) ?: return null
            if (score < MIN_SCORE) return null
            val luma = ByteArray(dw * dh)
            for (i in px.indices) {
                val p = px[i]
                luma[i] = ((((p shr 16) and 0xFF) * 77 + ((p shr 8) and 0xFF) * 150 + (p and 0xFF) * 29) shr 8).toByte()
            }
            LivePaperSnap.snap(q, luma, dw, dh)
        } catch (_: Throwable) {
            null
        }
    }
}
