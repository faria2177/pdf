package com.faria2177.pdf_studio

import android.app.job.JobParameters
import android.app.job.JobService
import org.json.JSONArray
import java.net.HttpURLConnection
import java.net.URL

/**
 * Background update check: asks GitHub for the newest "studio-v…-bN" release and,
 * if N is newer than the installed build and not announced yet, posts a notification.
 */
class UpdateCheckJob : JobService() {
    @Volatile private var thread: Thread? = null

    override fun onStartJob(params: JobParameters): Boolean {
        thread = Thread {
            try {
                check()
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
