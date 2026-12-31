package com.carriez.flutter_hbb

// Shows another Android device's screen on this phone (fork-only, the
// devices tab). Talks to the device's adbd over TCP with MiniAdb, starts the
// scrcpy server there, decodes its H.264 video into a SurfaceView and sends
// touches and Back/Home/Recents back on scrcpy's control socket.

import android.app.Activity
import android.graphics.Color
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import java.io.DataInputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.util.Random
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** True when [m] is a finger move and [later] holds a newer move of the same finger, with no
 *  other message in between. Each message waits for its own answer, so on a slow link the old
 *  moves would keep the picture seconds behind the finger. */
internal fun replacedMove(m: ByteArray, later: Iterable<ByteArray>): Boolean {
    fun isMove(b: ByteArray) = b.size == 32 && b[0].toInt() == 2 && b[1].toInt() == MotionEvent.ACTION_MOVE
    if (!isMove(m)) return false
    for (l in later) {
        if (!isMove(l)) return false
        if ((2 until 10).all { l[it] == m[it] }) return true // the pointer id
    }
    return false
}

class DeviceScreenActivity : Activity() {
    companion object {
        private const val TAG = "DeviceScreen"
        private const val CTL_RESET_VIDEO: Byte = 17
        const val EXTRA_NAME = "name"
        const val EXTRA_ADDR = "addr"
        const val EXTRA_POWER = "power"
        private const val SERVER_VERSION = "4.1"
        private const val SERVER_PATH = "/data/local/tmp/rd-scrcpy-4.1.jar"
        private const val KEY_BACK = 4
        private const val KEY_HOME = 3
        private const val KEY_APP_SWITCH = 187
    }

    private val ui = Handler(Looper.getMainLooper())
    private lateinit var frame: FrameLayout
    private lateinit var surface: SurfaceView
    private lateinit var status: TextView
    @Volatile private var surfaceReady = false
    @Volatile private var surfacesLost = 0 // Home, screen off: each time Android takes the surface away
    @Volatile private var finished = false
    @Volatile private var adb: MiniAdb? = null
    @Volatile private var control: AdbStream? = null
    @Volatile private var videoW = 0
    @Volatile private var videoH = 0
    private val controlQueue = LinkedBlockingQueue<ByteArray>()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val name = intent.getStringExtra(EXTRA_NAME) ?: "Device"
        val addr = intent.getStringExtra(EXTRA_ADDR) ?: ""
        val power = intent.getBooleanExtra(EXTRA_POWER, true)
        title = name

        val root = LinearLayout(this)
        root.orientation = LinearLayout.VERTICAL
        root.setBackgroundColor(Color.BLACK)

