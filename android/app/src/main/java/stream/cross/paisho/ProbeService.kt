package stream.cross.paisho

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ContentValues
import android.content.Context as AndroidContext
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.provider.MediaStore
import android.util.Log
import org.lsposed.hiddenapibypass.HiddenApiBypass
import org.mozilla.javascript.Context
import org.mozilla.javascript.ContextFactory
import org.mozilla.javascript.Function
import org.mozilla.javascript.NativeJSON
import org.mozilla.javascript.Scriptable
import org.mozilla.javascript.ScriptableObject
import org.mozilla.javascript.Undefined
import org.mozilla.javascript.Wrapper
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit

/**
 * Probe: runs JavaScript sent to 127.0.0.1:7340 inside this app, with Rhino,
 * so a peer granted the port through pai-sho can try Android's APIs on this
 * device. A foreground service, so it keeps answering, and pai-sho keeps
 * running, after Pai Sho leaves the screen.
 *
 *   POST /eval              the body is a script; the reply is its value as text
 *   POST /upload?name=<n>   saves the body as Download/Pai Sho/<n>
 *   POST /install           installs the body, an APK; an update of Pai Sho
 *                           itself installs without asking, once you allow
 *                           Pai Sho to install apps
 *   GET  /log               the latest calls and what they returned
 *
 * A script sees `ctx`, this app's Context, `Packages` and `java` for any
 * class, and `ui(fn)`, which runs fn on the main thread and returns its
 * value. Variables a script defines stay for the next one.
 */
class ProbeService : Service() {
    companion object {
        const val PORT = 7340
        const val STOP = "stream.cross.paisho.probe.STOP"
        private const val TAG = "Probe"
        private const val LIMIT_MS = 30_000L

        @Volatile var running = false
            private set

        private val log = ArrayDeque<String>()

        /** The latest calls, newest last. */
        fun recent(n: Int): List<String> = synchronized(log) { log.takeLast(n) }

        fun note(text: String) = synchronized(log) {
            log.addLast("${SimpleDateFormat("HH:mm:ss", Locale.US).format(Date())}  $text")
            while (log.size > 100) log.removeFirst()
        }

        /** Whether Probe was on when Pai Sho last ran, so an update can start it again. */
        fun wanted(context: AndroidContext) =
            context.getSharedPreferences("probe", MODE_PRIVATE).getBoolean("on", false)

        private fun want(context: AndroidContext, on: Boolean) =
            context.getSharedPreferences("probe", MODE_PRIVATE).edit().putBoolean("on", on).apply()
    }

    /** Stops a script that runs past its time, checked every 10000 steps. */
    private class Factory : ContextFactory() {
        @Volatile var deadline = Long.MAX_VALUE

        override fun makeContext(): Context = super.makeContext().apply {
            optimizationLevel = -1
            instructionObserverThreshold = 10_000
        }

        override fun observeInstructionCount(cx: Context, instructionCount: Int) {
            if (System.currentTimeMillis() > deadline) throw Error("Probe stopped the script after ${LIMIT_MS / 1000}s")
        }
    }

