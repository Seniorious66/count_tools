package com.seniorious66.counttools

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.util.Base64
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Schedules and executes the weekly Tuesday early-morning (02:00-05:00)
 * LAN-only WebDAV archive job for original live-event posters.
 *
 * Uses Android's built-in JobScheduler with NETWORK_TYPE_UNMETERED (Wi-Fi only)
 * so zero extra dependencies are required and non-home networks exit quietly
 * after a 3-second LAN probe.
 */
object PosterArchiveScheduler {
    const val JOB_ID = 17001
    const val PREFS_NAME = "FlutterSharedPreferences"
    const val CONFIG_KEY = "flutter.cheki_nas_archive_config"
    const val STATUS_KEY = "flutter.cheki_nas_archive_status"

    fun computeNextTuesdayWindowMillis(nowMillis: Long = System.currentTimeMillis()): Pair<Long, Long> {
        val cal = Calendar.getInstance()
        cal.timeInMillis = nowMillis
        cal.set(Calendar.SECOND, 0)
        cal.set(Calendar.MILLISECOND, 0)

        // Move to Tuesday 02:00 local time.
        val todayDow = cal.get(Calendar.DAY_OF_WEEK)
        var daysUntilTuesday = (Calendar.TUESDAY - todayDow + 7) % 7
        cal.set(Calendar.HOUR_OF_DAY, 2)
        cal.set(Calendar.MINUTE, 0)
        if (daysUntilTuesday == 0 && cal.timeInMillis <= nowMillis + 60_000L) {
            daysUntilTuesday = 7
        }
        cal.add(Calendar.DAY_OF_YEAR, daysUntilTuesday)

        val minLatency = (cal.timeInMillis - nowMillis).coerceAtLeast(60_000L)
        val deadline = minLatency + 3L * 60L * 60L * 1000L // 02:00 - 05:00 window
        return Pair(minLatency, deadline)
    }

    fun scheduleNextTuesday(context: Context): String {
        val scheduler = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler
        val (minLatency, deadline) = computeNextTuesdayWindowMillis()
        val job = JobInfo.Builder(
            JOB_ID,
            ComponentName(context, PosterArchiveJobService::class.java),
        )
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_UNMETERED)
            .setMinimumLatency(minLatency)
            .setOverrideDeadline(deadline)
            .setPersisted(true)
            .build()
        scheduler.schedule(job)
        val nextAt = Date(System.currentTimeMillis() + minLatency)
        return isoLocal(nextAt)
    }

    fun cancel(context: Context) {
        val scheduler = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler
        scheduler.cancel(JOB_ID)
    }

    internal fun isoLocal(date: Date = Date()): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", Locale.US)
        fmt.timeZone = TimeZone.getDefault()
        return fmt.format(date)
    }
}

class PosterArchiveJobService : JobService() {
    @Volatile
    private var cancelled = false

    override fun onStartJob(params: JobParameters): Boolean {
        cancelled = false
        Thread {
            try {
                runArchivePass(applicationContext)
            } catch (_: Throwable) {
                // Never crash background job scheduler.
            } finally {
                // Always reschedule for the following Tuesday early morning if enabled.
                try {
                    val prefs = applicationContext.getSharedPreferences(
                        PosterArchiveScheduler.PREFS_NAME,
                        Context.MODE_PRIVATE,
                    )
                    val raw = prefs.getString(PosterArchiveScheduler.CONFIG_KEY, null)
                    if (!raw.isNullOrBlank()) {
                        val cfg = JSONObject(raw)
                        if (cfg.optBoolean("enabled", false) &&
                            cfg.optBoolean("weeklyTuesdayEnabled", true)
                        ) {
                            PosterArchiveScheduler.scheduleNextTuesday(applicationContext)
                        }
                    }
                } catch (_: Throwable) {
                }
                jobFinished(params, false)
            }
        }.start()
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        cancelled = true
        return false
    }

