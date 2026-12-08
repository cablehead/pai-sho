package stream.cross.paisho

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.InputType
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.util.concurrent.Executors

/**
 * Runs the pai-sho process, takes up invitations, and lists each peer with
 * the ports it shares. Tapping a port opens its page full screen. Starts and
 * stops Probe (ProbeService), and grants its port to a peer. Watches for
 * screenshots to send to the sites that ask (Screenshots). Plain black on
 * white, with nothing that animates, for an e-ink screen.
 */
class MainActivity : Activity() {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private lateinit var daemon: Daemon
    private lateinit var status: TextView
    private lateinit var peersBox: LinearLayout
    private lateinit var probeLine: TextView
    private lateinit var probeToggle: Button
    private lateinit var probeLog: TextView
    private lateinit var photos: Button
    private var shown: List<Peer>? = null
    private var shownProbe: Pair<Boolean, List<String>>? = null

    private val refresh = object : Runnable {
        override fun run() {
            load()
            main.postDelayed(this, 3000)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        daemon = Daemon(Paisho.socket(this))
        val code = Paisho.start(this)
        Screenshots.watch(this)

        val pad = (16 * resources.displayMetrics.density).toInt()
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(pad, pad, pad, pad)
            setBackgroundColor(Color.WHITE)
        }
        column.addView(text("Pai Sho", 28f))
        status = text(if (code == 0 || code == -2) "Starting" else "pai-sho did not start ($code)", 16f)
        column.addView(status)

        column.addView(text("Probe", 22f).apply { setPadding(0, pad, 0, 0) })
        probeLine = text("", 16f)
        column.addView(probeLine)
        probeToggle = Button(this)
        probeToggle.setOnClickListener {
            if (ProbeService.running) {
                startService(Intent(this, ProbeService::class.java).setAction(ProbeService.STOP))
            } else {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
                }
                startForegroundService(Intent(this, ProbeService::class.java))
            }
            main.postDelayed({ showProbe() }, 500)
        }
        column.addView(probeToggle)
        probeLog = text("", 14f).apply { typeface = Typeface.MONOSPACE }
        column.addView(probeLog)

        // Opens Android's Developer options, where Wireless debugging is
        // switched on.
        val developer = Button(this).apply { text = "Open Developer options" }
        developer.setOnClickListener {
            try {
                startActivity(Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS))
            } catch (e: ActivityNotFoundException) {
                status.text = "Developer options did not open: ${e.message}"
            }
        }
        column.addView(developer)

        // Lets Probe read the photos on this device, screenshots among them.
        // Shown until the permission is granted.
        photos = Button(this).apply { text = "Let Probe read photos" }
        photos.setOnClickListener { requestPermissions(arrayOf(photoPermission()), 2) }
        column.addView(photos)

        column.addView(text("Peers", 22f).apply { setPadding(0, pad, 0, 0) })
        peersBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        column.addView(peersBox)

        column.addView(text("Take up an invitation", 22f).apply { setPadding(0, pad * 2, 0, 0) })
        val invitation = EditText(this).apply {
            hint = "Paste the invitation"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            setTextColor(Color.BLACK)
        }
        val name = EditText(this).apply {
            hint = "Name for the peer that sent it"
            inputType = InputType.TYPE_CLASS_TEXT
            setTextColor(Color.BLACK)
        }
        val accept = Button(this).apply { text = "Accept" }
        accept.setOnClickListener {
            val handle = invitation.text.toString()
            val label = name.text.toString()
            status.text = "Taking up the invitation"
            worker.execute {
                val result = try {
                    daemon.accept(handle, label)
                    "Invitation taken up"
                } catch (e: Exception) {
                    e.message ?: "The invitation failed"
                }
                main.post {
                    status.text = result
                    if (result == "Invitation taken up") invitation.text.clear()
                    load()
                }
            }
        }
        column.addView(invitation, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        column.addView(name, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        column.addView(accept)

        setContentView(ScrollView(this).apply {
            setBackgroundColor(Color.WHITE)
            addView(column, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        })
    }

    override fun onResume() {
        super.onResume()
        main.post(refresh)
    }

    override fun onPause() {
        super.onPause()
        main.removeCallbacks(refresh)
    }

    private fun photoPermission() =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) Manifest.permission.READ_MEDIA_IMAGES else Manifest.permission.READ_EXTERNAL_STORAGE

    private fun showProbe() {
        val granted = checkSelfPermission(photoPermission()) == PackageManager.PERMISSION_GRANTED
        photos.visibility = if (granted) View.GONE else View.VISIBLE
        val now = ProbeService.running to ProbeService.recent(5)
        if (now == shownProbe) return
        shownProbe = now
        probeLine.text = if (now.first) {
            "On, at port ${ProbeService.PORT}. A peer you give Probe to can run scripts in Pai Sho."
        } else {
            "Off"
        }
        probeToggle.text = if (now.first) "Stop Probe" else "Start Probe"
        probeLog.text = now.second.joinToString("\n")
    }

    private fun load() {
        showProbe()
        worker.execute {
            val result = try {
                Result.success(daemon.list())
            } catch (e: Exception) {
                Result.failure(e)
            }
            main.post { show(result) }
        }
    }

    private fun show(result: Result<List<Peer>>) {
        val peers = result.getOrElse {
            status.text = it.message ?: "pai-sho is not answering"
            return
        }
        status.text = "Running"
        // Redraw only on a change: every redraw flashes an e-ink screen.
        if (peers == shown) return
        shown = peers
        peersBox.removeAllViews()
        if (peers.isEmpty()) {
            peersBox.addView(text("No peers yet. Take up an invitation below.", 16f))
        }
        for (peer in peers) {
            peersBox.addView(text("${peer.title}, ${if (peer.online) "online" else "offline"}", 18f))
            val has = ProbeService.PORT in peer.granted
            val grant = Button(this).apply { text = if (has) "Take Probe from ${peer.title}" else "Give Probe to ${peer.title}" }
            grant.setOnClickListener {
                worker.execute {
                    val result = try {
                        if (has) daemon.unexpose(ProbeService.PORT, peer.key) else daemon.expose(ProbeService.PORT, peer.key)
                        null
                    } catch (e: Exception) {
                        e.message ?: "pai-sho refused"
                    }
                    main.post {
                        result?.let { status.text = it }
                        load()
                    }
                }
            }
            peersBox.addView(grant)
            for (port in peer.ports) {
                val address = peer.address(port)
                val open = Button(this).apply {
                    text = if (address == null) "Port $port, not bound" else "Open port $port"
                    isEnabled = address != null
                }
                open.setOnClickListener {
                    startActivity(Intent(this, PortActivity::class.java).putExtra(PortActivity.ADDRESS, address))
                }
                peersBox.addView(open)
            }
        }
    }

    private fun text(words: String, size: Float) = TextView(this).apply {
        text = words
        textSize = size
        setTextColor(Color.BLACK)
    }
}
