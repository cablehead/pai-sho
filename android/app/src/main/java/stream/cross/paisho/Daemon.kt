package stream.cross.paisho

import android.net.LocalSocket
import android.net.LocalSocketAddress
import org.json.JSONObject

/** One peer from the process's `List` reply. */
data class Peer(
    val key: String,
    val name: String?,
    val online: Boolean,
    val ports: List<Int>,
    /** Where each port listens on this device, as `ip:port`. */
    val boundAt: Map<Int, String>,
    /** This device's ports granted to the peer. */
    val granted: Set<Int> = emptySet(),
) {
    val title: String get() = if (!name.isNullOrEmpty()) name else key.take(8)

    fun address(port: Int): String? = boundAt[port]
}

class DaemonError(message: String) : Exception(message)

/**
 * Talks to the pai-sho process over its Unix socket, one JSON line each way,
 * as the iOS app's DaemonClient does.
 */
class Daemon(private val socketPath: String) {
    fun list(): List<Peer> {
        val reply = exchange("\"List\"")
        reply.optString("Error").takeIf { it.isNotEmpty() }?.let { throw DaemonError(it) }
        val list = reply.getJSONObject("List")
        val rows = list.getJSONArray("peers")
        val grants = list.optJSONArray("grants")
        val granted = (0 until (grants?.length() ?: 0)).map { grants!!.getJSONObject(it) }
            .groupBy({ it.getString("to") }, { it.getInt("port") })
        val peers = (0 until rows.length()).map { i ->
            val row = rows.getJSONObject(i)
            val ports = row.optJSONArray("they_expose")
            val bound = row.optJSONArray("bound_at")
            Peer(
                key = row.getString("key"),
                name = if (row.isNull("name")) null else row.optString("name"),
                online = row.optBoolean("online"),
                ports = (0 until (ports?.length() ?: 0)).map { ports!!.getInt(it) },
                boundAt = (0 until (bound?.length() ?: 0)).associate {
                    val entry = bound!!.getJSONObject(it)
                    entry.getInt("port") to entry.getString("at")
                },
                granted = granted[row.getString("key")].orEmpty().toSet(),
            )
        }
        return peers.sortedWith(compareBy({ !it.online }, { it.title.lowercase() }))
    }

    /** Take up an invitation. `name` is what to call the peer that sent it. */
    fun accept(handle: String, name: String?) {
        val trimmed = handle.trim()
        if (trimmed.isEmpty()) throw DaemonError("Paste an invitation.")
        val body = JSONObject().put("handle", trimmed).put("name", name?.takeIf { it.isNotBlank() } ?: JSONObject.NULL)
        expectOk(JSONObject().put("Accept", body).toString())
    }

    /** Grant this device's `port` to the peer with `key`. */
    fun expose(port: Int, key: String) {
        val to = org.json.JSONArray().put(key)
        expectOk(JSONObject().put("Expose", JSONObject().put("port", port).put("to", to).put("all", false)).toString())
    }

    /** Take back the peer's grant of `port`. */
    fun unexpose(port: Int, key: String) {
        expectOk(JSONObject().put("Unexpose", JSONObject().put("port", port).put("to", key)).toString())
    }

    private fun expectOk(line: String) {
        val socket = connect()
        socket.use {
            it.outputStream.write((line + "\n").toByteArray())
            val text = it.inputStream.bufferedReader().readLine() ?: throw DaemonError("No reply from pai-sho.")
            if (text == "\"Ok\"") return
            val reply = JSONObject(text)
            reply.optString("Error").takeIf { e -> e.isNotEmpty() }?.let { e -> throw DaemonError(e) }
        }
    }

    private fun exchange(line: String): JSONObject {
        val socket = connect()
        socket.use {
            it.outputStream.write((line + "\n").toByteArray())
            val text = it.inputStream.bufferedReader().readLine() ?: throw DaemonError("No reply from pai-sho.")
            return JSONObject(text)
        }
    }

    private fun connect(): LocalSocket {
        val socket = LocalSocket()
        try {
            socket.connect(LocalSocketAddress(socketPath, LocalSocketAddress.Namespace.FILESYSTEM))
        } catch (e: Exception) {
            socket.close()
            throw DaemonError("pai-sho is not running.")
        }
        socket.soTimeout = 5000
        return socket
    }
}
