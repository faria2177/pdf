package com.faria2177.pdf_studio

import android.app.job.JobParameters
import android.app.job.JobService
import android.content.Context
import org.json.JSONArray
import java.net.HttpURLConnection
import java.net.URL
import java.util.Calendar

/**
 * Background job (about twice a day):
 *  - document expiry reminders: 30 days, 7 days, 1 day before and on the day
 *  - update check: the newest "studio-v…-bN" release; if N is newer than the
 *    installed build and not announced yet, posts a notification
 */
class UpdateCheckJob : JobService() {
    @Volatile private var thread: Thread? = null

    override fun onStartJob(params: JobParameters): Boolean {
        thread = Thread {
            try {
                reminders()
            } catch (_: Exception) {
            }
            try {
                val flutter = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                if (flutter.getBoolean("flutter.update_auto", true)) check()
            } catch (_: Exception) {
            }
            jobFinished(params, false)
        }.also { it.start() }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        thread?.interrupt()
        return true
    }

    private fun reminders() {
        val flutter = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val raw = flutter.getString("flutter.expiry_reminders", null) ?: return
        val arr = JSONArray(raw)
        val today = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
        }.timeInMillis
        val seen = getSharedPreferences("camstudio_reminders", Context.MODE_PRIVATE)
        val edit = seen.edit()
        for (i in 0 until arr.length()) {
            val r = arr.getJSONObject(i)
            val parts = r.optString("date").split("-")
            if (parts.size != 3) continue
            val due = Calendar.getInstance().apply {
                clear(); set(parts[0].toInt(), parts[1].toInt() - 1, parts[2].toInt())
            }.timeInMillis
            val days = Math.round((due - today) / 86400000.0).toInt()
            // stages: 30 / 7 / 1 / 0 days left; each announced once
            val stage = when {
                days < -1 -> continue
                days <= 0 -> 0
                days <= 1 -> 1
                days <= 7 -> 7
                days <= 30 -> 30
                else -> continue
            }
            val key = r.optString("path") + "|" + r.optString("date")
            if (seen.getInt(key, 999) <= stage) continue
            val name = r.optString("name").removeSuffix(".pdf")
            val text = when (stage) {
                0 -> "$name expires today."
                1 -> "$name expires tomorrow."
                else -> "$name expires in $days days (${r.optString("date")})."
            }
            UpdateChannel.notify(this, "Document expiring", text, 8000 + (key.hashCode() and 0xfff), "reminders")
            edit.putInt(key, stage)
        }
        edit.apply()
    }

    private fun check() {
        val conn = URL(UpdateChannel.REPO_API).openConnection() as HttpURLConnection
        conn.connectTimeout = 20000
        conn.readTimeout = 20000
        conn.setRequestProperty("Accept", "application/vnd.github+json")
        conn.setRequestProperty("User-Agent", "CamStudio")
        val body = try {
            if (conn.responseCode != 200) return
            conn.inputStream.bufferedReader().use { it.readText() }
        } finally {
            conn.disconnect()
        }
        val arr = JSONArray(body)
        val re = Regex("""^studio-v([0-9.]+)-b(\d+)$""")
        var best = 0
        var bestVer = ""
        for (i in 0 until arr.length()) {
            val r = arr.getJSONObject(i)
            if (r.optBoolean("draft") || r.optBoolean("prerelease")) continue
            val m = re.find(r.optString("tag_name")) ?: continue
            val b = m.groupValues[2].toInt()
            if (b > best) {
                best = b
                bestVer = m.groupValues[1]
            }
        }
        val current = UpdateChannel.currentBuild(this)
        if (best <= current || UpdateChannel.alreadyNotified(this, best)) return
        UpdateChannel.notify(this, "CamStudio $bestVer is available", "Tap to see what's new and update.")
        UpdateChannel.markNotified(this, best)
    }
}
