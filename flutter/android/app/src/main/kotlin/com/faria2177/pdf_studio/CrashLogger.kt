package com.faria2177.pdf_studio

import android.content.Context
import android.os.Build
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Writes Android-side crashes to files/crash_log.txt (the same file the Dart
 * side keeps), then lets the system handle the crash as usual.
 */
object CrashLogger {
    @Volatile private var installed = false

    fun install(context: Context) {
        if (installed) return
        installed = true
        val app = context.applicationContext
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            try {
                val sw = StringWriter()
                error.printStackTrace(PrintWriter(sw))
                val trace = sw.toString().lines().take(20).joinToString("\n")
                val version = try {
                    app.packageManager.getPackageInfo(app.packageName, 0).versionName
                } catch (_: Exception) {
                    ""
                }
                val time = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", Locale.US).format(Date())
                File(app.filesDir, "crash_log.txt").appendText(
                    "\n=== $time · CamStudio $version · Android ${Build.VERSION.RELEASE} (${Build.MANUFACTURER} ${Build.MODEL}) · android crash in ${thread.name}\n$trace\n"
                )
            } catch (_: Throwable) {
            }
            previous?.uncaughtException(thread, error)
        }
    }
}