    private fun runArchivePass(context: Context) {
        val prefs = context.getSharedPreferences(
            PosterArchiveScheduler.PREFS_NAME,
            Context.MODE_PRIVATE,
        )
        val raw = prefs.getString(PosterArchiveScheduler.CONFIG_KEY, null) ?: return
        val cfg = JSONObject(raw)
        if (!cfg.optBoolean("enabled", false)) return

        val baseUrl = cfg.optString("baseUrl", "").trim().trimEnd('/')
        val username = cfg.optString("username", "").trim()
        val password = cfg.optString("password", "")
        val retention = cfg.optString("retentionPolicy", "days_14")
        if (baseUrl.isEmpty() || username.isEmpty() || password.isEmpty()) return

        val authHeader = "Basic " + Base64.encodeToString(
            "$username:$password".toByteArray(Charsets.UTF_8),
            Base64.NO_WRAP,
        )

        // Fast 3-second LAN probe: silently exit if not on home Wi-Fi.
        if (!probeWebDav(baseUrl, authHeader)) {
            saveStatus(prefs, "周二凌晨未检测到家庭局域网 NAS，已静默跳过")
            return
        }

        val flutterDir = context.getDir("flutter", Context.MODE_PRIVATE)
        val dbFile = File(flutterDir, "user_database.db")
        if (!dbFile.exists()) return

        var uploaded = 0
        var pruned = 0
        var failed = 0
        val createdDirs = HashSet<String>()

        val db = SQLiteDatabase.openDatabase(
            dbFile.absolutePath,
            null,
            SQLiteDatabase.OPEN_READWRITE,
        )
        try {
            db.rawQuery("PRAGMA busy_timeout=5000", null).close()

            // 1. Upload unarchived local original posters
            val cursor = db.rawQuery(
                "SELECT id, occurred_on, poster_original_path FROM cheki_live_events " +
                    "WHERE poster_original_path IS NOT NULL AND poster_archived_at IS NULL",
                null,
            )
            val toUpload = ArrayList<Triple<String, String?, String>>()
            cursor.use { c ->
                while (c.moveToNext()) {
                    toUpload.add(Triple(c.getString(0), c.getString(1), c.getString(2)))
                }
            }

            for ((eventId, occurredOn, relPath) in toUpload) {
                if (cancelled) break
                if (relPath.contains("..") || relPath.startsWith("/") || relPath.contains("\\")) {
                    continue
                }
                val file = File(flutterDir, relPath)
                if (!file.exists() || !file.isFile) continue
                val year = extractYear(occurredOn)
                val safeId = eventId.replace(Regex("[^A-Za-z0-9_\\-]"), "_")
                val remoteRel = "/$year/$safeId.jpg"
                if (createdDirs.add(year)) {
                    ensureMkcol("$baseUrl/$year", authHeader)
                }
                if (putFile("$baseUrl$remoteRel", authHeader, file)) {
                    val nowStamp = PosterArchiveScheduler.isoLocal()
                    db.execSQL(
                        "UPDATE cheki_live_events SET poster_remote_ref=?, poster_archived_at=?, updated_at=? WHERE id=?",
                        arrayOf(remoteRel, nowStamp, nowStamp, eventId),
                    )
                    uploaded++
                } else {
                    failed++
                }
            }

            // 2. Clean expired local originals ONLY when already archived
            val keepDays = when (retention) {
                "immediate" -> 0
                "days_14" -> 14
                "days_30" -> 30
                else -> null // keep_forever
            }
            if (keepDays != null && !cancelled) {
                val cutoffMs = System.currentTimeMillis() - keepDays.toLong() * 86_400_000L
                val c2 = db.rawQuery(
                    "SELECT id, poster_original_path, updated_at FROM cheki_live_events " +
                        "WHERE poster_original_path IS NOT NULL AND poster_archived_at IS NOT NULL",
                    null,
                )
                val candidates = ArrayList<Triple<String, String, String?>>()
                c2.use { c ->
                    while (c.moveToNext()) {
                        candidates.add(Triple(c.getString(0), c.getString(1), c.getString(2)))
                    }
                }
                for ((eventId, relPath, _) in candidates) {
                    if (relPath.contains("..") || relPath.startsWith("/") || relPath.contains("\\")) {
                        continue
                    }
                    val file = File(flutterDir, relPath)
                    val shouldDelete = keepDays == 0 || !file.exists() || file.lastModified() <= cutoffMs
                    if (shouldDelete) {
                        if (file.exists()) file.delete()
                        db.execSQL(
                            "UPDATE cheki_live_events SET poster_original_path=NULL WHERE id=?",
                            arrayOf(eventId),
                        )
                        pruned++
                    }
                }
            }
        } finally {
            db.close()
        }

        val summary = "周二局域网归档完成：上传 $uploaded 张，释放本地 $pruned 张" +
            if (failed > 0) "，失败 $failed 张" else ""
        saveStatus(prefs, summary)
    }

    private fun extractYear(occurredOn: String?): String {
        if (!occurredOn.isNullOrBlank() && occurredOn.length >= 4) {
            val prefix = occurredOn.substring(0, 4)
            if (prefix.all { it.isDigit() }) return prefix
        }
        return Calendar.getInstance().get(Calendar.YEAR).toString()
    }

    private fun probeWebDav(baseUrl: String, authHeader: String): Boolean {
        return try {
            val conn = (URL("$baseUrl/").openConnection() as HttpURLConnection).apply {
                requestMethod = "PROPFIND"
                connectTimeout = 3000
                readTimeout = 3000
                setRequestProperty("Authorization", authHeader)
                setRequestProperty("Depth", "0")
            }
            try {
                val code = conn.responseCode
                code in 200..299 || code == 207
            } finally {
                conn.disconnect()
            }
        } catch (_: Throwable) {
            false
        }
    }

    private fun ensureMkcol(dirUrl: String, authHeader: String) {
        try {
            val conn = (URL(dirUrl).openConnection() as HttpURLConnection).apply {
                requestMethod = "MKCOL"
                connectTimeout = 5000
                readTimeout = 5000
                setRequestProperty("Authorization", authHeader)
            }
            try {
                conn.responseCode
            } finally {
                conn.disconnect()
            }
        } catch (_: Throwable) {
        }
    }

    private fun putFile(urlStr: String, authHeader: String, file: File): Boolean {
        return try {
            val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                requestMethod = "PUT"
                doOutput = true
                connectTimeout = 10_000
                readTimeout = 30_000
                setRequestProperty("Authorization", authHeader)
                setRequestProperty("Content-Type", "image/jpeg")
                setFixedLengthStreamingMode(file.length())
            }
            try {
                file.inputStream().use { input ->
                    conn.outputStream.use { output -> input.copyTo(output) }
                }
                conn.responseCode in 200..299
            } finally {
                conn.disconnect()
            }
        } catch (_: Throwable) {
            false
        }
    }

    private fun saveStatus(prefs: android.content.SharedPreferences, message: String) {
        val status = JSONObject()
            .put("lastRunAt", PosterArchiveScheduler.isoLocal())
            .put("lastMessage", message)
            .toString()
        prefs.edit().putString(PosterArchiveScheduler.STATUS_KEY, status).apply()
    }
}
