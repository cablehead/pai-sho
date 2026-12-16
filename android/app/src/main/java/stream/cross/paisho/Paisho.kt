package stream.cross.paisho

import android.content.Context
import java.io.File

/**
 * The pai-sho process inside this app. The window and Probe's service each
 * start it, so it runs while either does; a second start is a no-op.
 */
object Paisho {
    fun socket(context: Context): String = File(base(context), "pai-sho.sock").path

    /** Native.start's code: 0 started, -2 already running, else failed. */
    fun start(context: Context): Int =
        Native.start("127.0.0.1", socket(context), File(base(context), "key").path)

    private fun base(context: Context) = File(context.filesDir, "pai-sho").apply { mkdirs() }
}
