package stream.cross.paisho

import android.annotation.SuppressLint
import android.app.Activity
import android.graphics.Color
import android.net.Uri
import android.net.http.SslError
import android.os.Build
import android.os.Bundle
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.webkit.SslErrorHandler
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient

/**
 * A peer's page, under the top bar, with the navigation bar hidden. The page opens over http at the address its port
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
        setContentView(web)
        hideBars()
        web.loadUrl(opened.toString())
    }

    // The top bar stays, so the Penstar's dropdown (and its screenshot
    // button) is a tap away; only the bottom navigation bar is hidden.
    private fun hideBars() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.insetsController?.let {
                it.hide(WindowInsets.Type.navigationBars())
                it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        }
    }
}
