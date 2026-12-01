package com.faria2177.pdf_studio

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.nio.FloatBuffer
import java.util.concurrent.Executors

/**
 * LaMa image inpainting ("AI eraser") with ONNX Runtime. The model file is
 * downloaded by the app once; this runs one 512 x 512 tile: RGB bytes plus a
 * mask (1 = fill) in, RGB bytes out.
 */
class LamaChannel(messenger: BinaryMessenger) {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var session: OrtSession? = null
    private var sessionPath: String? = null

    init {
        MethodChannel(messenger, "pdf_studio/lama").setMethodCallHandler { call, result ->
            worker.execute {
                try {
                    val value: Any? = when (call.method) {
                        "inpaint" -> inpaint(
                            call.argument<String>("model")!!,
                            call.argument<ByteArray>("rgb")!!,
                            call.argument<ByteArray>("mask")!!,
                        )
                        "release" -> {
                            session?.close()
                            session = null
                            sessionPath = null
                            true
                        }
                        else -> {
                            main.post { result.notImplemented() }
                            return@execute
                        }
                    }
                    main.post { result.success(value) }
                } catch (e: OutOfMemoryError) {
                    session?.close()
                    session = null
                    main.post { result.error("oom", "Not enough memory for the AI eraser", null) }
                } catch (e: Throwable) {
                    main.post { result.error("failed", e.message ?: e.javaClass.simpleName, null) }
                }
            }
        }
    }

    fun dispose() {
        worker.execute {
            session?.close()
            session = null
        }
        worker.shutdown()
    }

    private fun open(path: String): OrtSession {
        val s = session
        if (s != null && sessionPath == path) return s
        s?.close()
        val env = OrtEnvironment.getEnvironment()
        val opts = OrtSession.SessionOptions().apply {
            // quantised weights are expanded to float once at load time
            addConfigEntry("session.disable_quant_qdq", "1")
            setIntraOpNumThreads(Runtime.getRuntime().availableProcessors().coerceIn(2, 6))
            setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
        }
        return env.createSession(path, opts).also {
            session = it
            sessionPath = path
        }
    }

    private fun inpaint(model: String, rgb: ByteArray, mask: ByteArray): ByteArray {
        val n = 512 * 512
        require(rgb.size == n * 3 && mask.size == n) { "Bad tile size" }
        val s = open(model)
        val env = OrtEnvironment.getEnvironment()
        val img = FloatBuffer.allocate(n * 3)
        for (c in 0 until 3) {
            for (i in 0 until n) img.put((rgb[i * 3 + c].toInt() and 0xFF) / 255f)
        }
        img.rewind()
        val m = FloatBuffer.allocate(n)
        for (i in 0 until n) m.put(if (mask[i].toInt() != 0) 1f else 0f)
        m.rewind()
        val names = s.inputNames.toList()
        val imageName = names.firstOrNull { it.contains("image", true) } ?: names[0]
        val maskName = names.firstOrNull { it.contains("mask", true) } ?: names[1]
        OnnxTensor.createTensor(env, img, longArrayOf(1, 3, 512, 512)).use { ti ->
            OnnxTensor.createTensor(env, m, longArrayOf(1, 1, 512, 512)).use { tm ->
                s.run(mapOf(imageName to ti, maskName to tm)).use { res ->
                    val out = (res[0] as OnnxTensor).floatBuffer
                    // the model gives 0..255 (some exports 0..1)
                    var max = 0f
                    for (i in 0 until n * 3) max = maxOf(max, out.get(i))
                    val k = if (max <= 1.5f) 255f else 1f
                    val bytes = ByteArray(n * 3)
                    for (c in 0 until 3) {
                        for (i in 0 until n) {
                            val v = (out.get(c * n + i) * k).toInt().coerceIn(0, 255)
                            bytes[i * 3 + c] = v.toByte()
                        }
                    }
                    return bytes
                }
            }
        }
    }
}
