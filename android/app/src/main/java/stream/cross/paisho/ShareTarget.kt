package stream.cross.paisho

import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.URL
import java.util.UUID

/**
 * Where a site takes shares, from its web app manifest's `share_target`
 * (https://w3c.github.io/web-share-target/), read as the iOS share sheet
 * reads it (ShareTarget.swift). A page names its manifest with
 * `<link rel="manifest" href="...">`. Only a target that posts files as a
 * multipart form will do. `screenshots` is the manifest's
 * `"paisho_screenshots": true`: the site asks for this device's new
 * screenshots.
 */
data class ShareTarget(
    /** Where shares are posted, resolved against the manifest's address. */
    val action: URL,
    /** The form field files go in. */
    val files: String,
    /** The form field for words, when the site takes them. */
    val text: String?,
    val screenshots: Boolean,
) {
    /** The form a share posts, and its content type: the words, then the file. */
    fun form(name: String, type: String, data: ByteArray, words: String?, boundary: String = "PaiSho-" + UUID.randomUUID()): Pair<ByteArray, String> {
        val body = ByteArrayOutputStream()
        fun add(s: String) = body.write(s.toByteArray())
        if (!words.isNullOrEmpty() && text != null) {
            add("--$boundary\r\nContent-Disposition: form-data; name=\"$text\"\r\n\r\n$words\r\n")
        }
        add("--$boundary\r\nContent-Disposition: form-data; name=\"$files\"; filename=\"${name.replace("\"", "")}\"\r\n")
        add("Content-Type: $type\r\n\r\n")
        body.write(data)
        add("\r\n--$boundary--\r\n")
        return body.toByteArray() to "multipart/form-data; boundary=$boundary"
    }

    companion object {
        /** The manifest a page links to, resolved against the page's address. */
        fun manifestUrl(html: String, page: URL): URL? {
            for (tag in Regex("<link\\b[^>]*>", RegexOption.IGNORE_CASE).findAll(html).map { it.value }) {
                val rel = attribute("rel", tag)?.lowercase()?.split(" ").orEmpty()
                val href = attribute("href", tag)
                if ("manifest" in rel && href != null) return runCatching { URL(page, href) }.getOrNull()
            }
            return null
        }

        fun from(manifest: String, at: URL): ShareTarget? {
            val json = runCatching { JSONObject(manifest) }.getOrNull() ?: return null
            val target = json.optJSONObject("share_target") ?: return null
            if (!target.optString("method").equals("POST", ignoreCase = true)) return null
            if (!target.optString("enctype").equals("multipart/form-data", ignoreCase = true)) return null
            val params = target.optJSONObject("params") ?: return null
            val action = runCatching { URL(at, target.getString("action")) }.getOrNull() ?: return null
            val files = when (val f = params.opt("files")) {
                is JSONArray -> f.optJSONObject(0)?.optString("name")
                is JSONObject -> f.optString("name")
                else -> null
            }?.takeIf { it.isNotEmpty() } ?: return null
            val text = params.optString("text").takeIf { it.isNotEmpty() }
            return ShareTarget(action, files, text, json.optBoolean("paisho_screenshots", false))
        }

        private fun attribute(name: String, tag: String): String? {
            val m = Regex("\\b$name\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", RegexOption.IGNORE_CASE).find(tag) ?: return null
            return m.groupValues.drop(1).firstOrNull { it.isNotEmpty() }
        }
    }
}
