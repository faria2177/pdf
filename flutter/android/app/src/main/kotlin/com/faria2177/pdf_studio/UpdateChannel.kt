package com.faria2177.pdf_studio

import android.Manifest
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobScheduler
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * App updates from GitHub Releases: which build is installed, the phone's CPU
 * type (arm64 / arm32 APK), "install unknown apps" permission, opening the
 * downloaded APK in the system installer, notifications, and the background
 * check that runs while the app is closed ([UpdateCheckJob]).
 */
class UpdateChannel(private val activity: Activity, messenger: BinaryMessenger) {
    init {
        MethodChannel(messenger, "pdf_studio/update").setMethodCallHandler { call, result ->
            when (call.method) {
                "info" -> result.success(
                    mapOf(
                        "build" to currentBuild(activity),
                        "version" to versionName(activity),
                        "abis" to Build.SUPPORTED_ABIS.toList(),
                    )
                )
                "canInstall" -> result.success(
                    Build.VERSION.SDK_INT < 26 || activity.packageManager.canRequestPackageInstalls()
                )
                "openInstallSettings" -> {
                    try {
                        activity.startActivity(
                            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${activity.packageName}"))
                        )
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "install" -> {
                    val path = call.argument<String>("path")
                    result.success(path != null && install(File(path)))
                }
                "notify" -> {
                    notify(activity, call.argument<String>("title") ?: "", call.argument<String>("text") ?: "")
                    result.success(true)
                }
                "askNotificationPermission" -> {
                    if (Build.VERSION.SDK_INT >= 33 &&
                        activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                    ) {
                        activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7301)
                    }
                    result.success(true)
                }
                "schedule" -> {
                    schedule(activity, call.argument<Boolean>("on") ?: true)
                    result.success(true)
                }
                "markNotified" -> {
                    prefs(activity).edit().putInt(KEY_NOTIFIED, call.argument<Int>("build") ?: 0).apply()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun install(apk: File): Boolean = try {
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.files", apk)
        activity.startActivity(Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        })
        true
    } catch (e: Exception) {
        false
    }

    companion object {
        const val REPO_API = "https://api.github.com/repos/faria2177/pdf/releases?per_page=15"
        private const val CHANNEL_ID = "updates"
        private const val JOB_ID = 7302
        private const val KEY_NOTIFIED = "notified_build"

        fun prefs(c: Context) = c.getSharedPreferences("camstudio_update", Context.MODE_PRIVATE)

        /** The CI run number this APK was built from (versionCode = ABI * 1000 + run). */
        fun currentBuild(c: Context): Int {
            val info = c.packageManager.getPackageInfo(c.packageName, 0)
            val code = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else {
                @Suppress("DEPRECATION")
                info.versionCode.toLong()
            }
            return (code % 1000).toInt()
        }

        fun versionName(c: Context): String =
            c.packageManager.getPackageInfo(c.packageName, 0).versionName ?: ""

        fun alreadyNotified(c: Context, build: Int) = prefs(c).getInt(KEY_NOTIFIED, 0) >= build

        fun markNotified(c: Context, build: Int) = prefs(c).edit().putInt(KEY_NOTIFIED, build).apply()

        fun notify(c: Context, title: String, text: String, id: Int = JOB_ID, shortcut: String = "update") {
            if (Build.VERSION.SDK_INT >= 33 &&
                c.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
            ) return
            val nm = c.getSystemService(NotificationManager::class.java) ?: return
            if (Build.VERSION.SDK_INT >= 26) {
                nm.createNotificationChannel(
                    NotificationChannel(CHANNEL_ID, "Updates and reminders", NotificationManager.IMPORTANCE_DEFAULT).apply {
                        description = "New CamStudio versions and document expiry reminders"
                    }
                )
            }
            // Tapping opens the app straight into the update sheet (same path as launcher shortcuts).
            val open = Intent(c, MainActivity::class.java).apply {
                action = "com.faria2177.pdf_studio.shortcut.$shortcut"
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pi = PendingIntent.getActivity(c, id, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            val b = if (Build.VERSION.SDK_INT >= 26) android.app.Notification.Builder(c, CHANNEL_ID) else {
                @Suppress("DEPRECATION")
                android.app.Notification.Builder(c)
            }
            val n = b.setSmallIcon(android.R.drawable.stat_sys_download_done)
                .setContentTitle(title)
                .setContentText(text)
                .setStyle(android.app.Notification.BigTextStyle().bigText(text))
                .setContentIntent(pi)
                .setAutoCancel(true)
                .build()
            nm.notify(id, n)
        }

        /** Runs [UpdateCheckJob] about twice a day while the app is closed. */
        fun schedule(c: Context, on: Boolean) {
            val js = c.getSystemService(JobScheduler::class.java) ?: return
            if (!on) {
                js.cancel(JOB_ID)
                return
            }
            if (js.getPendingJob(JOB_ID) != null) return
            js.schedule(
                JobInfo.Builder(JOB_ID, ComponentName(c, UpdateCheckJob::class.java))
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                    .setPeriodic(12 * 60 * 60 * 1000L)
                    .setPersisted(true)
                    .build()
            )
        }
    }
}