        frame = FrameLayout(this)
        surface = SurfaceView(this)
        frame.addView(surface, FrameLayout.LayoutParams(1, 1, Gravity.CENTER))
        status = TextView(this)
        status.setTextColor(Color.WHITE)
        status.textSize = 16f
        status.gravity = Gravity.CENTER
        status.setPadding(48, 48, 48, 48)
        frame.addView(status, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        root.addView(frame, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        val bar = LinearLayout(this)
        bar.orientation = LinearLayout.HORIZONTAL
        bar.setBackgroundColor(Color.rgb(24, 24, 24))
        for ((label, code) in listOf("Back" to KEY_BACK, "Home" to KEY_HOME, "Recents" to KEY_APP_SWITCH)) {
            val b = Button(this, null, android.R.attr.borderlessButtonStyle)
            b.text = label
            b.setTextColor(Color.WHITE)
            b.isAllCaps = false
            b.setOnClickListener { sendKey(code) }
            bar.addView(b, LinearLayout.LayoutParams(0, 144, 1f))
        }
        root.addView(bar, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        setContentView(root)

        frame.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> fitSurface() }
        surface.holder.addCallback(object : SurfaceHolder.Callback {
            override fun surfaceCreated(h: SurfaceHolder) {
                surfaceReady = true
                // Back from Home or screen off: the video starts over, on this new surface.
                if (videoW > 0) controlQueue.offer(byteArrayOf(CTL_RESET_VIDEO))
            }
            override fun surfaceChanged(h: SurfaceHolder, f: Int, w: Int, hh: Int) {}
            override fun surfaceDestroyed(h: SurfaceHolder) {
                surfacesLost++
                surfaceReady = false
            }
        })
        surface.setOnTouchListener { v, e -> onTouch(v, e); true }

        val hp = addr.split(":")
        val host = hp.getOrNull(0) ?: ""
        val port = hp.getOrNull(1)?.toIntOrNull() ?: 5555
        if (host.isEmpty()) {
            setStatus("$name opens from the PC only.")
            return
        }
        setStatus("Connecting to $name...")
        thread(name = "device-screen") { run(name, host, port, power) }
    }

    override fun onDestroy() {
        finished = true
        controlQueue.offer(ByteArray(0))
        try { control?.close() } catch (_: Exception) {}
        adb?.close()
        super.onDestroy()
    }

    private fun setStatus(s: String?) = ui.post {
        status.text = s ?: ""
        status.visibility = if (s == null) View.GONE else View.VISIBLE
    }

    private fun fitSurface() {
        val fw = frame.width
        val fh = frame.height
        if (fw <= 0 || fh <= 0 || videoW <= 0 || videoH <= 0) return
        var w = fw
        var h = (fw.toLong() * videoH / videoW).toInt()
        if (h > fh) {
            h = fh
            w = (fh.toLong() * videoW / videoH).toInt()
        }
        val lp = surface.layoutParams as FrameLayout.LayoutParams
        if (lp.width != w || lp.height != h) {
            lp.width = w
            lp.height = h
            surface.layoutParams = lp
        }
    }

    private fun run(name: String, host: String, port: Int, power: Boolean) {
        try {
            val key = AdbKey.loadOrCreate(filesDir)
            val a = MiniAdb.connect(host, port, key) { setStatus(it) }
            adb = a
            if (finished) return
            setStatus("Starting $name...")
            val jar = assets.open("scrcpy-server").use { it.readBytes() }
            val size = a.shell("stat -c %s $SERVER_PATH 2>/dev/null").trim()
            if (size != jar.size.toString()) a.push(jar, SERVER_PATH)

            val scid = Random().nextInt() and 0x7fffffff
            val scidHex = String.format("%08x", scid)
            val cmd = "CLASSPATH=$SERVER_PATH app_process / com.genymobile.scrcpy.Server " +
                "$SERVER_VERSION scid=$scidHex log_level=info tunnel_forward=true " +
                "audio=false control=true video_codec=h264 max_size=1600 " +
                "video_bit_rate=6000000 cleanup=true power_on=$power " +
                "clipboard_autosync=false"
            val server = a.open("shell:$cmd") ?: throw IOException("Could not start the mirror")
            thread(name = "scrcpy-log") {
                val r = server.input.bufferedReader()
                while (true) {
                    val line = r.readLine() ?: break
                    Log.i(TAG, "server: $line")
                }
            }

            val sock = "localabstract:scrcpy_$scidHex"
            var video: AdbStream? = null
            for (i in 0 until 50) {
                if (finished) return
                val s = a.open(sock)
                if (s != null) {
                    if (s.input.read() == 0) { video = s; break }
                    s.close()
                }
                Thread.sleep(100)
            }
            if (video == null) throw IOException("The mirror did not start")
            val c = a.open(sock, keepData = false) ?: throw IOException("No control link")
            control = c
            thread(name = "scrcpy-control") {
                try {
                    while (!finished) {
                        val m = controlQueue.poll(20, TimeUnit.SECONDS)
                        if (m == null) {
                            // A still screen sends nothing, so ask if the device is there at all.
                            if (!a.answers()) throw IOException("no answer")
                            continue
                        }
                        if (m.isEmpty()) break
                        if (!replacedMove(m, controlQueue)) c.write(m)
                    }
                } catch (e: Exception) {
                    Log.i(TAG, "control ended: $e")
                    a.close() // ends the picture too: a frozen one looks alive
                }
            }
            decode(DataInputStream(video.input))
            if (!finished) setStatus("$name disconnected.")
        } catch (e: Exception) {
            Log.e(TAG, "mirror failed", e)
            if (!finished) setStatus(
                if (videoW > 0) "$name disconnected."
                else "Could not open $name.\n${e.message ?: e.javaClass.simpleName}")
        } finally {
            adb?.close()
        }
    }

    private fun decode(input: DataInputStream) {
        val nameBuf = ByteArray(64)
        input.readFully(nameBuf)
        val codecId = input.readInt()
        if (codecId == 0 || codecId == 1) throw IOException("The device refused the video")
        val header = ByteArray(12)
        var codec: MediaCodec? = null
        var out: Thread? = null
        var lost = 0
        fun drop() {
            codec?.let {
                try { it.stop() } catch (_: Exception) {}
                it.release()
            }
            codec = null
        }
        try {
            while (!finished) {
                input.readFully(header)
                // The decoder is tied to the surface it started on. Without it: skip the video until
                // the new surface asks for a new start (surfaceCreated).
                if (codec != null && lost != surfacesLost) drop()
                val hb = ByteBuffer.wrap(header)
                if (header[0].toInt() and 0x80 != 0) {
                    hb.int
                    val w = hb.int
                    val h = hb.int
                    drop()
                    out?.join(500)
                    lost = surfacesLost
                    videoW = w
                    videoH = h
                    ui.post { fitSurface() }
                    if (!surfaceReady) continue
                    val mc = MediaCodec.createDecoderByType("video/avc")
                    codec = mc
                    try {
                        mc.configure(MediaFormat.createVideoFormat("video/avc", w, h), surface.holder.surface, null, 0)
                        mc.start()
                    } catch (e: Exception) {
                        if (lost == surfacesLost) throw e
                        continue
                    }
                    out = thread(name = "scrcpy-render") { render(mc) }
                    setStatus(null)
                    continue
                }
                val ptsFlags = hb.long
                val size = hb.int
                if (size < 0 || size > 32 * 1024 * 1024) throw IOException("bad video packet")
                val data = ByteArray(size)
                input.readFully(data)
                val mc = codec ?: continue
                val config = ptsFlags and (1L shl 62) != 0L
                val pts = if (config) 0L else ptsFlags and ((1L shl 61) - 1)
                try {
                    var idx = -1
                    while (idx < 0 && !finished && lost == surfacesLost) idx = mc.dequeueInputBuffer(10_000)
                    if (idx < 0) continue
                    val buf = mc.getInputBuffer(idx) ?: continue
                    buf.clear()
                    buf.put(data)
                    mc.queueInputBuffer(idx, 0, size, pts,
                        if (config) MediaCodec.BUFFER_FLAG_CODEC_CONFIG else 0)
                } catch (e: IllegalStateException) {
                    if (lost == surfacesLost) throw e
                }
            }
        } finally {
            drop()
        }
    }

    private fun render(mc: MediaCodec) {
        val info = MediaCodec.BufferInfo()
        try {
            while (!finished) {
                val i = mc.dequeueOutputBuffer(info, 10_000)
                if (i >= 0) mc.releaseOutputBuffer(i, true)
            }
        } catch (_: Exception) {
            // codec stopped or released: a new session made a new one
        }
    }

    private fun onTouch(v: View, e: MotionEvent) {
        val w = videoW
        val h = videoH
        if (w <= 0 || h <= 0 || v.width <= 0 || v.height <= 0) return
        fun send(action: Int, i: Int) {
            val x = (e.getX(i) * w / v.width).toInt().coerceIn(0, w - 1)
            val y = (e.getY(i) * h / v.height).toInt().coerceIn(0, h - 1)
            val b = ByteBuffer.allocate(32)
            b.put(2).put(action.toByte()).putLong(e.getPointerId(i).toLong())
            b.putInt(x).putInt(y).putShort(w.toShort()).putShort(h.toShort())
            b.putShort(if (action == MotionEvent.ACTION_UP) 0 else 0xffff.toShort())
            b.putInt(0).putInt(0)
            controlQueue.offer(b.array())
        }
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN ->
                send(MotionEvent.ACTION_DOWN, e.actionIndex)
            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP ->
                send(MotionEvent.ACTION_UP, e.actionIndex)
            MotionEvent.ACTION_CANCEL -> {
                // Android took the gesture over (a back swipe): the other device must not see a tap.
                // Its cancel comes first, then every finger is lifted, so that none stays down there.
                send(MotionEvent.ACTION_CANCEL, 0)
                for (i in 0 until e.pointerCount) send(MotionEvent.ACTION_UP, i)
            }
            MotionEvent.ACTION_MOVE ->
                for (i in 0 until e.pointerCount) send(MotionEvent.ACTION_MOVE, i)
        }
    }

    private fun sendKey(code: Int) {
        if (control == null) return
        for (action in intArrayOf(0, 1)) {
            val b = ByteBuffer.allocate(14)
            b.put(0).put(action.toByte()).putInt(code).putInt(0).putInt(0)
            controlQueue.offer(b.array())
        }
    }
}
