package stream.cross.paisho

import android.Manifest
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.SystemClock
import android.provider.MediaStore
import android.provider.Settings
import java.net.HttpURLConnection
import java.net.URL
import java.security.SecureRandom
import java.security.cert.X509Certificate
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.X509TrustManager

/**
 * Sends each new screenshot to every peer's port whose site asks for them:
 * its web app manifest has `"paisho_screenshots": true` beside a
 * `share_target` that takes files. The screenshot goes to that share target
 * as a share would, with the words "New screenshot on <this device's name>".
 *
 * Android runs [ScreenshotJob] a moment after a picture is saved, whether or
 * not Pai Sho is open, once a network is up. The job starts pai-sho if it
 * isn't running, sends every screenshot saved since the last one it sent,
 * and asks to be run again at the next picture. Android forgets such a job
 * when the device restarts, so Pai Sho asks again when the device starts,
 * when Pai Sho is updated, and when it opens.
 */
object Screenshots {
    private const val JOB = 1
    private const val PREFS = "screenshots"

    /**
     * The id of the last screenshot sent, or of the newest picture when Pai
     * Sho first could see them, so the screenshots from before aren't sent.
     */
    private const val SENT = "sent"
    private const val PEERS_MS = 60_000L
    private const val TIMEOUT_MS = 10_000

    /** A share waits longer for its answer: a board slow to answer may still file it, and a second try would file it twice. */
    private const val POST_MS = 60_000

    /**
     * Ask Android to run the job at the next picture saved. `again` is the
     * job's own ask as it finishes; any other leaves a job already waiting,
     * or running, as it is.
     */
    fun watch(context: Context, again: Boolean = false) {
        start(context)
        val jobs = context.getSystemService(JobScheduler::class.java)
        if (!again && jobs.getPendingJob(JOB) != null) return
        val images = JobInfo.TriggerContentUri(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, JobInfo.TriggerContentUri.FLAG_NOTIFY_FOR_DESCENDANTS)
        jobs.schedule(
            JobInfo.Builder(JOB, ComponentName(context, ScreenshotJob::class.java))
                .addTriggerContentUri(images)
                .setTriggerContentUpdateDelay(1000)
                .setTriggerContentMaxDelay(5000)
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .build(),
        )
    }

