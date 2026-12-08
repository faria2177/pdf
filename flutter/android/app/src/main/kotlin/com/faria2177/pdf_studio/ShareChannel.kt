package com.faria2177.pdf_studio

import android.app.Activity
import android.content.ClipData
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors

/**
 * CamStudio's own "Share via" sheet (CamScanner style):
 *  - targets: apps that take the file (label + icon), for the sheet's grid
 *  - send:    hands the files straight to the chosen app
 *  - saveToDevice: "Save to device" — the system file picker (one file: Save as,
 *    several: pick a folder). Only on request from the share sheet; the app's
 *    own Save never writes to phone storage.
 */
class ShareChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val io = Executors.newSingleThreadExecutor()
    private var pendingSend: MethodChannel.Result? = null
    private var pendingSave: Pair<List<File>, MethodChannel.Result>? = null
    private var pendingMime: String = "*/*"

    init {
        MethodChannel(messenger, "pdf_studio/share").setMethodCallHandler { call, result ->
            when (call.method) {
                "targets" -> {
                    val mime = call.argument<String>("mime") ?: "*/*"
                    val multiple = call.argument<Boolean>("multiple") ?: false
                    io.execute {
                        val list = try {
                            targets(mime, multiple)
                        } catch (e: Exception) {
                            emptyList()
                        }
                        activity.runOnUiThread { result.success(list) }
                    }
                }
                "send" -> {
                    val paths = call.argument<List<String>>("paths") ?: emptyList()
                    val mime = call.argument<String>("mime") ?: "*/*"
                    val pkg = call.argument<String>("package")
                    val cls = call.argument<String>("activity")
                    send(paths.map { File(it) }, mime, pkg, cls, result)
                }
                "saveToDevice" -> {
                    val paths = call.argument<List<String>>("paths") ?: emptyList()
                    val mime = call.argument<String>("mime") ?: "*/*"
                    saveToDevice(paths.map { File(it) }, mime, result)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() = io.shutdown()

    private fun sendIntent(mime: String, multiple: Boolean) =
        Intent(if (multiple) Intent.ACTION_SEND_MULTIPLE else Intent.ACTION_SEND).setType(mime)

    private fun targets(mime: String, multiple: Boolean): List<Map<String, Any>> {
        val pm = activity.packageManager
        val infos: List<ResolveInfo> = if (Build.VERSION.SDK_INT >= 33) {
            pm.queryIntentActivities(sendIntent(mime, multiple), PackageManager.ResolveInfoFlags.of(0L))
        } else {
            @Suppress("DEPRECATION")
            pm.queryIntentActivities(sendIntent(mime, multiple), 0)
        }
        val seen = HashSet<String>()
        val out = ArrayList<Map<String, Any>>()
        for (ri in infos) {
            val ai = ri.activityInfo ?: continue
            if (ai.packageName == activity.packageName) continue
            if (!seen.add(ai.packageName + "/" + ai.name)) continue
            val label = try {
                ri.loadLabel(pm)?.toString()
            } catch (_: Exception) {
                null
            } ?: ai.packageName
            val icon = try {
                iconPng(ri.loadIcon(pm))
            } catch (_: Exception) {
                null
            }
            val m = HashMap<String, Any>()
            m["package"] = ai.packageName
            m["activity"] = ai.name
            m["label"] = label
            if (icon != null) m["icon"] = icon
            out.add(m)
        }
        return out
    }

    private fun iconPng(d: android.graphics.drawable.Drawable): ByteArray {
        val size = 112
        val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        d.setBounds(0, 0, size, size)
        d.draw(c)
        val bos = ByteArrayOutputStream()
        bmp.compress(Bitmap.CompressFormat.PNG, 100, bos)
        bmp.recycle()
        return bos.toByteArray()
    }

    private fun uriFor(f: File): Uri = FileProvider.getUriForFile(activity, "${activity.packageName}.files", f)

    private fun send(files: List<File>, mime: String, pkg: String?, cls: String?, result: MethodChannel.Result) {
        if (files.isEmpty()) {
            result.success(false)
            return
        }
        try {
            val uris = ArrayList(files.map { uriFor(it) })
            val multiple = uris.size > 1
            val intent = sendIntent(mime, multiple).apply {
                if (multiple) {
                    putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                } else {
                    putExtra(Intent.EXTRA_STREAM, uris.first())
                }
                putExtra(Intent.EXTRA_SUBJECT, files.first().name)
                val clip = ClipData.newRawUri(files.first().name, uris.first())
                for (u in uris.drop(1)) clip.addItem(ClipData.Item(u))
                clipData = clip
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            if (pkg != null && cls != null) {
                intent.component = ComponentName(pkg, cls)
                pendingSend?.success(true)
                pendingSend = result
                // the result arrives when the user comes back (AppLock: don't lock for this)
                activity.startActivityForResult(intent, REQ_SEND)
            } else {
                activity.startActivity(Intent.createChooser(intent, null).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
                result.success(true)
            }
        } catch (e: Exception) {
            if (pendingSend === result) pendingSend = null
            result.error("send", e.message, null)
        }
    }

    private fun saveToDevice(files: List<File>, mime: String, result: MethodChannel.Result) {
        if (files.isEmpty()) {
            result.success(false)
            return
        }
        pendingSave?.second?.success(false)
        pendingSave = files to result
        pendingMime = mime
        try {
            if (files.size == 1) {
                val i = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = mime
                    putExtra(Intent.EXTRA_TITLE, files.first().name)
                }
                activity.startActivityForResult(i, REQ_SAVE_ONE)
            } else {
                activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), REQ_SAVE_TREE)
            }
        } catch (e: Exception) {
            pendingSave = null
            result.error("save", e.message, null)
        }
    }

    /** Called from MainActivity.onActivityResult. Returns true when handled. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        when (requestCode) {
            REQ_SEND -> {
                pendingSend?.success(true)
                pendingSend = null
                return true
            }
            REQ_SAVE_ONE, REQ_SAVE_TREE -> {
                val (files, result) = pendingSave ?: return true
                pendingSave = null
                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    result.success(false)
                    return true
                }
                io.execute {
                    val ok = try {
                        if (requestCode == REQ_SAVE_ONE) {
                            copyTo(files.first(), uri)
                        } else {
                            val dir = DocumentsContract.buildDocumentUriUsingTree(
                                uri, DocumentsContract.getTreeDocumentId(uri))
                            for (f in files) {
                                val doc = DocumentsContract.createDocument(
                                    activity.contentResolver, dir, mimeOf(f), f.name) ?: continue
                                copyTo(f, doc)
                            }
                        }
                        true
                    } catch (e: Exception) {
                        false
                    }
                    activity.runOnUiThread { result.success(ok) }
                }
                return true
            }
        }
        return false
    }

    private fun copyTo(src: File, uri: Uri) {
        activity.contentResolver.openOutputStream(uri, "wt")?.use { out ->
            src.inputStream().use { it.copyTo(out) }
        } ?: throw IllegalStateException("Can't write")
    }

    private fun mimeOf(f: File): String = when (f.extension.lowercase()) {
        "pdf" -> "application/pdf"
        "jpg", "jpeg" -> "image/jpeg"
        "png" -> "image/png"
        "docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        "xlsx" -> "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        "pptx" -> "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        "txt" -> "text/plain"
        else -> pendingMime
    }

    companion object {
        private const val REQ_SEND = 7301
        private const val REQ_SAVE_ONE = 7302
        private const val REQ_SAVE_TREE = 7303
    }
}
