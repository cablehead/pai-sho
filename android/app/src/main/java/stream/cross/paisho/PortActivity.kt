package stream.cross.paisho

import android.annotation.SuppressLint
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Resources
import android.graphics.Color
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.http.SslError
import android.net.wifi.WifiManager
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
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import android.webkit.SslErrorHandler
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient

/**
 * A peer's page, full screen under a slim header of the app's own: a reload
 * button on the left; the time, the ringer, the Wi-Fi and the battery on the right,
 * drawn with the system's own top bar icons, which open the system's dropdown
 * when tapped. Android's own bars are hidden. The page opens over http at the address its port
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
    private lateinit var clock: TextView
    private lateinit var ringer: ImageView
    private lateinit var wifiIcon: ImageView
    private lateinit var wifiWords: TextView
    private lateinit var percent: TextView
    private lateinit var batteryIcon: ImageView
    private var wifi = false
    private var wifiLevel = 4
    private var battery = -1
    private var charging = false
    private val main = Handler(Looper.getMainLooper())

    private val ticks = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_BATTERY_CHANGED) {
                val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
                if (level >= 0 && scale > 0) battery = level * 100 / scale
                charging = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1) == BatteryManager.BATTERY_STATUS_CHARGING
            }
            showStatus()
        }
    }

    private val network = object : ConnectivityManager.NetworkCallback() {
        override fun onCapabilitiesChanged(n: Network, caps: NetworkCapabilities) {
            @Suppress("DEPRECATION")
            val level = WifiManager.calculateSignalLevel(caps.signalStrength, 5)
            main.post { wifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI); wifiLevel = level; showStatus() }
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
            addAction(AudioManager.RINGER_MODE_CHANGED_ACTION)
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
        // Reload is Android's sync arrows, the cycle Probe's notification
        // shows in the system's top bar.
        val reload = ImageView(this).apply {
            setImageDrawable(getDrawable(android.R.drawable.stat_notify_sync_noanim)?.mutate()?.apply { setTint(Color.BLACK) })
            contentDescription = "Reload"
            setPadding(dp(12), dp(10), dp(12), dp(10))
            setOnClickListener { retried = false; web.reload() }
        }
        fun words() = TextView(this).apply { setTextColor(Color.BLACK); textSize = 16f }
        fun icon() = ImageView(this).apply { adjustViewBounds = true }
        clock = words()
        ringer = icon()
        wifiIcon = icon()
        wifiWords = words()
        percent = words()
        batteryIcon = icon()
        val status = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(10), dp(12), dp(10))
            setOnClickListener { openDropdown() }
        }
        val gap = dp(8)
        fun add(v: View, height: Int = LinearLayout.LayoutParams.WRAP_CONTENT) =
            status.addView(v, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, height).apply { marginStart = gap })
        add(clock)
        add(ringer, dp(20))
        add(wifiIcon, dp(18))
        add(wifiWords)
        add(percent)
        add(batteryIcon, dp(13))
        bar.addView(reload, LinearLayout.LayoutParams(dp(48), dp(44)))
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
        if (!::clock.isInitialized) return
        clock.text = DateFormat.getTimeFormat(this).format(System.currentTimeMillis())
        val ring = when (getSystemService(AudioManager::class.java).ringerMode) {
            AudioManager.RINGER_MODE_SILENT -> systemIcon("com.android.systemui", "stat_sys_ringer_silent")
            AudioManager.RINGER_MODE_VIBRATE -> systemIcon("com.android.systemui", "stat_sys_ringer_vibrate")
            else -> null
        }
        show(ringer, ring?.apply { setTint(Color.BLACK) })
        val wedge = if (wifi) systemIcon("android", "ic_wifi_signal_${wifiLevel.coerceIn(0, 4)}")?.apply { setTint(Color.BLACK) } else null
        show(wifiIcon, wedge)
        wifiWords.text = if (wifi) "Wi-Fi" else "No Wi-Fi"
        wifiWords.visibility = if (wedge == null) View.VISIBLE else View.GONE
        percent.text = if (battery >= 0) "$battery%" else ""
        val cell = if (battery < 0) null
            else if (charging) systemIcon("com.android.systemui", "battery_charging")
            else systemIcon("com.android.systemui", "battery_meter_drawable")?.apply { level = battery * 100 }
        show(batteryIcon, cell)
    }

    private fun show(view: ImageView, icon: Drawable?) {
        view.setImageDrawable(icon)
        view.visibility = if (icon == null) View.GONE else View.VISIBLE
    }

    // One of the system's own top bar icons, by name: Android's Wi-Fi wedges,
    // or the ringer and battery of the system's top bar. A system without
    // the name gives null, and the header keeps to words.
    private fun systemIcon(pkg: String, name: String): Drawable? = try {
        val from = if (pkg == "android") this else createPackageContext(pkg, 0)
        val res = if (pkg == "android") Resources.getSystem() else from.resources
        val id = res.getIdentifier(name, "drawable", pkg)
        if (id == 0) null else res.getDrawable(id, from.theme).mutate()
    } catch (e: Exception) {
        null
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
