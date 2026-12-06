package stream.cross.paisho

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.io.File
import java.util.concurrent.Executors

/**
 * Runs the pai-sho process, takes up invitations, and lists each peer with
 * the ports it shares. Tapping a port opens its page full screen. Plain
 * black on white, with nothing that animates, for an e-ink screen.
 */
class MainActivity : Activity() {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private lateinit var daemon: Daemon
    private lateinit var status: TextView
    private lateinit var peersBox: LinearLayout
    private var shown: List<Peer>? = null

    private val refresh = object : Runnable {
        override fun run() {
            load()
            main.postDelayed(this, 3000)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val base = File(filesDir, "pai-sho").apply { mkdirs() }
        val socket = File(base, "pai-sho.sock").path
        daemon = Daemon(socket)
        val code = Native.start("127.0.0.1", socket, File(base, "key").path)

        val pad = (16 * resources.displayMetrics.density).toInt()
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(pad, pad, pad, pad)
            setBackgroundColor(Color.WHITE)
        }
        column.addView(text("Pai Sho", 28f))
        status = text(if (code == 0 || code == -2) "Starting" else "pai-sho did not start ($code)", 16f)
        column.addView(status)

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

    private fun load() {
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