    private val factory = Factory()
    private val main = Handler(Looper.getMainLooper())
    // Scripts run one at a time on a thread of their own, with a Looper, so
    // APIs that want one work there too.
    private val scripts = HandlerThread("probe-js").apply { start() }
    private val js = Handler(scripts.looper)
    private lateinit var scope: ScriptableObject
    private var server: ServerSocket? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        Paisho.start(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                HiddenApiBypass.addHiddenApiExemptions("")
            } catch (e: Throwable) {
                Log.w(TAG, "hidden API exemption failed", e)
            }
        }
        js.post {
            val cx = factory.enterContext()
            scope = cx.initStandardObjects()
            ScriptableObject.putProperty(scope, "ctx", Context.javaToJS(applicationContext, scope))
            ScriptableObject.putProperty(scope, "probe", Context.javaToJS(Bridge(), scope))
            cx.evaluateString(scope, "function ui(f) { return probe.ui(f) }", "probe", 1, null)
        }
        foreground()
        running = true
        want(this, true)
        note("Pai Sho ${version()} started Probe")
        Thread(::serve, "probe-http").start()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == STOP) stopSelf()
        return START_STICKY
    }

    override fun onDestroy() {
        running = false
        want(this, false)
        server?.close()
        scripts.quitSafely()
        super.onDestroy()
    }

    private fun foreground() {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel("probe", "Probe", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE,
        )
        val n = Notification.Builder(this, "probe")
            .setSmallIcon(android.R.drawable.stat_notify_sync_noanim)
            .setContentTitle("Probe is on")
            .setContentText("Pai Sho ${version()}, answering on port $PORT")
            .setContentIntent(open)
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(1, n)
        }
    }

    private fun serve() {
        val s = try {
            ServerSocket(PORT, 16, InetAddress.getByName("127.0.0.1"))
        } catch (e: Exception) {
            note("could not listen on $PORT: ${e.message}")
            stopSelf()
            return
        }
        server = s
        while (running) {
            val conn = try { s.accept() } catch (e: Exception) { break }
            Thread({ conn.use(::handle) }, "probe-conn").start()
        }
    }

    private fun handle(conn: Socket) {
        val input = BufferedInputStream(conn.getInputStream())
        val start = line(input) ?: return
        var length = 0L
        while (true) {
            val h = line(input) ?: return
            if (h.isEmpty()) break
            val (k, v) = h.split(":", limit = 2).let { it[0].trim().lowercase() to it.getOrElse(1) { "" }.trim() }
            if (k == "content-length") length = v.toLongOrNull() ?: 0
        }
        val parts = start.split(" ")
        val uri = Uri.parse(parts.getOrNull(1) ?: "/")
        val (status, text) = try {
            when (parts.getOrNull(0) to uri.path) {
                "POST" to "/eval" -> eval(ByteArrayOutputStream().also { copy(input, length, it) }.toString())
                "POST" to "/upload" -> 200 to upload(uri.getQueryParameter("name"), input, length)
                "POST" to "/install" -> 200 to install(input, length)
                "GET" to "/log" -> 200 to recent(100).joinToString("\n", postfix = "\n")
                "GET" to "/" -> 200 to "Probe: POST /eval with a script; POST /upload?name=<file>; POST /install with an APK; GET /log\n"
                else -> 404 to "not found\n"
            }
        } catch (e: Exception) {
            note("${uri.path} failed: $e")
            500 to "$e\n"
        }
        val out = text.toByteArray()
        val reason = if (status == 200) "OK" else if (status == 404) "Not Found" else "Error"
        conn.getOutputStream().apply {
            write("HTTP/1.1 $status $reason\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: ${out.size}\r\nConnection: close\r\n\r\n".toByteArray())
            write(out)
            flush()
        }
    }

    private fun eval(src: String): Pair<Int, String> {
        val task = FutureTask {
            val cx = Context.getCurrentContext()
            factory.deadline = System.currentTimeMillis() + LIMIT_MS
            try {
                200 to render(cx, cx.evaluateString(scope, src, "probe", 1, null))
            } catch (e: Throwable) {
                500 to (Log.getStackTraceString(e).ifEmpty { e.toString() })
            } finally {
                factory.deadline = Long.MAX_VALUE
            }
        }
        js.post(task)
        val result = try {
            task.get(LIMIT_MS + 5_000, TimeUnit.MILLISECONDS)
        } catch (e: Exception) {
            500 to "Probe got no answer from the script: $e"
        }
        note("${src.trim().lineSequence().first().take(80)}  ->  ${result.second.trim().lineSequence().firstOrNull()?.take(80) ?: ""}")
        return result.first to result.second + "\n"
    }

    /** Saves a file to Download/Pai Sho, where the Penstar's apps can open it. */
    private fun upload(name: String?, input: InputStream, length: Long): String {
        val file = name?.substringAfterLast('/')?.takeIf { it.isNotBlank() }
            ?: throw IllegalArgumentException("upload needs ?name=<file>")
        val resolver = contentResolver
        val item = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, file)
            put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/Pai Sho")
            put(MediaStore.Downloads.IS_PENDING, 1)
        }) ?: throw IOException("Downloads refused $file")
        try {
            resolver.openOutputStream(item)!!.use { copy(input, length, it) }
        } catch (e: Exception) {
            resolver.delete(item, null, null)
            throw e
        }
        resolver.update(item, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
        // Downloads renames a file whose name is taken, so ask it for the name it kept.
        val saved = resolver.query(item, arrayOf(MediaStore.Downloads.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: file
        note("saved Download/Pai Sho/$saved, $length bytes")
        return "Download/Pai Sho/$saved\n"
    }

    /**
     * Hands an APK to Android's installer. When it is Pai Sho itself, Android
     * installs it without asking and restarts Pai Sho, so this reply may be
     * the last thing this process sends; [Updated] starts Probe again.
     */
    private fun install(input: InputStream, length: Long): String {
        val installer = packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val id = installer.createSession(params)
        installer.openSession(id).use { session ->
            session.openWrite("app.apk", 0, length).use { out ->
                copy(input, length, out)
                session.fsync(out)
            }
            val mutable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
            val done = PendingIntent.getBroadcast(
                this, id, Intent(this, Installed::class.java), mutable or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            session.commit(done.intentSender)
        }
        note("install committed, $length bytes")
        return "Installing. GET /log for the result, once Pai Sho is back.\n"
    }

    private fun copy(input: InputStream, length: Long, out: OutputStream) {
        val buf = ByteArray(64 * 1024)
        var left = length
        while (left > 0) {
            val n = input.read(buf, 0, minOf(buf.size.toLong(), left).toInt())
            if (n < 0) throw IOException("the body ended $left bytes short")
            out.write(buf, 0, n)
            left -= n
        }
    }

    private fun version() = packageManager.getPackageInfo(packageName, 0).versionName

    private fun render(cx: Context, r: Any?): String = when (r) {
        null -> "null"
        is Undefined -> "undefined"
        is Wrapper -> r.unwrap().toString()
        is Function -> Context.toString(r)
        is Scriptable -> try {
            NativeJSON.stringify(cx, scope, r, null, "  ").toString()
        } catch (e: Exception) {
            Context.toString(r)
        }
        else -> Context.toString(r)
    }

    /** What a script reaches as `probe`. */
    inner class Bridge {
        /** Runs fn on the main thread and returns its value. */
        fun ui(fn: Function): Any? {
            var result: Any? = null
            var error: Throwable? = null
            val done = CountDownLatch(1)
            main.post {
                val cx = factory.enterContext()
                try {
                    result = fn.call(cx, scope, scope, arrayOf())
                } catch (e: Throwable) {
                    error = e
                } finally {
                    Context.exit()
                    done.countDown()
                }
            }
            done.await(LIMIT_MS, TimeUnit.MILLISECONDS)
            error?.let { throw it }
            return result
        }
    }

    private fun line(input: InputStream): String? {
        val buf = ByteArrayOutputStream()
        while (true) {
            val b = input.read()
            if (b < 0) return if (buf.size() == 0) null else buf.toString()
            if (b == '\n'.code) return buf.toString().trimEnd('\r')
            buf.write(b)
        }
    }
}
