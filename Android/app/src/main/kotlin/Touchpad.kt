package ark.remote

import android.app.Activity
import android.content.Intent
import android.content.pm.ActivityInfo
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.TextView
import android.window.OnBackInvokedDispatcher
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/// 触控板 (10-29): he plays 原神 on the iPhone's outer display in class with the iPhone shut, and wants the Redmi in his
/// hands as a touchpad with two fingers or more (walk + turn the camera / cast). The whole Redmi screen stands for the
/// game picture on the iPhone, a dimmed copy of it underneath, and every finger goes out as one UDP packet the moment it
/// moves (~/Money/手机迁移/桌面整理/ios_touchpad.py has the format): to the Redmi's own Termux (tp_redmi.py, straight to
/// the iPhone over the Wi-Fi they share, ~6 ms) when it is up, else to the Mac (~34 ms, 10-29 measured), whichever
/// answers and can tap. Opening the page starts tp_redmi.py through Termux's RUN_COMMAND; it quits 15 min after the last
/// packet. Back twice to leave; the line at the top refreshes the picture.
class TouchpadActivity : Activity() {
    companion object {
        const val PORT = 8942
        // the Redmi itself, then the Mac: on its own Wi-Fi at home, over Tailscale when out
        // Local Termux receiver first; extra hosts come from BuildConfig.ARK_TOUCHPAD_HOSTS
        // (injected at build time from untracked local config) or runtime SharedPreferences("touchpad").
        val HOSTS: List<String> = buildList {
            add("127.0.0.1")
            BuildConfig.ARK_TOUCHPAD_HOSTS.split(',')
                .map { it.trim() }
                .filter { it.isNotEmpty() && it != "127.0.0.1" }
                .forEach { add(it) }
        }
        const val TP_DIR = "/data/data/com.termux/files/home/tp"
    }

