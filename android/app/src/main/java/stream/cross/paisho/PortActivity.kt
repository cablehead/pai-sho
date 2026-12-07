package stream.cross.paisho

import android.annotation.SuppressLint
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.http.SslError
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.format.DateFormat
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.widget.LinearLayout
import android.widget.TextView
import android.webkit.SslErrorHandler
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient

/**
 * A peer's page, full screen under a slim header of the app's own: Reload on
 * the left; the Wi-Fi, the time and the battery on the right, which open the
 * system's dropdown when tapped. Android's own bars are hidden. The page opens over http at the address its port
 * is bound to on this device. The app cannot tell from the port whether the
 * peer serves TLS, so when http fails it tries once more over https, as the
 * iOS app does.
 */
class PortActivity : Activity() {
    companion object {
        const val ADDRESS = "address"
    }

    private lateinit var opened: Uri
    private var retried = false
    private lateinit var status: TextView
    private var wifi = false
    private var battery = -1
    private val main = Handler(Looper.getMainLooper())

    private val ticks = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_BATTERY_CHANGED) {
                val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
                if (level >= 0 && scale > 0) battery = level * 100 / scale
            }
            showStatus()
        }
    }

    private val network = object : ConnectivityManager.NetworkCallback() {
        override fun onCapabilitiesChanged(n: Network, caps: NetworkCapabilities) {
            main.post { wifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI); showStatus() }
        }
        override fun onLost(n: Network) { main.post { wifi = false; showStatus() } }
    }

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val address = intent.getStringExtra(ADDRESS) ?: return finish()
        opened = Uri.parse("http://$address/")

        val web = WebView(this)
        web.setBackgroundColor(Color.WHITE)
        web.settings.javaScriptEnabled = true
        web.settings.domStorageEnabled = true
        web.webViewClient = object : WebViewClient() {
            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (!request.isForMainFrame || retried || request.url.scheme != "http") return
                retried = true
                opened = opened.buildUpon().scheme("https").build()
                view.loadUrl(opened.toString())
            }

            // The bytes to this address travel over pai-sho's encrypted link to
            // a known peer key, so a certificate that doesn't name this address
            // adds no doubt. A certificate anywhere else is checked as usual.
            @SuppressLint("WebViewClientOnReceivedSslError")
            override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
                val url = Uri.parse(error.url)
                if (url.host == opened.host && url.port == opened.port) handler.proceed() else handler.cancel()
            }
        }
        val column = LinearLayout(this)
        column.orientation = LinearLayout.VERTICAL
        column.setBackgroundColor(Color.WHITE)
        column.addView(header(web), LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        column.addView(web, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        setContentView(column)
        hideBars()
        web.loadUrl(opened.toString())
    }

    override fun onStart() {
        super.onStart()
        registerReceiver(ticks, IntentFilter().apply {
            addAction(Intent.ACTION_TIME_TICK)
            addAction(Intent.ACTION_TIME_CHANGED)
            addAction(Intent.ACTION_BATTERY_CHANGED)
        })
        getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(network)
        showStatus()
    }

    override fun onStop() {
        unregisterReceiver(ticks)
        getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(network)
        super.onStop()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideBars()
    }

    private fun dp(v: Int) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()

    // Black on white, a hairline under it, nothing that animates: for e-ink.
    private fun header(web: WebView): LinearLayout {
        val bar = LinearLayout(this)
        bar.orientation = LinearLayout.HORIZONTAL
        bar.gravity = Gravity.CENTER_VERTICAL
        bar.background = GradientDrawable().apply { setColor(Color.WHITE) }
        bar.setPadding(dp(4), 0, dp(4), 0)
        val reload = TextView(this).apply {
            text = "Reload"
            setTextColor(Color.BLACK)
            textSize = 16f
            setPadding(dp(12), dp(10), dp(12), dp(10))
            setOnClickListener { retried = false; web.reload() }
        }
        status = TextView(this).apply {
            setTextColor(Color.BLACK)
            textSize = 16f
            gravity = Gravity.END
            setPadding(dp(12), dp(10), dp(12), dp(10))
            setOnClickListener { openDropdown() }
        }
        bar.addView(reload)
        bar.addView(View(this), LinearLayout.LayoutParams(0, 1, 1f))
        bar.addView(status)
        val line = View(this).apply { setBackgroundColor(Color.BLACK) }
        val wrap = LinearLayout(this)
        wrap.orientation = LinearLayout.VERTICAL
        wrap.addView(bar)
        wrap.addView(line, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 1))
        return wrap
    }

    private fun showStatus() {
        if (!::status.isInitialized) return
        val time = DateFormat.getTimeFormat(this).format(System.currentTimeMillis())
        val parts = listOf(if (wifi) "Wi-Fi" else "No Wi-Fi", time) + (if (battery >= 0) listOf("$battery%") else emptyList())
        status.text = parts.joinToString("   ")
    }

    // Android's call to open the dropdown, its settings panel rather than
    // its notifications, is not in the public SDK, so it is reached by name. Where it is refused, the top bar comes back for a few
    // seconds instead, and a tap on its top right opens the dropdown.
    private fun openDropdown() {
        try {
            @SuppressLint("WrongConstant")
            val bar = getSystemService("statusbar")
            bar.javaClass.getMethod("expandSettingsPanel").invoke(bar)
        } catch (e: Throwable) {
            Log.i("PaiSho", "dropdown refused: $e")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                window.insetsController?.show(WindowInsets.Type.statusBars())
                main.postDelayed({ hideBars() }, 5000)
            }
        }
    }

    // Both of Android's bars are hidden; a swipe from an edge brings them back
    // for a moment.
    private fun hideBars() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.insetsController?.let {
                it.hide(WindowInsets.Type.systemBars())
                it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        }
    }
}
