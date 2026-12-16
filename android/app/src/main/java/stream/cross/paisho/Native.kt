package stream.cross.paisho

/** The pai-sho process, run inside this app (include/pai_sho.h). */
object Native {
    init {
        System.loadLibrary("paisho")
    }

    /** 0 when started, -2 when one is already running, -1 on a bad argument. */
    @JvmStatic external fun start(host: String, socket: String, key: String): Int

    @JvmStatic external fun stop()

    /** 1 while the process runs, else 0. */
    @JvmStatic external fun running(): Int
}