    /**
     * Send the screenshots saved since the last one sent, oldest first. One
     * that fails to reach every site asking for it stays unsent, with those
     * after it, and goes with the next screenshot.
     */
    fun send(context: Context) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (!start(context)) return
        val shots = since(context, prefs.getLong(SENT, Long.MAX_VALUE))
        if (shots.isEmpty()) return
        Paisho.start(context)
        val targets = targets(context) ?: run {
            ProbeService.note("screenshots: no peer online")
            return
        }
        val words = "New screenshot on ${deviceName(context)}"
        for (shot in shots) {
            val data = context.contentResolver.openInputStream(shot.uri)?.use { it.readBytes() } ?: continue
            val failed = targets.filterNot { post(it, shot, data, words) }
            ProbeService.note("screenshot ${shot.name}: sent to ${targets.size - failed.size} of ${targets.size}")
            if (failed.isNotEmpty()) return
            prefs.edit().putLong(SENT, shot.id).apply()
        }
    }

    /**
     * Whether Pai Sho has a place to start from: the first time it can see
     * the pictures (once the user allows photo access), it starts from the
     * newest.
     */
    private fun start(context: Context): Boolean {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (prefs.contains(SENT)) return true
        if (context.checkSelfPermission(Manifest.permission.READ_MEDIA_IMAGES) != PackageManager.PERMISSION_GRANTED) return false
        prefs.edit().putLong(SENT, newest(context)).apply()
        return false
    }

    private class Shot(val id: Long, val name: String, val type: String) {
        val uri get() = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
    }

    private fun newest(context: Context): Long =
        context.contentResolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, arrayOf(MediaStore.Images.Media._ID), null, null, "${MediaStore.Images.Media._ID} DESC")
            ?.use { if (it.moveToFirst()) it.getLong(0) else 0L } ?: 0L

    private fun since(context: Context, sent: Long): List<Shot> {
        val columns = arrayOf(MediaStore.Images.Media._ID, MediaStore.Images.Media.DISPLAY_NAME, MediaStore.Images.Media.MIME_TYPE)
        val where = "${MediaStore.Images.Media._ID} > ? AND ${MediaStore.Images.Media.RELATIVE_PATH} LIKE ?"
        val shots = mutableListOf<Shot>()
        context.contentResolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, columns, where, arrayOf(sent.toString(), "%Screenshots%"), "${MediaStore.Images.Media._ID} ASC")?.use {
            while (it.moveToNext()) shots += Shot(it.getLong(0), it.getString(1) ?: "screenshot.png", it.getString(2) ?: "image/png")
        }
        return shots
    }

    /**
     * The share targets that ask for screenshots, on every port of every
     * peer online. Null when no peer comes online within a minute, as when
     * pai-sho has only just started.
     */
    private fun targets(context: Context): List<ShareTarget>? {
        val daemon = Daemon(Paisho.socket(context))
        val end = SystemClock.elapsedRealtime() + PEERS_MS
        while (true) {
            val peers = try { daemon.list() } catch (e: DaemonError) { emptyList() }
            val addresses = peers.filter { it.online }.flatMap { p -> p.ports.mapNotNull { p.address(it) } }
            if (addresses.isNotEmpty()) return addresses.mapNotNull { shareTarget(it) }.filter { it.screenshots }
            if (SystemClock.elapsedRealtime() > end) return null
            Thread.sleep(1000)
        }
    }

    /** A port's page, the manifest it links to, and its share target, over http first, then https, as a port's page opens. */
    private fun shareTarget(address: String): ShareTarget? {
        for (scheme in listOf("http", "https")) {
            val page = URL("$scheme://$address/")
            val html = runCatching { get(page) }.getOrNull() ?: continue
            val manifest = ShareTarget.manifestUrl(html, page) ?: continue
            return runCatching { get(manifest) }.getOrNull()?.let { ShareTarget.from(it, manifest) }
        }
        return null
    }

    private fun get(url: URL): String {
        val c = open(url)
        try {
            if (c.responseCode !in 200..299) throw java.io.IOException("${c.responseCode}")
            return c.inputStream.use { it.readBytes().decodeToString() }
        } finally {
            c.disconnect()
        }
    }

    private fun post(target: ShareTarget, shot: Shot, data: ByteArray, words: String): Boolean {
        val (body, type) = target.form(shot.name, shot.type, data, words)
        return runCatching {
            val c = open(target.action, POST_MS)
            try {
                c.requestMethod = "POST"
                c.doOutput = true
                c.setRequestProperty("Content-Type", type)
                c.setFixedLengthStreamingMode(body.size)
                c.outputStream.use { it.write(body) }
                c.responseCode in 200..299
            } finally {
                c.disconnect()
            }
        }.getOrDefault(false)
    }

    /**
     * A connection that accepts any certificate from 127.0.0.1 alone: that
     * address is the local end of pai-sho's encrypted link to a known peer
     * key, so a certificate's name adds nothing there. Anywhere else, a
     * certificate is checked as usual.
     */
    private fun open(url: URL, readMs: Int = TIMEOUT_MS): HttpURLConnection {
        val c = url.openConnection() as HttpURLConnection
        c.connectTimeout = TIMEOUT_MS
        c.readTimeout = readMs
        if (c is HttpsURLConnection && url.host == "127.0.0.1") {
            c.sslSocketFactory = loopback
            c.setHostnameVerifier { _, _ -> true }
        }
        return c
    }

    private val loopback: SSLSocketFactory by lazy {
        val any = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) {}
            override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) {}
            override fun getAcceptedIssuers(): Array<X509Certificate> = arrayOf()
        }
        SSLContext.getInstance("TLS").apply { init(null, arrayOf(any), SecureRandom()) }.socketFactory
    }

    private fun deviceName(context: Context): String =
        Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)?.takeIf { it.isNotBlank() } ?: Build.MODEL
}

/** Run by Android a moment after a picture is saved (see [Screenshots]). */
class ScreenshotJob : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        Thread {
            try {
                Screenshots.send(this)
            } catch (e: Exception) {
                ProbeService.note("screenshots: $e")
            }
            Screenshots.watch(this, again = true)
            jobFinished(params, false)
        }.start()
        return true
    }

    /** Stopped before it finished, as when the network goes: run it again later. */
    override fun onStopJob(params: JobParameters): Boolean = true
}

/** Watches for screenshots again once the device has started. */
class Started : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED) Screenshots.watch(context)
    }
}