    private val sock = DatagramSocket()
    private val sender = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val addrs = ConcurrentHashMap<String, InetSocketAddress>()
    // host → round trip in µs, when it last answered, whether it can tap now
    private class Seen(val us: Long, val at: Long, val ready: Boolean)
    private val seen = ConcurrentHashMap<String, Seen>()
    @Volatile private var target: String? = null
    @Volatile private var pictured: String? = null
    @Volatile private var lastAsk = 0L
    @Volatile private var alive = true
    @Volatile private var note = "正在连 iPhone…"
    private var seq = 0
    private var parts: Array<ByteArray?> = arrayOf()
    private var lastBack = 0L
    private lateinit var label: TextView
    private lateinit var bg: ImageView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (Build.VERSION.SDK_INT >= 28) window.attributes = window.attributes.apply {
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        val root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        bg = ImageView(this).apply { scaleType = ImageView.ScaleType.FIT_XY; alpha = 0.55f }
        val pad = View(this)
        label = TextView(this).apply {
            setTextColor(Color.WHITE); textSize = 12f; setBackgroundColor(0x88000000.toInt()); setPadding(24, 6, 24, 6)
            setOnClickListener { pictured = null; lastAsk = 0 }
        }
        root.addView(bg, FrameLayout.LayoutParams(-1, -1))
        root.addView(pad, FrameLayout.LayoutParams(-1, -1))
        root.addView(label, FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
        setContentView(root)
        if (Build.VERSION.SDK_INT >= 30) {
            window.setDecorFitsSystemWindows(false)
            window.insetsController?.let {
                it.hide(WindowInsets.Type.systemBars())
                it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        }
        // the thumbs sit low on both sides: keep the system's back swipe off the lower part of each edge
        pad.addOnLayoutChangeListener { v, l, t, r, b, _, _, _, _ ->
            val h = (200 * resources.displayMetrics.density).toInt()
            v.systemGestureExclusionRects = listOf(Rect(0, b - t - h, 80, b - t), Rect(r - l - 80, b - t - h, r - l, b - t))
        }
        pad.setOnTouchListener { v, ev -> touch(v, ev); true }
        if (Build.VERSION.SDK_INT >= 33) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT) { back() }
        }
        startTermux()
        val configured = buildList {
            addAll(HOSTS)
            getSharedPreferences("touchpad", MODE_PRIVATE).getString("hosts", "")
                .orEmpty().split(',').map { it.trim() }.filter { it.isNotEmpty() }
                .forEach { if (it !in this) add(it) }
        }
        configured.forEach { h -> runCatching { addrs[h] = InetSocketAddress(InetAddress.getByName(h), PORT) } }
        Thread(::receive).start()
        Thread(::pinger).start()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() = back()

    private fun back() {
        val now = SystemClock.elapsedRealtime()
        if (now - lastBack < 1500) finish() else { lastBack = now; note = "再返回一次就退出"; show() }
    }

    private fun startTermux() {
        try {
            val i = Intent().setClassName("com.termux", "com.termux.app.RunCommandService")
                .setAction("com.termux.RUN_COMMAND")
                .putExtra("com.termux.RUN_COMMAND_PATH", "/data/data/com.termux/files/usr/bin/bash")
                .putExtra("com.termux.RUN_COMMAND_ARGUMENTS", arrayOf("-c", "cd $TP_DIR && exec python tp_redmi.py >> tp.log 2>&1"))
                .putExtra("com.termux.RUN_COMMAND_WORKDIR", TP_DIR)
                .putExtra("com.termux.RUN_COMMAND_BACKGROUND", true)
            startForegroundService(i)
        } catch (e: Exception) {
            note = "拉不起红米上的直连程序（${e.message}），先走电脑"
        }
    }

    // every finger still on the glass, in one packet; a finger left out has been lifted
    private fun touch(v: View, ev: MotionEvent) {
        if (ev.actionMasked == MotionEvent.ACTION_DOWN && Build.VERSION.SDK_INT >= 30) v.requestUnbufferedDispatch(ev)
        val to = addrs[target ?: return] ?: return
        val gone = when (ev.actionMasked) {
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> -2
            MotionEvent.ACTION_POINTER_UP -> ev.actionIndex
            else -> -1
        }
        val b = ByteBuffer.allocate(3 + 6 * ev.pointerCount).order(ByteOrder.LITTLE_ENDIAN)
        b.put('T'.code.toByte()); b.putShort((seq++).toShort())
        for (i in 0 until ev.pointerCount) {
            if (gone == -2 || i == gone) continue
            b.put(ev.getPointerId(i).toByte()); b.put(1)
            b.putShort(((ev.getX(i) / v.width).coerceIn(0f, 1f) * 65535).toInt().toShort())
            b.putShort(((ev.getY(i) / v.height).coerceIn(0f, 1f) * 65535).toInt().toShort())
        }
        val data = b.array().copyOf(b.position())
        sender.execute { runCatching { sock.send(DatagramPacket(data, data.size, to)) } }
    }

    private fun receive() {
        val buf = ByteArray(65535)
        while (alive) {
            val p = DatagramPacket(buf, buf.size)
            try { sock.receive(p) } catch (_: Exception) { if (!alive) return else continue }
            val host = p.address.hostAddress ?: continue
            val d = buf.copyOf(p.length)
            when (d.firstOrNull()?.toInt()?.toChar()) {
                'P' -> if (d.size >= 10) {
                    val sent = ByteBuffer.wrap(d, 1, 8).order(ByteOrder.LITTLE_ENDIAN).long
                    seen[host] = Seen((System.nanoTime() - sent) / 1000, SystemClock.elapsedRealtime(), d[9] == '1'.code.toByte())
                }
                // the picture comes in 8000-byte parts (a Mac sends at most 9216 bytes a packet): I, part, of, bytes
                'I' -> if (d.size > 3) {
                    val n = d[2].toInt() and 0xFF
                    if (d[1].toInt() == 0 || parts.size != n) parts = arrayOfNulls(n)
                    parts[d[1].toInt() and 0xFF] = d.copyOfRange(3, d.size)
                    if (parts.all { it != null }) {
                        val blob = parts.fold(ByteArray(0)) { a, p -> a + p!! }
                        parts = arrayOf()
                        val hl = (blob[0].toInt() and 0xFF) or ((blob[1].toInt() and 0xFF) shl 8)
                        val bmp = BitmapFactory.decodeByteArray(blob, 2 + hl, blob.size - 2 - hl)
                        pictured = host
                        main.post { bg.setImageBitmap(bmp) }
                    }
                }
                'E' -> { note = String(d, 1, d.size - 1); show() }
            }
        }
    }

    // once a second: ask everyone, go with the quickest that can tap (the Redmi itself as soon as it is up)
    private fun pinger() {
        while (alive) {
            for (a in addrs.values) {
                val b = ByteBuffer.allocate(9).order(ByteOrder.LITTLE_ENDIAN).put('P'.code.toByte()).putLong(System.nanoTime())
                sender.execute { runCatching { sock.send(DatagramPacket(b.array(), 9, a)) } }
            }
            try { Thread.sleep(1000) } catch (_: InterruptedException) { return }
            val now = SystemClock.elapsedRealtime()
            val best = seen.filter { now - it.value.at < 2500 && it.value.ready }.minByOrNull { it.value.us }?.key
            if (best != target) { target = best; pictured = null; lastAsk = 0 }
            if (best != null && pictured != best && now - lastAsk > 4000) {
                lastAsk = now
                addrs[best]?.let { a -> sender.execute { runCatching { sock.send(DatagramPacket(byteArrayOf('S'.code.toByte()), 1, a)) } } }
            }
            note = when {
                best == null -> "正在连 iPhone…"
                best == "127.0.0.1" -> "直连 iPhone"
                else -> "经电脑（来回 ${(seen[best]?.us ?: 0) / 1000} 毫秒）"
            } + "  · 点这行刷新画面 · 返回两次退出"
            show()
        }
    }

    private fun show() = main.post { label.text = note }

    override fun onDestroy() {
        alive = false
        sock.close()
        sender.shutdownNow()
        super.onDestroy()
    }
}
